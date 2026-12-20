#Requires -Version 7.7.1

Describe 'Packaged project installation recovery' -Tag 'Windows' -Skip:(-not $IsWindows) {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $build = Join-Path $PSScriptRoot '..\Build\Build-ModulePackage.ps1'
        $moduleRoot = & $build -OutputDirectory (Join-Path $TestDrive 'package-output')
        $manifest = Join-Path $moduleRoot 'DeveloperEnvironment.psd1'
        $scenario = Join-Path $PSScriptRoot 'TestHelpers\ProjectJournalScenario.ps1'
        $childPowerShell = Join-Path $PSHOME 'pwsh.exe'
        Import-Module (Join-Path $moduleRoot 'Modules\ConfigurationReceipt.psm1') -Force

        function Invoke-ProjectJournalChild {
            param([string]$Project, [string]$Phase, [switch]$Force, [switch]$Preview, [switch]$Decline, [switch]$Legacy,
                [string]$Action = 'Install')

            $arguments = @('-NoProfile','-File',$scenario,'-ModulePath',$manifest,'-Project',$Project,
                '-Packages',$packages,'-ProfileRoot',$fixture.CaseDirectory,'-Action',$Action)
            if ($Phase) { $arguments += @('-Phase',$Phase) }
            if ($Force) { $arguments += '-Force' }
            if ($Preview) { $arguments += '-WhatIf' }
            if ($Legacy) { $arguments += '-Legacy' }
            if ($Decline) {
                $arguments += '-ConfirmRecovery'
                $output = @('N' | & $childPowerShell @arguments 2>&1)
            }
            else { $output = @(& $childPowerShell @arguments 2>&1) }
            @{ Code = $LASTEXITCODE; Text = $output -join [Environment]::NewLine }
        }

        function Assert-InterruptedProject {
            param($Result, [string]$Phase)
            $Result.Code | Should -Not -Be 0
            $Result.Text | Should -Match "Interrupted $Phase"
        }

        function Get-ProjectJournalEvidence {
            param([string]$Path)
            @(Get-ChildItem -LiteralPath $Path -Recurse -Force -File |
                Where-Object { $_.Extension -eq '.jsonl' -or $_.Name -like '.developer-environment-txn-*' })
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $root = $fixture.Repository
        $packages = Join-Path $fixture.CaseDirectory 'packages'
        $package = Join-Path $packages 'Example'
        $null = [IO.Directory]::CreateDirectory($package)
        foreach ($name in @('profile','local')) { $null = [IO.Directory]::CreateDirectory((Join-Path $fixture.CaseDirectory $name)) }
        [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'new')
        $configuration = Join-Path $package 'configuration.json'
        $configData = @{
            schemaVersion = 1; name = 'Example'; description = 'Fixture'
            files = @(@{ source = 'payload.txt'; destination = 'replace.txt' },
                @{ source = 'payload.txt'; destination = 'nested/deep/copy.txt' })
        }
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        $replace = Join-Path $root 'replace.txt'
        [IO.File]::WriteAllText($replace, 'old')
        $script:original = Get-ReceiptObjectIdentity -Path $replace
        $exclude = Get-TestExclude -Repository $root
        $script:originalExclude = [IO.File]::ReadAllText($exclude)
    }

    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'rolls back a packaged install killed at <Phase> in a fresh process' -ForEach @(
        @{ Phase = 'AfterDirectory' }
        @{ Phase = 'AfterBackup' }
        @{ Phase = 'AfterCopy' }
        @{ Phase = 'DuringExclude' }
        @{ Phase = 'BeforeReceiptMaterialization' }
        @{ Phase = 'AfterReceiptReplace' }
        @{ Phase = 'DuringCommitDecision' }
    ) {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $Phase -Force) -Phase $Phase
        if ($Phase -eq 'AfterBackup') {
            $replace | Should -Not -Exist
            $backup = Get-ChildItem -LiteralPath $root -Filter '.developer-environment-txn-*.backup'
            (Get-ReceiptObjectIdentity -Path $backup.FullName) | Should -BeExactly $script:original
        }
        $preview = Invoke-ProjectJournalChild -Project $root -Preview
        $preview.Code | Should -Be 0 -Because $preview.Text
        $preview.Text | Should -Match 'Pending recovery'
        (Get-ProjectJournalEvidence -Path $root).Count | Should -BeGreaterThan 0

        # No Force: after rollback the old unmanaged file conflicts, so the
        # subsequent install does not republish anything.
        $recovery = Invoke-ProjectJournalChild -Project $root
        $recovery.Text | Should -Match 'Pending installation recovery: RolledBack'
        $recovery.Code | Should -Not -Be 0
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $script:originalExclude
        (Join-Path $root 'nested') | Should -Not -Exist
        (Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example) | Should -Not -Exist
        (Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'keeps committed receipts and finishes cleanup on retry' {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterCommitDecision -Force) -Phase AfterCommitDecision
        $path = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
        $identity = Get-ReceiptObjectIdentity -Path $replace
        $receiptBytes = [IO.File]::ReadAllText($path)
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: Committed'
        [IO.File]::ReadAllText($path) | Should -BeExactly $receiptBytes
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $identity
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt -Path $path) -ProjectRoot $root
        (Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
        $repeat = Invoke-ProjectJournalChild -Project $root
        $repeat.Code | Should -Be 0 -Because $repeat.Text
        [IO.File]::ReadAllText($path) | Should -BeExactly $receiptBytes
    }

    It 'restores both the managed file and the original v4 receipt identity after an interrupted update' {
        $installed = Invoke-ProjectJournalChild -Project $root -Force
        $installed.Code | Should -Be 0 -Because $installed.Text
        $path = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
        $receiptIdentity = Get-ReceiptObjectIdentity -Path $path
        $fileIdentity = Get-ReceiptObjectIdentity -Path $replace
        $receiptBytes = [IO.File]::ReadAllText($path)

        [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'updated')
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterReceiptReplace) -Phase AfterReceiptReplace
        [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'new')
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
        [IO.File]::ReadAllText($path) | Should -BeExactly $receiptBytes
        (Get-ReceiptObjectIdentity -Path $path) | Should -BeExactly $receiptIdentity
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $fileIdentity
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt -Path $path) -ProjectRoot $root
    }

    It 'leaves a pending transaction untouched when confirmation is declined' {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterCopy -Force) -Phase AfterCopy
        $before = @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash)
        $declined = Invoke-ProjectJournalChild -Project $root -Decline
        $declined.Code | Should -Be 0 -Because $declined.Text
        $declined.Text | Should -Match 'Pending recovery'
        @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash) | Should -Be $before
    }

    It 'blocks overlapping legacy uninstall and synchronization without changing recovery evidence' {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterCopy -Force) -Phase AfterCopy
        $before = @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash)
        foreach ($action in @('Uninstall','Sync')) {
            $attempt = Invoke-ProjectJournalChild -Project $root -Action $action
            $attempt.Code | Should -Not -Be 0
            $attempt.Text | Should -Match 'Pending installation recovery'
        }
        @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash) | Should -Be $before
    }

    It 'reports whole-transaction legacy fallback when capability is unavailable' {
        $installed = Invoke-ProjectJournalChild -Project $root -Legacy -Force
        $installed.Code | Should -Be 0 -Because $installed.Text
        $installed.Text | Should -Match 'Using legacy installation rollback'
        (Join-Path $root '.git\developer-environment\transactions') | Should -Not -Exist
        (Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt -Path (Get-ConfigurationReceiptPath $root Example)) -ProjectRoot $root
    }

    It 'does not fall back when the pending <Evidence> is corrupt' -ForEach @(
        @{ Evidence = 'marker'; Subdirectory = 'pending-exclude' }
        @{ Evidence = 'journal'; Subdirectory = 'transactions' }
    ) {
        $phase = 'AfterPendingRecordPublication'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Force -Phase $phase) -Phase $phase
        $directory = Join-Path $root ".git\developer-environment\$Subdirectory"
        $damaged = Get-ChildItem -LiteralPath $directory -File
        [IO.File]::AppendAllText($damaged.FullName, 'corrupt' + [Environment]::NewLine)
        $before = (Get-FileHash -LiteralPath $damaged.FullName).Hash
        foreach ($legacyPath in @($false, $true)) {
            $attempt = Invoke-ProjectJournalChild -Project $root -Force -Legacy:$legacyPath
            $attempt.Code | Should -Not -Be 0
            $attempt.Text | Should -Match 'Cannot validate pending transaction'
            $attempt.Text | Should -Not -Match 'Using legacy installation rollback'
        }
        (Get-FileHash -LiteralPath $damaged.FullName).Hash | Should -BeExactly $before
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
    }

    It 'preserves a checksummed pending record that points to a different journal identity' {
        $phase = 'AfterPendingRecordPublication'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Force -Phase $phase) -Phase $phase
        $pending = Join-Path $root '.git\developer-environment\pending-exclude'
        $marker = Get-ChildItem -LiteralPath $pending -File
        $receiptModule = Get-Module ConfigurationReceipt | Select-Object -First 1
        & $receiptModule {
            param($Path, $JournalScript)
            . $JournalScript
            $record = @(Read-JournalRecord -Path $Path)[0]
            $record.OwnerIdentity = 'f' * 40
            [IO.File]::WriteAllText($Path, '')
            Add-JournalRecord -Path $Path -Identity $record.JournalIdentity -Record $record
        } $marker.FullName (Join-Path $moduleRoot 'Scripts\ConfigurationTransactionJournal.ps1')
        $before = (Get-FileHash -LiteralPath $marker.FullName).Hash
        $attempt = Invoke-ProjectJournalChild -Project $root -Force
        $attempt.Code | Should -Not -Be 0
        ($attempt.Text -replace '\r?\n\s*\|\s*', ' ') | Should -Match 'does not match its authoritative worktree journal'
        (Get-FileHash -LiteralPath $marker.FullName).Hash | Should -BeExactly $before
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
    }

    It 'recovers an interrupted file symbolic link without following the link' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $configData.files[0].installMode = 'SymbolicLink'
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Force -Phase AfterLink) -Phase AfterLink
        (Get-Item -LiteralPath $replace).LinkType | Should -Be 'SymbolicLink'
        $recovery = Invoke-ProjectJournalChild -Project $root
        $recovery.Text | Should -Match 'Pending installation recovery: RolledBack'
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
        [IO.File]::ReadAllText((Join-Path $package 'payload.txt')) | Should -BeExactly 'new'
    }

    It 'publishes shared pending evidence for a receipt-only claim release' {
        $linked = Join-Path $fixture.CaseDirectory 'linked'
        & git -C $root worktree add --quiet --orphan -b owner $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        foreach ($project in @($root,$linked)) {
            $installed = Invoke-ProjectJournalChild -Project $project -Force
            $installed.Code | Should -Be 0 -Because $installed.Text
        }
        $sharedExclude = [IO.File]::ReadAllText($exclude)
        foreach ($entry in $configData.files) { $entry.excludeFromGit = $false }
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        $phase = 'AfterPendingRecordPublication'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase) -Phase $phase
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $sharedExclude
        (Invoke-ProjectJournalChild -Project $linked -Preview).Text | Should -Match 'Pending recovery'
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $sharedExclude
        (Read-ConfigurationReceipt -Path (Get-ConfigurationReceiptPath $root Example)).ExcludePatterns.Count | Should -Be 0
        (Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'recovers from a sibling before planning and leaves later shared changes alone' {
        $linked = Join-Path $fixture.CaseDirectory 'linked'
        & git -C $root worktree add --quiet --orphan -b owner $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $linked -Phase DuringExclude) -Phase DuringExclude
        $sibling = Invoke-ProjectJournalChild -Project $root -Force
        $sibling.Code | Should -Be 0 -Because $sibling.Text
        $sibling.Text | Should -Match 'Pending installation recovery: RolledBack'
        (Join-Path $linked 'replace.txt') | Should -Not -Exist

        [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'updated')
        $configData.files[1].excludeFromGit = $false
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterPendingRecordRemoval) -Phase AfterPendingRecordRemoval
        [IO.File]::AppendAllText($exclude, '/later-legitimate.txt' + [Environment]::NewLine)
        $later = [IO.File]::ReadAllText($exclude)
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: Committed'
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $later
        (Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'does not restore exclude bytes when interrupted before acquiring shared ownership' {
        $phase = 'AfterJournalPreparation'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase -Force) -Phase $phase
        [IO.File]::AppendAllText($exclude, '/later-legitimate.txt' + [Environment]::NewLine)
        $later = [IO.File]::ReadAllText($exclude)
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
        $retry.Code | Should -Not -Be 0
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $later
        (Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'preserves shared evidence when the authoritative linked worktree is removed' {
        $linked = Join-Path $fixture.CaseDirectory 'linked'
        & git -C $root worktree add --quiet --orphan -b owner $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $linked -Phase AfterExclude) -Phase AfterExclude
        # All published files are ignored, with no tracked changes in the fixture.
        & git -C $root worktree remove $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree remove failed' }
        $pending = Join-Path $root '.git\developer-environment\pending-exclude'
        @(Get-ChildItem -LiteralPath $pending -File).Count | Should -Be 1
        $attempt = Invoke-ProjectJournalChild -Project $root -Force
        $attempt.Code | Should -Not -Be 0
        $attempt.Text | Should -Match 'Cannot validate pending transaction'
        @(Get-ChildItem -LiteralPath $pending -File).Count | Should -Be 1
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'

        $unrelatedRepository = Join-Path $fixture.CaseDirectory 'unrelated'
        & git init --quiet -- $unrelatedRepository
        if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
        $unrelatedInstall = Invoke-ProjectJournalChild -Project $unrelatedRepository
        $unrelatedInstall.Code | Should -Be 0 -Because $unrelatedInstall.Text
        (Join-Path $unrelatedRepository 'replace.txt') | Should -Exist
        @(Get-ChildItem -LiteralPath $pending -File).Count | Should -Be 1
    }
}
