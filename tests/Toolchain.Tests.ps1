BeforeAll { $script:repositoryRoot = Split-Path $PSScriptRoot -Parent }

Describe 'Maintained PowerShell test toolchain' {
    It 'requires PowerShell 7.6 on every owned authoring entry point' {
        foreach ($entryPoint in Get-ChildItem (Join-Path $repositoryRoot 'scripts') -Filter '*.ps1' -File) {
            Get-Content $entryPoint.FullName -Raw | Should -Match '(?im)^#Requires -Version 7\.6\s*$'
        }
    }

    It 'pins hosted Pester validation to 6.2.0 and rejects empty or unsuccessful runs' {
        $workflow = Get-Content (Join-Path $repositoryRoot '.github/workflows/validate.yml') -Raw
        $workflow | Should -Match 'Install-Module Pester -RequiredVersion 6\.2\.0'
        $workflow | Should -Match '\$PSVersionTable\.PSVersion'
        $validatorPath = Join-Path $repositoryRoot 'scripts/Test-Repository.ps1'
        $validator = if (Test-Path $validatorPath) { Get-Content $validatorPath -Raw } else { $workflow }
        $validator | Should -Match "\.Result -ne 'Passed'"
        $validator | Should -Match '\.TotalCount -eq 0'
    }
}

Describe 'Notification poller toolchain' {
    It 'selects the latest Node.js 26.x patch before repository validation' {
        $workflow = Get-Content (Join-Path $repositoryRoot '.github/workflows/validate.yml') -Raw
        $selector = [regex]::Matches($workflow, "(?m)^ +node-version: '26\.x'\r?\n +check-latest: true\r?$")
        $selector.Count | Should -Be 1
        $selector[0].Index | Should -BeLessThan $workflow.IndexOf('run: ./scripts/Test-Repository.ps1')
    }

    It 'keeps local selection and both first-party engine requirements on major 26' {
        (Get-Content (Join-Path $repositoryRoot '.nvmrc') -Raw).Trim() | Should -BeExactly '26'
        $poller = Join-Path $repositoryRoot 'src/risk-notification-poller'
        $manifest = Get-Content (Join-Path $poller 'package.json') -Raw | ConvertFrom-Json -AsHashtable
        $lock = Get-Content (Join-Path $poller 'package-lock.json') -Raw | ConvertFrom-Json -AsHashtable
        $manifest.engines.node | Should -BeExactly '26.x'
        $lock.packages[''].engines.node | Should -BeExactly $manifest.engines.node
    }
}
