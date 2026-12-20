#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')

function Get-PlanProvenanceSourcePath {
    param(
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)]$Provenance,
        [Parameter(Mandatory)][Collections.Generic.Dictionary[string, object]]$PackageCache
    )

    $packageName = $Provenance.ProviderPackage
    if ([string]::IsNullOrWhiteSpace($packageName) -or
        [string]::IsNullOrWhiteSpace($Provenance.SourceRelativePath)) {
        throw 'An existing shared receipt has no provider provenance and cannot be safely shared.'
    }
    if (-not $PackageCache.ContainsKey($packageName)) {
        $packageClosure = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot `
            -Configuration $packageName -RequireExecutable
        $provider = @($packageClosure.ResolvedPackages | Where-Object {
            [string]::Equals($_.Name, $packageName, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($provider.Count -ne 1) {
            throw "Provider package '$packageName' could not be resolved uniquely."
        }
        $PackageCache.Add($packageName, $provider[0])
    }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $sourceMatches = @($PackageCache[$packageName].Files | Where-Object {
        [string]::Equals($_.SourceRelativePath, $Provenance.SourceRelativePath, $comparison)
    })
    if ($sourceMatches.Count -ne 1) {
        throw "Provider '$packageName' no longer declares source '$($Provenance.SourceRelativePath)'."
    }
    return $sourceMatches[0].SourcePath
}

function New-ConfigurationPlan {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory plan and reads current state; filesystem mutations and ShouldProcess belong to Install-DEConfiguration.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration,
        [switch]$Force
    )

    $ErrorActionPreference = 'Stop'
    $manifest = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot -Configuration $Configuration -RequireExecutable
    if ($manifest.Scope -ne 'project') {
        throw "Configuration '$($manifest.Name)' is user-scoped and must be installed without ProjectPath."
    }
    $userScopePackages = @($manifest.ResolvedPackages | Where-Object Scope -eq 'user')
    $manifest.Files = @($manifest.Files | Where-Object ProviderScope -eq 'project')
    if (-not $IsWindows) {
        throw 'Configuration receipts require reliable filesystem object identities, currently supported only on Windows.'
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root -ForExecution)
    foreach ($catalogReceipt in $catalog) {
        $catalogReceipt | Add-Member -NotePropertyName ObjectIdentity `
            -NotePropertyValue (Get-ReceiptObjectIdentity -Path $catalogReceipt.Path)
    }
    $receipt = @($catalog | Where-Object { $_.Configuration -ieq $manifest.Name })
    if ($receipt.Count -gt 1) { throw "Ambiguous receipts for configuration '$($manifest.Name)'." }
    $receipt = if ($receipt.Count -eq 1) { $receipt[0] } else { $null }
    if ($null -ne $receipt) {
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root
    }
    $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration $manifest.Name
    $receiptRoot = [IO.Path]::GetFullPath((Get-GitPath $root '--absolute-git-dir'))
    $receiptDirectories = if ($null -eq $receipt) {
        @(Get-MissingDirectory (Split-Path -Parent $receiptPath))
    } else { @() }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $comparer = if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $directories = [Collections.Generic.HashSet[string]]::new($comparer)
    $entries = [Collections.Generic.List[object]]::new()
    $resolvedFiles = [Collections.Generic.Dictionary[string, object]]::new($comparer)
    $resolvedDestinations = [Collections.Generic.List[string]]::new()
    foreach ($file in $manifest.Files) {
        $sourceBytes = [IO.File]::ReadAllBytes($file.SourcePath)
        $provenance = [pscustomobject]@{
            ProviderPackage = $file.ProviderPackage
            SourceRelativePath = $file.SourceRelativePath
            DependencyChains = @($file.DependencyChains)
        }
        if ($resolvedFiles.ContainsKey($file.Destination)) {
            $existing = $resolvedFiles[$file.Destination]
            $providerNames = @($existing.Provenance.ProviderPackage) + $file.ProviderPackage |
                Sort-Object -Unique
            if ($existing.File.InstallMode -cne $file.InstallMode) {
                throw "Dependency destination conflict at '$($file.Destination)' between provider packages '$($providerNames -join ', ')': deployment methods differ."
            }
            if (-not (Test-BytesEqual $existing.SourceBytes $sourceBytes)) {
                throw "Dependency destination conflict at '$($file.Destination)' between provider packages '$($providerNames -join ', ')': source contents differ."
            }
            if ($file.InstallMode -eq 'SymbolicLink' -and
                -not [string]::Equals($existing.File.SourcePath, $file.SourcePath, $comparison)) {
                throw "Dependency destination conflict at '$($file.Destination)' between provider packages '$($providerNames -join ', ')': symbolic-link sources differ."
            }
            $existing.Provenance.Add($provenance)
        }
        else {
            $resolvedFiles.Add($file.Destination, [pscustomobject]@{
                File = $file
                SourceBytes = $sourceBytes
                Provenance = [Collections.Generic.List[object]]::new()
            })
            $resolvedDestinations.Add($file.Destination)
            $resolvedFiles[$file.Destination].Provenance.Add($provenance)
        }
    }
    $separator = [IO.Path]::DirectorySeparatorChar
    for ($index = 0; $index -lt $resolvedDestinations.Count; $index++) {
        for ($otherIndex = 0; $otherIndex -lt $resolvedDestinations.Count; $otherIndex++) {
            if ($index -eq $otherIndex) { continue }
            $candidatePath = $resolvedDestinations[$index]
            $otherPath = $resolvedDestinations[$otherIndex]
            if ($candidatePath.StartsWith("$otherPath$separator", $comparison)) {
                throw "Dependency destination conflict: '$candidatePath' is nested under file destination '$otherPath'."
            }
        }
    }
    $providerCache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $sharedClaims = [Collections.Generic.List[object]]::new()

    foreach ($resolvedDestination in $resolvedDestinations) {
        $resolved = $resolvedFiles[$resolvedDestination]
        $file = $resolved.File
        $destination = [IO.Path]::GetFullPath((Join-Path $root $file.Destination))
        if (-not (Test-PathIsWithinDirectory $root $destination)) {
            throw "Destination must be inside the target repository: $($file.Destination)"
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $destination
        $gitPath = $file.Destination.Replace([IO.Path]::DirectorySeparatorChar, '/')
        $tracked = @(& git -C $root --literal-pathspecs ls-files --cached -- $gitPath 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "Git could not inspect '$gitPath': $tracked" }
        if ($tracked.Count -gt 0) { throw "Destination is tracked by Git: $gitPath" }

        $sourceBytes = $resolved.SourceBytes
        $item = Get-ExistingItem $destination
        $owned = $null -ne $receipt -and @($receipt.Files | Where-Object {
            [string]::Equals($_.Destination, $file.Destination, [StringComparison]::OrdinalIgnoreCase)
        }).Count -gt 0
        $existingClaims = [Collections.Generic.List[object]]::new()
        foreach ($candidateReceipt in $catalog) {
            if ([string]::Equals($candidateReceipt.Configuration, $manifest.Name,
                    [StringComparison]::OrdinalIgnoreCase)) { continue }
            foreach ($candidateFile in $candidateReceipt.Files) {
                if ([string]::Equals($candidateFile.Destination, $file.Destination, $comparison)) {
                    Assert-ConfigurationReceiptState -Receipt $candidateReceipt -ProjectRoot $root
                    if ($candidateFile.Type -cne $file.InstallMode) {
                        $incomingProviders = @($resolved.Provenance.ProviderPackage | Sort-Object -Unique) -join ', '
                        $existingProviders = @($candidateFile.Provenance.ProviderPackage |
                            Where-Object { $_ } | Sort-Object -Unique) -join ', '
                        if (-not $existingProviders) { $existingProviders = 'unknown provider' }
                        throw "Dependency destination conflict at '$($file.Destination)': configuration '$($candidateReceipt.Configuration)' (provider '$existingProviders') owns a different deployment method than incoming provider '$incomingProviders'."
                    }
                    $candidateProvenance = @($candidateFile.Provenance | Where-Object {
                        -not [string]::IsNullOrWhiteSpace($_.ProviderPackage) -and
                        -not [string]::IsNullOrWhiteSpace($_.SourceRelativePath)
                    })
                    if ($candidateProvenance.Count -eq 0) {
                        throw "Destination '$($file.Destination)' is owned by configuration '$($candidateReceipt.Configuration)' without verifiable provider provenance; reinstall it before sharing."
                    }
                    foreach ($provider in $candidateProvenance) {
                        $providerPath = Get-PlanProvenanceSourcePath -ConfigurationRoot $ConfigurationRoot `
                            -Provenance $provider -PackageCache $providerCache
                        if ($file.InstallMode -eq 'Copy') {
                            if (-not (Test-BytesEqual $sourceBytes ([IO.File]::ReadAllBytes($providerPath)))) {
                                throw "Receipt ownership conflict at '$($file.Destination)': configuration '$($candidateReceipt.Configuration)' (provider '$($provider.ProviderPackage)') has different content from incoming provider '$($file.ProviderPackage)'."
                            }
                        }
                        elseif (-not [string]::Equals($providerPath, $file.SourcePath, $comparison)) {
                            throw "Receipt ownership conflict at '$($file.Destination)': configuration '$($candidateReceipt.Configuration)' (provider '$($provider.ProviderPackage)') links to a different source than incoming provider '$($file.ProviderPackage)'."
                        }
                    }
                    $existingClaims.Add([pscustomobject]@{
                        Receipt = $candidateReceipt
                        File = $candidateFile
                        Provenance = $candidateProvenance
                    })
                }
            }
        }
        foreach ($claim in $existingClaims) { $sharedClaims.Add($claim) }
        $original = $null
        $adoptionIdentity = $null
        $action = if ($file.InstallMode -eq 'Copy') { 'CreateCopy' } else { 'CreateSymbolicLink' }
        if ($null -ne $item) {
            if ($file.InstallMode -eq 'Copy') {
                if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw "Copy destination is not a regular file: $destination"
                }
                $original = [IO.File]::ReadAllBytes($destination)
                if (Test-BytesEqual $sourceBytes $original) {
                    if ($Force -and -not $owned) {
                        $action = 'AdoptCopy'
                        $adoptionIdentity = Get-ReceiptObjectIdentity -Path $destination
                    }
                    else { $action = 'Unchanged' }
                }
                elseif ($Force -or $owned -or $existingClaims.Count -gt 0) {
                    $action = 'ReplaceCopy'
                }
                else {
                    throw "Destination contains a different file; use -Force to authorize replacement: $destination"
                }
            }
            elseif ($item.LinkType -eq 'SymbolicLink') {
                $target = [string]$item.Target
                if (-not [IO.Path]::IsPathRooted($target)) {
                    $target = Join-Path (Split-Path -Parent $destination) $target
                }
                $target = [IO.Path]::GetFullPath($target)
                if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
                    throw "The symbolic link exists but its target is unavailable: $destination"
                }
                if (-not [string]::Equals($target, $file.SourcePath, $comparison)) {
                    throw "Destination is a symbolic link to a different file: $destination"
                }
                $action = 'Unchanged'
            }
            elseif (-not $item.PSIsContainer -and
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and ($Force -or $owned)) {
                $original = [IO.File]::ReadAllBytes($destination)
                $action = 'ReplaceWithSymbolicLink'
            }
            else {
                throw "Symbolic-link destination already exists and cannot be replaced: $destination"
            }
        }
        foreach ($directory in @(Get-MissingDirectory (Split-Path -Parent $destination))) {
            $null = $directories.Add($directory)
        }
        $entries.Add([pscustomobject]@{
                SourcePath = $file.SourcePath
                SourceRelativePath = $file.SourceRelativePath
                ProviderPackage = $file.ProviderPackage
                DependencyChains = @($file.DependencyChains)
                Provenance = $resolved.Provenance.ToArray()
                SharedClaims = $existingClaims.ToArray()
                DestinationPath = $destination
                RelativePath = $file.Destination
                InstallMode = $file.InstallMode
                Action = $action
                SourceBytes = $sourceBytes
                OriginalBytes = $original
                ExcludeFromGit = $file.ExcludeFromGit
                ReceiptOwned = $owned
                AdoptionIdentity = $adoptionIdentity
            })
    }

    $sharedUpdates = [Collections.Generic.Dictionary[string, object]]::new($comparer)
    foreach ($entry in $entries) {
        foreach ($claim in $entry.SharedClaims) {
            if ($entry.Action -ne 'ReplaceCopy') { continue }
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
    $ownershipPaths = @($manifest.Files | ForEach-Object { $_.Destination })
    if ($null -ne $receipt) { $ownershipPaths += @($receipt.Files | ForEach-Object { $_.Destination }) }
    $plannedDirectories = @($directories | ForEach-Object {
            [IO.Path]::GetRelativePath($root, $_)
    })
    Assert-ReceiptOwnershipAvailable -Catalog $catalog -Destinations $ownershipPaths `
            -Directories $plannedDirectories -Configuration $manifest.Name -AllowSharedFiles

    foreach ($entry in $entries) {
        foreach ($source in $entries.SourcePath) {
            if ([string]::Equals($entry.DestinationPath, $source, $comparison) -and
                $entry.Action -notin @('Unchanged', 'AdoptCopy')) {
                throw "A planned destination is also a configuration source: $($entry.DestinationPath)"
            }
        }
    }

    $dependencyReleases = [Collections.Generic.List[object]]::new()
    if ($null -ne $receipt) {
        $plannedDestinations = [Collections.Generic.HashSet[string]]::new($comparer)
        foreach ($entry in $entries) { $null = $plannedDestinations.Add($entry.RelativePath) }
        foreach ($oldFile in $receipt.Files) {
            if ($plannedDestinations.Contains($oldFile.Destination)) { continue }
            $isDependencyClaim = $false
            foreach ($provenance in $oldFile.Provenance) {
                foreach ($chain in $provenance.DependencyChains) {
                    if (@($chain).Count -gt 1) { $isDependencyClaim = $true }
                }
            }
            if (-not $isDependencyClaim) { continue }

            $otherClaims = [Collections.Generic.List[object]]::new()
            foreach ($candidateReceipt in $catalog) {
                if ([string]::Equals($candidateReceipt.Configuration, $receipt.Configuration,
                        [StringComparison]::OrdinalIgnoreCase)) { continue }
                $matchingClaims = @($candidateReceipt.Files | Where-Object {
                    [string]::Equals($_.Destination, $oldFile.Destination, $comparison)
                })
                if ($matchingClaims.Count -eq 0) { continue }
                Assert-ConfigurationReceiptState -Receipt $candidateReceipt -ProjectRoot $root
                foreach ($matchingClaim in $matchingClaims) {
                    $otherClaims.Add([pscustomobject]@{
                        Configuration = $candidateReceipt.Configuration
                        File = $matchingClaim
                    })
                }
            }
            $releasePath = [IO.Path]::GetFullPath((Join-Path $root $oldFile.Destination))
            Assert-SafeDestinationParent -RepositoryRoot $root -Path $releasePath
            $dependencyReleases.Add([pscustomobject]@{
                Entry = $oldFile
                DestinationPath = $releasePath
                RemoveDestination = $otherClaims.Count -eq 0
                RemainingClaims = $otherClaims.ToArray()
            })
        }
    }

    $excludePath = Get-GitPath -RepositoryPath $root -GitArgument @('--git-path', 'info/exclude')
    if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $root $excludePath }
    $excludePath = [IO.Path]::GetFullPath($excludePath)
    $excludeRoot = Get-GitPath -RepositoryPath $root -GitArgument '--git-common-dir'
    if (-not [IO.Path]::IsPathRooted($excludeRoot)) { $excludeRoot = Join-Path $root $excludeRoot }
    $excludeRoot = [IO.Path]::GetFullPath($excludeRoot)
    $excludeItem = Get-ExistingItem $excludePath
    if ($null -ne $excludeItem -and
        ($excludeItem.PSIsContainer -or ($excludeItem.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
        throw "Git exclude path is not a regular file: $excludePath"
    }
    [byte[]]$excludeOriginal = @()
    if ($null -ne $excludeItem) { $excludeOriginal = [IO.File]::ReadAllBytes($excludePath) }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $excludeText = $utf8.GetString($excludeOriginal)
    $existingPatterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($line in (Get-GitExcludeLineRecord $excludeText)) {
        $null = $existingPatterns.Add($line.Content.TrimStart([char]0xFEFF))
    }
    $managedPatterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($catalogReceipt in $catalog) {
        foreach ($pattern in $catalogReceipt.ExcludePatterns) { $null = $managedPatterns.Add($pattern) }
    }
    $markedPatterns = Get-ManagedGitExcludePattern $excludeText
    foreach ($pattern in $markedPatterns) {
        $null = $managedPatterns.Add($pattern)
    }
    $newPatterns = [Collections.Generic.List[string]]::new()
    $desiredManagedPatterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $exclusionOutcomes = [Collections.Generic.List[object]]::new()
    foreach ($entry in $entries) {
        if ($entry.ExcludeFromGit) {
            $pattern = ConvertTo-GitExcludePattern $entry.RelativePath
            $outcome = if ($existingPatterns.Contains($pattern)) {
                if ($managedPatterns.Contains($pattern)) {
                    $null = $desiredManagedPatterns.Add($pattern)
                }
                'Existing'
            }
            else {
                $relative = $entry.RelativePath.Replace([IO.Path]::DirectorySeparatorChar, '/')
                & git -C $root check-ignore --no-index --quiet -- $relative
                if ($LASTEXITCODE -eq 0) {
                    'Covered'
                }
                elseif ($LASTEXITCODE -eq 1) {
                    $null = $existingPatterns.Add($pattern)
                    $null = $desiredManagedPatterns.Add($pattern)
                    $newPatterns.Add($pattern)
                    'Add'
                }
                else {
                    throw "Git could not inspect ignore rules for '$relative' (exit code $LASTEXITCODE)."
                }
            }
            $exclusionOutcomes.Add([pscustomobject]@{ Pattern = $pattern; Outcome = $outcome })
        }
    }
    $removePatterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($null -ne $receipt) {
        foreach ($pattern in $receipt.ExcludePatterns) {
            if ($desiredManagedPatterns.Contains($pattern) -or -not $markedPatterns.Contains($pattern)) { continue }
            $remainingOwner = @($catalog | Where-Object {
                -not [string]::Equals($_.Configuration, $receipt.Configuration, [StringComparison]::OrdinalIgnoreCase) -and
                $_.ExcludePatterns -contains $pattern
            }).Count -gt 0
            if (-not $remainingOwner) { $null = $removePatterns.Add($pattern) }
        }
    }
    if ($removePatterns.Count -gt 0) {
        $otherWorktreePatterns = Get-OtherWorktreeExcludePattern -ProjectRoot $root -CommonGitDirectory $excludeRoot
        $removePatterns.ExceptWith($otherWorktreePatterns)
    }
    $updatedExcludeText = Remove-ManagedGitExcludePattern -Text $excludeText -Patterns @($removePatterns)
    if ($newPatterns.Count -gt 0) {
        $lineEnding = if ($updatedExcludeText.Contains("`r`n")) { "`r`n" }
            elseif ($updatedExcludeText.Contains("`n")) { "`n" }
            elseif ($updatedExcludeText.Contains("`r")) { "`r" }
            else { "`n" }
        if ($updatedExcludeText.Length -gt 0 -and $updatedExcludeText -notmatch '(?:\r\n|\n|\r)$') {
            $updatedExcludeText += $lineEnding
        }
        foreach ($pattern in $newPatterns) {
            $updatedExcludeText += (Get-ManagedGitExcludeMarker $pattern) + $lineEnding + $pattern + $lineEnding
        }
    }
    $excludeUpdatedBytes = $utf8.GetBytes($updatedExcludeText)
    $excludeChanged = -not (Test-BytesEqual $excludeOriginal $excludeUpdatedBytes)
    $excludeDirectories = @()
    if ($excludeChanged) {
        if (-not (Test-PathIsWithinDirectory -ParentPath $excludeRoot -ChildPath $excludePath)) {
            throw "Git exclude path is outside the Git metadata directory: $excludePath"
        }
        Assert-SafeDestinationParent -RepositoryRoot $excludeRoot -Path $excludePath
        $excludeDirectories = @(Get-MissingDirectory (Split-Path -Parent $excludePath))
    }
    return [pscustomobject]@{
        Configuration = $manifest.Name
        UserScopeDependencies = @($userScopePackages | ForEach-Object Name)
        ProjectRoot = $root
        ConfigurationRoot = [IO.Path]::GetFullPath($ConfigurationRoot)
        Force = [bool]$Force
        Entries = $entries.ToArray()
        Directories = @($directories | Sort-Object { $_.Length }, { $_ })
        ExcludePath = $excludePath
        ExcludeRoot = $excludeRoot
        ExcludeOriginalBytes = $excludeOriginal
        ExcludeUpdatedBytes = $excludeUpdatedBytes
        ExcludeChanged = $excludeChanged
        ExcludeClaimsChanged = $null -ne $receipt -and -not $desiredManagedPatterns.SetEquals($receipt.ExcludePatterns)
        ExcludeExisted = $null -ne $excludeItem
        ExcludeDirectories = $excludeDirectories
        NewExcludePatterns = $newPatterns.ToArray()
        ManagedExcludePatterns = @($desiredManagedPatterns | Sort-Object)
        RemoveExcludePatterns = @($removePatterns | Sort-Object)
        ExclusionOutcomes = $exclusionOutcomes.ToArray()
        ReceiptPath = $receiptPath
        ReceiptRoot = $receiptRoot
        ReceiptDirectories = $receiptDirectories
        Receipt = $receipt
        ReceiptCatalog = $catalog
        DependencyReleases = $dependencyReleases.ToArray()
        SharedClaims = $sharedClaims.ToArray()
        SharedReceiptUpdates = @($sharedUpdates.Values | Sort-Object { $_.Receipt.Configuration })
    }
}

Export-ModuleMember -Function New-ConfigurationPlan
