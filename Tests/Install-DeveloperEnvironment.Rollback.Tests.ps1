#Requires -Version 7.0

Describe 'Install-DeveloperEnvironment' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1')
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
        It 'uses the shared transaction to restore a single-instruction copy replacement' {
            $destination = Join-Path $repo 'policy.md'
            [IO.File]::WriteAllText($destination, 'original')
            $before = Get-Snapshot $repo
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
                throw 'shared executor injected failure'
            } -ParameterFilter { $Phase -eq 'AfterCopy' }

            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' `
                -Force -Confirm:$false } | Should -Throw '*shared executor injected failure*'

            Should -Invoke -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint -Times 1 `
                -Exactly -ParameterFilter { $Phase -eq 'AfterCopy' }
            Get-Snapshot $repo | Should -BeExactly $before
            [IO.File]::ReadAllText($destination) | Should -BeExactly 'original'
        }

        It 'reports shared rollback errors through the installer' {
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
                throw 'shared execution failure'
            } -ParameterFilter { $Phase -eq 'AfterCopy' }
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
                throw 'shared rollback failure'
            } -ParameterFilter { $Phase -eq 'BeforeRollback' -and $Path.EndsWith('policy.md') }
            $caught = $null
            try {
                & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' -Confirm:$false
            }
            catch { $caught = $_ }
            $caught.Exception.Message | Should -Match 'shared execution failure'
            $caught.Exception.Message | Should -Match 'Rollback failed.*shared rollback failure'
            (Get-FileHash -LiteralPath (Join-Path $repo 'policy.md')).Hash | Should -BeExactly $sourceHash
        }

        It 'retries committed backup cleanup through the installer' {
            $destination = Join-Path $repo 'policy.md'
            [IO.File]::WriteAllText($destination, 'original')
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
                throw 'injected cleanup failure'
            } -ParameterFilter { $Phase -eq 'BeforeBackupCleanup' }
            $warnings = @()
            & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' `
                -Force -Confirm:$false -WarningVariable warnings
            $tokenMatch = [regex]::Match(($warnings -join ' '), '-Token ([0-9a-f-]{36})')
            $tokenMatch.Success | Should -BeTrue
            $backups = @(Get-ChildItem -LiteralPath $repo -Filter '.developer-environment-*.backup')
            $backups.Count | Should -Be 1
            Remove-CommittedInstallationBackup -Token ([guid]$tokenMatch.Groups[1].Value) -Confirm:$false
            Test-Path -LiteralPath $backups[0].FullName | Should -BeFalse
            (Get-FileHash -LiteralPath $destination).Hash | Should -BeExactly $sourceHash
        }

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

            Mock -ModuleName ConfigurationExecution New-Item {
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
            Should -Invoke -ModuleName ConfigurationExecution New-Item -Times 1 -Exactly -ParameterFilter { $ItemType -eq 'SymbolicLink' }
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
