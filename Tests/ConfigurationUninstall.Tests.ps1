#Requires -Version 7.7.1

Describe 'Configuration uninstall' {
    BeforeAll {
        Get-Module DeveloperEnvironment | Remove-Module -Force
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationManifest, ConfigurationReceipt |
            Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1')
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $script:installScript = 'DeveloperEnvironment\Install-DEConfiguration'
        $script:uninstallScript = 'DeveloperEnvironment\Uninstall-DEConfiguration'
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

    It 'distinguishes proposed removal from actual removal and retained directories' {
        [IO.File]::Delete($one)
        [IO.File]::WriteAllText((Join-Path $repo 'nested\deep\user.txt'), 'user')
        $before = Get-Snapshot $repo
        $records = @(& $script:uninstallScript $repo Example -WhatIf -Verbose 4>&1 6>&1)
        $info = @($records | Where-Object { $_ -is [Management.Automation.InformationRecord] } |
            ForEach-Object { [string]$_.MessageData })
        $text = $info -join "`n"
        $text | Should -Match 'Execution mode:\s+WhatIf'
        $text | Should -Match '(?m)^  \u251C\u2500 nested\r?\n  \u2502  \u2514\u2500 Already missing \[Copy\]: one\.txt'
        $text | Should -Match '(?m)^  \u2514\u2500 nested\\deep\r?\n     \u2514\u2500 Remove \[Copy\]: two\.txt'
        $text | Should -Match 'Summary \(planned; not executed\):'
        $text | Should -Match 'Files to remove:\s+1'
        $text | Should -Match 'Managed exclusions to remove if present:\s+2'
        $text | Should -Match 'Shared exclusions to preserve:\s+0'
        $text | Should -Not -Match 'Files removed:'
        $text | Should -Not -Match 'Directory receipt entries considered'
        $text | Should -Not -Match '/nested/one\.txt|/nested/deep/two\.txt'
        ($records | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match ([regex]::Escape($two))
        ($records | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match "Remove managed exclusion if present '/nested/one\.txt'"
        Get-Snapshot $repo | Should -BeExactly $before

        $output = @(& $script:uninstallScript $repo Example -Confirm:$false -InformationAction SilentlyContinue 6>&1)
        $completed = ($output | ForEach-Object MessageData) -join "`n"
        $completed | Should -Match 'Preserve nonempty directory'
        $completed | Should -Match 'Managed exclusions to remove if present:\s+2'
        $completed | Should -Not -Match '/nested/one\.txt|/nested/deep/two\.txt'
        $completed | Should -Match '(?m)^  \u251C\u2500 Files removed:\s+1\r?$'
        $completed | Should -Match '(?m)^  \u2514\u2500 Directories removed:\s+0\r?$'
        $summaryRows = @($output | ForEach-Object { [string]$_.MessageData } |
            Where-Object { $_ -match '^  [\u251C\u2514]\u2500 (Configurations uninstalled|Files removed|Shared destinations retained|Directories removed):' })
        @($summaryRows | ForEach-Object { [regex]::Match($_, '\d+$').Index } | Sort-Object -Unique).Count |
            Should -Be 1
        $completed | Should -Not -Match 'Summary \(planned'
        Test-Path -LiteralPath $two | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $repo 'nested\deep\user.txt') | Should -BeTrue
        @($output | Where-Object { $_ -isnot [Management.Automation.InformationRecord] }) |
            Should -BeNullOrEmpty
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
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {}
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {
            throw 'injected link rollback failure'
        } -ParameterFilter { $Phase -eq 'BeforeUninstallReceipt' }
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*injected link rollback failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt $receiptPath) -ProjectRoot $repo
    }

    It 'rolls back files and directory identities when a later step fails' {
        $before = Get-Snapshot $repo
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {}
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {
            throw 'injected uninstall failure'
        } -ParameterFilter { $Phase -eq 'BeforeUninstallReceipt' }
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*injected uninstall failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        $receipt = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $repo
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBytes))
    }

    It 'rolls back when a later file move fails' {
        $before = Get-Snapshot $repo
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {}
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {
            throw 'injected file move failure'
        } -ParameterFilter { $Phase -eq 'AfterUninstallMove' }
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*injected file move failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt $receiptPath) -ProjectRoot $repo
    }

    It 'reports an uninstall failure and preserves recovery data when rollback fails' {
        $identity = Get-ReceiptObjectIdentity -Path $one
        $excludePath = Get-TestExclude $repo
        $excludeBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {}
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {
            throw 'injected uninstall failure'
        } -ParameterFilter { $Phase -eq 'AfterUninstallMove' -and $Path -eq $one }
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected rollback failure'
        } -ParameterFilter { $Phase -eq 'BeforeRollback' -and $Path -eq $one }

        $caught = $null
        try { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false 6>$null }
        catch { $caught = $_ }

        $caught | Should -Not -BeNullOrEmpty
        $caught.Exception.Message | Should -Match 'Uninstall failed: injected uninstall failure'
        $caught.Exception.Message | Should -Match 'Rollback failed:'
        $caught.Exception.Message | Should -Match ([regex]::Escape($one))
        $caught.Exception.Message | Should -Match 'injected rollback failure'
        Should -Invoke -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint -Times 1 -Exactly `
            -ParameterFilter { $Phase -eq 'AfterUninstallMove' -and $Path -eq $one }
        Should -Invoke -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint -Times 1 -Exactly `
            -ParameterFilter { $Phase -eq 'BeforeRollback' -and $Path -eq $one }
        Test-Path -LiteralPath $one | Should -BeFalse
        [IO.File]::ReadAllText($two) | Should -BeExactly 'two'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBytes))
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should -BeExactly $excludeBefore
        $stages = @(Get-ChildItem -LiteralPath $repo -Directory -Force -Filter '.developer-environment-uninstall-*')
        $stages.Count | Should -Be 1
        $backups = @(Get-ChildItem -LiteralPath $stages[0].FullName -File -Force)
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText($backups[0].FullName) | Should -BeExactly 'one'
        Get-ReceiptObjectIdentity -Path $backups[0].FullName | Should -BeExactly $identity
    }

    It 'requires an existing receipt' {
        [IO.File]::Delete($receiptPath)
        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*Expected one receipt*'
        Test-Path -LiteralPath $one | Should -BeTrue
    }

    It 'rejects an explicitly blank configuration without changing the installation' {
        $before = Get-Snapshot $repo
        { & $script:uninstallScript -ProjectPath $repo -Configuration ' ' -Confirm:$false } |
            Should -Throw '*Configuration name must not be blank*'
        Get-Snapshot $repo | Should -BeExactly $before
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
    }

    It 'does not modify files or receipt for WhatIf' {
        $before = Get-Snapshot $repo
        $excludePath = Get-TestExclude $repo
        $excludeBytes = [IO.File]::ReadAllBytes($excludePath)
        & $script:uninstallScript -ProjectPath $repo -Configuration Example -WhatIf *>&1 | Out-Null
        Get-Snapshot $repo | Should -BeExactly $before
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBytes))
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) |
            Should -BeExactly ([Convert]::ToBase64String($excludeBytes))
    }

    It 'honors explicitly disabled WhatIf and Confirm over caller preferences' {
        $oldWhatIf = $WhatIfPreference
        $oldConfirm = $ConfirmPreference
        try {
            $WhatIfPreference = $true
            $ConfirmPreference = 'High'
            & $script:uninstallScript -ProjectPath $repo -Configuration Example `
                -WhatIf:$false -Confirm:$false 6>$null
        }
        finally {
            $WhatIfPreference = $oldWhatIf
            $ConfirmPreference = $oldConfirm
        }
        Test-Path -LiteralPath $one | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'reports to the information stream without success output, including with Verbose enabled' {
        $records = @(& $script:uninstallScript -ProjectPath $repo -Configuration Example `
            -Confirm:$false -Verbose -InformationAction SilentlyContinue 6>&1 4>&1)
        @($records | Where-Object { $_ -is [Management.Automation.InformationRecord] } |
            ForEach-Object MessageData) -join "`n" | Should -Match 'Uninstall completed successfully'
        @($records | Where-Object {
            $_ -isnot [Management.Automation.InformationRecord] -and
            $_ -isnot [Management.Automation.VerboseRecord]
        }).Count | Should -Be 0
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'reports post-commit cleanup failures as warnings without undoing the uninstall' {
        Mock -ModuleName DeveloperEnvironment Undo-TransactionRecord { throw 'injected staging cleanup failure' }
        $warnings = @()
        $output = @(& $script:uninstallScript -ProjectPath $repo -Configuration Example `
            -Confirm:$false -WarningAction SilentlyContinue -WarningVariable warnings 6>$null)
        $output.Count | Should -Be 0
        ($warnings -join "`n") | Should -Match 'Uninstall committed.*injected staging cleanup failure'
        Test-Path -LiteralPath $one | Should -BeFalse
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'removes duplicate owned exclude blocks but preserves unrelated user entries' {
        $excludePath = Get-TestExclude $repo
        $original = [IO.File]::ReadAllText($excludePath)
        $lineEnding = if ($original.Contains("`r`n")) { "`r`n" }
            elseif ($original.Contains("`n")) { "`n" }
            elseif ($original.Contains("`r")) { "`r" }
            else { "`n" }
        $ownedBlock = [regex]::Match(
            $original, '# DeveloperEnvironment managed exclusion:[^\r\n]*(?:\r\n|\n|\r)[^\r\n]*(?:\r\n|\n|\r)'
        )
        $ownedBlock.Success | Should -BeTrue
        $userContent = "# user exclude entry${lineEnding}/user-owned${lineEnding}"
        if ($original.Length -gt 0 -and $original -notmatch '(?:\r\n|\n|\r)$') {
            $original += $lineEnding
        }
        [IO.File]::WriteAllText(
            $excludePath, $original + $userContent + $ownedBlock.Value, [Text.UTF8Encoding]::new($false)
        )

        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null

        $updated = [IO.File]::ReadAllText($excludePath)
        $updated | Should -Match ([regex]::Escape("# user exclude entry${lineEnding}/user-owned"))
        $updated | Should -Not -Match 'DeveloperEnvironment managed exclusion'
        Test-Path -LiteralPath $excludePath | Should -BeTrue
    }

    It 'preserves an exclude entry owned by another linked worktree until its final uninstall' {
        $worktree = Join-Path $caseDirectory 'linked-worktree'
        & git -C $repo worktree add --quiet --orphan -b uninstall-linked $worktree
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        & $script:installScript -ProjectPath $worktree -ConfigurationRoot $packageRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        $excludePath = Get-TestExclude $repo
        $original = [IO.File]::ReadAllText($excludePath)
        $original | Should -Match 'DeveloperEnvironment managed exclusion'

        & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::ReadAllText($excludePath) | Should -Match 'DeveloperEnvironment managed exclusion'
        Test-Path -LiteralPath (Join-Path $worktree 'nested\one.txt') | Should -BeTrue

        & $script:uninstallScript -ProjectPath $worktree -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::ReadAllText($excludePath) | Should -Not -Match 'DeveloperEnvironment managed exclusion'
    }

    It 'restores the exclude file when uninstall fails after destination moves' {
        $excludePath = Get-TestExclude $repo
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {}
        Mock -ModuleName DeveloperEnvironment Invoke-TransactionCheckpoint {
            throw 'injected exclude cleanup failure'
        } -ParameterFilter { $Phase -eq 'AfterUninstallExclude' }

        { & $script:uninstallScript -ProjectPath $repo -Configuration Example -Confirm:$false } |
            Should -Throw '*injected exclude cleanup failure*'

        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) | Should -BeExactly $before
        Test-Path -LiteralPath $one | Should -BeTrue
        Test-Path -LiteralPath $receiptPath | Should -BeTrue
    }

    It 'uninstalls all project configurations and makes a subsequent empty uninstall a no-op' {
        $otherFiles = Join-Path $packageRoot 'other\Files'
        New-Item -ItemType Directory -Path $otherFiles -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $otherFiles 'other.txt'), 'other')
        [IO.File]::WriteAllText((Join-Path $packageRoot 'other\manifest.json'),
            '{"name":"Other","description":"Other"}')
        & $script:installScript -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Other -Confirm:$false *>&1 | Out-Null
        $otherDestination = Join-Path $repo 'other.txt'
        $excludePath = Get-TestExclude $repo

        & $script:uninstallScript -ProjectPath $repo -Confirm:$false *>&1 | Out-Null

        Test-Path -LiteralPath $one | Should -BeFalse
        Test-Path -LiteralPath $otherDestination | Should -BeFalse
        @(Get-ConfigurationReceiptCatalog -ProjectRoot $repo) | Should -BeNullOrEmpty
        [IO.File]::ReadAllText($excludePath) | Should -Not -Match 'DeveloperEnvironment managed exclusion'
        $afterFirstUninstall = [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath))
        $noOp = @(& $script:uninstallScript -ProjectPath $repo -Confirm:$false 6>&1)
        ($noOp | ForEach-Object MessageData) -join "`n" | Should -Match 'nothing to uninstall'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($excludePath)) |
            Should -BeExactly $afterFirstUninstall
    }

    It 'honors confirmation response <Response>' -ForEach @(
        @{ Response = 'N'; Accepted = $false }
        @{ Response = 'Y'; Accepted = $true }
    ) {
        $modulePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'DeveloperEnvironment.psd1').Replace("'", "''")
        $projectArgument = $repo.Replace("'", "''")
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = (Get-Process -Id $PID).Path
        $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        foreach ($argument in @('-NoProfile', '-Command',
                "Import-Module '$modulePath' -ErrorAction Stop; Uninstall-DEConfiguration -ProjectPath '$projectArgument' -Configuration Example -Confirm")) {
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
            if ($Accepted) { $output | Should -Match 'Summary:' }
            else { $output | Should -Match 'Summary \(planned; not executed\):' }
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
