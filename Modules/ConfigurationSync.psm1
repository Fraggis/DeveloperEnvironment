#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
. (Join-Path $PSScriptRoot '..\Scripts\ConfigurationPresentation.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')
. (Join-Path $PSScriptRoot '..\Scripts\ConfigurationTransactionJournal.ps1')

function Get-SyncHash {
    param([Parameter(Mandatory)][byte[]]$Bytes)

    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Assert-NoPendingSyncSourceJournal {
    param([string]$Path)

    for ($directory = [IO.Path]::GetDirectoryName($Path); $directory;
        $directory = [IO.Path]::GetDirectoryName($directory)) {
        if (Get-ExistingItem (Join-Path $directory '.git')) {
            Assert-NoPendingProjectJournal -Root $directory
            return
        }
    }
}

function Get-SyncContentSnapshot {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes,
        [string]$Identity,
        [string]$Baseline,
        [string]$IdentityPath
    )

    # Callers validate paths and object types; identity timing differs between file roles.
    $hash = Get-SyncHash -Bytes $Bytes
    if ($IdentityPath) { $Identity = Get-ReceiptObjectIdentity -Path $IdentityPath }
    return [pscustomobject]@{
        Bytes    = $Bytes
        Hash     = $hash
        Identity = $Identity
        Baseline = $Baseline
    }
}

