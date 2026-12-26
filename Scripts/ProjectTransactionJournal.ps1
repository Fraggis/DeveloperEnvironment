#Requires -Version 7.7.1

function Get-ProjectJournalGitLocation {
    param([string]$Root)

    $start = (Get-Item -LiteralPath $Root -ErrorAction Stop).FullName
    $resolved = @(& git -C $start rev-parse --show-toplevel --absolute-git-dir --git-common-dir --git-path info/exclude 2>&1)
    if ($LASTEXITCODE -ne 0 -or $resolved.Count -ne 4 -or @($resolved | Where-Object { $_ -isnot [string] -or -not $_ }).Count) {
        throw "Cannot resolve Git worktree metadata for '$Root': $($resolved -join ' ')"
    }
    @{
        Root = [IO.Path]::GetFullPath($resolved[0]); Anchor = [IO.Path]::GetFullPath($resolved[1])
        Common = [IO.Path]::GetFullPath($resolved[2], $start); Exclude = [IO.Path]::GetFullPath($resolved[3], $start)
    }
}

function Get-ProjectJournalMarkerPath {
    param([string]$Common, [string]$Id)

    Join-Path $Common "developer-environment\pending-exclude\$Id.jsonl"
}

function Assert-ProjectJournalMarker {
    param($Journal, [string]$Path)

    $header = $Journal.Header
    $state = Get-JournalFileState -Path $Path
    if (-not $state) { throw "Pending Git exclude record is missing: '$Path'." }
    $records = @(Read-JournalRecord -Path $Path)
    if ($records.Count -ne 1) { throw "Invalid pending Git exclude record: '$Path'." }
    $record = $records[0]
    Assert-JournalRecordShape -Record $record -Names @(
        'Version','Id','Root','RootIdentity','Anchor','AnchorIdentity','CommonIdentity','OwnerIdentity','JournalIdentity'
    )
    if ($record.Version -isnot [long] -or $record.Version -ne 1 -or $record.Id -cne $header.Id -or
        $record.Root -cne $header.Root -or $record.RootIdentity -cne $header.RootIdentity -or
        $record.Anchor -cne $header.Anchor -or $record.AnchorIdentity -cne $header.AnchorIdentity -or
        $record.CommonIdentity -cne $header.CommonIdentity -or $record.OwnerIdentity -cne $header.JournalIdentity -or
        $record.JournalIdentity -cne $state.Identity -or -not $header.Shared) {
        throw "Pending Git exclude record does not match its authoritative worktree journal: '$Path'. Preserve both for recovery."
    }
}

function Assert-ProjectJournalPending {
    param($Journal)

    if (-not $Journal.Shared) { return }
    $path = Get-ProjectJournalMarkerPath -Common $Journal.Header.Common -Id $Journal.Header.Id
    Assert-SafeDestinationParent -RepositoryRoot $Journal.Header.Common -Path $path
    if (Get-ExistingItem $path) { Assert-ProjectJournalMarker -Journal $Journal -Path $path }
    elseif (-not $Journal.FinalOutcome -and $Journal.Phase -ne 'Preparing') {
        throw "Journal is missing its pending Git exclude record: '$path'. Preserve the remaining recovery evidence."
    }
}

function Add-ProjectJournalFinalization {
    param($Journal, [string]$Outcome)

    Add-ProjectJournalRecoveryRecord -Journal $Journal -Record @{ Phase = 'Finalized'; Outcome = $Outcome }
    $Journal.FinalOutcome = $Outcome
}

function Add-ProjectJournalRecoveryRecord {
    param($Journal, $Record)

    if (-not (Test-JournalState -Actual (Get-JournalFileState -Path $Journal.Path) -Expected $Journal.State)) {
        throw "Journal changed before recording recovery progress: '$($Journal.Path)'."
    }
    # Discard only an incomplete trailing frame before appending. The caller
    # already verified the full journal and reconciled the preceding frames.
    $bytes = [IO.File]::ReadAllBytes($Journal.Path)
    $length = [Array]::LastIndexOf($bytes, [byte]10) + 1
    if ($bytes.Length -ne $length) {
        $stream = [IO.File]::Open($Journal.Path, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::Read)
        try { $stream.SetLength($length); $stream.Flush($true) }
        finally { $stream.Dispose() }
    }
    Add-JournalRecord -Path $Journal.Path -Identity $Journal.State.Identity -Record $Record
    $Journal.State = Get-JournalFileState -Path $Journal.Path
}

function Complete-ProjectJournal {
    param($Journal, [scriptblock]$Checkpoint)

    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterSharedFinalization' -Path $Journal.Path
    if (-not (Test-JournalState -Actual (Get-JournalFileState -Path $Journal.Path) -Expected $Journal.State)) {
        throw "Journal changed before releasing shared state: '$($Journal.Path)'."
    }
    Assert-ProjectJournalPending -Journal $Journal
    if ($Journal.Shared) {
        $path = Get-ProjectJournalMarkerPath -Common $Journal.Header.Common -Id $Journal.Header.Id
        if (Get-ExistingItem $path) { [IO.File]::Delete($path) }
        Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterPendingRecordRemoval' -Path $path
    }
    if (-not (Test-JournalState -Actual (Get-JournalFileState -Path $Journal.Path) -Expected $Journal.State)) {
        throw "Journal changed during finalization: '$($Journal.Path)'."
    }
    [IO.File]::Delete($Journal.Path)
    $Journal.FinalOutcome
}


