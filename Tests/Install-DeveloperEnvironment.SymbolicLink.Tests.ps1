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
    Context 'Destination installation' {
        It 'installs <Name> at the requested path and excludes it' -ForEach @(
            @{ Name = 'a new directory'; Destination = '.github\instructions\'; Relative = '.github\instructions\llvm-test-verification.instructions.md'; Pattern = '/.github/instructions/llvm-test-verification.instructions.md'; ExistingDirectory = $false }
            @{ Name = 'an existing directory'; Destination = 'instructions'; Relative = 'instructions\llvm-test-verification.instructions.md'; Pattern = '/instructions/llvm-test-verification.instructions.md'; ExistingDirectory = $true }
            @{ Name = 'an explicit filename'; Destination = 'instructions\llvm-test-verification.instructions.md'; Relative = 'instructions\llvm-test-verification.instructions.md'; Pattern = '/instructions/llvm-test-verification.instructions.md'; ExistingDirectory = $false }
            @{ Name = 'a different filename'; Destination = 'instructions\custom.md'; Relative = 'instructions\custom.md'; Pattern = '/instructions/custom.md'; ExistingDirectory = $false }
            @{ Name = 'a path containing spaces'; Destination = 'folder with spaces\custom name.md'; Relative = 'folder with spaces\custom name.md'; Pattern = '/folder\ with\ spaces/custom\ name.md'; ExistingDirectory = $false }
            @{ Name = 'a directory with Git metacharacters'; Destination = 'folder[ab]\policy.md'; Relative = 'folder[ab]\policy.md'; Pattern = '/folder\[ab\]/policy.md'; ExistingDirectory = $false }
            @{ Name = 'a filename with Git metacharacters'; Destination = 'policy[ab].md'; Relative = 'policy[ab].md'; Pattern = '/policy\[ab\].md'; ExistingDirectory = $false }
        ) {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            if ($ExistingDirectory) { New-Item -ItemType Directory -Path (Join-Path $repo 'instructions') | Out-Null }

            Invoke-TestInstaller $repo $Destination

            $item = Get-Item -LiteralPath (Join-Path $repo $Relative) -Force
            $item.LinkType | Should -Be 'SymbolicLink'
            $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
            [string]::Equals([IO.Path]::GetFullPath([string]$item.Target), $source, $comparison) | Should -BeTrue
            @(Get-Content -LiteralPath (Get-TestExclude $repo) | Where-Object { $_ -ceq $Pattern }).Count | Should -Be 1
            & git -C $repo check-ignore --quiet -- ($Relative -replace '\\', '/')
            $LASTEXITCODE | Should -Be 0
            @(& git -C $repo status --porcelain=v1 --untracked-files=all).Count | Should -Be 0

            if ($Name -eq 'a filename with Git metacharacters') {
                [IO.File]::WriteAllText((Join-Path $repo 'policya.md'), 'unrelated')
                & git -C $repo check-ignore --quiet -- 'policya.md'
                $LASTEXITCODE | Should -Be 1
            }
        }



        It 'is idempotent on repeated installation' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            $destination = '.github\instructions\'
            $relative = '.github\instructions\llvm-test-verification.instructions.md'
            Invoke-TestInstaller $repo $destination
            $before = Get-Snapshot $repo
            Invoke-TestInstaller $repo $destination
            Get-Snapshot $repo | Should -BeExactly $before
            $item = Get-Item -LiteralPath (Join-Path $repo $relative) -Force
            $item.LinkType | Should -Be 'SymbolicLink'
            [string]::Equals([IO.Path]::GetFullPath([string]$item.Target), $source,
                $(if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal })) | Should -BeTrue
            @(Get-Content -LiteralPath (Get-TestExclude $repo) |
                Where-Object { $_ -ceq '/.github/instructions/llvm-test-verification.instructions.md' }).Count | Should -Be 1
            & git -C $repo check-ignore --quiet -- ($relative -replace '\\', '/')
            $LASTEXITCODE | Should -Be 0
            @(& git -C $repo status --porcelain=v1 --untracked-files=all).Count | Should -Be 0
        }

        It 'refuses an existing ordinary file without changing it or Git state' {
            [IO.File]::WriteAllText((Join-Path $repo 'occupied.md'), 'original')
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'occupied.md' `
                -InstallMode SymbolicLink -Force -Confirm:$false } | Should -Throw '*not a symbolic link*'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'refuses a link to a different file without changing it or Git state' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            $other = Join-Path $caseDirectory 'other.md'
            [IO.File]::WriteAllText($other, 'other')
            Initialize-TestSymbolicLinkFixture -Path (Join-Path $repo 'occupied.md') -Target $other
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'occupied.md' `
                -InstallMode SymbolicLink -Force -Confirm:$false } | Should -Throw '*different file*'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'detects a broken link without changing it or Git state' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            Initialize-TestSymbolicLinkFixture -Path (Join-Path $repo 'broken.md') -Target (Join-Path $caseDirectory 'missing.md')
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'broken.md' } | Should -Throw '*target is unavailable*'
            Get-Snapshot $repo | Should -BeExactly $before
        }



        It 'accepts an existing correct symbolic link and excludes it once' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            Initialize-TestSymbolicLinkFixture -Path (Join-Path $repo 'correct.md') -Target $source
            Invoke-TestInstaller $repo 'correct.md'
            $item = Get-Item -LiteralPath (Join-Path $repo 'correct.md') -Force
            $item.LinkType | Should -Be 'SymbolicLink'
            [string]::Equals([IO.Path]::GetFullPath([string]$item.Target), $source,
                $(if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal })) | Should -BeTrue
            @(Get-Content -LiteralPath (Get-TestExclude $repo) | Where-Object { $_ -ceq '/correct.md' }).Count | Should -Be 1
            & git -C $repo check-ignore --quiet -- 'correct.md'
            $LASTEXITCODE | Should -Be 0
            @(& git -C $repo status --porcelain=v1 --untracked-files=all).Count | Should -Be 0
        }
    }
}
