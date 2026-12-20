<#
.SYNOPSIS
Exercises the Pester launcher against isolated fixtures, not production tests.
#>
#Requires -Version 7.7.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$launcher = Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-PesterVerification.ps1'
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
    EmptySelection = @{ files = @(); outcome = 'blocked'; code = 3; counts = '0/0/0/0/0' }
    NoTests = @{ files = @('NoTests'); outcome = 'blocked'; code = 3; counts = '0/0/0/0/0' }
    AllSkipped = @{ files = @('AllSkipped'); outcome = 'blocked'; code = 3; counts = '1/0/0/1/0' }
    TerminateZero = @{ files = @('TerminateZero'); outcome = 'execution-error'; code = 2; counts = '0/0/0/0/0' }
    TerminateNonzero = @{ files = @('TerminateNonzero'); outcome = 'execution-error'; code = 17; counts = '0/0/0/0/0' }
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
            & $args[0] -TestPath @($args | Select-Object -Skip 1)
            exit $LASTEXITCODE
        ' $launcher @testPaths
        $code = $LASTEXITCODE
        try {
            $result = $raw | ConvertFrom-Json
            $counts = $result.counts
            $actualCounts = "$($counts.discovered)/$($counts.passed)/$($counts.failed)/$($counts.skipped)/$($counts.notRun)"
            Assert-LauncherResult ($code -eq $expected.code -and $result.exitCode -eq $code -and
                $result.outcome -eq $expected.outcome) "Unexpected outcome or exit: $($result.outcome)/$code."
            Assert-LauncherResult ($actualCounts -eq $expected.counts) "Unexpected counts: $actualCounts."
            Assert-LauncherResult (($result.files.path -join '|') -ceq ($testPaths -join '|')) 'Selected file report differs.'

            if ($testPaths.Count) {
                Assert-LauncherResult (Test-Path -LiteralPath $result.logPath -PathType Leaf) 'Detailed log missing.'
                $relativeLog = [IO.Path]::GetRelativePath($repositoryRoot, $result.logPath)
                Assert-LauncherResult ([IO.Path]::IsPathRooted($relativeLog) -or
                    $relativeLog.StartsWith('..' + [IO.Path]::DirectorySeparatorChar)) 'Log is inside the repository.'
            }
            switch ($name) {
                Multiple {
                    $known = @($result.skips | Where-Object { $_.reason -like '*fixture skip reason*' })
                    $unknown = @($result.skips | Where-Object { $null -eq $_.reason })
                    Assert-LauncherResult ($result.skips.Count -eq 2 -and $known.count -eq 1 -and
                        $known[0].count -eq 2 -and $unknown.count -eq 1 -and $unknown[0].count -eq 1) 'Skip counts were not grouped by reason.'
                }
                PassAndEmpty {
                    Assert-LauncherResult ($result.files[0].discovered -eq 1 -and $result.files[1].discovered -eq 0 -and
                        $result.executionErrors[0].path -ceq $testPaths[1]) 'The empty file was not identified.'
                }
                Fail {
                    $failure = $result.failures[0]
                    Assert-LauncherResult ($failure.name -eq 'assertion.fails' -and $failure.path -ceq $testPaths[0] -and
                        $failure.line -eq 1 -and $failure.message -like '*Expected 2*' -and
                        $failure.stackTrace -like '*Fail.Tests.ps1*') 'Assertion diagnostic is incomplete.'
                }
                { $_ -in 'Discovery', 'Setup' } {
                    Assert-LauncherResult ($result.executionErrors[0].message -like "fixture $name error") 'Expected fixture error was not retained.'
                }
                { $_ -like 'Terminate*' } {
                    Assert-LauncherResult ($result.executionErrors[0].message -like '*exited without a structured result*') 'Missing worker result was not diagnosed.'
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
