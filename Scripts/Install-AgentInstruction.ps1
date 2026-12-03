#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [string]$ProjectPath,

    [Parameter(Mandatory)]
    [string]$InstructionFile,

    [Parameter(Mandatory)]
    [string]$Destination,

    [ValidateSet('Copy', 'SymbolicLink')]
    [string]$InstallMode = 'Copy',

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-GitPath {
    param(
        [Parameter(Mandatory)]
        [string]$RepositoryPath,

        [Parameter(Mandatory)]
        [string[]]$GitArgument
    )

    $result = @(& git -C $RepositoryPath rev-parse @GitArgument 2>&1)

    if ($LASTEXITCODE -ne 0) {
        throw "Git command failed: $result"
    }

    if ($result.Count -ne 1 -or $result[0] -isnot [string] -or
        [string]::IsNullOrWhiteSpace($result[0])) {
        throw "Git returned an invalid path: $result"
    }

    return $result[0]
}

function Test-PathIsWithinDirectory {
    param(
        [Parameter(Mandatory)]
        [string]$ParentPath,

        [Parameter(Mandatory)]
        [string]$ChildPath
    )

    $relativePath = [IO.Path]::GetRelativePath(
        $ParentPath,
        $ChildPath
    )

    $comparison = if ($IsWindows) {
        [StringComparison]::OrdinalIgnoreCase
    }
    else {
        [StringComparison]::Ordinal
    }

    return (
        $relativePath -ne '..' -and
        -not $relativePath.StartsWith(
            "..$([IO.Path]::DirectorySeparatorChar)",
            $comparison
        ) -and
        -not $relativePath.StartsWith(
            "..$([IO.Path]::AltDirectorySeparatorChar)",
            $comparison
        ) -and
        -not [IO.Path]::IsPathRooted($relativePath)
    )
}

function Get-ExistingItem {
    param([Parameter(Mandatory)][string]$Path)

    try {
        return Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    }
    catch [System.Management.Automation.ItemNotFoundException] {
        return $null
    }
}

function Assert-SafeDestinationParent {
    param(
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [Parameter(Mandatory)][string]$Path
    )

    $current = $RepositoryRoot
    $rootItem = Get-ExistingItem $current
    if ($null -eq $rootItem -or -not $rootItem.PSIsContainer -or
        ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Repository root must be a directory without a reparse point: $current"
    }

    $comparison = if ($IsWindows) {
        [StringComparison]::OrdinalIgnoreCase
    }
    else {
        [StringComparison]::Ordinal
    }
    if ([string]::Equals($RepositoryRoot, $Path, $comparison)) {
        return
    }

    $parent = Split-Path -Parent $Path
    $relativeParent = [IO.Path]::GetRelativePath($RepositoryRoot, $parent)
    if ($relativeParent -eq '.') {
        return
    }

    foreach ($component in $relativeParent.Split([IO.Path]::DirectorySeparatorChar)) {
        $current = Join-Path $current $component
        $item = Get-ExistingItem $current
        if ($null -eq $item) {
            continue
        }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Destination traverses a reparse point: $current"
        }
        if (-not $item.PSIsContainer) {
            throw "Destination parent is not a directory: $current"
        }
    }
}

function Get-MissingDirectory {
    param([Parameter(Mandatory)][string]$Path)

    $missing = [Collections.Generic.List[string]]::new()
    $current = $Path
    while ($true) {
        $item = Get-ExistingItem $current
        if ($null -ne $item) {
            if (-not $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Directory parent is not a regular directory: $current"
            }
            break
        }
        $missing.Add($current)
        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $current) {
            throw "Cannot find an existing parent directory for: $Path"
        }
        $current = $parent
    }
    $missing.Reverse()
    return $missing.ToArray()
}

function ConvertTo-GitExcludePattern {
    param([Parameter(Mandatory)][string]$RelativePath)

    if ($RelativePath.Contains("`n") -or $RelativePath.Contains("`r")) {
        throw 'Destination paths containing line breaks cannot be represented in a Git exclude file.'
    }

    $segments = $RelativePath.Split([IO.Path]::DirectorySeparatorChar)
    $escaped = foreach ($segment in $segments) {
        $segment -replace '([\\*?\[\] ])', '\$1'
    }
    return '/' + ($escaped -join '/')
}

function Test-BytesEqual {
    param([byte[]]$First, [byte[]]$Second)

    return [Convert]::ToBase64String($First) -ceq [Convert]::ToBase64String($Second)
}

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

$needsLink = $InstallMode -eq 'SymbolicLink' -and $null -eq $existingItem
$needsExclude = -not $alreadyExcluded
$actions = [Collections.Generic.List[string]]::new()
if ($needsLink) { $actions.Add("Create symbolic link to $sourcePath") }
if ($needsCopy) {
    if ($null -eq $existingItem) { $actions.Add("Copy $sourcePath") }
    else { $actions.Add("Replace existing file with copy of $sourcePath") }
}
if ($needsExclude) { $actions.Add("Add exclusion $excludePattern to $excludePath") }

