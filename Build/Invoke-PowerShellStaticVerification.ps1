<#
.SYNOPSIS
Runs syntax parsing and unfiltered PSScriptAnalyzer analysis on selected files.
.PARAMETER Path
Literal paths to individual .ps1, .psm1 or .psd1 files.
.PARAMETER Check
Parse, Analyze or Both (the default).
.OUTPUTS
System.String. One JSON result containing all diagnostics.
.DESCRIPTION
Exit codes: 0 passed, 1 findings, 2 execution-error, 3 blocked.
A file is checked only when all requested checks complete for it.
.EXAMPLE
.\Build\Invoke-PowerShellStaticVerification.ps1 -Path @('.\Example.ps1', '.\Example.psm1')
#>
[CmdletBinding()]
[OutputType([string])]
param(
    [string[]]$Path = @(),
    [string]$Check = 'Both'
)

$ErrorActionPreference = 'Stop'
$summary = [ordered]@{
    outcome = 'blocked'
    exitCode = 3
    counts = [ordered]@{
        selected = 0; checked = 0; parsed = 0; analyzed = 0
        parseErrors = 0; analyzerErrors = 0; analyzerWarnings = 0; analyzerInformation = 0
    }
    versions = [ordered]@{ powerShell = $PSVersionTable.PSVersion.ToString(); psScriptAnalyzer = $null }
    logPath = $null
    findings = [Collections.Generic.List[object]]::new()
    executionErrors = [Collections.Generic.List[object]]::new()
}
$counts = $summary.counts
$phase = 'validation'
$currentPath = $null

try {
    if ($PSVersionTable.PSVersion -lt [version]'7.7.1') {
        throw 'PowerShell 7.7.1 or later is required.'
    }
    if ($Check -notin 'Parse', 'Analyze', 'Both') {
        throw 'Select Parse, Analyze or Both using -Check.'
    }
    if (-not $Path.Count) {
        throw 'Select at least one PowerShell file using -Path.'
    }
    $selectedFiles = @(foreach ($currentPath in $Path) {
        $file = Get-Item -LiteralPath $currentPath
        if ($file -isnot [IO.FileInfo] -or $file.Extension -notin '.ps1', '.psm1', '.psd1') {
            throw "Not a PowerShell file: $currentPath"
        }
        $file.FullName
    })
    $selectedFiles = @($selectedFiles | Select-Object -Unique)
    $counts.selected = $selectedFiles.Count
    $currentPath = $null
    $parse = $Check -ne 'Analyze'
    $analyze = $Check -ne 'Parse'
    if ($analyze) {
        $phase = 'analyzer setup'
        $analyzer = Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Scope Local -PassThru
        $summary.versions.psScriptAnalyzer = $analyzer.Version.ToString()
        $analyzeFile = $analyzer.ExportedCommands['Invoke-ScriptAnalyzer']
        if (-not $analyzeFile) { throw 'PSScriptAnalyzer did not export Invoke-ScriptAnalyzer.' }
    }

    foreach ($currentPath in $selectedFiles) {
        $fileComplete = $true
        if ($parse) {
            try {
                # Read explicitly so an I/O failure is not counted as a syntax finding.
                $source = [IO.File]::ReadAllText($currentPath)
                $tokens = $null
                $parseErrors = $null
                $null = [System.Management.Automation.Language.Parser]::ParseInput(
                    $source, $currentPath, [ref]$tokens, [ref]$parseErrors
                )
                foreach ($diagnostic in $parseErrors) {
                    $summary.findings.Add([ordered]@{
                        check = 'Parse'; path = $currentPath; line = $diagnostic.Extent.StartLineNumber
                        rule = $diagnostic.ErrorId; severity = 'Error'; message = $diagnostic.Message
                    })
                    $counts.parseErrors++
                }
                $counts.parsed++
            }
            catch {
                $fileComplete = $false
                $summary.executionErrors.Add([ordered]@{
                    check = 'Parse'; path = $currentPath; message = $_.Exception.Message
                })
            }
        }
        if ($analyze) {
            try {
                # -Path accepts a single string, not an array.
                $diagnostics = & $analyzeFile -Path $currentPath -ErrorAction Stop |
                    Sort-Object -Property Line, Severity, RuleName, Message -CaseSensitive
                foreach ($diagnostic in $diagnostics) {
                    $severity = [string]$diagnostic.Severity
                    switch ($severity) {
                        'Error' { $counts.analyzerErrors++ }
                        'Warning' { $counts.analyzerWarnings++ }
                        'Information' { $counts.analyzerInformation++ }
                        'ParseError' { $counts.analyzerErrors++ }
                        default { throw "Unexpected analyzer severity: '$severity'." }
                    }
                    $summary.findings.Add([ordered]@{
                        check = 'Analyze'; path = $currentPath; line = $diagnostic.Line
                        rule = $diagnostic.RuleName; severity = $severity; message = $diagnostic.Message
                    })
                }
                $counts.analyzed++
            }
            catch {
                $fileComplete = $false
                $summary.executionErrors.Add([ordered]@{
                    check = 'Analyze'; path = $currentPath; message = $_.Exception.Message
                })
            }
        }
        if ($fileComplete) { $counts.checked++ }
    }

    if ($counts.checked -ne $counts.selected) {
        $summary.outcome = 'execution-error'
        $summary.exitCode = 2
    }
    elseif ($summary.findings.Count) {
        $summary.outcome = 'findings'
        $summary.exitCode = 1
    }
    else {
        $summary.outcome = 'passed'
        $summary.exitCode = 0
    }
}
catch {
    $summary.executionErrors.Add([ordered]@{
        check = $phase; path = $currentPath; message = $_.Exception.Message
    })
}
$summary | ConvertTo-Json -Depth 5 -Compress
exit $summary.exitCode
