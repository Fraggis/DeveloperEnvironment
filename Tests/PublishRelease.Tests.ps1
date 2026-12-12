#Requires -Version 7.7.1

Describe 'Local release orchestration' {
    BeforeAll {
        $script:releaseSource = Join-Path (Split-Path -Parent $PSScriptRoot) 'Build\Publish-Release.ps1'
        $script:previousGitConfigNoSystem = $env:GIT_CONFIG_NOSYSTEM
        $script:previousGitConfigGlobal = $env:GIT_CONFIG_GLOBAL
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $env:GIT_CONFIG_GLOBAL = if ($IsWindows) { 'NUL' } else { '/dev/null' }

        function Invoke-FixtureGit {
            param([string]$Directory = $script:repository, [Parameter(Mandatory)][string[]]$Arguments)
            [string[]]$locationArguments = if ($Directory -eq $script:remote) { @("--git-dir=$Directory") }
            else { @('-C', $Directory) }
            $output = @(& git @locationArguments @Arguments 2>&1)
            if ($LASTEXITCODE -ne 0) { throw "Fixture Git failed: $($output -join '; ')" }
            $output | ForEach-Object { "$_" }
        }

        function Invoke-FixtureRelease {
            [CmdletBinding()]
            param([string]$Version = '1.0.0', [switch]$Push)
            & $script:releaseScript -Version $Version -Push:$Push -InformationAction SilentlyContinue
        }

        function Initialize-FixtureHook {
            param([string]$Name, [string]$Body)
            [IO.File]::WriteAllText((Join-Path $script:repository ".git\hooks\$Name"), "#!/bin/sh`n$Body`n",
                [Text.UTF8Encoding]::new($false))
        }

        function Save-FixtureChange {
            $null = Invoke-FixtureGit -Arguments @('add', '.')
            $null = Invoke-FixtureGit -Arguments @('commit', '-m', 'test: update fixture')
            $null = Invoke-FixtureGit -Arguments @('push', 'origin', 'main')
            $script:startingHead = Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD')
            $script:originalManifest = [IO.File]::ReadAllBytes($script:manifestPath)
        }
    }

    BeforeEach {
        $script:caseDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:repository = Join-Path $script:caseDirectory 'repository with spaces'
        $script:remote = Join-Path $script:caseDirectory 'remote.git'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:repository 'Build') -Force
        $null = Invoke-FixtureGit -Arguments @('init', '-b', 'main')
        $null = Invoke-FixtureGit -Arguments @('config', 'user.name', 'Release Test')
        $null = Invoke-FixtureGit -Arguments @('config', 'user.email', 'release-test@example.invalid')
        $null = Invoke-FixtureGit -Arguments @('config', 'core.autocrlf', 'false')
        $null = Invoke-FixtureGit -Arguments @('config', 'commit.gpgsign', 'false')
        $null = Invoke-FixtureGit -Arguments @('config', 'tag.gpgsign', 'false')
        $script:releaseScript = Join-Path $script:repository 'Build\Publish-Release.ps1'
        Copy-Item -LiteralPath $script:releaseSource -Destination $script:releaseScript
        $script:manifestPath = Join-Path $script:repository 'DeveloperEnvironment.psd1'
        [IO.File]::WriteAllText($script:manifestPath, "@{`r`n    ModuleVersion = '1.0.0'`r`n    Description = 'fixture'`r`n}`r`n")
        [IO.File]::WriteAllText((Join-Path $script:repository 'Build\Test-Release.ps1'),
            'param([string]$OutputDirectory); $null = New-Item -ItemType Directory -Path $OutputDirectory')
        $null = Invoke-FixtureGit -Arguments @('add', '.')
        $null = Invoke-FixtureGit -Arguments @('commit', '-m', 'test: initial fixture')
        $null = Invoke-FixtureGit -Arguments @('init', '--bare', $script:remote)
        $null = Invoke-FixtureGit -Arguments @('remote', 'add', 'origin', $script:remote)
        $null = Invoke-FixtureGit -Arguments @('push', '-u', 'origin', 'main')
        $script:startingHead = Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD')
        $script:originalManifest = [IO.File]::ReadAllBytes($script:manifestPath)
    }

    AfterEach {
        Remove-Item -LiteralPath $script:caseDirectory -Recurse -Force -ErrorAction Stop
        Test-Path -LiteralPath $script:caseDirectory | Should -BeFalse
    }

    AfterAll {
        $env:GIT_CONFIG_NOSYSTEM = $script:previousGitConfigNoSystem
        $env:GIT_CONFIG_GLOBAL = $script:previousGitConfigGlobal
    }

    It 'rejects invalid module version <Version>' -ForEach @(
        @{ Version = '1.0' }, @{ Version = 'v1.0.0' }, @{ Version = '01.0.0' },
        @{ Version = '1.0.0-beta' }, @{ Version = '1.0.0+build' }, @{ Version = '-1.0.0' },
        @{ Version = '2147483648.0.0' }, @{ Version = '1.0.0.0' }
    ) {
        { Invoke-FixtureRelease -Version $Version } | Should -Throw
        Invoke-FixtureGit -Arguments @('tag', '--list') | Should -BeNullOrEmpty
        Invoke-FixtureGit -Arguments @('status', '--porcelain') | Should -BeNullOrEmpty
    }

    It 'tags the initial validated commit without a version bump, commit, or push' {
        Invoke-FixtureRelease
        Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD') | Should -BeExactly $script:startingHead
        Invoke-FixtureGit -Arguments @('rev-parse', 'v1.0.0^{commit}') | Should -BeExactly $script:startingHead
        Invoke-FixtureGit -Arguments @('cat-file', '-t', 'v1.0.0') | Should -BeExactly 'tag'
        Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', '--list') | Should -BeNullOrEmpty
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:manifestPath)) |
            Should -BeExactly ([Convert]::ToBase64String($script:originalManifest))
    }

    It 'creates only a manifest bump commit and annotated tag for <Version>, without pushing' -ForEach @(
        @{ Version = '1.1.0' }, @{ Version = '2.0.0' }, @{ Version = '1.0.1' }
    ) {
        Invoke-FixtureRelease -Version $Version
        (Import-PowerShellDataFile $script:manifestPath).ModuleVersion | Should -BeExactly $Version
        Invoke-FixtureGit -Arguments @('log', '-1', '--format=%s') | Should -BeExactly "chore(release): $Version"
        Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD^') | Should -BeExactly $script:startingHead
        Invoke-FixtureGit -Arguments @('diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD') |
            Should -BeExactly 'DeveloperEnvironment.psd1'
        Invoke-FixtureGit -Arguments @('cat-file', '-t', "v$Version") | Should -BeExactly 'tag'
        Invoke-FixtureGit -Arguments @('rev-parse', "v$Version^{commit}") |
            Should -BeExactly (Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD'))
        Invoke-FixtureGit -Arguments @('status', '--porcelain') | Should -BeNullOrEmpty
        Invoke-FixtureGit -Directory $script:remote -Arguments @('rev-parse', 'main') |
            Should -BeExactly $script:startingHead
        Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', '--list') | Should -BeNullOrEmpty
        [IO.File]::ReadAllText($script:manifestPath) | Should -BeExactly (
            [Text.Encoding]::UTF8.GetString($script:originalManifest).Replace("'1.0.0'", "'$Version'"))
    }

    It 'rejects a lower version' {
        { Invoke-FixtureRelease -Version '0.9.0' } | Should -Throw '*greater*'
    }

    It 'rejects an equal version other than initial 1.0.0' {
        [IO.File]::WriteAllText($script:manifestPath,
            [IO.File]::ReadAllText($script:manifestPath).Replace('1.0.0', '1.1.0'))
        Save-FixtureChange
        { Invoke-FixtureRelease -Version '1.1.0' } | Should -Throw '*greater*'
    }

    It 'rejects initial equality when a previous release tag exists' {
        $null = Invoke-FixtureGit -Arguments @('tag', '-a', 'v0.9.0', '-m', 'previous')
        { Invoke-FixtureRelease } | Should -Throw '*prior release tag v0.9.0 exists*'
    }

    It 'rejects a <Kind> working tree change' -ForEach @(
        @{ Kind = 'untracked' }, @{ Kind = 'unstaged' }, @{ Kind = 'staged' }
    ) {
        if ($Kind -eq 'untracked') {
            [IO.File]::WriteAllText((Join-Path $script:repository 'untracked.txt'), 'user content')
        }
        else {
            [IO.File]::AppendAllText($script:manifestPath, '# user change')
            if ($Kind -eq 'staged') { $null = Invoke-FixtureGit -Arguments @('add', '.') }
        }
        $before = Invoke-FixtureGit -Arguments @('status', '--porcelain')
        { Invoke-FixtureRelease } | Should -Throw '*working tree must be clean*'
        Invoke-FixtureGit -Arguments @('status', '--porcelain') | Should -Be $before
    }

    It 'rejects the wrong branch' {
        $null = Invoke-FixtureGit -Arguments @('checkout', '-b', 'feature')
        { Invoke-FixtureRelease } | Should -Throw '*on main*'
    }

    It 'rejects an existing local tag without moving it' {
        $null = Invoke-FixtureGit -Arguments @('tag', 'v1.1.0')
        { Invoke-FixtureRelease -Version '1.1.0' } | Should -Throw '*already exists locally*'
        Invoke-FixtureGit -Arguments @('rev-parse', 'v1.1.0') | Should -BeExactly $script:startingHead
    }

    It 'rejects an existing remote tag even if absent locally' {
        $null = Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', 'v1.1.0', 'main')
        { Invoke-FixtureRelease -Version '1.1.0' } | Should -Throw '*already exists remotely*'
    }

    It 'rejects a request below a higher local release tag' {
        $null = Invoke-FixtureGit -Arguments @('tag', '-a', 'v2.0.0', '-m', 'previous')
        { Invoke-FixtureRelease -Version '1.1.0' } |
            Should -Throw '*greater than the highest existing released version 2.0.0*'
    }

    It 'rejects a request below a higher remote release tag absent locally' {
        $null = Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', 'v2.0.0', 'main')
        { Invoke-FixtureRelease -Version '1.1.0' } |
            Should -Throw '*greater than the highest existing released version 2.0.0*'
        Invoke-FixtureGit -Arguments @('tag', '--list', 'v2.0.0') | Should -BeNullOrEmpty
    }

    It 'ignores unrelated tags when preparing the initial release' {
        $null = Invoke-FixtureGit -Arguments @('tag', '-a', 'v-next', '-m', 'unrelated')
        $null = Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', 'release-2.0.0', 'main')
        Invoke-FixtureRelease
        Invoke-FixtureGit -Arguments @('cat-file', '-t', 'v1.0.0') | Should -BeExactly 'tag'
    }

    It 'allows a release greater than the latest existing local and remote version tag' {
        $null = Invoke-FixtureGit -Arguments @('tag', '-a', 'v1.0.0', '-m', 'previous release')
        $null = Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', 'v1.0.0', 'main')
        Invoke-FixtureRelease -Version '1.1.0'
        Invoke-FixtureGit -Arguments @('cat-file', '-t', 'v1.1.0') | Should -BeExactly 'tag'
        Invoke-FixtureGit -Arguments @('cat-file', '-t', 'v1.0.0') | Should -BeExactly 'tag'
    }

    It 'rejects an unavailable remote before changing the manifest' {
        $null = Invoke-FixtureGit -Arguments @('remote', 'set-url', 'origin', (Join-Path $script:caseDirectory 'missing.git'))
        { Invoke-FixtureRelease -Version '1.1.0' } | Should -Throw '*ls-remote*failed*'
        Invoke-FixtureGit -Arguments @('status', '--porcelain') | Should -BeNullOrEmpty
    }

    It 'rejects unsynchronized remote main' {
        [IO.File]::WriteAllText((Join-Path $script:repository 'new.txt'), 'new')
        $null = Invoke-FixtureGit -Arguments @('add', '.')
        $null = Invoke-FixtureGit -Arguments @('commit', '-m', 'test: ahead')
        { Invoke-FixtureRelease } | Should -Throw '*Remote main must match*'
    }

    It 'pushes main and the annotated tag atomically for <Version>' -ForEach @(
        @{ Version = '1.0.0' }, @{ Version = '1.1.0' }
    ) {
        Invoke-FixtureRelease -Version $Version -Push
        Invoke-FixtureGit -Directory $script:remote -Arguments @('rev-parse', 'main') |
            Should -BeExactly (Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD'))
        Invoke-FixtureGit -Directory $script:remote -Arguments @('cat-file', '-t', "v$Version") |
            Should -BeExactly 'tag'
    }

    It 'preserves local release state and leaves remote unchanged when atomic push is rejected' {
        $hook = Join-Path $script:remote 'hooks\pre-receive'
        [IO.File]::WriteAllText($hook, "#!/bin/sh`nexit 1`n", [Text.UTF8Encoding]::new($false))
        { Invoke-FixtureRelease -Version '1.1.0' -Push } | Should -Throw '*push*failed*'
        Invoke-FixtureGit -Arguments @('tag', '--list') | Should -BeExactly 'v1.1.0'
        Invoke-FixtureGit -Arguments @('log', '-1', '--format=%s') | Should -BeExactly 'chore(release): 1.1.0'
        Invoke-FixtureGit -Directory $script:remote -Arguments @('rev-parse', 'main') |
            Should -BeExactly $script:startingHead
        Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', '--list') | Should -BeNullOrEmpty
    }

    It 'rejects an atomic push when remote main advances after local release preparation' {
        $tree = Invoke-FixtureGit -Arguments @('rev-parse', "$($script:startingHead)^{tree}")
        $racingCommit = Invoke-FixtureGit -Arguments @(
            'commit-tree', $tree, '-p', $script:startingHead, '-m', 'test: concurrent remote advance'
        )
        $null = Invoke-FixtureGit -Arguments @('push', 'origin', "$racingCommit`:refs/heads/race")
        $remoteGitPath = [IO.Path]::GetFullPath($script:remote).Replace('\', '/')
        $hook = Join-Path $script:repository '.git\hooks\pre-push'
        [IO.File]::WriteAllText($hook,
            "#!/bin/sh`ngit --git-dir=`"$remoteGitPath`" update-ref refs/heads/main $racingCommit $($script:startingHead)`n",
            [Text.UTF8Encoding]::new($false))

        $warningMessages = @()
        $releaseError = $null
        try {
            Invoke-FixtureRelease -Version '1.1.0' -Push -WarningVariable warningMessages -WarningAction Continue
        }
        catch { $releaseError = $_.Exception.Message }

        $releaseError | Should -Match 'push.*failed'
        ($warningMessages -join "`n") | Should -Match 'Publication is not confirmed'
        Invoke-FixtureGit -Directory $script:remote -Arguments @('rev-parse', 'main') |
            Should -BeExactly $racingCommit -Because "Push error: $releaseError; remote main: $(Invoke-FixtureGit -Directory $script:remote -Arguments @('rev-parse', 'main'))"
        Invoke-FixtureGit -Directory $script:remote -Arguments @('rev-parse', 'refs/heads/race') |
            Should -BeExactly $racingCommit
        Invoke-FixtureGit -Directory $script:remote -Arguments @('tag', '--list') | Should -BeNullOrEmpty
        Invoke-FixtureGit -Arguments @('log', '-1', '--format=%s') | Should -BeExactly 'chore(release): 1.1.0'
        Invoke-FixtureGit -Arguments @('cat-file', '-t', 'v1.1.0') | Should -BeExactly 'tag'
        Invoke-FixtureGit -Arguments @('rev-parse', 'v1.1.0^{commit}') |
            Should -BeExactly (Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD'))
    }

    It 'restores the exact manifest and index if commit creation fails' {
        Initialize-FixtureHook -Name 'pre-commit' -Body 'exit 1'
        { Invoke-FixtureRelease -Version '1.1.0' } | Should -Throw '*commit*failed*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:manifestPath)) |
            Should -BeExactly ([Convert]::ToBase64String($script:originalManifest))
        Invoke-FixtureGit -Arguments @('status', '--porcelain') | Should -BeNullOrEmpty
        Invoke-FixtureGit -Arguments @('tag', '--list') | Should -BeNullOrEmpty
        Invoke-FixtureGit -Arguments @('rev-parse', 'HEAD') | Should -BeExactly $script:startingHead
    }

    It 'restores the manifest and removes its temporary package if verification fails' {
        $verification = Join-Path $script:repository 'Build\Test-Release.ps1'
        [IO.File]::WriteAllText($verification, @'
param([string]$OutputDirectory)
$null = New-Item -ItemType Directory -Path $OutputDirectory
[IO.File]::WriteAllText((Join-Path $PSScriptRoot '..\verification-path.txt'), $OutputDirectory)
throw 'verification failure'
'@)
        Save-FixtureChange
        { Invoke-FixtureRelease -Version '1.1.0' } | Should -Throw '*verification failure*'
        $temporaryPackage = [IO.File]::ReadAllText((Join-Path $script:repository 'verification-path.txt'))
        Test-Path -LiteralPath $temporaryPackage | Should -BeFalse
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:manifestPath)) |
            Should -BeExactly ([Convert]::ToBase64String($script:originalManifest))
        Invoke-FixtureGit -Arguments @('tag', '--list') | Should -BeNullOrEmpty
    }

    It 'does not discard externally modified manifest content after failure' {
        [IO.File]::WriteAllText((Join-Path $script:repository 'Build\Test-Release.ps1'), @'
param([string]$OutputDirectory)
[IO.File]::AppendAllText((Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1'), '# external edit')
throw 'verification failure'
'@)
        Save-FixtureChange
        { Invoke-FixtureRelease -Version '1.1.0' } | Should -Throw '*verification failure*'
        [IO.File]::ReadAllText($script:manifestPath) | Should -Match '# external edit'
        Invoke-FixtureGit -Arguments @('tag', '--list') | Should -BeNullOrEmpty
    }

    It 'does not change the checkout or create a tag with WhatIf' {
        & $script:releaseScript -Version '1.1.0' -WhatIf -InformationAction SilentlyContinue
        Invoke-FixtureGit -Arguments @('status', '--porcelain') | Should -BeNullOrEmpty
        Invoke-FixtureGit -Arguments @('tag', '--list') | Should -BeNullOrEmpty
    }
}
