#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')

function Get-PlanProvenanceSourcePath {
    param(
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)]$Provenance,
        [Parameter(Mandatory)][Collections.Generic.Dictionary[string, object]]$PackageCache,
        $Claim,
        [switch]$PlanManagedSections
    )

    $packageName = $Provenance.ProviderPackage
    if ([string]::IsNullOrWhiteSpace($packageName) -or
        [string]::IsNullOrWhiteSpace($Provenance.SourceRelativePath)) {
        throw 'An existing shared receipt has no provider provenance and cannot be safely shared.'
    }
    if (-not $PackageCache.ContainsKey($packageName)) {
        $packageClosure = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot `
            -Configuration $packageName -RequireExecutable:(-not $PlanManagedSections)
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
        [string]::Equals($_.SourceRelativePath, $Provenance.SourceRelativePath, $comparison) -and
            (-not $PlanManagedSections -or ($_.Strategy -ceq 'copy' -and $_.InstallMode -ceq $Claim.Type -and
                [string]::Equals($_.Destination, $Claim.Destination, $comparison)))
    })
    if ($sourceMatches.Count -ne 1) {
        throw "Provider '$packageName' no longer declares source '$($Provenance.SourceRelativePath)'."
    }
    return $sourceMatches[0].SourcePath
}

function Assert-UntrackedPlanDestination {
    param([string]$Root, [string]$RelativePath)

    $gitPath = $RelativePath.Replace([IO.Path]::DirectorySeparatorChar, '/')
    # The Windows filesystem and receipt catalog treat case variants as the same destination.
    $tracked = @(& git -C $Root ls-files --cached -- ":(top,literal,icase)$gitPath" 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Git could not inspect '$gitPath': $tracked" }
    if ($tracked.Count -gt 0) { throw "Destination is tracked by Git: $gitPath" }
}

function Get-ProjectManagedSectionPlan {
    param([string]$Destination, $File, [byte[]]$SourceBytes, $Previous, [switch]$AdoptPublication)

    $item = Get-ExistingItem $Destination
    $exists = $null -ne $item
    $identity = $null
    [byte[]]$original = @()
    if ($exists) {
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $item.LinkType -eq 'HardLink') {
            throw "Managed section destination must be a regular file without links: $Destination"
        }
        $identity = Get-ReceiptObjectIdentity -Path $Destination
        $original = [IO.File]::ReadAllBytes($Destination)
        if ((Get-ReceiptObjectIdentity -Path $Destination) -cne $identity) {
            throw "Managed section conflict: destination identity changed during planning: $Destination"
        }
    }
    if ($Previous -and $identity -cne $Previous.Identity) {
        throw "Managed section conflict: destination identity changed: $Destination"
    }
    $created = if ($Previous) { $Previous.CreatedByInstaller } else { -not $exists }
    $remove = $null -eq $File
    $markers = if ($remove) { $Previous.Merge } else { $File }
    $adopting = $false
    if ($AdoptPublication -and $exists -and -not $Previous) {
        $parsed = Get-ReceiptManagedSection $original $markers.BeginMarker $markers.EndMarker
        if ($parsed.Found) {
            $adopting = $true
            $Previous = @{
                State = $parsed.BlockHash
                Merge = @{ BeginMarker = $markers.BeginMarker; EndMarker = $markers.EndMarker
                    SeparatorBefore = ''; SeparatorAfter = '' }
            }
        }
    }
    $content = Get-ManagedSectionContent -Original $original -Payload $SourceBytes -BeginMarker $markers.BeginMarker `
        -EndMarker $markers.EndMarker -Previous $Previous -CreatedByInstaller $created -Path $Destination -Remove:$remove
    if ($adopting -and -not (Test-BytesEqual $original $content.Bytes)) {
        throw "Cannot adopt '$Destination': existing managed section differs from the authoritative source."
    }
    $merge = if ($remove) { $Previous.Merge } else {
        [pscustomobject]@{
            Format = $markers.Format; DefaultsVersion = $markers.DefaultsVersion
            BeginMarker = $markers.BeginMarker; EndMarker = $markers.EndMarker
            SeparatorBefore = $content.SeparatorBefore; SeparatorAfter = $content.SeparatorAfter
        }
    }
    [pscustomobject]@{
        OriginalBytes = $original; OriginalIdentity = $identity; DestinationExisted = $exists
        IntendedBytes = $content.Bytes; RemoveDestination = $content.RemoveDestination
        ManagedHash = if ($remove) { $Previous.State } else { $content.Hash }
        Merge = $merge; CreatedByInstaller = $created
    }
}

