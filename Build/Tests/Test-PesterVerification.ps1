<#
.SYNOPSIS
Exercises the Pester launcher against isolated fixtures, not production tests.
#>
#Requires -Version 7.7.1
[CmdletBinding()]
param([Parameter(Mandatory)] [string]$ModuleManifest)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$manifest = (Resolve-Path -LiteralPath $ModuleManifest).Path
$repositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$executableName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
$pwsh = Join-Path $PSHOME $executableName
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixtureRoot = Join-Path $tempRoot "Pester launcher fixtures $([guid]::NewGuid())"
$null = New-Item -ItemType Directory -Path $fixtureRoot

function Assert-LauncherResult {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$fixtures = [ordered]@{
    Pass = "Describe 'success' { It 'passes' { 1 | Should -Be 1 } }"
    'Pass [skip]' = @'
Describe 'optional' {
    It 'skips one' { Set-ItResult -Skipped -Because 'fixture skip reason' }
    It 'skips two' { Set-ItResult -Skipped -Because 'fixture skip reason' }
    It 'skips silently' -Skip { throw 'must not run' }
}
'@
    Fail = "Describe 'assertion' { It 'fails' { 1 | Should -Be 2 } }"
    Discovery = "BeforeDiscovery { throw 'fixture discovery error' }"
    Setup = "Describe 'setup' { BeforeAll { throw 'fixture setup error' }; It 'does not run' { 1 | Should -Be 1 } }"
    NoTests = '# intentionally empty'
    AllSkipped = "Describe 'skip only' { It 'does not execute' -Skip { throw 'must not run' } }"
    TerminateZero = 'BeforeDiscovery { [Environment]::Exit(0) }'
    TerminateNonzero = 'BeforeDiscovery { [Environment]::Exit(17) }'
}

# Each expected count list is discovered/passed/failed/skipped/not run.
$scenarios = [ordered]@{
    Single = @{ files = @('Pass'); outcome = 'passed'; code = 0; counts = '1/1/0/0/0' }
    Multiple = @{ files = @('Pass', 'Pass [skip]'); outcome = 'passed'; code = 0; counts = '4/1/0/3/0' }
    PassAndEmpty = @{ files = @('Pass', 'NoTests'); outcome = 'blocked'; code = 3; counts = '1/1/0/0/0' }
    Fail = @{ files = @('Fail'); outcome = 'failed'; code = 1; counts = '1/0/1/0/0' }
    Discovery = @{ files = @('Discovery'); outcome = 'execution-error'; code = 2; counts = '0/0/0/0/0' }
    Setup = @{ files = @('Setup'); outcome = 'execution-error'; code = 2; counts = '1/0/1/0/0' }
    EmptySelection = @{ files = @(); outcome = 'blocked'; code = 3; counts = $null }
    NoTests = @{ files = @('NoTests'); outcome = 'blocked'; code = 3; counts = '0/0/0/0/0' }
    AllSkipped = @{ files = @('AllSkipped'); outcome = 'blocked'; code = 3; counts = '1/0/0/1/0' }
    TerminateZero = @{ files = @('TerminateZero'); outcome = 'execution-error'; code = 2; native = 0; counts = $null }
    TerminateNonzero = @{ files = @('TerminateNonzero'); outcome = 'execution-error'; code = 2; native = 17; counts = $null }
}

try {
    foreach ($fixture in $fixtures.GetEnumerator()) {
        Set-Content -LiteralPath (Join-Path $fixtureRoot "$($fixture.Key).Tests.ps1") -Value $fixture.Value
    }

    $failures = foreach ($scenario in $scenarios.GetEnumerator()) {
        $name = $scenario.Key
        $expected = $scenario.Value
        $testPaths = @($expected.files | ForEach-Object { Join-Path $fixtureRoot "$_.Tests.ps1" })
        $raw = & $pwsh -NoLogo -NoProfile -NonInteractive -CommandWithArgs '
            $ErrorActionPreference = ''Stop''
            $module = Import-Module $args[0] -RequiredVersion 0.1.0 -PassThru
            & $module.ExportedCommands[''Invoke-ProjectVerification''] -ProjectRoot $args[1] `
                -Framework Pester -TestPath @($args | Select-Object -Skip 2) -TimeoutSeconds 3600
            exit $LASTEXITCODE
        ' $manifest $fixtureRoot @testPaths
        $code = $LASTEXITCODE
        try {
            Assert-LauncherResult (@($raw).Count -eq 1) 'Expected exactly one JSON result.'
            $result = $raw | ConvertFrom-Json -AsHashtable
            Assert-LauncherResult ($result.schemaVersion -eq 1) 'Unexpected result schema.'
            $counts = $result.counts
            $actualCounts = if ($null -ne $counts) {
                "$($counts.discovered)/$($counts.passed)/$($counts.failed)/$($counts.skipped)/$($counts.notRun)"
            }
            Assert-LauncherResult ($code -eq $expected.code -and $result.exitCode -eq $code -and
                $result.outcome -eq $expected.outcome) "Unexpected outcome or exit: $($result.outcome)/$code."
            Assert-LauncherResult ($actualCounts -eq $expected.counts) "Unexpected counts: $actualCounts."
            if ($testPaths.Count) {
                Assert-LauncherResult ($result.framework -ceq 'Pester') 'Unexpected framework.'
                $expectedNative = if ($expected.ContainsKey('native')) { $expected.native } else { $code }
                Assert-LauncherResult ($null -ne $result.nativeExitCode -and $result.nativeExitCode -eq $expectedNative) 'Unexpected native exit.'
            }
            if (-not $expected.ContainsKey('native')) {
                Assert-LauncherResult (($result.details.files.path -join '|') -ceq ($testPaths -join '|')) 'Selected file report differs.'
            }

            if ($testPaths.Count) {
                Assert-LauncherResult (Test-Path -LiteralPath $result.logPath -PathType Leaf) 'Detailed log missing.'
                $relativeLog = [IO.Path]::GetRelativePath($repositoryRoot, $result.logPath)
                Assert-LauncherResult ([IO.Path]::IsPathRooted($relativeLog) -or
                    $relativeLog.StartsWith('..' + [IO.Path]::DirectorySeparatorChar)) 'Log is inside the repository.'
            }
            switch ($name) {
                Multiple {
                    $log = Get-Content -LiteralPath $result.logPath -Raw
                    Assert-LauncherResult ($log -like '*fixture skip reason*') 'Pester skip detail is missing from the log.'
                }
                PassAndEmpty {
                    Assert-LauncherResult ($result.details.files[0].discovered -eq 1 -and $result.details.files[1].discovered -eq 0 -and
                        $result.diagnostics[0].path -ceq $testPaths[1]) 'The empty file was not identified.'
                }
                Fail {
                    $failure = $result.diagnostics[0]
                    Assert-LauncherResult ($failure.name -eq 'assertion.fails' -and $failure.path -ceq $testPaths[0] -and
                        $failure.line -eq 1 -and $failure.message -like '*Expected 2*' -and
                        (Get-Content -LiteralPath $result.logPath -Raw) -like '*Fail.Tests.ps1*') 'Assertion diagnostic is incomplete.'
                }
                { $_ -in 'Discovery', 'Setup' } {
                    Assert-LauncherResult ($result.diagnostics[0].message -like "fixture $name error") 'Expected fixture error was not retained.'
                }
                { $_ -like 'Terminate*' } {
                    Assert-LauncherResult ($result.diagnostics[0].message -like '*exited without a structured result*' -and
                        -not (Test-Path -LiteralPath $result.resultPath)) 'Missing worker result was not diagnosed.'
                }
            }
            Write-Information "${name}: $($result.outcome) ($code), $actualCounts; log: $($result.logPath)" -InformationAction Continue
        }
        catch {
            "${name}: $($_.Exception.Message) Result: $raw"
        }
    }
    if ($failures) { throw ($failures -join [Environment]::NewLine) }
}
finally {
    $resolvedFixtureRoot = (Resolve-Path -LiteralPath $fixtureRoot).ProviderPath
    if ($resolvedFixtureRoot -eq $fixtureRoot -and
        (Split-Path -Parent $resolvedFixtureRoot) -eq [IO.Path]::TrimEndingDirectorySeparator($tempRoot)) {
        Remove-Item -LiteralPath $resolvedFixtureRoot -Recurse -Force
    }
}
