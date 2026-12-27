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
$sourcePath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath((Resolve-Path -LiteralPath $Source).ProviderPath))
if ([version]$To.Substring(1) -le [version]$From.Substring(1)) { throw 'Select a newer release.' }
$projectPath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath((Get-Location).ProviderPath))
if (!(Test-Path -LiteralPath ./azure.yaml -PathType Leaf)) {
    throw 'Run this script from its initialized template root.'
}
$sourceRoot = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath((git -C $sourcePath rev-parse --show-toplevel)))
$pathComparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$separator = [IO.Path]::DirectorySeparatorChar
if (-not $sourceRoot.Equals($sourcePath, $pathComparison) -or $sourceRoot.Equals($projectPath, $pathComparison) -or
    $projectPath.StartsWith("$sourceRoot$separator", $pathComparison) -or
    $sourceRoot.StartsWith("$projectPath$separator", $pathComparison)) {
    throw 'Use the root of a separate trusted source checkout outside the installed project.'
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
$scratch = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "azd-upgrade-$([guid]::NewGuid())")
$patch = Join-Path $scratch.FullName 'solution.patch'
try {
    # Limit updates to project files. Never copy development workflows or environment state.
    $paths = @('.', ':(exclude,icase).azure', ':(exclude,icase).github', ':(exclude,icase).env',
        ':(exclude,icase)reports', ':(exclude,icase).azdignore')
    git -C $sourcePath diff --binary --no-renames --no-ext-diff --no-textconv "--output=$patch" $base $next -- @paths
    # An explicit Git directory prevents Git from discovering a parent repository.
    # Use disposable metadata for an azd template that has no .git entry.
    $gitDir = Join-Path $projectPath '.git'
    if (-not (Test-Path -LiteralPath $gitDir)) {
        $gitDir = Join-Path $scratch.FullName 'git'
        git init --quiet --bare $gitDir
    }
    $projectGit = @("--git-dir=$gitDir", "--work-tree=$projectPath")
    git @projectGit apply --stat -- $patch
    git @projectGit apply --check -- $patch
    if ($Apply) {
        git @projectGit apply -- $patch
        Write-Host 'Local source updated. Review the changed files and release guidance before deploying.'
    } else {
        Write-Host 'Preview only. Review permissions and migration notes, then repeat with -Apply.'
    }
} finally {
    Remove-Item -LiteralPath $scratch.FullName -Recurse -Force
}