function Get-PublicationGitState {
    param([string]$Root, [string]$RelativePath, [switch]$AllowWorktreeChanges)

    $gitPath = $RelativePath.Replace([IO.Path]::DirectorySeparatorChar, '/')
    $pathspec = ":(top,literal,icase)$gitPath"
    $ancestor = [IO.Path]::GetDirectoryName($RelativePath)
    while ($ancestor) {
        $ancestorPath = $ancestor.Replace([IO.Path]::DirectorySeparatorChar, '/')
        $ancestorIndex = @(& git --no-optional-locks -c core.quotePath=false -C $Root ls-files --stage -- ":(top,literal,icase)$ancestorPath")
        if ($LASTEXITCODE -ne 0 -or $ancestorIndex -match "^160000 [0-9a-f]+ [0-3]\t$([regex]::Escape($ancestorPath))$" -or
            (Get-ExistingItem (Join-Path $Root "$ancestor/.git"))) {
            throw "Cannot publish '$gitPath' across a Git repository boundary at '$ancestorPath'."
        }
        $ancestor = [IO.Path]::GetDirectoryName($ancestor)
    }
    $index = @(& git --no-optional-locks -C $Root ls-files -v --stage -- $pathspec)
    if ($LASTEXITCODE -ne 0 -or $index.Count -gt 1 -or
        ($index.Count -eq 1 -and $index[0] -cnotmatch '^H 100(?:644|755) [0-9a-f]+ 0\t')) {
        throw "Cannot publish '$gitPath': unsupported or conflicting Git index entry."
    }
    & git --no-optional-locks -C $Root diff --cached --quiet --no-ext-diff --no-textconv --ignore-submodules=none -- $pathspec
    if ($LASTEXITCODE -ne 0) { throw "Cannot publish '$gitPath': Git reports staged changes or could not inspect the index." }
    if (-not $AllowWorktreeChanges) {
        & git --no-optional-locks -C $Root diff --quiet --no-ext-diff --no-textconv --ignore-submodules=none -- $pathspec
        if ($LASTEXITCODE -ne 0) { throw "Cannot publish '$gitPath': Git reports unstaged changes or could not inspect the file." }
    }
    return ($index -join '')
}