function Resolve-ProjectJournalOperation {
    param($Location, $GitLocation, [string]$Id, $Plan, [int]$Index, $Directories)

    if ($Plan.Area -isnot [string] -or $Plan.Area -cnotin @('Project','Receipt','Exclude') -or
        $Plan.Kind -isnot [string] -or $Plan.Kind -cnotin @('File','Link','Directory','Receipt','Prune') -or
        $Plan.RelativePath -isnot [string]) { throw 'Invalid project journal operation.' }
    $relative = ConvertTo-ReceiptRelativePath -Value $Plan.RelativePath -Location 'Project journal'
    if ($relative -match '(^|[\\/])(?:\.developer-environment-txn-|CON(?:IN|OUT)\$(?:[.\\/]|$))') {
        throw 'Reserved project journal path.'
    }
    switch ($Plan.Area) {
        'Project' {
            if ($Plan.Kind -eq 'Receipt') { throw 'Invalid project payload operation.' }
            $target = Join-Path $Location.Root $relative
            foreach ($metadata in @($Location.Anchor, $GitLocation.Common)) {
                if (Test-PathIsWithinDirectory -ParentPath $metadata -ChildPath $target) {
                    throw "Project payload resolves to Git metadata: '$target'."
                }
            }
        }
        'Receipt' {
            if ($Plan.Kind -eq 'Directory' -and $relative -eq 'receipts') { $target = $Location.Receipts }
            elseif (($Plan.Kind -eq 'Receipt' -and $relative -cmatch '^(?:id-)?[0-9a-f]{64}\.json$') -or
                ($Plan.Kind -eq 'File' -and $Plan.Original -and $null -eq $Plan.IntendedHash -and
                    $relative -cmatch '^(?:id-)?[0-9a-f]{64}\.json$')) {
                $target = Join-Path $Location.Receipts $relative
            }
            else { throw 'Invalid journal receipt path.' }
        }
        'Exclude' {
            $target = Join-Path $GitLocation.Common $relative
            if ($Plan.Kind -eq 'Directory') {
                if ($target -eq $GitLocation.Exclude -or
                    -not (Test-PathIsWithinDirectory -ParentPath $target -ChildPath $GitLocation.Exclude)) {
                    throw 'Invalid Git exclude parent operation.'
                }
            }
            elseif ($Plan.Kind -ne 'File' -or $target -ne $GitLocation.Exclude) { throw 'Invalid Git exclude operation.' }
        }
    }
    $parent = [IO.Path]::GetDirectoryName($target)
    Assert-SafeDestinationParent -RepositoryRoot ([IO.Path]::GetPathRoot($target)) -Path $target
    if ($Plan.Area -eq 'Project') {
        for ($directory = $parent; $directory -and $directory -ne $Location.Root;
            $directory = [IO.Path]::GetDirectoryName($directory)) {
            if ((Get-ExistingItem $directory) -and (Get-ReceiptObjectIdentity -Path $directory) -in
                @($Location.AnchorIdentity, $GitLocation.CommonIdentity)) {
                throw "Project payload resolves to Git metadata: '$target'."
            }
        }
    }
    $prefix = Join-Path $parent ".developer-environment-txn-$Id-$Index"
    @{
        Plan = $Plan; Parent = $Directories[$parent]; Intended = $null; Type = $Plan.Kind
        Paths = @{ Target = $target; Parent = $parent; Stage = "$prefix.stage"; Backup = "$prefix.backup" }
    }
}

