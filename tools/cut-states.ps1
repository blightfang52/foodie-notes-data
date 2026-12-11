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
    [string] $Name = ''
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

# 2. One SQLite file per state, indexed for "places near this pin", then gzipped.
$entries = @()
foreach ($state in $States) {
    $st = $state.ToUpper()
    $db = Join-Path $Out "$st.sqlite"
    if (Test-Path $db) { Remove-Item $db }
    $dbPath = $db -replace '\\', '/'
    $usPath = $us -replace '\\', '/'
    @"
INSTALL sqlite; LOAD sqlite;
ATTACH '$dbPath' AS s (TYPE SQLITE);
CREATE TABLE s.places AS
  SELECT id, name, lat, lng, address, locality, region, postcode, confidence, sources, category
  FROM read_parquet('$usPath') WHERE region = '$st' AND NOT closed ORDER BY round(lat, 2), round(lng, 2);
-- Places Overture marks closed: only name and position, for hiding OpenStreetMap's copies of them.
CREATE TABLE s.closed AS
  SELECT id, name, lat, lng FROM read_parquet('$usPath') WHERE region = '$st' AND closed ORDER BY lat;
CREATE TABLE s.meta AS SELECT * FROM (VALUES
  ('format', '2'), ('release', '$Name'), ('overture', '$Release'), ('state', '$st'),
  ('credit', 'Overture Maps Foundation and its sources; see NOTICE.txt')) t(key, value);
"@ | & $DuckDb -no-agent
    if ($LASTEXITCODE -ne 0) { throw "duckdb failed for $st ($LASTEXITCODE)" }
    # Index on latitude: a lookup takes a small box around the pin, then checks longitude and names.
    & $Sqlite $db "CREATE INDEX places_lat ON places(lat); ANALYZE; VACUUM;"
    if ($LASTEXITCODE -ne 0) { throw "sqlite3 failed for $st" }
    $count = [int](& $Sqlite $db "SELECT COUNT(*) FROM places;")
    # The box the app uses to tell which states hold its pins: nearly all places (a few placed far
    # off by mistake left out), with about 5 km to spare.
    $q = "SELECT quantile_cont(lat, 0.0005) - 0.05, quantile_cont(lng, 0.0005) - 0.05, quantile_cont(lat, 0.9995) + 0.05, quantile_cont(lng, 0.9995) + 0.05 FROM read_parquet('$usPath') WHERE region = '$st' AND NOT closed;"
    $box = ((& $DuckDb -no-agent -csv -noheader -c $q) -split ',' | % { [Math]::Round([double]$_, 3) })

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
