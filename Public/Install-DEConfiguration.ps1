function Write-InstallConfigurationSummary {
    param([object[]]$Entries, [bool]$Planned)

    $installed = @($Entries | Where-Object Action -in @('CreateCopy', 'CreateSymbolicLink', 'CreateManagedSection')).Count
    $updated = @($Entries | Where-Object Action -in @('ReplaceCopy', 'ReplaceWithSymbolicLink', 'InsertManagedSection', 'UpdateManagedSection')).Count
    $adopted = @($Entries | Where-Object Action -in @('AdoptCopy', 'AdoptManagedSection')).Count
    $unchanged = @($Entries | Where-Object Action -eq 'Unchanged').Count
    $unmanaged = @($Entries | Where-Object {
            $_.Action -eq 'Unchanged' -and -not $_.ReceiptOwned -and @($_.SharedClaims).Count -eq 0
        }).Count
    $removed = @($Entries | Where-Object Action -eq 'Remove').Count
    $managed = $Entries.Count - $unmanaged - $removed
    $heading = if ($Planned) { 'Summary (planned; not executed):' } else { 'Summary:' }
    Write-Information -MessageData $heading
    $rows = @(
        @{ Label = 'Installed'; Value = $installed }
        @{ Label = 'Updated'; Value = $updated }
        @{ Label = 'Adopted'; Value = $adopted }
        @{ Label = 'Unchanged'; Value = $unchanged }
        if ($removed) { @{ Label = 'Removed'; Value = $removed } }
        @{ Label = 'Managed'; Value = $managed }
        @{ Label = 'Unmanaged'; Value = $unmanaged }
    )
    Write-ConfigurationTreeRow -Rows $rows
    if (@($Entries | Where-Object {
                $_.Action -eq 'Unchanged' -and -not $_.ReceiptOwned -and
                @($_.SharedClaims).Count -eq 0 -and $_.InstallMode -eq 'Copy'
            }).Count -gt 0) {
        Write-Information -MessageData 'Use -Force to adopt identical existing files.'
    }
}

function Get-InstallReportEntry {
    param($Plan, $UserPlan)

    foreach ($scope in @('Project', 'User')) {
        $scopePlan = if ($scope -eq 'Project') { $Plan } else { $UserPlan }
        if (-not $scopePlan) { continue }
        $root = if ($scope -eq 'Project') { $scopePlan.ProjectRoot } else { $scopePlan.Root }
        foreach ($entry in $scopePlan.Entries) {
            $published = $scope -eq 'Project' -and $entry.Published
            [pscustomobject]@{
                Action = if ($published -and $entry.Action -eq 'Unchanged' -and -not $entry.ReceiptOwned) {
                    'AdoptManagedSection'
                }
                else { $entry.Action }
                InstallMode = if ($scope -eq 'Project' -and $entry.ManagedSection) { 'Managed section' } else { $entry.InstallMode }
                Published = $published
                ReceiptOwned = $entry.ReceiptOwned
                SharedClaims = $entry.SharedClaims; SourcePath = $entry.SourcePath
                DestinationPath = $entry.DestinationPath; Root = $root; Scope = $scope
            }
        }
    }
    if ($Plan) {
        foreach ($release in $Plan.DependencyReleases | Where-Object RemoveDestination) {
            [pscustomobject]@{
                Action = 'Remove'; InstallMode = $release.Entry.Type; ReceiptOwned = $true
                SharedClaims = @(); SourcePath = $null; DestinationPath = $release.DestinationPath; Published = $false
                Root = $Plan.ProjectRoot; Scope = 'Project'
            }
        }
    }
}

