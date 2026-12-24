#Requires -Version 7.7.1

# Dot-source with InstallerSafety and ConfigurationReceipt available.

function Get-JournalDirectoryIdentity {
    param([string]$Path)

    Assert-SafeDestinationParent -RepositoryRoot ([IO.Path]::GetPathRoot($Path)) -Path (Join-Path $Path 'probe')
    $item = Get-ExistingItem $Path
    if (-not $item -or -not $item.PSIsContainer) { throw "Expected a journal directory: $Path" }
    Get-ReceiptObjectIdentity -Path $Path
}

function Get-JournalFileState {
    param([string]$Path, [switch]$Typed, [switch]$ParentVerified)

    if (-not $ParentVerified) {
        $null = Get-JournalDirectoryIdentity -Path ([IO.Path]::GetDirectoryName($Path))
    }
    $item = Get-ExistingItem $Path
    if (-not $item) { return $null }
    if ($Typed -and $item.LinkType -eq 'SymbolicLink' -and -not $item.PSIsContainer) {
        return @{
            Identity = Get-ReceiptObjectIdentity -Path $Path
            Hash = Get-JournalHash -Bytes ([Text.Encoding]::UTF8.GetBytes([string]$item.Target))
            Type = 'Link'
        }
    }
    if ($Typed -and $item.PSIsContainer -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        return @{ Identity = Get-ReceiptObjectIdentity -Path $Path; Hash = Get-JournalHash -Bytes @(); Type = 'Directory' }
    }
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a regular file: $Path"
    }
    @{
        Identity = Get-ReceiptObjectIdentity -Path $Path
        Hash = (Get-FileHash -LiteralPath $Path -ErrorAction Stop).Hash
    }
}

function Get-JournalHash {
    param([AllowEmptyCollection()][byte[]]$Bytes)

    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes))
}

function Test-JournalState {
    param($Actual, $Expected, [switch]$AfterRename)

    if ($null -eq $Actual -or $null -eq $Expected) { return $null -eq $Actual -and $null -eq $Expected }
    if ($Actual.Hash -cne $Expected.Hash -or $Actual['Type'] -cne $Expected['Type']) { return $false }
    if ($AfterRename) {
        # Volume and NTFS file index survive a rename; creation time can tunnel.
        return $Actual.Identity.Substring(0, 24) -ceq $Expected.Identity.Substring(0, 24)
    }
    return $Actual.Identity -ceq $Expected.Identity
}

function Get-ConfigurationJournalLocation {
    param(
        [ValidateSet('Project', 'User')][string]$Scope,
        [string]$Root,
        [string]$LocalAppDataPath = $env:LOCALAPPDATA
    )

    $rootPath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
    $rootIdentity = Get-JournalDirectoryIdentity -Path $rootPath
    if ($Scope -eq 'Project') {
        $top = Get-GitPath -RepositoryPath $rootPath -GitArgument '--show-toplevel'
        if ([IO.Path]::GetFullPath($top) -ne $rootPath) { throw 'Expected the individual worktree root.' }
        $anchor = [IO.Path]::GetFullPath((Get-GitPath -RepositoryPath $rootPath -GitArgument '--absolute-git-dir'))
        $metadata = Join-Path $anchor 'developer-environment'
        $receipts = Join-Path $metadata 'receipts'
        $transactions = Join-Path $metadata 'transactions'
    }
    else {
        $anchor = [IO.Path]::GetFullPath($LocalAppDataPath)
        $metadata = Join-Path $anchor 'DeveloperEnvironment'
        $receipts = Join-Path $metadata 'Receipts'
        $transactions = Join-Path $metadata 'Transactions'
    }
    foreach ($directory in @($rootPath, $anchor)) {
        if (-not (Test-JournalVolume -Path $directory)) {
            throw "Journal operations require a local NTFS path: $directory"
        }
    }
    @{
        Scope = $Scope; Root = $rootPath; RootIdentity = $rootIdentity
        Anchor = $anchor; AnchorIdentity = Get-JournalDirectoryIdentity -Path $anchor
        Metadata = $metadata; Receipts = $receipts; Transactions = $transactions
    }
}

function Test-JournalVolume {
    param([string]$Path)

    if ($Path -notmatch '^[A-Za-z]:\\') { return $false }
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Path))
    return $drive.DriveType -eq [IO.DriveType]::Fixed -and $drive.DriveFormat -eq 'NTFS'
}