function Read-ProjectJournal {
    param($Location, [string]$Id, [string]$Path, $State, [array]$Records)

    $header = $Records[0]
    $headerNames = @(
        'Version','Id','Scope','Root','RootIdentity','Anchor','AnchorIdentity','StoreIdentity',
        'JournalIdentity','Common','CommonIdentity','Exclude','Shared','Operations','Parents'
    )
    if ($header.Contains('PublicationRefresh')) { $headerNames += 'PublicationRefresh' }
    Assert-JournalRecordShape -Record $header -Names $headerNames
    $gitLocation = Get-ProjectJournalGitLocation -Root $Location.Root
    $gitLocation.CommonIdentity = Get-JournalDirectoryIdentity -Path $gitLocation.Common
    if ($header.Version -isnot [long] -or $header.Version -ne 2 -or $header.Scope -cne 'Project' -or
        $Location.Scope -ne 'Project' -or $header.Id -cne $Id -or $header.Shared -isnot [bool] -or
        $header.Root -cne $Location.Root -or $header.RootIdentity -cne $Location.RootIdentity -or
        $header.Anchor -cne $Location.Anchor -or $header.AnchorIdentity -cne $Location.AnchorIdentity -or
        $header.StoreIdentity -cne (Get-JournalDirectoryIdentity -Path $Location.Transactions) -or
        $header.JournalIdentity -cne $State.Identity -or $header.Common -cne $gitLocation.Common -or
        $header.CommonIdentity -cne $gitLocation.CommonIdentity -or $header.Exclude -cne $gitLocation.Exclude -or
        $header.Operations -isnot [array] -or -not $header.Operations.Count -or $header.Parents -isnot [array] -or
        -not (Test-PathIsWithinDirectory -ParentPath $gitLocation.Common -ChildPath $gitLocation.Exclude) -or
        -not (Test-JournalVolume -Path $gitLocation.Common)) { throw "Invalid project journal header: '$Path'." }

    $directories = @{}
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $operations = [Collections.Generic.List[object]]::new()
    $parentIds = @{}
    foreach ($plan in $header.Operations) {
        Assert-JournalRecordShape -Record $plan -Names @('Area','Kind','RelativePath','ParentIdentity','Original','IntendedHash')
        $resolution = @{ Location = $Location; GitLocation = $gitLocation; Id = $Id
            Plan = $plan; Index = $operations.Count; Directories = $directories }
        $operation = Resolve-ProjectJournalOperation @resolution
        foreach ($candidate in @($operation.Paths.Target, $operation.Paths.Stage, $operation.Paths.Backup)) {
            if (-not $paths.Add($candidate)) { throw "Overlapping project journal path: '$candidate'." }
        }
        if ($operation.Parent) {
            if ($null -ne $plan.ParentIdentity -or $null -ne $plan.Original) { throw 'Invalid newly created parent claim.' }
        }
        else {
            Assert-JournalIdentity -Value $plan.ParentIdentity
            if ($parentIds.ContainsKey($operation.Paths.Parent) -and $parentIds[$operation.Paths.Parent] -cne $plan.ParentIdentity) {
                throw 'Conflicting parent identities in project journal.'
            }
            $parentIds[$operation.Paths.Parent] = $plan.ParentIdentity
        }
        if ($null -ne $plan.Original) {
            $names = if ($plan.Original.Contains('Type')) { @('Identity','Hash','Type') } else { @('Identity','Hash') }
            Assert-JournalRecordShape -Record $plan.Original -Names $names
            $expectedType = if ($plan.Kind -eq 'Prune') { 'Directory' } else { 'Link' }
            if (($plan.Original.Contains('Type') -and ($plan.Original.Type -cne $expectedType -or $plan.Area -ne 'Project')) -or
                $plan.Kind -eq 'Directory') { throw 'Invalid original object kind.' }
            Assert-JournalIdentity -Value $plan.Original.Identity
            Assert-JournalHash -Value $plan.Original.Hash
            if (-not $ids.Add($plan.Original.Identity.Substring(0, 24))) { throw 'Duplicate original project journal object.' }
        }
        if ($plan.Kind -eq 'Prune' -and ($plan.Area -ne 'Project' -or $operation.Parent -or
            -not $plan.Original -or $plan.Original['Type'] -cne 'Directory' -or
            $plan.Original.Hash -cne (Get-JournalHash -Bytes @()) -or $null -ne $plan.IntendedHash)) {
            throw 'Invalid project directory cleanup intent.'
        }
        if ($null -ne $plan.IntendedHash) { Assert-JournalHash -Value $plan.IntendedHash }
        elseif ($plan.Kind -ne 'Receipt' -and (-not $plan.Original -or $plan.Area -notin @('Project','Receipt'))) {
            throw 'Invalid absent project payload intent.'
        }
        if ($plan.Area -eq 'Receipt' -and $plan.Kind -ne 'Directory' -and $null -ne $plan.IntendedHash) {
            throw 'Receipt writes must be deferred; receipt removals cannot have staged content.'
        }
        if ($plan.Area -eq 'Exclude' -and -not $header.Shared) { throw 'Git exclude requires pending shared evidence.' }
        if ($plan.Kind -eq 'Directory') {
            if ($plan.IntendedHash -cne (Get-JournalHash -Bytes @())) { throw 'Invalid directory intent.' }
            $directories.Add($operation.Paths.Target, $operation)
        }
        $operations.Add($operation)
    }
    if ($header.Contains('PublicationRefresh')) {
        $refresh = $header.PublicationRefresh
        Assert-JournalRecordShape -Record $refresh -Names @('Configuration','SourceIdentity','PackageId')
        Assert-JournalIdentity -Value $refresh.SourceIdentity
        if ($refresh.Configuration -isnot [string] -or [string]::IsNullOrWhiteSpace($refresh.Configuration) -or
            ($null -ne $refresh.PackageId -and $refresh.PackageId -isnot [string])) {
            throw 'Invalid publication refresh selection.'
        }
        $receiptLeaf = if ($null -ne $refresh.PackageId) {
            Get-ReceiptFileName -PackageId $refresh.PackageId -ConfigurationRootIdentity $refresh.SourceIdentity
        }
        else { Get-ReceiptFileName -Configuration $refresh.Configuration }
        $receiptWrites = @($operations | Where-Object Type -ceq 'Receipt')
        if ($receiptWrites.Count -ne 1 -or $receiptWrites[0].Plan.RelativePath -cne $receiptLeaf -or
            @($operations | Where-Object {
                -not $_.Plan.Original -or $_.Plan.Original.Contains('Type') -or
                ($_.Type -ne 'Receipt' -and ($_.Plan.Area -ne 'Project' -or
                    $_.Type -ne 'File' -or -not $_.Plan.IntendedHash))
            }).Count) {
            throw 'Publication refresh must replace existing regular files and exactly its selected receipt.'
        }
    }
    foreach ($parent in $header.Parents) {
        Assert-JournalRecordShape -Record $parent -Names @('Path','Identity','WriteTime','Inventory')
        if ($parent.Path -isnot [string] -or -not $parentIds.ContainsKey($parent.Path) -or
            $parent.Identity -cne $parentIds[$parent.Path] -or $parent.WriteTime -isnot [long] -or
            $parent.WriteTime -lt 0 -or $parent.WriteTime -gt [datetime]::MaxValue.Ticks) {
            throw 'Invalid project parent metadata record.'
        }
        Assert-JournalHash -Value $parent.Inventory
        $parentIds.Remove($parent.Path)
    }
    if ($parentIds.Count) { throw 'Missing project parent metadata record.' }

    $phase = 'Preparing'
    $finalOutcome = $null
    $payloadCleaned = $false
    $lastStage = -1
    foreach ($record in ($Records | Select-Object -Skip 1)) {
        if ($finalOutcome) { throw 'Unexpected record after journal finalization.' }
        switch -CaseSensitive ($record.Phase) {
            'Applying' {
                Assert-JournalRecordShape -Record $record -Names @('Phase')
                if ($phase -ne 'Preparing') { throw 'Invalid Applying record.' }
                $phase = 'Applying'
            }
            'Stage' {
                Assert-JournalRecordShape -Record $record -Names @('Phase','Index','Identity','Hash')
                if ($phase -ne 'Applying' -or $record.Index -isnot [long] -or
                    $record.Index -le $lastStage -or $record.Index -ge $operations.Count) {
                    throw 'Invalid project stage order.'
                }
                $operation = $operations[$record.Index]
                Assert-JournalIdentity -Value $record.Identity
                Assert-JournalHash -Value $record.Hash
                if ($operation.Type -eq 'Prune' -or -not $ids.Add($record.Identity.Substring(0, 24)) -or
                    ($operation.Type -ne 'Receipt' -and $record.Hash -cne $operation.Plan.IntendedHash)) {
                    throw 'Invalid project stage identity or intent.'
                }
                $operation.Intended = @{ Identity = $record.Identity; Hash = $record.Hash }
                if ($operation.Type -in @('Link','Directory')) { $operation.Intended.Type = $operation.Type }
                $lastStage = $record.Index
            }
            'CommitDecided' {
                Assert-JournalRecordShape -Record $record -Names @('Phase','Installed')
                if ($phase -ne 'Applying' -or $record.Installed -isnot [array] -or $record.Installed.Count -ne $operations.Count) {
                    throw 'Invalid project commit decision.'
                }
                for ($index = 0; $index -lt $operations.Count; $index++) {
                    $operation = $operations[$index]
                    $installed = $record.Installed[$index]
                    if ($operation.Plan.IntendedHash -or $operation.Type -eq 'Receipt') {
                        Assert-JournalIdentity -Value $installed
                        if (-not $operation.Intended -or
                            $installed.Substring(0, 24) -cne $operation.Intended.Identity.Substring(0, 24)) {
                            throw 'Committed project object does not match its stage.'
                        }
                        $operation.Intended.Identity = $installed
                    }
                    elseif ($null -ne $installed) { throw 'Project removal has an installed identity.' }
                }
                $phase = 'CommitDecided'
            }
            'PayloadCleaned' {
                Assert-JournalRecordShape -Record $record -Names @('Phase')
                if ($phase -ne 'CommitDecided' -or $payloadCleaned -or
                    -not @($operations | Where-Object Type -eq 'Prune').Count) {
                    throw 'Invalid project payload cleanup record.'
                }
                $payloadCleaned = $true
            }
            'Finalized' {
                Assert-JournalRecordShape -Record $record -Names @('Phase','Outcome')
                $expected = if ($phase -eq 'CommitDecided') { 'Committed' } else { 'RolledBack' }
                if ($record.Outcome -cne $expected -or ($expected -eq 'Committed' -and
                    -not $payloadCleaned -and @($operations | Where-Object Type -eq 'Prune').Count)) {
                    throw 'Inconsistent project journal finalization.'
                }
                $finalOutcome = $expected
            }
            default { throw 'Unknown project journal record.' }
        }
    }
    @{
        Path = $path; State = $State; Header = $header; Operations = $operations
        Phase = $phase; Shared = $header.Shared; FinalOutcome = $finalOutcome; PayloadCleaned = $payloadCleaned
    }
}


