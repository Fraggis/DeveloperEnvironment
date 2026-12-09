#Requires -Version 7.0
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')

function Get-SyncHash {
    param([Parameter(Mandatory)][byte[]]$Bytes)

    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-SyncSourcePathState {
    param([Parameter(Mandatory)][string]$PackageRoot, [Parameter(Mandatory)][string]$Path)

    $root = [IO.Path]::GetFullPath($PackageRoot)
    $fullPath = [IO.Path]::GetFullPath($Path)
    if (-not (Test-PathIsWithinDirectory -ParentPath $root -ChildPath $fullPath)) {
        throw "Configuration source escapes its package: $Path"
    }
    $relativeParent = [IO.Path]::GetRelativePath($root, (Split-Path -Parent $fullPath))
    $current = $root
    $rootItem = Get-ExistingItem $current
    if ($null -eq $rootItem -or -not $rootItem.PSIsContainer -or
        ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        return 'Unsupported'
    }
    if ($relativeParent -ne '.') {
        foreach ($component in $relativeParent.Split([IO.Path]::DirectorySeparatorChar)) {
            $current = Join-Path $current $component
            $item = Get-ExistingItem $current
            if ($null -eq $item) { return 'Missing' }
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                return 'Unsupported'
            }
        }
    }
    return 'Safe'
}