function Get-SyncContentRelationship {
    param([string]$SourceHash, [string]$DestinationHash, [string]$Baseline)

    return [pscustomobject]@{
        SourceMatchesBaseline      = $SourceHash -ceq $Baseline
        DestinationMatchesBaseline = $DestinationHash -ceq $Baseline
        SourceMatchesDestination   = $SourceHash -ceq $DestinationHash
    }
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
            -Configuration $Provenance.ProviderPackage -AllowMissingSources -RequireExecutable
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

function Assert-SyncConfigurationRoot {
    param([Parameter(Mandatory)][string]$ConfigurationRoot)

    try {
        $origin = Get-ConfigurationRootOrigin -ConfigurationRoot $ConfigurationRoot
        $packages = Get-ConfigurationPackageCatalog -ConfigurationRoot $origin.path -AllowMissingSources
        if ($packages.Count -eq 0) {
            throw 'No configuration manifests were found in immediate child directories.'
        }
        return $origin
    }
    catch {
        throw "Invalid ConfigurationRoot '$ConfigurationRoot': $($_.Exception.Message) Supply a directory containing valid configuration packages."
    }
}

function Resolve-SyncConfigurationRoot {
    param([Parameter(Mandatory)][object[]]$Receipts)

    $identities = @($Receipts | ForEach-Object { $_.ConfigurationRoot.Identity } | Sort-Object -Unique)
    if ($identities.Count -gt 1) {
        throw 'Installation receipts identify multiple configuration roots. Specify -ConfigurationRoot explicitly and synchronize each root separately.'
    }
    $paths = @($Receipts | ForEach-Object { $_.ConfigurationRoot.Path } | Select-Object -Unique)
    foreach ($path in $paths) {
        $item = Get-ExistingItem $path
        if ($null -eq $item -or -not $item.PSIsContainer -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        $origin = Get-ConfigurationRootOrigin -ConfigurationRoot $path
        if ($origin.identity -ceq $identities[0]) { return $origin.path }
    }
    throw "Cannot locate the configuration root recorded in receipt(s): $($paths -join ', '). Restore the original directory or specify its current path with -ConfigurationRoot."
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
        -Configuration $Configuration -AllowMissingSources -RequireExecutable
    if ($manifest.Scope -ne 'project') {
        throw "User-scoped configuration '$($manifest.Name)' cannot be synchronized."
    }
    $manifest.Files = @($manifest.Files | Where-Object ProviderScope -eq 'project')
    $providerRoots = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($package in $manifest.ResolvedPackages) {
        $providerRoots[$package.Name] = $package.PackagePath
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $projectRoot = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    Assert-NoPendingProjectJournal -Root $projectRoot
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot -ForExecution -AllowPublicationClaims)
    $receiptMatches = @($catalog | Where-Object { $_.Configuration -ieq $manifest.Name })
    if ($receiptMatches.Count -gt 1) {
        throw "Ambiguous receipts for configuration '$($manifest.Name)'."
    }
    $receipt = if ($receiptMatches.Count -eq 1) { $receiptMatches[0] } else { $null }
    $publishedPaths = @(foreach ($installed in $catalog) {
        foreach ($entry in $installed.Files) {
            if ($entry.Published) { $entry.Destination }
        }
    })
    foreach ($file in $manifest.Files) {
        if ($file.Destination -in $publishedPaths) {
            throw "Cannot synchronize '$($file.Destination)' as a personal file: it has a publication claim."
        }
    }
    if ($receipt -and $receipt.Files.Where({ $_.Published }, 'First').Count) {
        throw "Publication for '$($receipt.Configuration)' requires one-way project synchronization."
    }
    $rootIdentity = (Get-ConfigurationRootOrigin -ConfigurationRoot $ConfigurationRoot).identity
    if ($null -ne $receipt -and $receipt.ConfigurationRoot.Identity -cne $rootIdentity) {
        throw "ForeignConfigurationRoot: receipt '$($receipt.Path)' does not belong to configuration root '$ConfigurationRoot'."
    }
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
                    File  = $file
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
            RelativePath        = $relative
            SourcePath          = $file.SourcePath
            ProviderPackageRoot = $providerRoot
            ProviderPackage     = $file.ProviderPackage
            SourceRelativePath  = $file.SourceRelativePath
            DependencyChains    = @($file.DependencyChains)
            Provenance          = @($syncFile.Files | ForEach-Object {
                    [pscustomobject]@{
                        ProviderPackage    = $_.ProviderPackage
                        SourceRelativePath = $_.SourceRelativePath
                        DependencyChains   = @($_.DependencyChains)
                        SourcePath         = $_.SourcePath
                    }
                })
            ProjectPath         = $projectFile
            ReceiptEntry        = $receiptEntry
            Action              = 'Conflict'
            Reason              = $null
            SourceBytes         = $null
            ProjectBytes        = $null
            SourceIdentity      = $null
            ProjectIdentity     = $null
            SourceHash          = $null
            ProjectHash         = $null
            PlannedHash         = $null
            BaselineAdvance     = $false
            SharedClaims        = @()
        }
        if (-not $owned) {
            $entry.Reason = 'The project file is not owned by this configuration receipt; install it first.'
            $entries.Add($entry)
            continue
        }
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
        $projectSnapshot = Get-SyncContentSnapshot -Bytes $entry.ProjectBytes `
            -Identity $entry.ProjectIdentity -Baseline $receiptEntry.State
        $entry.ProjectHash = $projectSnapshot.Hash
        $sourceSnapshot = Get-SyncContentSnapshot -Bytes $entry.SourceBytes -IdentityPath $file.SourcePath
        $entry.SourceHash = $sourceSnapshot.Hash
        $entry.SourceIdentity = $sourceSnapshot.Identity
        $relationship = Get-SyncContentRelationship -SourceHash $sourceSnapshot.Hash `
            -DestinationHash $projectSnapshot.Hash -Baseline $projectSnapshot.Baseline
        if ($relationship.SourceMatchesBaseline -and $relationship.DestinationMatchesBaseline) {
            $entry.Action = 'Unchanged'
        }
        elseif (-not $relationship.SourceMatchesBaseline -and $relationship.DestinationMatchesBaseline) {
            $entry.Action = 'ToProject'
            $entry.PlannedHash = $entry.SourceHash
        }
        elseif ($relationship.SourceMatchesBaseline -and -not $relationship.DestinationMatchesBaseline) {
            $entry.Action = 'ToSource'
            $entry.PlannedHash = $entry.ProjectHash
        }
        elseif ($relationship.SourceMatchesDestination) {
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
                if ($candidateReceipt.SchemaVersion -ne 4) {
                    $entry.Action = 'Conflict'
                    $entry.BaselineAdvance = $false
                    $entry.Reason = 'A shared destination belongs to an installation that personal sync cannot update. Use Install-DEConfiguration for this shared file.'
                    continue
                }
                if ($candidateReceipt.ConfigurationRoot.Identity -cne $rootIdentity) {
                    $entry.Action = 'Conflict'
                    $entry.Reason = 'A shared destination is owned by a receipt from a different configuration root.'
                    continue
                }
                if ($candidateFile.Type -cne 'Copy') {
                    $entry.Action = 'Conflict'
                    $entry.Reason = 'A shared destination has an incompatible deployment method.'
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
                        File    = $candidateFile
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
                RelativePath    = $receiptEntry.Destination
                SourcePath      = $null
                ProjectPath     = $projectFile
                ReceiptEntry    = $receiptEntry
                Action          = 'Conflict'
                Reason          = 'The source file is missing or no longer selected by the package manifest (deletion conflict); its source mapping is unavailable and the project copy was preserved.'
                SourceBytes     = $null
                ProjectBytes    = $null
                SourceIdentity  = $null
                ProjectIdentity = $null
                SourceHash      = $null
                ProjectHash     = $null
                PlannedHash     = $null
                BaselineAdvance = $false
            }
            $projectItem = Get-ExistingItem $projectFile
            if ($null -eq $projectItem) {
                $entry.Reason = 'The project file is missing (deletion conflict); no file was recreated.'
            }
            elseif ((Get-ReceiptObjectIdentity -Path $projectFile) -cne $receiptEntry.Identity) {
                throw "Receipt conflict: installed object identity has changed: $projectFile"
            }
            elseif ($receiptEntry.Type -ceq 'SymbolicLink') {
                $entry.Action = 'Unsupported'
                $entry.Reason = 'Symbolic-link-managed files are not supported for bidirectional synchronization.'
            }
            elseif ($projectItem.PSIsContainer -or
                ($projectItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $entry.Reason = 'The managed project path is not a regular file; it was preserved.'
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
        Configuration        = $manifest.Name
        ConfigurationRoot    = [IO.Path]::GetFullPath($ConfigurationRoot)
        ProjectRoot          = $projectRoot
        PackageRoot          = $manifest.PackagePath
        Receipt              = $receipt
        ReceiptPath          = $receiptPath
        ReceiptRoot          = $receiptRoot
        ReceiptIdentity      = $receiptIdentity
        Entries              = $entries.ToArray()
        SharedReceiptUpdates = @($sharedUpdates.Values | Sort-Object { $_.Receipt.Configuration })
    }
}

function Write-SyncSummary {
    param([int]$SourceUpdates, [int]$DestinationUpdates, [int]$Conflicts, [switch]$Planned)

    $heading = if ($Planned) { 'Summary (planned; not executed):' } else { 'Summary:' }
    Write-Information -MessageData $heading -InformationAction Continue
    Write-ConfigurationTreeRow -ForceInformation -Rows @(
        @{ Label = 'Source updates'; Value = $SourceUpdates }
        @{ Label = 'Destination updates'; Value = $DestinationUpdates }
        @{ Label = 'Conflicts'; Value = $Conflicts }
    )
}

function Write-ConfigurationSyncReport {
    param($Plan, [string]$Status, [switch]$Planned, [switch]$WhatIfMode, [switch]$OutcomeOnly, $Failure)

    $conflicts = @($Plan.Entries | Where-Object Action -eq 'Conflict')
    $unsupported = @($Plan.Entries | Where-Object Action -eq 'Unsupported')
    $unchanged = @($Plan.Entries | Where-Object Action -eq 'Unchanged')
    $baselineUpdates = @($Plan.Entries | Where-Object BaselineAdvance)
    $sourceUpdates = @($Plan.Entries | Where-Object Action -eq 'ToSource')
    $destinationUpdates = @($Plan.Entries | Where-Object Action -eq 'ToProject')
    $executed = $Status -in 'Completed', 'Partially completed (conflicts or unsupported files)'

    if (-not $OutcomeOnly) {
        Write-ConfigurationSyncHeading -Heading 'Project configuration synchronization' -Direction 'bidirectional'
        Write-Information -MessageData "Configuration root: $($Plan.ConfigurationRoot)" -InformationAction Continue
        Write-Information -MessageData "Project: $($Plan.ProjectRoot)" -InformationAction Continue
        Write-Information -MessageData "Configuration: $($Plan.Configuration)" -InformationAction Continue
    }
    Write-Information -MessageData "Status: $Status" -InformationAction Continue
    if ($WhatIfMode) { Write-Information -MessageData 'Execution mode: WhatIf' -InformationAction Continue }

    $suffix = if ($Planned) { ' (proposed)' } elseif (-not $executed) { ' (not executed)' } else { '' }
    if (-not $OutcomeOnly -and $sourceUpdates.Count) {
        Write-Information -MessageData "Source updates${suffix}:" -InformationAction Continue
        Write-ConfigurationTreeRow -ForceInformation -Rows @($sourceUpdates | ForEach-Object {
                @{ Text = [IO.Path]::GetRelativePath($Plan.ConfigurationRoot, $_.SourcePath) }
            })
    }
    if (-not $OutcomeOnly -and $destinationUpdates.Count) {
        Write-Information -MessageData "Destination updates${suffix}:" -InformationAction Continue
        Write-ConfigurationTreeRow -ForceInformation -Rows @($destinationUpdates | ForEach-Object {
                @{ Text = $_.RelativePath }
            })
    }
    foreach ($section in @(@{ Title = 'Conflicts'; Entries = $conflicts }, @{ Title = 'Unsupported'; Entries = $unsupported })) {
        if (-not $OutcomeOnly -and $section.Entries.Count) {
            Write-Information -MessageData "$($section.Title):" -InformationAction Continue
            Write-ConfigurationTreeRow -ForceInformation -Rows @($section.Entries | ForEach-Object {
                    @{ Text = "$($_.RelativePath) - $($_.Reason)" }
                })
        }
    }
    if ($Failure) { Write-Information -MessageData "Failure: $Failure" -InformationAction Continue }
    Write-Verbose "Unchanged files: $($unchanged.Count)"
    if (-not $OutcomeOnly) {
        foreach ($entry in $unchanged) { Write-Verbose "Unchanged: $($entry.RelativePath)" }
        foreach ($entry in $baselineUpdates) { Write-Verbose "Baseline update: $($entry.RelativePath)" }
    }
    $receiptFiles = if ($sourceUpdates.Count + $destinationUpdates.Count + $baselineUpdates.Count -gt 0) {
        1 + $Plan.SharedReceiptUpdates.Count
    } else { 0 }
    Write-Verbose "Receipt files considered for update: $receiptFiles"
    $sourceCount = if ($Planned -or $executed) { $sourceUpdates.Count } else { 0 }
    $destinationCount = if ($Planned -or $executed) { $destinationUpdates.Count } else { 0 }
    Write-SyncSummary -SourceUpdates $sourceCount -DestinationUpdates $destinationCount -Conflicts $conflicts.Count -Planned:$Planned
}

function Test-SyncConfirmationPreview {
    param([Management.Automation.ConfirmImpact]$Preference, [bool]$WhatIfMode)

    # Both sync executors have Medium impact. PowerShell maps explicit -Confirm to Low
    # and -Confirm:$false to None before invoking them.
    return -not $WhatIfMode -and $Preference -in 'Low', 'Medium'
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
        Path              = $Path
        Root              = $Root
        StagePath         = $stage
        BackupPath        = $backup
        OriginalBytes     = $OriginalBytes
        OriginalIdentity  = $OriginalIdentity
        ReplacementBytes  = $ReplacementBytes
        StageIdentity     = $null
        BackupIdentity    = $OriginalIdentity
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

function Get-SyncReceiptEntryValue {
    param($ReceiptEntry, $Entry)

    $state = if ($null -ne $Entry) { $Entry.PlannedHash } else { $ReceiptEntry.State }
    $identity = if ($null -ne $Entry) {
        Get-ReceiptObjectIdentity -Path $Entry.ProjectPath
    }
    else { $ReceiptEntry.Identity }
    return [pscustomobject]@{ State = $state; Identity = $identity }
}

function Get-UpdatedSyncReceiptContent {
    param($Plan, [Collections.Generic.List[object]]$ChangedEntries)

    $changed = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $ChangedEntries) { $changed[$entry.RelativePath] = $entry }
    $files = foreach ($receiptEntry in $Plan.Receipt.Files) {
        $entry = if ($changed.ContainsKey($receiptEntry.Destination)) {
            $changed[$receiptEntry.Destination]
        }
        else { $null }
        $values = Get-SyncReceiptEntryValue -ReceiptEntry $receiptEntry -Entry $entry
        $fileData = [ordered]@{
            destination = $receiptEntry.Destination
            type        = $receiptEntry.Type
            state       = $values.State
            identity    = $values.Identity
        }
        $fileData.provenance = @($receiptEntry.Provenance | ForEach-Object {
                [ordered]@{
                    provider         = $_.ProviderPackage
                    source           = $_.SourceRelativePath
                    dependencyChains = @($_.DependencyChains)
                }
            })
        $fileData
    }
    $directories = foreach ($directory in $Plan.Receipt.Directories) {
        [ordered]@{ destination = $directory.Destination; identity = $directory.Identity }
    }
    $data = [ordered]@{
        schemaVersion   = 4
        configuration   = $Plan.Receipt.Configuration
        installationId  = $Plan.Receipt.InstallationId
        updatedUtc      = [DateTimeOffset]::UtcNow.ToString('O')
        files           = @($files | Sort-Object { $_.destination })
        directories     = @($directories | Sort-Object { $_.destination })
        excludePatterns = @($Plan.Receipt.ExcludePatterns)
    }
    Add-ConfigurationRootOrigin -Data $data -Receipt $Plan.Receipt
    return , [Text.UTF8Encoding]::new($false, $true).GetBytes(($data | ConvertTo-Json -Depth 10))
}

function Get-UpdatedSharedSyncReceiptContent {
    param($Update)

    $changed = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Update.Entries) { $changed[$entry.RelativePath] = $entry }
    $files = foreach ($receiptEntry in $Update.Receipt.Files) {
        $entry = if ($changed.ContainsKey($receiptEntry.Destination)) {
            $changed[$receiptEntry.Destination]
        }
        else { $null }
        $values = Get-SyncReceiptEntryValue -ReceiptEntry $receiptEntry -Entry $entry
        $record = [ordered]@{
            destination = $receiptEntry.Destination
            type        = $receiptEntry.Type
            state       = $values.State
            identity    = $values.Identity
            provenance  = @($receiptEntry.Provenance | Where-Object {
                    $null -ne $_.ProviderPackage
                } | ForEach-Object {
                    [ordered]@{
                        provider         = $_.ProviderPackage
                        source           = $_.SourceRelativePath
                        dependencyChains = @($_.DependencyChains)
                    }
                })
        }
        if ($receiptEntry.Published) { $record.published = $true }
        $record
    }
    $directories = foreach ($directory in $Update.Receipt.Directories) {
        [ordered]@{ destination = $directory.Destination; identity = $directory.Identity }
    }
    $data = [ordered]@{
        schemaVersion   = 4
        configuration   = $Update.Receipt.Configuration
        installationId  = $Update.Receipt.InstallationId
        updatedUtc      = [DateTimeOffset]::UtcNow.ToString('O')
        files           = @($files | Sort-Object { $_.destination })
        directories     = @($directories | Sort-Object { $_.destination })
        excludePatterns = @($Update.Receipt.ExcludePatterns)
    }
    Add-ConfigurationRootOrigin -Data $data -Receipt $Update.Receipt
    return , [Text.UTF8Encoding]::new($false, $true).GetBytes(($data | ConvertTo-Json -Depth 10))
}

function Invoke-ConfigurationSync {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration
    )

    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $projectRoot = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    Assert-NoPendingProjectJournal -Root $projectRoot
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot -ForExecution -AllowPublicationClaims)
    $receiptMatches = @($catalog | Where-Object { $_.Configuration -ieq $Configuration })
    if ($receiptMatches.Count -gt 1) { throw "Ambiguous receipts for configuration '$Configuration'." }
    $receipt = if ($receiptMatches.Count -eq 1) { $receiptMatches[0] } else { $null }
    if (-not $PSBoundParameters.ContainsKey('ConfigurationRoot')) {
        if ($null -eq $receipt) {
            throw "No installation receipt for configuration '$Configuration' in project '$projectRoot'. Install the configuration first or specify -ConfigurationRoot."
        }
        $ConfigurationRoot = Resolve-SyncConfigurationRoot -Receipts @($receipt)
    }
    $origin = Assert-SyncConfigurationRoot -ConfigurationRoot $ConfigurationRoot
    if ($null -ne $receipt -and $receipt.ConfigurationRoot.Identity -cne $origin.identity) {
        throw "ForeignConfigurationRoot: configuration '$Configuration' in project '$projectRoot' was installed from '$($receipt.ConfigurationRoot.Path)', not '$($origin.path)'. Use the original root or reinstall the configuration."
    }
    $plan = Get-ConfigurationSyncPlan -ProjectPath $ProjectPath `
        -ConfigurationRoot $origin.path -Configuration $Configuration
    $changes = @($plan.Entries | Where-Object {
            $_.Action -in @('ToProject', 'ToSource') -or $_.BaselineAdvance
        })
    foreach ($entry in $changes | Where-Object Action -eq 'ToSource') {
        Assert-NoPendingSyncSourceJournal -Path $entry.SourcePath
    }
    $hasProblems = @($plan.Entries | Where-Object Action -in @('Conflict', 'Unsupported')).Count -gt 0
    if ($changes.Count -eq 0) {
        $status = if ($hasProblems) { 'Conflicts or unsupported files' } else { 'No changes required' }
        Write-ConfigurationSyncReport -Plan $plan -Status $status -WhatIfMode:$WhatIfPreference
        return
    }
    $confirmationPreview = Test-SyncConfirmationPreview -Preference $ConfirmPreference -WhatIfMode $WhatIfPreference
    $proposedStatus = if ($hasProblems) { 'Conflicts or unsupported files' } else { 'Planned' }
    if ($confirmationPreview) {
        Write-ConfigurationSyncReport -Plan $plan -Status $proposedStatus -Planned
    }
    if (-not $PSCmdlet.ShouldProcess($plan.ProjectRoot, "Synchronize configuration $($plan.Configuration)")) {
        if ($confirmationPreview) {
            Write-Information -MessageData 'Status: Not executed' -InformationAction Continue
        }
        else {
            Write-ConfigurationSyncReport -Plan $plan -Status $proposedStatus -Planned -WhatIfMode:$WhatIfPreference
        }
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
        if ($null -eq $writtenReceipt -or $writtenReceipt.SchemaVersion -ne 4) {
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
            if ($null -eq $relatedReceipt -or $relatedReceipt.SchemaVersion -ne 4) {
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
        $status = if ($rollbackErrors.Count) { 'RollbackFailed' } else { 'RolledBack' }
        Write-ConfigurationSyncReport -Plan $plan -Status $status -Failure $failure.Exception.Message -OutcomeOnly:$confirmationPreview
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
    $status = if ($hasProblems) { 'Partially completed (conflicts or unsupported files)' } else { 'Completed' }
    Write-ConfigurationSyncReport -Plan $plan -Status $status -OutcomeOnly:$confirmationPreview
}

function Invoke-GlobalSyncGit {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Arguments)

    $output = @(& git -C $Path @Arguments 2>&1 | ForEach-Object { "$_" })
    return [pscustomobject]@{ Succeeded = $LASTEXITCODE -eq 0; Lines = $output }
}

function Add-GlobalSyncDiscoveryIssue {
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Message,
        [string[]]$Projects = @()
    )

    $State.Errors.Add([pscustomobject]@{ Kind = $Kind; Message = $Message; Projects = @($Projects) })
}

function Test-GlobalSyncGitMarker {
    param([Parameter(Mandatory)][string]$Directory)

    $marker = Join-Path $Directory '.git'
    return [IO.File]::Exists($marker) -or [IO.Directory]::Exists($marker)
}

function Add-GlobalSyncWorktree {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$State)

    $info = Invoke-GlobalSyncGit $Path @(
        'rev-parse', '--path-format=absolute', '--show-toplevel', '--absolute-git-dir', '--git-common-dir'
    )
    if (-not $info.Succeeded -or $info.Lines.Count -ne 3) {
        Add-GlobalSyncDiscoveryIssue $State 'Discovery' "Cannot inspect the Git worktree at '$Path': $($info.Lines -join ' ')"
        return
    }
    $root = [IO.Path]::GetFullPath($info.Lines[0])
    if ($State.Worktrees.ContainsKey($root)) { return }
    $gitDirectory = [IO.Path]::GetFullPath($info.Lines[1])
    $commonDirectory = [IO.Path]::GetFullPath($info.Lines[2])
    $rootItem = Get-ExistingItem $root
    if ($null -eq $rootItem -or -not $rootItem.PSIsContainer -or
        ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Add-GlobalSyncDiscoveryIssue $State 'Discovery' "Project root must be a directory without a reparse point: $root" @($root)
        return
    }
    try { $identity = Get-ReceiptObjectIdentity -Path $root }
    catch {
        Add-GlobalSyncDiscoveryIssue $State 'Discovery' "Cannot establish the identity of project '$root': $($_.Exception.Message)" @($root)
        return
    }
    if ($State.Identities.ContainsKey($identity)) {
        Add-GlobalSyncDiscoveryIssue $State 'AmbiguousInstallation' "Project '$root' is the same directory as '$($State.Identities[$identity])' reached through a different path; the installation is ambiguous." @($root, $State.Identities[$identity])
        return
    }
    if ($State.GitDirectories.ContainsKey($gitDirectory)) {
        Add-GlobalSyncDiscoveryIssue $State 'AmbiguousInstallation' "Projects '$root' and '$($State.GitDirectories[$gitDirectory])' share Git directory '$gitDirectory'; the installation is ambiguous." @($root, $State.GitDirectories[$gitDirectory])
        return
    }
    $State.Identities.Add($identity, $root)
    $State.GitDirectories.Add($gitDirectory, $root)
    $null = $State.CommonDirectories.Add($commonDirectory)
    $State.Worktrees.Add($root, [pscustomobject]@{
            Root            = $root
            GitDirectory    = $gitDirectory
            CommonDirectory = $commonDirectory
        })
}

function Find-GlobalSyncInstallation {
    param(
        [Parameter(Mandatory)][string[]]$ProjectSearchPath,
        [string[]]$ExcludePath = @()
    )

    $comparer = [StringComparer]::OrdinalIgnoreCase
    $comparison = [StringComparison]::OrdinalIgnoreCase
    $state = [pscustomobject]@{
        Errors                           = [Collections.Generic.List[object]]::new()
        Notes                            = [Collections.Generic.List[string]]::new()
        Worktrees                        = [Collections.Generic.Dictionary[string, object]]::new($comparer)
        Identities                       = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
        GitDirectories                   = [Collections.Generic.Dictionary[string, string]]::new($comparer)
        CommonDirectories                = [Collections.Generic.HashSet[string]]::new($comparer)
        Manifests                        = [Collections.Generic.Dictionary[string, object]]::new($comparer)
        Projects                         = [Collections.Generic.List[object]]::new()
        SearchPaths                      = [Collections.Generic.List[string]]::new()
        ExcludedPaths                    = [Collections.Generic.List[string]]::new()
        SkippedPaths                     = [Collections.Generic.List[object]]::new()
        RepositoriesWithoutInstallations = [Collections.Generic.List[string]]::new()
    }
    $excluded = [Collections.Generic.HashSet[string]]::new($comparer)
    foreach ($path in $ExcludePath) {
        if ([string]::IsNullOrWhiteSpace($path)) {
            Add-GlobalSyncDiscoveryIssue $state 'Discovery' 'An excluded search path must not be blank.'
            continue
        }
        $fullPath = [IO.Path]::GetFullPath($path).TrimEnd([IO.Path]::DirectorySeparatorChar)
        if ($excluded.Add($fullPath)) { $state.ExcludedPaths.Add($fullPath) }
    }
    $candidates = [Collections.Generic.List[string]]::new()
    foreach ($searchPath in $ProjectSearchPath) {
        if ([string]::IsNullOrWhiteSpace($searchPath)) {
            Add-GlobalSyncDiscoveryIssue $state 'Discovery' 'A project search path must not be blank.'
            continue
        }
        $fullSearchPath = [IO.Path]::GetFullPath($searchPath)
        $state.SearchPaths.Add($fullSearchPath)
        $searchItem = Get-ExistingItem $fullSearchPath
        if ($null -eq $searchItem -or -not $searchItem.PSIsContainer) {
            Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Project search path does not exist or is not a directory: $fullSearchPath"
            continue
        }
        if ($searchItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Project search path must not be a symbolic link, junction, or other reparse point: $fullSearchPath"
            continue
        }
        if ($excluded.Contains($fullSearchPath.TrimEnd([IO.Path]::DirectorySeparatorChar))) {
            Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Project search path is also excluded: $fullSearchPath"
            continue
        }
        # A containing repository is recognized by a .git marker in an ancestor rather than by Git's
        # localized error text; once a marker exists, any Git failure blocks discovery.
        $ancestor = [IO.DirectoryInfo]::new($fullSearchPath).Parent
        while ($null -ne $ancestor -and -not (Test-GlobalSyncGitMarker $ancestor.FullName)) {
            $ancestor = $ancestor.Parent
        }
        if ($null -ne $ancestor) {
            $containing = Invoke-GlobalSyncGit $fullSearchPath @('rev-parse', '--path-format=absolute', '--show-toplevel')
            if ($containing.Succeeded -and $containing.Lines.Count -eq 1) {
                $candidates.Add($containing.Lines[0])
            }
            elseif (-not $containing.Succeeded) {
                Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Project search path '$fullSearchPath' is below Git metadata at '$($ancestor.FullName)', but Git cannot inspect it: $($containing.Lines -join ' ')"
            }
        }
        $pending = [Collections.Generic.Stack[string]]::new()
        $pending.Push($fullSearchPath)
        while ($pending.Count -gt 0) {
            $directory = $pending.Pop()
            try { $children = [IO.DirectoryInfo]::new($directory).GetDirectories() }
            catch {
                Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Cannot enumerate directory '$directory' while discovering projects: $($_.Exception.Message)"
                continue
            }
            if (Test-GlobalSyncGitMarker $directory) { $candidates.Add($directory) }
            foreach ($child in $children) {
                if ($child.Name -ieq '.git') { continue }
                if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    $state.SkippedPaths.Add([pscustomobject]@{
                            Path = $child.FullName; Reason = 'ReparsePoint'
                            Message = 'Symbolic links, junctions, and other reparse points are not traversed.'
                        })
                    continue
                }
                if ($excluded.Contains($child.FullName)) {
                    $state.SkippedPaths.Add([pscustomobject]@{
                            Path = $child.FullName; Reason = 'Excluded'
                            Message = 'Excluded by -ExcludePath.'
                        })
                    continue
                }
                $pending.Push($child.FullName)
            }
        }
    }
    foreach ($candidate in $candidates) { Add-GlobalSyncWorktree -Path $candidate -State $state }

    foreach ($commonDirectory in @($state.CommonDirectories)) {
        $anchor = @($state.Worktrees.Values | Where-Object {
                [string]::Equals($_.CommonDirectory, $commonDirectory, $comparison)
            })[0]
        $list = Invoke-GlobalSyncGit $anchor.Root @('worktree', 'list', '--porcelain')
        if (-not $list.Succeeded) {
            Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Cannot list the worktrees of '$($anchor.Root)': $($list.Lines -join ' ')" @($anchor.Root)
            continue
        }
        $listed = [Collections.Generic.List[object]]::new()
        foreach ($line in $list.Lines) {
            if ($line.StartsWith('worktree ', [StringComparison]::Ordinal)) {
                $listed.Add([pscustomobject]@{ Path = $line.Substring('worktree '.Length); Bare = $false })
            }
            elseif ($line -ceq 'bare' -and $listed.Count -gt 0) { $listed[$listed.Count - 1].Bare = $true }
        }
        foreach ($worktree in $listed) {
            if ($worktree.Bare) { continue }
            $worktreePath = [IO.Path]::GetFullPath($worktree.Path)
            if ([IO.Directory]::Exists($worktreePath)) { Add-GlobalSyncWorktree -Path $worktreePath -State $state }
        }
        $administrationRoot = Join-Path $commonDirectory 'worktrees'
        if (-not [IO.Directory]::Exists($administrationRoot)) { continue }
        try { $administrationDirectories = [IO.DirectoryInfo]::new($administrationRoot).GetDirectories() }
        catch {
            Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Cannot enumerate linked worktree metadata '$administrationRoot': $($_.Exception.Message)" @($anchor.Root)
            continue
        }
        foreach ($administration in $administrationDirectories) {
            $receiptDirectory = Join-Path $administration.FullName 'developer-environment\receipts'
            try {
                if (-not [IO.Directory]::Exists($receiptDirectory) -or
                    @([IO.Directory]::EnumerateFileSystemEntries($receiptDirectory)).Count -eq 0) { continue }
                $gitDirectoryFile = Join-Path $administration.FullName 'gitdir'
                if (-not [IO.File]::Exists($gitDirectoryFile)) {
                    Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Linked worktree metadata '$($administration.FullName)' contains configuration receipts but does not record its worktree location." @($anchor.Root)
                    continue
                }
                $recordedGitFile = ([IO.File]::ReadAllText($gitDirectoryFile)).Trim()
                if (-not [IO.Path]::IsPathRooted($recordedGitFile)) {
                    $recordedGitFile = Join-Path $administration.FullName $recordedGitFile
                }
                $worktreePath = Split-Path -Parent ([IO.Path]::GetFullPath($recordedGitFile))
            }
            catch {
                Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Cannot read linked worktree metadata '$($administration.FullName)': $($_.Exception.Message)" @($anchor.Root)
                continue
            }
            if (-not [IO.Directory]::Exists($worktreePath)) {
                Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Linked worktree '$worktreePath' has configuration receipts in '$receiptDirectory', but its directory is missing. Restore the worktree or remove its installations before global synchronization." @($anchor.Root)
            }
            elseif (-not $state.Worktrees.ContainsKey($worktreePath)) {
                Add-GlobalSyncDiscoveryIssue $state 'Discovery' "Linked worktree '$worktreePath' has configuration receipts in '$receiptDirectory', but Git did not report it as a worktree of '$($anchor.Root)'. Repair the worktree metadata before global synchronization." @($anchor.Root)
            }
        }
    }

    foreach ($worktree in @($state.Worktrees.Values | Sort-Object Root)) {
        $projectRoot = $worktree.Root
        try { Assert-NoPendingProjectJournal -Root $projectRoot }
        catch {
            Add-GlobalSyncDiscoveryIssue $state 'PendingRecovery' "Project '$projectRoot': $($_.Exception.Message)" @($projectRoot)
            continue
        }
        try { $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot -ForExecution) }
        catch {
            Add-GlobalSyncDiscoveryIssue $state 'InvalidReceipt' "Project '$projectRoot': $($_.Exception.Message)" @($projectRoot)
            continue
        }
        if ($catalog.Count -eq 0) {
            $state.RepositoriesWithoutInstallations.Add($projectRoot)
            continue
        }
        $receipts = [Collections.Generic.List[object]]::new()
        foreach ($receipt in $catalog) {
            $label = "Project '$projectRoot': the receipt for configuration '$($receipt.Configuration)' ($($receipt.Path))"
            try {
                $receipt | Add-Member -NotePropertyName ObjectIdentity `
                    -NotePropertyValue (Get-ReceiptObjectIdentity -Path $receipt.Path)
            }
            catch {
                Add-GlobalSyncDiscoveryIssue $state 'InvalidReceipt' "${label}: $($_.Exception.Message)" @($projectRoot)
                continue
            }
            $receipts.Add($receipt)
        }
        $state.Projects.Add([pscustomobject]@{
                Root         = $projectRoot
                GitDirectory = $worktree.GitDirectory
                Receipts     = $receipts.ToArray()
            })
    }
    return $state
}

