#Requires -Version 7.7.1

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

function Get-ManagedGitExcludeMarker {
    param([Parameter(Mandatory)][string]$Pattern)

    $hash = [Convert]::ToHexString(
        [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Pattern))
    ).ToLowerInvariant()
    return "# DeveloperEnvironment managed exclusion: $hash"
}

function Get-GitExcludeLineRecord {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $records = [Collections.Generic.List[object]]::new()
    foreach ($match in [regex]::Matches($Text, '[^\r\n]*(?:\r\n|\n|\r|$)')) {
        if ($match.Length -eq 0) { continue }
        $ending = [regex]::Match($match.Value, '(\r\n|\n|\r)$')
        $records.Add([pscustomobject]@{
            Content = if ($ending.Success) { $match.Value.Substring(0, $match.Length - $ending.Length) } else { $match.Value }
            Ending = if ($ending.Success) { $ending.Value } else { '' }
        })
    }
    return $records.ToArray()
}

function Get-ManagedGitExcludePattern {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $lines = @(Get-GitExcludeLineRecord $Text)
    $patterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $lines.Count - 1; $index++) {
        if ($lines[$index].Content -notmatch '^# DeveloperEnvironment managed exclusion: ([0-9a-f]{64})$') {
            continue
        }
        $pattern = $lines[$index + 1].Content
        if ($Matches[1] -ceq (Get-ManagedGitExcludeMarker $pattern).Substring(
                '# DeveloperEnvironment managed exclusion: '.Length) -and
            -not [string]::IsNullOrWhiteSpace($pattern)) {
            $null = $patterns.Add($pattern)
        }
    }
    return ,$patterns
}

function Remove-ManagedGitExcludePattern {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure text transformation returning updated exclude contents; does not write files. The transaction executor owns ShouldProcess.')]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Patterns
    )

    $remove = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($pattern in $Patterns) { $null = $remove.Add($pattern) }
    if ($remove.Count -eq 0) { return $Text }

    $lines = @(Get-GitExcludeLineRecord $Text)
    $removed = [bool[]]::new($lines.Count)
    for ($index = 0; $index -lt $lines.Count - 1; $index++) {
        if ($lines[$index].Content -notmatch '^# DeveloperEnvironment managed exclusion: ([0-9a-f]{64})$') {
            continue
        }
        $pattern = $lines[$index + 1].Content
        $expectedMarker = Get-ManagedGitExcludeMarker $pattern
        if ($remove.Contains($pattern) -and $lines[$index].Content -ceq $expectedMarker) {
            $removed[$index] = $true
            $removed[$index + 1] = $true
        }
    }
    $builder = [Text.StringBuilder]::new()
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if (-not $removed[$index]) {
            $null = $builder.Append($lines[$index].Content).Append($lines[$index].Ending)
        }
    }
    return $builder.ToString()
}

function Test-BytesEqual {
    param([byte[]]$First, [byte[]]$Second)

    return [Convert]::ToBase64String($First) -ceq [Convert]::ToBase64String($Second)
}