function Resolve-JournalOperationPath {
    param($Location, [string]$Id, $Operation, [int]$Index)

    if ($Operation.Kind -isnot [string] -or $Operation.Kind -cnotin @('File', 'Receipt') -or
        $Operation.RelativePath -isnot [string]) {
        throw 'Unsupported journal operation kind or path.'
    }
    $relative = ConvertTo-ReceiptRelativePath -Value $Operation.RelativePath -Location 'Journal operation'
    if ($relative -match '(^|[\\/])CON(?:IN|OUT)\$(?:[.\\/]|$)') { throw 'Device paths are not journal destinations.' }
    if ($Operation.Kind -ceq 'Receipt') {
        if ($relative -ne [IO.Path]::GetFileName($relative) -or $relative -notlike '*.json') {
            throw 'Expected a receipt JSON filename.'
        }
        $target = Join-Path $Location.Receipts $relative
    }
    else {
        if ($relative -match '(^|[\\/])\.developer-environment-txn-') { throw 'Reserved journal filename.' }
        $target = Join-Path $Location.Root $relative
        if ((Test-PathIsWithinDirectory -ParentPath $Location.Metadata -ChildPath $target) -or
            ($Location.Scope -eq 'Project' -and
             (Test-PathIsWithinDirectory -ParentPath $Location.Anchor -ChildPath $target))) {
            throw "File operation targets transaction or Git metadata: $target"
        }
    }
    $parent = [IO.Path]::GetDirectoryName($target)
    if ($Operation.Kind -ceq 'File') {
        # A DOS short name can bypass a lexical containment check.
        Assert-SafeDestinationParent -RepositoryRoot $Location.Root -Path $target
        $metadataItem = Get-ExistingItem $Location.Metadata
        $reserved = if ($metadataItem) { Get-ReceiptObjectIdentity -Path $Location.Metadata }
        for ($directory = $parent; $directory; $directory = [IO.Path]::GetDirectoryName($directory)) {
            $identity = Get-JournalDirectoryIdentity -Path $directory
            if ($identity -eq $reserved -or ($Location.Scope -eq 'Project' -and $identity -eq $Location.AnchorIdentity)) {
                throw "File operation resolves into transaction or Git metadata: $target"
            }
            if ($identity -eq $Location.RootIdentity) { break }
        }
    }
    $prefix = ".developer-environment-txn-$Id-$Index"
    @{
        Target = $target; Parent = $parent
        Stage = Join-Path $parent "$prefix.stage"
        Backup = Join-Path $parent "$prefix.backup"
    }
}

function Invoke-JournalCheckpoint {
    param([scriptblock]$Checkpoint, [string]$Phase, [string]$Path)

    if ($Checkpoint) { $null = & $Checkpoint $Phase $Path }
}

function Add-JournalRecord {
    param([string]$Path, $Record, [string]$Identity, [scriptblock]$Checkpoint, [string]$During)

    $null = Get-JournalDirectoryIdentity -Path ([IO.Path]::GetDirectoryName($Path))
    if ($Identity) {
        $state = Get-JournalFileState -Path $Path
        if (-not $state -or $state.Identity -cne $Identity) { throw "Journal changed: $Path" }
        $mode = [IO.FileMode]::Append
    }
    else { $mode = [IO.FileMode]::CreateNew }

    $stream = [IO.File]::Open($Path, $mode, [IO.FileAccess]::Write, [IO.FileShare]::Read)
    try {
        if (-not $Identity) {
            $Record.JournalIdentity = Get-ReceiptObjectIdentity -Path $Path
        }
        $payload = ConvertTo-Json -InputObject $Record -Compress -Depth 12
        $encoded = [Text.Encoding]::UTF8.GetBytes($payload)
        $frame = [Text.Encoding]::UTF8.GetBytes("$(Get-JournalHash -Bytes $encoded) $payload")
        $stream.Write($frame)
        if ($During) {
            $stream.Flush($true)
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase $During -Path $Path
        }
        $stream.WriteByte(10)
        $stream.Flush($true)
    }
    finally { $stream.Dispose() }
}

