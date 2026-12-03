#Requires -Version 7.0

Describe 'Install-AgentInstruction' {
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
    Context 'Installation rollback' {
        It 'reports denied symbolic-link creation and restores <Name>' -ForEach @(
            @{ Name = 'a new directory'; Destination = '.github\instructions\'; ExistingDirectory = $false }
            @{ Name = 'an existing directory'; Destination = 'instructions'; ExistingDirectory = $true }
            @{ Name = 'an explicit filename'; Destination = 'instructions\llvm-test-verification.instructions.md'; ExistingDirectory = $false }
            @{ Name = 'a different filename'; Destination = 'instructions\custom.md'; ExistingDirectory = $false }
            @{ Name = 'a path containing spaces'; Destination = 'folder with spaces\custom name.md'; ExistingDirectory = $false }
            @{ Name = 'a directory with Git metacharacters'; Destination = 'folder[ab]\policy.md'; ExistingDirectory = $false }
            @{ Name = 'a filename with Git metacharacters'; Destination = 'policy[ab].md'; ExistingDirectory = $false }
        ) {
            if ($ExistingDirectory) { New-Item -ItemType Directory -Path (Join-Path $repo 'instructions') | Out-Null }
            $sentinel = Join-Path $repo 'pre-existing.txt'
            [IO.File]::WriteAllText($sentinel, 'keep this file')
            if ($ExistingDirectory) {
                [IO.File]::WriteAllText((Join-Path $repo 'instructions\pre-existing.txt'), 'keep this nested file')
            }
            $before = Get-Snapshot $repo

            Mock New-Item {
                if ($ItemType -eq 'SymbolicLink') {
                    throw [System.UnauthorizedAccessException]::new('Access denied by controlled symbolic-link failure.')
                }
                if ($ItemType -ne 'Directory') { throw "Unexpected mocked New-Item operation: $ItemType" }
                [IO.Directory]::CreateDirectory($Path) | Out-Null
            }

            $caught = $null
            try { Invoke-TestInstaller $repo $Destination }
            catch { $caught = $_ }

            $caught | Should -Not -BeNullOrEmpty
            $caught.Exception.Message | Should -Match 'Access denied by controlled symbolic-link failure'
            Should -Invoke New-Item -Times 1 -Exactly -ParameterFilter { $ItemType -eq 'SymbolicLink' }
            Get-Snapshot $repo | Should -BeExactly $before
            [IO.File]::ReadAllText($sentinel) | Should -BeExactly 'keep this file'
            if ($ExistingDirectory) {
                [IO.File]::ReadAllText((Join-Path $repo 'instructions\pre-existing.txt')) |
                    Should -BeExactly 'keep this nested file'
            }
        }
        It 'restores the original bytes after an authorized replacement fails' {
            [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!policy.md`n")
            [IO.File]::WriteAllText((Join-Path $repo 'policy.md'), 'original bytes')
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' -Force -Confirm:$false } |
                Should -Throw '*Git does not ignore*'
            Get-Snapshot $repo | Should -BeExactly $before
            [IO.File]::ReadAllText((Join-Path $repo 'policy.md')) | Should -BeExactly 'original bytes'
        }
        It 'rolls back a newly created <Mode> installation when Git rejects the exclusion' -ForEach @(
            @{ Mode = 'Copy' }
            @{ Mode = 'SymbolicLink' }
        ) {
            if ($Mode -eq 'SymbolicLink' -and -not $linkAvailable) {
                Set-ItResult -Skipped -Because $linkUnavailableReason; return
            }
            [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!new/policy.md`n")
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'new\policy.md' -InstallMode $Mode -Confirm:$false } |
                Should -Throw '*Git does not ignore*'
            Get-Snapshot $repo | Should -BeExactly $before
        }
        It 'rolls back after Git rejects an exclusion' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!policy.md`n")
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'policy.md' } | Should -Throw '*Git does not ignore*'
            Get-Snapshot $repo | Should -BeExactly $before
        }
    }
}
