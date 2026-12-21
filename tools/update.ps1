<#
The daily job (.github/workflows/update.yml): checks Overture's catalogue for a release newer than
the one in manifest.json and, if there is one, cuts every state already published, checks the
result and publishes it: the files go up as a new GitHub release first, then manifest.json is
committed, so the app never sees a manifest whose files aren't there yet.

  ./update.ps1 -DryRun             # cut and check, publish nothing
  ./update.ps1 -DryRun -Force      # the same even when the release hasn't changed
  ./update.ps1 -Recut              # publish the same Overture release again, cut as the tools now
                                   # cut it, as "<release>-r2" (then -r3…), so phones download it again

Any failed check stops it before anything is published: the files already published stay live,
and GitHub emails the repo owner that the run failed.
#>
param(
    [switch] $DryRun,
    [switch] $Force,
    [switch] $Recut,
    [string] $DuckDb = 'duckdb',
    [string] $Sqlite = '',
    [string] $Out = (Join-Path $PSScriptRoot 'out'),
    [string] $Repo = $(if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY } else { 'blightfang52/foodie-notes-data' })
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding $false
$root = Split-Path $PSScriptRoot
$manifestPath = Join-Path $root 'manifest.json'
$old = Get-Content $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

# Sources whose licence README.md and NOTICE.txt already cover. A new one stops the job, so its
# licence is read and added by hand before anything from it is published.
$knownSources = @('Overture', 'Overture-signals', 'meta', 'Microsoft', 'PinMeTo', 'Krick', 'RenderSEO',
    'DAC', 'BrightQuery', 'Birdeye', 'Uberall', 'OpenTravelAlliance', 'Foursquare', 'AllThePlaces')

# How far the number of places may move from the last release. A month moves a state by a few percent;
# a big jump means a schema change broke the cut.
$limits = @{ StateMax = 1.25; TotalMax = 1.1; UndatedSource = '' }
# Releases checked by hand whose jump is real. 2026-12-16.0: Overture replaced its Foursquare filter,
# which let in about 386,000 more US food places (+28% in all; +2 to 5% a state without them). They
# aren't newly opened, so they get no date.
$checkedJumps = @{
    '2026-12-16.0' = @{ StateMax = 1.45; TotalMax = 1.35; UndatedSource = 'Foursquare' }
}

function Fail([string] $why) { Write-Host "::error::$why"; throw $why }

# 1. Anything new? Patches (2026-09-23.1) count as new releases too.
$latest = (Invoke-RestMethod 'https://stac.overturemaps.org/catalog.json').latest
if (-not $latest) { Fail 'No "latest" release in the Overture catalogue' }
# The Overture release published (manifests before re-cuts have only "release").
$publishedOverture = if ($old.overture) { $old.overture } else { $old.release }
Write-Host "Published: $($old.release). Overture's latest: $latest."
if ($latest -eq $publishedOverture -and -not $Force -and -not $Recut) { Write-Host 'Up to date.'; return }

if ($checkedJumps.ContainsKey($latest)) { $limits = $checkedJumps[$latest]; Write-Host "$latest was checked by hand: its own limits apply." }

# The name to publish under: Overture's, or for a re-cut of the same release the next "-rN".
$name = $latest
if ($Recut -and $latest -eq $publishedOverture) {
    $n = if ($old.release -match "^$([regex]::Escape($latest))-r(\d+)$") { [int]$Matches[1] + 1 } else { 2 }
    $name = "$latest-r$n"
}

