#Requires -Version 7.0

Describe 'Configuration execution' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1')
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestsDirectory $PSScriptRoot -TestDrive $TestDrive

        function Write-ExecutionManifest {
            param([object[]]$Files)
            $manifest = @{
                schemaVersion = 1; name = 'Example'; description = 'Example'; files = $Files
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
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'new one')
        [IO.File]::WriteAllText((Join-Path $package 'two.txt'), 'new two')
        [IO.File]::WriteAllText((Join-Path $repo 'existing.txt'), 'original')
        [IO.File]::WriteAllText((Join-Path $repo 'unrelated.txt'), 'leave alone')
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'existing.txt' }
            @{ source = 'two.txt'; destination = 'nested/deep/two.txt' }
        )
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $caseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'installs multiple files and exclusions and is idempotent' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        Invoke-ConfigurationPlan $plan -Confirm:$false
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        [IO.File]::ReadAllText((Join-Path $repo 'nested\deep\two.txt')) | Should -BeExactly 'new two'
        [IO.File]::ReadAllText((Join-Path $repo 'unrelated.txt')) | Should -BeExactly 'leave alone'
        @(Get-Content -LiteralPath (Get-TestExclude $repo) | Where-Object { $_ -eq '/existing.txt' }).Count | Should -Be 1
        @(Get-Content -LiteralPath (Get-TestExclude $repo) | Where-Object { $_ -eq '/nested/deep/two.txt' }).Count | Should -Be 1
        $before = Get-Snapshot $repo
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'installs an empty source and recognizes it on a second run' {
        [IO.File]::WriteAllBytes((Join-Path $package 'empty.txt'), [byte[]]@())
        Write-ExecutionManifest @(@{ source = 'empty.txt'; destination = 'empty.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        (Get-Item -LiteralPath (Join-Path $repo 'empty.txt')).Length | Should -Be 0
        $before = Get-Snapshot $repo
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'removes an incomplete empty copy after a write failure' {
        [IO.File]::WriteAllBytes((Join-Path $package 'empty.txt'), [byte[]]@())
        Write-ExecutionManifest @(@{ source = 'empty.txt'; destination = 'empty.txt' })
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected empty copy failure'
        } -ParameterFilter { $Phase -eq 'DuringCopy' }
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected empty copy failure*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'does not modify anything during WhatIf' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $before = Get-Snapshot $repo
        Invoke-ConfigurationPlan $plan -WhatIf
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'honors confirmation response <Response>' -ForEach @(
        @{ Response = 'N'; Accepted = $false }
        @{ Response = 'Y'; Accepted = $true }
    ) {
        $before = Get-Snapshot $repo
        $executionModule = (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1').Replace("'", "''")
        $planModule = (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1').Replace("'", "''")
        $projectArgument = $repo.Replace("'", "''")
        $packageArgument = $packageRoot.Replace("'", "''")
        $command = "Import-Module '$executionModule'; Import-Module '$planModule'; " +
            "`$plan = New-ConfigurationPlan '$projectArgument' '$packageArgument' Example -Force; " +
            'Invoke-ConfigurationPlan $plan -Confirm'
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = (Get-Process -Id $PID).Path
        $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        foreach ($argument in @('-NoProfile', '-Command', $command)) { $start.ArgumentList.Add($argument) }
        $process = [Diagnostics.Process]::Start($start)
        try {
            $process.StandardInput.WriteLine($Response)
            $process.StandardInput.Close()
            $output = $process.StandardOutput.ReadToEnd()
            $errors = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            $process.ExitCode | Should -Be 0 -Because $errors
            $output | Should -Match ([regex]::Escape($Response))
        }
        finally { $process.Dispose() }
        if ($Accepted) {
            [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        }
        else {
            Get-Snapshot $repo | Should -BeExactly $before
        }
    }

    It 'refuses a stale plan without overwriting changed data' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        [IO.File]::WriteAllText((Join-Path $repo 'existing.txt'), 'changed')
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*stale*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rolls back when a tracked ignore rule negates the Git exclusion' {
        [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!nested/deep/two.txt`n")
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*Git does not ignore*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'checks effective Git ignore rules even when the plan has no changes' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false
        [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!nested/deep/two.txt`n")
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*Git does not ignore*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rolls back after a failure at <Phase>' -ForEach @(
        @{ Phase = 'BeforeStart'; Name = '' }
        @{ Phase = 'BeforeDirectory'; Name = '' }
        @{ Phase = 'AfterDirectory'; Name = '' }
        @{ Phase = 'AfterBackup'; Name = '' }
        @{ Phase = 'DuringCopy'; Name = 'two.txt' }
        @{ Phase = 'AfterCopy'; Name = 'two.txt' }
        @{ Phase = 'BeforeExclude'; Name = '' }
        @{ Phase = 'DuringExclude'; Name = '' }
        @{ Phase = 'AfterExclude'; Name = '' }
    ) {
        $script:failurePhase = $Phase
        $script:failureName = $Name
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter {
            $Phase -eq $script:failurePhase -and
            ([string]::IsNullOrEmpty($script:failureName) -or $Path.EndsWith($script:failureName))
        }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*injected execution failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        [IO.File]::ReadAllText((Join-Path $repo 'unrelated.txt')) | Should -BeExactly 'leave alone'
    }

    It 'restores an existing regular file if link creation is denied' {
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'existing.txt'; installMode = 'SymbolicLink' }
        )
        Mock -ModuleName ConfigurationExecution New-Item {
            throw [UnauthorizedAccessException]::new('injected symlink denial')
        } -ParameterFilter { $ItemType -eq 'SymbolicLink' }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*injected symlink denial*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'removes a directory created before its creation command fails' {
        Mock -ModuleName ConfigurationExecution New-Item {
            if ($ItemType -ne 'Directory') { throw 'unexpected item type' }
            [IO.Directory]::CreateDirectory($Path) | Out-Null
            if ($Path.EndsWith('deep')) { throw 'injected directory creation failure' }
        }
        $before = Get-Snapshot $repo
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*injected directory creation failure*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'removes a newly created Git exclude file after a partial write fails' {
        Remove-Item -LiteralPath (Get-TestExclude $repo)
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected exclusion failure'
        } -ParameterFilter { $Phase -eq 'DuringExclude' }
        $before = Get-Snapshot $repo
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*injected exclusion failure*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'preserves existing directories and unrelated contents during rollback' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested') | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo 'nested\keep.txt'), 'keep')
        $timestamp = [datetime]::SpecifyKind([datetime]'2020-01-02T03:04:05', [DateTimeKind]::Utc)
        [IO.Directory]::SetLastWriteTimeUtc((Join-Path $repo 'nested'), $timestamp)
        [IO.Directory]::SetLastWriteTimeUtc($repo, $timestamp)
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterCopy' -and $Path.EndsWith('two.txt') }
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false } |
            Should -Throw '*injected execution failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        [IO.Directory]::GetLastWriteTimeUtc((Join-Path $repo 'nested')) | Should -Be $timestamp
        [IO.Directory]::GetLastWriteTimeUtc($repo) | Should -Be $timestamp
    }

    It 'warns and preserves the backup when cleanup fails after commit' {
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected cleanup failure'
        } -ParameterFilter { $Phase -eq 'BeforeBackupCleanup' }
        $warnings = @()
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example -Force) `
            -Confirm:$false -WarningVariable warnings
        ($warnings -join ' ') | Should -Match 'committed.*backup cleanup failed'
        $backups = @(Get-ChildItem -LiteralPath $repo -Filter '.developer-environment-*.backup')
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText($backups[0].FullName) | Should -BeExactly 'original'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        $tokenMatch = [regex]::Match(($warnings -join ' '), '-Token ([0-9a-f-]{36})')
        $tokenMatch.Success | Should -BeTrue
        $token = [guid]$tokenMatch.Groups[1].Value
        Remove-CommittedInstallationBackup -Token $token -WhatIf
        Test-Path -LiteralPath $backups[0].FullName | Should -BeTrue
        [IO.File]::WriteAllText((Join-Path $repo 'existing.txt'), 'unexpected change')
        { Remove-CommittedInstallationBackup -Token $token -Confirm:$false } | Should -Throw '*changed unexpectedly*'
        [IO.File]::ReadAllText($backups[0].FullName) | Should -BeExactly 'original'
        [IO.File]::WriteAllText((Join-Path $repo 'existing.txt'), 'new one')
        [IO.File]::WriteAllText($backups[0].FullName, 'unexpected backup')
        { Remove-CommittedInstallationBackup -Token $token -Confirm:$false } | Should -Throw '*changed unexpectedly*'
        [IO.File]::WriteAllText($backups[0].FullName, 'original')
        Remove-CommittedInstallationBackup -Token $token -Confirm:$false
        Test-Path -LiteralPath $backups[0].FullName | Should -BeFalse
        { Remove-CommittedInstallationBackup -Token $token -Confirm:$false } | Should -Throw '*Unknown cleanup token*'
    }

    It 'rejects an unknown committed-backup token without modifying user files' {
        $before = Get-Snapshot $repo
        { Remove-CommittedInstallationBackup -Token ([guid]::NewGuid()) -Confirm:$false } |
            Should -Throw '*Unknown cleanup token*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'reports the original and rollback failures without overwriting the remaining file' {
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterCopy' -and $Path.EndsWith('two.txt') }
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected rollback failure'
        } -ParameterFilter { $Phase -eq 'BeforeRollback' -and $Path.EndsWith('two.txt') }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $caught = $null
        try { Invoke-ConfigurationPlan $plan -Confirm:$false } catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'injected execution failure'
        $caught.Exception.Message | Should -Match 'Rollback failed'
        $caught.Exception.Message | Should -Match 'injected rollback failure'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        [IO.File]::ReadAllText((Join-Path $repo 'nested\deep\two.txt')) | Should -BeExactly 'new two'
        [IO.File]::ReadAllText((Join-Path $repo 'unrelated.txt')) | Should -BeExactly 'leave alone'
    }

    It 'preserves a backup changed unexpectedly before rollback' {
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            $backup = @(Get-ChildItem -LiteralPath (Split-Path -Parent $Path) -Filter '.developer-environment-*.backup')
            if ($backup.Count -ne 1) { throw 'backup fixture not found' }
            [IO.File]::WriteAllText($backup[0].FullName, 'unexpected contents')
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterBackup' }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $caught = $null
        try { Invoke-ConfigurationPlan $plan -Confirm:$false } catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'injected execution failure'
        $caught.Exception.Message | Should -Match 'Rollback failed'
        [IO.File]::Exists((Join-Path $repo 'existing.txt')) | Should -BeFalse
        $backups = @(Get-ChildItem -LiteralPath $repo -Filter '.developer-environment-*.backup')
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText($backups[0].FullName) | Should -BeExactly 'unexpected contents'
    }

    It 'does not overwrite an exclusion changed after installation wrote it' {
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            [IO.File]::WriteAllText($Path, 'unexpected exclusion')
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterExclude' }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $caught = $null
        try { Invoke-ConfigurationPlan $plan -Confirm:$false } catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'injected execution failure'
        $caught.Exception.Message | Should -Match 'Rollback failed'
        [IO.File]::ReadAllText((Get-TestExclude $repo)) | Should -BeExactly 'unexpected exclusion'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        [IO.File]::Exists((Join-Path $repo 'nested\deep\two.txt')) | Should -BeFalse
    }

    It 'uses the shared exclusion file for a linked worktree and rolls it back' {
        $worktree = Join-Path $caseDirectory 'linked-worktree'
        & git -C $repo worktree add --quiet --orphan -b test-worktree $worktree
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        (Get-TestExclude $repo) | Should -BeExactly (Get-TestExclude $worktree)
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterExclude' }
        $before = Get-Snapshot $worktree
        $plan = New-ConfigurationPlan $worktree $packageRoot Example
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*injected execution failure*'
        Get-Snapshot $worktree | Should -BeExactly $before
    }

    It 'restores original file metadata after a later failure' {
        $path = Join-Path $repo 'existing.txt'
        $timestamp = [datetime]::SpecifyKind([datetime]'2020-01-02T03:04:05', [DateTimeKind]::Utc)
        [IO.File]::SetLastWriteTimeUtc($path, $timestamp)
        $original = Get-Item -LiteralPath $path -Force
        $attributes = $original.Attributes
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterCopy' -and $Path.EndsWith('two.txt') }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*injected execution failure*'
        $restored = Get-Item -LiteralPath $path -Force
        $restored.LastWriteTimeUtc | Should -Be $timestamp
        $restored.Attributes | Should -Be $attributes
    }

    It 'preserves an existing correct symbolic link after a later failure' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $link = Join-Path $repo 'correct.txt'
        Initialize-TestSymbolicLinkFixture -Path $link -Target (Join-Path $package 'one.txt')
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'correct.txt'; installMode = 'SymbolicLink' }
            @{ source = 'two.txt'; destination = 'nested/two.txt' }
        )
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterCopy' }
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected execution failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        (Get-Item -LiteralPath $link -Force).LinkType | Should -Be 'SymbolicLink'
    }

    It 'removes a newly created symbolic link after a later failure' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'nested/link.txt'; installMode = 'SymbolicLink' }
            @{ source = 'two.txt'; destination = 'nested/two.txt' }
        )
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterCopy' }
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected execution failure*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'installs a mixed copy and symbolic link when link creation is available' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'existing.txt' }
            @{ source = 'two.txt'; destination = 'nested/two.txt'; installMode = 'SymbolicLink' }
        )
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false
        (Get-Item -LiteralPath (Join-Path $repo 'nested\two.txt') -Force).LinkType | Should -Be 'SymbolicLink'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
    }
}