if (($needsLink -or $needsCopy -or $needsExclude) -and -not $PSCmdlet.ShouldProcess(
        $destinationPath,
        ($actions -join '; ')
    )) {
    Write-Host 'Installation preview or cancellation completed; no changes were made.'
    return
}

$createdDirectories = [Collections.Generic.List[string]]::new()
$linkCreated = $false
$copyCreated = $false
$copyModified = $false
$copyWriteCompleted = $false
$createdCopyVerified = $false
$copyStream = $null
$excludeCreated = $false
$excludeModified = $false
$excludeStream = $null
$expectedBytes = $null
try {
    # Open an existing exclude file before installation to detect access failures early.
    if ($needsExclude -and $null -ne $excludeItem) {
        $excludeStream = [IO.File]::Open(
            $excludePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None
        )
        $buffer = [IO.MemoryStream]::new()
        try {
            $excludeStream.CopyTo($buffer)
            $currentBytes = $buffer.ToArray()
        }
        finally {
            $buffer.Dispose()
        }
        if ([Convert]::ToBase64String($currentBytes) -cne [Convert]::ToBase64String($originalBytes)) {
            throw "Git exclude file changed during installation: $excludePath"
        }
    }

    foreach ($directory in $destinationDirectories) {
        Assert-SafeDestinationParent -RepositoryRoot $projectRoot -Path (Join-Path $directory 'entry')
        New-Item -ItemType Directory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
        $createdDirectories.Add($directory)
    }

    if ($needsLink) {
        Assert-SafeDestinationParent -RepositoryRoot $projectRoot -Path $destinationPath
        New-Item -ItemType SymbolicLink -Path $destinationPath -Target $sourcePath `
            -Confirm:$false -WhatIf:$false | Out-Null
        $linkCreated = $true
    }

    if ($needsCopy) {
        Assert-SafeDestinationParent -RepositoryRoot $projectRoot -Path $destinationPath
        $fileMode = if ($null -eq $existingItem) { [IO.FileMode]::CreateNew } else { [IO.FileMode]::Open }
        $copyStream = [IO.File]::Open(
            $destinationPath, $fileMode, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None
        )
        if ($null -eq $existingItem) {
            $copyCreated = $true
        }
        else {
            $item = Get-ExistingItem $destinationPath
            if ($null -eq $item -or $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Copy destination is no longer a regular file: $destinationPath"
            }
            $buffer = [IO.MemoryStream]::new()
            try {
                $copyStream.CopyTo($buffer)
                if (-not (Test-BytesEqual $buffer.ToArray() $originalDestinationBytes)) {
                    throw "Copy destination changed during installation: $destinationPath"
                }
            }
            finally { $buffer.Dispose() }
        }
        $copyModified = $true
        $copyStream.Position = 0
        $copyStream.SetLength(0)
        $copyStream.Write($sourceBytes, 0, $sourceBytes.Length)
        $copyStream.Flush()
        $copyWriteCompleted = $true
    }

    if ($needsExclude) {
        foreach ($directory in $excludeDirectories) {
            New-Item -ItemType Directory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
            $createdDirectories.Add($directory)
        }
        if ($null -eq $excludeStream) {
            $excludeStream = [IO.File]::Open(
                $excludePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None
            )
            $excludeCreated = $true
        }
        $prefix = if ($originalBytes.Length -gt 0 -and $originalBytes[-1] -ne [byte][char]"`n") { "`n" } else { '' }
        $appendedBytes = $utf8.GetBytes("$prefix$excludePattern`n")
        $expectedBytes = [byte[]]($originalBytes + $appendedBytes)
        $excludeStream.Position = $excludeStream.Length
        $excludeModified = $true
        $excludeStream.Write($appendedBytes, 0, $appendedBytes.Length)
        $excludeStream.Flush()
        $excludeStream.Dispose()
        $excludeStream = $null
    }

    if ($InstallMode -eq 'Copy') {
        if ($null -ne $copyStream) {
            $copyStream.Position = 0
            $buffer = [IO.MemoryStream]::new()
            try {
                $copyStream.CopyTo($buffer)
                $destinationBytes = $buffer.ToArray()
            }
            finally { $buffer.Dispose() }
        }
        else {
            $destinationBytes = [IO.File]::ReadAllBytes($destinationPath)
        }
        if (-not (Test-BytesEqual $destinationBytes ([IO.File]::ReadAllBytes($sourcePath)))) {
            throw "Copied file does not match the source: $destinationPath"
        }
    }

    $gitDestination = $relativeDestination.Replace([IO.Path]::DirectorySeparatorChar, '/')
    & git -C $projectRoot check-ignore --quiet -- $gitDestination
    if ($LASTEXITCODE -ne 0) {
        throw "Git does not ignore the destination (check-ignore exit $LASTEXITCODE): $gitDestination"
    }
    if ($null -ne $copyStream) {
        $copyStream.Dispose()
        $copyStream = $null
    }
}
catch {
    $installationError = $_
    $rollbackErrors = [Collections.Generic.List[string]]::new()
    if ($null -ne $excludeStream) {
        try {
            if ($excludeModified -and -not $excludeCreated) {
                $excludeStream.SetLength($originalBytes.Length)
                $excludeStream.Flush()
            }
        }
        catch { $rollbackErrors.Add("Could not restore Git exclude file: $($_.Exception.Message)") }
        finally {
            $excludeStream.Dispose()
            $excludeStream = $null
        }
    }
    elseif ($excludeModified) {
        try {
            $restoreStream = [IO.File]::Open(
                $excludePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None
            )
            try {
                $buffer = [IO.MemoryStream]::new()
                try {
                    $restoreStream.CopyTo($buffer)
                    $currentBytes = $buffer.ToArray()
                }
                finally { $buffer.Dispose() }
                if ([Convert]::ToBase64String($currentBytes) -cne [Convert]::ToBase64String($expectedBytes)) {
                    throw 'File changed after the exclusion was written.'
                }
                if (-not $excludeCreated) {
                    $restoreStream.SetLength($originalBytes.Length)
                    $restoreStream.Flush()
                }
            }
            finally { $restoreStream.Dispose() }
        }
        catch { $rollbackErrors.Add("Could not restore Git exclude file: $($_.Exception.Message)") }
    }
    if ($excludeCreated) {
        try {
            if ($rollbackErrors.Count -gt 0) {
                throw 'The new exclude file could not be verified for removal.'
            }
            [IO.File]::Delete($excludePath)
        }
        catch { $rollbackErrors.Add("Could not remove new Git exclude file: $($_.Exception.Message)") }
    }
    if ($linkCreated) {
        try {
            $item = Get-ExistingItem $destinationPath
            if ($null -eq $item -or $item.LinkType -ne 'SymbolicLink' -or
                [string]$item.Target -cne $sourcePath) {
                throw 'The created link has changed; refusing to remove it.'
            }
            Remove-Item -LiteralPath $destinationPath -Force -Confirm:$false -WhatIf:$false
        }
        catch { $rollbackErrors.Add("Could not remove created symbolic link: $($_.Exception.Message)") }
    }
    if ($null -ne $copyStream) {
        try {
            if ($copyCreated) {
                $copyStream.Position = 0
                $buffer = [IO.MemoryStream]::new()
                try {
                    $copyStream.CopyTo($buffer)
                    $createdCopyBytes = $buffer.ToArray()
                    $createdCopyVerified = $true
                }
                finally { $buffer.Dispose() }
            }
            elseif ($copyModified) {
                $item = Get-ExistingItem $destinationPath
                if ($null -eq $item -or $item.PSIsContainer -or
                    ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'The replacement destination is no longer a regular file; refusing to restore it.'
                }
                if (-not $copyWriteCompleted) {
                    throw 'The replacement contents were not fully written; refusing to restore the file.'
                }
                $copyStream.Position = 0
                $buffer = [IO.MemoryStream]::new()
                try {
                    $copyStream.CopyTo($buffer)
                    if (-not (Test-BytesEqual $buffer.ToArray() $sourceBytes)) {
                        throw 'The replacement file changed after it was written; refusing to restore it.'
                    }
                }
                finally { $buffer.Dispose() }
                $copyStream.Position = 0
                $copyStream.SetLength(0)
                $copyStream.Write($originalDestinationBytes, 0, $originalDestinationBytes.Length)
                $copyStream.Flush()
            }
        }
        catch { $rollbackErrors.Add("Could not restore existing file: $($_.Exception.Message)") }
        finally {
            $copyStream.Dispose()
            $copyStream = $null
        }
    }
    if ($copyCreated) {
        try {
            if (-not $createdCopyVerified) {
                throw 'The new copy could not be verified for removal.'
            }
            $item = Get-ExistingItem $destinationPath
            if ($null -eq $item -or $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                -not (Test-BytesEqual ([IO.File]::ReadAllBytes($destinationPath)) $createdCopyBytes)) {
                throw 'The created file has changed; refusing to remove it.'
            }
            Remove-Item -LiteralPath $destinationPath -Force -Confirm:$false -WhatIf:$false
        }
        catch { $rollbackErrors.Add("Could not remove created copy: $($_.Exception.Message)") }
    }
    for ($index = $createdDirectories.Count - 1; $index -ge 0; $index--) {
        try { [IO.Directory]::Delete($createdDirectories[$index], $false) }
        catch { $rollbackErrors.Add("Could not remove created directory $($createdDirectories[$index]): $($_.Exception.Message)") }
    }
    if ($rollbackErrors.Count -gt 0) {
        throw "Installation failed: $($installationError.Exception.Message) Rollback failed: $($rollbackErrors -join '; ')"
    }
    throw $installationError
}

# Report the outcome accurately.
Write-Host ''
Write-Host 'Installation check completed.' -ForegroundColor Green
Write-Host "Source:      $sourcePath"
Write-Host "Destination: $destinationPath"
Write-Host "Git exclude: $excludePattern"
