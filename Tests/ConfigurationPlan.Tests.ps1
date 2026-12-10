#Requires -Version 7.7.1

Describe 'Configuration planning' {
    BeforeAll {
        Get-Module ConfigurationPlan, ConfigurationManifest, ConfigurationReceipt | Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive

        function Write-PlanManifest {
            param([object[]]$Files)
            $manifest = @{
                schemaVersion = 1
                name = 'Example'
                description = 'Example'
                files = $Files
            } | ConvertTo-Json -Depth 5
            [IO.File]::WriteAllText((Join-Path $package 'configuration.json'), $manifest)
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $script:caseDirectory = $fixture.CaseDirectory
        $script:repo = $fixture.Repository
        $script:packageRoot = Join-Path $caseDirectory 'packages'
        $script:package = Join-Path $packageRoot 'example'
        New-Item -ItemType Directory -Path $package -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'one')
        [IO.File]::WriteAllText((Join-Path $package 'two.txt'), 'two')
        Write-PlanManifest @(
            @{ source = 'one.txt'; destination = 'nested/one.txt' }
            @{ source = 'two.txt'; destination = 'nested/deep/two.txt'; installMode = 'SymbolicLink' }
        )
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $caseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'plans mixed files, directories, and exclusions without modifying the project' {
        $before = Get-Snapshot $repo
        $plan = New-ConfigurationPlan -ProjectPath $repo -ConfigurationRoot $packageRoot -Configuration Example
        $plan.Entries.Count | Should -Be 2
        $plan.Entries[0].Action | Should -BeExactly 'CreateCopy'
        $plan.Entries[1].Action | Should -BeExactly 'CreateSymbolicLink'
        $plan.Directories | Should -Contain (Join-Path $repo 'nested')
        $plan.Directories | Should -Contain (Join-Path $repo 'nested\deep')
        $plan.NewExcludePatterns | Should -Contain '/nested/one.txt'
        $plan.NewExcludePatterns | Should -Contain '/nested/deep/two.txt'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rejects a conflicting later file without changing earlier destinations' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested\deep') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo 'nested\deep\two.txt'), 'unrelated')
        $before = Get-Snapshot $repo
        { New-ConfigurationPlan $repo $packageRoot Example } | Should -Throw '*cannot be replaced*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'marks an explicitly authorized regular-file to link transition' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested\deep') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo 'nested\deep\two.txt'), 'original')
        $before = Get-Snapshot $repo
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $plan.Entries[1].Action | Should -BeExactly 'ReplaceWithSymbolicLink'
        [Text.Encoding]::UTF8.GetString($plan.Entries[1].OriginalBytes) | Should -BeExactly 'original'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'allows destination names that share a prefix without being ancestors' {
        Write-PlanManifest @(
            @{ source = 'one.txt'; destination = 'docs/guide' }
            @{ source = 'two.txt'; destination = 'docs/guide-old' }
        )

        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $plan.Entries.Count | Should -Be 2
        @($plan.Entries.RelativePath) | Should -Contain (Join-Path 'docs' 'guide')
        @($plan.Entries.RelativePath) | Should -Contain (Join-Path 'docs' 'guide-old')
    }

    It 'classifies identical and different copies without granting implicit replacement' {
        Write-PlanManifest @(@{ source = 'one.txt'; destination = 'one.txt' })
        [IO.File]::WriteAllText((Join-Path $repo 'one.txt'), 'one')
        (New-ConfigurationPlan $repo $packageRoot Example).Entries[0].Action | Should -BeExactly 'Unchanged'
        [IO.File]::WriteAllText((Join-Path $repo 'one.txt'), 'old')
        $before = Get-Snapshot $repo
        { New-ConfigurationPlan $repo $packageRoot Example } | Should -Throw '*-Force*'
        (New-ConfigurationPlan $repo $packageRoot Example -Force).Entries[0].Action | Should -BeExactly 'ReplaceCopy'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'does not schedule an existing exclusion twice or include opt-out entries' {
        Write-PlanManifest @(
            @{ source = 'one.txt'; destination = 'one.txt' }
            @{ source = 'two.txt'; destination = 'two.txt'; excludeFromGit = $false }
        )
        [IO.File]::AppendAllText((Get-TestExclude $repo), "`n/one.txt`n")
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $plan.NewExcludePatterns.Count | Should -Be 0
    }

    It 'rejects tracked files even with Force' {
        Write-PlanManifest @(@{ source = 'one.txt'; destination = 'one.txt' })
        [IO.File]::WriteAllText((Join-Path $repo 'one.txt'), 'tracked')
        & git -C $repo add -- 'one.txt'
        if ($LASTEXITCODE -ne 0) { throw 'git add failed' }
        $before = Get-Snapshot $repo
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*tracked by Git*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rejects a junction in a destination parent' {
        if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Junctions are Windows-specific.'; return }
        $outside = Join-Path $caseDirectory 'outside'
        New-Item -ItemType Directory -Path $outside | Out-Null
        Initialize-TestJunctionFixture -Path (Join-Path $repo 'nested') -Target $outside
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*reparse point*'
        @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
    }

    It 'never replaces an existing symbolic link, even with Force' {
        if (-not $script:suite.LinkAvailable) {
            Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason
            return
        }
        Write-PlanManifest @(@{ source = 'one.txt'; destination = 'protected.txt' })
        $target = Join-Path $caseDirectory 'user-file.txt'
        [IO.File]::WriteAllText($target, 'user data')
        $destination = Join-Path $repo 'protected.txt'
        Initialize-TestSymbolicLinkFixture -Path $destination -Target $target
        { New-ConfigurationPlan $repo $packageRoot Example -Force } |
            Should -Throw '*Copy destination is not a regular file*'
        (Get-Item -LiteralPath $destination -Force).LinkType | Should -BeExactly 'SymbolicLink'
        [IO.File]::ReadAllText($target) | Should -BeExactly 'user data'
    }
}
