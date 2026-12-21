<#
Cuts Overture's US food and drink places into one gzipped SQLite file per state, for the app to
download (published on the foodie-notes-data repo's Releases), and writes a manifest.json for them.

  .\cut-states.ps1 -States CA                 # California only, latest release
  .\cut-states.ps1 -States CA,NV -Release 2026-11-18.0
  .\cut-states.ps1 -States WA,OR -Release 2026-11-18.0 -MergeWith ..\manifest.json

Needs the DuckDB CLI (https://github.com/duckdb/duckdb/releases) on PATH or given with -DuckDb,
and sqlite3 (on PATH, or on Windows the Android SDK's platform-tools copy). Runs on Windows
PowerShell 5.1 and on PowerShell 7 (Linux, as in the daily GitHub job: see update.ps1). Output
goes to -Out (default tools/out, not committed). Reads only Overture's public bucket; nothing else
is joined in.
#>
param(
    [string[]] $States = @('CA'),
    [string] $Release = '',
    [string] $Out = (Join-Path $PSScriptRoot 'out'),
    [string] $DuckDb = 'duckdb',
    # Where the app downloads the files from (the release's download folder); left out, they're next to the manifest.
    [string] $FilesUrl = '',
    # A published manifest.json to add to: its other states are kept (same release only), so cutting a
    # few more states doesn't drop the ones already published.
    [string] $MergeWith = '',
    [string] $Sqlite = '',
    # The name the files are published under, in their meta table and the manifest's "release": the
    # Overture release, or one cut again ("2026-11-18.0-r2") so the app downloads it again.
    [string] $Name = '',
    # When each place was first seen (each release's seen.parquet: id, key, lat, lng, added): a place
    # not in it was added in this release. Without it, -Previous is read from Overture's bucket instead
    # and its places count as already there (no date). Without either, no place has a date.
    [string] $Seen = '',
    [string] $Previous = '',
    # A source whose places new in this release get no date: for a release where Overture let in many
    # of its long-standing places at once, which would all look newly opened.
    [string] $UndatedSource = ''
)
$ErrorActionPreference = 'Stop'
if (-not $Sqlite) {
    $sdkCopy = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\sqlite3.exe' }
    $Sqlite = if ($sdkCopy -and (Test-Path $sdkCopy)) { $sdkCopy } else { 'sqlite3' }
}
$utf8 = New-Object Text.UTF8Encoding $false
New-Item -ItemType Directory -Force $Out | Out-Null

# The latest release, from Overture's catalogue, unless one is given.
if (-not $Release) {
    $catalog = Invoke-RestMethod 'https://stac.overturemaps.org/catalog.json'
    $Release = $catalog.latest
    if (-not $Release) { throw 'No "latest" release in the Overture catalogue; pass -Release' }
}
if (-not $Name) { $Name = $Release }
Write-Host "Overture release $Release$(if ($Name -ne $Release) { ", published as $Name" })"

# 1. Every US food place into one Parquet file (about 2 minutes; reused if already cut).
$us = Join-Path $Out "us_food_$Release.parquet"
if (-not (Test-Path $us)) {
    $sql = (Get-Content (Join-Path $PSScriptRoot 'cut.sql') -Raw).Replace('__RELEASE__', $Release).Replace('__OUT__', ($us -replace '\\', '/'))
    $sql | & $DuckDb -no-agent
    if ($LASTEXITCODE -ne 0) { throw "duckdb failed ($LASTEXITCODE)" }
}

# 1b. When each place was first seen ("added": the release date it first appeared in), carried in
# seen.parquet from release to release. Overture's ids carry over between releases; a new id with the
# same name within about 300 m of a known place is that place again and keeps its date. A known id
# whose name changed to another one (not a respelling: "Joe's" to "Joes Pizza" stays) is a new place
# in an old spot, so it's added in this release.
$usPath = $us -replace '\\', '/'
$seenOut = (Join-Path $Out 'seen.parquet') -replace '\\', '/'
$day = $Release.Substring(0, 10)
$key = "lower(regexp_replace(name, '[^A-Za-z0-9]', '', 'g'))"
if ($Seen) {
    $known = "SELECT id, key, lat, lng, added FROM read_parquet('$($Seen -replace '\\', '/')')"
} elseif ($Previous) {
    Write-Host "No seen.parquet: places in Overture $Previous count as already there"
    $known = (Get-Content (Join-Path $PSScriptRoot 'cut.sql') -Raw) -replace '(?s)^.*?COPY \(', '' -replace '(?s)\) TO ''__OUT__''.*$', ''
    $known = "SELECT id, $key AS key, lat, lng, NULL::DATE AS added FROM (" + $known.Replace('__RELEASE__', $Previous) + ")"
} else {
    $known = "SELECT NULL::VARCHAR AS id, NULL::VARCHAR AS key, NULL::DOUBLE AS lat, NULL::DOUBLE AS lng, NULL::DATE AS added WHERE false"
}
$withAdded = (Join-Path $Out "us_food_$Name.added.parquet") -replace '\\', '/'
@"
INSTALL spatial; INSTALL httpfs; LOAD spatial; LOAD httpfs;
SET s3_region = 'us-west-2';
CREATE TEMP TABLE known AS $known;
-- Two name keys of different places: neither holds the other, and more than a few letters apart.
CREATE TEMP MACRO renamed(a, b) AS a <> b AND a <> '' AND b <> '' AND NOT contains(a, b) AND NOT contains(b, a)
  AND levenshtein(a, b) > greatest(2, least(length(a), length(b)) // 4);
CREATE TEMP TABLE now AS SELECT *, $key AS key FROM read_parquet('$usPath');
-- New ids: one named the same close by is that place again (the earliest date of any such).
CREATE TEMP TABLE again AS
  SELECT n.id, bool_or(k.added IS NULL) AS old, min(k.added) AS added
  FROM now n JOIN known k ON k.key = n.key AND abs(k.lat - n.lat) < 0.003 AND abs(k.lng - n.lng) < 0.004
  WHERE n.id NOT IN (SELECT id FROM known)
  GROUP BY n.id;
CREATE TEMP TABLE dated AS
  SELECT n.*, CASE
      WHEN k.id IS NOT NULL AND renamed(k.key, n.key) THEN DATE '$day'
      WHEN k.id IS NOT NULL THEN k.added
      WHEN a.id IS NOT NULL THEN CASE WHEN a.old THEN NULL ELSE a.added END
      WHEN (SELECT count(*) FROM known) = 0 THEN NULL
      WHEN '$UndatedSource' <> '' AND list_contains(string_split(n.sources, ','), '$UndatedSource') THEN NULL
      ELSE DATE '$day' END AS added
  FROM now n LEFT JOIN known k ON k.id = n.id LEFT JOIN again a ON a.id = n.id;
COPY (SELECT * EXCLUDE (key) FROM dated) TO '$withAdded' (FORMAT PARQUET, COMPRESSION zstd);
COPY (SELECT id, key, lat, lng, added FROM dated) TO '$seenOut' (FORMAT PARQUET, COMPRESSION zstd);
SELECT printf('First seen in %s: %d of %d places (%.1f%%); same place, new id: %d; renamed: %d', '$day',
  count(*) FILTER (WHERE added = DATE '$day'), count(*), 100.0 * count(*) FILTER (WHERE added = DATE '$day') / count(*),
  (SELECT count(*) FROM again),
  (SELECT count(*) FROM now n JOIN known k ON k.id = n.id WHERE renamed(k.key, n.key))) FROM dated;
"@ | & $DuckDb -no-agent -noheader -list
if ($LASTEXITCODE -ne 0) { throw "duckdb failed dating places ($LASTEXITCODE)" }
$us = $withAdded

# Each state's own area (state-boxes.csv: from the OpenStreetMap files, which are cut along the
# state's border, with about 10 km to spare). Overture gives some places the wrong state; those
# outside it are left out, so they don't stretch the box the app uses to pick a state's file.
$bounds = @{}
Import-Csv (Join-Path $PSScriptRoot 'state-boxes.csv') | ForEach-Object { $bounds[$_.state] = $_ }

# 2. One SQLite file per state, indexed for "places near this pin", then gzipped.
$entries = @()
foreach ($state in $States) {
    $st = $state.ToUpper()
    $b = $bounds[$st]
    if (-not $b) { throw "No area for $st in state-boxes.csv" }
    $inside = "region = '$st' AND lat BETWEEN $($b.south) AND $($b.north) AND lng BETWEEN $($b.west) AND $($b.east)"
    $db = Join-Path $Out "$st.sqlite"
    if (Test-Path $db) { Remove-Item $db }
    $dbPath = $db -replace '\\', '/'
    $usPath = $us
    @"
INSTALL sqlite; LOAD sqlite;
ATTACH '$dbPath' AS s (TYPE SQLITE);
CREATE TABLE s.places AS
  SELECT id, name, lat, lng, address, locality, region, postcode, confidence, sources, category, strftime(added, '%Y-%m-%d') AS added
  FROM read_parquet('$usPath') WHERE $inside AND NOT closed ORDER BY round(lat, 2), round(lng, 2);
-- Places Overture marks closed: only name and position, for hiding OpenStreetMap's copies of them.
CREATE TABLE s.closed AS
  SELECT id, name, lat, lng FROM read_parquet('$usPath') WHERE $inside AND closed ORDER BY lat;
CREATE TABLE s.meta AS SELECT * FROM (VALUES
  ('format', '3'), ('release', '$Name'), ('overture', '$Release'), ('state', '$st'),
  ('credit', 'Overture Maps Foundation and its sources; see NOTICE.txt')) t(key, value);
"@ | & $DuckDb -no-agent
    if ($LASTEXITCODE -ne 0) { throw "duckdb failed for $st ($LASTEXITCODE)" }
    # Index on latitude: a lookup takes a small box around the pin, then checks longitude and names.
    & $Sqlite $db "CREATE INDEX places_lat ON places(lat); ANALYZE; VACUUM;"
    if ($LASTEXITCODE -ne 0) { throw "sqlite3 failed for $st" }
    $count = [int](& $Sqlite $db "SELECT COUNT(*) FROM places;")
    # The box the app uses to tell which states hold its pins: nearly all places (a few placed far
    # off by mistake left out), with about 5 km to spare.
    $q = "SELECT quantile_cont(lat, 0.0005) - 0.05, quantile_cont(lng, 0.0005) - 0.05, quantile_cont(lat, 0.9995) + 0.05, quantile_cont(lng, 0.9995) + 0.05 FROM read_parquet('$usPath') WHERE $inside AND NOT closed;"
    $box = ((& $DuckDb -no-agent -csv -noheader -c $q) -split ',' | % { [Math]::Round([double]$_, 3) })
    $q = "SELECT count(*) FROM read_parquet('$usPath') WHERE region = '$st' AND NOT closed AND NOT (lat BETWEEN $($b.south) AND $($b.north) AND lng BETWEEN $($b.west) AND $($b.east));"
    $outside = [int](& $DuckDb -no-agent -csv -noheader -c $q)
    Write-Host ("    box {0}; {1} placed outside the state left out" -f ($box -join ','), $outside)

    $gz = "$db.gz"
    $in = [IO.File]::OpenRead($db); $outStream = [IO.File]::Create($gz)
    $zip = New-Object IO.Compression.GZipStream($outStream, [IO.Compression.CompressionLevel]::Optimal)
    $in.CopyTo($zip); $zip.Dispose(); $outStream.Dispose(); $in.Dispose()
    $sha = (Get-FileHash $gz -Algorithm SHA256).Hash.ToLower()
    $entries += [ordered]@{
        state = $st; file = "$st.sqlite.gz"; places = $count
        size = (Get-Item $gz).Length; unpacked = (Get-Item $db).Length; sha256 = $sha; box = $box
    }
    Write-Host ("{0}: {1:N0} places, {2:N1} MB SQLite, {3:N1} MB gzipped" -f $st, $count, ((Get-Item $db).Length / 1MB), ((Get-Item $gz).Length / 1MB))
}

# 3. The manifest the app reads (published in the data repo; files attached to the release).
# "release" is what the app compares (a new one is downloaded); "overture" is the Overture release it's from.
$manifest = [ordered]@{ format = 1; release = $Name; overture = $Release }
if ($MergeWith) {
    $old = Get-Content $MergeWith -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($old.release -ne $Name) { throw "$MergeWith is for release $($old.release), not $Name" }
    if (-not $FilesUrl) { $FilesUrl = $old.filesUrl }
    $cut = $entries | % { $_.state }
    $entries = @($old.states | ? { $cut -notcontains $_.state }) + $entries | Sort-Object { $_.state }
}
if ($FilesUrl) { $manifest.filesUrl = $FilesUrl }
$manifest.states = $entries
[IO.File]::WriteAllText((Join-Path $Out 'manifest.json'), ($manifest | ConvertTo-Json -Depth 4), $utf8)
Write-Host "Manifest written to $(Join-Path $Out 'manifest.json')"
