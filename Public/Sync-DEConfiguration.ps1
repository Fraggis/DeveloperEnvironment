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
    A blocking conflict prevents all mutations. Both scopes support -WhatIf and -Confirm.
    Global synchronization does not process published installations; use project scope for them.

    Project scope does not add or remove files. Personal copies synchronize bidirectionally.
    Published copies and managed sections synchronize only from their authoritative sources to
    the project. Local edits to published content are never collected. Symbolic links are not
    synchronized. Unsafe paths, stale ownership and divergent changes are reported as conflicts.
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
    Configuration name recorded by the project receipt. Required in project scope. Personal
    synchronization is bidirectional; published files synchronize to the project only. Tab completion selects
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
    For a published project configuration, omit Direction or use ToDestinations. ToSource and
    All are not supported. Explicit ToDestinations can recover an interrupted refresh for the
    selected configuration in this worktree. It does not recover unrelated transactions.
    For a personal project configuration, omit Direction.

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

        [Parameter(ParameterSetName = 'Project')]
        [Parameter(ParameterSetName = 'Global')]
        [ValidateSet('ToSource', 'ToDestinations', 'All')]
        [string]$Direction = 'ToSource',

        [Parameter(ParameterSetName = 'Global')]
        [switch]$PassThru
    )

    if ($PSCmdlet.ParameterSetName -eq 'Project') {
        if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
            throw "Project directory does not exist: $ProjectPath"
        }
        $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
        $pending = @(Get-PendingProjectJournal -Root $root)
        if ($pending.Count) {
            $refresh = $pending[0].PublicationRefresh
            if ($Direction -ne 'ToDestinations' -or $pending.Count -ne 1 -or $pending[0].Root -ine $root -or
                -not $refresh -or $refresh.Configuration -ine $Configuration) {
                throw "Pending installation recovery at '$($pending[0].Path)' is not attributable to the selected publication refresh. Use the existing install or uninstall recovery workflow in its owning worktree before retrying."
            }
            if ($PSBoundParameters.ContainsKey('ConfigurationRoot') -and
                (Get-ConfigurationRootOrigin $ConfigurationRoot).Identity -cne $refresh.SourceIdentity) {
                throw 'The specified configuration root does not match the pending publication refresh. No recovery was performed.'
            }
            if (-not $PSCmdlet.ShouldProcess($root, "Recover pending publication refresh for $Configuration")) {
                Write-Information 'Pending project recovery; no synchronization was performed.' -InformationAction Continue
                return
            }
            $outcome = Repair-ProjectInstallation -Root $root -Id $pending[0].Id
            Write-Information "Pending project recovery: $outcome" -InformationAction Continue
            if ($outcome -eq 'Committed') { return }
            Assert-NoPendingProjectJournal -Root $root
        }
        $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root)
        $published = @(foreach ($installed in $catalog) {
            if ($installed.Configuration -ieq $Configuration -and $installed.Files.Where({ $_.Published }, 'First').Count) {
                $installed
            }
        })
        if ($published.Count) {
            if ($published.Count -ne 1) { throw "Ambiguous publication for '$Configuration'." }
            if ($PSBoundParameters.ContainsKey('Direction') -and $Direction -ne 'ToDestinations') {
                throw 'Published files synchronize only to the project. Use -Direction ToDestinations or omit -Direction.'
            }
            if (-not $PSBoundParameters.ContainsKey('ConfigurationRoot')) {
                $ConfigurationRoot = $published[0].ConfigurationRoot.Path
            }
            $plan = New-ConfigurationPlan -ProjectPath $root -ConfigurationRoot $ConfigurationRoot `
                -Configuration $Configuration -EnableProjectV2 -RefreshPublication
            if ($plan.Receipt.Path -ne $published[0].Path -or $plan.ReceiptPath -ne $published[0].Path) {
                throw 'The published installation address changed. Review the package mapping before synchronization.'
            }
            $plan | Add-Member -NotePropertyName InstallationId -NotePropertyValue $plan.Receipt.InstallationId
            if (-not (Test-ProjectInstallationJournalCapability -Plan $plan)) {
                throw 'Publication synchronization requires a worktree and Git metadata within the verified NTFS recovery envelope.'
            }
            $InformationPreference = if ($PSBoundParameters.ContainsKey('InformationAction')) { $InformationPreference } else { 'Continue' }
            $reportEntries = @(Get-InstallReportEntry -Plan $plan)
            Write-Information 'Published configuration synchronization (to project):'
            Write-InstallConfigurationFileTree -Entries $reportEntries
            $hasChanges = @($plan.Entries | Where-Object { $_.Action -ne 'Unchanged' -or $_.ReceiptMetadataChanged }).Count -gt 0
            if (-not $hasChanges) {
                Write-Information 'Published files are already current.'
                return
            }
            if ($PSCmdlet.ShouldProcess($root, "Synchronize published files for $Configuration")) {
                Invoke-DurableProjectInstallation -Plan $plan -PublicationRefresh
                Write-Information "Published files synchronized for '$Configuration'."
            }
            return
        }
        if ($PSBoundParameters.ContainsKey('Direction')) {
            throw 'Single-project -Direction is available only for published configurations. Omit it for personal synchronization.'
        }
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
