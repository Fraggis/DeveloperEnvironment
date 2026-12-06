#Requires -Version 7.0

Describe 'Configuration execution' {
    BeforeAll {
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationReceipt |
            Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1')
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1')
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestsDirectory $PSScriptRoot -TestDrive $TestDrive

        function Write-ExecutionManifest {
            param([object[]]$Files, [string]$Name = 'Example')
            $manifest = @{
                schemaVersion = 1; name = $Name; description = $Name; files = $Files
            } | ConvertTo-Json -Depth 5
            [IO.File]::WriteAllText((Join-Path $package 'configuration.json'), $manifest)
        }

        function Write-TestOwnershipReceipt {
            param([string]$Configuration, [string[]]$Directories)

            $receipt = @{
                schemaVersion = 2
                configuration = $Configuration
                installationId = [guid]::NewGuid().ToString('D')
                updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
                files = @()
                directories = @($Directories | ForEach-Object {
                    @{ destination = $_; identity = ('a' * 40) }
                })
            }
            $path = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration $Configuration
            New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
            [IO.File]::WriteAllText($path, ($receipt | ConvertTo-Json -Depth 6))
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

    It 'rejects a plan modified after planning without changing the filesystem' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $plan.Entries[0].ReceiptOwned = $true
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*stale*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rejects an outdated planner result before executing any operation' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $script:outdatedPlan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $script:outdatedPlan.Entries[0].PSObject.Properties.Remove('ReceiptOwned')
        Mock -ModuleName ConfigurationExecution New-ConfigurationPlan { $script:outdatedPlan }
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan $plan -Confirm:$false } |
            Should -Throw "*Incompatible configuration plan*ReceiptOwned*"
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'creates a single-instruction entry with the shared ownership contract' {
        $plan = New-DeveloperEnvironmentPlan $repo (Join-Path $package 'one.txt') 'instruction.txt'
        $plan.Kind | Should -BeExactly 'DeveloperEnvironment'
        $plan.Entries[0].ReceiptOwned | Should -BeFalse
        Invoke-ConfigurationPlan $plan -Confirm:$false
        [IO.File]::ReadAllText((Join-Path $repo 'instruction.txt')) | Should -BeExactly 'new one'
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

    It 'creates a receipt, repeats unchanged and updates a managed copy' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested') | Out-Null
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'nested/deep/one.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $receipt = Read-ConfigurationReceipt $receiptPath Example
        $receipt.SchemaVersion | Should -Be 2
        $receipt.Files.Count | Should -Be 1
        $receipt.Files[0].Destination | Should -BeExactly 'nested\deep\one.txt'
        $receipt.Directories.Count | Should -Be 1
        $receipt.Directories[0].Destination | Should -BeExactly 'nested\deep'
        { Assert-ConfigurationReceiptState $receipt $repo } | Should -Not -Throw
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $before
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [IO.File]::ReadAllText((Join-Path $repo 'nested\deep\one.txt')) | Should -BeExactly 'updated source'
        $updated = Read-ConfigurationReceipt $receiptPath Example
        $updated.InstallationId | Should -BeExactly $receipt.InstallationId
        { Assert-ConfigurationReceiptState $updated $repo } | Should -Not -Throw
        [IO.File]::ReadAllText((Join-Path $repo 'unrelated.txt')) | Should -BeExactly 'leave alone'
    }

    It 'never claims an identical pre-existing file or its pre-existing directory' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested') | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo 'nested\one.txt'), 'new one')
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'nested/one.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo Example) Example
        $receipt.Files.Count | Should -Be 0
        $receipt.Directories.Count | Should -Be 0
    }

    It 'preserves a modified managed file even with Force' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $file = Join-Path $repo 'managed.txt'
        [IO.File]::WriteAllText($file, 'user edit')
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*has changed*'
        [IO.File]::ReadAllText($file) | Should -BeExactly 'user edit'
    }

    It 'prevents another configuration and the single-instruction installer from claiming an owned file' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'nested/owned.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $other = Join-Path $packageRoot 'other'
        New-Item -ItemType Directory -Path $other | Out-Null
        [IO.File]::WriteAllText((Join-Path $other 'source.txt'), 'other')
        @{
            schemaVersion = 1; name = 'Other'; description = 'Other'
            files = @(@{ source = 'source.txt'; destination = 'NESTED/OWNED.TXT' })
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $other 'configuration.json') -Encoding utf8
        { New-ConfigurationPlan $repo $packageRoot Other -Force } | Should -Throw '*ownership conflict*'
        { New-DeveloperEnvironmentPlan $repo (Join-Path $other 'source.txt') 'nested\owned.txt' -Force } |
            Should -Throw '*ownership conflict*'
        [IO.File]::ReadAllText((Join-Path $repo 'nested\owned.txt')) | Should -BeExactly 'new one'
    }

    It 'rejects exact owned directory claims during planning without changing project files' {
        Write-TestOwnershipReceipt -Configuration 'One' -Directories @('Shared\Cache')
        Write-TestOwnershipReceipt -Configuration 'Two' -Directories @('shared\cache')
        $before = Get-Snapshot $repo
        { New-ConfigurationPlan $repo $packageRoot Example } | Should -Throw '*directory*already owned*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'allows nested installations beneath another configuration owned directory' {
        Write-ExecutionManifest -Name 'Example' -Files @(@{ source = 'one.txt'; destination = 'shared/root.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false

        $other = Join-Path $packageRoot 'other'
        New-Item -ItemType Directory -Path $other | Out-Null
        [IO.File]::WriteAllText((Join-Path $other 'source.txt'), 'nested config')
        @{
            schemaVersion = 1; name = 'Other'; description = 'Other'
            files = @(@{ source = 'source.txt'; destination = 'SHARED/nested/child.txt' })
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $other 'configuration.json') -Encoding utf8

        $plan = New-ConfigurationPlan $repo $packageRoot Other
        $plan.Directories | Should -Contain (Join-Path $repo 'SHARED\nested')
        Invoke-ConfigurationPlan $plan -Confirm:$false
        [IO.File]::ReadAllText((Join-Path $repo 'shared\nested\child.txt')) | Should -BeExactly 'nested config'
        $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $repo)
        $catalog.Count | Should -Be 2
        { New-ConfigurationPlan $repo $packageRoot Example } | Should -Not -Throw
    }

    It 'allows multiple configurations to share pre-existing directories without claiming them' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'shared') | Out-Null
        Write-ExecutionManifest -Name 'Example' -Files @(@{ source = 'one.txt'; destination = 'shared/one.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false

        $other = Join-Path $packageRoot 'other'
        New-Item -ItemType Directory -Path $other | Out-Null
        [IO.File]::WriteAllText((Join-Path $other 'source.txt'), 'second config')
        @{
            schemaVersion = 1; name = 'Other'; description = 'Other'
            files = @(@{ source = 'source.txt'; destination = 'shared/two.txt' })
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $other 'configuration.json') -Encoding utf8
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Other) -Confirm:$false
        foreach ($receipt in Get-ConfigurationReceiptCatalog -ProjectRoot $repo) {
            $receipt.Directories.Count | Should -Be 0
        }
    }

    It 'rolls back a new receipt and installed file after failure at <Phase>' -ForEach @(
        @{ Phase = 'BeforeReceiptStage' }
        @{ Phase = 'DuringReceiptStage' }
        @{ Phase = 'BeforeReceiptReplace' }
        @{ Phase = 'AfterReceiptReplace' }
    ) {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'nested/one.txt' })
        $script:receiptFailurePhase = $Phase
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected receipt failure'
        } -ParameterFilter { $Phase -eq $script:receiptFailurePhase }
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $before = Get-Snapshot $repo
        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected receipt failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'restores the previous receipt and managed file after receipt replacement fails' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected receipt failure'
        } -ParameterFilter { $Phase -eq 'AfterReceiptReplace' }
        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected receipt failure*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        [IO.File]::ReadAllText((Join-Path $repo 'managed.txt')) | Should -BeExactly 'new one'
        { Assert-ConfigurationReceiptState (Read-ConfigurationReceipt $receiptPath Example) $repo } | Should -Not -Throw
    }

    It 'refuses a replaced object even if the contents are identical' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $file = Join-Path $repo 'managed.txt'
        $replacement = Join-Path $repo 'replacement.txt'
        [IO.File]::WriteAllText($replacement, 'new one')
        [IO.File]::Delete($file)
        [IO.File]::Move($replacement, $file)
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*identity has changed*'
        [IO.File]::ReadAllText($file) | Should -BeExactly 'new one'
    }

    It 'rejects a <Type> receipt without overwriting existing files even with Force' -ForEach @(
        @{ Type = 'malformed'; Contents = '{' }
        @{ Type = 'unsupported'; Contents = '{"schemaVersion":999,"configuration":"Example","installationId":"00000000-0000-0000-0000-000000000001","updatedUtc":"2026-01-01T00:00:00.0000000+00:00","files":[],"directories":[]}' }
    ) {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'existing.txt' })
        $path = Get-ConfigurationReceiptPath $repo Example
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [IO.File]::WriteAllText($path, $Contents)
        $before = Get-Snapshot $repo
        $installer = Join-Path $PSScriptRoot '..\Scripts\Install-Configuration.ps1'
        { & $installer -ProjectPath $repo -RepositoryRoot $packageRoot -Configuration Example -Force -Confirm:$false } |
            Should -Throw '*Invalid receipt*'
        Get-Snapshot $repo | Should -BeExactly $before
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        [IO.File]::ReadAllText($path) | Should -BeExactly $Contents
    }

    It 'keeps ownership of previously installed files removed from the manifest' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'one.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        Write-ExecutionManifest @(@{ source = 'two.txt'; destination = 'two.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo Example) Example
        $receipt.Files.Destination | Should -Contain 'one.txt'
        $receipt.Files.Destination | Should -Contain 'two.txt'
        [IO.File]::ReadAllText((Join-Path $repo 'one.txt')) | Should -BeExactly 'new one'
    }

    It 'runs the configuration script and keeps WhatIf read-only' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'one.txt' })
        $scriptPath = Join-Path $PSScriptRoot '..\Scripts\Install-Configuration.ps1'
        & $scriptPath -ProjectPath $repo -RepositoryRoot $packageRoot -Configuration Example -WhatIf
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $repo 'one.txt') | Should -BeFalse
        & $scriptPath -ProjectPath $repo -RepositoryRoot $packageRoot -Configuration Example -Confirm:$false
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeTrue
        [IO.File]::ReadAllText((Join-Path $repo 'one.txt')) | Should -BeExactly 'new one'
    }

    It 'preserves a committed receipt backup and allows a verified cleanup retry' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $script:receiptDirectory = Split-Path -Parent $receiptPath
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected receipt backup cleanup failure'
        } -ParameterFilter { $Phase -eq 'BeforeBackupCleanup' -and (Split-Path -Parent $Path) -eq $script:receiptDirectory }
        $warnings = @()
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) `
            -Confirm:$false -WarningVariable warnings
        $backup = @(Get-ChildItem -LiteralPath $script:receiptDirectory -Filter '*.backup')
        $backup.Count | Should -Be 1
        ($warnings -join ' ') | Should -Match 'committed.*receipt backup cleanup failed'
        $tokenMatch = [regex]::Match(($warnings -join ' '), '-Token ([0-9a-f-]{36})')
        $tokenMatch.Success | Should -BeTrue
        Remove-CommittedInstallationBackup -Token ([guid]$tokenMatch.Groups[1].Value) -Confirm:$false
        Test-Path -LiteralPath $backup[0].FullName | Should -BeFalse
        { Assert-ConfigurationReceiptState (Read-ConfigurationReceipt $receiptPath Example) $repo } | Should -Not -Throw
    }

    It 'does not delete an unexpected same-content object during rollback' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        $script:managedFile = Join-Path $repo 'managed.txt'
        $script:replacementFile = Join-Path $repo 'replacement.txt'
        $script:movedFile = Join-Path $repo 'original-installed.txt'
        [IO.File]::WriteAllText($script:replacementFile, 'new one')
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            [IO.File]::Move($script:managedFile, $script:movedFile)
            [IO.File]::Move($script:replacementFile, $script:managedFile)
            throw 'injected replacement before rollback'
        } -ParameterFilter { $Phase -eq 'AfterReceiptReplace' }
        $caught = $null
        try { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'Rollback failed.*identity changed'
        [IO.File]::ReadAllText($script:managedFile) | Should -BeExactly 'new one'
        [IO.File]::ReadAllText($script:movedFile) | Should -BeExactly 'new one'
    }

    It 'rejects a stale receipt plan and treats an absent receipt as unowned' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        [IO.File]::WriteAllText($receiptPath, '{')
        { Invoke-ConfigurationPlan $plan -Confirm:$false } | Should -Throw '*Invalid receipt*'
        [IO.File]::ReadAllText((Join-Path $repo 'managed.txt')) | Should -BeExactly 'new one'
        [IO.File]::Delete($receiptPath)
        $path = Join-Path $repo 'managed.txt'
        [IO.File]::Delete($path)
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $plan.Entries[0].Action | Should -BeExactly 'CreateCopy'
    }

    It 'detects a deleted managed object when its receipt is still present' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [IO.File]::Delete((Join-Path $repo 'managed.txt'))
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*missing*'
    }

    It 'refuses to replace an installed symbolic link when its manifest changes' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt'; installMode = 'SymbolicLink' })
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo Example) Example
        $receipt.Files[0].Type | Should -BeExactly 'SymbolicLink'
        { Assert-ConfigurationReceiptState $receipt $repo } | Should -Not -Throw
        Write-ExecutionManifest @(@{ source = 'two.txt'; destination = 'managed.txt' })
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*not a regular file*'
        (Get-Item -LiteralPath (Join-Path $repo 'managed.txt') -Force).LinkType | Should -BeExactly 'SymbolicLink'
    }

    It 'requires exactly one identity-bearing installed record for each backup' {
        InModuleScope ConfigurationExecution {
            $backup = [pscustomobject]@{
                Kind = 'Backup'; Path = 'C:\project\file.txt'; BackupPath = 'C:\project\backup'
                Identity = 'backup-identity'
            }
            $journal = [Collections.Generic.List[object]]::new()
            $journal.Add($backup)
            { Get-TransactionBackupAssociation -Journal $journal } |
                Should -Throw '*exactly one corresponding installed object*found 0*'

            $journal.Add([pscustomobject]@{
                Kind = 'CreatedFile'; Path = 'C:\project\file.txt'; Identity = 'identity'
            })
            $association = Get-TransactionBackupAssociation -Journal $journal
            $association.Count | Should -Be 1
            [object]::ReferenceEquals($association[0].Backup, $backup) | Should -BeTrue
            $association[0].Installed.Identity | Should -BeExactly 'identity'

            $journal.Add([pscustomobject]@{
                Kind = 'CreatedLink'; Path = 'C:\PROJECT\FILE.TXT'; Identity = 'another'
            })
            { Get-TransactionBackupAssociation -Journal $journal } |
                Should -Throw '*exactly one corresponding installed object*found 2*'
        }
    }

    It 'rejects a matching installed journal record without a usable identity' {
        InModuleScope ConfigurationExecution {
            $journal = [Collections.Generic.List[object]]::new()
            $journal.Add([pscustomobject]@{
                Kind = 'Backup'; Path = 'C:\project\file.txt'; BackupPath = 'C:\project\backup'
                Identity = 'backup-identity'
            })
            $journal.Add([pscustomobject]@{
                Kind = 'CreatedFile'; Path = 'C:\project\file.txt'; Identity = $null
            })
            { Get-TransactionBackupAssociation -Journal $journal } |
                Should -Throw '*installed object identity is missing*'
        }
    }

    It 'rejects a backup without a usable identity on Windows' {
        if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Receipt object identity is Windows-specific.'; return }
        InModuleScope ConfigurationExecution {
            $journal = [Collections.Generic.List[object]]::new()
            $journal.Add([pscustomobject]@{
                Kind = 'Backup'; Path = 'C:\project\file.txt'; BackupPath = 'C:\project\backup'
                Identity = $null
            })
            $journal.Add([pscustomobject]@{
                Kind = 'CreatedFile'; Path = 'C:\project\file.txt'; Identity = 'installed-identity'
            })
            { Get-TransactionBackupAssociation -Journal $journal } |
                Should -Throw '*backup object identity is missing*'
        }
    }
}
