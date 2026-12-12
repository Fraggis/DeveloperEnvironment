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
