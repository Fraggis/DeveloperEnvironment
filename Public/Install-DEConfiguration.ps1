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
