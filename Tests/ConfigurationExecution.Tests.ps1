#Requires -Version 7.7.1

Describe 'Configuration execution' {
    BeforeAll {
        Get-Module DeveloperEnvironment | Remove-Module -Force
        # Unload the whole chain so a stale ConfigurationManifest from an earlier session cannot be reused.
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationManifest, ConfigurationReceipt |
            Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1')
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1')
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive

        function Write-ExecutionManifest {
            param([object[]]$Files, [string]$Name = 'Example')
            $manifest = @{
                schemaVersion = 1; name = $Name; description = $Name; files = $Files
            } | ConvertTo-Json -Depth 5
            [IO.File]::WriteAllText((Join-Path $package 'configuration.json'), $manifest)
        }

        function Initialize-ExecutionGlobPackage {
            $files = Join-Path $package 'Files'
            New-Item -ItemType Directory -Path (Join-Path $files 'nested') -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $files 'copy.txt'), 'copy source')
            [IO.File]::WriteAllText((Join-Path $files 'nested\link.txt'), 'link source')
            [IO.File]::WriteAllText((Join-Path $files 'nested\ignored.tmp'), 'ignored')
            [IO.File]::WriteAllText((Join-Path $package 'configuration.json'),
                '{"schemaVersion":1,"name":"Example","description":"Example","links":["nested/*.txt"],"exclude":["**/*.tmp"]}')
        }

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
        $firstOutput = Invoke-TestInstallFromPlanContext $plan -Confirm:$false *>&1 | Out-String
        $firstOutput | Should -Match 'Git exclusions \(proposed\):'
        $firstOutput | Should -Match 'To add:\s+2'
        $firstOutput | Should -Not -Match '/existing\.txt|/nested/deep/two\.txt'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        [IO.File]::ReadAllText((Join-Path $repo 'nested\deep\two.txt')) | Should -BeExactly 'new two'
        [IO.File]::ReadAllText((Join-Path $repo 'unrelated.txt')) | Should -BeExactly 'leave alone'
        @(Get-Content -LiteralPath (Get-TestExclude $repo) | Where-Object { $_ -eq '/existing.txt' }).Count | Should -Be 1
        @(Get-Content -LiteralPath (Get-TestExclude $repo) | Where-Object { $_ -eq '/nested/deep/two.txt' }).Count | Should -Be 1
        $before = Get-Snapshot $repo
        $secondOutput = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) `
            -Confirm:$false *>&1 | Out-String
        $secondOutput | Should -Match 'Already present:\s+2'
        $secondOutput | Should -Not -Match 'To add:\s+[1-9]'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'reports installation plans on the information stream without pipeline output or mutations' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $before = Get-Snapshot $repo
        $output = @(Invoke-TestInstallFromPlanContext $plan -WhatIf -InformationVariable messages 6>$null)

        $output | Should -BeNullOrEmpty
        ($messages | Out-String) | Should -Match 'Configuration:\s+Example'
        ($messages | Out-String) | Should -Match 'Summary \(planned; not executed\):'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'groups proposed and completed installation results with aligned tree summaries' {
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'existing.txt' }
            @{ source = 'two.txt'; destination = 'nested/deep/two.txt' }
            @{ source = 'two.txt'; destination = 'nested/deep/other.txt' }
        )
        $before = Get-Snapshot $repo
        $records = @(Install-DEConfiguration $repo $packageRoot Example -Force -WhatIf -Verbose 4>&1 6>&1)
        $info = @($records | Where-Object { $_ -is [Management.Automation.InformationRecord] } |
            ForEach-Object { [string]$_.MessageData })
        $text = $info -join "`n"
        $text | Should -Match 'Execution mode:\s+WhatIf'
        $text | Should -Match '(?m)^Files \(proposed\):\r?$'
        $text | Should -Match '(?m)^  \u251C\u2500 \.\r?\n  \u2502  \u2514\u2500 Update \[Copy\]: existing\.txt'
        $text | Should -Match '(?m)^  \u2514\u2500 nested\\deep\r?\n     \u251C\u2500 Install \[Copy\]: (two|other)\.txt\r?\n     \u2514\u2500 Install \[Copy\]: (two|other)\.txt'
        $text | Should -Match 'Summary \(planned; not executed\):'
        $text | Should -Match '(?m)^  \u251C\u2500 Installed:\s+2\r?$'
        $text | Should -Match '(?m)^  \u2514\u2500 Unmanaged:\s+0\r?$'
        $text | Should -Match 'Configuration root:\s+packages \(full path in -Verbose\)'
        $summaryRows = @($info | Where-Object { $_ -match '^  [\u251C\u2514]\u2500 (Installed|Updated|Adopted|Unchanged|Managed|Unmanaged):' })
        @($summaryRows | ForEach-Object { [regex]::Match($_, '\d+$').Index } | Sort-Object -Unique).Count |
            Should -Be 1
        $text | Should -Not -Match ([regex]::Escape((Join-Path $package 'one.txt')))
        ($records | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match ('Proposed Update \[Copy\]: ' + [regex]::Escape((Join-Path $package 'one.txt')))
        ($records | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match ('Configuration root: ' + [regex]::Escape($packageRoot))
        Get-Snapshot $repo | Should -BeExactly $before

        $output = @(Install-DEConfiguration $repo $packageRoot Example -Force -Confirm:$false 6>&1)
        $completed = ($output | ForEach-Object MessageData) -join "`n"
        $completed | Should -Match '(?m)^Summary:\r?$'
        $completed | Should -Match '(?m)^  \u251C\u2500 Updated:\s+1\r?$'
        $completed | Should -Not -Match 'Summary \(planned'
        [IO.File]::ReadAllText((Join-Path $repo 'nested\deep\two.txt')) | Should -BeExactly 'new two'
        @($output | Where-Object { $_ -isnot [Management.Automation.InformationRecord] }) |
            Should -BeNullOrEmpty
    }

    It 'renders an empty package sensibly for installation and uninstall' {
        $emptyPackage = Join-Path $packageRoot 'empty'
        New-Item -ItemType Directory -Path (Join-Path $emptyPackage 'Files') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $emptyPackage 'manifest.json'),
            '{"name":"Empty","description":"Empty"}')
        $install = Install-DEConfiguration $repo $packageRoot Empty -Confirm:$false 6>&1 | Out-String
        $install | Should -Match '(?m)^Files \(proposed\):\r?\n  \u2514\u2500 \(none\)'
        $install | Should -Not -Match '(?m)^Git exclusions'
        $uninstall = Uninstall-DEConfiguration $repo Empty -Confirm:$false 6>&1 | Out-String
        $uninstall | Should -Match '(?m)^Files \(proposed\):\r?\n  \u2514\u2500 \(none\)'
        $uninstall | Should -Match 'Files removed:\s+0'
        $uninstall | Should -Not -Match '(?m)^Git exclusions'
    }

    It 'reports exact, covered, and new exclusions in the same installation' {
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'exact.txt' }
            @{ source = 'one.txt'; destination = 'covered/sub/file.txt' }
            @{ source = 'two.txt'; destination = 'new.txt' }
            @{ source = 'two.txt'; destination = 'opt-out.txt'; excludeFromGit = $false }
        )
        $exclude = Get-TestExclude $repo
        [IO.File]::AppendAllText($exclude, "`n/exact.txt`n/covered/`n")
        $records = @(Install-DEConfiguration $repo $packageRoot Example -Confirm:$false -Verbose 4>&1 6>&1)
        $information = @($records | Where-Object { $_ -is [Management.Automation.InformationRecord] } |
            ForEach-Object MessageData) -join "`n"
        $verbose = @($records | Where-Object { $_ -is [Management.Automation.VerboseRecord] } |
            ForEach-Object Message) -join "`n"
        $information | Should -Match 'To add:\s+1'
        $information | Should -Match 'Already present:\s+1'
        $information | Should -Match 'Already covered:\s+1'
        $information | Should -Not -Match '/exact\.txt|/covered/sub/file\.txt|/new\.txt'
        $verbose | Should -Match "Add managed exclusion '/new\.txt'"
        $verbose | Should -Match "Already present in Git exclude '/exact\.txt'"
        $verbose | Should -Match "Already covered by another Git ignore rule '/covered/sub/file\.txt'"
        $verbose | Should -Match ('Git exclude file: ' + [regex]::Escape($exclude))
        $lines = @(Get-Content -LiteralPath $exclude)
        @($lines | Where-Object { $_ -ceq '/exact.txt' }).Count | Should -Be 1
        $lines | Should -Not -Contain '/covered/sub/file.txt'
        @($lines | Where-Object { $_ -ceq '/new.txt' }).Count | Should -Be 1
    }

    It 'uses effective Git ignore rules, including negations and wildcard patterns' {
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'kept.tmp' }
            @{ source = 'two.txt'; destination = 'new.tmp' }
            @{ source = 'one.txt'; destination = 'nested/other.tmp' }
        )
        $exclude = Get-TestExclude $repo
        [IO.File]::AppendAllText($exclude, "`n*.tmp`n!new.tmp`n")
        $output = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) `
            -Confirm:$false *>&1 | Out-String
        $output | Should -Match 'Already covered:\s+2'
        $output | Should -Match 'To add:\s+1'
        $output | Should -Not -Match '/kept\.tmp|/nested/other\.tmp|/new\.tmp'
        $lines = @(Get-Content -LiteralPath $exclude)
        $lines | Should -Not -Contain '/kept.tmp'
        $lines | Should -Not -Contain '/nested/other.tmp'
        $lines | Should -Contain '/new.tmp'
    }

    It 'honors ignore rules outside the local exclude file' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'covered.txt' })
        [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "*.txt`n")
        $exclude = Get-TestExclude $repo
        $before = [IO.File]::ReadAllBytes($exclude)
        $output = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) `
            -Confirm:$false *>&1 | Out-String
        $output | Should -Match 'Already covered:\s+1'
        $output | Should -Not -Match '/covered\.txt'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($exclude)) |
            Should -BeExactly ([Convert]::ToBase64String($before))
    }

    It 'reports all exclusion outcomes during WhatIf without modifying the project' {
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'exact.txt' }
            @{ source = 'one.txt'; destination = 'covered/file.txt' }
            @{ source = 'two.txt'; destination = 'new.txt' }
        )
        [IO.File]::AppendAllText((Get-TestExclude $repo), "`n/exact.txt`n/covered/`n")
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $before = Get-Snapshot $repo
        $output = Invoke-TestInstallFromPlanContext $plan -WhatIf *>&1 | Out-String
        $output | Should -Match 'Already present:\s+1'
        $output | Should -Match 'Already covered:\s+1'
        $output | Should -Match 'To add:\s+1'
        $output | Should -Not -Match '/exact\.txt|/covered/file\.txt|/new\.txt'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'installs an empty source and recognizes it on a second run' {
        [IO.File]::WriteAllBytes((Join-Path $package 'empty.txt'), [byte[]]@())
        Write-ExecutionManifest @(@{ source = 'empty.txt'; destination = 'empty.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        (Get-Item -LiteralPath (Join-Path $repo 'empty.txt')).Length | Should -Be 0
        $before = Get-Snapshot $repo
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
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
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected empty copy failure*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'does not modify anything during WhatIf' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $before = Get-Snapshot $repo
        Invoke-TestInstallFromPlanContext $plan -WhatIf
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'honors confirmation response <Response>' -ForEach @(
        @{ Response = 'N'; Accepted = $false }
        @{ Response = 'Y'; Accepted = $true }
    ) {
        $before = Get-Snapshot $repo
        $moduleManifest = (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1').Replace("'", "''")
        $projectArgument = $repo.Replace("'", "''")
        $packageArgument = $packageRoot.Replace("'", "''")
        $command = "Import-Module '$moduleManifest' -ErrorAction Stop; " +
            "`$result = @(Install-DEConfiguration -ProjectPath '$projectArgument' " +
            "-ConfigurationRoot '$packageArgument' -Configuration Example -Force -Confirm " +
            '-InformationAction Continue); ' +
            "if (`$result.Count -gt 0) { throw 'unexpected success-stream output' }"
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
            $process.StandardInput.WriteLine($(if ($Accepted) { 'N' } else { 'Y' }))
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
        if ($Accepted) {
            [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        }
        else {
            Get-Snapshot $repo | Should -BeExactly $before
        }
    }

    It 'rejects a stale plan at the public command boundary before mutation' {
        $planned = New-ConfigurationPlan $repo $packageRoot Example -Force
        $stalePlan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $stalePlan.Entries[0].SourceBytes = [Text.Encoding]::UTF8.GetBytes('different planned content')
        $plans = [Collections.Queue]::new()
        $plans.Enqueue($planned)
        $plans.Enqueue($stalePlan)
        Mock -ModuleName DeveloperEnvironment New-ConfigurationPlan { $plans.Dequeue() }
        $before = Get-Snapshot $repo

        {
            Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot `
                -Configuration Example -Force -Confirm:$false
        } | Should -Throw '*plan is stale*'

        Get-Snapshot $repo | Should -BeExactly $before
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        Test-Path -LiteralPath (Join-Path $repo 'nested\deep\two.txt') | Should -BeFalse
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeFalse
    }

    It 'preserves transaction and rollback failures through the public command on the legacy path' {
        Mock -ModuleName ConfigurationExecution Test-JournalVolume { $false }
        $rollbackPaths = [Collections.Generic.List[string]]::new()
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            if ($Phase -eq 'AfterCopy' -and $Path.EndsWith('two.txt')) {
                throw 'injected public transaction failure'
            }
            if ($Phase -eq 'BeforeRollback') {
                $rollbackPaths.Add($Path)
                if ($Path.EndsWith('existing.txt')) {
                    throw 'injected public rollback failure'
                }
            }
        }
        $caught = $null
        $output = @()
        try {
            $output = @(Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot `
                    -Configuration Example -Force -Confirm:$false -InformationAction SilentlyContinue)
        }
        catch { $caught = $_ }

        $caught.Exception.Message | Should -Match 'injected public transaction failure'
        $caught.Exception.Message | Should -Match 'Rollback failed'
        $caught.Exception.Message | Should -Match 'injected public rollback failure'
        $output | Should -BeNullOrEmpty
        $rollbackPaths.Count | Should -BeGreaterThan 1
        $rollbackPaths[0] | Should -Match 'nested[\\/]deep[\\/]two\.txt$'
        $rollbackPaths.IndexOf((Join-Path $repo 'existing.txt')) | Should -BeGreaterThan 0
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        [IO.File]::ReadAllText((Join-Path $repo 'unrelated.txt')) | Should -BeExactly 'leave alone'
        $backups = @(Get-ChildItem -LiteralPath $repo -Filter '.developer-environment-*.backup')
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText($backups[0].FullName) | Should -BeExactly 'original'
        $caught.Exception.Message | Should -Not -Match 'Installation committed'
    }

    It 'refuses a stale plan without overwriting changed data' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        [IO.File]::WriteAllText((Join-Path $repo 'existing.txt'), 'changed')
        $current = New-ConfigurationPlan $repo $packageRoot Example -Force
        $plans = [Collections.Queue]::new()
        $plans.Enqueue($plan)
        $plans.Enqueue($current)
        Mock -ModuleName DeveloperEnvironment New-ConfigurationPlan { $plans.Dequeue() }
        $before = Get-Snapshot $repo
        {
            Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot `
                -Configuration Example -Force -Confirm:$false
        } | Should -Throw '*stale*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rejects a plan modified after planning without changing the filesystem' {
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $modifiedPlan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $modifiedPlan.Entries[0].ReceiptOwned = $true
        $plans = [Collections.Queue]::new()
        $plans.Enqueue($plan)
        $plans.Enqueue($modifiedPlan)
        Mock -ModuleName DeveloperEnvironment New-ConfigurationPlan { $plans.Dequeue() }
        $before = Get-Snapshot $repo
        {
            Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot `
                -Configuration Example -Force -Confirm:$false
        } | Should -Throw '*stale*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rejects an outdated planner result before executing any operation' {
        $outdatedPlan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $outdatedPlan.Entries[0].PSObject.Properties.Remove('ReceiptOwned')
        Mock -ModuleName DeveloperEnvironment New-ConfigurationPlan { $outdatedPlan }
        $before = Get-Snapshot $repo
        {
            Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot `
                -Configuration Example -Force -Confirm:$false
        } |
            Should -Throw "*Incompatible configuration plan*ReceiptOwned*"
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'rolls back when a tracked ignore rule negates the Git exclusion' {
        [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!nested/deep/two.txt`n")
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $before = Get-Snapshot $repo
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*Git does not ignore*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'checks effective Git ignore rules even when the plan has no changes' {
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false
        [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "!nested/deep/two.txt`n")
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $before = Get-Snapshot $repo
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*Git does not ignore*'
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
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*injected execution failure*'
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
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*injected symlink denial*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'removes a directory created before its creation command fails on the legacy path' {
        Mock -ModuleName ConfigurationExecution Test-JournalVolume { $false }
        Mock -ModuleName ConfigurationExecution New-Item {
            if ($ItemType -ne 'Directory') { throw 'unexpected item type' }
            [IO.Directory]::CreateDirectory($Path) | Out-Null
            if ($Path.EndsWith('deep')) { throw 'injected directory creation failure' }
        }
        $before = Get-Snapshot $repo
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*injected directory creation failure*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'preserves a durable directory stage when creation fails before its identity is recorded' {
        Mock -ModuleName ConfigurationExecution New-Item {
            $null = [IO.Directory]::CreateDirectory($Path)
            throw 'injected directory creation failure'
        } -ParameterFilter { $ItemType -eq 'Directory' -and [IO.Path]::GetFileName($Path) -like '.developer-environment-txn-*.stage' }

        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } |
            Should -Throw '*injected directory creation failure*Recovery incomplete*Unexpected stage*'
        (Join-Path $repo 'nested') | Should -Not -Exist
        @(Get-ChildItem -LiteralPath $repo -Directory -Force -Filter '.developer-environment-txn-*.stage').Count |
            Should -Be 1
        @(Get-PendingProjectJournal -Root $repo).Count | Should -Be 1
    }

    It 'removes a newly created Git exclude file after a partial write fails' {
        Remove-Item -LiteralPath (Get-TestExclude $repo)
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected exclusion failure'
        } -ParameterFilter { $Phase -eq 'DuringExclude' }
        $before = Get-Snapshot $repo
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*injected exclusion failure*'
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
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false } |
            Should -Throw '*injected execution failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        [IO.Directory]::GetLastWriteTimeUtc((Join-Path $repo 'nested')) | Should -Be $timestamp
        [IO.Directory]::GetLastWriteTimeUtc($repo) | Should -Be $timestamp
    }

    It 'documents and validates manual cleanup after a committed installation backup warning on the legacy path' {
        Mock -ModuleName ConfigurationExecution Test-JournalVolume { $false }
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected cleanup failure'
        } -ParameterFilter { $Phase -eq 'BeforeBackupCleanup' }
        $warnings = @()
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) `
            -Confirm:$false -WarningVariable warnings
        ($warnings -join ' ') | Should -Match 'committed.*backup cleanup failed'
        $backups = @(Get-ChildItem -LiteralPath $repo -Filter '.developer-environment-*.backup')
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        ($warnings -join ' ') | Should -Match 'do not restore this backup'
        ($warnings -join ' ') | Should -Match 'Remove-Item -LiteralPath .* -WhatIf'
        $source = Join-Path $package 'one.txt'
        $destination = Join-Path $repo 'existing.txt'
        (Get-FileHash -LiteralPath $source).Hash | Should -BeExactly (Get-FileHash -LiteralPath $destination).Hash
        [IO.File]::ReadAllText($backups[0].FullName) | Should -BeExactly 'original'
        Remove-Item -LiteralPath $backups[0].FullName -WhatIf
        Test-Path -LiteralPath $backups[0].FullName | Should -BeTrue
        [IO.File]::WriteAllText((Join-Path $repo 'existing.txt'), 'unexpected change')
        (Get-FileHash -LiteralPath $source).Hash | Should -Not -BeExactly (Get-FileHash -LiteralPath $destination).Hash
        Test-Path -LiteralPath $backups[0].FullName | Should -BeTrue
        [IO.File]::WriteAllText((Join-Path $repo 'existing.txt'), 'new one')
        (Get-FileHash -LiteralPath $source).Hash | Should -BeExactly (Get-FileHash -LiteralPath $destination).Hash
        Remove-Item -LiteralPath $backups[0].FullName -Force
        Test-Path -LiteralPath $backups[0].FullName | Should -BeFalse
        if (Test-Path -LiteralPath $backups[0].FullName) {
            Remove-Item -LiteralPath $backups[0].FullName -Force
        }
        Test-Path -LiteralPath $destination | Should -BeTrue
        [IO.File]::ReadAllText($destination) | Should -BeExactly 'new one'
    }

    It 'reports the original and rollback failures without overwriting the remaining file on the legacy path' {
        Mock -ModuleName ConfigurationExecution Test-JournalVolume { $false }
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterCopy' -and $Path.EndsWith('two.txt') }
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected rollback failure'
        } -ParameterFilter { $Phase -eq 'BeforeRollback' -and $Path.EndsWith('two.txt') }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $caught = $null
        try { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } catch { $caught = $_ }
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
        try { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'injected execution failure'
        $caught.Exception.Message | Should -Match 'Recovery incomplete.*Unexpected backup'
        [IO.File]::Exists((Join-Path $repo 'existing.txt')) | Should -BeFalse
        $backups = @(Get-ChildItem -LiteralPath $repo -Filter '.developer-environment-*.backup')
        $backups.Count | Should -Be 1
        [IO.File]::ReadAllText($backups[0].FullName) | Should -BeExactly 'unexpected contents'
    }

    It 'does not overwrite an exclusion changed after installation wrote it on the legacy path' {
        Mock -ModuleName ConfigurationExecution Test-JournalVolume { $false }
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            [IO.File]::WriteAllText($Path, 'unexpected exclusion')
            throw 'injected execution failure'
        } -ParameterFilter { $Phase -eq 'AfterExclude' }
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $caught = $null
        try { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'injected execution failure'
        $caught.Exception.Message | Should -Match 'Rollback failed'
        [IO.File]::ReadAllText((Get-TestExclude $repo)) | Should -BeExactly 'unexpected exclusion'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        [IO.File]::Exists((Join-Path $repo 'nested\deep\two.txt')) | Should -BeFalse
    }

    It 'preserves durable recovery evidence when <Failure> prevents rollback' -ForEach @(
        @{ Failure = 'the rollback checkpoint fails'; ChangeExclude = $false; Expected = 'injected rollback failure' }
        @{ Failure = 'the published exclude changed'; ChangeExclude = $true; Expected = 'Cannot safely roll back' }
    ) {
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        if ($ChangeExclude) {
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
                [IO.File]::WriteAllText($Path, 'unexpected exclusion')
                throw 'injected execution failure'
            } -ParameterFilter { $Phase -eq 'AfterExclude' }
        }
        else {
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
                throw 'injected execution failure'
            } -ParameterFilter { $Phase -eq 'BeforeCommitDecision' }
            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
                throw 'injected rollback failure'
            } -ParameterFilter { $Phase -eq 'BeforeRollback' }
        }
        $caught = $null
        try { Install-DEConfiguration $repo $packageRoot Example -Force -Confirm:$false }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'injected execution failure'
        $caught.Exception.Message | Should -Match 'Recovery incomplete'
        $caught.Exception.Message | Should -Match $Expected
        @(Get-PendingProjectJournal -Root $repo).Count | Should -Be 1
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
        if ($ChangeExclude) {
            [IO.File]::ReadAllText((Get-TestExclude $repo)) | Should -BeExactly 'unexpected exclusion'
        }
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
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*injected execution failure*'
        Get-Snapshot $worktree | Should -BeExactly $before
    }

    It 'preserves a shared exclude until the final linked-worktree claim is released by an update' {
        $worktree = Join-Path $caseDirectory 'linked-worktree'
        & git -C $repo worktree add --quiet --orphan -b test-worktree $worktree
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }

        $install = @{ ConfigurationRoot = $packageRoot; Configuration = 'Example'; Confirm = $false
            InformationAction = 'SilentlyContinue' }
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        foreach ($project in @($repo, $worktree)) {
            Install-DEConfiguration -ProjectPath $project @install
        }
        $excludePath = Get-TestExclude $repo
        $originalExclude = [IO.File]::ReadAllText($excludePath)
        $originalExclude | Should -Match '/managed\.txt'

        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt'; excludeFromGit = $false })
        $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration Example
        $originalReceipt = [IO.File]::ReadAllText($receiptPath)
        Install-DEConfiguration -ProjectPath $repo @install -WhatIf
        [IO.File]::ReadAllText($receiptPath) | Should -BeExactly $originalReceipt
        [IO.File]::ReadAllText($excludePath) | Should -BeExactly $originalExclude

        Install-DEConfiguration -ProjectPath $repo @install
        [IO.File]::ReadAllText($excludePath) | Should -BeExactly $originalExclude
        (Read-ConfigurationReceipt -Path $receiptPath -Configuration Example).ExcludePatterns | Should -Not -Contain '/managed.txt'
        [IO.File]::ReadAllText((Join-Path $worktree 'managed.txt')) | Should -BeExactly 'new one'

        Install-DEConfiguration -ProjectPath $worktree @install
        [IO.File]::ReadAllText($excludePath) | Should -Not -Match '/managed\.txt'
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
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*injected execution failure*'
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
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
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
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected execution failure*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'installs a mixed copy and symbolic link when link creation is available' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'existing.txt' }
            @{ source = 'two.txt'; destination = 'nested/two.txt'; installMode = 'SymbolicLink' }
        )
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false
        (Get-Item -LiteralPath (Join-Path $repo 'nested\two.txt') -Force).LinkType | Should -Be 'SymbolicLink'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'new one'
    }

    It 'previews resolved glob actions without modifying the project' {
        Initialize-ExecutionGlobPackage
        $before = Get-Snapshot $repo
        $output = Install-DEConfiguration `
            -ProjectPath $repo -ConfigurationRoot $packageRoot -Configuration Example -WhatIf *>&1 | Out-String
        $output | Should -Match 'Install \[Copy\].*copy\.txt'
        $output | Should -Match 'Install \[SymbolicLink\].*link\.txt'
        $output | Should -Not -Match 'ignored\.tmp'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'installs, receipts, and updates both glob deployment types' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Initialize-ExecutionGlobPackage
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $receipt = Read-ConfigurationReceipt $receiptPath Example
        $receipt.Files.Count | Should -Be 2
        ($receipt.Files | Where-Object Destination -eq 'copy.txt').Type | Should -BeExactly 'Copy'
        ($receipt.Files | Where-Object Destination -eq 'nested\link.txt').Type | Should -BeExactly 'SymbolicLink'
        (Get-Item -LiteralPath (Join-Path $repo 'nested\link.txt') -Force).Target |
            Should -BeExactly (Join-Path $package 'Files\nested\link.txt')
        $before = Get-Snapshot $repo
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        Get-Snapshot $repo | Should -BeExactly $before
        [IO.File]::WriteAllText((Join-Path $package 'Files\copy.txt'), 'updated copy')
        [IO.File]::WriteAllText((Join-Path $package 'Files\nested\link.txt'), 'updated link')
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [IO.File]::ReadAllText((Join-Path $repo 'copy.txt')) | Should -BeExactly 'updated copy'
        [IO.File]::ReadAllText((Join-Path $repo 'nested\link.txt')) | Should -BeExactly 'updated link'
        $updated = Read-ConfigurationReceipt $receiptPath Example
        $updated.InstallationId | Should -BeExactly $receipt.InstallationId
        { Assert-ConfigurationReceiptState $updated $repo } | Should -Not -Throw
    }

    It 'rolls back both glob-selected types on a later failure' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Initialize-ExecutionGlobPackage
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected mixed failure'
        } -ParameterFilter { $Phase -eq 'AfterLink' }
        $before = Get-Snapshot $repo
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected mixed failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeFalse
    }

    It 'retains ownership and symlink protection for glob-selected destinations' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Initialize-ExecutionGlobPackage
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [IO.File]::WriteAllText((Join-Path $repo 'copy.txt'), 'modified')
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*Receipt conflict*'
        [IO.File]::WriteAllText((Join-Path $repo 'copy.txt'), 'copy source')
        [IO.File]::WriteAllText((Join-Path $package 'configuration.json'),
            '{"schemaVersion":1,"name":"Example","description":"Example","exclude":["**/*.tmp"]}')
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*Copy destination is not a regular file*'
    }

    It 'allows identical glob copies to share ownership while protecting modified files' {
        Initialize-ExecutionGlobPackage
        [IO.File]::WriteAllText((Join-Path $package 'configuration.json'),
            '{"schemaVersion":1,"name":"Example","description":"Example","include":["copy.txt"]}')
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $other = Join-Path $packageRoot 'other'
        New-Item -ItemType Directory -Path (Join-Path $other 'Files') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $other 'Files\copy.txt'), 'copy source')
        [IO.File]::WriteAllText((Join-Path $other 'manifest.json'), '{"name":"Other","description":"Other"}')
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Other -Force) -Confirm:$false
        @(Get-ConfigurationReceiptCatalog $repo | ForEach-Object {
            $_.Files | Where-Object Destination -eq 'copy.txt'
        }).Count | Should -Be 2
        [IO.File]::WriteAllText((Join-Path $repo 'copy.txt'), 'modified')
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*Receipt conflict*'
    }

    It 'plans and executes an empty glob selection' {
        Initialize-ExecutionGlobPackage
        [IO.File]::WriteAllText((Join-Path $package 'configuration.json'),
            '{"schemaVersion":1,"name":"Example","description":"Example","include":[]}')
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $plan.Entries.Count | Should -Be 0
        Invoke-TestInstallFromPlanContext $plan -Confirm:$false
        (Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo Example) Example).Files.Count | Should -Be 0
    }

    It 'rejects a glob plan if the selected files change after planning' {
        Initialize-ExecutionGlobPackage
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        [IO.File]::WriteAllText((Join-Path $package 'Files\added.txt'), 'new')
        $current = New-ConfigurationPlan $repo $packageRoot Example
        $plans = [Collections.Queue]::new()
        $plans.Enqueue($plan)
        $plans.Enqueue($current)
        Mock -ModuleName DeveloperEnvironment New-ConfigurationPlan { $plans.Dequeue() }
        $before = Get-Snapshot $repo
        {
            Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot `
                -Configuration Example -Confirm:$false
        } | Should -Throw '*plan is stale*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'creates a receipt, repeats unchanged and updates a managed copy' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'nested') | Out-Null
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'nested/deep/one.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $receipt = Read-ConfigurationReceipt $receiptPath Example
        $receipt.SchemaVersion | Should -Be 4
        $receipt.Files.Count | Should -Be 1
        $receipt.Files[0].Destination | Should -BeExactly 'nested\deep\one.txt'
        $receipt.Directories.Count | Should -Be 1
        $receipt.Directories[0].Destination | Should -BeExactly 'nested\deep'
        { Assert-ConfigurationReceiptState $receipt $repo } | Should -Not -Throw
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $before
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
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
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo Example) Example
        $receipt.Files.Count | Should -Be 0
        $receipt.Directories.Count | Should -Be 0
    }

    It 'adopts an identical regular file without changing it and validates future updates' {
        $file = Join-Path $repo 'identical.txt'
        [IO.File]::WriteAllText($file, 'new one')
        [IO.File]::SetLastWriteTimeUtc($file, [datetime]'2020-01-02T03:04:05Z')
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'identical.txt' })
        $identity = Get-ReceiptObjectIdentity $file
        $before = Get-Item -LiteralPath $file
        $output = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) `
            -Confirm:$false *>&1 | Out-String
        $output | Should -Match 'Unchanged \[Copy, unmanaged\]'
        $output | Should -Match 'Unmanaged:\s+1'
        $output | Should -Match 'Use -Force'
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        (Read-ConfigurationReceipt $receiptPath Example).Files.Count | Should -Be 0

        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $plan.Entries[0].Action | Should -BeExactly 'AdoptCopy'
        $output = Invoke-TestInstallFromPlanContext $plan -Confirm:$false *>&1 | Out-String
        $output | Should -Match 'Adopt \[Copy\]'
        $output | Should -Match 'Adopted:\s+1'
        $output | Should -Match 'Managed:\s+1'
        (Get-ReceiptObjectIdentity $file) | Should -BeExactly $identity
        (Get-Item -LiteralPath $file).LastWriteTimeUtc | Should -Be $before.LastWriteTimeUtc
        (Get-Item -LiteralPath $file).Attributes | Should -Be $before.Attributes
        $receipt = Read-ConfigurationReceipt $receiptPath Example
        $receipt.Files.Count | Should -Be 1
        $receipt.Directories.Count | Should -Be 0
        $receipt.Files[0].Identity | Should -BeExactly $identity
        $receipt.Files[0].State | Should -BeExactly (Get-FileHash $file -Algorithm SHA256).Hash.ToLowerInvariant()
        $receipt.Files[0].Type | Should -BeExactly 'Copy'
        { Assert-ConfigurationReceiptState $receipt $repo } | Should -Not -Throw
        $repeat = New-ConfigurationPlan $repo $packageRoot Example -Force
        $repeat.Entries[0].Action | Should -BeExactly 'Unchanged'
        $repeat.Entries[0].ReceiptOwned | Should -BeTrue
        $output = Invoke-TestInstallFromPlanContext $repeat -Confirm:$false *>&1 | Out-String
        $output | Should -Match 'Unchanged \[Copy\]'
        $output | Should -Not -Match 'Unchanged \[Copy, unmanaged\]'
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [IO.File]::ReadAllText($file) | Should -BeExactly 'updated source'
        { Assert-ConfigurationReceiptState (Read-ConfigurationReceipt $receiptPath Example) $repo } | Should -Not -Throw
    }

    It 'protects an adopted file after external <Change>' -ForEach @(
        @{ Change = 'modification' }
        @{ Change = 'identical replacement' }
    ) {
        $file = Join-Path $repo 'identical.txt'
        [IO.File]::WriteAllText($file, 'new one')
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'identical.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false
        if ($Change -eq 'modification') { [IO.File]::WriteAllText($file, 'external edit') }
        else {
            $replacement = Join-Path $repo 'replacement.txt'
            [IO.File]::WriteAllText($replacement, 'new one')
            [IO.File]::Delete($file)
            [IO.File]::Move($replacement, $file)
        }
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*Receipt conflict*'
    }

    It 'previews adoption and unmanaged outcomes without changing an existing receipt or exclusions' {
        $file = Join-Path $repo 'identical.txt'
        [IO.File]::WriteAllText($file, 'new one')
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'identical.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $receiptBytes = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $snapshot = Get-Snapshot $repo
        $identity = Get-ReceiptObjectIdentity $file
        $preview = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) -WhatIf *>&1 | Out-String
        $preview | Should -Match 'Adopt \[Copy\]'
        $preview | Should -Match 'Summary \(planned; not executed\)'
        $preview | Should -Match 'Adopted:\s+1'
        $preview | Should -Match 'Managed:\s+1'
        $preview | Should -Match 'Already present:\s+1'
        $preview | Should -Not -Match '/identical\.txt'
        $plain = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -WhatIf *>&1 | Out-String
        $plain | Should -Match 'Unchanged \[Copy, unmanaged\]'
        $plain | Should -Match 'Summary \(planned; not executed\)'
        $plain | Should -Match 'Unmanaged:\s+1'
        Get-Snapshot $repo | Should -BeExactly $snapshot
        (Get-ReceiptObjectIdentity $file) | Should -BeExactly $identity
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $receiptBytes
    }

    It 'reports distinct install, update, adopt and unchanged outcomes once per file' {
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'managed.txt' }
            @{ source = 'two.txt'; destination = 'steady.txt' }
        )
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [IO.File]::WriteAllText((Join-Path $repo 'identical.txt'), 'new two')
        [IO.File]::WriteAllText((Join-Path $repo 'unmanaged.txt'), 'new two')
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'managed.txt' }
            @{ source = 'two.txt'; destination = 'identical.txt' }
            @{ source = 'two.txt'; destination = 'unmanaged.txt' }
            @{ source = 'two.txt'; destination = 'installed.txt' }
            @{ source = 'two.txt'; destination = 'existing.txt' }
            @{ source = 'two.txt'; destination = 'steady.txt' }
        )
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $plan.Entries.Action | Should -Contain 'ReplaceCopy'
        $plan.Entries.Action | Should -Contain 'AdoptCopy'
        $preview = Invoke-TestInstallFromPlanContext $plan -WhatIf *>&1 | Out-String
        $preview | Should -Match 'Summary \(planned; not executed\)'
        $output = Invoke-TestInstallFromPlanContext $plan -Confirm:$false *>&1 | Out-String
        foreach ($text in @($preview, $output)) {
            @($text -split "`r?`n" | Where-Object { $_ -match '^\s*[\u2502 ]\s*[\u251C\u2514]\u2500 (Install|Update|Adopt|Unchanged) \[' }).Count | Should -Be 6
            $text | Should -Match 'Installed:\s+1'
            $text | Should -Match 'Updated:\s+2'
            $text | Should -Match 'Adopted:\s+2'
            $text | Should -Match 'Unchanged:\s+1'
            $text | Should -Match 'Managed:\s+6'
            $text | Should -Match 'Unmanaged:\s+0'
            $text | Should -Match 'To add:\s+[1-9]'
        }
        $output | Should -Not -Match 'Summary \(planned'
        $repeat = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false *>&1 | Out-String
        $repeat | Should -Match 'Unchanged:\s+6'
        $repeat | Should -Match 'Managed:\s+6'
    }

    It 'requires Force for a different unmanaged file and backs it up instead of adopting it' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'existing.txt' })
        { New-ConfigurationPlan $repo $packageRoot Example } | Should -Throw '*use -Force*'
        $plan = New-ConfigurationPlan $repo $packageRoot Example -Force
        $plan.Entries[0].Action | Should -BeExactly 'ReplaceCopy'
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'stop after backup'
        } -ParameterFilter { $Phase -eq 'AfterBackup' }
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*stop after backup*'
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeFalse
    }

    It 'rolls back mixed adoption and replacement at <Phase>' -ForEach @(
        @{ Phase = 'BeforeReceiptStage' }
        @{ Phase = 'AfterReceiptReplace' }
    ) {
        $file = Join-Path $repo 'identical.txt'
        [IO.File]::WriteAllText($file, 'new one')
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'identical.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $receiptBytes = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $identity = Get-ReceiptObjectIdentity $file
        Write-ExecutionManifest @(
            @{ source = 'one.txt'; destination = 'identical.txt' }
            @{ source = 'two.txt'; destination = 'existing.txt' }
        )
        $snapshot = Get-Snapshot $repo
        $script:receiptFailurePhase = $Phase
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected mixed adoption failure'
        } -ParameterFilter { $Phase -eq $script:receiptFailurePhase }
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false } |
            Should -Throw '*injected mixed adoption failure*'
        Get-Snapshot $repo | Should -BeExactly $snapshot
        (Get-ReceiptObjectIdentity $file) | Should -BeExactly $identity
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $receiptBytes
    }

    It 'refuses a same-content object swapped during adoption before receipt commit' {
        $script:adoptionFile = Join-Path $repo 'identical.txt'
        $script:replacementFile = Join-Path $repo 'replacement.txt'
        [IO.File]::WriteAllText($script:adoptionFile, 'new one')
        [IO.File]::WriteAllText($script:replacementFile, 'new one')
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'identical.txt' })
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            [IO.File]::Delete($script:adoptionFile)
            [IO.File]::Move($script:replacementFile, $script:adoptionFile)
        } -ParameterFilter { $Phase -eq 'BeforeReceiptReplace' }
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) -Confirm:$false } |
            Should -Throw '*identity has changed*'
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeFalse
        [IO.File]::ReadAllText($script:adoptionFile) | Should -BeExactly 'new one'
    }

    It 'does not adopt an existing symbolic link even with Force' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $file = Join-Path $repo 'link.txt'
        Initialize-TestSymbolicLinkFixture -Path $file -Target (Join-Path $package 'one.txt')
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'link.txt'; installMode = 'SymbolicLink' })
        $output = Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example -Force) `
            -Confirm:$false *>&1 | Out-String
        $output | Should -Match 'Unchanged \[SymbolicLink, unmanaged\]'
        (Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo Example) Example).Files.Count | Should -Be 0
        (Get-Item -LiteralPath $file -Force).LinkType | Should -BeExactly 'SymbolicLink'
    }

    It 'preserves a modified managed file even with Force' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $file = Join-Path $repo 'managed.txt'
        [IO.File]::WriteAllText($file, 'user edit')
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*has changed*'
        [IO.File]::ReadAllText($file) | Should -BeExactly 'user edit'
    }

    It 'prevents another configuration from claiming an owned file' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'nested/owned.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $other = Join-Path $packageRoot 'other'
        New-Item -ItemType Directory -Path $other | Out-Null
        [IO.File]::WriteAllText((Join-Path $other 'source.txt'), 'other')
        @{
            schemaVersion = 1; name = 'Other'; description = 'Other'
            files = @(@{ source = 'source.txt'; destination = 'NESTED/OWNED.TXT' })
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $other 'configuration.json') -Encoding utf8
        { New-ConfigurationPlan $repo $packageRoot Other -Force } | Should -Throw '*ownership conflict*'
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
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false

        $other = Join-Path $packageRoot 'other'
        New-Item -ItemType Directory -Path $other | Out-Null
        [IO.File]::WriteAllText((Join-Path $other 'source.txt'), 'nested config')
        @{
            schemaVersion = 1; name = 'Other'; description = 'Other'
            files = @(@{ source = 'source.txt'; destination = 'SHARED/nested/child.txt' })
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $other 'configuration.json') -Encoding utf8

        $plan = New-ConfigurationPlan $repo $packageRoot Other
        $plan.Directories | Should -Contain (Join-Path $repo 'SHARED\nested')
        Invoke-TestInstallFromPlanContext $plan -Confirm:$false
        [IO.File]::ReadAllText((Join-Path $repo 'shared\nested\child.txt')) | Should -BeExactly 'nested config'
        $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $repo)
        $catalog.Count | Should -Be 2
        { New-ConfigurationPlan $repo $packageRoot Example } | Should -Not -Throw
    }

    It 'allows multiple configurations to share pre-existing directories without claiming them' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'shared') | Out-Null
        Write-ExecutionManifest -Name 'Example' -Files @(@{ source = 'one.txt'; destination = 'shared/one.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false

        $other = Join-Path $packageRoot 'other'
        New-Item -ItemType Directory -Path $other | Out-Null
        [IO.File]::WriteAllText((Join-Path $other 'source.txt'), 'second config')
        @{
            schemaVersion = 1; name = 'Other'; description = 'Other'
            files = @(@{ source = 'source.txt'; destination = 'shared/two.txt' })
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $other 'configuration.json') -Encoding utf8
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Other) -Confirm:$false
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
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected receipt failure*'
        Get-Snapshot $repo | Should -BeExactly $before
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
    }

    It 'restores the previous receipt and managed file after receipt replacement fails' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected receipt failure'
        } -ParameterFilter { $Phase -eq 'AfterReceiptReplace' }
        { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false } |
            Should -Throw '*injected receipt failure*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        [IO.File]::ReadAllText((Join-Path $repo 'managed.txt')) | Should -BeExactly 'new one'
        { Assert-ConfigurationReceiptState (Read-ConfigurationReceipt $receiptPath Example) $repo } | Should -Not -Throw
    }

    It 'refuses a replaced object even if the contents are identical' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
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
        { Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot -Configuration Example -Force -Confirm:$false } |
            Should -Throw '*Invalid receipt*'
        Get-Snapshot $repo | Should -BeExactly $before
        [IO.File]::ReadAllText((Join-Path $repo 'existing.txt')) | Should -BeExactly 'original'
        [IO.File]::ReadAllText($path) | Should -BeExactly $Contents
    }

    It 'keeps ownership of previously installed files removed from the manifest' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'one.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        Write-ExecutionManifest @(@{ source = 'two.txt'; destination = 'two.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo Example) Example
        $receipt.Files.Destination | Should -Contain 'one.txt'
        $receipt.Files.Destination | Should -Contain 'two.txt'
        [IO.File]::ReadAllText((Join-Path $repo 'one.txt')) | Should -BeExactly 'new one'
    }

    It 'runs the public module command and keeps WhatIf read-only' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'one.txt' })
        $preview = Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot `
            -Configuration Example -WhatIf *>&1 | Out-String
        $preview | Should -Match 'Install \[Copy\]'
        $preview | Should -Match 'Install \[Copy\]: one\.txt'
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $repo 'one.txt') | Should -BeFalse
        Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $packageRoot -Configuration Example -Confirm:$false
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo Example) | Should -BeTrue
        [IO.File]::ReadAllText((Join-Path $repo 'one.txt')) | Should -BeExactly 'new one'
    }

    It 'preserves a committed receipt backup and documents safe manual cleanup on the legacy path' {
        Mock -ModuleName ConfigurationExecution Test-JournalVolume { $false }
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        $script:receiptDirectory = Split-Path -Parent $receiptPath
        [IO.File]::WriteAllText((Join-Path $package 'one.txt'), 'updated source')
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {}
        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            throw 'injected receipt backup cleanup failure'
        } -ParameterFilter { $Phase -eq 'BeforeBackupCleanup' -and (Split-Path -Parent $Path) -eq $script:receiptDirectory }
        $warnings = @()
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) `
            -Confirm:$false -WarningVariable warnings
        $backup = @(Get-ChildItem -LiteralPath $script:receiptDirectory -Filter '*.backup')
        $backup.Count | Should -Be 1
        ($warnings -join ' ') | Should -Match 'committed.*receipt backup cleanup failed'
        ($warnings -join ' ') | Should -Match 'do not restore this backup'
        ($warnings -join ' ') | Should -Match 'Remove-Item -LiteralPath .* -WhatIf'
        $receipt = Read-ConfigurationReceipt -Path $receiptPath -Configuration Example
        $receipt.SchemaVersion | Should -Be 4
        { Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $repo } | Should -Not -Throw
        Remove-Item -LiteralPath $backup[0].FullName -WhatIf
        Test-Path -LiteralPath $backup[0].FullName | Should -BeTrue
        Remove-Item -LiteralPath $backup[0].FullName -Force
        Test-Path -LiteralPath $backup[0].FullName | Should -BeFalse
        if (Test-Path -LiteralPath $backup[0].FullName) {
            Remove-Item -LiteralPath $backup[0].FullName -Force
        }
        { Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt $receiptPath Example) `
                -ProjectRoot $repo } | Should -Not -Throw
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
        try { Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false }
        catch { $caught = $_ }
        $caught.Exception.Message | Should -Match 'Recovery incomplete.*Cannot safely roll back'
        [IO.File]::ReadAllText($script:managedFile) | Should -BeExactly 'new one'
        [IO.File]::ReadAllText($script:movedFile) | Should -BeExactly 'new one'
    }

    It 'rejects a stale receipt plan and treats an absent receipt as unowned' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $receiptPath = Get-ConfigurationReceiptPath $repo Example
        [IO.File]::WriteAllText($receiptPath, '{')
        { Invoke-TestInstallFromPlanContext $plan -Confirm:$false } | Should -Throw '*Invalid receipt*'
        [IO.File]::ReadAllText((Join-Path $repo 'managed.txt')) | Should -BeExactly 'new one'
        [IO.File]::Delete($receiptPath)
        $path = Join-Path $repo 'managed.txt'
        [IO.File]::Delete($path)
        $plan = New-ConfigurationPlan $repo $packageRoot Example
        $plan.Entries[0].Action | Should -BeExactly 'CreateCopy'
    }

    It 'detects a deleted managed object when its receipt is still present' {
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
        [IO.File]::Delete((Join-Path $repo 'managed.txt'))
        { New-ConfigurationPlan $repo $packageRoot Example -Force } | Should -Throw '*missing*'
    }

    It 'refuses to replace an installed symbolic link when its manifest changes' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        Write-ExecutionManifest @(@{ source = 'one.txt'; destination = 'managed.txt'; installMode = 'SymbolicLink' })
        Invoke-TestInstallFromPlanContext (New-ConfigurationPlan $repo $packageRoot Example) -Confirm:$false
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
