#Requires -Version 7.6

Describe 'Local upgrade line endings' {
    BeforeAll {
        $root = Split-Path -Parent $PSScriptRoot
        $solution = (Select-String -LiteralPath (Join-Path $root 'azure.yaml') -Pattern '^name: ([a-z0-9-]+)$').Matches[0].Groups[1].Value
        $upgrader = Join-Path $root 'scripts/Update-Solution.ps1'
        $source = Join-Path $TestDrive 'source'
        $archive = Join-Path $TestDrive 'v1.zip'
        $upgrade = @{ Source = $source; From = 'v1.0.0'; To = 'v2.0.0' }
        $previousGitConfig = @{
            GlobalConfig = $env:GIT_CONFIG_GLOBAL
            SystemConfig = $env:GIT_CONFIG_NOSYSTEM
        }
        $env:GIT_CONFIG_GLOBAL = Join-Path $TestDrive 'empty-git-config'
        $env:GIT_CONFIG_NOSYSTEM = '1'
        [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, '')

        function Invoke-FixtureGit {
            git -C $source -c user.name=Fixture -c user.email=fixture@example.invalid -c core.autocrlf=false @args
            if ($LASTEXITCODE -ne 0) { throw "Fixture Git failed: $($args -join ' ')" }
        }

        function Write-FixtureRelease([string] $Version, [byte] $BinaryValue) {
            $line = "release $Version"
            [IO.File]::WriteAllText((Join-Path $source 'azure.yaml'), "name: $solution`nmetadata:`n  template: $solution@$Version`n")
            [IO.File]::WriteAllText((Join-Path $source 'notes [pilot].txt'), "$line`n$(([string[]](1..12)) -join "`n")`n")
            [IO.File]::WriteAllText((Join-Path $source 'stored-crlf.txt'), "$line`r`nexisting CRLF`r`n")
            [IO.File]::WriteAllBytes((Join-Path $source 'payload.bin'), [byte[]] @(0, 13, 10, 255, $BinaryValue))
            Invoke-FixtureGit add -- .
            Invoke-FixtureGit commit --quiet -m "Fixture $Version"
            Invoke-FixtureGit tag "v$Version"
        }

        function New-FixtureProject([string] $Name, [string] $LineEndings) {
            $project = Join-Path $TestDrive $Name
            [IO.Compression.ZipFile]::ExtractToDirectory($archive, $project)
            $paths = @('azure.yaml')
            if ($LineEndings -eq 'full') { $paths += 'notes [pilot].txt', 'unrelated.txt', 'tests/source-marker.txt' }
            foreach ($relativePath in $paths) {
                $path = Join-Path $project $relativePath
                $original = [IO.File]::ReadAllText($path)
                [IO.File]::WriteAllText($path, $original.Replace("`n", "`r`n"))
            }
            New-Item -ItemType Directory (Join-Path $project '.azure'), (Join-Path $project 'reports') | Out-Null
            [IO.File]::WriteAllText((Join-Path $project '.azure/state.json'), '{"state":"local"}')
            [IO.File]::WriteAllText((Join-Path $project 'reports/plan.json'), '{"plan":"local"}')
            $project
        }

        function Get-ProjectHashes([string] $Project) {
            @(Get-ChildItem -LiteralPath $Project -File -Recurse -Force | Sort-Object FullName | ForEach-Object {
                "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)"
            })
        }

        New-Item -ItemType Directory $source, (Join-Path $source 'tests') | Out-Null
        Invoke-FixtureGit init --quiet
        [IO.File]::WriteAllText((Join-Path $source 'unrelated.txt'), "unchanged file`n")
        [IO.File]::WriteAllText((Join-Path $source 'tests/source-marker.txt'), "source install`n")
        Write-FixtureRelease '1.0.0' 1
        Invoke-FixtureGit archive --format=zip "--output=$archive" v1.0.0
        Write-FixtureRelease '2.0.0' 2
    }

    AfterAll {
        $env:GIT_CONFIG_GLOBAL = $previousGitConfig.GlobalConfig
        $env:GIT_CONFIG_NOSYSTEM = $previousGitConfig.SystemConfig
    }

    It 'previews and applies with <LineEndings> CRLF while preserving other bytes' -ForEach @(
        @{ LineEndings = 'manifest' }
        @{ LineEndings = 'full' }
    ) {
        $project = New-FixtureProject $LineEndings $LineEndings
        $notesEnding = if ($LineEndings -eq 'full') { "`r`n" } else { "`n" }
        $notes = Join-Path $project 'notes [pilot].txt'
        [IO.File]::AppendAllText($notes, "local edit$notesEnding")
        if ($LineEndings -eq 'full') {
            git -C $project init --quiet
            if ($LASTEXITCODE -ne 0) { throw 'Unable to initialize the local fixture repository.' }
        }
        $unchangedPaths = @('unrelated.txt', 'tests/source-marker.txt', '.azure/state.json', 'reports/plan.json')
        if ($LineEndings -eq 'full') { $unchangedPaths += '.git/config' }
        $unchanged = foreach ($path in $unchangedPaths) { (Get-FileHash -LiteralPath (Join-Path $project $path)).Hash }

        $before = Get-ProjectHashes $project
        Push-Location -LiteralPath $project
        try {
            & $upgrader @upgrade
            Get-ProjectHashes $project | Should -BeExactly $before
            & $upgrader @upgrade -Apply
        } finally { Pop-Location }

        [IO.File]::ReadAllText((Join-Path $project 'azure.yaml')) | Should -BeExactly "name: $solution`r`nmetadata:`r`n  template: $solution@2.0.0`r`n"
        [IO.File]::ReadAllText($notes) | Should -BeExactly "release 2.0.0$notesEnding$(([string[]](1..12)) -join $notesEnding)${notesEnding}local edit$notesEnding"
        [IO.File]::ReadAllText((Join-Path $project 'stored-crlf.txt')) | Should -BeExactly "release 2.0.0`r`nexisting CRLF`r`n"
        [IO.File]::ReadAllBytes((Join-Path $project 'payload.bin')) | Should -Be @(0, 13, 10, 255, 2)
        $after = foreach ($path in $unchangedPaths) { (Get-FileHash -LiteralPath (Join-Path $project $path)).Hash }
        $after | Should -BeExactly $unchanged
    }

    It 'rejects a CRLF content conflict without applying any part of the upgrade' {
        $project = New-FixtureProject 'conflict' 'full'
        $notes = Join-Path $project 'notes [pilot].txt'
        [IO.File]::WriteAllText($notes, [IO.File]::ReadAllText($notes).Replace('release 1.0.0', 'release  1.0.0'))
        $before = Get-ProjectHashes $project

        Push-Location -LiteralPath $project
        try {
            { & $upgrader @upgrade } | Should -Throw
            { & $upgrader @upgrade -Apply } | Should -Throw
        } finally { Pop-Location }
        Get-ProjectHashes $project | Should -BeExactly $before
    }
}
