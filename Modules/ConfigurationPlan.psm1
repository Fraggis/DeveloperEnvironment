#Requires -Version 7.0
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')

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
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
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
                elseif ($Force) {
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
                -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $Force) {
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
            })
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
    }
}

Export-ModuleMember -Function New-ConfigurationPlan
