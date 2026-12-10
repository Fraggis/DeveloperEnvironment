#Requires -Version 7.1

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

