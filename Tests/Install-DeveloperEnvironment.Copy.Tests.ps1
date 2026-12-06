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
    Context 'Copy installation' {
        It 'refuses a locked existing file even with Force' {
            $destination = Join-Path $repo 'existing.md'
            [IO.File]::WriteAllText($destination, 'original')
            $before = Get-Snapshot $repo
            $lock = [IO.File]::Open($destination, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            try {
                { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Force -Confirm:$false } |
                    Should -Throw
            }
            finally { $lock.Dispose() }
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'refuses a read-only existing file even with Force' {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Read-only attributes are Windows-specific.'; return }
            $destination = Join-Path $repo 'existing.md'
            [IO.File]::WriteAllText($destination, 'original')
            $attributes = [IO.File]::GetAttributes($destination)
            [IO.File]::SetAttributes($destination, $attributes -bor [IO.FileAttributes]::ReadOnly)
            try {
                $before = Get-Snapshot $repo
                { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Force -Confirm:$false } |
                    Should -Throw
                Get-Snapshot $repo | Should -BeExactly $before
            }
            finally { [IO.File]::SetAttributes($destination, $attributes) }
        }

        It 'installs a regular file in <Mode> mode and excludes its literal path' -ForEach @(
            @{ Mode = 'default'; Explicit = $false }
            @{ Mode = 'explicit Copy'; Explicit = $true }
        ) {
            $parameters = @{
                ProjectPath = $repo
                InstructionFile = $source
                Destination = 'folder [ab] with spaces\custom policy.md'
                Confirm = $false
            }
            if ($Explicit) { $parameters.InstallMode = 'Copy' }
            & $installer @parameters
            $path = Join-Path $repo 'folder [ab] with spaces\custom policy.md'
            $item = Get-Item -LiteralPath $path -Force
            $item.LinkType | Should -BeNullOrEmpty
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) | Should -Be 0
            (Get-FileHash -LiteralPath $path).Hash | Should -BeExactly $sourceHash
            @(Get-Content -LiteralPath (Get-TestExclude $repo) |
                Where-Object { $_ -ceq '/folder\ \[ab\]\ with\ spaces/custom\ policy.md' }).Count | Should -Be 1
            & git -C $repo check-ignore --quiet -- 'folder [ab] with spaces/custom policy.md'
            $LASTEXITCODE | Should -Be 0
            $before = Get-Snapshot $repo
            & $installer @parameters
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'accepts an existing identical regular file and excludes it' {
            $destination = Join-Path $repo 'existing.md'
            [IO.File]::Copy($source, $destination)
            & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Confirm:$false
            (Get-FileHash -LiteralPath $destination).Hash | Should -BeExactly $sourceHash
            @(Get-Content -LiteralPath (Get-TestExclude $repo) | Where-Object { $_ -ceq '/existing.md' }).Count | Should -Be 1
            & git -C $repo check-ignore --quiet -- 'existing.md'
            $LASTEXITCODE | Should -Be 0
        }

        It 'copies into a new directory using the source filename' {
            & $installer -ProjectPath $repo -InstructionFile $source -Destination 'instructions\' -Confirm:$false
            $destination = Join-Path $repo 'instructions\llvm-test-verification.instructions.md'
            (Get-Item -LiteralPath $destination).LinkType | Should -BeNullOrEmpty
            (Get-FileHash -LiteralPath $destination).Hash | Should -BeExactly $sourceHash
        }

        It 'updates an installed copy after its source changes when authorized' {
            $testSource = Join-Path $caseDirectory 'source.md'
            [IO.File]::WriteAllText($testSource, 'first version')
            & $installer -ProjectPath $repo -InstructionFile $testSource -Destination 'policy.md' -Confirm:$false
            [IO.File]::WriteAllText($testSource, 'second version')
            { & $installer -ProjectPath $repo -InstructionFile $testSource -Destination 'policy.md' -Confirm:$false } |
                Should -Throw '*-Force*'
            & $installer -ProjectPath $repo -InstructionFile $testSource -Destination 'policy.md' -Force -Confirm:$false
            [IO.File]::ReadAllText((Join-Path $repo 'policy.md')) | Should -BeExactly 'second version'
        }

        It 'refuses a different file without replacement authorization' {
            [IO.File]::WriteAllText((Join-Path $repo 'existing.md'), 'original')
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Confirm:$false } |
                Should -Throw '*-Force*'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'replaces a different regular file only with explicit authorization' {
            $destination = Join-Path $repo 'existing.md'
            [IO.File]::WriteAllText($destination, 'original')
            & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Force -Confirm:$false
            (Get-FileHash -LiteralPath $destination).Hash | Should -BeExactly $sourceHash
            (Get-Item -LiteralPath $destination -Force).LinkType | Should -BeNullOrEmpty
            & git -C $repo check-ignore --quiet -- 'existing.md'
            $LASTEXITCODE | Should -Be 0
        }

        It 'previews an authorized replacement without changing the existing file' {
            [IO.File]::WriteAllText((Join-Path $repo 'existing.md'), 'original')
            $before = Get-Snapshot $repo
            & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Force -WhatIf
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'copies and accepts an empty source file' {
            $emptySource = Join-Path $caseDirectory 'empty.md'
            [IO.File]::WriteAllBytes($emptySource, [byte[]]@())
            & $installer -ProjectPath $repo -InstructionFile $emptySource -Destination 'empty.md' -Confirm:$false
            & $installer -ProjectPath $repo -InstructionFile $emptySource -Destination 'empty.md' -Confirm:$false
            (Get-Item -LiteralPath (Join-Path $repo 'empty.md')).Length | Should -Be 0
        }

        It 'does not replace a symbolic link even with Force' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            Initialize-TestSymbolicLinkFixture -Path (Join-Path $repo 'existing.md') -Target $source
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Force -Confirm:$false } |
                Should -Throw '*not a regular file*'
            Get-Snapshot $repo | Should -BeExactly $before
        }



        It 'keeps a pre-existing identical file when Git rejects the exclusion' {
            [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!policy.md`n")
            [IO.File]::Copy($source, (Join-Path $repo 'policy.md'))
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' -Confirm:$false } |
                Should -Throw '*Git does not ignore*'
            Get-Snapshot $repo | Should -BeExactly $before
        }
    }
        It 'rejects a broken symbolic-link destination in Copy mode with Force' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            $destination = Join-Path $repo 'broken-copy.md'
            $missingTarget = Join-Path $caseDirectory 'missing-copy-target.md'
            Initialize-TestSymbolicLinkFixture -Path $destination -Target $missingTarget
            $before = Get-Snapshot $repo

            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'broken-copy.md' `
                -InstallMode Copy -Force -Confirm:$false } | Should -Throw '*not a regular file*'

            Get-Snapshot $repo | Should -BeExactly $before
            $item = Get-Item -LiteralPath $destination -Force
            $item.LinkType | Should -Be 'SymbolicLink'
            [IO.Path]::GetFullPath([string]$item.Target) | Should -BeExactly $missingTarget
            [IO.File]::Exists($missingTarget) | Should -BeFalse
        }
}
