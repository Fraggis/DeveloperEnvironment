<#
.SYNOPSIS
Runs the shared CI and release checks and stages a curated module package.

.PARAMETER OutputDirectory
Fresh package parent directory outside the checkout.

.EXAMPLE
.\Build\Test-Release.ps1 -OutputDirectory '<output-directory>'
#>
#Requires -Version 7.7.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repositoryRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repositoryRoot
try {
    $files = Get-ChildItem -Path . -Recurse -File -Include *.ps1, *.psm1, *.psd1
    foreach ($file in $files) {
        $tokens = $null
        $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile(
            $file.FullName, [ref]$tokens, [ref]$parseErrors
        ) | Out-Null
        if ($parseErrors) { throw "$($file.FullName): $($parseErrors -join '; ')" }
    }
    Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -ErrorAction Stop
    $analysisErrors = @(Invoke-ScriptAnalyzer -Path . -Recurse -Severity Error)
    if ($analysisErrors.Count) {
        $analysisErrors | Out-String | Write-Information -InformationAction Continue
        throw "PSScriptAnalyzer reported $($analysisErrors.Count) errors."
    }

    Import-Module Pester -RequiredVersion 6.2.0 -ErrorAction Stop
    $pesterWorkingDirectory = Join-Path ([IO.Path]::GetTempPath()) (
        'DeveloperEnvironment-pester-' + [guid]::NewGuid().ToString('N')
    )
    $null = New-Item -ItemType Directory -Path $pesterWorkingDirectory -ErrorAction Stop
    try {
        Push-Location $pesterWorkingDirectory
        try {
            $result = Invoke-Pester -Path (Join-Path $repositoryRoot 'Tests') -Output Detailed -CI -PassThru
        }
        finally { Pop-Location }
    }
    finally {
        Remove-Item -LiteralPath $pesterWorkingDirectory -Recurse -Force -ErrorAction Stop
    }
    if ($result.Result -ne 'Passed') { throw "Pester verification failed: $($result.Result)." }

    $moduleDirectory = & (Join-Path $PSScriptRoot 'Build-ModulePackage.ps1') -OutputDirectory $OutputDirectory
    $manifestPath = Join-Path $moduleDirectory 'DeveloperEnvironment.psd1'
    Test-ModuleManifest -Path $manifestPath -ErrorAction Stop | Out-Null
    Import-Module $manifestPath -Force -ErrorAction Stop
    $expectedCommands = @('Get-DEEngineeringPreflight', 'Install-DEConfiguration', 'Sync-DEConfiguration', 'Uninstall-DEConfiguration')
    $actualCommands = @(Get-Command -Module DeveloperEnvironment).Name | Sort-Object
    if (Compare-Object ($expectedCommands | Sort-Object) $actualCommands) {
        throw "Unexpected package exports: $($actualCommands -join ', ')"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $moduleDirectory 'LICENSE'))) {
        throw 'The curated package is missing LICENSE.'
    }
    Write-Output $moduleDirectory
}
finally { Pop-Location }