function Get-SyncProvenanceSourcePath {
    param([string]$ConfigurationRoot, $Provenance, $PackageCache)

    if ($null -eq $Provenance -or [string]::IsNullOrWhiteSpace($Provenance.ProviderPackage) -or
        [string]::IsNullOrWhiteSpace($Provenance.SourceRelativePath)) {
        throw 'A shared receipt has no provider provenance and cannot be synchronized safely.'
    }
    if (-not $PackageCache.ContainsKey($Provenance.ProviderPackage)) {
        $closure = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot `
            -Configuration $Provenance.ProviderPackage -AllowMissingSources
        $provider = @($closure.ResolvedPackages | Where-Object {
            [string]::Equals($_.Name, $Provenance.ProviderPackage, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($provider.Count -ne 1) {
            throw "Provider package '$($Provenance.ProviderPackage)' could not be resolved uniquely."
        }
        $PackageCache.Add($Provenance.ProviderPackage, $provider[0])
    }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $sourceMatches = @($PackageCache[$Provenance.ProviderPackage].Files | Where-Object {
        [string]::Equals($_.SourceRelativePath, $Provenance.SourceRelativePath, $comparison)
    })
    if ($sourceMatches.Count -ne 1) {
        throw "Provider '$($Provenance.ProviderPackage)' no longer declares source '$($Provenance.SourceRelativePath)'."
    }
    return $sourceMatches[0].SourcePath
}

function Get-ConfigurationSyncPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration
    )

    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) {
        throw 'Configuration synchronization requires reliable filesystem object identities, currently supported only on Windows.'
    }
    $manifest = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot `
        -Configuration $Configuration -AllowMissingSources
    $providerRoots = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($package in $manifest.ResolvedPackages) {
        $providerRoots[$package.Name] = $package.PackagePath
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $projectRoot = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot)
    $receiptMatches = @($catalog | Where-Object { $_.Configuration -ieq $manifest.Name })
    if ($receiptMatches.Count -gt 1) {
        throw "Ambiguous receipts for configuration '$($manifest.Name)'."
    }
    $receipt = if ($receiptMatches.Count -eq 1) { $receiptMatches[0] } else { $null }
    foreach ($catalogReceipt in $catalog) {
        $catalogReceipt | Add-Member -NotePropertyName ObjectIdentity `
            -NotePropertyValue (Get-ReceiptObjectIdentity -Path $catalogReceipt.Path)
    }
    $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $projectRoot -Configuration $manifest.Name
    $receiptRoot = [IO.Path]::GetFullPath((Get-GitPath $projectRoot '--absolute-git-dir'))
    $receiptIdentity = if ($null -ne $receipt) { $receipt.ObjectIdentity } else { $null }
    $receiptFiles = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $receipt) {
        foreach ($entry in $receipt.Files) { $receiptFiles[$entry.Destination] = $entry }
    }

    $entries = [Collections.Generic.List[object]]::new()
    $selectedDestinations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $providerCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $syncFiles = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $syncDestinations = [Collections.Generic.List[string]]::new()
    foreach ($file in $manifest.Files) {
        if ($syncFiles.ContainsKey($file.Destination)) {
            $group = $syncFiles[$file.Destination]
            if ($group.File.InstallMode -cne $file.InstallMode) {
                throw "Dependency destination conflict at '$($file.Destination)': deployment methods differ."
            }
            $group.Files.Add($file)
        }
        else {
            $syncFiles.Add($file.Destination, [pscustomobject]@{
                File = $file
                Files = [Collections.Generic.List[object]]::new()
            })
            $syncDestinations.Add($file.Destination)
            $syncFiles[$file.Destination].Files.Add($file)
        }
    }
    $pathComparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $separator = [IO.Path]::DirectorySeparatorChar
    for ($index = 0; $index -lt $syncDestinations.Count; $index++) {
        for ($otherIndex = 0; $otherIndex -lt $syncDestinations.Count; $otherIndex++) {
            if ($index -eq $otherIndex) { continue }
            $candidatePath = $syncDestinations[$index]
            $otherPath = $syncDestinations[$otherIndex]
            if ($candidatePath.StartsWith("$otherPath$separator", $pathComparison)) {
                throw "Dependency destination conflict: '$candidatePath' is nested under file destination '$otherPath'."
            }
        }
    }
    foreach ($syncDestination in $syncDestinations) {
        $syncFile = $syncFiles[$syncDestination]
        $file = $syncFile.File
        $relative = $file.Destination
        if (-not $providerRoots.ContainsKey($file.ProviderPackage)) {
            throw "Resolved file has an unknown provider package '$($file.ProviderPackage)'."
        }
        $providerRoot = $providerRoots[$file.ProviderPackage]
        $null = $selectedDestinations.Add($relative)
        $projectFile = [IO.Path]::GetFullPath((Join-Path $projectRoot $relative))
        if (-not (Test-PathIsWithinDirectory -ParentPath $projectRoot -ChildPath $projectFile)) {
            throw "Destination must be inside the target repository: $relative"
        }
        Assert-SafeDestinationParent -RepositoryRoot $projectRoot -Path $projectFile
        $owned = $null -ne $receipt -and $receiptFiles.ContainsKey($relative)
        $receiptEntry = if ($owned) { $receiptFiles[$relative] } else { $null }
        $entry = [pscustomobject]@{
            RelativePath = $relative
            SourcePath = $file.SourcePath
            ProviderPackageRoot = $providerRoot
            ProviderPackage = $file.ProviderPackage
            SourceRelativePath = $file.SourceRelativePath
            DependencyChains = @($file.DependencyChains)
            Provenance = @($syncFile.Files | ForEach-Object {
                [pscustomobject]@{
                    ProviderPackage = $_.ProviderPackage
                    SourceRelativePath = $_.SourceRelativePath
                    DependencyChains = @($_.DependencyChains)
                    SourcePath = $_.SourcePath
                }
            })
            ProjectPath = $projectFile
            ReceiptEntry = $receiptEntry
            Action = 'Conflict'
            Reason = $null
            SourceBytes = $null
            ProjectBytes = $null
            SourceIdentity = $null
            ProjectIdentity = $null
            SourceHash = $null
            ProjectHash = $null
            PlannedHash = $null
            BaselineAdvance = $false
            SharedClaims = @()
        }
        if (-not $owned) {
            $entry.Reason = 'The project file is not owned by this configuration receipt; install it first.'
            $entries.Add($entry)
            continue
        }
        if ($receipt.SchemaVersion -eq 3) {
            $missingProvenance = @($entry.Provenance | Where-Object {
                $current = $_
                -not @($receiptEntry.Provenance | Where-Object {
                    [string]::Equals($_.ProviderPackage, $current.ProviderPackage,
                        [StringComparison]::OrdinalIgnoreCase) -and
                    [string]::Equals($_.SourceRelativePath, $current.SourceRelativePath,
                        [StringComparison]::OrdinalIgnoreCase)
                }).Count
            })
            if ($missingProvenance.Count -gt 0) {
                $entry.Reason = 'The receipt provenance does not match the current provider mapping; reinstall before synchronization.'
                $entries.Add($entry)
                continue
            }
        }
        $projectItem = Get-ExistingItem $projectFile
        if ($null -eq $projectItem) {
            $entry.Reason = 'The project file is missing (deletion conflict); the source copy was preserved.'
            $entries.Add($entry)
            continue
        }
        $sourcePathState = Get-SyncSourcePathState -PackageRoot $providerRoot -Path $file.SourcePath
        if ($sourcePathState -eq 'Missing') {
            $entry.Reason = 'The source file is missing (deletion conflict); the project copy was preserved.'
            $entries.Add($entry)
            continue
        }
        if ($sourcePathState -eq 'Unsupported') {
            $entry.Action = 'Unsupported'
            $entry.Reason = 'The source path traverses a symbolic link, reparse point, or unsafe parent.'
            $entries.Add($entry)
            continue
        }
        $sourceItem = Get-ExistingItem $file.SourcePath
        if ($null -eq $sourceItem) {
            $entry.Reason = 'The source file is missing (deletion conflict); the project copy was preserved.'
            $entries.Add($entry)
            continue
        }
        if ($receipt.SchemaVersion -lt 2) {
            $entry.Action = 'Unsupported'
            $entry.Reason = 'The receipt has no recorded filesystem identity; reinstall to create a version 2 receipt.'
            $entries.Add($entry)
            continue
        }
        if ($receiptEntry.Type -ceq 'SymbolicLink' -or $file.InstallMode -ceq 'SymbolicLink') {
            if ((Get-ReceiptObjectIdentity -Path $projectFile) -cne $receiptEntry.Identity) {
                throw "Receipt conflict: installed object identity has changed: $projectFile"
            }
            $entry.Action = 'Unsupported'
            $entry.Reason = 'Symbolic-link-managed files are not supported for bidirectional synchronization.'
            $entries.Add($entry)
            continue
        }
        if ($receiptEntry.Type -cne 'Copy') {
            $entry.Action = 'Unsupported'
            $entry.Reason = "Receipt object type '$($receiptEntry.Type)' is not a synchronized regular copy."
            $entries.Add($entry)
            continue
        }
        if ($projectItem.PSIsContainer -or ($projectItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $entry.Reason = 'The managed project path is not a regular file; it was preserved.'
            $entries.Add($entry)
            continue
        }
        $entry.ProjectIdentity = Get-ReceiptObjectIdentity -Path $projectFile
        if ($entry.ProjectIdentity -cne $receiptEntry.Identity) {
            throw "Receipt conflict: installed object identity has changed: $projectFile"
        }

        if ($sourceItem.PSIsContainer -or ($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $entry.Action = 'Unsupported'
            $entry.Reason = 'The source is not a regular file; symbolic links and other reparse points are unsupported.'
            $entries.Add($entry)
            continue
        }

        $entry.ProjectBytes = [IO.File]::ReadAllBytes($projectFile)
        $entry.SourceBytes = [IO.File]::ReadAllBytes($file.SourcePath)
        $entry.ProjectHash = Get-SyncHash $entry.ProjectBytes
        $entry.SourceHash = Get-SyncHash $entry.SourceBytes
        $entry.SourceIdentity = Get-ReceiptObjectIdentity -Path $file.SourcePath
        $baseline = $receiptEntry.State
        if ($entry.SourceHash -ceq $baseline -and $entry.ProjectHash -ceq $baseline) {
            $entry.Action = 'Unchanged'
        }
        elseif ($entry.SourceHash -cne $baseline -and $entry.ProjectHash -ceq $baseline) {
            $entry.Action = 'ToProject'
            $entry.PlannedHash = $entry.SourceHash
        }
        elseif ($entry.SourceHash -ceq $baseline -and $entry.ProjectHash -cne $baseline) {
            $entry.Action = 'ToSource'
            $entry.PlannedHash = $entry.ProjectHash
        }
        elseif ($entry.SourceHash -ceq $entry.ProjectHash) {
            $entry.Action = 'Unchanged'
            $entry.BaselineAdvance = $true
            $entry.PlannedHash = $entry.SourceHash
        }
        else {
            $entry.Action = 'Conflict'
            $entry.Reason = 'Both copies changed differently since the receipt baseline.'
        }
        $plannedBytes = if ($entry.Action -eq 'ToProject') { $entry.SourceBytes }
            elseif ($entry.Action -eq 'ToSource') { $entry.ProjectBytes }
            elseif ($entry.BaselineAdvance) { $entry.SourceBytes }
            elseif ($entry.Action -eq 'Unchanged') { $entry.SourceBytes }
            else { $null }
        foreach ($mapping in $entry.Provenance) {
            if ([string]::Equals([IO.Path]::GetFullPath($mapping.SourcePath),
                    [IO.Path]::GetFullPath($file.SourcePath), [StringComparison]::OrdinalIgnoreCase)) { continue }
            $mappingRoot = $providerRoots[$mapping.ProviderPackage]
            $mappingState = Get-SyncSourcePathState -PackageRoot $mappingRoot -Path $mapping.SourcePath
            if ($mappingState -ne 'Safe' -or $null -eq $plannedBytes -or
                -not (Test-BytesEqual $plannedBytes ([IO.File]::ReadAllBytes($mapping.SourcePath)))) {
                $entry.Action = 'Conflict'
                $entry.Reason = 'Resolved provider sources disagree or would diverge during synchronization.'
            }
        }
        $sharedClaims = [Collections.Generic.List[object]]::new()
        foreach ($candidateReceipt in $catalog) {
            if ([string]::Equals($candidateReceipt.Configuration, $manifest.Name,
                    [StringComparison]::OrdinalIgnoreCase)) { continue }
            foreach ($candidateFile in $candidateReceipt.Files) {
                if (-not [string]::Equals($candidateFile.Destination, $relative,
                        [StringComparison]::OrdinalIgnoreCase)) { continue }
                if ($candidateReceipt.SchemaVersion -ne 3 -or $candidateFile.Type -cne 'Copy') {
                    $entry.Action = 'Conflict'
                    $entry.Reason = 'A shared destination has incompatible or legacy provenance.'
                    continue
                }
                Assert-ConfigurationReceiptState -Receipt $candidateReceipt -ProjectRoot $projectRoot
                if ($candidateFile.Provenance.Count -eq 0) {
                    $entry.Action = 'Conflict'
                    $entry.Reason = 'A shared destination has no provider provenance.'
                    continue
                }
                $plannedBytes = if ($entry.Action -eq 'ToProject') { $entry.SourceBytes }
                    elseif ($entry.Action -eq 'ToSource') { $entry.ProjectBytes }
                    elseif ($entry.BaselineAdvance) { $entry.SourceBytes }
                    elseif ($entry.Action -eq 'Unchanged') { $entry.SourceBytes }
                    else { $null }
                foreach ($otherProvenance in $candidateFile.Provenance) {
                    $otherSource = Get-SyncProvenanceSourcePath -ConfigurationRoot $ConfigurationRoot `
                        -Provenance $otherProvenance -PackageCache $providerCache
                    if ([string]::Equals([IO.Path]::GetFullPath($otherSource),
                            [IO.Path]::GetFullPath($file.SourcePath), [StringComparison]::OrdinalIgnoreCase)) {
                        continue
                    }
                    if ($null -eq $plannedBytes -or
                        -not (Test-Path -LiteralPath $otherSource -PathType Leaf) -or
                        -not (Test-BytesEqual $plannedBytes ([IO.File]::ReadAllBytes($otherSource)))) {
                        $entry.Action = 'Conflict'
                        $entry.Reason = 'Shared provider sources would diverge after synchronization.'
                    }
                }
                $sharedClaims.Add([pscustomobject]@{
                    Receipt = $candidateReceipt
                    File = $candidateFile
                })
            }
        }
        $entry.SharedClaims = $sharedClaims.ToArray()
        $entries.Add($entry)
    }

    if ($null -ne $receipt) {
        foreach ($receiptEntry in $receipt.Files) {
            if ($selectedDestinations.Contains($receiptEntry.Destination)) { continue }
            $projectFile = [IO.Path]::GetFullPath((Join-Path $projectRoot $receiptEntry.Destination))
            Assert-SafeDestinationParent -RepositoryRoot $projectRoot -Path $projectFile
            $entry = [pscustomobject]@{
                RelativePath = $receiptEntry.Destination
                SourcePath = $null
                ProjectPath = $projectFile
                ReceiptEntry = $receiptEntry
                Action = 'Conflict'
                Reason = 'The source file is missing or no longer selected by the package manifest (deletion conflict); its source mapping is unavailable and the project copy was preserved.'
                SourceBytes = $null
                ProjectBytes = $null
                SourceIdentity = $null
                ProjectIdentity = $null
                SourceHash = $null
                ProjectHash = $null
                PlannedHash = $null
                BaselineAdvance = $false
            }
            $projectItem = Get-ExistingItem $projectFile
            if ($null -eq $projectItem) {
                $entry.Reason = 'The project file is missing (deletion conflict); no file was recreated.'
            }
            elseif ($receipt.SchemaVersion -ge 2 -and
                (Get-ReceiptObjectIdentity -Path $projectFile) -cne $receiptEntry.Identity) {
                throw "Receipt conflict: installed object identity has changed: $projectFile"
            }
            elseif ($receiptEntry.Type -ceq 'SymbolicLink') {
                $entry.Action = 'Unsupported'
                $entry.Reason = 'Symbolic-link-managed files are not supported for bidirectional synchronization.'
            }
            elseif ($receipt.SchemaVersion -ge 2 -and
                ($projectItem.PSIsContainer -or
                    ($projectItem.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
                $entry.Reason = 'The managed project path is not a regular file; it was preserved.'
            }
            elseif ($receipt.SchemaVersion -lt 2) {
                $entry.Action = 'Unsupported'
                $entry.Reason = 'The receipt has no recorded filesystem identity.'
            }
            $entries.Add($entry)
        }
    }

    $sharedUpdates = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $entries | Where-Object {
        $_.Action -in @('ToProject', 'ToSource') -or $_.BaselineAdvance
    }) {
        foreach ($claim in $entry.SharedClaims) {
            $claimReceipt = $claim.Receipt
            if (-not $sharedUpdates.ContainsKey($claimReceipt.Path)) {
                $sharedUpdates.Add($claimReceipt.Path, [pscustomobject]@{
                    Receipt = $claimReceipt
                    Entries = [Collections.Generic.List[object]]::new()
                })
            }
            $sharedUpdates[$claimReceipt.Path].Entries.Add($entry)
        }
    }

    return [pscustomobject]@{
        Configuration = $manifest.Name
        ProjectRoot = $projectRoot
        PackageRoot = $manifest.PackagePath
        Receipt = $receipt
        ReceiptPath = $receiptPath
        ReceiptRoot = $receiptRoot
        ReceiptIdentity = $receiptIdentity
        Entries = $entries.ToArray()
        SharedReceiptUpdates = @($sharedUpdates.Values | Sort-Object { $_.Receipt.Configuration })
    }
}