function Get-PendingProjectJournal {
    param([string]$Root)

    $gitLocation = Get-ProjectJournalGitLocation -Root $Root
    $localStore = Join-Path $gitLocation.Anchor 'developer-environment\transactions'
    $sharedStore = [IO.Path]::GetDirectoryName((Get-ProjectJournalMarkerPath -Common $gitLocation.Common -Id 'probe'))
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($store in @($sharedStore, $localStore)) {
        $anchor = if ($store -eq $sharedStore) { $gitLocation.Common } else { $gitLocation.Anchor }
        Assert-SafeDestinationParent -RepositoryRoot $anchor -Path (Join-Path $store 'probe')
        if (-not (Get-ExistingItem $store)) { continue }
        foreach ($file in (Get-ChildItem -LiteralPath $store -Force -ErrorAction Stop)) {
            if ($file.Name -cnotmatch '^([0-9a-f]{32})\.jsonl$' -or $file.PSIsContainer -or
                ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Unexpected transaction evidence '$($file.FullName)'. Preserve it and inspect before retrying."
            }
            $id = $Matches[1]
            try {
                $ownerRoot = $gitLocation.Root
                if ($store -eq $sharedStore) {
                    $records = @(Read-JournalRecord -Path $file.FullName)
                    if ($records.Count -ne 1 -or $records[0].Root -isnot [string]) { throw 'Malformed pending record.' }
                    $listed = @(& git -C $gitLocation.Root worktree list --porcelain)
                    if ($LASTEXITCODE -ne 0) { throw 'Could not enumerate the pending repository worktrees.' }
                    $owner = @($listed | Where-Object { $_ -like 'worktree *' } |
                        ForEach-Object { [IO.Path]::GetFullPath($_.Substring(9)) } |
                        Where-Object { $_ -eq $records[0].Root })
                    if ($owner.Count -ne 1) { throw 'The authoritative worktree is no longer registered in this repository.' }
                    $candidate = Get-ProjectJournalGitLocation -Root $owner[0]
                    if ($candidate.Common -ne $gitLocation.Common -or $candidate.Root -ne $records[0].Root) {
                        throw 'Pending owner does not resolve to an exact worktree in this repository.'
                    }
                    $ownerRoot = $candidate.Root
                }
                $location = Get-ConfigurationJournalLocation -Scope Project -Root $ownerRoot
                $journal = Read-ConfigurationJournal -Location $location -Id $id
                if (-not $journal) { throw 'The authoritative worktree journal is missing.' }
                if ($store -eq $sharedStore) { Assert-ProjectJournalMarker -Journal $journal -Path $file.FullName }
                if ($journal.ContainsKey('Shared')) { Assert-ProjectJournalPending -Journal $journal }
                if ($seen.Add($journal.Path)) {
                    $isUninstall = $false
                    if ($journal.ContainsKey('Shared')) {
                        $receiptOperations = @($journal.Operations | Where-Object { $_.Plan.Area -eq 'Receipt' })
                        $isUninstall = $receiptOperations.Count -gt 0 -and
                            -not @($receiptOperations | Where-Object Type -ne 'File').Count
                    }
                    @{
                        Id = $id; Root = $ownerRoot; Path = $journal.Path; Uninstall = $isUninstall
                        PublicationRefresh = $journal.Header['PublicationRefresh']
                    }
                }
            }
            catch {
                throw "Cannot validate pending transaction '$($file.FullName)': $_ Restore access to the original worktree and journal, or inspect recovery evidence before retrying. No recovery evidence was removed."
            }
        }
    }
}

