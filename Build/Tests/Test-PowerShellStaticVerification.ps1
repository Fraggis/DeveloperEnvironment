<#
.SYNOPSIS
Exercises the static verification launcher against isolated fixtures.
#>
#Requires -Version 7.7.1
[CmdletBinding()]
param(
    [Parameter(DontShow)]
    [string]$IsolatedModuleRoot
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$launcher = Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-PowerShellStaticVerification.ps1'

function Test-LauncherScenario {
    param([string]$Name, [hashtable]$Scenario)

    $paths = @(foreach ($file in $Scenario.files) {
        Join-Path $fixtureRoot $file
    })
    $raw = & $launcher -Path $paths -Check $Scenario.check
    $code = $LASTEXITCODE
    $result = $raw | ConvertFrom-Json
    $counts = $result.counts
    $actual = "$($counts.checked)/$($counts.parsed)/$($counts.analyzed)"
    if ($code -ne $Scenario.code -or $result.exitCode -ne $code -or
        $result.outcome -ne $Scenario.outcome -or $actual -ne $Scenario.counts -or
        ($Scenario.assert -and -not (& $Scenario.assert $result $paths))) {
        throw "${Name}: unexpected result (exit $code): $raw"
    }
}

if ($IsolatedModuleRoot) {
    # This branch runs in a fresh process so the real analyzer cannot be reused.
    $fixtureRoot = Split-Path -Parent $IsolatedModuleRoot
    Import-Module Microsoft.PowerShell.Utility
    $env:PSModulePath = $IsolatedModuleRoot
    $scenarios = [ordered]@{
        MissingAnalyzer = @{
            files = @('Clean.ps1'); check = 'Analyze'; code = 3; outcome = 'blocked'; counts = '0/0/0'
            assert = { param($result) $result.executionErrors[0].check -eq 'analyzer setup' }
        }
        ParseWithoutAnalyzer = @{
            files = @('Clean.ps1'); check = 'Parse'; code = 0; outcome = 'passed'; counts = '1/1/0'
            assert = { param($result) $null -eq $result.versions.psScriptAnalyzer }
        }
    }
    foreach ($scenario in $scenarios.GetEnumerator()) {
        Test-LauncherScenario -Name $scenario.Key -Scenario $scenario.Value
    }

    $moduleBase = Join-Path $IsolatedModuleRoot 'PSScriptAnalyzer'
    $moduleDirectory = Join-Path $moduleBase '1.24.0'
    $null = New-Item -ItemType Directory -Path $moduleDirectory
    $manifestPath = Join-Path $moduleDirectory 'PSScriptAnalyzer.psd1'
    Set-Content -LiteralPath $manifestPath -Value "@{ ModuleVersion = '1.24.0' }"
    Test-LauncherScenario -Name 'IncompatibleAnalyzer' -Scenario $scenarios.MissingAnalyzer

    $moduleDirectory = Join-Path $moduleBase '1.25.0'
    $null = New-Item -ItemType Directory -Path $moduleDirectory
    Set-Content -LiteralPath (Join-Path $moduleDirectory 'PSScriptAnalyzer.psd1') -Value @'
@{ ModuleVersion = '1.25.0'; RootModule = 'PSScriptAnalyzer.psm1'; FunctionsToExport = 'Invoke-ScriptAnalyzer' }
'@
    Set-Content -LiteralPath (Join-Path $moduleDirectory 'PSScriptAnalyzer.psm1') -Value @'
function Invoke-ScriptAnalyzer {
    [CmdletBinding()]
    param([string]$Path)

    if ([IO.Path]::GetFileName($Path) -eq 'Broken.ps1') {
        Write-Error 'fixture analyzer failure'
    }
    foreach ($severity in 'Error', 'Warning', 'Information') {
        [pscustomobject]@{ Severity = $severity; RuleName = 'FixtureRule'; Line = 1; Message = "Fixture $severity" }
    }
}
'@
    Test-LauncherScenario -Name 'PartialExecution' -Scenario @{
        files = @('Broken.ps1', 'Clean.ps1'); check = 'Both'
        code = 2; outcome = 'execution-error'; counts = '1/2/1'
        assert = {
            param($result, $paths)
            $result.counts.parseErrors -eq 1 -and $result.counts.analyzerErrors -eq 1 -and
                $result.counts.analyzerWarnings -eq 1 -and $result.counts.analyzerInformation -eq 1 -and
                $result.executionErrors.Count -eq 1 -and
                $result.executionErrors[0].path -eq $paths[0] -and
                $result.executionErrors[0].message -eq 'fixture analyzer failure'
        }
    }
    [ordered]@{ passed = 4 } | ConvertTo-Json -Compress
    exit 0
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixtureRoot = Join-Path $tempRoot "Static verification fixtures $([guid]::NewGuid())"
$null = New-Item -ItemType Directory -Path $fixtureRoot
try {
    Set-Content -LiteralPath (Join-Path $fixtureRoot 'Clean.ps1') -Value 'Write-Output -InputObject "clean"'
    Set-Content -LiteralPath (Join-Path $fixtureRoot 'Data [sample].psd1') -Value "@{ Value = 'fixture' }"
    Set-Content -LiteralPath (Join-Path $fixtureRoot 'Broken.ps1') -Value 'if ($true) {'
    Set-Content -LiteralPath (Join-Path $fixtureRoot 'Findings.ps1') -Value 'Write-Host "fixture"'
    Set-Content -LiteralPath (Join-Path $fixtureRoot 'Invalid.txt') -Value '# not a PowerShell file'

    $scenarios = [ordered]@{
        Both = @{
            files = @('Clean.ps1'); check = 'Both'; code = 0; outcome = 'passed'; counts = '1/1/1'
            assert = { param($result) $result.versions.psScriptAnalyzer -eq '1.25.0' }
        }
        Multiple = @{
            files = @('Clean.ps1', 'Data [sample].psd1'); check = 'Both'
            code = 0; outcome = 'passed'; counts = '2/2/2'
        }
        SyntaxError = @{
            files = @('Broken.ps1'); check = 'Parse'; code = 1; outcome = 'findings'; counts = '1/1/0'
            assert = {
                param($result, $paths)
                $result.counts.parseErrors -eq 1 -and $result.findings[0].path -eq $paths[0] -and
                    $result.findings[0].line -eq 1 -and $result.findings[0].rule -eq 'MissingEndCurlyBrace'
            }
        }
        AnalyzerFindings = @{
            files = @('Findings.ps1'); check = 'Analyze'; code = 1; outcome = 'findings'; counts = '1/0/1'
            assert = {
                param($result, $paths)
                $result.counts.analyzerWarnings -gt 0 -and
                    'PSAvoidUsingWriteHost' -in $result.findings.rule -and
                    @($result.findings | Where-Object { $_.path -ne $paths[0] -or $_.line -ne 1 }).Count -eq 0
            }
        }
        EmptySelection = @{ files = @(); check = 'Both'; code = 3; outcome = 'blocked'; counts = '0/0/0' }
        MissingFile = @{ files = @('Clean.ps1', 'Missing.ps1'); check = 'Both'; code = 3; outcome = 'blocked'; counts = '0/0/0' }
        InvalidFile = @{ files = @('Invalid.txt'); check = 'Both'; code = 3; outcome = 'blocked'; counts = '0/0/0' }
        InvalidCheck = @{ files = @('Clean.ps1'); check = 'Other'; code = 3; outcome = 'blocked'; counts = '0/0/0' }
    }
    foreach ($scenario in $scenarios.GetEnumerator()) {
        Test-LauncherScenario -Name $scenario.Key -Scenario $scenario.Value
    }

    $moduleRoot = Join-Path $fixtureRoot 'Modules'
    $null = New-Item -ItemType Directory -Path $moduleRoot
    $executableName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    $pwsh = Join-Path $PSHOME $executableName
    $raw = & $pwsh -NoLogo -NoProfile -NonInteractive -File $PSCommandPath -IsolatedModuleRoot $moduleRoot
    $code = $LASTEXITCODE
    $isolated = $raw | ConvertFrom-Json
    if ($code -ne 0 -or $isolated.passed -ne 4) {
        throw "Isolated module scenarios did not complete (exit $code): $raw"
    }
    [ordered]@{ outcome = 'passed'; passed = $scenarios.Count + $isolated.passed } | ConvertTo-Json -Compress
    exit 0
}
finally {
    $resolvedFixtureRoot = (Resolve-Path -LiteralPath $fixtureRoot).ProviderPath
    if ($resolvedFixtureRoot -eq $fixtureRoot -and
        (Split-Path -Parent $resolvedFixtureRoot) -eq [IO.Path]::TrimEndingDirectorySeparator($tempRoot)) {
        Remove-Item -LiteralPath $resolvedFixtureRoot -Recurse -Force
    }
}