# 2. Cut every state already published.
$states = @($old.states | ForEach-Object { $_.state })
if ($states.Count -eq 0) { Fail 'manifest.json lists no states' }
$tag = "overture-$name"
if (Test-Path $Out) { Get-ChildItem $Out -Filter '*.sqlite*' | Remove-Item }
New-Item -ItemType Directory -Force $Out | Out-Null
# When each place was first seen: carried on from the last release's seen.parquet. Releases from
# before it was kept have none: then the Overture release before this one is the starting point.
$seenWas = Join-Path $Out 'seen-was.parquet'
if (Test-Path $seenWas) { Remove-Item $seenWas }
gh release download "overture-$($old.release)" --repo $Repo --pattern seen.parquet --output $seenWas 2>$null
$dating = @{}
if ($LASTEXITCODE -eq 0 -and (Test-Path $seenWas)) {
    $dating.Seen = $seenWas
} else {
    $releases = (Invoke-RestMethod 'https://stac.overturemaps.org/catalog.json').links |
        Where-Object { $_.rel -eq 'child' } | ForEach-Object { ($_.href -split '/')[-2] } | Where-Object { $_ -lt $latest } | Sort-Object
    if (-not $releases) { Fail "No seen.parquet on overture-$($old.release) and no Overture release before $latest" }
    $dating.Previous = @($releases)[-1]
}
& (Join-Path $PSScriptRoot 'cut-states.ps1') -States $states -Release $latest -Name $name -Out $Out -DuckDb $DuckDb `
    -Sqlite $Sqlite -FilesUrl "https://github.com/$Repo/releases/download/$tag/" -UndatedSource $limits.UndatedSource @dating
$new = Get-Content (Join-Path $Out 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json

# 3. Checks.
$newStates = @($new.states | ForEach-Object { $_.state })
$missing = $states | Where-Object { $newStates -notcontains $_ }
if ($missing) { Fail "States missing from the cut: $($missing -join ', ')" }
foreach ($e in $new.states) {
    $was = $old.states | Where-Object { $_.state -eq $e.state }
    $ratio = $e.places / [double]$was.places
    if ($e.places -lt 100 -or $ratio -lt 0.8 -or $ratio -gt $limits.StateMax) {
        Fail ("{0}: {1:N0} places, was {2:N0}" -f $e.state, $e.places, $was.places)
    }
    $file = Join-Path $Out $e.file
    if ((Get-Item $file).Length -ne $e.size) { Fail "$($e.file): size doesn't match the manifest" }
    if ((Get-FileHash $file -Algorithm SHA256).Hash.ToLower() -ne $e.sha256) { Fail "$($e.file): checksum doesn't match" }
}
$total = ($new.states | Measure-Object places -Sum).Sum
$oldTotal = ($old.states | Measure-Object places -Sum).Sum
if ($total / [double]$oldTotal -lt 0.9 -or $total / [double]$oldTotal -gt $limits.TotalMax) {
    Fail ("All states: {0:N0} places, was {1:N0}" -f $total, $oldTotal)
}
$us = (Join-Path $Out "us_food_$latest.parquet") -replace '\\', '/'
$checks = & $DuckDb -no-agent -csv -noheader -c @"
SELECT 'source:' || s FROM (SELECT DISTINCT unnest(string_split(sources, ',')) s FROM read_parquet('$us'));
SELECT 'blank:' || count(*) FROM read_parquet('$us') WHERE id IS NULL OR name IS NULL OR lat IS NULL OR lng IS NULL;
"@
if ($LASTEXITCODE -ne 0) { Fail "duckdb checks failed ($LASTEXITCODE)" }
$sources = $checks | Where-Object { $_ -like 'source:*' } | ForEach-Object { $_.Substring(7) }
$unknown = $sources | Where-Object { $s = $_; -not ($knownSources | Where-Object { ($_ -replace ' ', '') -ieq ($s -replace ' ', '') }) }
if ($unknown) { Fail "New sources, licence not checked yet: $($unknown -join ', ')" }
$blank = [int](($checks | Where-Object { $_ -like 'blank:*' }) -replace 'blank:', '')
if ($blank -gt 0) { Fail "$blank places without an ID, name or position" }
# A month adds about 5%: far more means ids stopped carrying over, and every place would look new.
$seenPath = (Join-Path $Out 'seen.parquet') -replace '\\', '/'
$newShare = [double](& $DuckDb -no-agent -csv -noheader -c "SELECT count(*) FILTER (WHERE added = DATE '$($latest.Substring(0, 10))') / count(*) FROM read_parquet('$seenPath');")
if ($LASTEXITCODE -ne 0) { Fail "duckdb couldn't read seen.parquet ($LASTEXITCODE)" }
if ($newShare -gt 0.15) { Fail ("{0:P1} of places are new in this release: ids may not have carried over" -f $newShare) }
Write-Host ("Checks passed: {0} states, {1:N0} places (was {2:N0}), sources {3}" -f $newStates.Count, $total, $oldTotal, ($sources -join ', '))

# 4. Release notes.
$lines = $new.states | ForEach-Object { "- {0}.sqlite.gz: {1:N0} places, {2:N1} MB" -f $_.state, $_.places, ($_.size / 1MB) }
$notes = "Overture Maps Foundation places release $latest, US food and drink places, one file per state ($($newStates.Count) files; {0:N0} places).`n`n" -f $total
$notes += ($lines -join "`n") + "`n`nChecksums (SHA-256) are in manifest.json in the repo.`n`n"
$notes += "Data $([char]0xA9) Overture Maps Foundation and its sources. Licences per source (CDLA Permissive 2.0,`n"
$notes += "Apache 2.0 with Foursquare's notice, CC0 1.0) and the changes made are in NOTICE.txt and README.md.`n"
$notes += "`nseen.parquet: when each place was first seen (the release it first appeared in), for the next release to carry on.`n"
$notesPath = Join-Path $Out 'release-notes.md'
[IO.File]::WriteAllText($notesPath, $notes, $utf8)

if ($DryRun) { Write-Host "Dry run: nothing published. Would publish $tag."; return }
if ($name -eq $old.release) { Fail "Release $name is already published; -Force is for dry runs only (-Recut publishes it again)" }

# 5. Publish: the release with its files, then the manifest that points at them.
$files = @($new.states | ForEach-Object { Join-Path $Out $_.file }) + (Join-Path $Out 'seen.parquet')
gh release view $tag --repo $Repo *> $null
if ($LASTEXITCODE -eq 0) {
    # Left over from a run that failed part way: replace its files.
    gh release upload $tag @files --repo $Repo --clobber
} else {
    gh release create $tag @files --repo $Repo --title "Overture $name" --notes-file $notesPath
}
if ($LASTEXITCODE -ne 0) { Fail "Uploading the release failed ($LASTEXITCODE)" }
$assets = (gh release view $tag --repo $Repo --json assets | ConvertFrom-Json).assets
foreach ($e in $new.states) {
    $a = $assets | Where-Object { $_.name -eq $e.file }
    if (-not $a -or $a.size -ne $e.size) { Fail "$($e.file) isn't on the release at the right size" }
}

Copy-Item (Join-Path $Out 'manifest.json') $manifestPath
git -C $root add manifest.json
git -C $root commit -q -m "Overture $name" -m ("{0} states, {1:N0} places, from {2}." -f $newStates.Count, $total, $old.release)
if ($LASTEXITCODE -ne 0) { Fail 'Committing manifest.json failed' }
git -C $root push -q
if ($LASTEXITCODE -ne 0) { Fail 'Pushing manifest.json failed' }
Write-Host "Published $tag."
