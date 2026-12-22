<#
The chain hours job (.github/workflows/chain-hours.yml): when All The Places has a newer usable weekly
run than chain-hours.json, cuts it into one file per state (chain-hours.mjs), checks it and publishes
it: the files go up as a GitHub release first, then chain-hours.json is committed.

  ./chain-hours.ps1 -DryRun    # build and check, publish nothing (even when nothing is new)

A failed check stops it before anything is published: the last files stay live.
#>
param(
    [switch] $DryRun,
    [string] $Temp = $(if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }),
    [string] $Repo = $(if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY } else { 'blightfang52/foodie-notes-data' })
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$out = Join-Path $PSScriptRoot 'out/chains'
$script = Join-Path $PSScriptRoot 'chain-hours.mjs'
function Fail([string] $why) { Write-Host "::error::$why"; throw $why }

$pick = @{}
node $script pick | ForEach-Object { Write-Host $_; if ($_ -match '^(\w+)=(.*)$') { $pick[$Matches[1]] = $Matches[2] } }
if ($LASTEXITCODE -ne 0) { Fail 'No run picked' }
if ($pick.new -ne 'true' -and -not $DryRun) { Write-Host 'Up to date.'; return }

$zip = Join-Path $Temp 'alltheplaces.zip'
curl -fsSL --retry 5 --retry-all-errors -o $zip $pick.url
if ($LASTEXITCODE -ne 0) { Fail "Downloading $($pick.url) failed" }
node $script build $zip $pick.run
if ($LASTEXITCODE -ne 0) { Fail 'The build or its checks failed' }
Remove-Item $zip
if ($DryRun) { Write-Host 'Dry run: nothing published.'; return }

$tag = "chains-$($pick.release)"
$new = Get-Content (Join-Path $out 'chain-hours.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$files = @($new.states | ForEach-Object { Join-Path $out $_.file })
$total = ($new.states | Measure-Object places -Sum).Sum
$notes = "Opening hours of US restaurant, cafe and bakery chains, one file per state ({0:N0} places), from All The Places' run {1} (https://www.alltheplaces.xyz, CC0 1.0). Checksums are in chain-hours.json." -f $total, $pick.run
gh release view $tag --repo $Repo *> $null
if ($LASTEXITCODE -eq 0) {
    gh release upload $tag @files --repo $Repo --clobber
} else {
    gh release create $tag @files --repo $Repo --title "Chain hours $($pick.release)" --notes $notes --latest=false
}
if ($LASTEXITCODE -ne 0) { Fail 'Uploading the release failed' }
$assets = (gh release view $tag --repo $Repo --json assets | ConvertFrom-Json).assets
foreach ($e in $new.states) {
    $a = $assets | Where-Object { $_.name -eq $e.file }
    if (-not $a -or $a.size -ne $e.size) { Fail "$($e.file) isn't on the release at the right size" }
}

Copy-Item (Join-Path $out 'chain-hours.json') (Join-Path $root 'chain-hours.json')
git -C $root add chain-hours.json
git -C $root commit -q -m "Chain hours $($pick.release)" -m ("{0} states, {1:N0} places." -f @($new.states).Count, $total)
if ($LASTEXITCODE -ne 0) { Fail 'Committing chain-hours.json failed' }
git -C $root pull -q --rebase
git -C $root push -q
if ($LASTEXITCODE -ne 0) { Fail 'Pushing chain-hours.json failed' }

# Older chain releases: only the one before this is kept, for phones part way through a download.
$old = @(gh release list --repo $Repo --limit 100 --json tagName | ConvertFrom-Json | ForEach-Object { $_.tagName } |
    Where-Object { $_ -match '^chains-\d{4}-\d\d-\d\d$' -and $_ -ne $tag } | Sort-Object -Descending | Select-Object -Skip 1)
foreach ($t in $old) { gh release delete $t --repo $Repo --cleanup-tag --yes }
Write-Host "Published $tag."
