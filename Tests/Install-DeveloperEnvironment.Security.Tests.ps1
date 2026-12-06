#Requires -Version 7.0

Describe 'Install-DeveloperEnvironment' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:installerTestSuite = Initialize-InstallerTestSuite -TestsDirectory $PSScriptRoot -TestDrive $TestDrive
        Set-Variable -Scope Script -Name installer -Value $script:installerTestSuite.Installer
        Set-Variable -Scope Script -Name source -Value $script:installerTestSuite.Source
        Set-Variable -Scope Script -Name sourceHash -Value $script:installerTestSuite.SourceHash
        Set-Variable -Scope Script -Name linkAvailable -Value $script:installerTestSuite.LinkAvailable
        Set-Variable -Scope Script -Name linkUnavailableReason -Value $script:installerTestSuite.LinkUnavailableReason
    }

    BeforeEach {
        $testRepository = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        Set-Variable -Scope Script -Name caseDirectory -Value $testRepository.CaseDirectory
        Set-Variable -Scope Script -Name repo -Value $testRepository.Repository
    }

    AfterEach {
        Complete-TestRepositoryFixture -CaseDirectory $caseDirectory
    }

    AfterAll {
        Complete-InstallerTestSuite -Suite $script:installerTestSuite
    }
    Context 'Destination containment' {
        It 'rejects traversal in <Mode> mode without changes' -ForEach @(
            @{ Mode = 'Copy' }
            @{ Mode = 'SymbolicLink' }
        ) {
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination '..\outside.md' -InstallMode $Mode -Confirm:$false } |
                Should -Throw '*inside the target repository*'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'rejects a junction in <Mode> mode without changes' -ForEach @(
            @{ Mode = 'Copy' }
            @{ Mode = 'SymbolicLink' }
        ) {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Junctions are a Windows-specific fixture.'; return }
            $outside = Join-Path $caseDirectory 'outside'
            New-Item -ItemType Directory -Path $outside | Out-Null
            Initialize-TestJunctionFixture -Path (Join-Path $repo 'redirect') -Target $outside
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'redirect\policy.md' -InstallMode $Mode -Confirm:$false } |
                Should -Throw '*reparse point*'
            Get-Snapshot $repo | Should -BeExactly $before
            @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
        }

        It 'rejects parent traversal without changes' {
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo '..\outside.md' } | Should -Throw '*inside the target repository*'
            Get-Snapshot $repo | Should -BeExactly $before
            Test-Path -LiteralPath (Join-Path $caseDirectory 'outside.md') | Should -BeFalse
        }

        It 'rejects an absolute destination without changes' {
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo (Join-Path $caseDirectory 'absolute.md') } | Should -Throw '*must be relative*'
            Get-Snapshot $repo | Should -BeExactly $before
            Test-Path -LiteralPath (Join-Path $caseDirectory 'absolute.md') | Should -BeFalse
        }

        It 'rejects a junction to a directory outside the repository' {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Junctions are a Windows-specific fixture.'; return }
            $outside = Join-Path $caseDirectory 'outside'
            New-Item -ItemType Directory -Path $outside | Out-Null
            Initialize-TestJunctionFixture -Path (Join-Path $repo 'redirect') -Target $outside
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'redirect\nested\escaped.md' } | Should -Throw '*reparse point*'
            { Invoke-TestInstaller $repo 'redirect\' } | Should -Throw '*reparse point*'
            Get-Snapshot $repo | Should -BeExactly $before
            @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
        }

        It 'rejects a directory symlink to a directory outside the repository' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            $outside = Join-Path $caseDirectory 'outside'
            New-Item -ItemType Directory -Path $outside | Out-Null
            Initialize-TestSymbolicLinkFixture -Path (Join-Path $repo 'redirect') -Target $outside
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'redirect\nested\escaped.md' } | Should -Throw '*reparse point*'
            Get-Snapshot $repo | Should -BeExactly $before
            @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
        }
    }
}
