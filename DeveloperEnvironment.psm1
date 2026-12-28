#Requires -Version 7.7.1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Scripts\InstallerSafety.ps1')
. (Join-Path $PSScriptRoot 'Scripts\ConfigurationPresentation.ps1')

foreach ($implementationModule in @(
    'ConfigurationManifest.psm1'
    'ConfigurationReceipt.psm1'
    'ConfigurationUserScope.psm1'
    'ConfigurationPlan.psm1'
    'ConfigurationExecution.psm1'
    'ConfigurationSync.psm1'
)) {
    $implementationPath = Join-Path $PSScriptRoot (Join-Path 'Modules' $implementationModule)
    if (-not (Test-Path -LiteralPath $implementationPath -PathType Leaf)) {
        throw "Required DeveloperEnvironment implementation module was not found: $implementationPath"
    }
    Import-Module -Name $implementationPath -Scope Local -ErrorAction Stop
}

. (Join-Path $PSScriptRoot 'Public\Get-DEEngineeringPreflight.ps1')
. (Join-Path $PSScriptRoot 'Public\Install-DEConfiguration.ps1')
. (Join-Path $PSScriptRoot 'Public\Sync-DEConfiguration.ps1')
. (Join-Path $PSScriptRoot 'Public\Uninstall-DEConfiguration.ps1')

Register-ArgumentCompleter -CommandName Install-DEConfiguration -ParameterName Configuration -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)

    if (-not $fakeBoundParameters.ContainsKey('ConfigurationRoot')) { return }
    $root = [string]$fakeBoundParameters['ConfigurationRoot']
    if ([string]::IsNullOrWhiteSpace($root) -or
        -not (Test-Path -LiteralPath $root -PathType Container)) { return }
    try {
        $names = Get-ConfigurationManifestName -ConfigurationRoot $root -ErrorAction Stop
    }
    catch {
        if ($_.Exception.Message -match '^(ConfigurationRoot|Package |Configuration |Invalid configuration manifest)') {
            return
        }
        throw
    }
    foreach ($name in $names) {
        if ($name.StartsWith([string]$wordToComplete, [StringComparison]::OrdinalIgnoreCase)) {
            [Management.Automation.CompletionResult]::new(
                $name, $name, [Management.Automation.CompletionResultType]::ParameterValue, $name
            )
        }
    }
}

Register-ArgumentCompleter -CommandName Uninstall-DEConfiguration -ParameterName Configuration -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)

    if (-not $fakeBoundParameters.ContainsKey('ProjectPath')) { return }
    $projectPath = [string]$fakeBoundParameters['ProjectPath']
    if ([string]::IsNullOrWhiteSpace($projectPath) -or
        -not (Test-Path -LiteralPath $projectPath -PathType Container)) { return }
    try {
        $gitRoot = @(& git -C $projectPath rev-parse --show-toplevel 2>$null)
        if ($LASTEXITCODE -ne 0 -or $gitRoot.Count -ne 1 -or [string]::IsNullOrWhiteSpace($gitRoot[0])) {
            return
        }
        $projectRoot = [IO.Path]::GetFullPath($gitRoot[0])
        $receipts = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot)
    }
    catch {
        if ($_.Exception.Message -match '^(Project directory|Git command failed|Invalid receipt|Receipt |Unexpected item in receipt directory|Receipt ownership conflict)') {
            return
        }
        throw
    }
    foreach ($receipt in $receipts) {
        try {
            Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $projectRoot -AllowMissing
        }
        catch {
            if ($_.Exception.Message -match '^Receipt conflict:') { continue }
            throw
        }
        if ($receipt.Configuration.StartsWith([string]$wordToComplete, [StringComparison]::OrdinalIgnoreCase)) {
            [Management.Automation.CompletionResult]::new(
                $receipt.Configuration, $receipt.Configuration,
                [Management.Automation.CompletionResultType]::ParameterValue, $receipt.Configuration
            )
        }
    }
}

Register-ArgumentCompleter -CommandName Sync-DEConfiguration -ParameterName Configuration -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)

    foreach ($globalParameter in @('ProjectSearchPath', 'ExcludePath', 'PassThru')) {
        if ($fakeBoundParameters.ContainsKey($globalParameter)) { return }
    }
    foreach ($contextParameter in @('ProjectPath', 'ConfigurationRoot')) {
        if (-not $fakeBoundParameters.ContainsKey($contextParameter)) { return }
        $contextPath = [string]$fakeBoundParameters[$contextParameter]
        if ([string]::IsNullOrWhiteSpace($contextPath) -or
            -not (Test-Path -LiteralPath $contextPath -PathType Container)) { return }
    }
    $projectPath = Convert-Path -LiteralPath ([string]$fakeBoundParameters['ProjectPath'])
    $configurationRoot = Convert-Path -LiteralPath ([string]$fakeBoundParameters['ConfigurationRoot'])
    try {
        $gitRoot = @(& git -C $projectPath rev-parse --show-toplevel 2>$null)
        if ($LASTEXITCODE -ne 0 -or $gitRoot.Count -ne 1 -or [string]::IsNullOrWhiteSpace($gitRoot[0])) {
            return
        }
        $projectRoot = [IO.Path]::GetFullPath($gitRoot[0])
        $origin = Get-ConfigurationRootOrigin -ConfigurationRoot $configurationRoot
        $receipts = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot)
    }
    catch {
        if ($_.Exception.Message -match '^(Configuration root|Invalid receipt|Receipt |Unexpected item in receipt directory|Receipt ownership conflict)') {
            return
        }
        throw
    }
    foreach ($receipt in $receipts | Sort-Object Configuration) {
        if (-not $receipt.Configuration.StartsWith([string]$wordToComplete, [StringComparison]::OrdinalIgnoreCase) -or
            $receipt.ConfigurationRoot.Identity -cne $origin.identity) { continue }
        $published = @($receipt.Files | Where-Object Published).Count -gt 0
        $hasDirection = $fakeBoundParameters.ContainsKey('Direction')
        if ($hasDirection -and (-not $published -or $fakeBoundParameters['Direction'] -ne 'ToDestinations')) { continue }
        try {
            $plan = if ($published) {
                New-ConfigurationPlan -ProjectPath $projectRoot -ConfigurationRoot $configurationRoot `
                    -Configuration $receipt.Configuration -EnableProjectV2 -RefreshPublication
            }
            else {
                Get-ConfigurationSyncPlan -ProjectPath $projectRoot `
                    -ConfigurationRoot $configurationRoot -Configuration $receipt.Configuration
            }
        }
        catch {
            if ($_.Exception.Message -match '^(Configuration |ConfigurationRoot|Package |Invalid configuration manifest|Receipt |Provider |Dependency destination conflict|Destination |A shared receipt|Cannot publish |Managed section conflict)') {
                continue
            }
            throw
        }
        if (-not $published -and (@($plan.Entries | Where-Object Action -eq 'Conflict').Count -gt 0 -or
            @($plan.Entries | Where-Object Action -in @('Unchanged', 'ToProject', 'ToSource')).Count -eq 0)) {
            continue
        }
        [Management.Automation.CompletionResult]::new(
            $receipt.Configuration, $receipt.Configuration,
            [Management.Automation.CompletionResultType]::ParameterValue, $receipt.Configuration
        )
    }
}

Export-ModuleMember -Function Get-DEEngineeringPreflight, Install-DEConfiguration, Sync-DEConfiguration, Uninstall-DEConfiguration