function Assert-NoPendingProjectJournal {
    param([string]$Root)

    $pending = @(Get-PendingProjectJournal -Root $Root)
    if ($pending.Count) {
        throw "Pending installation recovery at '$($pending[0].Path)'. Run Install-DEConfiguration for this repository to review and recover it before retrying."
    }
}

function Initialize-ProjectJournalPlan {
    param($Location, $GitLocation, [string]$Id, [array]$Inputs)

    $directories = @{}
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $parents = @{}
    $plans = [Collections.Generic.List[object]]::new()
    $receiptDirectory = $null
    for ($index = 0; $index -lt $Inputs.Count; $index++) {
        $inputOperation = $Inputs[$index]
        $plan = [ordered]@{
            Area = $inputOperation.Area; Kind = $inputOperation.Kind; RelativePath = $inputOperation.RelativePath
            Original = $inputOperation.Original; ParentIdentity = $null; IntendedHash = $null
        }
        $resolution = @{ Location = $Location; GitLocation = $GitLocation; Id = $Id
            Plan = $plan; Index = $index; Directories = $directories }
        $operation = Resolve-ProjectJournalOperation @resolution
        foreach ($candidate in @($operation.Paths.Target, $operation.Paths.Stage, $operation.Paths.Backup)) {
            if (-not $paths.Add($candidate)) { throw "Overlapping project transaction path: '$candidate'." }
        }
        $isReceiptDirectory = $plan.Area -eq 'Receipt' -and $plan.Kind -eq 'Directory'
        if ($isReceiptDirectory) { $receiptDirectory = $operation }
        if ($operation.Parent) {
            if (Get-ExistingItem $operation.Paths.Parent) { throw "Planned directory already exists: '$($operation.Paths.Parent)'." }
            if ($plan.Original) { throw 'An original object cannot be under an absent parent.' }
        }
        elseif (-not $isReceiptDirectory -or (Get-ExistingItem $location.Metadata)) {
            $plan.ParentIdentity = Get-JournalDirectoryIdentity -Path $operation.Paths.Parent
            $state = Get-JournalOperationState -Operation $operation
            if ($state.Stage -or $state.Backup -or -not (Test-JournalState -Actual $state.Target -Expected $plan.Original)) {
                throw "Project transaction state changed before preparation: '$($operation.Paths.Target)'."
            }
            $parent = $operation.Paths.Parent
            if (-not $isReceiptDirectory -and -not $parents.ContainsKey($parent)) {
                $parents[$parent] = @{ Path = $parent; Identity = $plan.ParentIdentity
                    Inventory = Get-ProjectJournalDirectoryHash -Path $parent
                    WriteTime = [IO.Directory]::GetLastWriteTimeUtc($parent).Ticks }
            }
        }
        if ($plan.Original -and -not $ids.Add($plan.Original.Identity.Substring(0, 24))) {
            throw 'Multiple journal paths identify the same original object.'
        }
        if ($plan.Kind -eq 'Directory') {
            $directories.Add($operation.Paths.Target, $operation)
            $plan.IntendedHash = Get-JournalHash -Bytes @()
        }
        elseif ($plan.Kind -eq 'Link' -and $inputOperation.Target) {
            $plan.IntendedHash = Get-JournalHash -Bytes ([Text.Encoding]::UTF8.GetBytes($inputOperation.Target))
        }
        elseif ($null -ne $inputOperation.Bytes) { $plan.IntendedHash = Get-JournalHash -Bytes $inputOperation.Bytes }
        $plans.Add($plan)
    }
    @{ Operations = $plans.ToArray(); Parents = $parents; ReceiptDirectory = $receiptDirectory }
}