function Resolve-GlobalSyncManifest {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)]$RootOrigin)

    $ConfigurationRoot = $RootOrigin.path
    $comparison = [StringComparison]::OrdinalIgnoreCase
    foreach ($project in $State.Projects) {
        $projectRoot = $project.Root
        $receipts = [Collections.Generic.List[object]]::new()
        foreach ($receipt in $project.Receipts) {
            $label = "Project '$projectRoot': the receipt for configuration '$($receipt.Configuration)' ($($receipt.Path))"
            $origin = $receipt.ConfigurationRoot
            if ($origin.Identity -cne $RootOrigin.identity) {
                $message = if ([string]::Equals($origin.Path, $ConfigurationRoot, $comparison)) {
                    "$label records configuration root '$($origin.Path)', but that directory has since been replaced by a different directory (for example, deleted and cloned again), so the current directory cannot be verified as the origin of the installation. Reinstall the configuration from '$ConfigurationRoot' to adopt it, then retry."
                }
                else {
                    "$label was installed from a different configuration root, '$($origin.Path)'. Synchronize it with that root, or reinstall it from '$ConfigurationRoot' before including it."
                }
                Add-GlobalSyncDiscoveryIssue $State 'ForeignConfigurationRoot' $message @($projectRoot)
                continue
            }
            if (-not [string]::Equals($origin.Path, $ConfigurationRoot, $comparison)) {
                $State.Notes.Add("$label records configuration root '$($origin.Path)', which is the same directory as '$ConfigurationRoot' after a rename or move; the installation is accepted.")
            }
            $receipts.Add($receipt)
        }
        $project.Receipts = $receipts.ToArray()
    }
    if ($State.Errors.Count -gt 0) { return }
    foreach ($project in $State.Projects) {
        $projectRoot = $project.Root
        $receipts = [Collections.Generic.List[object]]::new()
        foreach ($receipt in $project.Receipts) {
            $label = "Project '$projectRoot': the receipt for configuration '$($receipt.Configuration)' ($($receipt.Path))"
            if (-not $State.Manifests.ContainsKey($receipt.Configuration)) {
                $resolution = [pscustomobject]@{ Manifest = $null; Error = $null }
                try {
                    $resolution.Manifest = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot `
                        -Configuration $receipt.Configuration -AllowMissingSources -RequireExecutable
                }
                catch { $resolution.Error = $_.Exception.Message }
                $State.Manifests.Add($receipt.Configuration, $resolution)
            }
            $resolution = $State.Manifests[$receipt.Configuration]
            if ($null -ne $resolution.Error) {
                Add-GlobalSyncDiscoveryIssue $State 'UnresolvedConfiguration' "$label was installed from configuration root '$ConfigurationRoot', but the package cannot be resolved there: $($resolution.Error) Restore or repair the package, or uninstall the configuration, before global synchronization." @($projectRoot)
                continue
            }
            $receipts.Add($receipt)
        }
        $project.Receipts = $receipts.ToArray()
    }
}

function ConvertTo-GlobalSyncDestinationReference {
    param([Parameter(Mandatory)]$Physical)

    return [pscustomobject]@{
        ProjectRoot     = $Physical.ProjectRoot
        Destination     = $Physical.Destination
        DestinationPath = $Physical.Path
        Configurations  = @($Physical.Claims | ForEach-Object { $_.Configuration } | Sort-Object -Unique)
    }
}

function ConvertTo-GlobalSyncSourceReference {
    param([Parameter(Mandatory)]$Group)

    return [pscustomobject]@{
        ProviderPackage    = $Group.ProviderPackage
        SourceRelativePath = $Group.SourceRelativePath
        SourcePath         = $Group.SourcePath
    }
}

function Add-GlobalSyncConflict {
    param(
        [Parameter(Mandatory)]$Conflicts,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Message,
        [object[]]$Groups = @(),
        [object[]]$Physicals = @(),
        [string[]]$Projects = @()
    )

    $destinations = @($Physicals | ForEach-Object { ConvertTo-GlobalSyncDestinationReference $_ })
    $projectRoots = @(@($Projects) + @($destinations | ForEach-Object { $_.ProjectRoot }) |
        Where-Object { $_ } | Sort-Object -Unique)
    $Conflicts.Add([pscustomobject]@{
            Kind         = $Kind
            Message      = $Message
            Sources      = @($Groups | ForEach-Object { ConvertTo-GlobalSyncSourceReference $_ })
            Destinations = $destinations
            Projects     = $projectRoots
        })
    foreach ($group in $Groups) { $group.Blocked = $true }
    foreach ($physical in $Physicals) { $physical.Blocked = $true }
}

function Get-ConfigurationGlobalSyncPlan {
    [CmdletBinding()]
    param(
        [string]$ConfigurationRoot,
        [Parameter(Mandatory)][string[]]$ProjectSearchPath,
        [ValidateSet('ToSource', 'ToDestinations', 'All')][string]$Direction = 'ToSource',
        [string[]]$ExcludePath = @()
    )

    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) {
        throw 'Configuration synchronization requires reliable filesystem object identities, currently supported only on Windows.'
    }
    $origin = $null
    if ($PSBoundParameters.ContainsKey('ConfigurationRoot')) {
        $origin = Assert-SyncConfigurationRoot -ConfigurationRoot $ConfigurationRoot
    }
    $discovery = Find-GlobalSyncInstallation -ProjectSearchPath $ProjectSearchPath -ExcludePath $ExcludePath
    if ($null -eq $origin -and $discovery.Errors.Count -eq 0) {
        $receipts = @($discovery.Projects | ForEach-Object { $_.Receipts })
        if ($receipts.Count -eq 0) { throw 'No installations were discovered to synchronize.' }
        $resolvedRoot = Resolve-SyncConfigurationRoot -Receipts $receipts
        $origin = Assert-SyncConfigurationRoot -ConfigurationRoot $resolvedRoot
    }
    $configurationRootPath = if ($null -ne $origin) { $origin.path } else { $null }
    if ($null -ne $origin) { Resolve-GlobalSyncManifest -State $discovery -RootOrigin $origin }
    $comparer = [StringComparer]::OrdinalIgnoreCase
    $conflicts = [Collections.Generic.List[object]]::new()
    $notSynchronized = [Collections.Generic.List[object]]::new()
    $physicals = [Collections.Generic.Dictionary[string, object]]::new($comparer)
    $groups = [Collections.Generic.Dictionary[string, object]]::new($comparer)
    foreach ($issue in $discovery.Errors) {
        Add-GlobalSyncConflict -Conflicts $conflicts -Kind $issue.Kind -Message $issue.Message -Projects $issue.Projects
    }

    if ($discovery.Errors.Count -eq 0) {
        foreach ($project in $discovery.Projects) {
            foreach ($receipt in $project.Receipts) {
                $manifest = $discovery.Manifests[$receipt.Configuration].Manifest
                $providerRoots = [Collections.Generic.Dictionary[string, string]]::new($comparer)
                foreach ($package in $manifest.ResolvedPackages) { $providerRoots[$package.Name] = $package.PackagePath }
                $resolved = [Collections.Generic.Dictionary[string, Collections.Generic.List[object]]]::new($comparer)
                foreach ($file in ($manifest.Files | Where-Object ProviderScope -eq 'project')) {
                    if (-not $resolved.ContainsKey($file.Destination)) {
                        $resolved.Add($file.Destination, [Collections.Generic.List[object]]::new())
                    }
                    $resolved[$file.Destination].Add($file)
                }
                $claimed = [Collections.Generic.HashSet[string]]::new($comparer)
                foreach ($file in $receipt.Files) {
                    $null = $claimed.Add($file.Destination)
                    $key = "$($project.Root)|$($file.Destination)"
                    if (-not $physicals.ContainsKey($key)) {
                        $physicals.Add($key, [pscustomobject]@{
                                Key               = $key
                                ProjectRoot       = $project.Root
                                ReceiptRoot       = $project.GitDirectory
                                Destination       = $file.Destination
                                Path              = [IO.Path]::GetFullPath((Join-Path $project.Root $file.Destination))
                                Claims            = [Collections.Generic.List[object]]::new()
                                SourceKeys        = [Collections.Generic.List[string]]::new()
                                Type              = $file.Type
                                Baseline          = $file.State
                                RecordedIdentity  = $file.Identity
                                Bytes             = $null
                                Hash              = $null
                                Identity          = $null
                                Valid             = $false
                                Blocked           = $false
                                Linked            = $false
                                VirtualBaseline   = $file.State
                                NewBytes          = $null
                                Write             = $false
                                InstalledIdentity = $null
                            })
                    }
                    $physical = $physicals[$key]
                    $physical.Claims.Add([pscustomobject]@{
                            Configuration = $receipt.Configuration
                            Receipt       = $receipt
                            File          = $file
                        })
                    $claimLabel = "Configuration '$($receipt.Configuration)' in project '$($project.Root)'"
                    if (-not $resolved.ContainsKey($file.Destination)) {
                        Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'StaleClaim' -Physicals @($physical) `
                            -Message "$claimLabel still claims '$($file.Destination)', but its current manifest no longer selects that destination or its source is missing (deletion conflict). Reinstall or uninstall the configuration before global synchronization."
                        continue
                    }
                    $mapped = @($resolved[$file.Destination])
                    $modes = @($mapped | ForEach-Object { $_.InstallMode } | Sort-Object -Unique)
                    if ($modes.Count -ne 1 -or $modes[0] -cne $file.Type) {
                        Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'ProviderMapping' -Physicals @($physical) `
                            -Message "$claimLabel records '$($file.Type)' at '$($file.Destination)', but the current manifest resolves deployment method(s) '$($modes -join ', ')'. Reinstall before global synchronization."
                        continue
                    }
                    $recordedKeys = @($file.Provenance | Where-Object { $_.ProviderPackage } | ForEach-Object {
                            "$($_.ProviderPackage)|$($_.SourceRelativePath)".ToUpperInvariant()
                        } | Sort-Object -Unique)
                    $resolvedKeys = @($mapped | ForEach-Object {
                            "$($_.ProviderPackage)|$($_.SourceRelativePath)".ToUpperInvariant()
                        } | Sort-Object -Unique)
                    if (($recordedKeys -join "`n") -cne ($resolvedKeys -join "`n")) {
                        $recordedText = if ($recordedKeys.Count -gt 0) { $recordedKeys -join ', ' } else { 'none' }
                        Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'ProviderMapping' -Physicals @($physical) `
                            -Message "$claimLabel records provenance '$recordedText' for '$($file.Destination)', but the current manifest resolves '$($resolvedKeys -join ', ')'. Reinstall before global synchronization."
                        continue
                    }
                    foreach ($mapping in $mapped) {
                        $groupKey = [IO.Path]::GetFullPath($mapping.SourcePath)
                        if (-not $groups.ContainsKey($groupKey)) {
                            $groups.Add($groupKey, [pscustomobject]@{
                                    Key                = $groupKey
                                    ProviderPackage    = $mapping.ProviderPackage
                                    SourceRelativePath = $mapping.SourceRelativePath
                                    SourcePath         = $groupKey
                                    ProviderRoot       = $providerRoots[$mapping.ProviderPackage]
                                    DestinationKeys    = [Collections.Generic.List[string]]::new()
                                    Bytes              = $null
                                    Hash               = $null
                                    Identity           = $null
                                    Valid              = $false
                                    Blocked            = $false
                                    VirtualBytes       = $null
                                    VirtualHash        = $null
                                    InstalledIdentity  = $null
                                })
                        }
                        $group = $groups[$groupKey]
                        if (-not $group.DestinationKeys.Contains($key)) { $group.DestinationKeys.Add($key) }
                        if (-not $physical.SourceKeys.Contains($groupKey)) { $physical.SourceKeys.Add($groupKey) }
                    }
                }
                foreach ($destination in $resolved.Keys) {
                    if ($claimed.Contains($destination)) { continue }
                    $notSynchronized.Add([pscustomobject]@{
                            ProjectRoot    = $project.Root
                            Destination    = $destination
                            Configurations = @($receipt.Configuration)
                            Reason         = 'NotInstalled'
                            Message        = 'The current manifest selects this destination, but the installation does not own it; install the configuration to deploy it.'
                        })
                }
            }
        }

        $orderedPhysicals = @($physicals.Values | Sort-Object ProjectRoot, Destination)
        $orderedGroups = @($groups.Values | Sort-Object ProviderPackage, SourceRelativePath)
        $identityOwners = [Collections.Generic.Dictionary[string, Collections.Generic.List[object]]]::new(
            [StringComparer]::Ordinal
        )
        foreach ($physical in $orderedPhysicals) {
            if ($physical.Blocked) { continue }
            $label = "Destination '$($physical.Destination)' in project '$($physical.ProjectRoot)'"
            try {
                if (-not (Test-PathIsWithinDirectory -ParentPath $physical.ProjectRoot -ChildPath $physical.Path)) {
                    throw 'The destination escapes its project.'
                }
                Assert-SafeDestinationParent -RepositoryRoot $physical.ProjectRoot -Path $physical.Path
            }
            catch {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'UnsafeDestinationPath' -Physicals @($physical) `
                    -Message "$label no longer resolves safely: $($_.Exception.Message)"
                continue
            }
            $item = Get-ExistingItem $physical.Path
            if ($physical.Type -ceq 'SymbolicLink') {
                $physical.Linked = $true
                $linkIntact = $null -ne $item -and $item.LinkType -eq 'SymbolicLink' -and
                [string]$item.Target -ceq $physical.Baseline -and
                (Get-ReceiptObjectIdentity -Path $physical.Path) -ceq $physical.RecordedIdentity
                if (-not $linkIntact) {
                    Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'ModifiedDestination' -Physicals @($physical) `
                        -Message "$label is a managed symbolic link that is missing, retargeted, or replaced."
                    continue
                }
                $notSynchronized.Add([pscustomobject]@{
                        ProjectRoot    = $physical.ProjectRoot
                        Destination    = $physical.Destination
                        Configurations = @($physical.Claims | ForEach-Object { $_.Configuration } | Sort-Object -Unique)
                        Reason         = 'SymbolicLink'
                        Message        = 'Symbolic-link-managed destinations reference their source directly and are not copied.'
                    })
                continue
            }
            if ($null -eq $item) {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'MissingDestination' -Physicals @($physical) `
                    -Message "$label is missing (deletion conflict); no file is recreated or deleted."
                continue
            }
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'UnsafeDestinationPath' -Physicals @($physical) `
                    -Message "$label is not a regular file; symbolic links and other reparse points are not synchronized."
                continue
            }
            try { $physical.Identity = Get-ReceiptObjectIdentity -Path $physical.Path }
            catch {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'UnsafeDestinationPath' -Physicals @($physical) `
                    -Message "$label is inaccessible: $($_.Exception.Message)"
                continue
            }
            if ($physical.Identity -cne $physical.RecordedIdentity) {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'ReplacedDestination' -Physicals @($physical) `
                    -Message "$label was replaced by a different filesystem object since installation; its identity no longer matches the receipt."
                continue
            }
            $physical.Bytes = [IO.File]::ReadAllBytes($physical.Path)
            $snapshot = Get-SyncContentSnapshot -Bytes $physical.Bytes `
                -Identity $physical.Identity -Baseline $physical.Baseline
            $physical.Hash = $snapshot.Hash
            $physical.Valid = $true
            if (-not $identityOwners.ContainsKey($physical.Identity)) {
                $identityOwners.Add($physical.Identity, [Collections.Generic.List[object]]::new())
            }
            $identityOwners[$physical.Identity].Add($physical)
        }
        foreach ($group in $orderedGroups) {
            $members = @($group.DestinationKeys | ForEach-Object { $physicals[$_] })
            $label = "Source '$($group.SourceRelativePath)' of provider '$($group.ProviderPackage)'"
            $pathState = try {
                Get-SyncSourcePathState -PackageRoot $group.ProviderRoot -Path $group.SourcePath
            }
            catch { 'Unsupported' }
            $item = if ($pathState -eq 'Safe') { Get-ExistingItem $group.SourcePath } else { $null }
            if ($pathState -eq 'Missing' -or ($pathState -eq 'Safe' -and $null -eq $item)) {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'MissingSource' -Groups @($group) -Physicals $members `
                    -Message "$label is missing (deletion conflict); installed destinations are preserved."
                continue
            }
            if ($pathState -ne 'Safe' -or $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'UnsafeSourcePath' -Groups @($group) -Physicals $members `
                    -Message "$label is not a regular file inside its package or traverses a symbolic link, junction, or other reparse point."
                continue
            }
            $group.Bytes = [IO.File]::ReadAllBytes($group.SourcePath)
            $snapshot = Get-SyncContentSnapshot -Bytes $group.Bytes -IdentityPath $group.SourcePath
            $group.Hash = $snapshot.Hash
            $group.Identity = $snapshot.Identity
            $group.VirtualBytes = $group.Bytes
            $group.VirtualHash = $group.Hash
            $group.Valid = $true
            if (-not $identityOwners.ContainsKey($group.Identity)) {
                $identityOwners.Add($group.Identity, [Collections.Generic.List[object]]::new())
            }
            $identityOwners[$group.Identity].Add($group)
        }
        foreach ($identity in $identityOwners.Keys) {
            $owners = $identityOwners[$identity]
            if ($owners.Count -lt 2) { continue }
            $sharedGroups = @($owners | Where-Object { $_.PSObject.Properties['SourcePath'] })
            $sharedPhysicals = @($owners | Where-Object { -not $_.PSObject.Properties['SourcePath'] })
            Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'AmbiguousIdentity' -Groups $sharedGroups `
                -Physicals $sharedPhysicals `
                -Message 'Several managed destinations or configuration sources are the same filesystem object; the installations are ambiguous.'
        }
    }

    $testPhysicalUsable = {
        param($Physical)
        if (-not $Physical.Valid -or $Physical.Blocked -or $Physical.SourceKeys.Count -eq 0) { return $false }
        foreach ($sourceKey in $Physical.SourceKeys) {
            if (-not $groups[$sourceKey].Valid -or $groups[$sourceKey].Blocked) { return $false }
        }
        return $true
    }
    $orderedPhysicals = @($physicals.Values | Sort-Object ProjectRoot, Destination)
    $orderedGroups = @($groups.Values | Sort-Object ProviderPackage, SourceRelativePath)
    $collection = [Collections.Generic.List[object]]::new()
    $collectionEntries = [Collections.Generic.Dictionary[string, object]]::new($comparer)
    $distribution = [Collections.Generic.List[object]]::new()
    $collectionEvaluated = $discovery.Errors.Count -eq 0 -and $Direction -in @('ToSource', 'All')
    $distributionEvaluated = $false

    if ($collectionEvaluated) {
        foreach ($group in $orderedGroups) {
            $members = @($group.DestinationKeys | ForEach-Object { $physicals[$_] } |
                Where-Object { -not $_.Linked } | Sort-Object ProjectRoot, Destination)
            $entry = [pscustomobject]@{
                ProviderPackage        = $group.ProviderPackage
                SourceRelativePath     = $group.SourceRelativePath
                SourcePath             = $group.SourcePath
                Outcome                = 'AlreadyCurrent'
                SourceUpdateProposed   = $false
                SourceUpdated          = $false
                IdenticalContributions = $false
                ContributingProjects   = @()
                Destinations           = @()
            }
            $collection.Add($entry)
            $collectionEntries.Add($group.Key, $entry)
            $usable = $group.Valid -and -not $group.Blocked
            foreach ($member in $members) { if (-not $member.Valid -or $member.Blocked) { $usable = $false } }
            if (-not $usable) {
                $entry.Outcome = 'Blocked'
                $entry.Destinations = @($members | ForEach-Object {
                        $reference = ConvertTo-GlobalSyncDestinationReference $_
                        $reference | Add-Member -NotePropertyName Modified -NotePropertyValue $null
                        $reference | Add-Member -NotePropertyName Contributed -NotePropertyValue $false
                        $reference | Add-Member -NotePropertyName MatchesSource -NotePropertyValue $null
                        $reference | Add-Member -NotePropertyName MatchesProposedSource -NotePropertyValue $false
                        $reference
                    })
                continue
            }
            $contributors = [Collections.Generic.List[object]]::new()
            $independent = [Collections.Generic.List[object]]::new()
            foreach ($member in $members) {
                $relationship = Get-SyncContentRelationship -SourceHash $group.Hash `
                    -DestinationHash $member.Hash -Baseline $member.VirtualBaseline
                if ($relationship.DestinationMatchesBaseline -or $relationship.SourceMatchesDestination) { continue }
                if ($relationship.SourceMatchesBaseline) { $contributors.Add($member) }
                else { $independent.Add($member) }
            }
            $proposals = @($contributors | ForEach-Object { $_.Hash } | Sort-Object -Unique)
            # A destination that already holds the single proposed content agrees with the collected change,
            # even when its older baseline differs from the current source.
            $independentChanges = @($independent | Where-Object {
                    $proposals.Count -ne 1 -or $_.Hash -cne $proposals[0]
                })
            if ($independentChanges.Count -gt 0) {
                $entry.Outcome = 'Conflict'
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'SourceAndDestinationChanged' -Groups @($group) `
                    -Physicals $independentChanges `
                    -Message "Source '$($group.SourceRelativePath)' of provider '$($group.ProviderPackage)' changed independently since the baseline of the listed destinations, which also changed differently; neither side is overwritten."
            }
            if ($proposals.Count -gt 1) {
                $entry.Outcome = 'Conflict'
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'DivergentDestinationChanges' -Groups @($group) `
                    -Physicals $contributors.ToArray() `
                    -Message "Destinations changed source '$($group.SourceRelativePath)' of provider '$($group.ProviderPackage)' to $($proposals.Count) different contents; no change is selected."
            }
            elseif ($proposals.Count -eq 1 -and $entry.Outcome -ne 'Conflict') {
                $group.VirtualBytes = $contributors[0].Bytes
                $group.VirtualHash = $proposals[0]
                $entry.Outcome = 'Planned'
                $entry.SourceUpdateProposed = $true
                $entry.IdenticalContributions = $contributors.Count -gt 1
                $entry.ContributingProjects = @($contributors | ForEach-Object { $_.ProjectRoot } | Sort-Object -Unique)
            }
            $entry.Destinations = @($members | ForEach-Object {
                    $reference = ConvertTo-GlobalSyncDestinationReference $_
                    $relationship = Get-SyncContentRelationship -SourceHash $group.Hash `
                        -DestinationHash $_.Hash -Baseline $_.VirtualBaseline
                    $matchesProposedSource = $false
                    if ($entry.SourceUpdateProposed) {
                        $proposedRelationship = Get-SyncContentRelationship -SourceHash $group.VirtualHash `
                            -DestinationHash $_.Hash -Baseline $_.VirtualBaseline
                        $matchesProposedSource = $proposedRelationship.SourceMatchesDestination
                    }
                    $reference | Add-Member -NotePropertyName Modified `
                        -NotePropertyValue (-not $relationship.DestinationMatchesBaseline)
                    $reference | Add-Member -NotePropertyName Contributed `
                        -NotePropertyValue ($entry.SourceUpdateProposed -and $contributors.Contains($_))
                    $reference | Add-Member -NotePropertyName MatchesSource `
                        -NotePropertyValue $relationship.SourceMatchesDestination
                    $reference | Add-Member -NotePropertyName MatchesProposedSource `
                        -NotePropertyValue $matchesProposedSource
                    $reference
                })
        }
        foreach ($physical in $orderedPhysicals) {
            if ($physical.Linked -or $physical.SourceKeys.Count -lt 2 -or -not (& $testPhysicalUsable $physical)) { continue }
            $sourceGroups = @($physical.SourceKeys | ForEach-Object { $groups[$_] })
            if (@($sourceGroups | ForEach-Object { $_.VirtualHash } | Sort-Object -Unique).Count -gt 1) {
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'SharedProviderDivergence' -Groups $sourceGroups `
                    -Physicals @($physical) `
                    -Message "Destination '$($physical.Destination)' in project '$($physical.ProjectRoot)' is provided by several provider sources whose contents differ or would diverge after collection."
                foreach ($sourceGroup in $sourceGroups) {
                    $sourceEntry = $collectionEntries[$sourceGroup.Key]
                    $sourceEntry.Outcome = 'Conflict'
                    $sourceEntry.SourceUpdateProposed = $false
                    $sourceEntry.IdenticalContributions = $false
                    $sourceEntry.ContributingProjects = @()
                    foreach ($reference in $sourceEntry.Destinations) {
                        $reference.Contributed = $false
                        $reference.MatchesProposedSource = $false
                    }
                    $sourceGroup.VirtualBytes = $sourceGroup.Bytes
                    $sourceGroup.VirtualHash = $sourceGroup.Hash
                }
            }
        }
        foreach ($physical in $orderedPhysicals) {
            if ($physical.Linked -or -not (& $testPhysicalUsable $physical)) { continue }
            $sourceGroups = @($physical.SourceKeys | ForEach-Object { $groups[$_] })
            $final = @($sourceGroups | ForEach-Object { $_.VirtualHash } | Sort-Object -Unique)
            $original = @($sourceGroups | ForEach-Object { $_.Hash } | Sort-Object -Unique)
            if (($final.Count -eq 1 -and $physical.Hash -ceq $final[0]) -or
                ($original.Count -eq 1 -and $physical.Hash -ceq $original[0])) {
                $physical.VirtualBaseline = $physical.Hash
            }
        }
    }

    if ($discovery.Errors.Count -eq 0 -and ($Direction -eq 'ToDestinations' -or
            ($Direction -eq 'All' -and $conflicts.Count -eq 0))) {
        $distributionEvaluated = $true
        foreach ($physical in $orderedPhysicals) {
            if ($physical.Linked) { continue }
            $sourceGroups = @($physical.SourceKeys | ForEach-Object { $groups[$_] })
            $entry = ConvertTo-GlobalSyncDestinationReference $physical
            $entry | Add-Member -NotePropertyName Sources -NotePropertyValue @(
                $sourceGroups | ForEach-Object { ConvertTo-GlobalSyncSourceReference $_ }
            )
            $entry | Add-Member -NotePropertyName Outcome -NotePropertyValue 'Blocked'
            $entry | Add-Member -NotePropertyName UpdateProposed -NotePropertyValue $false
            $entry | Add-Member -NotePropertyName DestinationUpdated -NotePropertyValue $false
            $entry | Add-Member -NotePropertyName Message -NotePropertyValue $null
            $distribution.Add($entry)
            if (-not (& $testPhysicalUsable $physical)) { continue }
            $sourceHashes = @($sourceGroups | ForEach-Object { $_.VirtualHash } | Sort-Object -Unique)
            if ($sourceHashes.Count -eq 1) {
                $relationship = Get-SyncContentRelationship -SourceHash $sourceHashes[0] `
                    -DestinationHash $physical.Hash -Baseline $physical.VirtualBaseline
            }
            if ($sourceHashes.Count -gt 1) {
                $entry.Outcome = 'Conflict'
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'SharedProviderDivergence' -Groups $sourceGroups `
                    -Physicals @($physical) `
                    -Message "Destination '$($physical.Destination)' in project '$($physical.ProjectRoot)' is provided by several provider sources with different contents; none is selected."
            }
            elseif ($relationship.SourceMatchesDestination) {
                $entry.Outcome = 'AlreadyCurrent'
                $physical.VirtualBaseline = $physical.Hash
            }
            elseif ($relationship.DestinationMatchesBaseline) {
                $entry.Outcome = 'Planned'
                $entry.UpdateProposed = $true
                $physical.Write = $true
                $physical.NewBytes = $sourceGroups[0].VirtualBytes
                $physical.VirtualBaseline = $sourceHashes[0]
            }
            elseif ($relationship.SourceMatchesBaseline) {
                $entry.Outcome = 'LocallyModified'
                $entry.Message = 'The destination changed since its baseline while its source did not; the local change is preserved and nothing is distributed to it. Collect it with -Direction ToSource or All.'
            }
            else {
                $entry.Outcome = 'Conflict'
                Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'DestinationModified' -Groups $sourceGroups `
                    -Physicals @($physical) `
                    -Message "Destination '$($physical.Destination)' in project '$($physical.ProjectRoot)' changed since its baseline, and its source also changed; distributing the source would overwrite the local change, so the destination is preserved. Collect or resolve the change manually."
            }
        }
    }

    $sourceWrites = @($orderedGroups | Where-Object { $_.Valid -and $_.VirtualHash -cne $_.Hash })
    foreach ($group in $sourceWrites) {
        try { Assert-NoPendingSyncSourceJournal -Path $group.SourcePath }
        catch { Add-GlobalSyncConflict -Conflicts $conflicts -Kind 'PendingRecovery' -Message $_.Exception.Message -Groups @($group) }
    }
    $destinationWrites = @($orderedPhysicals | Where-Object { $_.Write })
    $baselineChanges = @($orderedPhysicals | Where-Object {
            $_.Valid -and -not $_.Linked -and ($_.Write -or $_.VirtualBaseline -cne $_.Baseline)
        })
    $receiptUpdates = [Collections.Generic.Dictionary[string, object]]::new($comparer)
    foreach ($physical in $baselineChanges) {
        foreach ($claim in $physical.Claims) {
            $path = $claim.Receipt.Path
            if (-not $receiptUpdates.ContainsKey($path)) {
                $receiptUpdates.Add($path, [pscustomobject]@{
                        Receipt     = $claim.Receipt
                        ProjectRoot = $physical.ProjectRoot
                        ReceiptRoot = $physical.ReceiptRoot
                        Entries     = [Collections.Generic.List[object]]::new()
                    })
            }
            $receiptUpdates[$path].Entries.Add([pscustomobject]@{
                    RelativePath = $claim.File.Destination
                    PlannedHash  = $physical.VirtualBaseline
                    ProjectPath  = $physical.Path
                })
        }
    }
    $changeCount = $sourceWrites.Count + $destinationWrites.Count + $receiptUpdates.Count
    $status = if ($conflicts.Count -gt 0) { 'Blocked' } elseif ($changeCount -eq 0) { 'NoChanges' } else { 'Planned' }
    if ($conflicts.Count -gt 0) {
        foreach ($entry in @($collection) + @($distribution)) {
            if ($entry.Outcome -eq 'Planned') { $entry.Outcome = 'NotExecuted' }
        }
    }
    $projects = @($discovery.Projects | ForEach-Object {
            [pscustomobject]@{
                ProjectRoot    = $_.Root
                Configurations = @($_.Receipts | ForEach-Object {
                        [pscustomobject]@{
                            Configuration  = $_.Configuration
                            SchemaVersion  = $_.SchemaVersion
                            InstallationId = $_.InstallationId
                            ReceiptPath    = $_.Path
                        }
                    })
            }
        })
    $newCounts = {
        param([int]$SourceUpdates, [int]$DestinationUpdates, [int]$BaselineUpdates, [int]$ReceiptUpdates)
        [pscustomobject]@{
            SourceUpdates      = $SourceUpdates
            DestinationUpdates = $DestinationUpdates
            BaselineUpdates    = $BaselineUpdates
            ReceiptUpdates     = $ReceiptUpdates
        }
    }
    $result = [pscustomobject]@{
        Direction             = $Direction
        ConfigurationRoot     = $configurationRootPath
        ProjectSearchPaths    = $discovery.SearchPaths.ToArray()
        Status                = $status
        Executed              = $false
        Discovery             = [pscustomobject]@{
            SearchPaths                      = $discovery.SearchPaths.ToArray()
            ExcludedPaths                    = $discovery.ExcludedPaths.ToArray()
            Complete                         = $discovery.Errors.Count -eq 0 -and $discovery.SkippedPaths.Count -eq 0
            Blocked                          = $discovery.Errors.Count -gt 0
            RepositoriesInspected            = $discovery.Worktrees.Count
            RepositoriesWithoutInstallations = @($discovery.RepositoriesWithoutInstallations | Sort-Object)
            SkippedPaths                     = @($discovery.SkippedPaths | Sort-Object Path)
        }
        Projects              = $projects
        CollectionEvaluated   = $collectionEvaluated
        Collection            = $collection.ToArray()
        DistributionEvaluated = $distributionEvaluated
        Distribution          = $distribution.ToArray()
        BaselineUpdates       = @($baselineChanges | ForEach-Object {
                $reference = ConvertTo-GlobalSyncDestinationReference $_
                $reference | Add-Member -NotePropertyName PreviousState -NotePropertyValue $_.Baseline
                $reference | Add-Member -NotePropertyName NewState -NotePropertyValue $_.VirtualBaseline
                $reference
            })
        Conflicts             = $conflicts.ToArray()
        NotSynchronized       = @($notSynchronized | Sort-Object ProjectRoot, Destination)
        Notes                 = $discovery.Notes.ToArray()
        Failure               = $null
        Summary               = [pscustomobject]@{
            Projects                    = $projects.Count
            Installations               = @($projects | ForEach-Object { $_.Configurations }).Count
            DestinationsAlreadyCurrent  = @($distribution | Where-Object Outcome -eq 'AlreadyCurrent').Count
            LocallyModifiedDestinations = @($distribution | Where-Object Outcome -eq 'LocallyModified').Count
            Conflicts                   = $conflicts.Count
            Planned                     = & $newCounts $sourceWrites.Count $destinationWrites.Count $baselineChanges.Count $receiptUpdates.Count
            Executed                    = & $newCounts 0 0 0 0
        }
    }
    return [pscustomobject]@{
        Result            = $result
        SourceWrites      = $sourceWrites
        DestinationWrites = $destinationWrites
        BaselineChanges   = $baselineChanges
        SourcesToVerify   = @($orderedGroups | Where-Object {
                $group = $_
                $_.Valid -and ($_.VirtualHash -cne $_.Hash -or @($baselineChanges | Where-Object {
                            $_.SourceKeys.Contains($group.Key)
                        }).Count -gt 0)
            })
        ReceiptUpdates    = @($receiptUpdates.Values | Sort-Object { $_.Receipt.Path })
    }
}

function Get-GlobalSyncProjectLabel {
    param($Result)

    $labels = @{}
    foreach ($project in $Result.Projects) {
        $path = $project.ProjectRoot
        $label = $path
        foreach ($root in $Result.Discovery.SearchPaths) {
            $relative = [IO.Path]::GetRelativePath($root, $path)
            if ($relative -eq '.') {
                $label = Split-Path -Leaf $path
                if (-not $label) { $label = $path }
                break
            }
            if (-not [IO.Path]::IsPathRooted($relative) -and $relative -notmatch '^\.\.(?:[\\/]|$)') {
                $label = $relative
                break
            }
        }
        $labels[$path] = $label
    }
    foreach ($collision in @($labels.GetEnumerator() | Group-Object Value | Where-Object Count -gt 1)) {
        foreach ($item in $collision.Group) { $labels[$item.Key] = $item.Key }
    }
    return $labels
}

function Write-ConfigurationGlobalSyncBody {
    param([Parameter(Mandatory)]$Result, [switch]$WhatIfMode)

    $write = { param([string]$Message) Write-Information -MessageData $Message -InformationAction Continue }
    $describe = { param($Reference) "project '$($Reference.ProjectRoot)': $($Reference.Destination) [$($Reference.Configurations -join ', ')]" }
    $labels = Get-GlobalSyncProjectLabel -Result $Result
    $projectRows = {
        param($Entries)
        foreach ($project in @($Entries | Group-Object ProjectRoot | Sort-Object Name)) {
            @{ Text = $labels[$project.Name]; Children = @($project.Group.Destination | Sort-Object -Unique) }
        }
    }

    Write-ConfigurationSyncHeading -Heading 'Global configuration synchronization' -Direction $Result.Direction
    $metadata = @(
        @{ Label = 'Configuration root'; Value = $Result.ConfigurationRoot }
        @{ Label = 'Status'; Value = $Result.Status }
    )
    if ($WhatIfMode) { $metadata += @{ Label = 'Execution mode'; Value = 'WhatIf' } }
    Write-ConfigurationTreeRow -Rows $metadata -ForceInformation

    $discovery = $Result.Discovery
    $scope = if ($discovery.Blocked) { 'blocked by discovery conflicts' }
    elseif ($discovery.Complete) { 'complete' }
    else { "limited; $($discovery.SkippedPaths.Count) directory path(s) were not traversed" }
    & $write "Discovery: $scope"
    Write-ConfigurationTreeRow -ForceInformation -Rows @(
        @($discovery.SearchPaths | ForEach-Object { @{ Label = 'Search path'; Value = $_ } })
        @{ Label = 'Configured worktrees'; Value = "$($labels.Count)/$($discovery.RepositoriesInspected)" }
    )
    Write-Verbose "Git worktrees inspected (including linked worktrees): $($discovery.RepositoriesInspected)"
    Write-Verbose "Configuration installations found: $($Result.Summary.Installations)"
    foreach ($skipped in $discovery.SkippedPaths) {
        Write-Verbose "Not traversed [$($skipped.Reason)]: $($skipped.Path)"
    }
    foreach ($repository in $discovery.RepositoriesWithoutInstallations) { Write-Verbose "No installations: $repository" }
    foreach ($project in $Result.Projects) {
        foreach ($configuration in $project.Configurations) {
            Write-Verbose "$($project.ProjectRoot): $($configuration.Configuration) (receipt v$($configuration.SchemaVersion))"
        }
    }
    foreach ($note in $Result.Notes) { Write-Verbose "Note: $note" }

    $planned = $Result.Status -eq 'Planned'
    $suffix = if ($planned) { ' (proposed)' } elseif (-not $Result.Executed) { ' (not executed)' } else { '' }
    $sourceUpdates = @($Result.Collection | Where-Object SourceUpdateProposed)
    if ($sourceUpdates.Count) {
        & $write "Source updates${suffix}:"
        Write-ConfigurationTreeRow -ForceInformation -Rows @($sourceUpdates | Sort-Object SourcePath | ForEach-Object {
                @{ Text = [IO.Path]::GetRelativePath($Result.ConfigurationRoot, $_.SourcePath) }
            })
    }
    if ($Result.CollectionEvaluated) {
        Write-Verbose "Source files unchanged: $(@($Result.Collection | Where-Object Outcome -eq 'AlreadyCurrent').Count)"
        foreach ($entry in $Result.Collection) {
            Write-Verbose "[$($entry.Outcome)] Source: $($entry.SourcePath)"
            foreach ($destination in $entry.Destinations) {
                $state = if ($destination.Contributed) { 'Contributed' }
                elseif ($null -eq $destination.Modified) { 'Not evaluated' }
                elseif ($destination.Modified) { 'Modified' }
                else { 'Unchanged' }
                Write-Verbose "  ${state}: $(& $describe $destination) ($($destination.DestinationPath)); matches source: $($destination.MatchesSource)"
            }
            if ($entry.IdenticalContributions) {
                Write-Verbose "Identical change contributed by $(@($entry.Destinations | Where-Object Contributed).Count) destination files in $($entry.ContributingProjects.Count) Git worktree(s)."
            }
        }
    }
    $destinationUpdates = @($Result.Distribution | Where-Object UpdateProposed)
    if ($destinationUpdates.Count) {
        & $write "Destination updates${suffix}:"
        Write-ConfigurationTreeRow -Rows @(& $projectRows $destinationUpdates) -ForceInformation
    }
    if ($Result.DistributionEvaluated) {
        Write-Verbose "Destination files already up to date: $($Result.Summary.DestinationsAlreadyCurrent)"
        Write-Verbose "Locally modified files preserved: $($Result.Summary.LocallyModifiedDestinations)"
        foreach ($entry in $Result.Distribution) {
            $sources = @($entry.Sources | ForEach-Object { $_.SourcePath }) -join ', '
            Write-Verbose "[$($entry.Outcome)] $sources -> $(& $describe $entry) ($($entry.DestinationPath))"
            if ($entry.Message) { Write-Verbose "  $($entry.Message)" }
        }
    }
    elseif ($Result.Direction -eq 'All' -and $Result.CollectionEvaluated) {
        & $write 'Destination updates: not evaluated because source collection is blocked by conflicts.'
    }

    $localChanges = @($Result.Distribution | Where-Object Outcome -eq 'LocallyModified')
    if ($localChanges.Count) {
        & $write 'Local changes preserved:'
        Write-ConfigurationTreeRow -Rows @(& $projectRows $localChanges) -ForceInformation
        if ($Result.Direction -eq 'ToDestinations' -and $Result.Status -ne 'Blocked') {
            & $write 'Use -Direction ToSource or All to collect these changes.'
        }
    }

    $missing = @($Result.NotSynchronized | Where-Object Reason -eq 'NotInstalled')
    if ($missing.Count) {
        & $write 'Configuration updates required:'
        $rows = foreach ($destination in @($missing | Group-Object Destination | Sort-Object Name)) {
            $references = foreach ($entry in $destination.Group) {
                foreach ($configuration in $entry.Configurations) {
                    "$($labels[$entry.ProjectRoot]) [$configuration]"
                }
            }
            @{ Text = $destination.Name; Children = @($references | Sort-Object -Unique) }
        }
        Write-ConfigurationTreeRow -Rows $rows -ForceInformation
        & $write 'Run Install-DEConfiguration for the affected configurations.'
    }
    $other = @($Result.NotSynchronized | Where-Object Reason -notin 'NotInstalled', 'SymbolicLink')
    if ($other.Count) {
        & $write 'Not synchronized:'
        Write-ConfigurationTreeRow -ForceInformation -Rows @($other | ForEach-Object {
                @{ Text = "[$($_.Reason)] $(& $describe $_) - $($_.Message)" }
            })
    }
    foreach ($entry in $Result.NotSynchronized) {
        Write-Verbose "Not synchronized [$($entry.Reason)]: $(& $describe $entry) - $($entry.Message)"
    }
    foreach ($baseline in $Result.BaselineUpdates) {
        Write-Verbose "Baseline update: $(& $describe $baseline) ($($baseline.PreviousState) -> $($baseline.NewState))"
    }
    if ($Result.Conflicts.Count -gt 0) {
        & $write 'Conflicts:'
        for ($index = 0; $index -lt $Result.Conflicts.Count; $index++) {
            $conflict = $Result.Conflicts[$index]
            $branch = if ($index -eq $Result.Conflicts.Count - 1) { '└─' } else { '├─' }
            & $write "  $branch [$($conflict.Kind)] $($conflict.Message)"
            foreach ($source in $conflict.Sources) {
                & $write "    Source: $($source.ProviderPackage): $($source.SourceRelativePath) ($($source.SourcePath))"
            }
            foreach ($destination in $conflict.Destinations) {
                & $write "    Destination: $(& $describe $destination) ($($destination.DestinationPath))"
            }
        }
    }
}

function Write-ConfigurationGlobalSyncReport {
    param([Parameter(Mandatory)]$Result, [switch]$WhatIfMode, [switch]$OutcomeOnly)

    $write = { param([string]$Message) Write-Information -MessageData $Message -InformationAction Continue }
    if ($OutcomeOnly) { & $write "Status: $($Result.Status)" }
    else { Write-ConfigurationGlobalSyncBody -Result $Result -WhatIfMode:$WhatIfMode }
    if ($null -ne $Result.Failure) {
        & $write "Failure: $($Result.Failure.Message)"
        $rollback = if ($Result.Failure.RollbackSucceeded) { 'all modified participants were restored' } else { 'INCOMPLETE' }
        $failureEntryCount = 1 + $Result.Failure.Journal.Count + $Result.Failure.Recovery.Count
        $failureIndex = 0
        $branch = if ($failureIndex -eq $failureEntryCount - 1) { '└─' } else { '├─' }
        & $write "  $branch Rollback: $rollback"
        $failureIndex++
        foreach ($record in $Result.Failure.Journal) {
            $branch = if ($failureIndex -eq $failureEntryCount - 1) { '└─' } else { '├─' }
            & $write "  $branch [$($record.RollbackStatus)] $($record.Path)"
            if ($record.RollbackError) { & $write "    $($record.RollbackError)" }
            $failureIndex++
        }
        foreach ($instruction in $Result.Failure.Recovery) {
            $branch = if ($failureIndex -eq $failureEntryCount - 1) { '└─' } else { '├─' }
            & $write "  $branch Recovery: $instruction"
            $failureIndex++
        }
    }
    Write-Verbose "Receipt baseline updates: $($Result.Summary.Planned.BaselineUpdates) proposed, $($Result.Summary.Executed.BaselineUpdates) executed"
    Write-Verbose "Receipt files to update: $($Result.Summary.Planned.ReceiptUpdates) proposed, $($Result.Summary.Executed.ReceiptUpdates) executed"
    $planned = $Result.Status -eq 'Planned'
    $counts = if ($planned) { $Result.Summary.Planned } else { $Result.Summary.Executed }
    Write-SyncSummary -SourceUpdates $counts.SourceUpdates -DestinationUpdates $counts.DestinationUpdates `
        -Conflicts $Result.Summary.Conflicts -Planned:$planned
}

function Invoke-ConfigurationGlobalSync {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [string]$ConfigurationRoot,
        [Parameter(Mandatory)][string[]]$ProjectSearchPath,
        [ValidateSet('ToSource', 'ToDestinations', 'All')][string]$Direction = 'ToSource',
        [string[]]$ExcludePath = @(),
        [switch]$PassThru
    )

    $ErrorActionPreference = 'Stop'
    $parameters = @{ ProjectSearchPath = $ProjectSearchPath; Direction = $Direction; ExcludePath = $ExcludePath }
    if ($PSBoundParameters.ContainsKey('ConfigurationRoot')) { $parameters.ConfigurationRoot = $ConfigurationRoot }
    $plan = Get-ConfigurationGlobalSyncPlan @parameters
    $result = $plan.Result
    $blocked = $result.Conflicts.Count -gt 0
    $hasChanges = $plan.SourceWrites.Count + $plan.DestinationWrites.Count + $plan.ReceiptUpdates.Count -gt 0
    if ($blocked) {
        Write-ConfigurationGlobalSyncReport -Result $result -WhatIfMode:$WhatIfPreference
        # Blocked plans fail the same way with or without -WhatIf so scripts can detect them.
        $exception = [InvalidOperationException]::new(
            "Global synchronization is blocked by $($result.Conflicts.Count) conflict(s); no files or receipts were changed."
        )
        $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new(
                $exception, 'GlobalSynchronizationBlocked', [Management.Automation.ErrorCategory]::InvalidOperation, $result
            ))
    }
    if (-not $hasChanges) {
        Write-ConfigurationGlobalSyncReport -Result $result -WhatIfMode:$WhatIfPreference
        if ($PassThru) { $result }
        return
    }
    $confirmationPreview = Test-SyncConfirmationPreview -Preference $ConfirmPreference -WhatIfMode $WhatIfPreference
    if ($confirmationPreview) { Write-ConfigurationGlobalSyncReport -Result $result }
    if ($WhatIfPreference -or
        -not $PSCmdlet.ShouldProcess($result.ConfigurationRoot,
            "Synchronize $($result.Summary.Installations) configuration installation(s) ($Direction)")) {
        if ($confirmationPreview) {
            Write-Information -MessageData 'Status: Not executed' -InformationAction Continue
        }
        else { Write-ConfigurationGlobalSyncReport -Result $result -WhatIfMode:$WhatIfPreference }
        if ($PassThru) { $result }
        return
    }

    $journal = [Collections.Generic.List[object]]::new()
    try {
        foreach ($update in $plan.ReceiptUpdates) {
            Assert-SyncRegularFile -Path $update.Receipt.Path -Bytes $update.Receipt.OriginalBytes `
                -Identity $update.Receipt.ObjectIdentity -Description 'Configuration receipt'
        }
        foreach ($physical in $plan.BaselineChanges) {
            Assert-SyncRegularFile -Path $physical.Path -Bytes $physical.Bytes -Identity $physical.Identity `
                -Description 'Managed project file'
        }
        foreach ($group in $plan.SourcesToVerify) {
            Assert-SyncRegularFile -Path $group.SourcePath -Bytes $group.Bytes -Identity $group.Identity `
                -Description 'Configuration source'
        }

        foreach ($group in $plan.SourceWrites) {
            $replacement = Invoke-SyncReplacement -Path $group.SourcePath -Root $group.ProviderRoot `
                -OriginalBytes $group.Bytes -OriginalIdentity $group.Identity `
                -ReplacementBytes $group.VirtualBytes -Journal $journal
            $group.InstalledIdentity = $replacement.InstalledIdentity
        }
        foreach ($physical in $plan.DestinationWrites) {
            $replacement = Invoke-SyncReplacement -Path $physical.Path -Root $physical.ProjectRoot `
                -OriginalBytes $physical.Bytes -OriginalIdentity $physical.Identity `
                -ReplacementBytes $physical.NewBytes -Journal $journal
            $physical.InstalledIdentity = $replacement.InstalledIdentity
        }
        $assertConverged = {
            foreach ($group in $plan.SourcesToVerify) {
                $identity = if ($null -ne $group.InstalledIdentity) { $group.InstalledIdentity } else { $group.Identity }
                Assert-SyncRegularFile -Path $group.SourcePath -Bytes $group.VirtualBytes -Identity $identity `
                    -Description 'Synchronized configuration source'
            }
            foreach ($physical in $plan.BaselineChanges) {
                $bytes = if ($physical.Write) { $physical.NewBytes } else { $physical.Bytes }
                $identity = if ($physical.Write) { $physical.InstalledIdentity } else { $physical.Identity }
                Assert-SyncRegularFile -Path $physical.Path -Bytes $bytes -Identity $identity `
                    -Description 'Synchronized project file'
            }
        }
        & $assertConverged

        foreach ($update in $plan.ReceiptUpdates) {
            $receiptBytes = Get-UpdatedSyncReceiptContent -Plan ([pscustomobject]@{ Receipt = $update.Receipt }) `
                -ChangedEntries $update.Entries
            Invoke-SyncReplacement -Path $update.Receipt.Path -Root $update.ReceiptRoot `
                -OriginalBytes $update.Receipt.OriginalBytes -OriginalIdentity $update.Receipt.ObjectIdentity `
                -ReplacementBytes $receiptBytes -Journal $journal | Out-Null
            $written = Read-ConfigurationReceipt -Path $update.Receipt.Path -Configuration $update.Receipt.Configuration
            if ($null -eq $written -or $written.SchemaVersion -ne 4 -or
                $written.InstallationId -cne $update.Receipt.InstallationId -or
                $written.ConfigurationRoot.Identity -cne $update.Receipt.ConfigurationRoot.Identity) {
                throw "Synchronized receipt verification failed: $($update.Receipt.Path)"
            }
            foreach ($entry in $update.Entries) {
                $recorded = @($written.Files | Where-Object {
                        [string]::Equals($_.Destination, $entry.RelativePath, [StringComparison]::OrdinalIgnoreCase)
                    })
                if ($recorded.Count -ne 1 -or $recorded[0].State -cne $entry.PlannedHash -or
                    $recorded[0].Identity -cne (Get-ReceiptObjectIdentity -Path $entry.ProjectPath)) {
                    throw "Synchronized receipt baseline verification failed: $($entry.RelativePath) in $($update.Receipt.Path)"
                }
            }
        }
        & $assertConverged
        Invoke-SyncCheckpoint -Phase 'BeforeGlobalCommit' -Path $result.ConfigurationRoot
    }
    catch {
        $failure = $_
        $rollbackErrors = [Collections.Generic.List[string]]::new()
        $records = [Collections.Generic.List[object]]::new()
        for ($index = $journal.Count - 1; $index -ge 0; $index--) {
            $record = $journal[$index]
            $report = [pscustomobject]@{
                Path           = $record.Path
                BackupPath     = $record.BackupPath
                StagePath      = $record.StagePath
                RollbackStatus = 'Unchanged'
                RollbackError  = $null
                BackupPresent  = $false
                StagePresent   = $false
            }
            try {
                if ($null -ne (Get-ExistingItem $record.BackupPath)) { $report.RollbackStatus = 'Restored' }
                Undo-SyncReplacement $record
            }
            catch {
                $report.RollbackStatus = 'Failed'
                $report.RollbackError = $_.Exception.Message
                $rollbackErrors.Add("$($record.Path): $($_.Exception.Message)")
            }
            try {
                $report.BackupPresent = $null -ne (Get-ExistingItem $record.BackupPath)
                $report.StagePresent = $null -ne (Get-ExistingItem $record.StagePath)
            }
            catch { $report.RollbackError = "$($report.RollbackError) Leftover state could not be inspected: $($_.Exception.Message)".Trim() }
            $records.Insert(0, $report)
        }
        $recovery = @($records | Where-Object RollbackStatus -eq 'Failed' | ForEach-Object {
                if ($_.BackupPresent) {
                    "The original content of '$($_.Path)' is preserved at '$($_.BackupPath)'. Inspect '$($_.Path)', then restore the backup manually."
                }
                else {
                    "Inspect '$($_.Path)' manually; no synchronization backup remains at '$($_.BackupPath)'."
                }
            })
        $recovery += @($records | Where-Object StagePresent | ForEach-Object {
                "Remove the leftover staging file '$($_.StagePath)' after inspection."
            })
        foreach ($entry in @($result.Collection) + @($result.Distribution)) {
            if ($entry.Outcome -eq 'Planned') { $entry.Outcome = 'NotExecuted' }
        }
        $result.Status = if ($rollbackErrors.Count -gt 0) { 'RollbackFailed' } else { 'RolledBack' }
        $result.Failure = [pscustomobject]@{
            Message           = $failure.Exception.Message
            Error             = $failure
            RollbackSucceeded = $rollbackErrors.Count -eq 0
            RollbackErrors    = $rollbackErrors.ToArray()
            AffectedPaths     = @($records | ForEach-Object { $_.Path })
            Journal           = $records.ToArray()
            Recovery          = $recovery
        }
        Write-ConfigurationGlobalSyncReport -Result $result -OutcomeOnly:$confirmationPreview
        $message = if ($rollbackErrors.Count -gt 0) {
            "Global synchronization failed: $($failure.Exception.Message) Rollback failed: $($rollbackErrors -join '; ') Inspect the Failure.Recovery entries of the error's target object before retrying."
        }
        else {
            "Global synchronization failed and all participants were rolled back: $($failure.Exception.Message)"
        }
        $errorId = if ($rollbackErrors.Count -gt 0) { 'GlobalSynchronizationRollbackFailed' } else { 'GlobalSynchronizationFailed' }
        $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new(
                [InvalidOperationException]::new($message, $failure.Exception), $errorId,
                [Management.Automation.ErrorCategory]::WriteError, $result
            ))
    }

    foreach ($record in $journal) {
        try {
            Assert-SyncRegularFile -Path $record.BackupPath -Bytes $record.OriginalBytes `
                -Identity $record.BackupIdentity -Description 'Committed synchronization backup'
            [IO.File]::Delete($record.BackupPath)
        }
        catch {
            $warning = "Synchronization committed, but backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Inspect and remove it manually after verification."
            $result.Notes = @($result.Notes) + $warning
            Write-Warning $warning -WarningAction Continue
        }
    }
    foreach ($entry in $result.Collection) {
        if ($entry.Outcome -eq 'Planned') {
            $entry.Outcome = 'Updated'
            $entry.SourceUpdated = $true
        }
    }
    foreach ($entry in $result.Distribution) {
        if ($entry.Outcome -eq 'Planned') {
            $entry.Outcome = 'Updated'
            $entry.DestinationUpdated = $true
        }
    }
    $planned = $result.Summary.Planned
    $result.Summary.Executed = [pscustomobject]@{
        SourceUpdates      = $planned.SourceUpdates
        DestinationUpdates = $planned.DestinationUpdates
        BaselineUpdates    = $planned.BaselineUpdates
        ReceiptUpdates     = $planned.ReceiptUpdates
    }
    $result.Status = 'Completed'
    $result.Executed = $true
    Write-ConfigurationGlobalSyncReport -Result $result -OutcomeOnly:$confirmationPreview
    if ($PassThru) { $result }
}

Export-ModuleMember -Function Get-ConfigurationSyncPlan, Invoke-ConfigurationSync, Get-ConfigurationGlobalSyncPlan, Invoke-ConfigurationGlobalSync
