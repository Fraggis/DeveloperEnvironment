<#
.SYNOPSIS
Stages a curated DeveloperEnvironment module package.

.DESCRIPTION
Creates a clean DeveloperEnvironment module directory containing its manifest, root module,
required implementation modules and runtime resources, and user-facing documentation. Tests,
repository metadata, and development-only documentation are excluded. The target module directory
must not already exist so stale package contents cannot be included.

.PARAMETER OutputDirectory
Existing or new parent directory in which a new DeveloperEnvironment module directory is created.

.EXAMPLE
.\Build\Build-ModulePackage.ps1 -OutputDirectory '<output-directory>'

Creates an isolated DeveloperEnvironment module directory beneath the selected output directory.

.LINK
https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/Development.md
#>
#Requires -Version 7.7.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$outputRoot = [IO.Path]::GetFullPath($OutputDirectory)
$relativeOutput = [IO.Path]::GetRelativePath($repositoryRoot, $outputRoot)
if ($relativeOutput -eq '.' -or
    (-not [IO.Path]::IsPathRooted($relativeOutput) -and
        $relativeOutput -ne '..' -and
        -not $relativeOutput.StartsWith("..$([IO.Path]::DirectorySeparatorChar)", [StringComparison]::OrdinalIgnoreCase) -and
        -not $relativeOutput.StartsWith("..$([IO.Path]::AltDirectorySeparatorChar)", [StringComparison]::OrdinalIgnoreCase))) {
    throw "Package output must be outside the repository: $outputRoot"
}
$moduleDirectory = Join-Path $outputRoot 'DeveloperEnvironment'
if (Test-Path -LiteralPath $moduleDirectory) {
    throw "Package destination already exists; choose a fresh output directory: $moduleDirectory"
}

$null = New-Item -ItemType Directory -Path $moduleDirectory -Force
foreach ($file in @('DeveloperEnvironment.psd1', 'DeveloperEnvironment.psm1', 'README.md', 'LICENSE')) {
    Copy-Item -LiteralPath (Join-Path $repositoryRoot $file) -Destination $moduleDirectory
}

foreach ($directory in @('Modules', 'Public')) {
    $destination = Join-Path $moduleDirectory $directory
    $null = New-Item -ItemType Directory -Path $destination
    Get-ChildItem -LiteralPath (Join-Path $repositoryRoot $directory) -File |
        Copy-Item -Destination $destination
}

$scriptsDirectory = Join-Path $moduleDirectory 'Scripts'
$null = New-Item -ItemType Directory -Path $scriptsDirectory
foreach ($scriptFile in @('InstallerSafety.ps1', 'ConfigurationPresentation.ps1',
    'ConfigurationTransactionJournal.ps1', 'ProjectTransactionJournal.ps1')) {
    Copy-Item -LiteralPath (Join-Path $repositoryRoot (Join-Path 'Scripts' $scriptFile)) -Destination $scriptsDirectory
}

$resourcesDirectory = Join-Path $moduleDirectory 'Resources'
$null = New-Item -ItemType Directory -Path $resourcesDirectory
Copy-Item -LiteralPath (Join-Path $repositoryRoot 'Resources\Defaults.json') -Destination $resourcesDirectory

$documentationFiles = @(
    'CommandReference.md'
    'ConfigurationManifest.md'
    'DependenciesAndSharedOwnership.md'
    'GlobalSynchronization.md'
    'InstallationAndReceipts.md'
    'PerProjectSynchronization.md'
    'ReceiptCompatibility.md'
)
$documentationDirectory = Join-Path $moduleDirectory 'Docs'
$null = New-Item -ItemType Directory -Path $documentationDirectory
foreach ($file in $documentationFiles) {
    Copy-Item -LiteralPath (Join-Path $repositoryRoot (Join-Path 'Docs' $file)) `
        -Destination $documentationDirectory
}

Write-Output $moduleDirectory
