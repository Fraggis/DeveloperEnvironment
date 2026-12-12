<#
.SYNOPSIS
Validates main and prepares an annotated release tag, optionally pushing atomically.

.DESCRIPTION
Requires a clean checkout synchronized with the configured remote's main branch.
Reads remote refs even without Push, but only publishes with Push. Verification uses
the same parsing, analyzer, tests, and curated packaging checks as CI.

.PARAMETER Version
Canonical major.minor.patch module version, without prerelease or build metadata.

.PARAMETER Push
Atomically pushes main and the annotated tag. Never forces or replaces tags.

.PARAMETER Remote
Configured Git remote to validate and optionally publish to. Defaults to origin.

.EXAMPLE
.\Build\Publish-Release.ps1 -Version 1.0.0

.EXAMPLE
.\Build\Publish-Release.ps1 -Version 1.1.0 -Push
#>
#Requires -Version 7.7.1
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')]
    [string]$Version,
    [switch]$Push,
    [ValidateNotNullOrEmpty()][string]$Remote = 'origin'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if (-not $PSBoundParameters.ContainsKey('InformationAction')) { $InformationPreference = 'Continue' }
$repositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$manifestPath = Join-Path $repositoryRoot 'DeveloperEnvironment.psd1'
$tag = "v$Version"
$requestedVersion = $null
if (-not [version]::TryParse($Version, [ref]$requestedVersion)) {
    throw 'Version components must be representable as a PowerShell module version.'
}

function Invoke-ReleaseGit {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $output = @(& git -C $repositoryRoot @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed: $($output -join [Environment]::NewLine)"
    }
    $output | ForEach-Object { "$_" }
}

function Compare-ReleaseVersion {
    param(
        [Parameter(Mandatory)][string]$Left,
        [Parameter(Mandatory)][string]$Right
    )
    $leftParts = $Left.Split('.')
    $rightParts = $Right.Split('.')
    for ($index = 0; $index -lt 3; $index++) {
        $leftPart = [Numerics.BigInteger]::Parse($leftParts[$index])
        $rightPart = [Numerics.BigInteger]::Parse($rightParts[$index])
        if ($leftPart -lt $rightPart) { return -1 }
        if ($leftPart -gt $rightPart) { return 1 }
    }
    return 0
}

function Assert-ReleaseState {
    param([Parameter(Mandatory)][string]$ExpectedHead, [switch]$AllowManifestChange)
    if ((Invoke-ReleaseGit -Arguments @('branch', '--show-current')) -ne 'main') {
        throw 'Releases must be prepared on main.'
    }
    if ((Invoke-ReleaseGit -Arguments @('rev-parse', 'HEAD')) -ne $ExpectedHead) {
        throw 'HEAD changed during release preparation; no further operations are safe.'
    }
    $status = @(Invoke-ReleaseGit -Arguments @('status', '--porcelain=v1', '--untracked-files=all'))
    if ($AllowManifestChange) {
        $status = @($status | Where-Object { $_ -ne ' M DeveloperEnvironment.psd1' })
    }
    if ($status.Count) { throw 'The working tree must be clean, including staged and untracked files.' }
    if (@(Invoke-ReleaseGit -Arguments @('tag', '--list', $tag)).Count) {
        throw "Release tag $tag already exists locally."
    }
    $remoteRefs = @(Invoke-ReleaseGit -Arguments @('ls-remote', '--refs', $Remote, 'refs/heads/main', 'refs/tags/*'))
    if ($remoteRefs | Where-Object { ($_ -split '\s+')[1] -eq "refs/tags/$tag" }) {
        throw "Release tag $tag already exists remotely."
    }
    $canonicalVersionPattern = '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
    $releaseVersions = @{}
    foreach ($existingTag in @(Invoke-ReleaseGit -Arguments @('tag', '--list', 'v*'))) {
        if ($existingTag -cmatch $canonicalVersionPattern) {
            $releaseVersions[$existingTag.Substring(1)] = $true
        }
    }
    foreach ($remoteTagRef in $remoteRefs) {
        $remoteTagName = ($remoteTagRef -split '\s+')[1]
        if ($remoteTagName -cmatch '^refs/tags/(v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))$') {
            $releaseVersions[$Matches[1].Substring(1)] = $true
        }
    }
    $latestReleaseVersion = $null
    foreach ($existingVersion in $releaseVersions.Keys) {
        if ($null -eq $latestReleaseVersion -or
            (Compare-ReleaseVersion -Left $existingVersion -Right $latestReleaseVersion) -gt 0) {
            $latestReleaseVersion = $existingVersion
        }
    }
    if ($latestReleaseVersion -and
        (Compare-ReleaseVersion -Left $Version -Right $latestReleaseVersion) -le 0) {
        throw "Requested version $Version must be greater than the highest existing released version $latestReleaseVersion."
    }
    if ($latestReleaseVersion -and $requestedVersion -eq $currentVersion -and $Version -eq '1.0.0') {
        throw "Initial version $Version already matches the manifest, but prior release tag v$latestReleaseVersion exists."
    }
    $remoteMain = @($remoteRefs | Where-Object { ($_ -split '\s+')[1] -eq 'refs/heads/main' })
    if ($remoteMain.Count -ne 1 -or ($remoteMain[0] -split '\s+')[0] -ne $initialHead) {
        throw "Remote main must match the starting HEAD; fetch and synchronize main before releasing."
    }
}

