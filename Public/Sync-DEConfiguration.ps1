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
