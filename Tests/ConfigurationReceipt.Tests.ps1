#Requires -Version 7.7.1

Describe 'Configuration receipt validation' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive

        function Write-TestOwnershipReceipt {
            param([string]$Configuration, [string[]]$Directories)

            $receipt = @{
                schemaVersion = 4
                configuration = $Configuration
                installationId = [guid]::NewGuid().ToString('D')
                updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
                files = @()
                directories = @($Directories | ForEach-Object {
                    @{ destination = $_; identity = ('a' * 40) }
                })
                configurationRoot = @{ path = $script:caseDirectory; identity = ('b' * 40) }
                excludePatterns = @()
            }
            $path = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration $Configuration
            [IO.File]::WriteAllText($path, ($receipt | ConvertTo-Json -Depth 6))
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $script:caseDirectory = $fixture.CaseDirectory
        $script:repo = $fixture.Repository
        $script:receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration 'Example'
        New-Item -ItemType Directory -Path (Split-Path -Parent $receiptPath) -Force | Out-Null
        $script:receipt = @{
            schemaVersion = 4
            configuration = 'Example'
            installationId = [guid]::NewGuid().ToString('D')
            updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
            files = @(@{
                destination = 'nested/file.txt'; type = 'Copy'; state = ('a' * 64); identity = ('b' * 40)
                provenance = @(@{ provider = 'Example'; source = 'nested/file.txt'; dependencyChains = @(,@('Example')) })
            })
            directories = @(@{ destination = 'nested'; identity = ('c' * 40) })
            configurationRoot = [ordered]@{ path = $script:caseDirectory; identity = ('d' * 40) }
            excludePatterns = @()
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
        $result.Directories[0].Destination | Should -BeExactly 'nested'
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
            'version' { $receipt.schemaVersion = 99 }
            'missing' { $receipt.Remove('installationId') }
            'type' { $receipt.files[0].type = 'Other' }
            'hash' { $receipt.files[0].state = 'not-a-hash' }
            'path' { $receipt.files[0].destination = '../outside' }
            'duplicate' { $receipt.files += $receipt.files[0] }
            'ancestor' { $receipt.directories += @{ destination = 'nested/file.txt/child'; identity = ('d' * 40) } }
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
        [IO.File]::WriteAllText($receiptPath, '{"schemaVersion":4,"schemaVersion":4}')
        { Read-ConfigurationReceipt -Path $receiptPath -Configuration Example } | Should -Throw '*duplicate property*'
    }

    It 'clearly rejects unsupported receipt versions without modifying them' -ForEach @(
        @{ Version = 2 }
        @{ Version = 3 }
        @{ Version = 6 }
        @{ Version = 99 }
    ) {
        $receipt.schemaVersion = $Version
        $json = $receipt | ConvertTo-Json -Depth 6
        [IO.File]::WriteAllText($receiptPath, $json)
        { Read-ConfigurationReceipt -Path $receiptPath -Configuration Example } |
            Should -Throw "*Unsupported receipt schemaVersion '$Version'*expected 4 or 5*"
        [IO.File]::ReadAllText($receiptPath) | Should -BeExactly $json
    }

    Context 'Version 4 configuration root' {
        BeforeEach {
            $receipt.schemaVersion = 4
            $receipt.files = @()
            $receipt.directories = @()
            $receipt.configurationRoot = [ordered]@{ path = $caseDirectory; identity = ('b' * 40) }
        }

        It 'reads the recorded configuration root' {
            [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
            $result = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
            $result.SchemaVersion | Should -Be 4
            $result.ConfigurationRoot.Path | Should -BeExactly $caseDirectory
            $result.ConfigurationRoot.Identity | Should -BeExactly ('b' * 40)
        }

        It 'rejects <Case>' -ForEach @(
            @{ Case = 'a version 4 receipt without a configuration root'; Change = 'missing' }
            @{ Case = 'an invalid configuration root identity'; Change = 'identity' }
            @{ Case = 'a relative configuration root path'; Change = 'relative' }
        ) {
            switch ($Change) {
                'missing' { $receipt.Remove('configurationRoot') }
                'identity' { $receipt.configurationRoot.identity = 'not-an-identity' }
                'relative' { $receipt.configurationRoot.path = 'relative\root' }
            }
            [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
            { Read-ConfigurationReceipt -Path $receiptPath -Configuration Example } | Should -Throw '*Invalid receipt*'
        }

        It 'records a configuration root by path and filesystem identity' {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Object identity is Windows-specific.'; return }
            $origin = Get-ConfigurationRootOrigin -ConfigurationRoot (Join-Path $caseDirectory '.')
            $origin.path | Should -BeExactly ([IO.Path]::GetFullPath($caseDirectory).TrimEnd('\'))
            $origin.identity | Should -BeExactly (Get-ReceiptObjectIdentity -Path $caseDirectory)
        }
    }

    It 'reads filesystem identity beyond Win32 MAX_PATH' -Skip:(-not $IsWindows) {
        $directory = $TestDrive
        while ($directory.Length -lt 260) {
            $directory = Join-Path $directory ('segment-' + ('x' * 40))
        }
        $null = [IO.Directory]::CreateDirectory($directory)
        $path = Join-Path $directory 'receipt.json'
        $path.Length | Should -BeGreaterThan 260
        $aliasPath = Join-Path $directory 'renamed.json'
        [IO.File]::WriteAllText($path, '{}')
        try {
            $identity = Get-ReceiptObjectIdentity -Path $path
            $identity | Should -Match '^[0-9a-f]{40}$'
            [IO.File]::Move($path, $aliasPath)
            Get-ReceiptObjectIdentity -Path $aliasPath | Should -BeExactly $identity
        }
        finally {
            [IO.File]::Delete($path)
            [IO.File]::Delete($aliasPath)
        }
    }

    It 'discovers valid receipts by configuration identity' {
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $repo)
        $catalog.Count | Should -Be 1
        $catalog[0].Configuration | Should -BeExactly 'Example'
    }

    It 'rejects a receipt stored under a different configuration identity' {
        $otherPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration 'Other'
        [IO.File]::WriteAllText($otherPath, ($receipt | ConvertTo-Json -Depth 6))
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*expected configuration identity*'
        Test-Path -LiteralPath $otherPath | Should -BeTrue
    }

    It 'rejects overlapping ownership already present in the catalog' {
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        $receipt.configuration = 'Other'
        $receipt.installationId = [guid]::NewGuid().ToString('D')
        $otherPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration 'Other'
        [IO.File]::WriteAllText($otherPath, ($receipt | ConvertTo-Json -Depth 6))
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*ownership conflict*'
        Test-Path -LiteralPath $otherPath | Should -BeTrue
    }

    It 'rejects exact directory claims with Windows case-insensitive comparison' {
        Write-TestOwnershipReceipt -Configuration 'One' -Directories @('Shared\Cache')
        Write-TestOwnershipReceipt -Configuration 'Two' -Directories @('shared\cache')
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*directory*already owned*'
    }

    It 'allows distinct ancestor and descendant directory ownership' {
        Write-TestOwnershipReceipt -Configuration 'One' -Directories @('Shared')
        Write-TestOwnershipReceipt -Configuration 'Two' -Directories @('Shared\Nested')
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Not -Throw
    }

    It 'rejects an invalid or unexpected catalog entry instead of ignoring it' {
        [IO.File]::WriteAllText($receiptPath, '{')
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*Invalid receipt*'
        [IO.File]::Delete($receiptPath)
        [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $receiptPath) 'unexpected.txt'), 'user data')
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*Unexpected item*'
    }

    It 'rejects duplicate paths using Windows case and separator semantics' {
        $duplicate = $receipt.files[0].Clone()
        $duplicate.destination = 'NESTED\FILE.TXT'
        $receipt.files += $duplicate
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        { Read-ConfigurationReceipt -Path $receiptPath -Configuration Example } | Should -Throw '*duplicate path*'
    }

    It 'distinguishes different filesystem objects with identical contents' {
        if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Object identity is Windows-specific.'; return }
        $first = Join-Path $repo 'first.txt'
        $second = Join-Path $repo 'second.txt'
        [IO.File]::WriteAllText($first, 'identical')
        [IO.File]::WriteAllText($second, 'identical')
        $identity = Get-ReceiptObjectIdentity -Path $first
        $identity | Should -Match '^[0-9a-f]{40}$'
        Get-ReceiptObjectIdentity -Path $first | Should -BeExactly $identity
        Get-ReceiptObjectIdentity -Path $second | Should -Not -BeExactly $identity
        $directory = Join-Path $repo 'directory'
        New-Item -ItemType Directory -Path $directory | Out-Null
        $directoryIdentity = Get-ReceiptObjectIdentity -Path $directory
        $directoryIdentity | Should -Match '^[0-9a-f]{40}$'
        Get-ReceiptObjectIdentity -Path $directory | Should -BeExactly $directoryIdentity
        Get-ReceiptObjectIdentity -Path $repo | Should -Not -BeExactly $directoryIdentity
    }

    It 'rejects a replacement object with identical contents in a version 4 receipt' {
        if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Object identity is Windows-specific.'; return }
        $file = Join-Path $repo 'file.txt'
        $replacement = Join-Path $repo 'replacement.txt'
        [IO.File]::WriteAllText($file, 'identical')
        [IO.File]::WriteAllText($replacement, 'identical')
        $receipt.schemaVersion = 4
        $receipt.files = @(@{
            destination = 'file.txt'; type = 'Copy'
            state = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
            identity = Get-ReceiptObjectIdentity -Path $file
            provenance = @(@{ provider = 'Example'; source = 'file.txt'; dependencyChains = @(,@('Example')) })
        })
        $receipt.directories = @()
        [IO.File]::WriteAllText($receiptPath, ($receipt | ConvertTo-Json -Depth 6))
        $parsed = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Not -Throw
        [IO.File]::Delete($file)
        [IO.File]::Move($replacement, $file)
        { Assert-ConfigurationReceiptState -Receipt $parsed -ProjectRoot $repo } | Should -Throw '*identity has changed*'
    }

    It 'verifies file contents and detects modification or deletion' {
        $directory = Join-Path $repo 'nested'
        New-Item -ItemType Directory -Path $directory | Out-Null
        $file = Join-Path $directory 'file.txt'
        [IO.File]::WriteAllText($file, 'installed')
        $receipt.files[0].state = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        $receipt.files[0].identity = Get-ReceiptObjectIdentity -Path $file
        $receipt.directories[0].identity = Get-ReceiptObjectIdentity -Path $directory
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
        $receipt.files = @(@{
            destination = 'link.txt'
            type = 'SymbolicLink'
            state = $target
            identity = Get-ReceiptObjectIdentity -Path $link
            provenance = @(@{
                provider = 'Example'
                source = 'link-source.txt'
                dependencyChains = @(,@('Example'))
            })
        })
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

    It 'identifies a symbolic link object rather than its target' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $target = Join-Path $caseDirectory 'link-target.txt'
        $link = Join-Path $repo 'link-object.txt'
        [IO.File]::WriteAllText($target, 'target')
        Initialize-TestSymbolicLinkFixture -Path $link -Target $target
        $linkIdentity = Get-ReceiptObjectIdentity -Path $link
        $targetIdentity = Get-ReceiptObjectIdentity -Path $target
        $linkIdentity | Should -Match '^[0-9a-f]{40}$'
        $linkIdentity | Should -Not -BeExactly $targetIdentity
        Get-ReceiptObjectIdentity -Path $link | Should -BeExactly $linkIdentity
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
