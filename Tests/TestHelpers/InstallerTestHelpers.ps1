function Initialize-InstallerTestSuite {
    param(
        [Parameter(Mandatory)][string]$TestsDirectory,
        [Parameter(Mandatory)][string]$TestDrive
    )

    $pesterVersion = (Get-Module Pester).Version
    if ($pesterVersion.Major -ne 6 -or $pesterVersion -lt [version]'6.2.0') {
        throw 'These tests require Pester 6.2 or later in the 6.x series.'
    }

    $root = Split-Path -Parent $TestsDirectory
    $source = Join-Path $root 'Configurations\LLVM\.github\instructions\llvm-test-verification.instructions.md'
    $suite = [pscustomobject]@{
        Installer                 = Join-Path $root 'Scripts\Install-DeveloperEnvironment.ps1'
        Source                    = $source
        SourceHash                = (Get-FileHash -LiteralPath $source).Hash
        PreviousGitConfigNoSystem = $env:GIT_CONFIG_NOSYSTEM
        PreviousGitConfigGlobal   = $env:GIT_CONFIG_GLOBAL
        LinkAvailable             = $false
        LinkUnavailableReason     = $null
    }

    $env:GIT_CONFIG_NOSYSTEM = '1'
    $env:GIT_CONFIG_GLOBAL = if ($IsWindows) { 'NUL' } else { '/dev/null' }

    $probe = Join-Path $TestDrive ('probe-' + [guid]::NewGuid().ToString('N') + '.md')
    try {
        New-Item -ItemType SymbolicLink -Path $probe -Target $source -ErrorAction Stop | Out-Null
        $suite.LinkAvailable = $true
    }
    catch [System.UnauthorizedAccessException] {
        $suite.LinkUnavailableReason = "Symbolic-link creation is unavailable: $($_.Exception.Message)"
    }
    catch [System.IO.IOException] {
        if ($_.Exception.Message -notmatch 'privilege|access|not permitted|denied') { throw }
        $suite.LinkUnavailableReason = "Symbolic-link creation is unavailable: $($_.Exception.Message)"
    }
    finally {
        if ($suite.LinkAvailable) { Remove-Item -LiteralPath $probe -Force }
    }

    return $suite
}

function Complete-InstallerTestSuite {
    param([Parameter(Mandatory)]$Suite)

    try {
        (Get-FileHash -LiteralPath $Suite.Source).Hash | Should -BeExactly $Suite.SourceHash
    }
    finally {
        $env:GIT_CONFIG_NOSYSTEM = $Suite.PreviousGitConfigNoSystem
        $env:GIT_CONFIG_GLOBAL = $Suite.PreviousGitConfigGlobal
    }
}

function Initialize-TestRepositoryFixture {
    param([Parameter(Mandatory)][string]$TestDrive)

    $caseDirectory = Join-Path $TestDrive ('scenario-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $caseDirectory -ErrorAction Stop | Out-Null
    $repo = Join-Path $caseDirectory 'repository with spaces'
    New-Item -ItemType Directory -Path $repo -ErrorAction Stop | Out-Null
    & git init --quiet -- $repo
    if ($LASTEXITCODE -ne 0) { throw 'git init failed' }

    return [pscustomobject]@{
        CaseDirectory = $caseDirectory
        Repository    = $repo
    }
}

function Complete-TestRepositoryFixture {
    param([Parameter(Mandatory)][string]$CaseDirectory)

    Remove-Item -LiteralPath $CaseDirectory -Recurse -Force -ErrorAction Stop
    Test-Path -LiteralPath $CaseDirectory | Should -BeFalse
}

function Get-TestExclude {
    param([Parameter(Mandatory)][string]$Repository)

    $path = & git -C $Repository rev-parse --git-path info/exclude
    if ($LASTEXITCODE -ne 0) { throw 'git rev-parse failed' }
    if (-not [IO.Path]::IsPathRooted($path)) { $path = Join-Path $Repository $path }
    return [IO.Path]::GetFullPath($path)
}

function Invoke-TestInstaller {
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][string]$Destination,
        [ValidateSet('Copy', 'SymbolicLink')][string]$Mode = 'SymbolicLink',
        [hashtable]$AdditionalParameters = @{}
    )

    $parameters = @{
        ProjectPath     = $Repository
        InstructionFile = $source
        Destination     = $Destination
        InstallMode     = $Mode
        Confirm         = $false
    }
    foreach ($key in $AdditionalParameters.Keys) {
        $parameters[$key] = $AdditionalParameters[$key]
    }
    & $installer @parameters
}

function Get-Snapshot {
    param([Parameter(Mandatory)][string]$Repository)

    $items = @(Get-ChildItem -LiteralPath $Repository -Force -Recurse |
            Where-Object { $_.FullName -notmatch '[\\/]\.git([\\/]|$)' } |
            Sort-Object FullName | ForEach-Object {
                $relative = [IO.Path]::GetRelativePath($Repository, $_.FullName)
                if ($_.LinkType) { "$relative|LINK|$($_.LinkType)|$($_.Target)" }
                elseif ($_.PSIsContainer) { "$relative|DIR" }
                else { "$relative|FILE|$((Get-FileHash -LiteralPath $_.FullName).Hash)" }
            })
    $exclude = Get-TestExclude $Repository
    $excludeState = if (Test-Path -LiteralPath $exclude -PathType Leaf) {
        (Get-FileHash -LiteralPath $exclude).Hash
    }
    elseif (Test-Path -LiteralPath $exclude -PathType Container) {
        'DIRECTORY'
    }
    else {
        'MISSING'
    }
    $status = @(& git -C $Repository status --porcelain=v1 --untracked-files=all)
    if ($LASTEXITCODE -ne 0) { throw 'git status failed' }
    return (($items + @("EXCLUDE|$excludeState", "STATUS|$($status -join ';')")) -join "`n")
}

function Initialize-TestSymbolicLinkFixture {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Target
    )

    New-Item -ItemType SymbolicLink -Path $Path -Target $Target -ErrorAction Stop | Out-Null
}

function Initialize-TestJunctionFixture {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Target
    )

    New-Item -ItemType Junction -Path $Path -Target $Target -ErrorAction Stop | Out-Null
}
