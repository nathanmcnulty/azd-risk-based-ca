Describe 'Graph notification Function source ZIP' {
    BeforeAll {
        # Run the actual publisher from a source tree with no Git metadata.
        $scripts = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'scripts')
        $modulePath = Join-Path $scripts 'FixturePublisher.psm1'
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../scripts/AzdRiskCa.Notifications.psm1') -Destination $modulePath
        $publisher = Import-Module $modulePath -PassThru -Force -Scope Local
        $source = Join-Path $TestDrive 'src/risk-notification-poller'
        $required = @(
            'host.json', 'package.json', 'package-lock.json', 'src/core.js', 'src/index.js',
            'test/core.test.js', 'test/failures.test.js', 'test/poll.test.js', 'test/replay-qualification.test.js'
        )

        function Invoke-FixturePublisher {
            param($Capture)
            & $publisher {
                param($Capture)
                function az {
                    $Capture.Calls++
                    $Capture.Arguments = $args
                    $Capture.Path = $args[[array]::IndexOf($args, '--src') + 1]
                    $zip = [IO.Compression.ZipFile]::OpenRead($Capture.Path)
                    try {
                        foreach ($entry in $zip.Entries) {
                            $stream = $entry.Open()
                            try { $Capture.Files.Add($entry.FullName, (Get-FileHash -InputStream $stream).Hash) }
                            finally { $stream.Dispose() }
                        }
                    } finally { $zip.Dispose() }
                    $script:LASTEXITCODE = $Capture.ExitCode
                }
                Publish-AzdRiskCaGraphFunction -FunctionName synthetic
            } $Capture
        }
    }

    BeforeEach {
        $capture = @{ Calls = 0; Files = @{}; ExitCode = 0 }
        foreach ($path in $required + 'test/runtime.test.js') {
            $target = Join-Path $source $path
            New-Item -Type Directory -Force -Path (Split-Path $target) | Out-Null
            Set-Content -LiteralPath $target -Value "synthetic bytes for $path"
        }
        Set-Content -LiteralPath (Join-Path $source 'package.json') -Value '{"engines":{"node":"26.x"}}'
    }

    AfterEach { Remove-Item -LiteralPath $source -Recurse -Force }

    It 'preserves the exact source payload for <engine> with leftovers=<dirty>' -ForEach @(
        @{ engine = '>=22'; dirty = $false }
        @{ engine = '>=22'; dirty = $true }
        @{ engine = '26.x'; dirty = $false }
        @{ engine = '26.x'; dirty = $true }
    ) {
        $expected = $required
        if ($engine -eq '26.x') { $expected += 'test/runtime.test.js' }
        elseif (-not $dirty) { Remove-Item -LiteralPath (Join-Path $source 'test/runtime.test.js') }
        Set-Content -LiteralPath (Join-Path $source 'package.json') -Value (@{ engines = @{ node = $engine } } | ConvertTo-Json)
        if ($dirty) {
            foreach ($extra in 'local.settings.json', 'testResults.xml', 'coverage/lcov.info', 'src/index.js.bak',
                'src/settings.local.json', 'test/extra.test.js', 'dist/build.js', 'node_modules/sample/index.js') {
                New-Item -Type File -Path (Join-Path $source $extra) -Force -Value 'inert' | Out-Null
            }
        }
        Invoke-FixturePublisher $capture
        $capture.Calls | Should -Be 1
        $capture.Arguments[0..3] -join ' ' | Should -BeExactly 'functionapp deployment source config-zip'
        $capture.Arguments[-3..-1] -join ' ' | Should -BeExactly '--build-remote true --only-show-errors'
        ($capture.Files.Keys | Sort-Object) -join ',' | Should -BeExactly (($expected | Sort-Object) -join ',')
        foreach ($name in $expected) {
            $capture.Files[$name] | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $source $name)).Hash
        }
        Test-Path -LiteralPath $capture.Path | Should -BeFalse
    }

    It 'rejects a directory in place of a required file' {
        $path = Join-Path $source 'src/index.js'
        Remove-Item -LiteralPath $path
        New-Item -ItemType Directory -Path $path | Out-Null
        { Invoke-FixturePublisher $capture } | Should -Throw
        $capture.Calls | Should -Be 0
    }

    It 'removes the ZIP when the deployment command fails' {
        $capture.ExitCode = 1
        { Invoke-FixturePublisher $capture } | Should -Throw '*Function zip deployment failed*'
        $capture.Calls | Should -Be 1
        Test-Path -LiteralPath $capture.Path | Should -BeFalse
    }

    It 'stops before the CLI when <_> is missing' -ForEach @(
        'host.json', 'package.json', 'package-lock.json', 'src/core.js', 'src/index.js',
        'test/core.test.js', 'test/failures.test.js', 'test/poll.test.js', 'test/replay-qualification.test.js', 'test/runtime.test.js'
    ) {
        Remove-Item -LiteralPath (Join-Path $source $_)
        { Invoke-FixturePublisher $capture } | Should -Throw
        $capture.Calls | Should -Be 0
    }
}