$currentVersion = [version](Import-PowerShellDataFile -LiteralPath $manifestPath).ModuleVersion
if ($requestedVersion -lt $currentVersion -or
    ($requestedVersion -eq $currentVersion -and $Version -ne '1.0.0')) {
    throw 'Version must be greater than the manifest version, except for initial 1.0.0 tagging.'
}
$initialHead = Invoke-ReleaseGit -Arguments @('rev-parse', 'HEAD')
$null = Invoke-ReleaseGit -Arguments @('remote', 'get-url', $Remote)
$fetchUrls = @(Invoke-ReleaseGit -Arguments @('remote', 'get-url', '--all', $Remote))
$pushUrls = @(Invoke-ReleaseGit -Arguments @('remote', 'get-url', '--push', '--all', $Remote))
if ($fetchUrls.Count -ne 1 -or $pushUrls.Count -ne 1 -or $fetchUrls[0] -cne $pushUrls[0]) {
    throw 'The release remote must have one identical fetch and push URL.'
}
$upstream = @(Invoke-ReleaseGit -Arguments @('for-each-ref', '--format=%(upstream:short)', 'refs/heads/main'))
if ($upstream.Count -and $upstream[0] -and $upstream[0] -ne "$Remote/main") {
    throw "main must track $Remote/main, or have no upstream configured."
}
Assert-ReleaseState -ExpectedHead $initialHead
if (-not $PSCmdlet.ShouldProcess("$Remote/main and $tag", 'Verify and prepare release; optionally push')) { return }

