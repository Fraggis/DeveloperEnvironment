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
    Context 'Shared installation modes' {
        It 'defaults to Copy and creates a regular file' {
            & $installer -ProjectPath $repo -InstructionFile $source -Destination 'default.md' -Confirm:$false
            $item = Get-Item -LiteralPath (Join-Path $repo 'default.md') -Force
            $item.LinkType | Should -BeNullOrEmpty
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) | Should -Be 0
            (Get-FileHash -LiteralPath $item.FullName).Hash | Should -BeExactly $sourceHash
        }

        It 'rejects unsupported installation modes without changes' {
            $before = Get-Snapshot $repo
            { & $installer -ProjectPath $repo -InstructionFile $source -Destination 'policy.md' -InstallMode 'Other' -Confirm:$false } |
                Should -Throw '*InstallMode*'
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
            $preview | Should -Match "Create$Mode"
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
            $command = "& '$($installer.Replace("'", "''"))' -ProjectPath '$($repo.Replace("'", "''"))' " +
                "-InstructionFile '$($source.Replace("'", "''"))' -Destination 'new\nested\policy.md' -InstallMode '$Mode' -Confirm"
            foreach ($argument in @('-NoProfile', '-Command', $command)) { $start.ArgumentList.Add($argument) }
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

        It 'honors refused confirmation via -File in <Mode> mode' -ForEach @(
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
                $exitCode = $process.ExitCode
            }
            finally { $process.Dispose() }
            Get-Snapshot $repo | Should -BeExactly $before
            if ($exitCode -ne 0 -and $errors -match '(?s)Exception calling "ShouldProcess".*Object reference not set') {
                Set-ItResult -Skipped -Because 'This PowerShell host cannot prompt with redirected input when using -File.'
                return
            }
            $exitCode | Should -Be 0 -Because $errors
            $output | Should -Match 'cancellation completed'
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
                -InstructionFile 'Configurations\LLVM\.github\instructions\llvm-test-verification.instructions.md' -Destination '.\' -WhatIf 2>&1 | Out-String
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
            $command = "& '$($installer.Replace("'", "''"))' -ProjectPath '$($repo.Replace("'", "''"))' " +
                "-InstructionFile '$($source.Replace("'", "''"))' -Destination 'new\nested\policy.md' -Confirm"
            foreach ($argument in @('-NoProfile', '-Command', $command)) { $start.ArgumentList.Add($argument) }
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
}