function Read-JournalRecord {
    param([string]$Path)

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $end = [Array]::LastIndexOf($bytes, [byte]10)
    if ($end -lt 0) { throw "Incomplete journal bootstrap; preserving evidence: $Path" }
    # Only a newline-terminated, checksum-verified frame is authoritative.
    foreach ($line in $encoding.GetString($bytes, 0, $end).Split([char]10)) {
        if ($line -cnotmatch '^([0-9A-F]{64}) (.+)$') { throw "Malformed journal frame: $Path" }
        $hash = $Matches[1]
        $payload = $Matches[2]
        if ((Get-JournalHash -Bytes ($encoding.GetBytes($payload))) -cne $hash) { throw "Corrupt journal frame: $Path" }
        $record = ConvertFrom-Json -InputObject $payload -AsHashtable -DateKind String -ErrorAction Stop
        if ($record -isnot [System.Collections.IDictionary] -or
            (ConvertTo-Json -InputObject $record -Compress -Depth 12) -cne $payload) {
            throw "Noncanonical or malformed journal record: $Path"
        }
        $record
    }
}

function Assert-JournalRecordShape {
    param($Record, [string[]]$Names)

    if ($Record -isnot [System.Collections.IDictionary] -or
        $Record.Count -ne $Names.Count -or @($Record.Keys | Where-Object { $_ -cnotin $Names }).Count) {
        throw 'Unexpected journal record fields.'
    }
}

function Assert-JournalIdentity {
    param($Value)

    if ($Value -isnot [string] -or $Value -cnotmatch '^[0-9a-f]{40}$') { throw 'Invalid journal identity.' }
}

function Assert-JournalHash {
    param($Value)

    if ($Value -isnot [string] -or $Value -cnotmatch '^[0-9A-F]{64}$') { throw 'Invalid journal hash.' }
}

function Read-ConfigurationJournal {
    param($Location, [string]$Id)

    if ($Id -cnotmatch '^[0-9a-f]{32}$') { throw 'Invalid transaction UUID.' }
    $path = Join-Path $Location.Transactions "$Id.jsonl"
    $state = Get-JournalFileState -Path $path
    if (-not $state) { return }
    $records = @(Read-JournalRecord -Path $path)
    $header = $records[0]
    if ($header.Version -eq 2) {
        return Read-ProjectJournal -Location $Location -Id $Id -Path $path -State $state -Records $records
    }
    Assert-JournalRecordShape -Record $header -Names @(
        'Version', 'Id', 'Scope', 'Root', 'RootIdentity', 'Anchor', 'AnchorIdentity', 'StoreIdentity',
        'JournalIdentity', 'Operations'
    )
    if ($header.Version -isnot [long] -or $header.Version -ne 1 -or $header.Id -cne $Id -or
        $header.Scope -cne $Location.Scope -or $header.Root -ne $Location.Root -or
        $header.RootIdentity -cne $Location.RootIdentity -or $header.Anchor -ne $Location.Anchor -or
        $header.AnchorIdentity -cne $Location.AnchorIdentity -or
        $header.JournalIdentity -cne $state.Identity -or
        $header.StoreIdentity -cne (Get-JournalDirectoryIdentity -Path $Location.Transactions) -or
        $header.Operations -isnot [array] -or -not $header.Operations.Count) {
        throw "Invalid journal version, location or operation list: $path"
    }

    $operations = [Collections.Generic.List[object]]::new()
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $originalIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $header.Operations.Count; $index++) {
        $operation = $header.Operations[$index]
        Assert-JournalRecordShape -Record $operation -Names @('Kind', 'RelativePath', 'ParentIdentity', 'Original', 'IntendedHash')
        Assert-JournalIdentity -Value $operation.ParentIdentity
        if ($null -ne $operation.Original) {
            Assert-JournalRecordShape -Record $operation.Original -Names @('Identity', 'Hash')
            Assert-JournalIdentity -Value $operation.Original.Identity
            Assert-JournalHash -Value $operation.Original.Hash
            if (-not $originalIds.Add($operation.Original.Identity.Substring(0, 24))) {
                throw 'Multiple journal paths identify the same original object.'
            }
        }
        if ($null -ne $operation.IntendedHash) { Assert-JournalHash -Value $operation.IntendedHash }
        elseif (-not $operation.Original -or $operation.Kind -eq 'Receipt') { throw 'Invalid removal operation.' }
        $operationPaths = Resolve-JournalOperationPath -Location $Location -Id $Id -Operation $operation -Index $index
        foreach ($candidate in @($operationPaths.Target, $operationPaths.Backup, $operationPaths.Stage)) {
            if (-not $paths.Add($candidate)) { throw "Overlapping journal paths: $candidate" }
        }
        $operations.Add(@{ Plan = $operation; Paths = $operationPaths; Intended = $null })
    }

    $phase = 'Preparing'
    $stageIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($index = 1; $index -lt $records.Count; $index++) {
        $record = $records[$index]
        if ($record.Phase -ceq 'Stage' -and $phase -eq 'Preparing') {
            Assert-JournalRecordShape -Record $record -Names @('Phase', 'Index', 'Identity')
            Assert-JournalIdentity -Value $record.Identity
            if ($record.Index -isnot [long] -or $record.Index -lt 0 -or $record.Index -ge $operations.Count) {
                throw 'Invalid journal stage index.'
            }
            $operation = $operations[$record.Index]
            if (-not $operation.Plan.IntendedHash -or $operation.Intended -or
                -not $stageIds.Add($record.Identity.Substring(0, 24)) -or
                $originalIds.Contains($record.Identity.Substring(0, 24))) {
                throw 'Inconsistent journal stage identity.'
            }
            $operation.Intended = @{ Identity = $record.Identity; Hash = $operation.Plan.IntendedHash }
            continue
        }
        $next = switch ($phase) {
            'Preparing' { 'Prepared' }
            'Prepared' { 'Applying' }
            'Applying' { 'CommitDecided' }
        }
        if (-not $next -or $record.Phase -isnot [string] -or $record.Phase -cne $next) {
            throw 'Invalid journal phase transition.'
        }
        if ($next -eq 'CommitDecided') {
            Assert-JournalRecordShape -Record $record -Names @('Phase', 'Installed')
            if ($record.Installed -isnot [array] -or $record.Installed.Count -ne $operations.Count) {
                throw 'Invalid commit decision.'
            }
            for ($operationIndex = 0; $operationIndex -lt $operations.Count; $operationIndex++) {
                $operation = $operations[$operationIndex]
                $installed = $record.Installed[$operationIndex]
                if ($operation.Intended) {
                    Assert-JournalIdentity -Value $installed
                    if ($installed.Substring(0, 24) -cne $operation.Intended.Identity.Substring(0, 24)) {
                        throw 'Installed identity does not match the staged object.'
                    }
                    $operation.Intended.Identity = $installed
                }
                elseif ($null -ne $installed) { throw 'Removal has an installed identity.' }
            }
        }
        else { Assert-JournalRecordShape -Record $record -Names @('Phase') }
        if ($next -eq 'Prepared' -and @($operations | Where-Object { $_.Plan.IntendedHash -and -not $_.Intended }).Count) {
            throw 'Prepared journal is missing a stage identity.'
        }
        $phase = $next
    }
    @{ Path = $path; State = $state; Phase = $phase; Operations = $operations }
}