function New-ConfigurationPlan {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory plan and reads current state; filesystem mutations and ShouldProcess belong to Install-DEConfiguration.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration,
        [switch]$Force,
        [switch]$PlanManagedSections,
        [switch]$EnableProjectV2,
        [string[]]$Publish = @(),
        [switch]$RefreshPublication
    )

    $ErrorActionPreference = 'Stop'
    $manifest = Get-ConfigurationManifest -ConfigurationRoot $ConfigurationRoot -Configuration $Configuration
    $stableExecution = $EnableProjectV2 -and $manifest.SchemaVersion -eq 2
    if (-not ($PlanManagedSections -or $stableExecution)) {
        Assert-ConfigurationExecutionSupported $manifest.ResolvedPackages
    }
    if ($manifest.Scope -ne 'project') {
        throw "Configuration '$($manifest.Name)' is user-scoped and must be installed without ProjectPath."
    }
    $userScopePackages = @($manifest.ResolvedPackages | Where-Object Scope -eq 'user')
    if ($stableExecution -and $userScopePackages.Count) {
        throw 'Project schema version 2 cross-scope installation requires Stage 6.'
    }
    $manifest.Files = @($manifest.Files | Where-Object ProviderScope -eq 'project')
    if (-not $IsWindows) {
        throw 'Configuration receipts require reliable filesystem object identities, currently supported only on Windows.'
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    # Share the worktree-specific Git directory within this plan, not between plans.
    $receiptRoot = [IO.Path]::GetFullPath((Get-GitPath $root '--absolute-git-dir'))
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root -ResolvedGitDirectory $receiptRoot)
    foreach ($catalogReceipt in $catalog) {
        $catalogReceipt | Add-Member -NotePropertyName ObjectIdentity `
            -NotePropertyValue (Get-ReceiptObjectIdentity -Path $catalogReceipt.Path)
    }
    $receipt = if ($PlanManagedSections -or $stableExecution -or $Publish.Count -or $RefreshPublication) {
        Find-ConfigurationInstallation -ProjectRoot $root -ConfigurationRoot $ConfigurationRoot `
            -Manifest $manifest -Catalog $catalog -SkipPublishedFiles
    }
    else {
        $namedReceipts = @($catalog | Where-Object { $_.Configuration -ieq $manifest.Name })
        if ($namedReceipts.Count -gt 1) { throw "Ambiguous receipts for configuration '$($manifest.Name)'." }
        if ($namedReceipts.Count -eq 1) {
            if ($namedReceipts[0].SchemaVersion -eq 5) {
                throw 'Receipt execution is not supported with a legacy manifest for an ID-addressed installation.'
            }
            $namedReceipts[0]
        }
    }
    $publishedFiles = @()
    if ($receipt) { $publishedFiles = @($receipt.Files | Where-Object Published) }
    if ($Publish.Count -or $RefreshPublication -or $publishedFiles.Count) {
        if ($userScopePackages.Count) {
            throw 'Publication cannot participate in an installation that changes user dependencies.'
        }
        $publicationOrigin = Get-ConfigurationRootOrigin $ConfigurationRoot
        if ($receipt) {
            Assert-ReceiptRootMatch -Recorded $receipt.ConfigurationRoot -Actual $publicationOrigin -Label 'configuration root'
        }
    }
    $publicationPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($RefreshPublication -and -not $publishedFiles.Count) { throw 'No published files to synchronize for this configuration.' }
    foreach ($path in @($Publish) + @($publishedFiles | ForEach-Object Destination)) {
        $relative = ConvertTo-ReceiptRelativePath $path 'publication destination'
        $mappings = @($manifest.Files | Where-Object Destination -eq $relative)
        if ($mappings.Count -ne 1 -or -not $mappings[0].Publishable) {
            throw "Cannot publish '$relative': expected one explicitly publishable source mapping."
        }
        $null = $publicationPaths.Add($relative)
    }
    if ($null -ne $receipt -and -not ($PlanManagedSections -or $stableExecution)) {
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root -SkipPublishedFiles
    }
    $configurationOrigin = if ($stableExecution -or $publicationPaths.Count) { Get-ConfigurationRootOrigin $ConfigurationRoot }
    $receiptLocation = @{ ProjectRoot = $root; ResolvedGitDirectory = $receiptRoot }
    $receiptPath = if ($stableExecution) {
        Get-ConfigurationReceiptPath @receiptLocation -PackageId $manifest.Id -ConfigurationRootIdentity $configurationOrigin.Identity
    }
        elseif ($PlanManagedSections -and $receipt) { $receipt.Path }
        else { Get-ConfigurationReceiptPath @receiptLocation -Configuration $manifest.Name }
    if ($stableExecution -and $receipt -and $receipt.SchemaVersion -eq 5 -and
        @($receipt.Dependencies | Where-Object Scope -eq 'user').Count) {
        throw 'Project schema version 2 cross-scope installation requires Stage 6.'
    }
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
        if ($RefreshPublication -and -not $publicationPaths.Contains($file.Destination)) { continue }
        $sourceBytes = [IO.File]::ReadAllBytes($file.SourcePath)
        $provenance = [pscustomobject]@{
            ProviderPackage = $file.ProviderPackage
            SourceRelativePath = $file.SourceRelativePath
            DependencyChains = @($file.DependencyChains)
        }
        if ($resolvedFiles.ContainsKey($file.Destination)) {
            $existing = $resolvedFiles[$file.Destination]
            if ($file.Strategy -ceq 'merge' -or $existing.File.Strategy -ceq 'merge') {
                throw "Dependency destination conflict at '$($file.Destination)': a managed section requires one owner."
            }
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
            $null = $existing.ProviderSourcePaths.Add($file.SourcePath)
        }
        else {
            $resolvedFiles.Add($file.Destination, [pscustomobject]@{
                File = $file
                SourceBytes = $sourceBytes
                Provenance = [Collections.Generic.List[object]]::new()
                ProviderSourcePaths = [Collections.Generic.HashSet[string]]::new($comparer)
            })
            $resolvedDestinations.Add($file.Destination)
            $resolvedFiles[$file.Destination].Provenance.Add($provenance)
            $null = $resolvedFiles[$file.Destination].ProviderSourcePaths.Add($file.SourcePath)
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
        $published = $publicationPaths.Contains($file.Destination)
        if (-not $published) {
            Assert-UntrackedPlanDestination -Root $root -RelativePath $file.Destination
            if ($file.Destination.Replace('\', '/') -match '(^|/)(\.gitattributes|AGENTS\.md|CODEOWNERS|\.gitmodules)$|^\.github/(workflows|actions|agent-workflow)/') {
                throw "Shared repository policy '$($file.Destination)' requires explicit publication authorization."
            }
        }

        $sourceBytes = $resolved.SourceBytes
        $item = Get-ExistingItem $destination
        $previousFile = if ($receipt) { $receipt.Files | Where-Object Destination -eq $file.Destination }
        $owned = $null -ne $previousFile
        $merge = $file.Strategy -ceq 'merge'
        $wasMerge = $owned -and $receipt.SchemaVersion -eq 5 -and $previousFile.Strategy -ceq 'merge'
        $publicationIdentity = $null
        $publicationIndex = if ($published) {
            Get-PublicationGitState -Root $root -RelativePath $file.Destination -AllowWorktreeChanges:($owned -and $merge)
        }
        if ($published -and $item) {
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.LinkType -eq 'HardLink') {
                throw "Cannot publish '$destination': expected a regular file without links."
            }
            $publicationIdentity = Get-ReceiptObjectIdentity -Path $destination
        }
        if ($published -and $owned -and ($previousFile.Type -cne 'Copy' -or
            $publicationIdentity -cne $previousFile.Identity)) {
            throw "Cannot publish '$destination': installed type or identity no longer matches."
        }
        if ($published -and $owned) {
            $recordedSources = @($previousFile.Provenance)
            if ($recordedSources.Count -ne 1 -or $recordedSources[0].ProviderPackage -ine $file.ProviderPackage -or
                $recordedSources[0].SourceRelativePath -ine $file.SourceRelativePath) {
                throw "Cannot publish '$destination': the recorded source mapping changed."
            }
        }
        if ($owned -and $merge -ne $wasMerge) {
            throw "Receipt ownership conflict at '$($file.Destination)': cannot change between whole-file and managed-section ownership."
        }
        $existingClaims = [Collections.Generic.List[object]]::new()
        $validateProviderSources = $stableExecution
        foreach ($candidateReceipt in $catalog) {
            if ($receipt -and $candidateReceipt.Path -eq $receipt.Path) { continue }
            foreach ($candidateFile in $candidateReceipt.Files) {
                if ([string]::Equals($candidateFile.Destination, $file.Destination, $comparison)) {
                    if ($published -or $candidateFile.Published -or $merge -or ($candidateReceipt.SchemaVersion -eq 5 -and $candidateFile.Strategy -ceq 'merge')) {
                        throw "Receipt ownership conflict at '$($file.Destination)': a managed section requires one owner."
                    }
                    if ($PlanManagedSections -or $stableExecution -or $candidateReceipt.SchemaVersion -eq 5) {
                        if (-not $configurationOrigin) { $configurationOrigin = Get-ConfigurationRootOrigin $ConfigurationRoot }
                        if ($candidateReceipt.ConfigurationRoot.Identity -cne $configurationOrigin.Identity) {
                            throw "Receipt ownership conflict at '$($file.Destination)': shared claim from '$($candidateReceipt.Configuration)' belongs to another configuration root."
                        }
                        $validateProviderSources = $true
                    }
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
                            -Provenance $provider -PackageCache $providerCache -Claim $candidateFile `
                            -PlanManagedSections:($PlanManagedSections -or $stableExecution -or $candidateReceipt.SchemaVersion -eq 5)
                        if ($file.InstallMode -eq 'Copy') {
                            if (-not (Test-BytesEqual $sourceBytes ([IO.File]::ReadAllBytes($providerPath)))) {
                                throw "Receipt ownership conflict at '$($file.Destination)': configuration '$($candidateReceipt.Configuration)' (provider '$($provider.ProviderPackage)') has different content from incoming provider '$($file.ProviderPackage)'."
                            }
                        }
                        elseif (-not [string]::Equals($providerPath, $file.SourcePath, $comparison)) {
                            throw "Receipt ownership conflict at '$($file.Destination)': configuration '$($candidateReceipt.Configuration)' (provider '$($provider.ProviderPackage)') links to a different source than incoming provider '$($file.ProviderPackage)'."
                        }
                        $null = $resolved.ProviderSourcePaths.Add($providerPath)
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
        $managedSection = $null
        $action = if ($file.InstallMode -eq 'Copy') { 'CreateCopy' } else { 'CreateSymbolicLink' }
        if ($merge) {
            $managedSection = Get-ProjectManagedSectionPlan -Destination $destination -File $file `
                -SourceBytes $sourceBytes -Previous $previousFile -AdoptPublication:$published
            $original = $managedSection.OriginalBytes
            $action = if (-not $managedSection.DestinationExisted) { 'CreateManagedSection' }
                elseif (($owned -or $published) -and
                    (Test-BytesEqual $original $managedSection.IntendedBytes)) { 'Unchanged' }
                elseif ($owned) { 'UpdateManagedSection' }
                else { 'InsertManagedSection' }
        }
        elseif ($null -ne $item) {
            if ($file.InstallMode -eq 'Copy') {
                if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw "Copy destination is not a regular file: $destination"
                }
                $original = [IO.File]::ReadAllBytes($destination)
                if ($published -and (($owned -and
                    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($original)).ToLowerInvariant() -cne $previousFile.State) -or
                    (-not $owned -and -not (Test-BytesEqual $sourceBytes $original)))) {
                    throw "Cannot publish '$destination': content differs from the publication baseline or source. Review it before retrying."
                }
                if (Test-BytesEqual $sourceBytes $original) {
                    if (($Force -or $published) -and -not $owned) {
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
                ProviderSourcePaths = if ($validateProviderSources) { @($resolved.ProviderSourcePaths | Sort-Object) }
                OriginalBytes = $original
                Strategy = $file.Strategy
                ManagedSection = $managedSection
                Published = $published
                PublicationIdentity = $publicationIdentity
                PublicationIndex = $publicationIndex
                ReceiptMetadataChanged = ($published -and (-not $owned -or -not $previousFile.Published)) -or ($stableExecution -and (
                    (-not $owned -and $existingClaims.Count -gt 0) -or
                    ($owned -and (($merge -and ($managedSection.Merge | ConvertTo-Json -Compress) -cne
                        ($previousFile.Merge | ConvertTo-Json -Compress)) -or
                    (ConvertTo-Json -InputObject $resolved.Provenance.ToArray() -Depth 10 -Compress) -cne
                        (ConvertTo-Json -InputObject $previousFile.Provenance -Depth 10 -Compress)))))
                ExcludeFromGit = -not $published -and $file.ExcludeFromGit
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
    Assert-ReceiptOwnershipAvailable -Catalog @($catalog | Where-Object { -not $receipt -or $_.Path -ne $receipt.Path }) `
            -Destinations $ownershipPaths -Directories $plannedDirectories -AllowSharedFiles

    foreach ($entry in $entries) {
        foreach ($source in $entries.SourcePath) {
            if ([string]::Equals($entry.DestinationPath, $source, $comparison) -and
                $entry.Action -notin @('Unchanged', 'AdoptCopy')) {
                throw "A planned destination is also a configuration source: $($entry.DestinationPath)"
            }
        }
    }

    $dependencyReleases = [Collections.Generic.List[object]]::new()
    $managedSectionRemovals = [Collections.Generic.List[object]]::new()
    if ($null -ne $receipt) {
        $plannedDestinations = [Collections.Generic.HashSet[string]]::new($comparer)
        foreach ($entry in $entries) { $null = $plannedDestinations.Add($entry.RelativePath) }
        foreach ($oldFile in $receipt.Files) {
            if ($RefreshPublication -or $plannedDestinations.Contains($oldFile.Destination)) { continue }
            if ($receipt.SchemaVersion -eq 5 -and $oldFile.Strategy -ceq 'merge') {
                if ($stableExecution) { throw "Managed-section removal requires Stage 4C: '$($oldFile.Destination)'." }
                $destination = Join-Path $root $oldFile.Destination
                Assert-SafeDestinationParent -RepositoryRoot $root -Path $destination
                Assert-UntrackedPlanDestination -Root $root -RelativePath $oldFile.Destination
                if ($destination -in @($entries | ForEach-Object SourcePath)) {
                    throw "A planned destination is also a configuration source: $destination"
                }
                $managedSectionRemovals.Add([pscustomobject]@{
                    Action = 'RemoveManagedSection'; RelativePath = $oldFile.Destination
                    DestinationPath = $destination; SourceBytes = $null; ReceiptFile = $oldFile
                    ManagedSection = Get-ProjectManagedSectionPlan -Destination $destination -Previous $oldFile
                })
                continue
            }
            $isDependencyClaim = $false
            foreach ($provenance in $oldFile.Provenance) {
                foreach ($chain in $provenance.DependencyChains) {
                    if (@($chain).Count -gt 1) { $isDependencyClaim = $true }
                }
            }
            if (-not $isDependencyClaim) { continue }

            $otherClaims = [Collections.Generic.List[object]]::new()
            foreach ($candidateReceipt in $catalog) {
                if ($candidateReceipt.Path -eq $receipt.Path) { continue }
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
            if ($stableExecution -and -not $otherClaims.Count) {
                Assert-UntrackedPlanDestination -Root $root -RelativePath $oldFile.Destination
            }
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
    if ($RefreshPublication) { $desiredManagedPatterns.UnionWith([string[]]$receipt.ExcludePatterns) }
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
                $_.Path -ne $receipt.Path -and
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
        PlanningOnly = [bool]$PlanManagedSections
        StableExecution = $stableExecution
        HasPublication = $publicationPaths.Count -gt 0
        ConfigurationOrigin = $configurationOrigin
        PackageId = $manifest.Id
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
        ManagedSectionRemovals = $managedSectionRemovals.ToArray()
        SharedClaims = $sharedClaims.ToArray()
        SharedReceiptUpdates = @($sharedUpdates.Values | Sort-Object { $_.Receipt.Configuration })
    }
}

Export-ModuleMember -Function New-ConfigurationPlan, Assert-UntrackedPlanDestination, Get-ProjectManagedSectionPlan,
    Get-PublicationGitState
