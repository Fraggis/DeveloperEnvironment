#Requires -Version 7.7.1

Describe 'Destination-local transaction journal' -Tag 'Windows' -Skip:(-not $IsWindows) {
    BeforeAll {
        $script:receiptModule = Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -PassThru -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $scenario = Join-Path $PSScriptRoot 'TestHelpers\JournalScenario.ps1'
        $script:journalScript = Join-Path $PSScriptRoot '..\Scripts\ConfigurationTransactionJournal.ps1'
        $pwsh = Join-Path $PSHOME 'pwsh.exe'

        function Invoke-JournalChild {
            param([string]$Action, [string]$StopAt, [string]$Scope = 'Project', [string]$LocalAppDataPath = $root,
                [string]$ThrowAt)

            $arguments = @('-NoLogo', '-NoProfile', '-File', $scenario, '-Root', $root, '-Id', $id,
                '-Action', $Action, '-Scope', $Scope, '-LocalAppDataPath', $LocalAppDataPath)
            if ($StopAt) { $arguments += @('-StopAt', $StopAt) }
            if ($ThrowAt) { $arguments += @('-ThrowAt', $ThrowAt) }
            $output = @(& $pwsh @arguments 2>&1)
            $code = $LASTEXITCODE
            if ($StopAt) {
                $code | Should -Not -Be 0
                $output | Should -Contain "Interrupted $StopAt"
            }
            return @{ Code = $code; Output = $output -join [Environment]::NewLine }
        }

        function Assert-JournalRecoveryAbsent {
            # Crash and first recovery run in child processes. Once cleanup is
            # complete, check the idempotent no-journal path in this test process.
            $outcome = & $script:receiptModule {
                param($ScriptPath, $Root, $Id)
                . $ScriptPath
                Repair-ConfigurationJournal -Scope Project -Root $Root -Id $Id
            } $script:journalScript $root $id
            $outcome | Should -BeExactly 'Absent'
        }

        function Assert-JournalResult {
            param($Result, [string]$Outcome)

            $Result.Code | Should -Be 0 -Because $Result.Output
            $Result.Output | Should -Be $Outcome
        }

        function Assert-OriginalJournalFixture {
            foreach ($path in $original.Keys) {
                [IO.File]::ReadAllText($path) | Should -BeExactly $original[$path].Text
                (Get-ReceiptObjectIdentity -Path $path) | Should -BeExactly $original[$path].Identity
            }
            $script:created | Should -Not -Exist
        }

        function Assert-JournalCleanup {
            $script:journal | Should -Not -Exist
            @(Get-ChildItem -LiteralPath $root -Recurse -Force -Filter ".developer-environment-txn-$id-*").Count | Should -Be 0
            [IO.File]::ReadAllText($unrelated) | Should -BeExactly 'leave me'
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $root = $fixture.Repository
        $id = [guid]::NewGuid().ToString('N')
        $gitDir = Join-Path $root '.git'
        $receiptDir = Join-Path $gitDir 'developer-environment\Receipts'
        $null = [IO.Directory]::CreateDirectory($receiptDir)
        $script:journal = Join-Path $gitDir "developer-environment\Transactions\$id.jsonl"
        $receipt = Join-Path $receiptDir 'package.json'
        $replace = Join-Path $root 'replace.txt'
        $remove = Join-Path $root 'remove.txt'
        $script:created = Join-Path $root 'create.txt'
        $unrelated = Join-Path $root 'unrelated.txt'
        $script:stage = Join-Path $root ".developer-environment-txn-$id-0.stage"
        $script:backup = Join-Path $root ".developer-environment-txn-$id-0.backup"
        [IO.File]::WriteAllText($replace, 'old file')
        [IO.File]::WriteAllText($remove, 'remove me')
        [IO.File]::WriteAllText($receipt, '{"state":"old"}')
        [IO.File]::WriteAllText($unrelated, 'leave me')
        $original = @{}
        foreach ($path in @($replace, $remove, $receipt)) {
            # Different creation times expose changes hidden by close fixture timestamps.
            [IO.File]::SetCreationTimeUtc($path, [datetime]'2020-01-01Z')
            $original[$path] = @{ Text = [IO.File]::ReadAllText($path); Identity = Get-ReceiptObjectIdentity -Path $path }
        }
    }

    It 'restores exact original objects after <Phase>' -ForEach @(
        @{ Phase = 'DuringStaging' }
        @{ Phase = 'BeforeBackup' }
        @{ Phase = 'AfterBackup' }
        @{ Phase = 'AfterReplacement' }
        @{ Phase = 'DuringReceiptReplacement' }
        @{ Phase = 'BeforeCommitDecision' }
        @{ Phase = 'DuringCommitDecision' }
    ) {
        $null = Invoke-JournalChild -Action Apply -StopAt $Phase
        Assert-JournalResult -Result (Invoke-JournalChild -Action Recover) -Outcome RolledBack
        Assert-OriginalJournalFixture
        Assert-JournalCleanup
        Assert-JournalRecoveryAbsent
    }

    It 'retains incomplete bootstrap without mutating destinations' {
        $null = Invoke-JournalChild -Action Apply -StopAt DuringJournalCreation
        $result = Invoke-JournalChild -Action Recover
        $result.Code | Should -Not -Be 0
        $result.Output | Should -Match 'Incomplete journal bootstrap'
        $script:journal | Should -Exist
        $script:stage | Should -Not -Exist
        $script:backup | Should -Not -Exist
        Assert-OriginalJournalFixture
    }

    It 'retains an unverifiable stage after <Phase>' -ForEach @(
        @{ Phase = 'AfterStageCreate'; Length = 0 }
        @{ Phase = 'DuringStagePayload'; Length = 4 }
    ) {
        $null = Invoke-JournalChild -Action Apply -StopAt $Phase
        $result = Invoke-JournalChild -Action Recover
        $result.Code | Should -Not -Be 0
        $result.Output | Should -Match 'Unexpected stage'
        $script:journal | Should -Exist
        [IO.FileInfo]::new($script:stage).Length | Should -Be $Length
        Assert-OriginalJournalFixture
    }

    It 'uses the same rollback protocol for an ordinary handled failure' {
        $result = Invoke-JournalChild -Action Apply -ThrowAt DuringReceiptReplacement
        $result.Code | Should -Not -Be 0
        $result.Output | Should -Match 'Injected failure at DuringReceiptReplacement'
        Assert-OriginalJournalFixture
        Assert-JournalCleanup
    }

    It 'finishes committed cleanup after <Phase>' -ForEach @(
        @{ Phase = 'AfterCommitDecision' }
        @{ Phase = 'DuringCommittedCleanup' }
    ) {
        $null = Invoke-JournalChild -Action Apply -StopAt $Phase
        $installed = Get-ReceiptObjectIdentity -Path $replace
        Assert-JournalResult -Result (Invoke-JournalChild -Action Recover) -Outcome Committed
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'new file'
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $installed
        [IO.File]::ReadAllText($receipt) | Should -BeExactly '{"state":"new"}'
        [IO.FileInfo]::new($script:created).Length | Should -Be 0
        $remove | Should -Not -Exist
        Assert-JournalCleanup
        Assert-JournalRecoveryAbsent
    }

    It 'resumes an interrupted rollback after deleting an installed file' {
        $null = Invoke-JournalChild -Action Apply -StopAt AfterReplacement
        $null = Invoke-JournalChild -Action Recover -StopAt DuringRollback
        $replace | Should -Not -Exist
        $script:backup | Should -Exist
        Assert-JournalResult -Result (Invoke-JournalChild -Action Recover) -Outcome RolledBack
        Assert-OriginalJournalFixture
        Assert-JournalCleanup
    }

    It 'preserves recovery evidence when an external change is ambiguous: <Change>' -ForEach @(
        @{ Change = 'EditedTarget'; Phase = 'AfterReplacement' }
        @{ Change = 'ReplacedTarget'; Phase = 'AfterReplacement' }
        @{ Change = 'EditedStage'; Phase = 'BeforeBackup' }
        @{ Change = 'ReplacedStage'; Phase = 'BeforeBackup' }
        @{ Change = 'EditedBackup'; Phase = 'AfterBackup' }
        @{ Change = 'ReplacedBackup'; Phase = 'AfterBackup' }
        @{ Change = 'MissingBackup'; Phase = 'AfterBackup' }
        @{ Change = 'MissingCommittedTarget'; Phase = 'AfterCommitDecision' }
        @{ Change = 'CorruptDecision'; Phase = 'AfterCommitDecision' }
        @{ Change = 'ReplacedJournal'; Phase = 'AfterCommitDecision' }
    ) {
        $null = Invoke-JournalChild -Action Apply -StopAt $Phase
        switch ($Change) {
            'EditedTarget' { [IO.File]::WriteAllText($replace, 'external') }
            'EditedStage' { [IO.File]::WriteAllText($script:stage, 'external') }
            'EditedBackup' { [IO.File]::WriteAllText($script:backup, 'external') }
            'MissingBackup' { [IO.File]::Delete($script:backup) }
            'MissingCommittedTarget' { [IO.File]::Delete($replace) }
            'CorruptDecision' {
                $lines = [IO.File]::ReadAllLines($script:journal)
                $lines[-1] = 'invalid decision'
                [IO.File]::WriteAllText($script:journal, ($lines -join [char]10) + [char]10)
            }
            default {
                $path = switch ($Change) {
                    'ReplacedTarget' { $replace }
                    'ReplacedStage' { $script:stage }
                    'ReplacedBackup' { $script:backup }
                    'ReplacedJournal' { $script:journal }
                }
                $bytes = [IO.File]::ReadAllBytes($path)
                [IO.File]::Move($path, "$path.external")
                [IO.File]::WriteAllBytes($path, $bytes)
            }
        }
        $evidence = @(Get-ChildItem -LiteralPath $root -Recurse -Force -File |
                Where-Object { $_.Name -match $id -or $_.FullName -eq $replace } |
                Get-FileHash)
        foreach ($attempt in 1..2) {
            $result = Invoke-JournalChild -Action Recover
            $result.Code | Should -Not -Be 0
            $script:journal | Should -Exist
            foreach ($entry in $evidence) {
                (Get-FileHash -LiteralPath $entry.Path).Hash | Should -BeExactly $entry.Hash
            }
        }
    }

    It 'can roll back safely when a stage is missing but all originals are intact' {
        $null = Invoke-JournalChild -Action Apply -StopAt BeforeBackup
        [IO.File]::Delete($script:stage)
        Assert-JournalResult -Result (Invoke-JournalChild -Action Recover) -Outcome RolledBack
        Assert-OriginalJournalFixture
        Assert-JournalCleanup
    }

    It 'rejects hard-linked destinations before creating transaction state' {
        $alias = Join-Path $root 'hard-link.txt'
        $null = New-Item -ItemType HardLink -Path $alias -Target $replace -ErrorAction Stop
        $identity = $original[$replace].Identity
        (Get-ReceiptObjectIdentity -Path $alias) | Should -BeExactly $identity

        {
            & $script:receiptModule {
                param($ScriptPath, $RootPath, $TransactionId)
                . $ScriptPath
                $operations = foreach ($name in @('replace.txt', 'hard-link.txt')) {
                    @{
                        Kind = 'File'; RelativePath = $name
                        Original = Get-JournalFileState -Path (Join-Path $RootPath $name)
                        Bytes = [Text.Encoding]::UTF8.GetBytes('new file')
                    }
                }
                Invoke-ConfigurationJournal -Scope Project -Root $RootPath -Id $TransactionId -Operations $operations
            } $script:journalScript $root $id
        } | Should -Throw '*Multiple journal paths identify the same original object*'

        Assert-OriginalJournalFixture
        (Get-ReceiptObjectIdentity -Path $alias) | Should -BeExactly $identity
        [IO.File]::ReadAllText($alias) | Should -BeExactly $original[$replace].Text
        (Split-Path -Parent $script:journal) | Should -Not -Exist
        Assert-JournalCleanup
    }

    It 'rejects a checksummed journal with duplicate original identities during recovery' {
        $null = Invoke-JournalChild -Action Apply -StopAt BeforeBackup
        & $script:receiptModule {
            param($ScriptPath, $JournalPath)
            . $ScriptPath
            $header = @(Read-JournalRecord -Path $JournalPath)[0]
            $header.Operations[1].Original = $header.Operations[0].Original
            [IO.File]::WriteAllText($JournalPath, '')
            Add-JournalRecord -Path $JournalPath -Identity $header.JournalIdentity -Record $header
        } $script:journalScript $script:journal
        $result = Invoke-JournalChild -Action Recover
        $result.Code | Should -Not -Be 0
        $result.Output | Should -Match 'Multiple journal paths identify the same original object'
        $script:journal | Should -Exist
        $script:stage | Should -Exist
        Assert-OriginalJournalFixture
    }

    It 'rejects a checksummed journal with an unsafe relative path' {
        $null = Invoke-JournalChild -Action Apply -StopAt BeforeBackup
        & $script:receiptModule {
            param($ScriptPath, $JournalPath)
            . $ScriptPath
            $records = @(Read-JournalRecord -Path $JournalPath)
            $records[0].Operations[0].RelativePath = '..\outside.txt'
            [IO.File]::WriteAllText($JournalPath, '')
            Add-JournalRecord -Path $JournalPath -Identity $records[0].JournalIdentity -Record $records[0]
        } $script:journalScript $script:journal
        $result = Invoke-JournalChild -Action Recover
        $result.Code | Should -Not -Be 0
        $result.Output | Should -Match 'invalid path component'
        $script:journal | Should -Exist
        $script:stage | Should -Exist
        Assert-OriginalJournalFixture
    }

    It 'rejects a checksummed journal that assigns the original identity to the stage' {
        $null = Invoke-JournalChild -Action Apply -StopAt BeforeBackup
        & $script:receiptModule {
            param($ScriptPath, $JournalPath)
            . $ScriptPath
            $records = @(Read-JournalRecord -Path $JournalPath)
            $records[1].Identity = $records[0].Operations[0].Original.Identity
            [IO.File]::WriteAllText($JournalPath, '')
            foreach ($record in $records) {
                Add-JournalRecord -Path $JournalPath -Identity $records[0].JournalIdentity -Record $record
            }
        } $script:journalScript $script:journal
        $result = Invoke-JournalChild -Action Recover
        $result.Code | Should -Not -Be 0
        $result.Output | Should -Match 'Inconsistent journal stage identity'
        $script:journal | Should -Exist
        $script:stage | Should -Exist
        Assert-OriginalJournalFixture
    }

    It 'does not traverse a junction substituted for the receipt directory' {
        $null = Invoke-JournalChild -Action Apply -StopAt DuringReceiptReplacement
        $moved = "$receiptDir-original"
        [IO.Directory]::Move($receiptDir, $moved)
        try {
            $null = New-Item -ItemType Junction -Path $receiptDir -Target $moved -ErrorAction Stop
            $result = Invoke-JournalChild -Action Recover
            $result.Code | Should -Not -Be 0
            $result.Output | Should -Match 'reparse point'
            $script:journal | Should -Exist
        }
        finally {
            if (Get-Item -LiteralPath $receiptDir -ErrorAction SilentlyContinue) { [IO.Directory]::Delete($receiptDir) }
        }
    }

    It 'keeps user transactions in isolated local app data and can create a receipt' {
        $local = Join-Path $fixture.CaseDirectory 'local-app-data'
        $userReceipts = Join-Path $local 'DeveloperEnvironment\Receipts'
        $null = [IO.Directory]::CreateDirectory($userReceipts)
        $userJournal = Join-Path $local "DeveloperEnvironment\Transactions\$id.jsonl"
        $null = Invoke-JournalChild -Action Apply -Scope User -LocalAppDataPath $local -StopAt AfterCommitDecision
        $userJournal | Should -Exist
        $script:journal | Should -Not -Exist
        Assert-JournalResult -Result (Invoke-JournalChild -Action Recover -Scope User -LocalAppDataPath $local) -Outcome Committed
        $userJournal | Should -Not -Exist
        [IO.File]::ReadAllText((Join-Path $userReceipts 'package.json')) | Should -BeExactly '{"state":"new"}'
        [IO.File]::ReadAllText($receipt) | Should -BeExactly '{"state":"old"}'
    }

    It 'recovers a linked worktree independently of an ambiguous journal in the main worktree' {
        $null = & git -C $root -c user.name=JournalTest -c user.email=journal@example.invalid commit --quiet --allow-empty -m fixture
        $LASTEXITCODE | Should -Be 0
        $linked = Join-Path $fixture.CaseDirectory 'linked'
        $null = & git -C $root worktree add --quiet --detach $linked HEAD
        $LASTEXITCODE | Should -Be 0
        $location = & $script:receiptModule {
            param($ScriptPath, $LinkedRoot)
            . $ScriptPath
            Get-ConfigurationJournalLocation -Scope Project -Root $LinkedRoot
        } $script:journalScript $linked
        $worktreeGit = & git -C $linked rev-parse --absolute-git-dir
        $location.Transactions | Should -Be ([IO.Path]::GetFullPath((Join-Path $worktreeGit 'developer-environment\Transactions')))
        $location.Anchor | Should -Not -Be $gitDir

        $null = Invoke-JournalChild -Action Apply -StopAt DuringJournalCreation
        $mainJournalHash = (Get-FileHash -LiteralPath $script:journal).Hash
        $null = [IO.Directory]::CreateDirectory($location.Receipts)
        [IO.File]::Copy($replace, (Join-Path $linked 'replace.txt'))
        [IO.File]::Copy($remove, (Join-Path $linked 'remove.txt'))
        [IO.File]::Copy($receipt, (Join-Path $location.Receipts 'package.json'))
        & {
            $root = $linked
            $null = Invoke-JournalChild -Action Apply -StopAt AfterBackup
            $linkedJournal = Join-Path $location.Transactions "$id.jsonl"
            $linkedJournal | Should -Exist
            Assert-JournalResult -Result (Invoke-JournalChild -Action Recover) -Outcome RolledBack
            $linkedJournal | Should -Not -Exist
            [IO.File]::ReadAllText((Join-Path $root 'replace.txt')) | Should -BeExactly 'old file'
        }
        (Get-FileHash -LiteralPath $script:journal).Hash | Should -BeExactly $mainJournalHash
    }
}