function Get-JournalOperationState {
    param($Operation)

    $paths = $Operation.Paths
    $typed = $Operation.ContainsKey('Type')
    if ($typed -and $Operation.Parent) {
        Assert-SafeDestinationParent -RepositoryRoot ([IO.Path]::GetPathRoot($paths.Parent)) -Path $paths.Target
        if (-not (Get-ExistingItem $paths.Parent)) {
            return @{ Target = $null; Stage = $null; Backup = $null }
        }
        $parentIdentity = Get-JournalDirectoryIdentity -Path $paths.Parent
        if (-not $Operation.Parent.Intended -or
            $parentIdentity.Substring(0, 24) -cne $Operation.Parent.Intended.Identity.Substring(0, 24)) {
            throw "Journal destination parent changed: $($paths.Parent)"
        }
    }
    elseif ((Get-JournalDirectoryIdentity -Path $paths.Parent) -cne $Operation.Plan.ParentIdentity) {
        throw "Journal destination parent changed: $($paths.Parent)"
    }
    @{
        Target = Get-JournalFileState -Path $paths.Target -Typed:$typed -ParentVerified
        Stage = Get-JournalFileState -Path $paths.Stage -Typed:$typed -ParentVerified
        Backup = Get-JournalFileState -Path $paths.Backup -Typed:$typed -ParentVerified
    }
}

