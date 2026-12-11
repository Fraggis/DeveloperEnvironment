#Requires -Version 7.7.1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($implementationModule in @(
    'ConfigurationManifest.psm1'
    'ConfigurationReceipt.psm1'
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

function Install-DEConfiguration {
    <#
    .SYNOPSIS
    Installs a manifest-driven configuration package into a Git worktree.

    .DESCRIPTION
    Resolves the selected manifest and its dependency graph from ConfigurationRoot, then validates
    every source, destination, existing object, receipt claim, and Git exclusion before changing the
    project. Destination paths are relative to the Git worktree root, even when ProjectPath names a
    subdirectory. Installation and receipt updates share one transaction with rollback for handled
    failures. Use -WhatIf to review the plan without modifying files.

    Copy-managed files are synchronized; symbolic links point to package sources and are not
    synchronized. Links cannot be adopted or replaced with -Force. Receipts use schema version 4
    only. Installation emits operation and summary information, not structured pipeline output.

    .PARAMETER ProjectPath
    Existing directory in the target Git worktree. It may be a subdirectory; installed destinations
    are still rooted at the worktree root.

    .PARAMETER ConfigurationRoot
    Existing directory containing immediate-child configuration packages and their manifests.
    Configuration names are discovered and validated from this root.

    .PARAMETER Configuration
    Unique package name declared by a manifest in ConfigurationRoot. Tab completion uses the same
    package discovery and validation rules as installation.

    .PARAMETER Force
    Allows adoption of an identical unowned regular file without rewriting it, or replacement of a
    different unowned regular file using a transaction backup. It never bypasses receipt ownership,
    tracked-file, destination, or reparse-point safety checks. Symbolic links cannot be adopted or
    replaced.

    .EXAMPLE
    Install-DEConfiguration -ProjectPath '<project>' -ConfigurationRoot '<configuration-root>' -Configuration Example -WhatIf

    Previews installation of Example and its dependencies.

    .EXAMPLE
    Install-DEConfiguration '<project>' '<configuration-root>' Example

    Installs Example using the project's Git worktree root for destinations.

    .OUTPUTS
    None. Progress, planned operations, conflicts, and transaction recovery warnings are reported
    through PowerShell information, error, and warning streams.

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/InstallationAndReceipts.md
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess to Invoke-ConfigurationPlan and forwards explicitly bound WhatIf and Confirm; another check would double-prompt.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([void])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$ProjectPath,
        [Parameter(Mandatory, Position = 1)][string]$ConfigurationRoot,
        [Parameter(Mandatory, Position = 2)][string]$Configuration,
        [switch]$Force
    )

    $plan = New-ConfigurationPlan -ProjectPath $ProjectPath -ConfigurationRoot $ConfigurationRoot `
        -Configuration $Configuration -Force:$Force
    $parameters = @{ Plan = $plan }
    if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
    if ($PSBoundParameters.ContainsKey('InformationAction')) {
        $parameters.InformationAction = $PSBoundParameters.InformationAction
    }
    Invoke-ConfigurationPlan @parameters
}

function Sync-DEConfiguration {
    <#
    .SYNOPSIS
    Synchronizes one installation or coordinates synchronization across discovered projects.

    .DESCRIPTION
    The Project parameter set synchronizes one installed configuration bidirectionally between
    receipt-owned copies and their recorded package sources. The Global parameter set discovers
    installations associated with a configuration root and coordinates source, destination, and receipt
    changes in one plan and transaction.

    Global Direction values are ToSource, ToDestinations, and All. Discovery honors ExcludePath,
    includes registered linked worktrees, and blocks on relevant discovery or ownership conflicts.
    A blocking conflict prevents all mutations. Both scopes support -WhatIf and -Confirm and use
    schema version 4 receipts only.

    Project scope does not add or remove files. It synchronizes regular copy-managed files only;
    symbolic-link-managed files are not synchronized. External changes, stale ownership, unsafe
    paths, and divergent concurrent edits are reported as conflicts rather than overwritten.
    Project scope has no structured pipeline output. Global scope returns its structured plan/result
    only when -PassThru is supplied. Use -Verbose to include individual already-current files and
    discovery details in the report.

    .PARAMETER ProjectPath
    Existing directory in the project Git worktree. It may be a subdirectory; this parameter selects
    project scope and destinations remain rooted at the worktree root.

    .PARAMETER ConfigurationRoot
    Configuration root used by the installation. By default it is resolved from receipt provenance.
    Supply it when the root has moved or to select it explicitly. Its filesystem identity is checked
    against the receipt. It is position 1 in both parameter sets.

    .PARAMETER Configuration
    Configuration name recorded by the project receipt. Required in project scope; project
    synchronization remains bidirectional and has no Direction option. Tab completion selects
    synchronizable installations using the bound ProjectPath and ConfigurationRoot. Global scope
    discovers installations automatically and has no Configuration selector.

    .PARAMETER ProjectSearchPath
    One or more existing directories recursively searched for Git worktrees. This parameter selects
    global scope and occupies position 0. Registered linked worktrees are also considered.

    .PARAMETER ExcludePath
    Directories below a ProjectSearchPath root omitted from recursive global discovery. Excluded and
    skipped paths are reported; relevant linked-worktree or discovery failures block the operation.

    .PARAMETER Direction
    Global synchronization direction: ToSource collects eligible project edits into package
    sources; ToDestinations distributes changed sources to unchanged destinations; All plans
    collection followed by distribution. Defaults to ToSource. Conflicts prevent unsafe writes.

    .PARAMETER PassThru
    Returns the structured global synchronization result, including discovery, proposals,
    conflicts, notes, failures, and planned/executed counts. Available only in global scope.

    .EXAMPLE
    Sync-DEConfiguration -ProjectPath '<project>' -ConfigurationRoot '<configuration-root>' -Configuration Example -WhatIf

    Previews bidirectional synchronization of one installed configuration.

    .EXAMPLE
    Sync-DEConfiguration -ProjectSearchPath '<projects-root>' -ConfigurationRoot '<configuration-root>' -Direction All -WhatIf -PassThru

    Previews coordinated global collection and distribution and returns the structured result.

    .EXAMPLE
    Sync-DEConfiguration '<projects-root>' '<configuration-root>' -Direction All -WhatIf -PassThru

    Uses the global positional order: ProjectSearchPath followed by ConfigurationRoot.

    .OUTPUTS
    Project scope: none. Global scope: a structured result object only when -PassThru is specified.

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/PerProjectSynchronization.md

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/GlobalSynchronization.md
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess to the project or global sync executor and forwards explicitly bound WhatIf and Confirm; another check would double-prompt.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium', DefaultParameterSetName = 'Project')]
    [OutputType([void], [pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Project', Position = 0)]
        [string]$ProjectPath,

        [Parameter(Mandatory, ParameterSetName = 'Global', Position = 0)]
        [string[]]$ProjectSearchPath,

        [Parameter(ParameterSetName = 'Project', Position = 1)]
        [Parameter(ParameterSetName = 'Global', Position = 1)]
        [string]$ConfigurationRoot,

        [Parameter(Mandatory, ParameterSetName = 'Project', Position = 2)]
        [string]$Configuration,

        [Parameter(ParameterSetName = 'Global')]
        [string[]]$ExcludePath = @(),

        [Parameter(ParameterSetName = 'Global')]
        [ValidateSet('ToSource', 'ToDestinations', 'All')]
        [string]$Direction = 'ToSource',

        [Parameter(ParameterSetName = 'Global')]
        [switch]$PassThru
    )

    if ($PSCmdlet.ParameterSetName -eq 'Project') {
        $parameters = @{
            ProjectPath = $ProjectPath
            Configuration = $Configuration
        }
        if ($PSBoundParameters.ContainsKey('ConfigurationRoot')) { $parameters.ConfigurationRoot = $ConfigurationRoot }
        if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
        if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
        if ($PSBoundParameters.ContainsKey('Verbose')) { $parameters.Verbose = $PSBoundParameters.Verbose }
        Invoke-ConfigurationSync @parameters
        return
    }

    $parameters = @{
        ProjectSearchPath = $ProjectSearchPath
        ExcludePath = $ExcludePath
        Direction = $Direction
        PassThru = $PassThru
    }
    if ($PSBoundParameters.ContainsKey('ConfigurationRoot')) { $parameters.ConfigurationRoot = $ConfigurationRoot }
    if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
    if ($PSBoundParameters.ContainsKey('Verbose')) { $parameters.Verbose = $PSBoundParameters.Verbose }
    Invoke-ConfigurationGlobalSync @parameters
}

function Uninstall-DEConfiguration {
    <#
    .SYNOPSIS
    Safely removes one or all receipt-owned configurations from a Git worktree.

    .DESCRIPTION
    Validates all selected receipts, object state, filesystem identity, shared claims, Git metadata,
    and marked exclude ownership before changing project files. If Configuration is omitted, all
    configurations recorded for ProjectPath are planned and uninstalled together. A project with no
    receipts is a safe no-op. The package repository is not required.

    Only receipt-owned resources with no remaining owner are removed. Modified or replaced objects,
    invalid receipts, conflicting claims, and unsafe paths stop the operation. Empty installer-created
    directories may be removed; pre-existing or nonempty directories are preserved. Validated
    symbolic links are removed as links without following their targets.

    File, exclude, and receipt changes use the uninstall transaction and are rolled back for handled
    failures. Post-commit cleanup warnings may retain backups for manual inspection. Use -WhatIf to
    preview; the command emits information messages, not structured pipeline output.

    .PARAMETER ProjectPath
    Existing directory in the target Git worktree. It may be a subdirectory; receipts and managed
    destinations are resolved relative to the worktree root.

    .PARAMETER Configuration
    Optional configuration name from the project's valid installation receipts. Tab completion is
    receipt-backed. Omit this parameter to uninstall all configurations in the project in one
    transaction; shared resources remain while any receipt still owns them.

    .EXAMPLE
    Uninstall-DEConfiguration -ProjectPath '<project>' -Configuration Example -WhatIf

    Previews removal of Example while preserving shared resources.

    .EXAMPLE
    Uninstall-DEConfiguration -ProjectPath '<project>' -Confirm:$false

    Removes every installed configuration from the project in one transaction.

    .OUTPUTS
    None. Removed or preserved resources, no-op outcomes, and recovery warnings are reported through
    PowerShell information and warning streams.

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/InstallationAndReceipts.md
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess to Invoke-ConfigurationUninstall and forwards explicitly bound WhatIf and Confirm; another check would double-prompt.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([void])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$ProjectPath,
        [Parameter(Position = 1)][string]$Configuration
    )

    $parameters = @{ ProjectPath = $ProjectPath }
    if ($PSBoundParameters.ContainsKey('Configuration')) { $parameters.Configuration = $Configuration }
    if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
    Invoke-ConfigurationUninstall @parameters
}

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

    foreach ($globalParameter in @('ProjectSearchPath', 'ExcludePath', 'Direction', 'PassThru')) {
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
        try {
            $plan = Get-ConfigurationSyncPlan -ProjectPath $projectRoot `
                -ConfigurationRoot $configurationRoot -Configuration $receipt.Configuration
        }
        catch {
            if ($_.Exception.Message -match '^(Configuration |ConfigurationRoot|Package |Invalid configuration manifest|Receipt |Provider |Dependency destination conflict|Destination |A shared receipt)') {
                continue
            }
            throw
        }
        if (@($plan.Entries | Where-Object Action -eq 'Conflict').Count -gt 0 -or
            @($plan.Entries | Where-Object Action -in @('Unchanged', 'ToProject', 'ToSource')).Count -eq 0) {
            continue
        }
        [Management.Automation.CompletionResult]::new(
            $receipt.Configuration, $receipt.Configuration,
            [Management.Automation.CompletionResultType]::ParameterValue, $receipt.Configuration
        )
    }
}

Export-ModuleMember -Function Install-DEConfiguration, Sync-DEConfiguration, Uninstall-DEConfiguration
