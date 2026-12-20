<#
.SYNOPSIS
Runs explicitly selected Pester files sequentially in a fresh PowerShell process.
.PARAMETER TestPath
Literal paths to individual *.Tests.ps1 files, relative to the caller or absolute.
.OUTPUTS
System.String. One JSON result; detailed output is retained in a temporary log.
.DESCRIPTION
Exit codes: 0 passed, 1 failed, 2 execution-error, 3 blocked. A blocked run
includes a selection with an empty file, even if another file passes.
If the worker terminates unexpectedly, its nonzero exit code is preserved.
.EXAMPLE
.\Build\Invoke-PesterVerification.ps1 -TestPath @('.\Tests\ExampleConfigurations.Tests.ps1')
#>
[CmdletBinding(DefaultParameterSetName = 'Launch')]
[OutputType([string])]
param(
    [Parameter(ParameterSetName = 'Launch', Position = 0)]
    [string[]]$TestPath = @(),

    [Parameter(Mandatory, ParameterSetName = 'Worker', DontShow)]
    [string]$WorkerRequest
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$timer = [Diagnostics.Stopwatch]::StartNew()
$summary = [ordered]@{
    outcome = 'blocked'
    exitCode = 3
    counts = [ordered]@{ discovered = 0; passed = 0; failed = 0; skipped = 0; notRun = 0 }
    durationSeconds = 0
    versions = [ordered]@{ powerShell = $PSVersionTable.PSVersion.ToString(); pester = $null }
    logPath = $null
    files = @()
    skips = @()
    failures = @()
    executionErrors = @()
}

function Get-VerificationDiagnostic {
    param($Item, $Record, [switch]$TestFailure)

    $scriptBlock = $Item.ScriptBlock
    $extent = $scriptBlock.Ast.Extent
    $invocation = $Record.InvocationInfo
    $identity = $Item.ExpandedPath
    if (-not $identity) { $identity = $Item.Name }
    if (-not $identity) { $identity = [string]$Item.Item }
    $path = $invocation.ScriptName
    $line = $invocation.ScriptLineNumber
    # Assertion errors can originate inside Pester's Should implementation.
    # Use the test definition for navigation; the stack retains the call site.
    if (($TestFailure -or -not $path) -and $extent.File) {
        $path = $extent.File
        $line = $extent.StartLineNumber
    }
    [ordered]@{
        name = $identity
        path = $path
        line = $line
        message = $Record.Exception.Message
        stackTrace = $Record.ScriptStackTrace
    }
}

if ($PSCmdlet.ParameterSetName -eq 'Worker') {
    $request = Get-Content -LiteralPath $WorkerRequest -Raw | ConvertFrom-Json
    $summary.logPath = $request.logPath
    $summary.files = @(foreach ($path in $request.testPaths) {
        [ordered]@{ path = $path; discovered = $null }
    })
    try {
        if ($PSVersionTable.PSVersion -lt [version]'7.7.1') {
            throw 'PowerShell 7.7.1 or later is required.'
        }
        Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion '6.*'
        $summary.versions.pester = (Get-Module Pester).Version.ToString()
        $summary.outcome = 'execution-error'
        $summary.exitCode = 2

        Set-Location -LiteralPath (Split-Path -Parent $WorkerRequest)
        $configuration = New-PesterConfiguration
        # A fresh configuration keeps Pester's default sequential mode and
        # leaves exit handling to the launcher, even when discovery fails.
        $configuration.Run.Path = @($request.testPaths | ForEach-Object {
            [WildcardPattern]::Escape($_)
        })
        $configuration.Run.PassThru = $true
        $configuration.Output.Verbosity = 'Detailed'
        $configuration.Output.RenderMode = 'Plaintext'
        $result = Invoke-Pester -Configuration $configuration

        $summary.counts = [ordered]@{
            discovered = $result.TotalCount
            passed = $result.PassedCount
            failed = $result.FailedCount
            skipped = $result.SkippedCount
            notRun = $result.NotRunCount
        }
        $containersByPath = [Collections.Generic.Dictionary[string, object]]::new(
            [StringComparer]::Ordinal
        )
        foreach ($container in $result.Containers) {
            $containerPath = if ($container.Item -is [IO.FileInfo]) { $container.Item.FullName } else { [string]$container.Item }
            $containersByPath[$containerPath] = $container
        }
        foreach ($file in $summary.files) {
            if ($containersByPath.ContainsKey($file.path)) {
                $file.discovered = $containersByPath[$file.path].TotalCount
            }
        }
        $skippedReasons = foreach ($test in $result.Skipped) {
            $reasons = $test.ErrorRecord | ForEach-Object { $_.Exception.Message } |
                Where-Object { $_ } | Select-Object -Unique
            [pscustomobject]@{ reason = if ($reasons) { $reasons -join [Environment]::NewLine } }
        }
        $summary.skips = @(foreach ($group in ($skippedReasons | Group-Object -Property reason -CaseSensitive)) {
            [ordered]@{ reason = $group.Group[0].reason; count = $group.Count }
        })
        $summary.failures = @(foreach ($test in $result.Failed) {
            foreach ($record in $test.ErrorRecord) {
                Get-VerificationDiagnostic -Item $test -Record $record -TestFailure
            }
        })
        $summary.executionErrors = @(foreach ($item in @($result.FailedContainers) + @($result.FailedBlocks)) {
            foreach ($record in $item.ErrorRecord) {
                Get-VerificationDiagnostic -Item $item -Record $record
            }
        })
        $missingFiles = @($summary.files | Where-Object { $null -eq $_.discovered })
        $emptyFiles = @($summary.files | Where-Object { $_.discovered -eq 0 })
        foreach ($file in $missingFiles) {
            $summary.executionErrors += @{ path = $file.path; message = 'Pester did not return a result for the selected file.' }
        }
        foreach ($file in $emptyFiles) {
            $summary.executionErrors += @{ path = $file.path; message = 'No tests discovered in the selected file.' }
        }
        if ($result.FailedContainersCount -gt 0 -or $result.FailedBlocksCount -gt 0 -or $missingFiles.Count) {
            $summary.outcome = 'execution-error'
            $summary.exitCode = 2
        }
        elseif ($result.FailedCount -gt 0) {
            $summary.outcome = 'failed'
            $summary.exitCode = 1
        }
        elseif ($emptyFiles.Count -or ($result.PassedCount -eq 0 -and $result.NotRunCount -eq 0)) {
            $summary.outcome = 'blocked'
            $summary.exitCode = 3
            if (-not $emptyFiles.Count) {
                $summary.executionErrors = @(@{ message = 'No tests executed.' })
            }
        }
        elseif ($result.Result -eq 'Passed' -and $result.NotRunCount -eq 0 -and $result.PassedCount -gt 0) {
            $summary.outcome = 'passed'
            $summary.exitCode = 0
        }
        else {
            $summary.executionErrors = @(@{ message = "Pester did not complete successfully: $($result.Result)." })
        }
    }
    catch {
        $summary.executionErrors = @(Get-VerificationDiagnostic -Record $_)
        Write-Output ($_ | Out-String)
    }
    $summary.durationSeconds = $timer.Elapsed.TotalSeconds
    $summary | ConvertTo-Json -Depth 8 -Compress | Set-Content -LiteralPath $request.resultPath -Encoding utf8
    exit $summary.exitCode
}

try {
    if ($PSVersionTable.PSVersion -lt [version]'7.7.1') {
        throw 'PowerShell 7.7.1 or later is required.'
    }
    if (-not $TestPath.Count) {
        throw 'Select at least one Pester test file using -TestPath.'
    }
    $selectedFiles = @(foreach ($path in $TestPath) {
        $file = Get-Item -LiteralPath $path
        if ($file -isnot [IO.FileInfo] -or $file.Name -notlike '*.Tests.ps1') {
            throw "Not a Pester test file: $path"
        }
        $file.FullName
    })
    $selectedFiles = @($selectedFiles | Select-Object -Unique)
    $summary.files = @(foreach ($path in $selectedFiles) {
        [ordered]@{ path = $path; discovered = $null }
    })
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    $relativeTemp = [IO.Path]::GetRelativePath($repositoryRoot, $tempRoot)
    if (-not [IO.Path]::IsPathRooted($relativeTemp) -and $relativeTemp -ne '..' -and
        -not $relativeTemp.StartsWith('..' + [IO.Path]::DirectorySeparatorChar)) {
        throw 'The system temporary directory must be outside the repository working tree.'
    }
    $runDirectory = Join-Path $tempRoot ('DeveloperEnvironment-pester-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $runDirectory
    $requestPath = Join-Path $runDirectory 'request.json'
    $resultPath = Join-Path $runDirectory 'result.json'
    $summary.logPath = Join-Path $runDirectory 'pester.log'
    @{
        testPaths = $selectedFiles
        resultPath = $resultPath
        logPath = $summary.logPath
    } | ConvertTo-Json -Compress | Set-Content -LiteralPath $requestPath -Encoding utf8

    $summary.outcome = 'execution-error'
    $summary.exitCode = 2
    $executableName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    $executable = Join-Path $PSHOME $executableName
    & $executable -NoLogo -NoProfile -NonInteractive -File $PSCommandPath -WorkerRequest $requestPath *> $summary.logPath
    $workerExit = $LASTEXITCODE
    if ($workerExit -ne 0) { $summary.exitCode = $workerExit }
    if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
        throw "The Pester worker exited without a structured result (exit $workerExit)."
    }
    $workerResult = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json -AsHashtable
    if ($workerResult.exitCode -ne $workerExit) {
        throw "The Pester worker result did not match its process exit code ($workerExit)."
    }
    $summary = $workerResult
}
catch {
    $summary.executionErrors = @(Get-VerificationDiagnostic -Record $_)
}
$summary.durationSeconds = $timer.Elapsed.TotalSeconds
$summary | ConvertTo-Json -Depth 8 -Compress
exit $summary.exitCode
