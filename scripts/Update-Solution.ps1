#Requires -Version 7.6
<#
.SYNOPSIS
Preview a released template change from a trusted separate source clone.
Use -Apply to patch local files only. Review the result before azd up.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Source,
    [Parameter(Mandatory)][ValidatePattern('^v\d+\.\d+\.\d+$')][string] $From,
    [Parameter(Mandatory)][ValidatePattern('^v\d+\.\d+\.\d+$')][string] $To,
    [switch] $Apply
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$sourcePath = (Resolve-Path -LiteralPath $Source).Path
if ([version]$To.Substring(1) -le [version]$From.Substring(1)) { throw 'Select a newer release.' }
if (!(Test-Path -LiteralPath ./azure.yaml -PathType Leaf)) { throw 'Run from your initialized template root.' }
if ((git rev-parse --show-prefix)) { throw 'Use the project Git root.' }
if ((git -C $sourcePath rev-parse --show-toplevel) -eq (git rev-parse --show-toplevel)) {
    throw 'Use a separate trusted source checkout.'
}
$base = git -C $sourcePath rev-parse --verify "refs/tags/$From^{commit}"
$next = git -C $sourcePath rev-parse --verify "refs/tags/$To^{commit}"
git -C $sourcePath merge-base --is-ancestor $base $next
function Read-Template([string[]] $Lines) {
    $match = @($Lines | Select-String '^  template: ([a-zA-Z0-9_-]+@[0-9.]+)\s*$')
    if ($match.Count -ne 1) { throw 'Cannot identify a unique template version.' }
    $match[0].Matches[0].Groups[1].Value
}
$current = Read-Template (Get-Content -LiteralPath ./azure.yaml)
$expected = Read-Template (git -C $sourcePath show "${base}:azure.yaml")
$target = Read-Template (git -C $sourcePath show "${next}:azure.yaml")
if ($current -cne $expected -or $current -cne ($current.Split('@')[0] + '@' + $From.Substring(1)) -or
    $target -cne ($current.Split('@')[0] + '@' + $To.Substring(1))) {
    throw 'Template identity or version mismatch. Review the original installation before upgrading.'
}
$patch = [IO.Path]::GetTempFileName()
try {
    # Limit updates to project files. Never copy development workflows or environment state.
    $paths = @('.', ':(exclude,icase).azure', ':(exclude,icase).github', ':(exclude,icase).env',
        ':(exclude,icase)reports', ':(exclude,icase).azdignore')
    git -C $sourcePath diff --binary --no-renames --no-ext-diff --no-textconv "--output=$patch" $base $next -- @paths
    git apply --stat -- $patch
    git apply --check -- $patch
    if ($Apply) {
        git apply -- $patch
        Write-Host 'Local source updated. Inspect git diff and review release guidance before deploying.'
    } else {
        Write-Host 'Preview only. Review permissions and migration notes, then repeat with -Apply.'
    }
} finally {
    Remove-Item -LiteralPath $patch
}