function Get-ProjectJournalDirectoryHash {
    param([string]$Path)

    $entries = @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop | Sort-Object Name |
        ForEach-Object { "$([int]$_.Attributes):$($_.Name)" })
    Get-JournalHash -Bytes ([Text.Encoding]::UTF8.GetBytes(($entries -join [char]0)))
}

function Get-ProjectJournalPruneState {
    param($Operation, $Directories)

    $paths = $Operation.Paths
    Assert-SafeDestinationParent -RepositoryRoot ([IO.Path]::GetPathRoot($paths.Target)) -Path $paths.Target
    if (-not (Get-ExistingItem $paths.Parent) -and $Directories.ContainsKey($paths.Parent)) {
        return $null
    }
    $state = Get-JournalOperationState -Operation $Operation
    if ($state.Stage -or $state.Backup -or
        ($state.Target -and -not (Test-JournalState -Actual $state.Target -Expected $Operation.Plan.Original))) {
        throw "Cannot safely clean up project directory '$($paths.Target)'."
    }
    return $state.Target
}

function Complete-ProjectJournalDirectoryCleanup {
    param($Journal, $Operations, [scriptblock]$Checkpoint)

    $directories = @{}
    foreach ($operation in $Operations) { $directories[$operation.Paths.Target] = $operation }
    Assert-ProjectJournalDirectoryCleanupState -Journal $Journal -Directories $directories
    foreach ($operation in ($Operations | Sort-Object { $_.Paths.Target.Length } -Descending)) {
        $path = $operation.Paths.Target
        Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeDirectoryCleanup' -Path $path
        $state = Get-ProjectJournalPruneState -Operation $operation -Directories $directories
        if ($state -and -not @([IO.Directory]::EnumerateFileSystemEntries($path)).Count) {
            Remove-JournalObject -Path $path -State $state
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'DuringDirectoryCleanup' -Path $path
        }
    }
    Assert-ProjectJournalDirectoryCleanupState -Journal $Journal -Directories $directories
    Add-ProjectJournalFinalization -Journal $Journal -Outcome Committed
    Complete-ProjectJournal -Journal $Journal -Checkpoint $Checkpoint
}

function Assert-ProjectJournalDirectoryCleanupState {
    param($Journal, $Directories)

    foreach ($operation in $Directories.Values) {
        $null = Get-ProjectJournalPruneState -Operation $operation -Directories $Directories
    }
    foreach ($operation in $Journal.Operations) {
        if ($operation.Type -eq 'Prune') { continue }
        # A verified prune may have removed the parent and therefore all
        # slots. A retained destination still requires its original parent.
        if (-not $operation.Intended -and $Directories.ContainsKey($operation.Paths.Parent) -and
            -not (Get-ExistingItem $operation.Paths.Parent)) { continue }
        $state = Get-JournalOperationState -Operation $operation
        if ($state.Stage -or $state.Backup -or -not (Test-JournalState -Actual $state.Target -Expected $operation.Intended)) {
            throw "Committed state does not match '$($operation.Paths.Target)' during directory cleanup."
        }
    }
}

