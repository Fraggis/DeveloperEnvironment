#Requires -Version 7.1

Describe 'Configuration uninstall' {
    BeforeAll {
        Get-Module DeveloperEnvironment | Remove-Module -Force
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationManifest, ConfigurationReceipt |
            Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1')
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $script:installScript = Join-Path $PSScriptRoot '..\Scripts\Install-Configuration.ps1'
        $script:uninstallScript = Join-Path $PSScriptRoot '..\Scripts\Uninstall-Configuration.ps1'
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $script:caseDirectory = $fixture.CaseDirectory
        $script:repo = $fixture.Repository
        $script:packageRoot = Join-Path $caseDirectory 'packages'
        $script:files = Join-Path $packageRoot 'example\Files'
        New-Item -ItemType Directory -Path (Join-Path $files 'nested\deep') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $files 'nested\one.txt'), 'one')
        [IO.File]::WriteAllText((Join-Path $files 'nested\deep\two.txt'), 'two')
        [IO.File]::WriteAllText((Join-Path $packageRoot 'example\manifest.json'),
            '{"name":"Example","description":"Example"}')
        & $script:installScript -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        $script:one = Join-Path $repo 'nested\one.txt'
        $script:two = Join-Path $repo 'nested\deep\two.txt'
        $script:receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration Example
        $script:receiptBytes = [IO.File]::ReadAllBytes($receiptPath)
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $caseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'uninstalls from the receipt without the package and removes empty created directories' {
        Remove-Item -LiteralPath $packageRoot -Recurse -Force
        & $script:uninstallScript -ProjectPath (Join-Path $repo 'nested') -Configuration example `
            -Confirm:$false *>&1 | Out-Null
        Test-Path -LiteralPath $one | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $repo 'nested') | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'accepts missing files and missing created directories' {
        [IO.File]::Delete($one)
        [IO.File]::Delete($two)
        [IO.Directory]::Delete((Join-Path $repo 'nested\deep'))
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        Test-Path -LiteralPath (Join-Path $repo 'nested') | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'preserves unrelated files and their installer-created directories' {
        $unrelated = Join-Path $repo 'nested\deep\user.txt'
        [IO.File]::WriteAllText($unrelated, 'user data')
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::ReadAllText($unrelated) | Should -BeExactly 'user data'
        Test-Path -LiteralPath $one | Should -BeFalse
        Test-Path -LiteralPath $two | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'preserves a pre-existing directory after removing its managed file' {
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested') | Out-Null
        & $script:installScript -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        Test-Path -LiteralPath (Join-Path $repo 'nested') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $repo 'nested\deep') | Should -BeFalse
    }

    It 'refuses a modified file before removing any other object' {
        [IO.File]::WriteAllText($two, 'modified')
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*has changed*'
        [IO.File]::ReadAllText($one) | Should -BeExactly 'one'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBytes))
    }

    It 'refuses a replacement with identical contents or another object type' -ForEach @(
        @{ Replacement = 'file' }
        @{ Replacement = 'directory' }
    ) {
        [IO.File]::Delete($two)
        if ($Replacement -eq 'file') { [IO.File]::WriteAllText($two, 'two') }
        else { New-Item -ItemType Directory -Path $two | Out-Null }
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*Receipt conflict*'
        Test-Path -LiteralPath $one | Should -BeTrue
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
    }

    It 'refuses a replaced installer-created directory' {
        [IO.File]::Delete($two)
        [IO.Directory]::Delete((Join-Path $repo 'nested\deep'))
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested\deep') | Out-Null
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*directory identity has changed*'
        Test-Path -LiteralPath $one | Should -BeTrue
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
    }

    It 'rejects a symbolic link with a changed target' {
        if (-not $suite.LinkAvailable) { Set-ItResult -Skipped -Because $suite.LinkUnavailableReason; return }
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::WriteAllText((Join-Path $packageRoot 'example\manifest.json'),
            '{"name":"Example","description":"Example","links":["**/*"]}')
        & $script:installScript -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        Remove-Item -LiteralPath $one -Force
        New-Item -ItemType SymbolicLink -Path $one -Target (Join-Path $files 'nested\deep\two.txt') | Out-Null
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*symbolic link or its target has changed*'
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
    }

    It 'rejects a replacement symbolic link even when its target is identical' {
        if (-not $suite.LinkAvailable) { Set-ItResult -Skipped -Because $suite.LinkUnavailableReason; return }
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::WriteAllText((Join-Path $packageRoot 'example\manifest.json'),
            '{"name":"Example","description":"Example","links":["**/*"]}')
        & $script:installScript -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        Remove-Item -LiteralPath $one -Force
        New-Item -ItemType SymbolicLink -Path $one -Target (Join-Path $files 'nested\one.txt') | Out-Null
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*identity has changed*'
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
        (Get-Item -LiteralPath $two -Force).LinkType | Should -BeExactly 'SymbolicLink'
    }

    It 'uninstalls dangling managed links without modifying their source' {
        if (-not $suite.LinkAvailable) { Set-ItResult -Skipped -Because $suite.LinkUnavailableReason; return }
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::WriteAllText((Join-Path $packageRoot 'example\manifest.json'),
            '{"name":"Example","description":"Example","links":["**/*"]}')
        & $script:installScript -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::Delete((Join-Path $files 'nested\one.txt'))
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::ReadAllText((Join-Path $files 'nested\deep\two.txt')) | Should -BeExactly 'two'
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $repo 'nested') | Should -BeFalse
    }

    It 'restores symbolic links and their identities after a failed uninstall' {
        if (-not $suite.LinkAvailable) { Set-ItResult -Skipped -Because $suite.LinkUnavailableReason; return }
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::WriteAllText((Join-Path $packageRoot 'example\manifest.json'),
            '{"name":"Example","description":"Example","links":["**/*"]}')
        & $script:installScript -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        $before = Get-Snapshot $repo
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected link rollback failure'
        } -ParameterFilter { $Phase -eq 'BeforeUninstallReceipt' }
        { Invoke-ConfigurationUninstall -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*injected link rollback failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt $receiptPath) -ProjectRoot $repo
    }

    It 'rolls back files and directory identities when a later step fails' {
        $before = Get-Snapshot $repo
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected uninstall failure'
        } -ParameterFilter { $Phase -eq 'BeforeUninstallReceipt' }
        { Invoke-ConfigurationUninstall -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*injected uninstall failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        $receipt = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $repo
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBytes))
    }

    It 'rolls back when a later file move fails' {
        $before = Get-Snapshot $repo
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected file move failure'
        } -ParameterFilter { $Phase -eq 'AfterUninstallMove' }
        { Invoke-ConfigurationUninstall -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*injected file move failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt $receiptPath) -ProjectRoot $repo
    }

    It 'requires an existing receipt' {
        [IO.File]::Delete($receiptPath)
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*Expected one receipt*'
        Test-Path -LiteralPath $one | Should -BeTrue
    }

    It 'does not modify files or receipt for WhatIf' {
        $before = Get-Snapshot $repo
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -WhatIf *>&1 | Out-Null
        Get-Snapshot $repo | Should -BeExactly $before
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBytes))
    }

    It 'honors confirmation response <Response>' -ForEach @(
        @{ Response = 'N'; Accepted = $false }
        @{ Response = 'Y'; Accepted = $true }
    ) {
        $scriptPath = $script:uninstallScript.Replace("'", "''")
        $projectArgument = $repo.Replace("'", "''")
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = (Get-Process -Id $PID).Path
        $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        foreach ($argument in @('-NoProfile', '-Command',
                "& '$scriptPath' -ProjectPath '$projectArgument' -Configuration Example -Confirm")) {
            $start.ArgumentList.Add($argument)
        }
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
        (Test-Path -LiteralPath $receiptPath) | Should -Be (-not $Accepted)
        (Test-Path -LiteralPath $one) | Should -Be (-not $Accepted)
    }

    It 'rejects invalid receipts and traversal without touching installed files' -ForEach @(
        @{ Invalid = '{' }
        @{ Invalid = 'traversal' }
        @{ Invalid = 'version1' }
    ) {
        if ($Invalid -eq 'traversal') {
            $data = [Text.Encoding]::UTF8.GetString($receiptBytes) | ConvertFrom-Json
            $data.files[0].destination = '..\outside.txt'
            $Invalid = $data | ConvertTo-Json -Depth 10
        }
        elseif ($Invalid -eq 'version1') {
            $data = [Text.Encoding]::UTF8.GetString($receiptBytes) | ConvertFrom-Json
            $data.schemaVersion = 1
            $data.files = @($data.files | ForEach-Object {
                @{ destination = $_.destination; type = $_.type; state = $_.state }
            })
            $data.directories = @($data.directories | ForEach-Object { $_.destination })
            $Invalid = $data | ConvertTo-Json -Depth 10
        }
        [IO.File]::WriteAllText($receiptPath, $Invalid)
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw
        Test-Path -LiteralPath $one | Should -BeTrue
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
    }

    It 'refuses a junction in a managed parent path' {
        [IO.File]::Delete($two)
        [IO.Directory]::Delete((Join-Path $repo 'nested\deep'))
        $outside = Join-Path $caseDirectory 'outside'
        New-Item -ItemType Directory -Path $outside | Out-Null
        Initialize-TestJunctionFixture -Path (Join-Path $repo 'nested\deep') -Target $outside
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*reparse point*'
        Test-Path -LiteralPath $one | Should -BeTrue
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
    }
}
