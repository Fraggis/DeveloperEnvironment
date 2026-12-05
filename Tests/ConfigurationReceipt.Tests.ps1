#Requires -Version 7.0

Describe 'Configuration receipt validation' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestsDirectory $PSScriptRoot -TestDrive $TestDrive
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $script:caseDirectory = $fixture.CaseDirectory
        $script:repo = $fixture.Repository
        $script:receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration 'Example'
        New-Item -ItemType Directory -Path (Split-Path -Parent $receiptPath) -Force | Out-Null
        $script:receipt = @{
            schemaVersion = 1
            configuration = 'Example'
            installationId = [guid]::NewGuid().ToString('D')
            updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
            files = @(@{ destination = 'nested/file.txt'; type = 'Copy'; state = ('a' * 64) })
            directories = @('nested')
        }
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $caseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'returns no receipt when the file is absent without creating it' {
        Read-ConfigurationReceipt -Path $receiptPath -Configuration Example | Should -BeNullOrEmpty
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'reads a valid receipt and retains its exact bytes' {
        $json = $receipt | ConvertTo-Json -Depth 6
        [IO.File]::WriteAllText($receiptPath, $json)
        $result = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        $result.Configuration | Should -BeExactly 'Example'
        $result.InstallationId | Should -BeExactly $receipt.installationId
        $result.Files[0].Destination | Should -BeExactly (Join-Path 'nested' 'file.txt')
        $result.Files[0].State | Should -BeExactly ('a' * 64)
        $result.Directories | Should -Contain 'nested'
        [Convert]::ToBase64String($result.OriginalBytes) |
            Should -BeExactly ([Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)))
    }

    It 'rejects malformed or invalid receipt <Case>' -ForEach @(
        @{ Case = 'malformed JSON'; Change = 'malformed' }
        @{ Case = 'unsupported version'; Change = 'version' }
        @{ Case = 'missing field'; Change = 'missing' }
        @{ Case = 'wrong file type'; Change = 'type' }
        @{ Case = 'invalid hash'; Change = 'hash' }
        @{ Case = 'traversal'; Change = 'path' }
        @{ Case = 'duplicate destination'; Change = 'duplicate' }
        @{ Case = 'file parent conflict'; Change = 'ancestor' }
        @{ Case = 'configuration mismatch'; Change = 'name' }
        @{ Case = 'invalid timestamp'; Change = 'time' }
    ) {
        switch ($Change) {
            'version' { $receipt.schemaVersion = 2 }
            'missing' { $receipt.Remove('installationId') }
            'type' { $receipt.files[0].type = 'Other' }
            'hash' { $receipt.files[0].state = 'not-a-hash' }
            'path' { $receipt.files[0].destination = '../outside' }
            'duplicate' { $receipt.files += $receipt.files[0] }
            'ancestor' { $receipt.directories += 'nested/file.txt/child' }
            'name' { $receipt.configuration = 'Other' }
            'time' { $receipt.updatedUtc = 'yesterday' }
        }
        $json = if ($Change -eq 'malformed') { '{' } else { $receipt | ConvertTo-Json -Depth 6 }
        [IO.File]::WriteAllText($receiptPath, $json)
        $before = [IO.File]::ReadAllBytes($receiptPath)
        { Read-ConfigurationReceipt -Path $receiptPath -Configuration Example } | Should -Throw '*Invalid receipt*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($before))
    }

    It 'rejects duplicate JSON properties' {
        [IO.File]::WriteAllText($receiptPath, '{"schemaVersion":1,"schemaVersion":1}')
        { Read-ConfigurationReceipt -Path $receiptPath -Configuration Example } | Should -Throw '*duplicate property*'
    }

    It 'verifies file contents and detects modification or deletion' {
        $directory = Join-Path $repo 'nested'
        New-Item -ItemType Directory -Path $directory | Out-Null
        $file = Join-Path $directory 'file.txt'
        [IO.File]::WriteAllText($file, 'installed')
        $receipt.files[0].state = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        $parsed = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Not -Throw
        [IO.File]::WriteAllText($file, 'modified')
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Throw '*has changed*'
        [IO.File]::Delete($file)
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Throw '*missing*'
    }

    It 'rejects a directory in place of a recorded file' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested\file.txt') -Force | Out-Null
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        $parsed = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Throw '*regular file*'
    }

    It 'refuses a junction in a recorded parent path' {
        if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Junctions are Windows-specific.'; return }
        $outside = Join-Path $caseDirectory 'outside'
        New-Item -ItemType Directory -Path $outside | Out-Null
        Initialize-TestJunctionFixture -Path (Join-Path $repo 'nested') -Target $outside
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        $parsed = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Throw '*reparse point*'
    }

    It 'detects a changed or missing recorded symbolic link without reading its target' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $link = Join-Path $repo 'link.txt'
        $target = Join-Path $caseDirectory 'missing-target'
        Initialize-TestSymbolicLinkFixture -Path $link -Target $target
        $receipt.files = @(@{ destination = 'link.txt'; type = 'SymbolicLink'; state = $target })
        $receipt.directories = @()
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        $parsed = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Not -Throw
        Remove-Item -LiteralPath $link -Force
        Initialize-TestSymbolicLinkFixture -Path $link -Target (Join-Path $caseDirectory 'other-target')
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Throw '*has changed*'
        Remove-Item -LiteralPath $link -Force
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Throw '*missing*'
    }

    It 'resolves a different receipt path in a linked worktree' {
        $worktree = Join-Path $caseDirectory 'worktree'
        & git -C $repo worktree add --quiet --orphan -b test-worktree $worktree
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        $worktreePath = Get-ConfigurationReceiptPath -ProjectRoot $worktree -Configuration 'Example'
        $worktreePath | Should -Not -BeExactly $receiptPath
        $worktreePath | Should -Match 'worktrees'
    }
}
