#Requires -Version 7.0

Describe 'Install-AgentInstruction' {
    BeforeAll {
        $pesterVersion = (Get-Module Pester).Version
        if ($pesterVersion.Major -ne 6 -or $pesterVersion -lt [version]'6.2.0') {
            throw 'These tests require Pester 6.2 or later in the 6.x series.'
        }

        $root = Split-Path -Parent $PSScriptRoot
        $installer = Join-Path $root 'Scripts\Install-AgentInstruction.ps1'
        $source = Join-Path $root 'llvm\llvm-test-verification.instructions.md'
        $sourceHash = (Get-FileHash -LiteralPath $source).Hash
        $previousGitConfigNoSystem = $env:GIT_CONFIG_NOSYSTEM
        $previousGitConfigGlobal = $env:GIT_CONFIG_GLOBAL
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $env:GIT_CONFIG_GLOBAL = if ($IsWindows) { 'NUL' } else { '/dev/null' }

        function Get-TestExclude([string]$Repo) {
            $path = & git -C $Repo rev-parse --git-path info/exclude
            if ($LASTEXITCODE -ne 0) { throw 'git rev-parse failed' }
            if (-not [IO.Path]::IsPathRooted($path)) { $path = Join-Path $Repo $path }
            return [IO.Path]::GetFullPath($path)
        }

        function Invoke-TestInstaller([string]$Repo, [string]$Destination) {
            & $installer -ProjectPath $Repo -InstructionFile $source -Destination $Destination -InstallMode SymbolicLink -Confirm:$false
        }

        function Get-Snapshot([string]$Repo) {
            $items = @(Get-ChildItem -LiteralPath $Repo -Force -Recurse |
                Where-Object { $_.FullName -notmatch '[\\/]\.git([\\/]|$)' } |
                Sort-Object FullName | ForEach-Object {
                    $relative = [IO.Path]::GetRelativePath($Repo, $_.FullName)
                    if ($_.LinkType) { "$relative|LINK|$($_.LinkType)|$($_.Target)" }
                    elseif ($_.PSIsContainer) { "$relative|DIR" }
                    else { "$relative|FILE|$((Get-FileHash -LiteralPath $_.FullName).Hash)" }
                })
            $exclude = Get-TestExclude $Repo
            $excludeState = if (Test-Path -LiteralPath $exclude -PathType Leaf) {
                (Get-FileHash -LiteralPath $exclude).Hash
            } elseif (Test-Path -LiteralPath $exclude -PathType Container) {
                'DIRECTORY'
            } else {
                'MISSING'
            }
            $status = @(& git -C $Repo status --porcelain=v1 --untracked-files=all)
            if ($LASTEXITCODE -ne 0) { throw 'git status failed' }
            return (($items + @("EXCLUDE|$excludeState", "STATUS|$($status -join ';')")) -join "`n")
        }

        $linkAvailable = $false
        $linkUnavailableReason = $null
        $probe = Join-Path $TestDrive ('probe-' + [guid]::NewGuid().ToString('N') + '.md')
        try {
            New-Item -ItemType SymbolicLink -Path $probe -Target $source -ErrorAction Stop | Out-Null
            $linkAvailable = $true
        }
        catch [System.UnauthorizedAccessException] {
            $linkUnavailableReason = "Symbolic-link creation is unavailable: $($_.Exception.Message)"
        }
        catch [System.IO.IOException] {
            if ($_.Exception.Message -notmatch 'privilege|access|not permitted|denied') { throw }
            $linkUnavailableReason = "Symbolic-link creation is unavailable: $($_.Exception.Message)"
        }
        finally {
            if ($linkAvailable) { Remove-Item -LiteralPath $probe -Force }
        }
    }

    BeforeEach {
        $caseDirectory = Join-Path $TestDrive ('scenario-' + [guid]::NewGuid().ToString('N'))
        $caseDirectoryCreated = $false
        New-Item -ItemType Directory -Path $caseDirectory -ErrorAction Stop | Out-Null
        $caseDirectoryCreated = $true
        $repo = Join-Path $caseDirectory 'repository with spaces'
        New-Item -ItemType Directory -Path $repo -ErrorAction Stop | Out-Null
        & git init --quiet -- $repo
        if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
    }

    AfterEach {
        if ($caseDirectoryCreated) {
            Remove-Item -LiteralPath $caseDirectory -Recurse -Force -ErrorAction Stop
            Test-Path -LiteralPath $caseDirectory | Should -BeFalse
        }
    }

    AfterAll {
        try {
            (Get-FileHash -LiteralPath $source).Hash | Should -BeExactly $sourceHash
        }
        finally {
            $env:GIT_CONFIG_NOSYSTEM = $previousGitConfigNoSystem
            $env:GIT_CONFIG_GLOBAL = $previousGitConfigGlobal
        }
    }

    Context 'Copy installation' {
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
            New-Item -ItemType SymbolicLink -Path (Join-Path $repo 'existing.md') -Target $source | Out-Null
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'existing.md' -Force -Confirm:$false } |
                Should -Throw '*not a regular file*'
            Get-Snapshot $repo | Should -BeExactly $before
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

        It 'keeps a pre-existing identical file when Git rejects the exclusion' {
            [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!policy.md`n")
            [IO.File]::Copy($source, (Join-Path $repo 'policy.md'))
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' -Confirm:$false } |
                Should -Throw '*Git does not ignore*'
            Get-Snapshot $repo | Should -BeExactly $before
        }
    }

    Context 'Shared installation modes' {
        It 'rejects unsupported installation modes without changes' {
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' -InstallMode 'Other' -Confirm:$false } |
                Should -Throw '*InstallMode*'
            Get-Snapshot $repo | Should -BeExactly $before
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

        It 'previews <Mode> without changes' -ForEach @(
            @{ Mode = 'Copy' }
            @{ Mode = 'SymbolicLink' }
        ) {
            $before = Get-Snapshot $repo
            $pwsh = (Get-Process -Id $PID).Path
            $preview = & $pwsh -NoProfile -NonInteractive -File $installer -ProjectPath $repo `
                -InstructionFile $source -Destination 'new\nested\policy.md' -InstallMode $Mode -WhatIf 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0
            $preview | Should -Match ([regex]::Escape((Get-TestExclude $repo)))
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'honors refused confirmation in <Mode> mode' -ForEach @(
            @{ Mode = 'Copy' }
            @{ Mode = 'SymbolicLink' }
        ) {
            $before = Get-Snapshot $repo
            $start = [Diagnostics.ProcessStartInfo]::new()
            $start.FileName = (Get-Process -Id $PID).Path
            $start.UseShellExecute = $false
            $start.RedirectStandardInput = $true
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            foreach ($argument in @('-NoProfile', '-File', $installer, '-ProjectPath', $repo,
                    '-InstructionFile', $source, '-Destination', 'new\nested\policy.md', '-InstallMode', $Mode, '-Confirm')) {
                $start.ArgumentList.Add($argument)
            }
            $process = [Diagnostics.Process]::Start($start)
            try {
                $process.StandardInput.WriteLine('N')
                $process.StandardInput.Close()
                $output = $process.StandardOutput.ReadToEnd()
                $errors = $process.StandardError.ReadToEnd()
                $process.WaitForExit()
                $process.ExitCode | Should -Be 0 -Because $errors
                $output | Should -Match 'cancellation completed'
            }
            finally { $process.Dispose() }
            Get-Snapshot $repo | Should -BeExactly $before
        }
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

        It 'rolls back a denied link creation for <Name>' -ForEach @(
            @{ Name = 'a new directory'; Destination = '.github\instructions\'; ExistingDirectory = $false }
            @{ Name = 'an existing directory'; Destination = 'instructions'; ExistingDirectory = $true }
            @{ Name = 'an explicit filename'; Destination = 'instructions\llvm-test-verification.instructions.md'; ExistingDirectory = $false }
            @{ Name = 'a different filename'; Destination = 'instructions\custom.md'; ExistingDirectory = $false }
            @{ Name = 'a path containing spaces'; Destination = 'folder with spaces\custom name.md'; ExistingDirectory = $false }
            @{ Name = 'a directory with Git metacharacters'; Destination = 'folder[ab]\policy.md'; ExistingDirectory = $false }
            @{ Name = 'a filename with Git metacharacters'; Destination = 'policy[ab].md'; ExistingDirectory = $false }
        ) {
            if ($linkAvailable) {
                Set-ItResult -Skipped -Because 'This failure scenario requires symbolic-link creation to be denied.'
                return
            }
            if ($ExistingDirectory) { New-Item -ItemType Directory -Path (Join-Path $repo 'instructions') | Out-Null }
            $before = Get-Snapshot $repo
            $caught = $null
            try { Invoke-TestInstaller $repo $Destination }
            catch { $caught = $_ }
            $caught | Should -Not -BeNullOrEmpty
            $caught.Exception.Message | Should -Match 'privilege|access|not permitted|denied'
            Get-Snapshot $repo | Should -BeExactly $before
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
            New-Item -ItemType SymbolicLink -Path (Join-Path $repo 'occupied.md') -Target $other | Out-Null
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'occupied.md' `
                -InstallMode SymbolicLink -Force -Confirm:$false } | Should -Throw '*different file*'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'detects a broken link without changing it or Git state' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            New-Item -ItemType SymbolicLink -Path (Join-Path $repo 'broken.md') -Target (Join-Path $caseDirectory 'missing.md') | Out-Null
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'broken.md' } | Should -Throw '*target is unavailable*'
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'rejects a broken symbolic-link destination in Copy mode with Force' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            $destination = Join-Path $repo 'broken-copy.md'
            $missingTarget = Join-Path $caseDirectory 'missing-copy-target.md'
            New-Item -ItemType SymbolicLink -Path $destination -Target $missingTarget | Out-Null
            $before = Get-Snapshot $repo

            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'broken-copy.md' `
                -InstallMode Copy -Force -Confirm:$false } | Should -Throw '*not a regular file*'

            Get-Snapshot $repo | Should -BeExactly $before
            $item = Get-Item -LiteralPath $destination -Force
            $item.LinkType | Should -Be 'SymbolicLink'
            [IO.Path]::GetFullPath([string]$item.Target) | Should -BeExactly $missingTarget
            [IO.File]::Exists($missingTarget) | Should -BeFalse
        }

        It 'accepts an existing correct symbolic link and excludes it once' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            New-Item -ItemType SymbolicLink -Path (Join-Path $repo 'correct.md') -Target $source | Out-Null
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

    Context 'Preview and confirmation' {
        It 'leaves filesystem and Git unchanged with WhatIf' {
            $before = Get-Snapshot $repo
            $pwsh = (Get-Process -Id $PID).Path
            $preview = & $pwsh -NoProfile -NonInteractive -File $installer -ProjectPath $repo `
                -InstructionFile $source -Destination 'new\nested\' -WhatIf 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0
            $preview | Should -Match ([regex]::Escape((Get-TestExclude $repo)))
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'previews a relative source and repository-root destination' {
            $before = Get-Snapshot $repo
            $pwsh = (Get-Process -Id $PID).Path
            $preview = & $pwsh -NoProfile -NonInteractive -File $installer -ProjectPath $repo `
                -InstructionFile 'llvm\llvm-test-verification.instructions.md' -Destination '.\' -WhatIf 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0
            $preview | Should -Match ([regex]::Escape($source))
            Get-Snapshot $repo | Should -BeExactly $before
        }

        It 'leaves filesystem and Git unchanged when confirmation is refused' {
            $before = Get-Snapshot $repo
            $start = [Diagnostics.ProcessStartInfo]::new()
            $start.FileName = (Get-Process -Id $PID).Path
            $start.UseShellExecute = $false
            $start.RedirectStandardInput = $true
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            foreach ($argument in @('-NoProfile', '-File', $installer, '-ProjectPath', $repo,
                    '-InstructionFile', $source, '-Destination', 'new\nested\policy.md', '-Confirm')) {
                $start.ArgumentList.Add($argument)
            }
            $process = [Diagnostics.Process]::Start($start)
            try {
                $process.StandardInput.WriteLine('N')
                $process.StandardInput.Close()
                $output = $process.StandardOutput.ReadToEnd()
                $errors = $process.StandardError.ReadToEnd()
                $process.WaitForExit()
                $process.ExitCode | Should -Be 0 -Because $errors
                $output | Should -Match 'cancellation completed'
            }
            finally { $process.Dispose() }
            Get-Snapshot $repo | Should -BeExactly $before
        }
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
            New-Item -ItemType Junction -Path (Join-Path $repo 'redirect') -Target $outside | Out-Null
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
            New-Item -ItemType Junction -Path (Join-Path $repo 'redirect') -Target $outside | Out-Null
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
            New-Item -ItemType SymbolicLink -Path (Join-Path $repo 'redirect') -Target $outside | Out-Null
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'redirect\nested\escaped.md' } | Should -Throw '*reparse point*'
            Get-Snapshot $repo | Should -BeExactly $before
            @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
        }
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

        It 'rolls back after Git rejects an exclusion' {
            if (-not $linkAvailable) { Set-ItResult -Skipped -Because $linkUnavailableReason; return }
            [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!policy.md`n")
            $before = Get-Snapshot $repo
            { Invoke-TestInstaller $repo 'policy.md' } | Should -Throw '*Git does not ignore*'
            Get-Snapshot $repo | Should -BeExactly $before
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
