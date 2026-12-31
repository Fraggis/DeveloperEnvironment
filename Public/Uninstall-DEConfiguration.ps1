function Uninstall-DEConfiguration {
    <#
    .SYNOPSIS
    Safely removes user-scoped or one/all project-scoped receipt-owned configurations.

    .DESCRIPTION
    Validates all selected receipts, object state, filesystem identity, shared claims, Git metadata,
    and marked exclude ownership before changing project files. If Configuration is omitted, all
    configurations recorded for ProjectPath are planned and uninstalled together. A project with no
    receipts is a safe no-op. The package repository is not required.

    Only receipt-owned resources with no remaining owner are removed. Modified or replaced objects,
    invalid receipts, conflicting claims, and unsafe paths stop the operation. Empty installer-created
    directories may be removed; pre-existing or nonempty directories are preserved. Validated
    symbolic links are removed as links without following their targets.

    Project v5 receipts require durable recovery, including when selected alongside v4 receipts.
    Managed sections are located using recorded markers; surrounding content is preserved.
    Post-commit cleanup warnings identify recovery evidence. Use -WhatIf to
    preview; the command emits information messages, not structured pipeline output.

    OrphanedProjectPath retires one legacy project registration from one named user configuration
    without changing the user installation. Preview with WhatIf first. Only use ConfirmDeletedProject
    after independently confirming permanent deletion (not a move, rename or unavailable checkout).

    .PARAMETER ProjectPath
    Existing directory in the target Git worktree. It may be a subdirectory; receipts and managed
    destinations are resolved relative to the worktree root.

    .PARAMETER Configuration
    Optional configuration name from the project's valid installation receipts. Tab completion is
    receipt-backed. Omit this parameter to uninstall all configurations in the project in one
    transaction; shared resources remain while any receipt still owns them.

    .PARAMETER OrphanedProjectPath
    Absolute former checkout root recorded in a legacy user receipt. The checkout and its in-tree
    Git receipt must be absent. Linked worktrees and removal of the final dependency-only holder
    are not supported.

    .PARAMETER ConfirmDeletedProject
    Attests that you verified the checkout was deleted and not relocated, and authorizes retiring
    the selected registration. Not required with WhatIf.

    .PARAMETER RecoverUserDependencyTransaction
    Transaction UUID from pending user transaction evidence. Preview with WhatIf, then use Confirm
    to recover the interrupted receipt replacement before retrying retirement.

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
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium', DefaultParameterSetName = 'Uninstall')]
    [OutputType([void])]
    param(
        [Parameter(ParameterSetName = 'Uninstall', Position = 0)][string]$ProjectPath,
        [Parameter(ParameterSetName = 'Uninstall', Position = 1)]
        [Parameter(ParameterSetName = 'RetireHolder', Mandatory)][string]$Configuration,
        [Parameter(ParameterSetName = 'RetireHolder', Mandatory)][string]$OrphanedProjectPath,
        [Parameter(ParameterSetName = 'RetireHolder')][switch]$ConfirmDeletedProject,
        [Parameter(ParameterSetName = 'RecoverUserDependency', Mandatory)][guid]$RecoverUserDependencyTransaction
    )

    $ErrorActionPreference = 'Stop'
    if ($PSCmdlet.ParameterSetName -eq 'RecoverUserDependency') {
        $recovery = @{
            Id = $RecoverUserDependencyTransaction; LocalAppDataPath = $env:LOCALAPPDATA
            UserProfilePath = $env:USERPROFILE
        }
        foreach ($parameter in 'WhatIf', 'Confirm') {
            if ($PSBoundParameters.ContainsKey($parameter)) { $recovery[$parameter] = $PSBoundParameters[$parameter] }
        }
        Invoke-UserDependencyJournalRecovery @recovery
        return
    }
    if ($PSCmdlet.ParameterSetName -eq 'RetireHolder') {
        $selection = @{
            Configuration = $Configuration; ProjectPath = $OrphanedProjectPath
            LocalAppDataPath = $env:LOCALAPPDATA; UserProfilePath = $env:USERPROFILE
        }
        $plan = Get-OrphanedProjectHolderPlan @selection
        if (-not $plan) {
            Write-Information -MessageData "No registration for '$OrphanedProjectPath' in '$Configuration'." -InformationAction Continue
            return
        }
        foreach ($root in $plan.ProjectRoots) { Assert-NoPendingProjectJournal -Root $root }
        Write-Information -MessageData (
            "Proposed: retire '$($plan.Holder.Configuration)' ($($plan.Holder.InstallationId)) at '$($plan.Holder.Root)' " +
            "from '$($plan.Receipt.Path)'; retain $($plan.Remaining) other holder(s), " +
            "explicit ownership: $($plan.Receipt.ExplicitInstall), and all installed files."
        ) -InformationAction Continue
        if (-not $WhatIfPreference -and -not $ConfirmDeletedProject) {
            throw 'Preview with -WhatIf. Independently verify permanent deletion, then specify -ConfirmDeletedProject to authorize retirement.'
        }
        if (-not $PSCmdlet.ShouldProcess($plan.Receipt.Path, "Retire the deleted checkout registration at '$($plan.Holder.Root)'")) { return }

        $current = Get-OrphanedProjectHolderPlan @selection
        if (-not $current -or $current.Holder.Key -cne $plan.Holder.Key -or
            $current.Operation.Original.Identity -cne $plan.Operation.Original.Identity -or
            $current.Operation.Original.Hash -cne $plan.Operation.Original.Hash) {
            throw 'The selected registration or receipt changed after preview; retry retirement.'
        }
        foreach ($root in $current.ProjectRoots) { Assert-NoPendingProjectJournal -Root $root }
        $outcome = Invoke-OrphanedProjectHolderTransaction -Plan $current
        Write-Information -MessageData "User dependency retirement: $outcome." -InformationAction Continue
        return
    }
    if (-not $PSBoundParameters.ContainsKey('ProjectPath') -or [string]::IsNullOrWhiteSpace($ProjectPath)) {
        Assert-NoPendingUserConfigurationJournal -LocalAppDataPath $env:LOCALAPPDATA
        $receiptDirectory = Join-Path $env:LOCALAPPDATA 'DeveloperEnvironment\Receipts'
        if ($PSBoundParameters.ContainsKey('Configuration')) {
            $stable = @(Get-UserConfigurationReceiptCatalog -LocalAppDataPath $env:LOCALAPPDATA -StableOnly |
                Where-Object Configuration -eq $Configuration)
            if ($stable.Count) { throw "Receipt execution is not supported for user receipt v2: $($stable.Path -join ', ')" }
            $userReceipt = Read-UserConfigurationReceipt `
                (Get-UserConfigurationReceiptPath $env:LOCALAPPDATA $Configuration) $Configuration
            if ($null -eq $userReceipt) { throw "No user-scoped receipt found for '$Configuration'." }
            Assert-UserConfigurationReceiptState $userReceipt
            if ($PSCmdlet.ShouldProcess($userReceipt.Files.destination -join ', ', "Uninstall user configuration $Configuration")) {
                Uninstall-UserConfiguration -LocalAppDataPath $env:LOCALAPPDATA -Configuration $Configuration
            }
            return
        }
        if (-not (Test-Path -LiteralPath $receiptDirectory -PathType Container)) {
            Write-Information -MessageData 'No user-scoped configurations are installed.' -InformationAction Continue
            return
        }
        $receipts = @(Get-ChildItem -LiteralPath $receiptDirectory -Filter '*.json' -File | ForEach-Object {
            Read-UserConfigurationReceipt $_.FullName
        })
        foreach ($receipt in $receipts) {
            Assert-UserConfigurationReceiptState $receipt
            if (-not $receipt.ExplicitInstall -and $receipt.Dependents.Count -eq 0) {
                throw "User receipt '$($receipt.Path)' is neither explicit nor held by a dependent installation; inspect the orphaned receipt before uninstalling."
            }
        }
        foreach ($receipt in $receipts) {
            if ($receipt.ExplicitInstall -and $PSCmdlet.ShouldProcess($receipt.Configuration, 'Uninstall explicit user configuration')) {
                Remove-UserConfigurationInstallation -Receipt $receipt -ClearExplicit
            }
        }
        return
    }
    if (-not $IsWindows) {
        throw 'Configuration uninstall requires reliable filesystem object identities, currently supported only on Windows.'
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    $recoveredUninstall = $false
    foreach ($pending in @(Get-PendingProjectJournal -Root $root)) {
        if ($WhatIfPreference -or -not $PSCmdlet.ShouldProcess($pending.Root, "Recover pending transaction at '$($pending.Path)'")) {
            Write-Information -MessageData "Pending recovery at '$($pending.Path)'; no uninstall plan was made." -InformationAction Continue
            return
        }
        $outcome = Repair-ProjectInstallation -Root $pending.Root -Id $pending.Id
        if ($outcome -eq 'Committed' -and $pending.Uninstall -and $pending.Root -eq $root) {
            $recoveredUninstall = $true
        }
        Write-Information -MessageData "Pending project recovery: $outcome ($($pending.Root))." -InformationAction Continue
    }
    $receiptRoot = [IO.Path]::GetFullPath((Get-GitPath $root '--absolute-git-dir'))
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root)
    if ($PSBoundParameters.ContainsKey('Configuration') -and [string]::IsNullOrWhiteSpace($Configuration)) {
        throw 'Configuration name must not be blank when specified.'
    }
    if ($PSBoundParameters.ContainsKey('Configuration')) {
        $selectedReceipts = @($catalog | Where-Object { $_.Configuration -ieq $Configuration })
    }
    else {
        $selectedReceipts = @($catalog)
    }
    if ($PSBoundParameters.ContainsKey('Configuration') -and $selectedReceipts.Count -ne 1 -and
        -not ($recoveredUninstall -and $selectedReceipts.Count -eq 0)) {
        throw "Expected one receipt for configuration '$Configuration'; found $($selectedReceipts.Count)."
    }
    if ($selectedReceipts.Count -eq 0) {
        $description = if ($PSBoundParameters.ContainsKey('Configuration')) {
            "configuration '$Configuration'"
        }
        else { 'any installed configurations' }
        Write-Information -MessageData 'Configuration uninstall:' -InformationAction Continue
        Write-ConfigurationTreeRow -ForceInformation -Rows @(
            @{ Label = 'Project root'; Value = $root }
            @{ Text = "No receipt found for $description; nothing to uninstall." }
        )
        return
    }
    $publishedDestinations = @(foreach ($receipt in $selectedReceipts) {
        foreach ($entry in $receipt.Files) {
            if ($entry.Published) { $entry.Destination }
        }
    })
    $durable = $publishedDestinations.Count -gt 0 -or @($selectedReceipts | Where-Object SchemaVersion -eq 5).Count -gt 0
    $ownerKeys = @(foreach ($receipt in $selectedReceipts) {
        Get-ProjectDependencyOwnerKey -ProjectRoot $root -Configuration $receipt.Configuration `
            -InstallationId $receipt.InstallationId
    })
    Assert-LegacyDependencyExecution -LocalAppDataPath $env:LOCALAPPDATA -DependentInstallation $ownerKeys
    $remainingReceipts = @($catalog | Where-Object { $_.Path -notin $selectedReceipts.Path })
    foreach ($receipt in ($remainingReceipts | Where-Object SchemaVersion -eq 5)) {
        foreach ($reference in $receipt.Dependencies) {
            if ($reference.Scope -ceq 'project' -and $reference.InstallationId -in $selectedReceipts.InstallationId) {
                throw "Cannot uninstall an installation still required by '$($receipt.Configuration)'."
            }
        }
    }
    if ($durable) {
        foreach ($ownerKey in $ownerKeys) {
            if (Test-UserConfigurationDependencyRegistration -LocalAppDataPath $env:LOCALAPPDATA `
                -DependentInstallation $ownerKey -MatchProjectIdentity) {
                throw 'Durable project uninstall cannot release user dependencies. Uninstall legacy configurations with user dependencies separately.'
            }
        }
        foreach ($receipt in ($selectedReceipts | Where-Object SchemaVersion -eq 5)) {
            if (@($receipt.Dependencies | Where-Object Scope -eq 'user').Count) {
                throw 'Durable project uninstall cannot release stable user dependencies.'
            }
        }
    }
    $sharedDestinations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $filesToRemove = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receipt in $selectedReceipts) {
        foreach ($entry in $receipt.Files) {
            if ($entry.Published) { continue }
            $remainingOwner = $false
            foreach ($otherReceipt in $remainingReceipts) {
                if (@($otherReceipt.Files | Where-Object {
                            [string]::Equals($_.Destination, $entry.Destination, [StringComparison]::OrdinalIgnoreCase)
                        }).Count -gt 0) {
                    $null = $sharedDestinations.Add($entry.Destination)
                    $remainingOwner = $true
                    break
                }
            }
            if (-not $remainingOwner) { $filesToRemove[$entry.Destination] = $entry }
        }
    }
    $receiptIdentities = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receipt in $selectedReceipts) {
        $receiptIdentities[$receipt.Path] = Get-ReceiptObjectIdentity $receipt.Path
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root -AllowMissing -SkipPublishedFiles
    }
    $sections = @{}
    $filesPresent = @{}
    foreach ($entry in $filesToRemove.Values) {
        $path = Join-Path $root $entry.Destination
        if ($entry.PSObject.Properties['Strategy'] -and $entry.Strategy -ceq 'merge') {
            Assert-UntrackedPlanDestination -Root $root -RelativePath $entry.Destination
            $sections[$entry.Destination] = Get-ProjectManagedSectionPlan -Destination $path -Previous $entry
        }
        if (Get-ExistingItem $path) { $filesPresent[$entry.Destination] = $entry }
    }
    $sectionsToRetainFile = @($sections.Values | Where-Object { -not $_.RemoveDestination }).Count
    Write-Information -MessageData 'Configuration uninstall:' -InformationAction Continue
    $metadata = @(
        @{ Label = 'Configurations'; Value = (@($selectedReceipts.Configuration) -join ', ') }
        @{ Label = 'Project root'; Value = $root }
    )
    if ($WhatIfPreference) {
        $metadata += @{ Label = 'Execution mode'; Value = 'WhatIf (updates will not be executed).' }
    }
    Write-ConfigurationTreeRow -Rows $metadata -ForceInformation
    $fileRows = @(
        foreach ($entry in $filesToRemove.Values) {
            $path = Join-Path $root $entry.Destination
            $section = $sections[$entry.Destination]
            $status = if ($section -and $section.RemoveDestination) { 'Remove file [Managed section]' }
                elseif ($section) { 'Remove [Managed section]' }
                elseif (-not $filesPresent.ContainsKey($entry.Destination)) { "Already missing [$($entry.Type)]" }
                else { "Remove [$($entry.Type)]" }
            $directory = [IO.Path]::GetDirectoryName($entry.Destination)
            if ([string]::IsNullOrEmpty($directory)) { $directory = '.' }
            [pscustomobject]@{
                Directory = $directory
                Text      = "${status}: $([IO.Path]::GetFileName($entry.Destination))"
            }
            Write-Verbose "Proposed ${status}: $path"
        }
        foreach ($destination in $sharedDestinations) {
            $directory = [IO.Path]::GetDirectoryName($destination)
            if ([string]::IsNullOrEmpty($directory)) { $directory = '.' }
            [pscustomobject]@{
                Directory = $directory
                Text      = "Preserve shared destination: $([IO.Path]::GetFileName($destination))"
            }
            Write-Verbose "Proposed preserve shared destination: $(Join-Path $root $destination)"
        }
    )
    Write-Information -MessageData 'Files (proposed):' -InformationAction Continue
    Write-ConfigurationFileTree -Files $fileRows -ForceInformation
    if ($publishedDestinations.Count) {
        Write-Information -MessageData "Preserve published files: $($publishedDestinations -join ', ')" -InformationAction Continue
    }
    $directoriesToConsider = @($selectedReceipts | ForEach-Object { $_.Directories } |
        Sort-Object { $_.Destination.Length } -Descending)
    $directoryRows = @(
        foreach ($entry in $directoriesToConsider) {
            $path = Join-Path $root $entry.Destination
            if ($null -eq (Get-ExistingItem $path)) {
                @{ Text = "Already missing [Directory]: $($entry.Destination)" }
            }
            else {
                @{ Text = "Remove if empty [Directory]: $($entry.Destination)" }
            }
        }
    )
    if ($directoryRows.Count -gt 0) {
        Write-Information -MessageData 'Directories (proposed):' -InformationAction Continue
        Write-ConfigurationTreeRow -Rows $directoryRows -ForceInformation
    }
    $selectedPatterns = @($selectedReceipts | ForEach-Object { $_.ExcludePatterns } | Sort-Object -Unique)
    $excludePath = Get-GitPath -RepositoryPath $root -GitArgument @('--git-path', 'info/exclude')
    if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $root $excludePath }
    $excludePath = [IO.Path]::GetFullPath($excludePath)
    $commonGitDirectory = Get-GitPath -RepositoryPath $root -GitArgument '--git-common-dir'
    if (-not [IO.Path]::IsPathRooted($commonGitDirectory)) {
        $commonGitDirectory = Join-Path $root $commonGitDirectory
    }
    $commonGitDirectory = [IO.Path]::GetFullPath($commonGitDirectory)
    if (-not (Test-PathIsWithinDirectory -ParentPath $commonGitDirectory -ChildPath $excludePath)) {
        throw "Git exclude path is outside the Git metadata directory: $excludePath"
    }
    $otherWorktreePatterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($selectedPatterns.Count -gt 0) {
        $otherWorktreePatterns = Get-OtherWorktreeExcludePattern `
            -ProjectRoot $root -CommonGitDirectory $commonGitDirectory
    }
    $patternsToRemove = @($selectedPatterns | Where-Object {
            $pattern = $_
            -not @($remainingReceipts | Where-Object { $_.ExcludePatterns -contains $pattern }).Count -and
            -not $otherWorktreePatterns.Contains($pattern)
        })
    Assert-SafeDestinationParent -RepositoryRoot $commonGitDirectory -Path $excludePath
    $excludeItem = Get-ExistingItem $excludePath
    if ($null -ne $excludeItem -and
        ($excludeItem.PSIsContainer -or ($excludeItem.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
        throw "Git exclude path is not a regular file: $excludePath"
    }
    [byte[]]$excludeOriginal = @()
    if ($null -ne $excludeItem) { $excludeOriginal = [IO.File]::ReadAllBytes($excludePath) }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $excludeText = $utf8.GetString($excludeOriginal)
    $excludeUpdatedBytes = $utf8.GetBytes((Remove-ManagedGitExcludePattern `
                -Text $excludeText -Patterns $patternsToRemove))
    $excludeChanged = -not (Test-BytesEqual $excludeOriginal $excludeUpdatedBytes)
    $excludeIdentity = if ($excludeItem) { Get-ReceiptObjectIdentity -Path $excludePath }
    $journalPlan = @{
        ProjectRoot = $root; ExcludePath = $excludePath; ExcludeRoot = $commonGitDirectory
        ExcludeExisted = $null -ne $excludeItem; ExcludeChanged = $excludeChanged
        ExcludeIdentity = $excludeIdentity; ExcludeOriginalBytes = $excludeOriginal; ExcludeUpdatedBytes = $excludeUpdatedBytes
        Shared = $selectedPatterns.Count -gt 0; PatternsToRemove = $patternsToRemove
        Sections = $sections; Files = $filesPresent; SharedDestinations = $sharedDestinations
        Directories = $directoriesToConsider; Receipts = $selectedReceipts; ReceiptIdentities = $receiptIdentities
        RemainingReceipts = $remainingReceipts
    }
    if ($durable -and -not (Test-ProjectInstallationJournalCapability -Plan $journalPlan)) {
        throw 'Durable project uninstall is not supported on this filesystem layout.'
    }

    $scopeDescription = if ($PSBoundParameters.ContainsKey('Configuration')) {
        "Uninstall configuration $($selectedReceipts[0].Configuration)"
    }
    else { "Uninstall all $($selectedReceipts.Count) configurations" }
    if ($selectedPatterns.Count -gt 0) {
        Write-Information -MessageData 'Git exclusions (proposed):' -InformationAction Continue
        Write-ConfigurationTreeRow -ForceInformation -Rows @(
            @{ Label = 'Managed exclusions to remove if present'; Value = $patternsToRemove.Count }
            @{ Label = 'Shared exclusions to preserve'; Value = $selectedPatterns.Count - $patternsToRemove.Count }
        )
        Write-Verbose "Git exclude file: $excludePath"
        foreach ($pattern in $selectedPatterns) {
            $description = if ($pattern -in $patternsToRemove) {
                'Remove managed exclusion if present'
            }
            else {
                'Preserve exclusion still owned by another configuration or worktree'
            }
            Write-Verbose "$description '$pattern'"
        }
    }
    if ($WhatIfPreference -or
        -not $PSCmdlet.ShouldProcess($root, $scopeDescription)) {
        Write-Information -MessageData 'Summary (planned; not executed):' -InformationAction Continue
        $summary = @(
            @{ Label = 'Configurations to uninstall'; Value = $selectedReceipts.Count }
            @{ Label = 'Files to remove'; Value = $filesPresent.Count - $sectionsToRetainFile }
            @{ Label = 'Shared destinations retained'; Value = $sharedDestinations.Count }
        )
        if ($sectionsToRetainFile) { $summary += @{ Label = 'Sections to remove from retained files'; Value = $sectionsToRetainFile } }
        Write-ConfigurationTreeRow -ForceInformation -Rows $summary
        Write-Verbose "Directory receipt entries considered for removal if empty: $($directoriesToConsider.Count)"
        return
    }

    if ($durable) {
        $removedDirectories = Invoke-DurableProjectUninstallation -Plan $journalPlan
        Write-ProjectUninstallSummary -Configurations $selectedReceipts.Count -Shared $sharedDestinations.Count `
            -Files ($filesPresent.Count - $sectionsToRetainFile) -Sections $sectionsToRetainFile -Directories $removedDirectories
        return
    }

    $journal = [Collections.Generic.List[object]]::new()
    $stage = Join-Path $root ('.developer-environment-uninstall-' + [guid]::NewGuid().ToString('N'))
    try {
        foreach ($receipt in $selectedReceipts) {
            Assert-SafeDestinationParent -RepositoryRoot $receiptRoot -Path $receipt.Path
            Assert-TransactionFile -Path $receipt.Path -Expected $receipt.OriginalBytes
            if ((Get-ReceiptObjectIdentity $receipt.Path) -cne $receiptIdentities[$receipt.Path]) {
                throw "Receipt identity changed: $($receipt.Path)"
            }
            Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root -AllowMissing
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $stage
        if ($null -ne (Get-ExistingItem $stage)) { throw "Uninstall staging path already exists: $stage" }
        New-Item -ItemType Directory -Path $stage -Confirm:$false -WhatIf:$false | Out-Null
        $stageRecord = [pscustomobject]@{
            Kind = 'Directory'; Path = $stage; Completed = $true; Identity = $null; RequireIdentity = $true
        }
        $journal.Add($stageRecord)
        $stageRecord.Identity = Get-ReceiptObjectIdentity $stage

        foreach ($entry in $filesToRemove.Values) {
            $path = Join-Path $root $entry.Destination
            Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
            if ($null -eq (Get-ExistingItem $path)) { continue }
            Assert-UninstallObject -ProjectRoot $root -Path $path -Entry $entry
            $backup = Join-Path $stage ([guid]::NewGuid().ToString('N'))
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallMove' -Path $path
            [IO.File]::Move($path, $backup)
            $record = [pscustomobject]@{
                Kind = 'UninstallMove'; Path = $path; BackupPath = $backup; Entry = $entry; Directory = $false
            }
            $journal.Add($record)
            Assert-UninstallObject -ProjectRoot $root -Path $backup -Entry $entry
            Invoke-TransactionCheckpoint -Phase 'AfterUninstallMove' -Path $path
        }
        foreach ($entry in $directoriesToConsider) {
            $path = Join-Path $root $entry.Destination
            Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
            if ($null -eq (Get-ExistingItem $path)) { continue }
            Assert-UninstallObject -ProjectRoot $root -Path $path -Entry $entry -Directory
            if (@(Get-ChildItem -LiteralPath $path -Force).Count -gt 0) {
                Write-Information -MessageData "Preserve nonempty directory: $($entry.Destination)" -InformationAction Continue
                continue
            }
            $backup = Join-Path $stage ([guid]::NewGuid().ToString('N'))
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallMove' -Path $path
            [IO.Directory]::Move($path, $backup)
            $record = [pscustomobject]@{
                Kind = 'UninstallMove'; Path = $path; BackupPath = $backup; Entry = $entry; Directory = $true
            }
            $journal.Add($record)
            Assert-UninstallObject -ProjectRoot $root -Path $backup -Entry $entry -Directory
            if (@(Get-ChildItem -LiteralPath $backup -Force).Count -gt 0) {
                throw "Directory became nonempty during uninstall: $path"
            }
            Invoke-TransactionCheckpoint -Phase 'AfterUninstallMove' -Path $path
        }
        foreach ($record in @($journal | Where-Object Kind -eq 'UninstallMove')) {
            Assert-UninstallObject -ProjectRoot $root -Path $record.BackupPath `
                -Entry $record.Entry -Directory:$record.Directory
            if ($null -ne (Get-ExistingItem $record.Path)) {
                throw "Uninstalled destination reappeared: $($record.Path)"
            }
        }
        if ($excludeChanged) {
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallExclude' -Path $excludePath
            Assert-TransactionFile -Path $excludePath -Expected $excludeOriginal
            $lastWrite = [IO.File]::GetLastWriteTimeUtc($excludePath)
            $stream = [IO.File]::Open($excludePath, [IO.FileMode]::Open,
                [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $excludeRecord = [pscustomobject]@{
                Kind = 'Exclude'; Path = $excludePath; Root = $commonGitDirectory; Stream = $stream
                Original = $excludeOriginal; Existed = $true; Expected = $null
                LastWriteTimeUtc = $lastWrite; Modified = $false
            }
            $journal.Add($excludeRecord)
            if (-not (Test-BytesEqual (Read-TransactionStream $stream) $excludeOriginal)) {
                throw "Git exclude changed after planning: $excludePath"
            }
            $excludeRecord.Modified = $true
            $stream.Position = 0
            $stream.SetLength(0)
            $stream.Write($excludeUpdatedBytes, 0, $excludeUpdatedBytes.Length)
            $stream.Flush()
            $excludeRecord.Expected = $excludeUpdatedBytes
            if (-not (Test-BytesEqual (Read-TransactionStream $stream) $excludeUpdatedBytes)) {
                throw "Git exclude verification failed: $excludePath"
            }
            $stream.Dispose()
            $excludeRecord.Stream = $null
            Invoke-TransactionCheckpoint -Phase 'AfterUninstallExclude' -Path $excludePath
        }
        foreach ($receipt in $selectedReceipts) {
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallReceipt' -Path $receipt.Path
            Assert-SafeDestinationParent -RepositoryRoot $receiptRoot -Path $receipt.Path
            Assert-TransactionFile -Path $receipt.Path -Expected $receipt.OriginalBytes
            if ((Get-ReceiptObjectIdentity $receipt.Path) -cne $receiptIdentities[$receipt.Path]) {
                throw "Receipt identity changed: $($receipt.Path)"
            }
            $backup = Join-Path (Split-Path -Parent $receipt.Path) (
                '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.uninstall'
            )
            if ($null -ne (Get-ExistingItem $backup)) {
                throw "Receipt staging path already exists: $backup"
            }
            [IO.File]::Move($receipt.Path, $backup)
            $journal.Add([pscustomobject]@{
                    Kind = 'ReceiptMove'; Path = $receipt.Path; Root = $receiptRoot
                    BackupPath = $backup; Original = $receipt.OriginalBytes
                    Identity = $receiptIdentities[$receipt.Path]
                })
        }
    }
    catch {
        $failure = $_
        $errors = [Collections.Generic.List[string]]::new()
        for ($i = $journal.Count - 1; $i -ge 0; $i--) {
            try { Undo-TransactionRecord -Record $journal[$i] -ProjectRoot $root }
            catch { $errors.Add("$($journal[$i].Path): $($_.Exception.Message)") }
        }
        if ($errors.Count -gt 0) {
            throw "Uninstall failed: $($failure.Exception.Message) Rollback failed: $($errors -join '; ')"
        }
        throw $failure
    }

    foreach ($record in @($journal | Where-Object Kind -eq 'UninstallMove')) {
        try {
            Assert-UninstallObject -ProjectRoot $root -Path $record.BackupPath `
                -Entry $record.Entry -Directory:$record.Directory
            if ($record.Directory) { [IO.Directory]::Delete($record.BackupPath, $false) }
            elseif ($record.Entry.Type -ceq 'SymbolicLink') {
                Remove-Item -LiteralPath $record.BackupPath -Force -Confirm:$false -WhatIf:$false
            }
            else { [IO.File]::Delete($record.BackupPath) }
        }
        catch {
            Write-Warning "Uninstall committed, but backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
        }
    }
    foreach ($record in @($journal | Where-Object Kind -eq 'ReceiptMove')) {
        try {
            Assert-SafeDestinationParent -RepositoryRoot $record.Root -Path $record.BackupPath
            Assert-TransactionFile -Path $record.BackupPath -Expected $record.Original
            if ((Get-ReceiptObjectIdentity $record.BackupPath) -cne $record.Identity) {
                throw "Receipt backup identity changed: $($record.BackupPath)"
            }
            [IO.File]::Delete($record.BackupPath)
        }
        catch {
            Write-Warning "Uninstall committed, but receipt backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
        }
    }
    foreach ($receipt in $selectedReceipts) {
        $ownerKey = Get-ProjectDependencyOwnerKey -ProjectRoot $root `
            -Configuration $receipt.Configuration -InstallationId $receipt.InstallationId
        try { Remove-UserConfigurationDependency -LocalAppDataPath $env:LOCALAPPDATA -DependentInstallation $ownerKey }
        catch {
            Write-Warning "Project uninstall committed, but user dependency '$ownerKey' could not be released: $($_.Exception.Message) The user receipt was preserved for safe recovery."
        }
    }
    try { Undo-TransactionRecord -Record $stageRecord -ProjectRoot $root }
    catch {
        Write-Warning "Uninstall committed, but staging directory cleanup failed at '$stage': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
    }
    Write-ProjectUninstallSummary -Configurations $selectedReceipts.Count -Shared $sharedDestinations.Count `
        -Files @($journal | Where-Object { $_.Kind -eq 'UninstallMove' -and -not $_.Directory }).Count `
        -Directories @($journal | Where-Object { $_.Kind -eq 'UninstallMove' -and $_.Directory }).Count
}

function Write-ProjectUninstallSummary {
    param([int]$Configurations, [int]$Files, [int]$Shared, [int]$Directories, [int]$Sections)

    Write-Information -MessageData "Uninstall completed successfully for $Configurations configuration(s)." -InformationAction Continue
    Write-Information -MessageData 'Summary:' -InformationAction Continue
    $summary = @(
        @{ Label = 'Configurations uninstalled'; Value = $Configurations }
        @{ Label = 'Files removed'; Value = $Files }
        @{ Label = 'Shared destinations retained'; Value = $Shared }
        @{ Label = 'Directories removed'; Value = $Directories }
    )
    if ($Sections) { $summary += @{ Label = 'Sections removed from retained files'; Value = $Sections } }
    Write-ConfigurationTreeRow -ForceInformation -Rows $summary
}