function Write-ConfigurationSyncReport {
    param($Plan, [bool]$Planned)

    $suffix = if ($Planned) { ' (planned)' } else { '' }
    Write-Information -MessageData "Configuration: $($Plan.Configuration)" -InformationAction Continue
    if ($Planned) {
        Write-Information -MessageData 'Plan: changes are planned and have not been executed.' `
            -InformationAction Continue
    }
    foreach ($group in @(
        @{ Action = 'ToProject'; Label = 'To project' }
        @{ Action = 'ToSource'; Label = 'To source' }
        @{ Action = 'Unchanged'; Label = 'Unchanged' }
        @{ Action = 'Conflict'; Label = 'Conflicts' }
        @{ Action = 'Unsupported'; Label = 'Unsupported' }
    )) {
        Write-Information -MessageData "$($group.Label)$($suffix):" -InformationAction Continue
        foreach ($entry in @($Plan.Entries | Where-Object Action -eq $group.Action)) {
            $line = "  $($entry.RelativePath)"
            if ($entry.Action -in @('Conflict', 'Unsupported')) { $line += " - $($entry.Reason)" }
            Write-Information -MessageData $line -InformationAction Continue
        }
    }
    $toProject = @($Plan.Entries | Where-Object Action -eq 'ToProject').Count
    $toSource = @($Plan.Entries | Where-Object Action -eq 'ToSource').Count
    $unchanged = @($Plan.Entries | Where-Object Action -eq 'Unchanged').Count
    $conflicts = @($Plan.Entries | Where-Object Action -eq 'Conflict').Count
    $unsupported = @($Plan.Entries | Where-Object Action -eq 'Unsupported').Count
    $summary = if ($Planned) { 'Summary (planned; not executed):' } else { 'Summary:' }
    Write-Information -MessageData $summary -InformationAction Continue
    Write-Information -MessageData "  To project: $toProject" -InformationAction Continue
    Write-Information -MessageData "  To source:  $toSource" -InformationAction Continue
    Write-Information -MessageData "  Unchanged:  $unchanged" -InformationAction Continue
    Write-Information -MessageData "  Conflicts:  $conflicts" -InformationAction Continue
    Write-Information -MessageData "  Unsupported: $unsupported" -InformationAction Continue
}

function Assert-SyncRegularFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][byte[]]$Bytes,
        [Parameter(Mandatory)][string]$Identity, [string]$Description = 'File')

    $item = Get-ExistingItem $Path
    if ($null -ne $item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "$Description is a reparse point, not a regular file: $Path"
    }
    if ($null -eq $item -or $item.PSIsContainer) {
        throw "$Description is missing or is not a regular file: $Path"
    }
    if (-not (Test-BytesEqual ([IO.File]::ReadAllBytes($Path)) $Bytes)) {
        throw "$Description changed unexpectedly: $Path"
    }
    if ((Get-ReceiptObjectIdentity -Path $Path) -cne $Identity) {
        throw "$Description identity changed unexpectedly: $Path"
    }
}

function Test-SyncSameFileObject {
    param([string]$ActualIdentity, [string]$OriginalIdentity)

    $objectIdentityPrefixLength = 24
    return $ActualIdentity.Length -ge $objectIdentityPrefixLength -and
        $OriginalIdentity.Length -ge $objectIdentityPrefixLength -and
        $ActualIdentity.Substring(0, $objectIdentityPrefixLength) -ceq
        $OriginalIdentity.Substring(0, $objectIdentityPrefixLength)
}

function Test-SyncReplacementIdentity {
    param($Record, [string]$ActualIdentity)

    if (-not [string]::IsNullOrEmpty($Record.InstalledIdentity)) {
        return $ActualIdentity -ceq $Record.InstalledIdentity
    }
    return Test-SyncSameFileObject $ActualIdentity $Record.StageIdentity
}

function Assert-SyncEntryCurrent {
    param($Entry)

    Assert-SyncRegularFile -Path $Entry.SourcePath -Bytes $Entry.SourceBytes `
        -Identity $Entry.SourceIdentity -Description 'Configuration source'
    Assert-SyncRegularFile -Path $Entry.ProjectPath -Bytes $Entry.ProjectBytes `
        -Identity $Entry.ProjectIdentity -Description 'Managed project file'
}

function Assert-SyncEntryConverged {
    param($Entry)

    if ($Entry.Action -eq 'ToProject') {
        Assert-SyncRegularFile -Path $Entry.SourcePath -Bytes $Entry.SourceBytes `
            -Identity $Entry.SourceIdentity -Description 'Configuration source'
        Assert-SyncRegularFile -Path $Entry.ProjectPath -Bytes $Entry.SourceBytes `
            -Identity $Entry.ProjectIdentity -Description 'Synchronized project file'
    }
    elseif ($Entry.Action -eq 'ToSource') {
        Assert-SyncRegularFile -Path $Entry.SourcePath -Bytes $Entry.ProjectBytes `
            -Identity $Entry.SourceIdentity -Description 'Synchronized configuration source'
        Assert-SyncRegularFile -Path $Entry.ProjectPath -Bytes $Entry.ProjectBytes `
            -Identity $Entry.ProjectIdentity -Description 'Managed project file'
    }
    else {
        Assert-SyncRegularFile -Path $Entry.SourcePath -Bytes $Entry.SourceBytes `
            -Identity $Entry.SourceIdentity -Description 'Configuration source'
        Assert-SyncRegularFile -Path $Entry.ProjectPath -Bytes $Entry.ProjectBytes `
            -Identity $Entry.ProjectIdentity -Description 'Managed project file'
    }
}

function Invoke-SyncCheckpoint {
    param([string]$Phase, [string]$Path)
    $null = $Phase
    $null = $Path
}

function Invoke-SyncReplacement {
    param(
        [string]$Path,
        [string]$Root,
        [byte[]]$OriginalBytes,
        [string]$OriginalIdentity,
        [byte[]]$ReplacementBytes,
        [Collections.Generic.List[object]]$Journal
    )

    Assert-SafeDestinationParent -RepositoryRoot $Root -Path $Path
    Assert-SyncRegularFile -Path $Path -Bytes $OriginalBytes -Identity $OriginalIdentity
    $stage = Join-Path (Split-Path -Parent $Path) (
        '.developer-environment-sync-' + [guid]::NewGuid().ToString('N') + '.stage'
    )
    $backup = Join-Path (Split-Path -Parent $Path) (
        '.developer-environment-sync-' + [guid]::NewGuid().ToString('N') + '.backup'
    )
    $record = [pscustomobject]@{
        Path = $Path
        Root = $Root
        StagePath = $stage
        BackupPath = $backup
        OriginalBytes = $OriginalBytes
        OriginalIdentity = $OriginalIdentity
        ReplacementBytes = $ReplacementBytes
        StageIdentity = $null
        BackupIdentity = $OriginalIdentity
        InstalledIdentity = $null
    }
    $Journal.Add($record)
    Invoke-SyncCheckpoint -Phase 'BeforeStage' -Path $stage
    $stream = $null
    try {
        $stream = [IO.File]::Open($stage, [IO.FileMode]::CreateNew,
            [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        $firstChunkLength = [int][Math]::Floor($ReplacementBytes.Length / 2)
        $stream.Write($ReplacementBytes, 0, $firstChunkLength)
        Invoke-SyncCheckpoint -Phase 'DuringStage' -Path $stage
        $stream.Write($ReplacementBytes, $firstChunkLength, $ReplacementBytes.Length - $firstChunkLength)
        $stream.Flush($true)
        $stream.Dispose()
        $stream = $null
        if (-not (Test-BytesEqual ([IO.File]::ReadAllBytes($stage)) $ReplacementBytes)) {
            throw "Staged replacement verification failed: $stage"
        }
    }
    catch {
        $writeFailure = $_
        $closeFailure = $null
        if ($null -ne $stream) {
            try {
                $stream.Dispose()
                $stream = $null
            }
            catch { $closeFailure = $_.Exception.Message }
        }
        if ($null -ne $closeFailure) {
            throw "Staging failed: $($writeFailure.Exception.Message) The staging stream could not be closed: $closeFailure"
        }
        if ($null -ne (Get-ExistingItem $stage)) {
            try {
                $record.StageIdentity = Get-ReceiptObjectIdentity $stage
            }
            catch {
                throw "Staging failed: $($writeFailure.Exception.Message) The staging object identity could not be established: $($_.Exception.Message)"
            }
        }
        throw $writeFailure
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
    $record.StageIdentity = Get-ReceiptObjectIdentity $stage
    Invoke-SyncCheckpoint -Phase 'AfterStage' -Path $stage
    Assert-SyncRegularFile -Path $Path -Bytes $OriginalBytes -Identity $OriginalIdentity
    Invoke-SyncCheckpoint -Phase 'BeforeBackup' -Path $Path
    [IO.File]::Move($Path, $backup)
    $actualBackupIdentity = Get-ReceiptObjectIdentity $backup
    if ($actualBackupIdentity -cne $OriginalIdentity) {
        throw "Backup identity changed during synchronization: $backup"
    }
    Assert-SyncRegularFile -Path $backup -Bytes $OriginalBytes -Identity $record.BackupIdentity `
        -Description 'Synchronization backup'
    Invoke-SyncCheckpoint -Phase 'AfterBackup' -Path $Path
    [IO.File]::Move($stage, $Path)
    Invoke-SyncCheckpoint -Phase 'AfterInstallMove' -Path $Path
    $installedIdentity = Get-ReceiptObjectIdentity $Path
    Assert-SyncRegularFile -Path $Path -Bytes $ReplacementBytes -Identity $installedIdentity `
        -Description 'Synchronized file'
    if (-not (Test-SyncSameFileObject $installedIdentity $record.StageIdentity)) {
        throw "Staged file object changed during synchronization: $Path"
    }
    $record.InstalledIdentity = $installedIdentity
    Invoke-SyncCheckpoint -Phase 'AfterReplace' -Path $Path
    return $record
}

function Undo-SyncReplacement {
    param($Record)

    $errors = [Collections.Generic.List[string]]::new()
    try {
        Assert-SafeDestinationParent -RepositoryRoot $Record.Root -Path $Record.Path
        $backupItem = Get-ExistingItem $Record.BackupPath
        $targetItem = Get-ExistingItem $Record.Path
        if ($null -ne $backupItem) {
            if ($null -ne $targetItem) {
                $actualIdentity = Get-ReceiptObjectIdentity $Record.Path
                Assert-SyncRegularFile -Path $Record.Path -Bytes $Record.ReplacementBytes `
                    -Identity $actualIdentity -Description 'Replacement during rollback'
                if (-not (Test-SyncReplacementIdentity $Record $actualIdentity)) {
                    throw "Replacement object changed during rollback: $($Record.Path)"
                }
                [IO.File]::Delete($Record.Path)
            }
            Assert-SyncRegularFile -Path $Record.BackupPath -Bytes $Record.OriginalBytes `
                -Identity $Record.BackupIdentity -Description 'Synchronization backup'
            if ($null -ne (Get-ExistingItem $Record.Path)) {
                throw "Destination occupied; refusing to restore synchronization backup: $($Record.Path)"
            }
            [IO.File]::Move($Record.BackupPath, $Record.Path)
            Assert-SyncRegularFile -Path $Record.Path -Bytes $Record.OriginalBytes `
                -Identity $Record.OriginalIdentity -Description 'Restored file'
        }
        elseif ($null -ne $targetItem) {
            Assert-SyncRegularFile -Path $Record.Path -Bytes $Record.OriginalBytes `
                -Identity $Record.OriginalIdentity -Description 'Unchanged file during rollback'
        }
        else {
            throw "Original file and synchronization backup are both missing: $($Record.Path)"
        }
    }
    catch {
        $errors.Add($_.Exception.Message)
    }

    try {
        Assert-SafeDestinationParent -RepositoryRoot $Record.Root -Path $Record.StagePath
        $stageItem = Get-ExistingItem $Record.StagePath
        if ($null -ne $stageItem) {
            if ([string]::IsNullOrEmpty($Record.StageIdentity)) {
                throw "Staged file identity unavailable; inspect before cleanup: $($Record.StagePath)"
            }
            if ($stageItem.PSIsContainer -or ($stageItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                (Get-ReceiptObjectIdentity -Path $Record.StagePath) -cne $Record.StageIdentity) {
                throw "Synchronization staging object changed; refusing cleanup: $($Record.StagePath)"
            }
            [IO.File]::Delete($Record.StagePath)
        }
    }
    catch {
        $errors.Add($_.Exception.Message)
    }

    if ($errors.Count -gt 0) {
        throw "Rollback incomplete for '$($Record.Path)': $($errors -join '; ')"
    }
}

function Get-UpdatedSyncReceiptContent {
    param($Plan, [Collections.Generic.List[object]]$ChangedEntries)

    $changed = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $ChangedEntries) { $changed[$entry.RelativePath] = $entry }
    $files = foreach ($receiptEntry in $Plan.Receipt.Files) {
        $entry = if ($changed.ContainsKey($receiptEntry.Destination)) {
            $changed[$receiptEntry.Destination]
        } else { $null }
        $state = if ($null -ne $entry) { $entry.PlannedHash } else { $receiptEntry.State }
        $identity = if ($null -ne $entry) {
            Get-ReceiptObjectIdentity -Path $entry.ProjectPath
        } else { $receiptEntry.Identity }
        $fileData = [ordered]@{
            destination = $receiptEntry.Destination
            type = $receiptEntry.Type
            state = $state
            identity = $identity
        }
        if ($Plan.Receipt.SchemaVersion -eq 3) {
            $fileData.provenance = @($receiptEntry.Provenance | Where-Object {
                $null -ne $_.ProviderPackage
            } | ForEach-Object {
                [ordered]@{
                    provider = $_.ProviderPackage
                    source = $_.SourceRelativePath
                    dependencyChains = @($_.DependencyChains)
                }
            })
        }
        $fileData
    }
    $directories = foreach ($directory in $Plan.Receipt.Directories) {
        [ordered]@{ destination = $directory.Destination; identity = $directory.Identity }
    }
    $data = [ordered]@{
        schemaVersion = $Plan.Receipt.SchemaVersion
        configuration = $Plan.Receipt.Configuration
        installationId = $Plan.Receipt.InstallationId
        updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        files = @($files | Sort-Object { $_.destination })
        directories = @($directories | Sort-Object { $_.destination })
    }
    return ,[Text.UTF8Encoding]::new($false, $true).GetBytes(($data | ConvertTo-Json -Depth 10))
}

function Get-UpdatedSharedSyncReceiptContent {
    param($Update)

    $changed = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Update.Entries) { $changed[$entry.RelativePath] = $entry }
    $files = foreach ($receiptEntry in $Update.Receipt.Files) {
        $entry = if ($changed.ContainsKey($receiptEntry.Destination)) {
            $changed[$receiptEntry.Destination]
        } else { $null }
        [ordered]@{
            destination = $receiptEntry.Destination
            type = $receiptEntry.Type
            state = if ($null -ne $entry) { $entry.PlannedHash } else { $receiptEntry.State }
            identity = if ($null -ne $entry) {
                Get-ReceiptObjectIdentity -Path $entry.ProjectPath
            } else { $receiptEntry.Identity }
            provenance = @($receiptEntry.Provenance | Where-Object {
                $null -ne $_.ProviderPackage
            } | ForEach-Object {
                [ordered]@{
                    provider = $_.ProviderPackage
                    source = $_.SourceRelativePath
                    dependencyChains = @($_.DependencyChains)
                }
            })
        }
    }
    $directories = foreach ($directory in $Update.Receipt.Directories) {
        [ordered]@{ destination = $directory.Destination; identity = $directory.Identity }
    }
    $data = [ordered]@{
        schemaVersion = 3
        configuration = $Update.Receipt.Configuration
        installationId = $Update.Receipt.InstallationId
        updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        files = @($files | Sort-Object { $_.destination })
        directories = @($directories | Sort-Object { $_.destination })
    }
    return ,[Text.UTF8Encoding]::new($false, $true).GetBytes(($data | ConvertTo-Json -Depth 10))
}

function Invoke-ConfigurationSync {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration
    )

    $ErrorActionPreference = 'Stop'
    $plan = Get-ConfigurationSyncPlan -ProjectPath $ProjectPath `
        -ConfigurationRoot $ConfigurationRoot -Configuration $Configuration
    $changes = @($plan.Entries | Where-Object {
        $_.Action -in @('ToProject', 'ToSource') -or $_.BaselineAdvance
    })
    $planned = $changes.Count -gt 0 -or [bool]$WhatIfPreference
    Write-ConfigurationSyncReport -Plan $plan -Planned $planned
    if ($changes.Count -eq 0) { return }
    if (-not $PSCmdlet.ShouldProcess($plan.ProjectRoot, "Synchronize configuration $($plan.Configuration)")) {
        return
    }

    $journal = [Collections.Generic.List[object]]::new()
    try {
        if ($null -ne $plan.Receipt) {
            Assert-SyncRegularFile -Path $plan.ReceiptPath -Bytes $plan.Receipt.OriginalBytes `
                -Identity $plan.ReceiptIdentity -Description 'Configuration receipt'
        }
        foreach ($entry in $changes) {
            Assert-SyncEntryCurrent $entry
        }

        $changedEntries = [Collections.Generic.List[object]]::new()
        foreach ($entry in $changes) {
            if ($entry.Action -eq 'ToProject') {
                Assert-SyncEntryCurrent $entry
                $replacement = Invoke-SyncReplacement -Path $entry.ProjectPath -Root $plan.ProjectRoot `
                    -OriginalBytes $entry.ProjectBytes -OriginalIdentity $entry.ProjectIdentity `
                    -ReplacementBytes $entry.SourceBytes -Journal $journal
                $entry.PlannedHash = $entry.SourceHash
                $entry.ProjectIdentity = $replacement.InstalledIdentity
                $changedEntries.Add($entry)
            }
            elseif ($entry.Action -eq 'ToSource') {
                Assert-SyncEntryCurrent $entry
                $replacement = Invoke-SyncReplacement -Path $entry.SourcePath -Root $entry.ProviderPackageRoot `
                    -OriginalBytes $entry.SourceBytes -OriginalIdentity $entry.SourceIdentity `
                    -ReplacementBytes $entry.ProjectBytes -Journal $journal
                $entry.PlannedHash = $entry.ProjectHash
                $entry.SourceIdentity = $replacement.InstalledIdentity
                $changedEntries.Add($entry)
            }
            elseif ($entry.BaselineAdvance) {
                Assert-SyncEntryCurrent $entry
                $changedEntries.Add($entry)
            }
        }

        foreach ($entry in $changedEntries) { Assert-SyncEntryConverged $entry }

        $receiptBytes = Get-UpdatedSyncReceiptContent -Plan $plan -ChangedEntries $changedEntries
        Invoke-SyncReplacement -Path $plan.ReceiptPath -Root $plan.ReceiptRoot `
            -OriginalBytes $plan.Receipt.OriginalBytes -OriginalIdentity $plan.ReceiptIdentity `
            -ReplacementBytes $receiptBytes -Journal $journal
        $writtenReceipt = Read-ConfigurationReceipt -Path $plan.ReceiptPath -Configuration $plan.Configuration
        if ($null -eq $writtenReceipt -or $writtenReceipt.SchemaVersion -ne $plan.Receipt.SchemaVersion) {
            throw 'Synchronized receipt verification failed; the schema version changed unexpectedly.'
        }
        foreach ($update in $plan.SharedReceiptUpdates) {
            $relatedBytes = Get-UpdatedSharedSyncReceiptContent -Update $update
            Invoke-SyncReplacement -Path $update.Receipt.Path -Root $plan.ReceiptRoot `
                -OriginalBytes $update.Receipt.OriginalBytes `
                -OriginalIdentity $update.Receipt.ObjectIdentity `
                -ReplacementBytes $relatedBytes -Journal $journal | Out-Null
            $relatedReceipt = Read-ConfigurationReceipt -Path $update.Receipt.Path `
                -Configuration $update.Receipt.Configuration
            if ($null -eq $relatedReceipt -or $relatedReceipt.SchemaVersion -ne 3) {
                throw "Shared synchronized receipt verification failed: $($update.Receipt.Path)"
            }
            Assert-ConfigurationReceiptState -Receipt $relatedReceipt -ProjectRoot $plan.ProjectRoot
        }
        foreach ($entry in $changedEntries) {
            $recorded = @($writtenReceipt.Files | Where-Object {
                [string]::Equals($_.Destination, $entry.RelativePath, [StringComparison]::OrdinalIgnoreCase)
            })
            if ($recorded.Count -ne 1 -or $recorded[0].State -cne $entry.PlannedHash) {
                throw "Synchronized receipt baseline verification failed: $($entry.RelativePath)"
            }
        }
        foreach ($entry in $changedEntries) { Assert-SyncEntryConverged $entry }
        Invoke-SyncCheckpoint -Phase 'AfterReceiptReplace' -Path $plan.ReceiptPath
    }
    catch {
        $failure = $_
        $rollbackErrors = [Collections.Generic.List[string]]::new()
        for ($index = $journal.Count - 1; $index -ge 0; $index--) {
            try { Undo-SyncReplacement $journal[$index] }
            catch { $rollbackErrors.Add("$($journal[$index].Path): $($_.Exception.Message)") }
        }
        if ($rollbackErrors.Count -gt 0) {
            throw "Synchronization failed: $($failure.Exception.Message) Rollback failed: $($rollbackErrors -join '; ')"
        }
        throw $failure
    }

    foreach ($record in $journal) {
        try {
            Assert-SyncRegularFile -Path $record.BackupPath -Bytes $record.OriginalBytes `
                -Identity $record.BackupIdentity -Description 'Committed synchronization backup'
            [IO.File]::Delete($record.BackupPath)
        }
        catch {
            Write-Warning "Synchronization committed, but backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Inspect and remove it manually after verification." -WarningAction Continue
        }
    }
    Write-Information -MessageData 'Synchronization completed successfully.' -InformationAction Continue
    Write-ConfigurationSyncReport -Plan $plan -Planned $false
}

Export-ModuleMember -Function Get-ConfigurationSyncPlan, Invoke-ConfigurationSync