function Write-InstallConfigurationFileTree {
    param([object[]]$Entries)

    $scopes = @($Entries | Group-Object Scope)
    $files = @(
        foreach ($entry in $Entries) {
            $status = switch ($entry.Action) {
                { $_ -in @('CreateCopy', 'CreateSymbolicLink', 'CreateManagedSection') } { 'Install' }
                { $_ -in @('ReplaceCopy', 'ReplaceWithSymbolicLink', 'InsertManagedSection', 'UpdateManagedSection') } { 'Update' }
                { $_ -in @('AdoptCopy', 'AdoptManagedSection') } { 'Adopt' }
                'Unchanged' { 'Unchanged' }
                'Remove' { 'Remove' }
                default { throw "Unknown configuration action: $($entry.Action)" }
            }
            $mode = $entry.InstallMode
            if ($entry.Published) { $mode += ', published' }
            if ($entry.Action -eq 'Unchanged' -and -not $entry.ReceiptOwned -and
                @($entry.SharedClaims).Count -eq 0) { $mode += ', unmanaged' }
            if (@($entry.SharedClaims).Count -gt 0) {
                Write-Verbose "Shared ownership: $($entry.DestinationPath)"
            }
            $relative = [IO.Path]::GetRelativePath($entry.Root, $entry.DestinationPath)
            $directory = [IO.Path]::GetDirectoryName($relative)
            if ([string]::IsNullOrEmpty($directory)) { $directory = '.' }
            [pscustomobject]@{
                Scope = $entry.Scope
                Directory = $directory
                Text      = "${status} [${mode}]: $([IO.Path]::GetFileName($relative))"
            }
            if ($entry.SourcePath) {
                Write-Verbose "Proposed ${status} [${mode}]: $($entry.SourcePath) -> $($entry.DestinationPath)"
            }
            else { Write-Verbose "Proposed ${status} [${mode}]: $($entry.DestinationPath)" }
        }
    )
    Write-Information -MessageData 'Files (proposed):'
    Write-ConfigurationFileTree -Files $files -GroupByScope:($scopes.Count -gt 1)
}

