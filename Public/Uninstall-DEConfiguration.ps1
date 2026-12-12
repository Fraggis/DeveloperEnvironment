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
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([void])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$ProjectPath,
        [Parameter(Position = 1)][string]$Configuration
    )

    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) {
        throw 'Configuration uninstall requires reliable filesystem object identities, currently supported only on Windows.'
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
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
    if ($PSBoundParameters.ContainsKey('Configuration') -and $selectedReceipts.Count -ne 1) {
        throw "Expected one receipt for configuration '$Configuration'; found $($selectedReceipts.Count)."
    }
    if ($selectedReceipts.Count -eq 0) {
        $description = if ($PSBoundParameters.ContainsKey('Configuration')) {
            "configuration '$Configuration'"
        } else { 'any installed configurations' }
        Write-Information -MessageData "No receipt found for $description; nothing to uninstall." -InformationAction Continue
        return
    }
    $selectedNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receipt in $selectedReceipts) { $null = $selectedNames.Add($receipt.Configuration) }
    $remainingReceipts = @($catalog | Where-Object { -not $selectedNames.Contains($_.Configuration) })
    $sharedDestinations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $filesToRemove = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receipt in $selectedReceipts) {
        foreach ($entry in $receipt.Files) {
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
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root -AllowMissing
    }
    foreach ($entry in $filesToRemove.Values) {
        $path = Join-Path $root $entry.Destination
        if ($null -eq (Get-ExistingItem $path)) {
            Write-Information -MessageData "Already missing [$($entry.Type)]: $path" -InformationAction Continue
        }
        else {
            Write-Information -MessageData "Remove [$($entry.Type)]: $path" -InformationAction Continue
        }
    }
    foreach ($destination in $sharedDestinations) {
        Write-Information -MessageData "Preserve shared destination: $(Join-Path $root $destination)" -InformationAction Continue
    }
    $directoriesToConsider = @($selectedReceipts | ForEach-Object { $_.Directories } |
        Sort-Object { $_.Destination.Length } -Descending)
    foreach ($entry in $directoriesToConsider) {
        $path = Join-Path $root $entry.Destination
        if ($null -eq (Get-ExistingItem $path)) {
            Write-Information -MessageData "Already missing [Directory]: $path" -InformationAction Continue
        }
        else {
            Write-Information -MessageData "Remove if empty [Directory]: $path" -InformationAction Continue
        }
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

    $scopeDescription = if ($PSBoundParameters.ContainsKey('Configuration')) {
        "Uninstall configuration $($selectedReceipts[0].Configuration)"
    } else { "Uninstall all $($selectedReceipts.Count) configurations" }
    if (-not $PSCmdlet.ShouldProcess($root, $scopeDescription)) { return }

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
                Write-Information -MessageData "Preserve nonempty directory: $path" -InformationAction Continue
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
    try { Undo-TransactionRecord -Record $stageRecord -ProjectRoot $root }
    catch {
        Write-Warning "Uninstall committed, but staging directory cleanup failed at '$stage': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
    }
    Write-Information -MessageData "Uninstall completed successfully for $($selectedReceipts.Count) configuration(s)." -InformationAction Continue
}
