#Requires -Version 7.0
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')

function New-ConfigurationPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [Parameter(Mandatory)][string]$Configuration,
        [switch]$Force
    )

    $ErrorActionPreference = 'Stop'
    $manifest = Get-ConfigurationManifest -RepositoryRoot $RepositoryRoot -Configuration $Configuration
    if (-not $IsWindows) {
        throw 'Configuration receipts require reliable filesystem object identities, currently supported only on Windows.'
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root)
    $receipt = @($catalog | Where-Object { $_.Configuration -ieq $manifest.Name })
    if ($receipt.Count -gt 1) { throw "Ambiguous receipts for configuration '$($manifest.Name)'." }
    $receipt = if ($receipt.Count -eq 1) { $receipt[0] } else { $null }
    if ($null -ne $receipt) {
        if ($receipt.SchemaVersion -ne 2) {
            throw "Receipt '$($receipt.Path)' lacks object identity and cannot authorize an update. Inspect it manually."
        }
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root
    }
    $ownershipPaths = @($manifest.Files | ForEach-Object { $_.Destination })
    if ($null -ne $receipt) { $ownershipPaths += @($receipt.Files | ForEach-Object { $_.Destination }) }
    Assert-ReceiptOwnershipAvailable -Catalog $catalog -Destinations $ownershipPaths -Configuration $manifest.Name
    $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration $manifest.Name
    $receiptRoot = [IO.Path]::GetFullPath((Get-GitPath $root '--absolute-git-dir'))
    $receiptDirectories = if ($null -eq $receipt) {
        @(Get-MissingDirectory (Split-Path -Parent $receiptPath))
    } else { @() }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $comparer = if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $directories = [Collections.Generic.HashSet[string]]::new($comparer)
    $entries = [Collections.Generic.List[object]]::new()

    foreach ($file in $manifest.Files) {
        $destination = [IO.Path]::GetFullPath((Join-Path $root $file.Destination))
        if (-not (Test-PathIsWithinDirectory $root $destination)) {
            throw "Destination must be inside the target repository: $($file.Destination)"
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $destination
        $gitPath = $file.Destination.Replace([IO.Path]::DirectorySeparatorChar, '/')
        $tracked = @(& git -C $root --literal-pathspecs ls-files --cached -- $gitPath 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "Git could not inspect '$gitPath': $tracked" }
        if ($tracked.Count -gt 0) { throw "Destination is tracked by Git: $gitPath" }

        $sourceBytes = [IO.File]::ReadAllBytes($file.SourcePath)
        $item = Get-ExistingItem $destination
        $owned = $null -ne $receipt -and @($receipt.Files | Where-Object {
            [string]::Equals($_.Destination, $file.Destination, [StringComparison]::OrdinalIgnoreCase)
        }).Count -gt 0
        $original = $null
        $action = if ($file.InstallMode -eq 'Copy') { 'CreateCopy' } else { 'CreateSymbolicLink' }
        if ($null -ne $item) {
            if ($file.InstallMode -eq 'Copy') {
                if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw "Copy destination is not a regular file: $destination"
                }
                $original = [IO.File]::ReadAllBytes($destination)
                if (Test-BytesEqual $sourceBytes $original) {
                    $action = 'Unchanged'
                }
                elseif ($Force -or $owned) {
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
                DestinationPath = $destination
                RelativePath = $file.Destination
                InstallMode = $file.InstallMode
                Action = $action
                SourceBytes = $sourceBytes
                OriginalBytes = $original
                ExcludeFromGit = $file.ExcludeFromGit
                ReceiptOwned = $owned
            })
    }

    foreach ($directory in $directories) {
        $relativeDirectory = [IO.Path]::GetRelativePath($root, $directory)
        foreach ($other in $catalog) {
            if ($other.Configuration -ieq $manifest.Name) { continue }
            foreach ($ownedDirectory in $other.Directories) {
                $ownedPath = if ($other.SchemaVersion -eq 1) { $ownedDirectory } else { $ownedDirectory.Destination }
                if ([string]::Equals($relativeDirectory, $ownedPath, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "Receipt ownership conflict: directory '$relativeDirectory' belongs to configuration '$($other.Configuration)'."
                }
            }
        }
    }

    foreach ($entry in $entries) {
        foreach ($source in $entries.SourcePath) {
            if ([string]::Equals($entry.DestinationPath, $source, $comparison) -and $entry.Action -ne 'Unchanged') {
                throw "A planned destination is also a configuration source: $($entry.DestinationPath)"
            }
        }
    }

    $excludePath = Get-GitPath -RepositoryPath $root -GitArgument @('--git-path', 'info/exclude')
    if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $root $excludePath }
    $excludePath = [IO.Path]::GetFullPath($excludePath)
    $excludeItem = Get-ExistingItem $excludePath
    if ($null -ne $excludeItem -and
        ($excludeItem.PSIsContainer -or ($excludeItem.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
        throw "Git exclude path is not a regular file: $excludePath"
    }
    [byte[]]$excludeOriginal = @()
    if ($null -ne $excludeItem) { $excludeOriginal = [IO.File]::ReadAllBytes($excludePath) }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $excludeText = $utf8.GetString($excludeOriginal).TrimStart([char]0xFEFF)
    $existingPatterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($line in ($excludeText -split "`n")) { $null = $existingPatterns.Add($line.TrimEnd("`r")) }
    $newPatterns = [Collections.Generic.List[string]]::new()
    foreach ($entry in $entries) {
        if ($entry.ExcludeFromGit) {
            $pattern = ConvertTo-GitExcludePattern $entry.RelativePath
            if ($existingPatterns.Add($pattern)) { $newPatterns.Add($pattern) }
        }
    }
    $excludeDirectories = @()
    if ($newPatterns.Count -gt 0) {
        $excludeDirectories = @(Get-MissingDirectory (Split-Path -Parent $excludePath))
    }
    return [pscustomobject]@{
        Configuration = $manifest.Name
        ProjectRoot = $root
        RepositoryRoot = [IO.Path]::GetFullPath($RepositoryRoot)
        Force = [bool]$Force
        Entries = $entries.ToArray()
        Directories = @($directories | Sort-Object { $_.Length }, { $_ })
        ExcludePath = $excludePath
        ExcludeOriginalBytes = $excludeOriginal
        ExcludeExisted = $null -ne $excludeItem
        ExcludeDirectories = $excludeDirectories
        NewExcludePatterns = $newPatterns.ToArray()
        ReceiptPath = $receiptPath
        ReceiptRoot = $receiptRoot
        ReceiptDirectories = $receiptDirectories
        Receipt = $receipt
        ReceiptCatalog = $catalog
    }
}

function New-AgentInstructionPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$InstructionFile,
        [Parameter(Mandatory)][string]$Destination,
        [ValidateSet('Copy', 'SymbolicLink')][string]$InstallMode = 'Copy',
        [switch]$Force
    )

    $ErrorActionPreference = 'Stop'
    # Resolve and validate the target Git repository.
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }

    $projectRoot = Get-GitPath `
        -RepositoryPath $ProjectPath `
        -GitArgument '--show-toplevel'

    $projectRoot = [IO.Path]::GetFullPath($projectRoot)

    # Resolve the source instruction file.
    if ([IO.Path]::IsPathRooted($InstructionFile)) {
        $sourceCandidate = $InstructionFile
    }
    else {
        $sourceCandidate = Join-Path $PSScriptRoot "..\$InstructionFile"
    }

    if (-not (Test-Path -LiteralPath $sourceCandidate -PathType Leaf)) {
        throw "Instruction file does not exist: $sourceCandidate"
    }

    $sourcePath = (Resolve-Path -LiteralPath $sourceCandidate).Path

    # Resolve the destination relative to the repository root.
    if ([IO.Path]::IsPathRooted($Destination)) {
        throw 'Destination must be relative to the target repository root.'
    }

    $destinationPath = [IO.Path]::GetFullPath(
        (Join-Path $projectRoot $Destination)
    )

    if (-not (Test-PathIsWithinDirectory -ParentPath $projectRoot -ChildPath $destinationPath)) {
        throw 'Destination must be inside the target repository.'
    }

    Assert-SafeDestinationParent -RepositoryRoot $projectRoot -Path $destinationPath
    $destinationItem = Get-ExistingItem $destinationPath

    # Identify directory destinations.
    # An existing directory or trailing separator means directory.
    $isDirectoryDestination = (
        ($null -ne $destinationItem -and $destinationItem.PSIsContainer) -or
        $Destination.EndsWith([IO.Path]::DirectorySeparatorChar) -or
        $Destination.EndsWith([IO.Path]::AltDirectorySeparatorChar)
    )

    if ($isDirectoryDestination) {
        if ($null -ne $destinationItem -and
            ($destinationItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Destination directory is a reparse point: $destinationPath"
        }
        $destinationPath = Join-Path `
            $destinationPath `
        (Split-Path -Leaf $sourcePath)
    }

    # Ensure the final destination remains inside the repository.
    if (-not (Test-PathIsWithinDirectory `
                -ParentPath $projectRoot `
                -ChildPath $destinationPath)) {
        throw 'Destination must be inside the target repository.'
    }

    Assert-SafeDestinationParent -RepositoryRoot $projectRoot -Path $destinationPath
    $relativeDestination = [IO.Path]::GetRelativePath(
        $projectRoot,
        $destinationPath
    )
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot)
    Assert-ReceiptOwnershipAvailable -Catalog $catalog -Destinations @($relativeDestination)

    $destinationDirectory = Split-Path -Parent $destinationPath
    $destinationDirectories = @(Get-MissingDirectory $destinationDirectory)

    # Inspect the destination entry, including broken symbolic links.
    $existingItem = Get-ExistingItem $destinationPath
    $sourceBytes = $null
    $originalDestinationBytes = $null
    $needsCopy = $false

    if ($InstallMode -eq 'Copy') {
        $sourceBytes = [IO.File]::ReadAllBytes($sourcePath)
        if ($null -eq $existingItem) {
            $needsCopy = $true
        }
        else {
            if ($existingItem.PSIsContainer -or
                ($existingItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Copy destination is not a regular file: $destinationPath"
            }
            $originalDestinationBytes = [IO.File]::ReadAllBytes($destinationPath)
            if (-not (Test-BytesEqual $sourceBytes $originalDestinationBytes)) {
                if (-not $Force) {
                    throw "Destination contains a different file; use -Force to authorize replacement: $destinationPath"
                }
                $needsCopy = $true
            }
        }
    }
    elseif ($null -ne $existingItem) {
        if ($existingItem.LinkType -ne 'SymbolicLink') {
            throw "Destination already exists and is not a symbolic link: $destinationPath"
        }

        $existingTarget = [string]$existingItem.Target

        if (-not [IO.Path]::IsPathRooted($existingTarget)) {
            $existingTarget = Join-Path $destinationDirectory $existingTarget
        }

        $existingTarget = [IO.Path]::GetFullPath($existingTarget)

        if (-not (Test-Path -LiteralPath $existingTarget -PathType Leaf)) {
            throw "The symbolic link exists but its target is unavailable: $destinationPath"
        }

        $comparison = if ($IsWindows) {
            [StringComparison]::OrdinalIgnoreCase
        }
        else {
            [StringComparison]::Ordinal
        }
        if (-not [string]::Equals($existingTarget, $sourcePath, $comparison)) {
            throw "Destination is a symbolic link to a different file: $existingTarget"
        }
    }

    # Find this repository's local Git exclude file.
    $excludePath = Get-GitPath `
        -RepositoryPath $projectRoot `
        -GitArgument @('--git-path', 'info/exclude')

    if (-not [IO.Path]::IsPathRooted($excludePath)) {
        $excludePath = Join-Path $projectRoot $excludePath
    }

    $excludePath = [IO.Path]::GetFullPath($excludePath)
    $excludeDirectory = Split-Path -Parent $excludePath
    $excludeDirectories = @(Get-MissingDirectory $excludeDirectory)
    $excludeItem = Get-ExistingItem $excludePath
    if ($null -ne $excludeItem -and
        ($excludeItem.PSIsContainer -or
            ($excludeItem.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
        throw "Git exclude path is not a regular file: $excludePath"
    }

    $excludePattern = ConvertTo-GitExcludePattern $relativeDestination
    [byte[]]$originalBytes = @()
    if ($null -ne $excludeItem) {
        $originalBytes = [IO.File]::ReadAllBytes($excludePath)
    }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $utf8Bom = [char]0xFEFF
    $excludeText = $utf8.GetString($originalBytes).TrimStart($utf8Bom)
    $alreadyExcluded = @($excludeText -split "`n" |
        Where-Object { $_.TrimEnd("`r") -ceq $excludePattern }).Count -gt 0


    if ($InstallMode -eq 'SymbolicLink') {
        $sourceBytes = [IO.File]::ReadAllBytes($sourcePath)
    }
    $action = if ($InstallMode -eq 'Copy') {
        if (-not $needsCopy) { 'Unchanged' }
        elseif ($null -eq $existingItem) { 'CreateCopy' }
        else { 'ReplaceCopy' }
    }
    elseif ($null -eq $existingItem) { 'CreateSymbolicLink' }
    else { 'Unchanged' }
    return [pscustomobject]@{
        Kind = 'AgentInstruction'
        Configuration = 'Agent instruction'
        ProjectRoot = $projectRoot
        InstructionFile = $InstructionFile
        Destination = $Destination
        InstallMode = $InstallMode
        Force = [bool]$Force
        Entries = @([pscustomobject]@{
            SourcePath = $sourcePath
            DestinationPath = $destinationPath
            RelativePath = $relativeDestination
            InstallMode = $InstallMode
            Action = $action
            SourceBytes = $sourceBytes
            OriginalBytes = $originalDestinationBytes
            ExcludeFromGit = $true
            ReceiptOwned = $false
        })
        Directories = $destinationDirectories
        ExcludePath = $excludePath
        ExcludeOriginalBytes = $originalBytes
        ExcludeExisted = $null -ne $excludeItem
        ExcludeDirectories = @(if (-not $alreadyExcluded) { $excludeDirectories })
        NewExcludePatterns = @(if (-not $alreadyExcluded) { $excludePattern })
        ReceiptCatalog = $catalog
    }
}

Export-ModuleMember -Function New-ConfigurationPlan, New-AgentInstructionPlan
