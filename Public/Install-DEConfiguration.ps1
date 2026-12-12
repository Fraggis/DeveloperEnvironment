function Write-InstallConfigurationSummary {
    param($Plan, [bool]$Planned)

    $installed = @($Plan.Entries | Where-Object Action -in @('CreateCopy', 'CreateSymbolicLink')).Count
    $updated = @($Plan.Entries | Where-Object Action -in @('ReplaceCopy', 'ReplaceWithSymbolicLink')).Count
    $adopted = @($Plan.Entries | Where-Object Action -eq 'AdoptCopy').Count
    $unchanged = @($Plan.Entries | Where-Object Action -eq 'Unchanged').Count
    $unmanaged = @($Plan.Entries | Where-Object {
        $_.Action -eq 'Unchanged' -and -not $_.ReceiptOwned -and @($_.SharedClaims).Count -eq 0
    }).Count
    $managed = $Plan.Entries.Count - $unmanaged
    $lines = @(
        $(if ($Planned) { 'Summary (planned; not executed):' } else { 'Summary:' })
        "  Installed: $installed"
        "  Updated:   $updated"
        "  Adopted:   $adopted"
        "  Unchanged: $unchanged"
        "  Managed:   $managed"
        "  Unmanaged: $unmanaged"
    )
    if (@($Plan.Entries | Where-Object {
        $_.Action -eq 'Unchanged' -and -not $_.ReceiptOwned -and
        @($_.SharedClaims).Count -eq 0 -and $_.InstallMode -eq 'Copy'
    }).Count -gt 0) {
        $lines += 'Use -Force to adopt identical existing files.'
    }
    Write-Information -MessageData ($lines -join [Environment]::NewLine)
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
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([void])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$ProjectPath,
        [Parameter(Mandatory, Position = 1)][string]$ConfigurationRoot,
        [Parameter(Mandatory, Position = 2)][string]$Configuration,
        [switch]$Force
    )

    $ErrorActionPreference = 'Stop'
    if (-not $PSBoundParameters.ContainsKey('InformationAction')) {
        $InformationPreference = 'Continue'
    }

    $plan = New-ConfigurationPlan -ProjectPath $ProjectPath -ConfigurationRoot $ConfigurationRoot `
        -Configuration $Configuration -Force:$Force
    Assert-ConfigurationPlanContract $plan
    $current = New-ConfigurationPlan -ProjectPath $plan.ProjectRoot `
        -ConfigurationRoot $plan.ConfigurationRoot -Configuration $plan.Configuration -Force:$plan.Force
    Assert-ConfigurationPlanContract $current
    if (($plan | ConvertTo-Json -Depth 20 -Compress) -cne
        ($current | ConvertTo-Json -Depth 20 -Compress)) {
        throw 'Configuration plan is stale or has been modified; create a new plan.'
    }
    $plan = $current

    Write-Information -MessageData "Configuration: $($plan.Configuration)"
    foreach ($directory in $plan.Directories) {
        Write-Information -MessageData "Create directory: $directory"
    }
    foreach ($directory in $plan.ExcludeDirectories) {
        Write-Information -MessageData "Create Git directory: $directory"
    }
    foreach ($entry in $plan.Entries) {
        $status = switch ($entry.Action) {
            { $_ -in @('CreateCopy', 'CreateSymbolicLink') } { 'Install' }
            { $_ -in @('ReplaceCopy', 'ReplaceWithSymbolicLink') } { 'Update' }
            'AdoptCopy' { 'Adopt' }
            'Unchanged' { 'Unchanged' }
            default { throw "Unknown configuration action: $($entry.Action)" }
        }
        $mode = $entry.InstallMode
        if ($entry.Action -eq 'Unchanged' -and -not $entry.ReceiptOwned -and
            @($entry.SharedClaims).Count -eq 0) { $mode += ', unmanaged' }
        elseif ($entry.Action -eq 'Unchanged' -and @($entry.SharedClaims).Count -gt 0) { $mode += ', shared' }
        Write-Information -MessageData "${status} [${mode}]: $($entry.SourcePath) -> $($entry.DestinationPath)"
    }
    foreach ($release in $plan.DependencyReleases) {
        if ($release.RemoveDestination) {
            Write-Information -MessageData "Release dependency claim and remove final file: $($release.Entry.Destination)"
        }
        else {
            $owners = @($release.RemainingClaims.Configuration | Sort-Object -Unique) -join ', '
            Write-Information -MessageData "Release dependency claim; preserve file required by: $owners ($($release.Entry.Destination))"
        }
    }
    foreach ($exclusion in $plan.ExclusionOutcomes) {
        $message = switch ($exclusion.Outcome) {
            'Add' { "Add Git exclusion: $($exclusion.Pattern) -> $($plan.ExcludePath)" }
            'Existing' { "Git exclusion already exists: $($exclusion.Pattern) -> $($plan.ExcludePath)" }
            'Covered' { "Git exclusion already covered: $($exclusion.Pattern)" }
        }
        Write-Information -MessageData $message
    }
    $originChanged = $false
    if ($null -ne $plan.Receipt) {
        $origin = Get-ConfigurationRootOrigin -ConfigurationRoot $plan.ConfigurationRoot
        $originChanged = $plan.Receipt.ConfigurationRoot.Identity -cne $origin.identity -or
            $plan.Receipt.ConfigurationRoot.Path -cne $origin.path
        if ($originChanged) {
            Write-Information -MessageData "Record configuration root in receipt: $($origin.path)"
        }
    }
    $hasChanges = @($plan.Entries | Where-Object Action -ne 'Unchanged').Count -gt 0 -or
        $plan.DependencyReleases.Count -gt 0 -or $plan.ExcludeChanged -or
        $null -eq $plan.Receipt -or $originChanged
    if (-not $hasChanges) {
        Assert-TransactionIgnored $plan
        Write-InstallConfigurationSummary -Plan $plan -Planned ([bool]$WhatIfPreference)
        return
    }
    if (-not $PSCmdlet.ShouldProcess($plan.ProjectRoot, "Install configuration $($plan.Configuration)")) {
        Write-InstallConfigurationSummary -Plan $plan -Planned $true
        return
    }

    Invoke-ConfigurationTransaction -Plan $plan
    Write-InstallConfigurationSummary -Plan $plan -Planned $false
}
