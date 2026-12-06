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
    Context 'Git exclusions and failures' {
        It 'rejects a directory at the exclusion path before creating directories' {
            $exclude = Get-TestExclude $repo
            Remove-Item -LiteralPath $exclude
            New-Item -ItemType Directory -Path $exclude | Out-Null
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'new\nested\policy.md' } | Should -Throw '*exclude path is not a regular file*'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'fails on a locked exclusion without partial installation' {
            $exclude = Get-TestExclude $repo
            $before = Get-Snapshot $repo
            $lock = [IO.File]::Open($exclude, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $caught = $null
            try {
                try { Invoke-TestInstaller $repo 'new\nested\policy.md' }
                catch { $caught = $_ }
            }
            finally { $lock.Dispose() }
            $caught | Should -Not -BeNullOrEmpty
            $caught.Exception.Message | Should -Match 'used by another process|being used|access'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'fails on a read-only exclusion without partial installation' {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'This read-only file attribute test is Windows-specific.'; return }
            $exclude = Get-TestExclude $repo
            $attributes = [IO.File]::GetAttributes($exclude)
            [IO.File]::SetAttributes($exclude, $attributes -bor [IO.FileAttributes]::ReadOnly)
            try {
                $before = Get-Snapshot $repo
                $caught = $null
                try { Invoke-TestInstaller $repo 'new\nested\policy.md' }
                catch { $caught = $_ }
                $caught | Should -Not -BeNullOrEmpty
                $caught.Exception.Message | Should -Match 'access|denied|read.only'
                Get-Snapshot $repo | Should -BeExactly $before
            }
            finally { [IO.File]::SetAttributes($exclude, $attributes) }
        }

        It 'produces a Git pattern for literal <Literal> without ignoring <Other>' -ForEach @(
            @{ Literal = 'policy[ab].md'; Other = 'policya.md'; Pattern = '/policy\[ab\].md' }
            @{ Literal = 'policy*.md'; Other = 'policy-extra.md'; Pattern = '/policy\*.md' }
            @{ Literal = 'question?.md'; Other = 'question1.md'; Pattern = '/question\?.md' }
            @{ Literal = 'folder with spaces\file[1].md'; Other = 'folder with spaces\file1.md'; Pattern = '/folder\ with\ spaces/file\[1\].md' }
            @{ Literal = '#policy.md'; Other = 'other.md'; Pattern = '/#policy.md' }
            @{ Literal = '!policy.md'; Other = 'other.md'; Pattern = '/!policy.md' }
        ) {
            $before = Get-Snapshot $repo
            $exclude = Get-TestExclude $repo
            $pwsh = (Get-Process -Id $PID).Path
            $preview = & $pwsh -NoProfile -NonInteractive -File $installer -ProjectPath $repo `
                -InstructionFile $source -Destination $Literal -WhatIf 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0
            Get-Snapshot $repo | Should -BeExactly $before
            $match = [regex]::Match($preview, 'Add exclusion (?<pattern>.*?) to ' + [regex]::Escape($exclude))
            $match.Success | Should -BeTrue
            $match.Groups['pattern'].Value | Should -BeExactly $Pattern
            Add-Content -LiteralPath $exclude -Value $match.Groups['pattern'].Value -Encoding utf8NoBOM
            & git -C $repo check-ignore --quiet --no-index -- ($Literal -replace '\\', '/')
            $LASTEXITCODE | Should -Be 0
            & git -C $repo check-ignore --quiet --no-index -- ($Other -replace '\\', '/')
            $LASTEXITCODE | Should -Be 1
            @(Get-Content -LiteralPath $exclude | Where-Object { $_ -ceq $Pattern }).Count | Should -Be 1
            @(& git -C $repo status --porcelain=v1 --untracked-files=all).Count | Should -Be 0
        }


    }
    Context 'Linked Git worktrees' {
        BeforeEach {
            $worktree = Join-Path $caseDirectory 'linked-worktree'
            & git -C $repo worktree add --quiet --orphan -b test-worktree $worktree
            if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        }

        It 'previews the shared Git-resolved exclusion without changes' {
            (Get-TestExclude $repo) | Should -BeExactly (Get-TestExclude $worktree)
            $before = Get-Snapshot $worktree
            $pwsh = (Get-Process -Id $PID).Path
            $preview = & $pwsh -NoProfile -NonInteractive -File $installer -ProjectPath $worktree `
                -InstructionFile $source -Destination 'instructions\worktree.md' -WhatIf 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0
            $preview | Should -Match ([regex]::Escape((Get-TestExclude $worktree)))
            Get-Snapshot $worktree | Should -BeExactly $before
        }

        It 'installs the link and uses the shared exclusion for both worktrees' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            (Get-TestExclude $repo) | Should -BeExactly (Get-TestExclude $worktree)
            Invoke-TestInstaller $worktree 'instructions\worktree.md'
            $item = Get-Item -LiteralPath (Join-Path $worktree 'instructions\worktree.md') -Force
            $item.LinkType | Should -Be 'SymbolicLink'
            [string]::Equals([IO.Path]::GetFullPath([string]$item.Target), $source,
                $(if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal })) | Should -BeTrue
            @(Get-Content -LiteralPath (Get-TestExclude $worktree) | Where-Object { $_ -ceq '/instructions/worktree.md' }).Count | Should -Be 1
            & git -C $worktree check-ignore --quiet -- 'instructions/worktree.md'
            $LASTEXITCODE | Should -Be 0
            @(& git -C $worktree status --porcelain=v1 --untracked-files=all).Count | Should -Be 0
            & git -C $repo check-ignore --quiet -- 'instructions/worktree.md'
            $LASTEXITCODE | Should -Be 0
        }

        It 'installs a copy and uses the shared exclusion for both worktrees' {
            (Get-TestExclude $repo) | Should -BeExactly (Get-TestExclude $worktree)
            & $installer -ProjectPath $worktree -InstructionFile $source -Destination 'instructions\worktree.md' -Confirm:$false
            $item = Get-Item -LiteralPath (Join-Path $worktree 'instructions\worktree.md') -Force
            $item.LinkType | Should -BeNullOrEmpty
            (Get-FileHash -LiteralPath $item.FullName).Hash | Should -BeExactly $sourceHash
            @(Get-Content -LiteralPath (Get-TestExclude $worktree) | Where-Object { $_ -ceq '/instructions/worktree.md' }).Count | Should -Be 1
            & git -C $worktree check-ignore --quiet -- 'instructions/worktree.md'
            $LASTEXITCODE | Should -Be 0
            & git -C $repo check-ignore --quiet -- 'instructions/worktree.md'
            $LASTEXITCODE | Should -Be 0
        }
    }
}