function Install-DEConfiguration {
    <#
    .SYNOPSIS
    Installs a manifest-driven project-scoped or user-scoped configuration package.

    .DESCRIPTION
    Resolves the selected manifest and its dependency graph from ConfigurationRoot, then validates
    every source, destination, existing object, receipt claim, and Git exclusion before changing the
    project. Project-scoped destinations are relative to the Git worktree root. User-scoped installations do
    not require ProjectPath and use separate receipts. Installation and receipt updates roll back
    handled failures. Use -WhatIf to review a project installation without modifying files.

    Project v2 packages can install or update managed sections using the durable project
    transaction and v5 receipts. Project synchronization is still limited to copy-managed
    files in v4-only worktrees. Links point to package sources and cannot be adopted or
    replaced with -Force. Installation emits operation and summary information, not structured
    pipeline output.

    .PARAMETER ProjectPath
    Existing directory in the target Git worktree for project-scoped packages. Omit for
    user-scoped packages. Project destinations are relative to the worktree root,
    even when ProjectPath points to a subdirectory.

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

    .PARAMETER Publish
    Worktree-relative paths authorized for publication in this project. Each path
    must be explicitly publishable in the manifest. Review source content for
    portability before authorizing it. Publication does not stage files.

    .EXAMPLE
    Install-DEConfiguration -ConfigurationRoot '<configuration-root>' -Configuration Codex

    Installs a user-scoped configuration without requiring a project or Codex application.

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
        [Parameter(Position = 0)][string]$ProjectPath,
        [Parameter(Mandatory, Position = 1)][string]$ConfigurationRoot,
        [Parameter(Mandatory, Position = 2)][string]$Configuration,
        [switch]$Force,
        [string[]]$Publish = @()
    )

    $ErrorActionPreference = 'Stop'
    if (-not $PSBoundParameters.ContainsKey('InformationAction')) {
        $InformationPreference = 'Continue'
    }

    $resolvedManifest = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot -Configuration $Configuration
    if ($resolvedManifest.Scope -eq 'user' -or $resolvedManifest.SchemaVersion -ne 2) {
        Assert-ConfigurationExecutionSupported $resolvedManifest.ResolvedPackages
    }
    elseif (@($resolvedManifest.ResolvedPackages | Where-Object Scope -eq 'user').Count) {
        throw 'Project schema version 2 cross-scope installation requires Stage 6.'
    }
    if ($resolvedManifest.Scope -eq 'user') {
        if ($Publish.Count) { throw 'Publication requires a project configuration and ProjectPath.' }
        Write-Information -MessageData 'User-scoped configuration installation:'
        Write-ConfigurationTreeRow -Rows @(
            @{ Label = 'Configuration'; Value = $resolvedManifest.Name }
            @{ Label = 'Destination root'; Value = $env:USERPROFILE }
        )
        $userPlan = Get-UserConfigurationInstallPlan -Manifest $resolvedManifest -ConfigurationRoot $ConfigurationRoot -ExplicitInstall
        $reportEntries = @(Get-InstallReportEntry -UserPlan $userPlan)
        Write-InstallConfigurationFileTree -Entries $reportEntries
        Write-Verbose 'Automatic interruption recovery is unavailable for this installation. User-scope writes use legacy rollback.'
        if ($WhatIfPreference -or -not $PSCmdlet.ShouldProcess($env:USERPROFILE, "Install user configuration $Configuration")) {
            Write-InstallConfigurationSummary -Entries $reportEntries -Planned $true
            return
        }
        Invoke-UserConfigurationInstall -Manifest $resolvedManifest -ConfigurationRoot $ConfigurationRoot `
            -PreparedPlan $userPlan -Confirm:$false
        Write-Information -MessageData "User-scoped configuration '$Configuration' installed successfully."
        Write-InstallConfigurationSummary -Entries $reportEntries -Planned $false
        return
    }
    if (-not $PSBoundParameters.ContainsKey('ProjectPath') -or [string]::IsNullOrWhiteSpace($ProjectPath)) {
        throw "ProjectPath is required for project-scoped configuration '$Configuration'."
    }

    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    foreach ($pending in @(Get-PendingProjectJournal -Root $ProjectPath)) {
        if ($WhatIfPreference -or -not $PSCmdlet.ShouldProcess($pending.Root, "Recover pending installation at '$($pending.Path)'")) {
            Write-Information -MessageData "Pending recovery at '$($pending.Path)'; no installation plan was made."
            return
        }
        $outcome = Repair-ProjectInstallation -Root $pending.Root -Id $pending.Id
        Write-Information -MessageData "Pending installation recovery: $outcome ($($pending.Root))."
    }

    $plan = New-ConfigurationPlan -ProjectPath $ProjectPath -ConfigurationRoot $ConfigurationRoot `
        -Configuration $Configuration -Force:$Force -EnableProjectV2 -Publish $Publish
    Assert-ConfigurationPlanContract $plan
    $current = New-ConfigurationPlan -ProjectPath $plan.ProjectRoot `
        -ConfigurationRoot $plan.ConfigurationRoot -Configuration $plan.Configuration -Force:$plan.Force -EnableProjectV2 -Publish $Publish
    Assert-ConfigurationPlanContract $current
    if (($plan | ConvertTo-Json -Depth 20 -Compress) -cne
        ($current | ConvertTo-Json -Depth 20 -Compress)) {
        throw 'Configuration plan is stale or has been modified; create a new plan.'
    }
    $plan = $current
    $plan | Add-Member -NotePropertyName InstallationId -NotePropertyValue $(
        if ($null -ne $plan.Receipt) { $plan.Receipt.InstallationId } else { [guid]::NewGuid().ToString('D') }
    )
    $ownerKey = Get-ProjectDependencyOwnerKey -ProjectRoot $plan.ProjectRoot `
        -Configuration $plan.Configuration -InstallationId $plan.InstallationId
    $requiresJournal = $plan.HasPublication -or $plan.StableExecution -or @($plan.SharedClaims | Where-Object { $_.Receipt.SchemaVersion -eq 5 }).Count
    $registrationAlreadyExisted = Test-UserConfigurationDependencyRegistration `
        -LocalAppDataPath $env:LOCALAPPDATA -DependentInstallation $ownerKey -MatchProjectIdentity:$requiresJournal
    if ($requiresJournal) {
        if ($registrationAlreadyExisted -or $plan.UserScopeDependencies.Count) {
            throw 'This installation requires project recovery and cannot change user dependency registrations before Stage 6.'
        }
        if (-not (Test-ProjectInstallationJournalCapability -Plan $plan)) {
            throw 'This installation requires a worktree and Git metadata within the verified NTFS recovery envelope.'
        }
    }

    $userPlan = if ($plan.UserScopeDependencies.Count -gt 0) {
        Get-UserConfigurationInstallPlan -Manifest $resolvedManifest -ConfigurationRoot $ConfigurationRoot -DependentInstallations @($ownerKey)
    }
    $reportEntries = @(Get-InstallReportEntry -Plan $plan -UserPlan $userPlan)

    Write-Information -MessageData 'Configuration installation:'
    $configurationRootName = Split-Path -Leaf $plan.ConfigurationRoot
    if ([string]::IsNullOrEmpty($configurationRootName)) { $configurationRootName = $plan.ConfigurationRoot }
    $metadata = @(
        @{ Label = 'Configuration'; Value = $plan.Configuration }
        @{ Label = 'Configuration root'; Value = "$configurationRootName (full path in -Verbose)" }
        @{ Label = 'Project root'; Value = $plan.ProjectRoot }
    )
    if ($WhatIfPreference) {
        $metadata += @{ Label = 'Execution mode'; Value = 'WhatIf (updates will not be executed).' }
    }
    Write-ConfigurationTreeRow -Rows $metadata
    Write-Verbose "Configuration root: $($plan.ConfigurationRoot)"
    $directoryRows = @(
        foreach ($directory in $plan.Directories) {
            @{ Text = "Create directory: $([IO.Path]::GetRelativePath($plan.ProjectRoot, $directory))" }
        }
        foreach ($directory in $plan.ExcludeDirectories) {
            @{ Text = "Create Git directory: $directory" }
        }
    )
    if ($directoryRows.Count -gt 0) {
        Write-Information -MessageData 'Directories (proposed):'
        Write-ConfigurationTreeRow -Rows $directoryRows
    }
    Write-InstallConfigurationFileTree -Entries $reportEntries
    foreach ($release in $plan.DependencyReleases | Where-Object { -not $_.RemoveDestination }) {
        $owners = @($release.RemainingClaims.Configuration | Sort-Object -Unique) -join ', '
        Write-Verbose "Release dependency claim; preserve file required by: $owners ($($release.Entry.Destination))"
    }
    if ($plan.ExclusionOutcomes.Count -gt 0) {
        $exclusionCounts = @{
            Add      = @($plan.ExclusionOutcomes | Where-Object Outcome -eq 'Add').Count
            Existing = @($plan.ExclusionOutcomes | Where-Object Outcome -eq 'Existing').Count
            Covered  = @($plan.ExclusionOutcomes | Where-Object Outcome -eq 'Covered').Count
        }
        Write-Information -MessageData 'Git exclusions (proposed):'
        Write-ConfigurationTreeRow -Rows @(
            @{ Label = 'To add'; Value = $exclusionCounts.Add }
            @{ Label = 'Already present'; Value = $exclusionCounts.Existing }
            @{ Label = 'Already covered'; Value = $exclusionCounts.Covered }
        )
        Write-Verbose "Git exclude file: $($plan.ExcludePath)"
        foreach ($exclusion in $plan.ExclusionOutcomes) {
            $description = switch ($exclusion.Outcome) {
                'Add' { 'Add managed exclusion' }
                'Existing' { 'Already present in Git exclude' }
                'Covered' { 'Already covered by another Git ignore rule' }
                default { throw "Unknown Git exclusion outcome: $($exclusion.Outcome)" }
            }
            Write-Verbose "$description '$($exclusion.Pattern)'"
        }
    }
    $originChanged = $false
    if ($null -ne $plan.Receipt) {
        $origin = Get-ConfigurationRootOrigin -ConfigurationRoot $plan.ConfigurationRoot
        $originChanged = $plan.Receipt.ConfigurationRoot.Identity -cne $origin.identity -or
        $plan.Receipt.ConfigurationRoot.Path -cne $origin.path
        if ($originChanged) {
            Write-Verbose "Receipt (proposed): record configuration root $($origin.path)"
        }
    }
    if ($plan.ExcludeClaimsChanged -and -not $plan.ExcludeChanged) {
        Write-Verbose 'Receipt (proposed): update managed Git exclusion claims.'
    }
    $receiptChanged = ($plan.StableExecution -or $plan.HasPublication) -and $plan.Receipt -and (
        $plan.Receipt.Path -cne $plan.ReceiptPath -or $plan.Configuration -cne $plan.Receipt.Configuration -or
        @($plan.Entries | Where-Object ReceiptMetadataChanged).Count -gt 0)
    if ($receiptChanged) { Write-Verbose "Receipt (proposed): update stable ownership at '$($plan.ReceiptPath)'." }
    $hasChanges = @($plan.Entries | Where-Object Action -ne 'Unchanged').Count -gt 0 -or
    $plan.DependencyReleases.Count -gt 0 -or $plan.ExcludeChanged -or $plan.ExcludeClaimsChanged -or
    $null -eq $plan.Receipt -or $originChanged -or $receiptChanged -or $plan.UserScopeDependencies.Count -gt 0 -or
    ($registrationAlreadyExisted -and $plan.UserScopeDependencies.Count -eq 0)
    if (-not $hasChanges) {
        Assert-TransactionIgnored $plan
        Write-InstallConfigurationSummary -Entries $reportEntries -Planned ([bool]$WhatIfPreference)
        return
    }
    if ($WhatIfPreference -or
        -not $PSCmdlet.ShouldProcess($plan.ProjectRoot, "Install configuration $($plan.Configuration)")) {
        Write-InstallConfigurationSummary -Entries $reportEntries -Planned $true
        return
    }

    if ($plan.UserScopeDependencies.Count -gt 0) {
        Write-Verbose 'Automatic interruption recovery is unavailable for this installation. This installation changes project-to-user dependency registrations.'
        Invoke-UserConfigurationInstall -Manifest $resolvedManifest -ConfigurationRoot $ConfigurationRoot `
            -PreparedPlan $userPlan -Confirm:$false
        try { Invoke-ConfigurationTransaction -Plan $plan }
        catch {
            if (-not $registrationAlreadyExisted) {
                try { Remove-UserConfigurationDependency -LocalAppDataPath $env:LOCALAPPDATA -DependentInstallation $ownerKey }
                catch { Write-Warning "Could not roll back user dependency registration '$ownerKey': $($_.Exception.Message)" }
            }
            throw
        }
    }
    elseif (-not $requiresJournal -and ($registrationAlreadyExisted -or -not (Test-ProjectInstallationJournalCapability -Plan $plan))) {
        $reason = if ($registrationAlreadyExisted) { 'release of an existing user dependency registration' }
            else { 'a worktree or Git metadata location is outside the verified NTFS recovery envelope' }
        Write-Verbose "Automatic interruption recovery is unavailable for this installation. Reason: $reason."
        Invoke-ConfigurationTransaction -Plan $plan
        if ($registrationAlreadyExisted) {
            Remove-UserConfigurationDependency -LocalAppDataPath $env:LOCALAPPDATA -DependentInstallation $ownerKey
        }
    }
    else { Invoke-DurableProjectInstallation -Plan $plan }
    Write-Information -MessageData "Installation completed successfully for configuration '$($plan.Configuration)'."
    Write-InstallConfigurationSummary -Entries $reportEntries -Planned $false
}
