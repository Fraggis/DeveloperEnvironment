#Requires -Version 7.1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$implementationModules = @(
    'ConfigurationPlan.psm1'
    'ConfigurationExecution.psm1'
    'ConfigurationSync.psm1'
)

foreach ($implementationModule in $implementationModules) {
    $implementationPath = Join-Path $PSScriptRoot (Join-Path 'Modules' $implementationModule)
    if (-not (Test-Path -LiteralPath $implementationPath -PathType Leaf)) {
        throw "Required DeveloperEnvironment implementation module was not found: $implementationPath"
    }

    Import-Module -Name $implementationPath -Scope Local -ErrorAction Stop
}

function Install-Configuration {
    <#
    .SYNOPSIS
    Installs a configuration package into a Git worktree.

    .DESCRIPTION
    Resolves the selected package and its dependencies from ConfigurationRoot, validates the combined
    installation plan, and transactionally installs its copies and symbolic links into ProjectPath.
    Installation is distinct from synchronization: it establishes receipt-backed ownership and does
    not merge later edits. Use -WhatIf to review planned operations before applying them.

    Existing package files and destination paths are validated before mutation. Dependencies are
    resolved recursively from the same configuration root. Identical shared destinations can have
    multiple owners only when their content and deployment method agree.
    This command has one parameter set: __AllParameterSets.

    .PARAMETER ProjectPath
    Existing directory in the target Git worktree, or the worktree root itself. Installation
    destinations are relative to the worktree root. The installer currently requires Windows,
    PowerShell 7.1 or later, Git, and reliable filesystem object identities.

    .PARAMETER ConfigurationRoot
    Existing directory containing configuration package directories and their manifests. This is
    independent of the DeveloperEnvironment module location and may be outside a Git repository.

    .PARAMETER Configuration
    Package name as declared by its manifest. Matching is case-insensitive and the name must resolve
    uniquely within ConfigurationRoot.

    .PARAMETER Force
    Adopts an identical unowned regular file without rewriting it, or allows safe replacement of a
    different unowned regular file using a temporary backup. Does not bypass ownership checks and
    cannot replace or adopt a symbolic link or other reparse point.

    .PARAMETER WhatIf
    Shows the resolved installation plan without changing files, receipts, backups, or Git exclusions.

    .PARAMETER Confirm
    Prompts before executing the transactional installation. Use -Confirm:$false to suppress prompts.

    .INPUTS
    None. Values are supplied through parameters.

    .OUTPUTS
    None
    Writes the resolved operations and an installation summary to the host; it does not return
    pipeline output or a structured result object.

    .NOTES
    Receipt versions 2 and 3 remain supported for per-project operations but do not record
    configuration-root provenance. Version 4 receipts are required for global synchronization.
    Symbolic links point to source files in the configuration package and break if those files move
    or become unavailable. See the installation and receipt documentation for transaction and
    recovery limitations.

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/InstallationAndReceipts.md

    .EXAMPLE
    Install-Configuration -ProjectPath '<project-directory>' `
        -ConfigurationRoot '<configuration-repository-directory>' `
        -Configuration 'LLVM' -WhatIf

    Previews the combined installation plan for LLVM and its dependencies.

    .EXAMPLE
    Install-Configuration -ProjectPath '<project-directory>' `
        -ConfigurationRoot '<configuration-repository-directory>' `
        -Configuration 'LLVM' -Force -Confirm:$false

    Installs LLVM, allowing the documented safe adoption or replacement of unowned regular files.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration,
        [switch]$Force
    )

    $plan = New-ConfigurationPlan -ProjectPath $ProjectPath -ConfigurationRoot $ConfigurationRoot `
        -Configuration $Configuration -Force:$Force
    $parameters = @{ Plan = $plan }
    if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
    Invoke-ConfigurationPlan @parameters
}

function Sync-Configuration {
    <#
    .SYNOPSIS
    Synchronizes receipt-owned configuration files between a project and their package sources.

    .DESCRIPTION
    Compares each eligible regular copy against its receipt's SHA-256 baseline and transfers a
    one-sided change to the other side. Identical two-sided changes advance the baseline; divergent
    two-sided changes and missing files are reported as conflicts and are not resolved automatically.
    This command is bidirectional and applies only to files owned by the selected configuration
    receipt. It does not install new files, remove files, or stage or commit Git changes.

    Dependency files use their recorded provider package and source-relative provenance. Shared
    sources are synchronized once and affected receipt baselines are updated transactionally.
    This command has one parameter set: __AllParameterSets.

    .PARAMETER ProjectPath
    Existing directory in the target Git worktree, or the worktree root itself.

    .PARAMETER ConfigurationRoot
    Existing configuration root from which the selected installation was made. Receipt provenance
    and package declarations are validated before synchronization.

    .PARAMETER Configuration
    Configuration name recorded by the installation receipt; matching is case-insensitive.

    .PARAMETER WhatIf
    Displays the complete synchronization plan without changing source files, project files, or
    receipts.

    .PARAMETER Confirm
    Prompts before executing synchronization. Use -Confirm:$false to suppress prompts.

    .INPUTS
    None. Values are supplied through parameters.

    .OUTPUTS
    None
    Writes a synchronization report through the information/host streams; no pipeline output or
    structured result is returned by this per-project command.

    .NOTES
    Requires Windows, PowerShell 7.1 or later, Git, reliable filesystem object identities, and a
    version 2, 3, or 4 receipt. Symbolic-link-managed files and unsafe reparse-point paths are not
    synchronized. Handled failures roll back project, source, and receipt changes; process
    interruption, concurrent changes, or failed rollback can require manual recovery.

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/PerProjectSynchronization.md

    .EXAMPLE
    Sync-Configuration -ProjectPath '<project-directory>' `
        -ConfigurationRoot '<configuration-repository-directory>' `
        -Configuration 'LLVM' -WhatIf

    Previews changes that would synchronize the selected installation in either direction.

    .EXAMPLE
    Sync-Configuration -ProjectPath '<project-directory>' `
        -ConfigurationRoot '<configuration-repository-directory>' `
        -Configuration 'LLVM' -Confirm:$false

    Synchronizes eligible receipt-owned files and updates affected baselines transactionally.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration
    )

    $parameters = @{
        ProjectPath = $ProjectPath
        ConfigurationRoot = $ConfigurationRoot
        Configuration = $Configuration
    }
    if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
    Invoke-ConfigurationSync @parameters
}

function Sync-AllConfigurations {
    <#
    .SYNOPSIS
    Synchronizes every discovered installation associated with one configuration root.

    .DESCRIPTION
    Discovers receipt-bearing Git worktrees and coordinates changes across the selected root's
    installations as one plan and transaction. Discovery and receipt provenance are validated before
    mutation. The operation blocks as a whole when conflicts are found; it never chooses a winner
    based on discovery order.

    ToSource collects destination edits into package sources. ToDestinations distributes changed
    package sources to destinations that still match their baseline. All collects first and then
    distributes the collected result in one coordinated plan. The default is ToSource.
    This command has one parameter set: __AllParameterSets.

    .PARAMETER ConfigurationRoot
    Existing configuration root whose packages and installation receipts are synchronized.

    .PARAMETER ProjectSearchPath
    One or more existing directories to search recursively for Git worktrees. Repositories
    containing a search path and their registered linked worktrees are also considered. Symbolic
    links and junctions below a search path are not traversed.

    .PARAMETER ExcludePath
    Optional directories below a search path to omit from recursive discovery. Exclusions are
    reported, and discovery is marked incomplete when any paths are excluded or skipped.

    .PARAMETER Direction
    Synchronization direction: ToSource collects destination edits into sources; ToDestinations
    distributes source changes to unmodified destinations; All performs both in that order as one
    operation. Accepted values are ToSource, ToDestinations, and All. Default: ToSource.

    .PARAMETER PassThru
    Returns the structured global synchronization result, including discovery, proposals, conflicts,
    notes, failures, and planned and executed summary counts.

    .PARAMETER WhatIf
    Plans and reports the operation without changing sources, destinations, or receipts. Blocking
    conflicts still raise GlobalSynchronizationBlocked.

    .PARAMETER Confirm
    Prompts before executing a non-empty, conflict-free global transaction. Use -Confirm:$false to
    suppress prompts.

    .INPUTS
    None. Values are supplied through parameters.

    .OUTPUTS
    System.Management.Automation.PSCustomObject
    With -PassThru, returns a result with Status, Discovery, Projects, Collection, Distribution,
    BaselineUpdates, Conflicts, NotSynchronized, Notes, Failure, and Summary members. Without
    -PassThru, reports operations but does not return that result object.

    .NOTES
    Requires Windows, PowerShell 7.1 or later, Git, reliable filesystem identities, and version 4
    receipts with configuration-root provenance. Root identity, not package name or path alone,
    determines whether a receipt belongs to ConfigurationRoot. Symbolic-link-managed destinations
    are not synchronized. See the global synchronization and receipt compatibility documentation for
    discovery, conflict, and recovery details.

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/GlobalSynchronization.md

    .EXAMPLE
    Sync-AllConfigurations -ConfigurationRoot '<configuration-repository-directory>' `
        -ProjectSearchPath '<projects-directory>' -WhatIf -PassThru

    Previews the default ToSource collection and returns the structured discovery and plan.

    .EXAMPLE
    Sync-AllConfigurations -ConfigurationRoot '<configuration-repository-directory>' `
        -ProjectSearchPath @('<projects-directory>', '<worktrees-directory>') `
        -ExcludePath '<excluded-projects-directory>' -Direction ToDestinations -PassThru

    Distributes current package source changes to matching installations under both search roots.

    .EXAMPLE
    Sync-AllConfigurations -ConfigurationRoot '<configuration-repository-directory>' `
        -ProjectSearchPath '<projects-directory>' -Direction All -Confirm:$false -PassThru

    Collects destination changes and distributes the consolidated source state in one transaction.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string[]]$ProjectSearchPath,
        [string[]]$ExcludePath = @(),
        [ValidateSet('ToSource', 'ToDestinations', 'All')][string]$Direction = 'ToSource',
        [switch]$PassThru
    )

    $parameters = @{
        ConfigurationRoot = $ConfigurationRoot
        ProjectSearchPath = $ProjectSearchPath
        ExcludePath = $ExcludePath
        Direction = $Direction
        PassThru = $PassThru
    }
    if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
    Invoke-ConfigurationGlobalSync @parameters
}

function Uninstall-Configuration {
    <#
    .SYNOPSIS
    Safely removes one configuration's receipt-owned installation from a Git worktree.

    .DESCRIPTION
    Uses the selected configuration's receipt to validate managed object types, contents or link
    targets, and filesystem identities before removing anything. No configuration package or
    manifest is needed. Shared destinations remain while other receipts claim them. Missing objects
    are reported and skipped; modified or replaced objects and unsafe paths stop the operation.

    Installer-created directories are removed only when their recorded identities still match and
    they are empty. Pre-existing directories and nonempty directories are preserved. Git exclusions
    are retained because receipts do not prove exclusive ownership of those entries.
    This command has one parameter set: __AllParameterSets.

    .PARAMETER ProjectPath
    Existing directory in the target Git worktree, or the worktree root itself.

    .PARAMETER Configuration
    Configuration name recorded in the receipt; matching is case-insensitive.

    .PARAMETER WhatIf
    Reports what would be removed without changing project files, directories, or receipts.

    .PARAMETER Confirm
    Prompts before executing the transactional uninstall. Use -Confirm:$false to suppress prompts.

    .INPUTS
    None. Values are supplied through parameters.

    .OUTPUTS
    None
    Writes information about removal, preservation, and completion; it does not return pipeline
    output or a structured result object.

    .NOTES
    Requires Windows, PowerShell 7.1 or later, Git, reliable filesystem object identities, and a
    version 2, 3, or 4 receipt. Links are removed without following their targets. Handled failures are
    rolled back; process interruption or failed rollback may require manual recovery.

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment

    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/InstallationAndReceipts.md

    .EXAMPLE
    Uninstall-Configuration -ProjectPath '<project-directory>' `
        -Configuration 'LLVM' -WhatIf

    Previews removal of LLVM-owned objects while preserving objects with other owners.

    .EXAMPLE
    Uninstall-Configuration -ProjectPath '<project-directory>' `
        -Configuration 'LLVM' -Confirm:$false

    Removes the validated installation and its receipt without an interactive confirmation prompt.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$Configuration
    )

    $parameters = @{ ProjectPath = $ProjectPath; Configuration = $Configuration }
    if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
    if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
    Invoke-ConfigurationUninstall @parameters
}

Export-ModuleMember -Function Install-Configuration, Sync-Configuration, Sync-AllConfigurations, Uninstall-Configuration