function Assert-JournalRecoveryState {
    param($Operation, $State, [string]$Phase)

    $original = $Operation.Plan.Original
    $intended = $Operation.Intended
    $path = $Operation.Paths.Target
    $atOriginal = Test-JournalState -Actual $State.Target -Expected $original -AfterRename:($Phase -eq 'Applying')
    $atIntended = Test-JournalState -Actual $State.Target -Expected $intended -AfterRename:($Phase -eq 'Applying')
    if ($State.Stage) {
        $emptyStage = ($Phase -eq 'Preparing' -or ($Operation.ContainsKey('Type') -and $Phase -eq 'Applying')) -and
            $intended -and -not $intended['Type'] -and
            $State.Stage.Identity -ceq $intended.Identity -and $State.Stage.Hash -ceq (Get-JournalHash -Bytes @())
        if ((-not $emptyStage -and -not (Test-JournalState -Actual $State.Stage -Expected $intended)) -or
            ($State.Target -and $atIntended)) { throw "Unexpected stage for '$path'." }
    }
    if ($State.Backup -and (-not (Test-JournalState -Actual $State.Backup -Expected $original) -or $atOriginal)) {
        throw "Unexpected backup for '$path'."
    }
    switch ($Phase) {
        'CommitDecided' {
            if (-not $atIntended -or $State.Stage) { throw "Committed state does not match '$path'." }
        }
        'Applying' {
            if ((-not $atOriginal -and $original -and -not $State.Backup) -or
                ($State.Target -and -not ($atOriginal -or $atIntended))) {
                throw "Cannot safely roll back '$path'."
            }
        }
        default {
            if (-not $atOriginal -or $State.Backup) { throw "Unexpected destination state before applying: '$path'." }
        }
    }
}

. (Join-Path $PSScriptRoot 'ProjectTransactionJournal.ps1')