function Invoke-ProjectJournalOperation {
    param($Journal, $InputOperation, [int]$Index, [scriptblock]$Checkpoint, [scriptblock]$Materialize, $Context)

    $operation = $Journal.Operations[$Index]
    $paths = $operation.Paths
    $state = Get-JournalOperationState -Operation $operation
    if ($state.Stage -or $state.Backup -or -not (Test-JournalState -Actual $state.Target -Expected $operation.Plan.Original)) {
        throw "Project target changed before staging: '$($paths.Target)'."
    }
    if ($operation.Type -eq 'Prune') { return }
    $hash = $operation.Plan.IntendedHash
    $bytes = $InputOperation.Bytes
    if ($operation.Type -eq 'Receipt') {
        Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeReceiptMaterialization' -Path $paths.Target
        $bytes = & $Materialize $InputOperation $Context
        $hash = Get-JournalHash -Bytes $bytes
    }
    if ($hash) {
        $stream = $null
        try {
            switch ($operation.Type) {
                'Directory' {
                    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeDirectory' -Path $paths.Target
                    $null = New-Item -ItemType Directory -Path $paths.Stage -Confirm:$false -WhatIf:$false -ErrorAction Stop
                }
                'Link' {
                    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeLink' -Path $paths.Target
                    $null = New-Item -ItemType SymbolicLink -Path $paths.Stage -Target $InputOperation.Target -Confirm:$false -WhatIf:$false -ErrorAction Stop
                }
                default {
                    $phase = if ($operation.Type -eq 'Receipt') { 'BeforeReceiptStage' } else { 'BeforeCopy' }
                    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase $phase -Path $paths.Target
                    $stream = [IO.File]::Open($paths.Stage, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
                }
            }
            $identity = Get-ReceiptObjectIdentity -Path $paths.Stage
            $frame = @{ Phase = 'Stage'; Index = $Index; Identity = $identity; Hash = $hash }
            Add-JournalRecord -Path $Journal.Path -Identity $Journal.State.Identity -Record $frame
            $operation.Intended = @{ Identity = $identity; Hash = $hash }
            if ($operation.Type -in @('Directory','Link')) { $operation.Intended.Type = $operation.Type }
            if ($stream) {
                $phase = if ($operation.Type -eq 'Receipt') { 'DuringReceiptStage' } else { 'DuringCopy' }
                Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase $phase -Path $paths.Target
                $stream.Write($bytes)
                $stream.Flush($true)
            }
        }
        finally { if ($stream) { $stream.Dispose() } }
    }

    $phase = if ($operation.Plan.Area -eq 'Receipt' -and $operation.Type -ne 'Directory') { 'BeforeReceiptReplace' }
        elseif ($operation.Plan.Area -eq 'Exclude') { 'BeforeExclude' }
        elseif (-not $hash) { 'BeforeDependencyRelease' }
        else { 'BeforeBackup' }
    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase $phase -Path $paths.Target
    $state = Get-JournalOperationState -Operation $operation
    if ($state.Backup -or -not (Test-JournalState -Actual $state.Target -Expected $operation.Plan.Original) -or
        -not (Test-JournalState -Actual $state.Stage -Expected $operation.Intended)) {
        throw "Project stage, original or backup changed before publishing '$($paths.Target)'."
    }
    if ($state.Target) { Move-JournalObject -Source $paths.Target -Destination $paths.Backup -State $state.Target }
    $phase = if ($operation.Plan.Area -eq 'Receipt' -and $operation.Type -ne 'Directory') { 'DuringReceiptReplacement' }
        elseif ($operation.Plan.Area -eq 'Exclude') { 'DuringExclude' }
        elseif ($state.Target) { 'AfterBackup' }
    if ($phase) { Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase $phase -Path $paths.Target }
    $state = Get-JournalOperationState -Operation $operation
    if ($state.Target -or -not (Test-JournalState -Actual $state.Backup -Expected $operation.Plan.Original) -or
        -not (Test-JournalState -Actual $state.Stage -Expected $operation.Intended)) {
        throw "Project stage or backup changed before publishing '$($paths.Target)'."
    }
    if ($operation.Intended) {
        if ($operation.Type -eq 'Directory' -and @([IO.Directory]::EnumerateFileSystemEntries($paths.Stage)).Count) {
            throw "New directory stage contains unexpected entries: '$($paths.Stage)'."
        }
        Move-JournalObject -Source $paths.Stage -Destination $paths.Target -State $state.Stage
    }
    $phase = if ($operation.Plan.Area -eq 'Exclude') { 'AfterExclude' }
        elseif ($operation.Plan.Area -eq 'Receipt' -and -not $hash) { 'AfterLegacyReceiptRemoval' }
        elseif (-not $hash) { 'AfterDependencyRelease' }
        else {
            switch ($operation.Type) {
                'Directory' { 'AfterDirectory' }
                'Link' { 'AfterLink' }
                'Receipt' { 'AfterReceiptReplace' }
                default { 'AfterCopy' }
            }
        }
    Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase $phase -Path $paths.Target
}

function Invoke-ProjectConfigurationJournal {
    param([string]$Root, [array]$Operations, [bool]$Shared, [scriptblock]$Validate, [scriptblock]$Checkpoint,
        [scriptblock]$Materialize, $Context, [string]$Description = 'Installation', $PublicationRefresh)

    $ErrorActionPreference = 'Stop'
    $gitLocation = Get-ProjectJournalGitLocation -Root $Root
    $gitLocation.CommonIdentity = Get-JournalDirectoryIdentity -Path $gitLocation.Common
    $location = Get-ConfigurationJournalLocation -Scope Project -Root $gitLocation.Root
    if (-not (Test-JournalVolume -Path $gitLocation.Common) -or
        -not (Test-PathIsWithinDirectory -ParentPath $gitLocation.Common -ChildPath $gitLocation.Exclude)) {
        throw 'Git excludes are outside the verified project journal filesystem boundary.'
    }
    $id = [guid]::NewGuid().ToString('N')
    $path = Join-Path $location.Transactions "$id.jsonl"
    Assert-SafeDestinationParent -RepositoryRoot $location.Anchor -Path $path
    $plan = Initialize-ProjectJournalPlan -Location $location -GitLocation $gitLocation -Id $id -Inputs $Operations
    $null = [IO.Directory]::CreateDirectory($location.Transactions)
    if ($plan.ReceiptDirectory) {
        # Bootstrapping the store can create or change the receipt directory's
        # parent. Capture its rollback inventory only after that change.
        $operation = $plan.ReceiptDirectory
        $parent = $operation.Paths.Parent
        if (-not $operation.Plan.ParentIdentity) {
            $operation.Plan.ParentIdentity = Get-JournalDirectoryIdentity -Path $parent
        }
        $state = Get-JournalOperationState -Operation $operation
        if ($state.Target -or $state.Stage -or $state.Backup) {
            throw "Project transaction state changed before preparation: '$($operation.Paths.Target)'."
        }
        $plan.Parents[$parent] = @{ Path = $parent; Identity = $operation.Plan.ParentIdentity
            Inventory = Get-ProjectJournalDirectoryHash -Path $parent
            WriteTime = [IO.Directory]::GetLastWriteTimeUtc($parent).Ticks }
    }
    $header = [ordered]@{
        Version = 2; Id = $id; Scope = 'Project'; Root = $location.Root; RootIdentity = $location.RootIdentity
        Anchor = $location.Anchor; AnchorIdentity = $location.AnchorIdentity; Common = $gitLocation.Common
        CommonIdentity = $gitLocation.CommonIdentity; Exclude = $gitLocation.Exclude; Shared = $Shared
        StoreIdentity = Get-JournalDirectoryIdentity -Path $location.Transactions
        Operations = $plan.Operations; Parents = @($plan.Parents.Values | Sort-Object Path)
    }
    if ($null -ne $PublicationRefresh) { $header.PublicationRefresh = $PublicationRefresh }
    Add-JournalRecord -Path $path -Record $header -Checkpoint $Checkpoint -During 'DuringJournalCreation'
    try {
        $journal = Read-ConfigurationJournal -Location $location -Id $id
        Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterJournalPreparation' -Path $path
        if ($Shared) {
            $marker = Get-ProjectJournalMarkerPath -Common $gitLocation.Common -Id $id
            Assert-SafeDestinationParent -RepositoryRoot $gitLocation.Common -Path $marker
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($marker))
            $reference = [ordered]@{
                Version = 1; Id = $id; Root = $header.Root; RootIdentity = $header.RootIdentity
                Anchor = $header.Anchor; AnchorIdentity = $header.AnchorIdentity; CommonIdentity = $header.CommonIdentity
                OwnerIdentity = $header.JournalIdentity
            }
            Add-JournalRecord -Path $marker -Record $reference
            Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterPendingRecordPublication' -Path $marker
            Assert-ProjectJournalMarker -Journal $journal -Path $marker
        }
        Add-JournalRecord -Path $path -Identity $journal.State.Identity -Record @{ Phase = 'Applying' }
        for ($index = 0; $index -lt $Operations.Count; $index++) {
            $apply = @{ Journal = $journal; InputOperation = $Operations[$index]; Index = $index
                Checkpoint = $Checkpoint; Materialize = $Materialize; Context = $Context }
            Invoke-ProjectJournalOperation @apply
        }
        Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'BeforeCommitDecision' -Path $path
        $receiptBackups = @(foreach ($operation in $journal.Operations) {
            if ($operation.Plan.Area -eq 'Receipt' -and $operation.Plan.Original) { $operation.Paths.Backup }
        })
        $null = & $Validate $Context $receiptBackups
        if ($Shared) { Assert-ProjectJournalMarker -Journal $journal -Path $marker }
        $installed = [Collections.Generic.List[object]]::new()
        foreach ($operation in $journal.Operations) {
            $state = Get-JournalOperationState -Operation $operation
            if ($operation.Type -eq 'Prune') {
                Assert-JournalRecoveryState -Operation $operation -State $state -Phase Preparing
                $installed.Add($null)
                continue
            }
            if ($state.Stage -or -not (Test-JournalState -Actual $state.Target -Expected $operation.Intended -AfterRename) -or
                -not (Test-JournalState -Actual $state.Backup -Expected $operation.Plan.Original)) {
                throw "Project transaction no longer matches the staged operation: '$($operation.Paths.Target)'."
            }
            $installed.Add($(if ($state.Target) { $state.Target.Identity }))
        }
        $decision = @{ Path = $path; Identity = $journal.State.Identity; Checkpoint = $Checkpoint; During = 'DuringCommitDecision'
            Record = @{ Phase = 'CommitDecided'; Installed = $installed.ToArray() } }
        Add-JournalRecord @decision
    }
    catch {
        $failure = $_
        try { $outcome = Repair-ConfigurationJournal -Scope Project -Root $Root -Id $id -Checkpoint $Checkpoint }
        catch { throw "$Description failed: $failure. Recovery incomplete: $_" }
        if ($outcome -eq 'Committed') { return }
        throw $failure
    }
    try {
        Invoke-JournalCheckpoint -Checkpoint $Checkpoint -Phase 'AfterCommitDecision' -Path $path
        $null = Repair-ConfigurationJournal -Scope Project -Root $Root -Id $id -Checkpoint $Checkpoint
    }
    catch { Write-Warning "$Description committed but recovery cleanup is pending at '$path': $_" -WarningAction Continue }
}