$originalBytes = [IO.File]::ReadAllBytes($manifestPath)
$updatedBytes = $null
$commitCreated = $false
$releaseHead = $initialHead
$verificationDirectory = Join-Path ([IO.Path]::GetTempPath()) ("DeveloperEnvironment-release-" + [guid]::NewGuid().ToString('N'))
try {
    if ($requestedVersion -gt $currentVersion) {
        $text = [IO.File]::ReadAllText($manifestPath)
        $pattern = "(?m)^(\s*ModuleVersion\s*=\s*)'[^']+'"
        if ([regex]::Matches($text, $pattern).Count -ne 1) {
            throw 'Expected exactly one single-quoted ModuleVersion assignment in the manifest.'
        }
        $updatedText = [regex]::Replace($text, $pattern, { param($match) $match.Groups[1].Value + "'$Version'" })
        $encoding = [Text.UTF8Encoding]::new($false)
        if ($originalBytes.Length -ge 3 -and $originalBytes[0] -eq 239 -and
            $originalBytes[1] -eq 187 -and $originalBytes[2] -eq 191) {
            $encoding = [Text.UTF8Encoding]::new($true)
        }
        [IO.File]::WriteAllText($manifestPath, $updatedText, $encoding)
        $updatedBytes = [IO.File]::ReadAllBytes($manifestPath)
    }
    $parsedManifest = Test-ModuleManifest -Path $manifestPath -ErrorAction Stop
    if ($parsedManifest.Version -ne $requestedVersion) { throw 'Updated manifest version does not match.' }
    $null = & (Join-Path $PSScriptRoot 'Test-Release.ps1') -OutputDirectory $verificationDirectory
    Assert-ReleaseState -ExpectedHead $initialHead -AllowManifestChange
    if ([version](Import-PowerShellDataFile -LiteralPath $manifestPath).ModuleVersion -ne $requestedVersion) {
        throw 'Manifest version changed during verification.'
    }
    if ($updatedBytes) {
        if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath)) -ne
            [Convert]::ToBase64String($updatedBytes)) { throw 'Manifest changed during verification.' }
        $null = Invoke-ReleaseGit -Arguments @('add', '--', 'DeveloperEnvironment.psd1')
        $null = Invoke-ReleaseGit -Arguments @('commit', '-m', "chore(release): $Version")
        $releaseHead = Invoke-ReleaseGit -Arguments @('rev-parse', 'HEAD')
        $commitCreated = $true
        if ((Invoke-ReleaseGit -Arguments @('rev-parse', 'HEAD^')) -ne $initialHead -or
            (Invoke-ReleaseGit -Arguments @('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD')) -ne
            'DeveloperEnvironment.psd1') { throw 'Release commit contains unexpected changes; inspect it manually.' }
        $committedText = (Invoke-ReleaseGit -Arguments @('show', 'HEAD:DeveloperEnvironment.psd1')) -join "`n"
        if ($committedText -ne ($updatedText.TrimEnd("`r", "`n") -replace "`r`n", "`n")) {
            throw 'Release commit does not contain the verified manifest; inspect it manually.'
        }
    }
    Assert-ReleaseState -ExpectedHead $releaseHead
    $null = Invoke-ReleaseGit -Arguments @('tag', '-a', $tag, '-m', "DeveloperEnvironment $Version", $releaseHead)
    if ((Invoke-ReleaseGit -Arguments @('cat-file', '-t', "refs/tags/$tag")) -ne 'tag' -or
        (Invoke-ReleaseGit -Arguments @('rev-parse', "$tag^{commit}")) -ne $releaseHead) {
        throw 'Release tag validation failed; inspect the local tag manually.'
    }
    Write-Information "Prepared local annotated tag $tag at $releaseHead (new commit: $commitCreated)."
    if ($Push) {
        $null = Invoke-ReleaseGit -Arguments @('push', '--atomic', $Remote,
            "${releaseHead}:refs/heads/main", "refs/tags/${tag}:refs/tags/$tag")
        Write-Information "Pushed main and $tag to $Remote. GitHub Actions must succeed before a GitHub Release is published."
    }
    else {
        Write-Information "Nothing published. After reviewing, push with: git push --atomic $Remote main refs/tags/$tag"
    }
}
catch {
    $failure = $_
    $headNow = $null
    try { $headNow = Invoke-ReleaseGit -Arguments @('rev-parse', 'HEAD') }
    catch { Write-Warning "Could not determine HEAD for safe cleanup: $($_.Exception.Message)" }
    if ($updatedBytes -and -not $commitCreated -and $headNow -eq $initialHead) {
        try {
            $stagedFiles = @(Invoke-ReleaseGit -Arguments @('diff', '--cached', '--name-only'))
            if ($stagedFiles -contains 'DeveloperEnvironment.psd1') {
                $indexText = (Invoke-ReleaseGit -Arguments @('show', ':DeveloperEnvironment.psd1')) -join "`n"
                if ($indexText -ne ([IO.File]::ReadAllText($manifestPath).TrimEnd("`r", "`n") -replace "`r`n", "`n")) {
                    throw 'The staged manifest was modified externally.'
                }
                $null = Invoke-ReleaseGit -Arguments @('restore', '--staged', '--', 'DeveloperEnvironment.psd1')
            }
            if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($manifestPath)) -ne
                [Convert]::ToBase64String($updatedBytes)) { throw 'The manifest was modified externally.' }
            [IO.File]::WriteAllBytes($manifestPath, $originalBytes)
        }
        catch { Write-Warning "Could not safely restore the manifest: $($_.Exception.Message)" }
    }
    Write-Warning "Release failed. Inspect local HEAD and $tag; existing commits/tags were not deleted or rewritten. Publication is not confirmed."
    throw $failure
}
finally {
    if (Test-Path -LiteralPath $verificationDirectory) {
        try { Remove-Item -LiteralPath $verificationDirectory -Recurse -Force -ErrorAction Stop }
        catch { Write-Warning "Could not clean verification directory: $($_.Exception.Message)" }
    }
}