function Repair-ConfigurationJournal {
    param(
        [ValidateSet('Project', 'User')][string]$Scope,
        [string]$Root,
        [string]$LocalAppDataPath = $env:LOCALAPPDATA,
        [string]$Id,
        [scriptblock]$Checkpoint
    )

    $ErrorActionPreference = 'Stop'
    $location = Get-ConfigurationJournalLocation -Scope $Scope -Root $Root -LocalAppDataPath $LocalAppDataPath
    Assert-SafeDestinationParent -RepositoryRoot $location.Anchor -Path (Join-Path $location.Transactions 'probe')
    if (-not (Get-ExistingItem $location.Transactions)) { return 'Absent' }
    $journal = Read-ConfigurationJournal -Location $location -Id $Id
    if (-not $journal) { return 'Absent' }
    if ($journal.ContainsKey('Shared')) {
        Assert-ProjectJournalPending -Journal $journal
        if ($journal.FinalOutcome) { return Complete-ProjectJournal -Journal $journal -Checkpoint $Checkpoint }
        if ($journal.Phase -eq 'Preparing') {
            # Version 2 has not staged or published anything yet. In particular,
            # a sibling could have changed the exclude before our marker existed.
            foreach ($operation in $journal.Operations) {
                if ((Get-ExistingItem $operation.Paths.Stage) -or (Get-ExistingItem $operation.Paths.Backup)) {
                    throw "Unexpected artifacts for a project journal that never started: '$($journal.Path)'."
                }
            }
            Add-ProjectJournalFinalization -Journal $journal -Outcome RolledBack
            return Complete-ProjectJournal -Journal $journal -Checkpoint $Checkpoint
        }
    }
    $phase = $journal.Phase
    $prunes = @()
    if ($journal.ContainsKey('Shared')) {
        $prunes = @($journal.Operations | Where-Object Type -eq 'Prune')
        if ($journal.PayloadCleaned) {
            return Complete-ProjectJournalDirectoryCleanup -Journal $journal -Operations $prunes -Checkpoint $Checkpoint
        }
    }
    $checkDirectoryContents = $phase -eq 'Applying' -and $journal.ContainsKey('Shared')
    $verifiedPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $managedDirectories = [Collections.Generic.List[string]]::new()
    foreach ($operation in $journal.Operations) {
        $state = Get-JournalOperationState -Operation $operation
        if ($operation.ContainsKey('Type') -and $operation.Type -eq 'Prune') {
            Assert-JournalRecoveryState -Operation $operation -State $state -Phase Preparing
            continue
        }
        Assert-JournalRecoveryState -Operation $operation -State $state -Phase $phase
        if ($checkDirectoryContents) {
            foreach ($slot in @('Target', 'Stage', 'Backup')) {
                if (-not $state[$slot]) { continue }
                $path = $operation.Paths[$slot]
                $null = $verifiedPaths.Add($path)
                if ($state[$slot]['Type'] -eq 'Directory') { $managedDirectories.Add($path) }
            }
        }
    }
    # Check only immediate children of verified directories. Each published
    # descendant directory is checked in its own right; a stage has no planned
    # children. Missing objects may already have been removed by a prior retry.
    foreach ($directory in $managedDirectories) {
        foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($directory)) {
            if (-not $verifiedPaths.Remove($child)) {
                throw "Cannot safely roll back: unexpected entry '$child' in transaction-created directory '$directory'."
            }
        }
    }
    for ($index = $journal.Operations.Count - 1; $index -ge 0; $index--) {
        $operation = $journal.Operations[$index]
        if ($operation.ContainsKey('Type') -and $operation.Type -eq 'Prune') { continue }
        $paths = $operation.Paths
        $state = Get-JournalOperationState -Operation $operation
        Assert-JournalRecoveryState -Operation $operation -State $state -Phase $phase
        if ($phase -eq 'Applying') {
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeRollback' -Path $paths.Target
            $state = Get-JournalOperationState -Operation $operation
            Assert-JournalRecoveryState -Operation $operation -State $state -Phase $phase
            if ($state.Target -and (Test-JournalState -Actual $state.Target -Expected $operation.Intended -AfterRename)) {
                Remove-JournalObject -Path $paths.Target -State $state.Target
                Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'DuringRollback' -Path $paths.Target
            }
            $state = Get-JournalOperationState -Operation $operation
            Assert-JournalRecoveryState -Operation $operation -State $state -Phase $phase
            if ($state.Backup) { Move-JournalObject -Source $paths.Backup -Destination $paths.Target -State $state.Backup }
            $restored = Get-JournalOperationState -Operation $operation
            Assert-JournalRecoveryState -Operation $operation -State $restored -Phase $phase
            if ($operation.Plan.Original -and
                -not (Test-JournalState -Actual $restored.Target -Expected $operation.Plan.Original)) {
                # Restore creation time if the restore rename itself tunneled it.
                $fileTime = [Convert]::ToInt64($operation.Plan.Original.Identity.Substring(24), 16)
                if ($restored.Target['Type'] -eq 'Link') {
                    Set-ReceiptLinkCreationTime -Path $paths.Target -FileTime $fileTime
                }
                else { [IO.File]::SetCreationTimeUtc($paths.Target, [datetime]::FromFileTimeUtc($fileTime)) }
            }
        }
        elseif ($phase -eq 'CommitDecided' -and $state.Backup) {
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeBackupCleanup' -Path $paths.Backup
            $state = Get-JournalOperationState -Operation $operation
            Assert-JournalRecoveryState -Operation $operation -State $state -Phase $phase
            if (-not $state.Backup) { throw "Backup disappeared during cleanup: '$($paths.Backup)'." }
            Remove-JournalObject -Path $paths.Backup -State $state.Backup
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'DuringCommittedCleanup' -Path $paths.Backup
        }
        $state = Get-JournalOperationState -Operation $operation
        Assert-JournalRecoveryState -Operation $operation -State $state -Phase $phase
        if ($state.Stage) { Remove-JournalObject -Path $paths.Stage -State $state.Stage }
    }
    $outcome = if ($phase -eq 'CommitDecided') { 'Committed' } else { 'RolledBack' }
    foreach ($operation in $journal.Operations) {
        $state = Get-JournalOperationState -Operation $operation
        $expected = if ($outcome -eq 'Committed' -and
            -not ($operation.ContainsKey('Type') -and $operation.Type -eq 'Prune')) { $operation.Intended }
            else { $operation.Plan.Original }
        if ($state.Stage -or $state.Backup -or -not (Test-JournalState -Actual $state.Target -Expected $expected)) {
            throw "Journal cleanup is incomplete at '$($operation.Paths.Target)'."
        }
    }
    if (-not (Test-JournalState -Actual (Get-JournalFileState -Path $journal.Path) -Expected $journal.State)) {
        throw "Journal changed during recovery: $($journal.Path)"
    }
    if ($journal.ContainsKey('Shared')) {
        if ($outcome -eq 'Committed' -and $prunes.Count) {
            # Sibling payload backups must be verified and removed before a
            # directory can become empty. Persist that boundary before pruning.
            Add-ProjectJournalRecoveryRecord -Journal $journal -Record @{ Phase = 'PayloadCleaned' }
            return Complete-ProjectJournalDirectoryCleanup -Journal $journal -Operations $prunes -Checkpoint $Checkpoint
        }
        if ($outcome -eq 'RolledBack') {
            foreach ($parent in $journal.Header.Parents) {
                if ((Get-JournalDirectoryIdentity -Path $parent.Path) -ceq $parent.Identity -and
                    (Get-ProjectJournalDirectoryHash -Path $parent.Path) -ceq $parent.Inventory) {
                    [IO.Directory]::SetLastWriteTimeUtc($parent.Path, [datetime]::new($parent.WriteTime, [DateTimeKind]::Utc))
                }
            }
        }
        Add-ProjectJournalFinalization -Journal $journal -Outcome $outcome
        return Complete-ProjectJournal -Journal $journal -Checkpoint $Checkpoint
    }
    [IO.File]::Delete($journal.Path)
    return $outcome
}

