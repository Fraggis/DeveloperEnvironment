#Requires -Version 7.7.1

Describe 'Read-only engineering preflight' -Tag 'Windows' -Skip:(-not $IsWindows) {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers/InstallerTestHelpers.ps1')
        $suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        Import-Module (Join-Path $PSScriptRoot '../DeveloperEnvironment.psd1') -Force

        function Invoke-PreflightFixtureGit {
            param([string]$Root, [string[]]$Arguments)

            & git -C $Root @Arguments
            if ($LASTEXITCODE -ne 0) { throw "Git fixture command failed: $Arguments" }
        }
    }

    AfterAll {
        Remove-Module DeveloperEnvironment -ErrorAction SilentlyContinue
        Complete-InstallerTestSuite -Suite $suite
    }

    BeforeEach {
        $case = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $collection = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $previousLocalAppData = $env:LOCALAPPDATA
        $previousUserProfile = $env:USERPROFILE
        $env:LOCALAPPDATA = Join-Path $case.CaseDirectory 'local'
        $env:USERPROFILE = Join-Path $case.CaseDirectory 'profile'
        $null = [IO.Directory]::CreateDirectory($env:LOCALAPPDATA)
        $null = [IO.Directory]::CreateDirectory($env:USERPROFILE)
        foreach ($root in @($case.Repository, $collection.Repository)) {
            Invoke-PreflightFixtureGit $root @('config', 'user.name', 'Fixture')
            Invoke-PreflightFixtureGit $root @('config', 'user.email', 'fixture@example.invalid')
            Invoke-PreflightFixtureGit $root @('commit', '--allow-empty', '-qm', 'initial')
        }
        $origin = 'https://example.invalid/configurations.git'
        Invoke-PreflightFixtureGit $collection.Repository @('remote', 'add', 'origin', $origin)
        $package = Join-Path $collection.Repository 'Example'
        $null = [IO.Directory]::CreateDirectory($package)
        $payload = Join-Path $package 'source.txt'
        [IO.File]::WriteAllText($payload, 'initial payload')
        [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), (@{
            name = 'Example'; description = 'Fixture project package'
            files = @(@{ source = 'source.txt'; destination = 'managed.txt'; installMode = 'Copy' })
        } | ConvertTo-Json -Depth 5))
        Invoke-PreflightFixtureGit $collection.Repository @('add', '--all')
        Invoke-PreflightFixtureGit $collection.Repository @('commit', '-qm', 'add fixture package')
        $install = @{
            ProjectPath = $case.Repository; ConfigurationRoot = $collection.Repository
            Configuration = 'Example'; Confirm = $false; InformationAction = 'SilentlyContinue'
        }
        $preflight = @{
            ProjectPath = $case.Repository; ConfigurationRoot = $collection.Repository
            SourceRepository = $origin
            SourceRevision = Invoke-PreflightFixtureGit $collection.Repository @('rev-parse', 'HEAD')
        }
    }

    AfterEach {
        $env:LOCALAPPDATA = $previousLocalAppData
        $env:USERPROFILE = $previousUserProfile
    }

    It 'reports an unmanaged worktree without treating discovery as a client observation' {
        $record = Get-DEEngineeringPreflight @preflight
        $record.status | Should -BeExactly 'not-managed'
        $record.clientDiscovery | Should -BeExactly 'not-observed'
        $record.roleDispatch | Should -BeExactly 'not-observed'
        $record.executionCapabilities | Should -BeExactly 'not-observed'
        $record.scope.worktree | Should -Be (Resolve-Path -LiteralPath $case.Repository).Path
    }

    It 'rejects a dirty source and a stale approved revision without exposing diagnostics in the portable record' {
        [IO.File]::WriteAllText($payload, 'new payload')
        $dirty = Get-DEEngineeringPreflight @preflight -Portable
        $dirty.status | Should -BeExactly 'unavailable'
        $dirty.checks[0].PSObject.Properties.Name | Should -Be @('check', 'status')

        Invoke-PreflightFixtureGit $collection.Repository @('add', '--all')
        Invoke-PreflightFixtureGit $collection.Repository @('commit', '-qm', 'new payload')
        $stale = Get-DEEngineeringPreflight @preflight
        $stale.status | Should -BeExactly 'unavailable'
        $stale.checks[0].diagnostic | Should -Match 'HEAD'
    }

    It 'reports a no-op and a source update without writing destination or receipt bytes' {
        Install-DEConfiguration @install
        $current = Get-DEEngineeringPreflight @preflight
        $current.status | Should -BeExactly 'up-to-date'
        $receipt = $current.checks | Where-Object check -eq 'project-package'
        $current.portable.observationId | Should -BeExactly $current.observationId
        $current.portable.projection | Should -BeExactly 'portable'
        ($current.portable | ConvertTo-Json -Depth 10) | Should -Not -Match 'Example|managed.txt|receiptPath'
        $snapshot = Get-Snapshot $case.Repository

        [IO.File]::WriteAllText($payload, 'new payload')
        Invoke-PreflightFixtureGit $collection.Repository @('add', '--all')
        Invoke-PreflightFixtureGit $collection.Repository @('commit', '-qm', 'update fixture payload')
        $preflight.SourceRevision = Invoke-PreflightFixtureGit $collection.Repository @('rev-parse', 'HEAD')
        $updated = Get-DEEngineeringPreflight @preflight
        $updated.status | Should -BeExactly 'update-required'
        $updatedPackage = $updated.checks | Where-Object check -eq 'project-package'
        $updatedPackage.files[0].action | Should -BeExactly 'ReplaceCopy'
        (Get-FileHash -LiteralPath $receipt.receiptPath).Hash | Should -Be $receipt.receiptHash
        Get-Snapshot $case.Repository | Should -BeExactly $snapshot
    }

    It 'reports divergent receipt-owned bytes as conflict' {
        Install-DEConfiguration @install
        [IO.File]::WriteAllText((Join-Path $case.Repository 'managed.txt'), 'local divergent bytes')
        (Get-DEEngineeringPreflight @preflight).status | Should -BeExactly 'conflict'
    }

    It 'distinguishes an explicitly installed user package from a missing relevant user receipt' {
        $userPackage = Join-Path $collection.Repository 'Shared'
        $null = [IO.Directory]::CreateDirectory($userPackage)
        [IO.File]::WriteAllText((Join-Path $userPackage 'source.txt'), 'shared')
        [IO.File]::WriteAllText((Join-Path $userPackage 'manifest.json'), (@{
            name = 'Shared'; description = 'Fixture user package'; scope = 'user'
            files = @(@{ source = 'source.txt'; destination = 'shared.txt' })
        } | ConvertTo-Json -Depth 5))
        Invoke-PreflightFixtureGit $collection.Repository @('add', '--all')
        Invoke-PreflightFixtureGit $collection.Repository @('commit', '-qm', 'add user package')
        $preflight.SourceRevision = Invoke-PreflightFixtureGit $collection.Repository @('rev-parse', 'HEAD')

        (Get-DEEngineeringPreflight @preflight -UserConfiguration Shared).status | Should -BeExactly 'unavailable'
        Install-DEConfiguration -ConfigurationRoot $collection.Repository -Configuration Shared `
            -Confirm:$false -InformationAction SilentlyContinue
        $record = Get-DEEngineeringPreflight @preflight -UserConfiguration Shared
        $record.status | Should -BeExactly 'up-to-date'
        ($record.checks | Where-Object check -eq 'user-package').dependencies[0].explicit | Should -BeTrue
    }

    It 'blocks <scenario> in the recorded project user-dependency graph' -TestCases @(
        @{ Scenario = 'stale holder ownership'; DropDependencies = $true; Check = 'project-user-ownership'; Status = 'unavailable' }
        @{ Scenario = 'colliding new mappings'; DropDependencies = $false; Check = 'user-package'; Status = 'conflict' }
    ) {
        param($Scenario, $DropDependencies, $Check, $Status)

        $userNames = @('SharedA', 'SharedB')
        $projectManifestPath = Join-Path $package 'manifest.json'
        $projectManifest = Get-Content -LiteralPath $projectManifestPath -Raw | ConvertFrom-Json -AsHashtable
        $projectManifest.dependencies = @($userNames | ForEach-Object { @{ package = $_ } })
        $projectManifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $projectManifestPath
        foreach ($name in $userNames) {
            $userPackage = Join-Path $collection.Repository $name
            $null = [IO.Directory]::CreateDirectory($userPackage)
            [IO.File]::WriteAllText((Join-Path $userPackage 'source.txt'), $name)
            @{
                name = $name; description = 'Fixture user dependency'; scope = 'user'
                files = @(@{ source = 'source.txt'; destination = "$name.txt" })
            } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $userPackage 'manifest.json')
        }
        Invoke-PreflightFixtureGit $collection.Repository @('add', '--all')
        Invoke-PreflightFixtureGit $collection.Repository @('commit', '-qm', 'add shared dependencies')
        Install-DEConfiguration @install
        $preflight.SourceRevision = Invoke-PreflightFixtureGit $collection.Repository @('rev-parse', 'HEAD')
        (Get-DEEngineeringPreflight @preflight).status | Should -BeExactly 'up-to-date'

        if ($DropDependencies) {
            $projectManifest.Remove('dependencies')
            $projectManifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $projectManifestPath
        }
        else {
            foreach ($name in $userNames) {
                $manifestPath = Join-Path $collection.Repository "$name/manifest.json"
                $userManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json -AsHashtable
                $userManifest.files += @{ source = 'source.txt'; destination = 'collision.txt' }
                $userManifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath
            }
        }
        Invoke-PreflightFixtureGit $collection.Repository @('add', '--all')
        Invoke-PreflightFixtureGit $collection.Repository @('commit', '-qm', 'change shared dependency graph')
        $preflight.SourceRevision = Invoke-PreflightFixtureGit $collection.Repository @('rev-parse', 'HEAD')
        $record = Get-DEEngineeringPreflight @preflight
        $record.status | Should -BeExactly $Status -Because $Scenario
        ($record.checks | Where-Object check -eq $Check).status | Should -BeExactly $Status
        Join-Path $env:USERPROFILE 'collision.txt' | Should -Not -Exist
    }
}