function Move-JournalObject {
    param([string]$Source, [string]$Destination, $State)

    if ($State['Type'] -eq 'Directory') { [IO.Directory]::Move($Source, $Destination) }
    else { [IO.File]::Move($Source, $Destination) }
}

function Remove-JournalObject {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'The public command approves the complete transaction or recovery before verified cleanup.')]
    param([string]$Path, $State)

    if ($State['Type'] -eq 'Directory') { [IO.Directory]::Delete($Path, $false) }
    else { [IO.File]::Delete($Path) }
}

function Invoke-ConfigurationJournal {
    param(
        [ValidateSet('Project', 'User')][string]$Scope,
        [string]$Root,
        [string]$LocalAppDataPath = $env:LOCALAPPDATA,
        [object[]]$Operations,
        [guid]$Id = [guid]::NewGuid(),
        [scriptblock]$Checkpoint
    )

    $ErrorActionPreference = 'Stop'
    if (-not $Operations.Count) { throw 'A journal requires at least one operation.' }
    $location = Get-ConfigurationJournalLocation -Scope $Scope -Root $Root -LocalAppDataPath $LocalAppDataPath
    $key = $Id.ToString('N')
    $path = Join-Path $location.Transactions "$key.jsonl"
    $plan = [Collections.Generic.List[object]]::new()
    $targets = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $originalIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $Operations.Count; $index++) {
        $inputOperation = $Operations[$index]
        $paths = Resolve-JournalOperationPath -Location $location -Id $key -Operation $inputOperation -Index $index
        foreach ($candidate in @($paths.Target, $paths.Stage, $paths.Backup)) {
            if (-not $targets.Add($candidate)) { throw "Overlapping journal paths: $candidate" }
        }
        $parentIdentity = Get-JournalDirectoryIdentity -Path $paths.Parent
        $original = Get-JournalFileState -Path $paths.Target
        if (-not (Test-JournalState -Actual $original -Expected $inputOperation.Original)) {
            throw "Original state changed since planning: $($paths.Target)"
        }
        if ($original -and -not $originalIds.Add($original.Identity.Substring(0, 24))) {
            throw 'Multiple journal paths identify the same original object.'
        }
        if ((Get-JournalFileState -Path $paths.Stage) -or (Get-JournalFileState -Path $paths.Backup)) {
            throw "Journal temporary path already exists for '$($paths.Target)'."
        }
        $hash = $null
        if ($null -ne $inputOperation.Bytes) {
            if ($inputOperation.Bytes -isnot [byte[]]) { throw 'Expected a byte array for the intended file.' }
            $hash = Get-JournalHash -Bytes $inputOperation.Bytes
        }
        elseif (-not $original -or $inputOperation.Kind -eq 'Receipt') { throw 'Invalid removal operation.' }
        $plan.Add([ordered]@{
            Kind = $inputOperation.Kind; RelativePath = $inputOperation.RelativePath
            ParentIdentity = $parentIdentity; Original = $original; IntendedHash = $hash
        })
    }

    Assert-SafeDestinationParent -RepositoryRoot $location.Anchor -Path $path
    $null = [IO.Directory]::CreateDirectory($location.Transactions)
    $header = [ordered]@{
        Version = 1; Id = $key; Scope = $location.Scope; Root = $location.Root
        RootIdentity = $location.RootIdentity; Anchor = $location.Anchor; AnchorIdentity = $location.AnchorIdentity
        StoreIdentity = Get-JournalDirectoryIdentity -Path $location.Transactions; Operations = $plan.ToArray()
    }
    $identity = $null
    try {
        Add-JournalRecord -Path $path -Record $header -Checkpoint $Checkpoint -During 'DuringJournalCreation'
        $identity = Get-ReceiptObjectIdentity -Path $path
        $journal = Read-ConfigurationJournal -Location $location -Id $key
        for ($index = 0; $index -lt $plan.Count; $index++) {
            $operation = $journal.Operations[$index]
            if (-not $operation.Plan.IntendedHash) { continue }
            $state = Get-JournalOperationState -Operation $operation
            Assert-JournalRecoveryState -Operation $operation -State $state -Phase 'Preparing'
            $stage = $operation.Paths.Stage
            $stream = [IO.File]::Open($stage, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            try {
                Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterStageCreate' -Path $stage
                $stageIdentity = Get-ReceiptObjectIdentity -Path $stage
                Add-JournalRecord -Path $path -Identity $identity -Record @{ Phase = 'Stage'; Index = $index; Identity = $stageIdentity }
                Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'DuringStaging' -Path $stage
                $bytes = $Operations[$index].Bytes
                if ($Checkpoint -and $bytes.Length -gt 1) {
                    $firstChunkLength = [int][Math]::Floor($bytes.Length / 2)
                    $stream.Write($bytes, 0, $firstChunkLength)
                    $stream.Flush($true)
                    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'DuringStagePayload' -Path $stage
                    $stream.Write($bytes, $firstChunkLength, $bytes.Length - $firstChunkLength)
                }
                else { $stream.Write($bytes) }
                $stream.Flush($true)
            }
            finally { $stream.Dispose() }
        }

        $journal = Read-ConfigurationJournal -Location $location -Id $key
        foreach ($operation in $journal.Operations) {
            $state = Get-JournalOperationState -Operation $operation
            Assert-JournalRecoveryState -Operation $operation -State $state -Phase 'Preparing'
            if (-not (Test-JournalState -Actual $state.Stage -Expected $operation.Intended)) {
                throw "Stage is not prepared: $($operation.Paths.Stage)"
            }
        }
        Add-JournalRecord -Path $path -Identity $identity -Record @{ Phase = 'Prepared' }
        Add-JournalRecord -Path $path -Identity $identity -Record @{ Phase = 'Applying' }
        foreach ($operation in $journal.Operations) {
            $paths = $operation.Paths
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeBackup' -Path $paths.Target
            $state = Get-JournalOperationState -Operation $operation
            if (-not (Test-JournalState -Actual $state.Target -Expected $operation.Plan.Original) -or
                -not (Test-JournalState -Actual $state.Stage -Expected $operation.Intended) -or $state.Backup) {
                throw "Prepared operation changed: $($paths.Target)"
            }
            if ($state.Target) { [IO.File]::Move($paths.Target, $paths.Backup) }
            $phase = if ($operation.Plan.Kind -eq 'Receipt') { 'DuringReceiptReplacement' } else { 'AfterBackup' }
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase $phase -Path $paths.Target
            $state = Get-JournalOperationState -Operation $operation
            if ($state.Target -or -not (Test-JournalState -Actual $state.Backup -Expected $operation.Plan.Original) -or
                -not (Test-JournalState -Actual $state.Stage -Expected $operation.Intended)) {
                throw "Backup or stage changed: $($paths.Target)"
            }
            if ($operation.Intended) { [IO.File]::Move($paths.Stage, $paths.Target) }
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterReplacement' -Path $paths.Target
        }
        Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeCommitDecision' -Path $path
        $installed = [Collections.Generic.List[object]]::new()
        foreach ($operation in $journal.Operations) {
            $state = Get-JournalOperationState -Operation $operation
            if ($state.Stage -or -not (Test-JournalState -Actual $state.Target -Expected $operation.Intended -AfterRename)) {
                throw "Intended state missing before commit: $($operation.Paths.Target)"
            }
            if (-not (Test-JournalState -Actual $state.Backup -Expected $operation.Plan.Original)) {
                throw "Original backup missing before commit: $($operation.Paths.Backup)"
            }
            $installed.Add($(if ($state.Target) { $state.Target.Identity }))
        }
        $decision = @{ Path = $path; Identity = $identity
            Record = @{ Phase = 'CommitDecided'; Installed = $installed.ToArray() }
            Checkpoint = $Checkpoint; During = 'DuringCommitDecision' }
        Add-JournalRecord @decision
    }
    catch {
        $failure = $_
        if ($identity) {
            try { $outcome = Repair-ConfigurationJournal -Scope $Scope -Root $Root -LocalAppDataPath $LocalAppDataPath -Id $key }
            catch { throw "Transaction failed: $failure. Recovery incomplete: $_" }
            if ($outcome -eq 'Committed') { return $outcome }
        }
        throw $failure
    }
    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterCommitDecision' -Path $path
    Repair-ConfigurationJournal -Scope $Scope -Root $Root -LocalAppDataPath $LocalAppDataPath -Id $key -Checkpoint $Checkpoint
}
