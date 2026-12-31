#Requires -Version 7.7.1

Describe 'Bidirectional configuration synchronization' {
    BeforeAll {
        Get-Module DeveloperEnvironment | Remove-Module -Force
        Get-Module ConfigurationSync, ConfigurationExecution, ConfigurationPlan,
            ConfigurationManifest, ConfigurationReceipt | Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $script:syncScript = 'DeveloperEnvironment\Sync-DEConfiguration'
        $script:installScript = 'DeveloperEnvironment\Install-DEConfiguration'

        function Initialize-SyncFixture {
            param(
                [string[]]$FileNames = @('nested folder\settings.json'),
                [switch]$LinkMode
            )

            $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
            $packageRoot = Join-Path $fixture.CaseDirectory 'configuration packages with spaces'
            $package = Join-Path $packageRoot 'package'
            $filesRoot = Join-Path $package 'Files'
            New-Item -ItemType Directory -Path $filesRoot -Force | Out-Null
            $manifest = @{
                schemaVersion = 1
                name = 'Example'
                description = 'Sync test package'
                include = @('**/*')
            }
            if ($LinkMode) { $manifest.links = @('**/*') }
            foreach ($name in $FileNames) {
                $sourcePath = Join-Path $filesRoot $name
                New-Item -ItemType Directory -Path (Split-Path -Parent $sourcePath) -Force | Out-Null
                [IO.File]::WriteAllText($sourcePath, "baseline:$name")
            }
            [IO.File]::WriteAllText(
                (Join-Path $package 'manifest.json'),
                ($manifest | ConvertTo-Json -Depth 6)
            )
            $result = [pscustomobject]@{
                CaseDirectory = $fixture.CaseDirectory
                Project = $fixture.Repository
                ConfigurationRoot = $packageRoot
                Package = $package
                FilesRoot = $filesRoot
                Names = $FileNames
            }
            if (-not $LinkMode) {
                & $script:installScript -ProjectPath $result.Project `
                    -ConfigurationRoot $result.ConfigurationRoot -Configuration Example `
                    -Confirm:$false *>&1 | Out-Null
            }
            else {
                & $script:installScript -ProjectPath $result.Project `
                    -ConfigurationRoot $result.ConfigurationRoot -Configuration Example `
                    -Confirm:$false *>&1 | Out-Null
            }
            return $result
        }

        function Get-SyncReceipt {
            param($Fixture)
            $path = Get-ConfigurationReceiptPath -ProjectRoot $Fixture.Project -Configuration Example
            return Read-ConfigurationReceipt -Path $path -Configuration Example
        }

        function Invoke-SyncFixture {
            param($Fixture)
            & $script:syncScript -ProjectPath $Fixture.Project `
                -ConfigurationRoot $Fixture.ConfigurationRoot -Configuration Example `
                -Confirm:$false *>&1 | Out-String
        }
    }

    BeforeEach {
        $script:fixture = Initialize-SyncFixture
        $script:relative = 'nested folder\settings.json'
        $script:source = Join-Path $fixture.FilesRoot $relative
        $script:projectFile = Join-Path $fixture.Project $relative
        $script:receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $fixture.Project -Configuration Example
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'resolves the project root from its receipt (WhatIf: <Preview>)' -ForEach @(
        @{ Preview = $false }
        @{ Preview = $true }
    ) {
        [IO.File]::WriteAllText($source, 'source update')
        $beforeReceipt = (Get-FileHash $receiptPath).Hash
        & $syncScript -ProjectPath $fixture.Project -Configuration Example `
            -WhatIf:$Preview -Confirm:$false 6>$null
        if ($Preview) {
            [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
            (Get-FileHash $receiptPath).Hash | Should -BeExactly $beforeReceipt
        }
        else { [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'source update' }
    }

    It 'requires the current path when the recorded root has moved and accepts its identity' {
        $moved = Join-Path $fixture.CaseDirectory 'moved packages'
        Rename-Item -LiteralPath $fixture.ConfigurationRoot -NewName (Split-Path -Leaf $moved)
        $beforeReceipt = (Get-FileHash $receiptPath).Hash
        { & $syncScript -ProjectPath $fixture.Project -Configuration Example -WhatIf 6>$null } |
            Should -Throw '*Cannot locate*ConfigurationRoot*'
        & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $moved `
            -Configuration Example -WhatIf 6>$null
        (Get-FileHash $receiptPath).Hash | Should -BeExactly $beforeReceipt
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
    }

    It 'rejects a foreign explicit root even when it contains the same package' {
        $foreign = Join-Path $fixture.CaseDirectory 'foreign packages'
        Copy-Item -LiteralPath $fixture.ConfigurationRoot -Destination $foreign -Recurse
        [IO.File]::WriteAllText($projectFile, 'local change')
        $beforeReceipt = (Get-FileHash $receiptPath).Hash
        { & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $foreign `
                -Configuration Example -WhatIf 6>$null } | Should -Throw '*ForeignConfigurationRoot*'
        (Get-FileHash $receiptPath).Hash | Should -BeExactly $beforeReceipt
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'local change'
        [IO.File]::ReadAllText($source) | Should -BeExactly "baseline:$relative"
    }

    It 'does not update a shared destination owned by a foreign root' {
        $foreign = Join-Path $fixture.CaseDirectory 'foreign packages'
        Copy-Item -LiteralPath $fixture.ConfigurationRoot -Destination $foreign -Recurse
        $other = Join-Path $foreign 'other'
        Copy-Item -LiteralPath (Join-Path $foreign 'package') -Destination $other -Recurse
        $manifestPath = Join-Path $other 'manifest.json'
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        $manifest.name = 'Other'
        [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 6))
        & $installScript -ProjectPath $fixture.Project -ConfigurationRoot $foreign `
            -Configuration Other -Confirm:$false *>&1 | Out-Null
        $otherReceipt = Get-ConfigurationReceiptPath $fixture.Project Other
        $beforeReceipt = (Get-FileHash $receiptPath).Hash
        $beforeOther = (Get-FileHash $otherReceipt).Hash
        [IO.File]::WriteAllText($source, 'source update')
        $report = & $syncScript -ProjectPath $fixture.Project -Configuration Example -Confirm:$false 6>&1 | Out-String
        $report | Should -Match 'different configuration root'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        (Get-FileHash $receiptPath).Hash | Should -BeExactly $beforeReceipt
        (Get-FileHash $otherReceipt).Hash | Should -BeExactly $beforeOther
    }

    It 'rejects an invalid inferred root before planning and leaves state untouched' {
        [IO.File]::WriteAllText((Join-Path $fixture.Package 'manifest.json'), '{ not json')
        $beforeReceipt = (Get-FileHash $receiptPath).Hash
        Mock -ModuleName ConfigurationSync Get-ConfigurationSyncPlan { throw 'Planning ran' }
        { & $syncScript -ProjectPath $fixture.Project -Configuration Example -WhatIf 6>$null } |
            Should -Throw '*Invalid ConfigurationRoot*'
        Should -Invoke -ModuleName ConfigurationSync Get-ConfigurationSyncPlan -Times 0 -Exactly
        (Get-FileHash $receiptPath).Hash | Should -BeExactly $beforeReceipt
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [IO.File]::ReadAllText($source) | Should -BeExactly "baseline:$relative"
    }

    It 'rejects an unsupported project receipt without inferring a root' {
        $data = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json
        $data.schemaVersion = 3
        [IO.File]::WriteAllText($receiptPath, ($data | ConvertTo-Json -Depth 20))
        $beforeReceipt = (Get-FileHash $receiptPath).Hash
        { & $syncScript -ProjectPath $fixture.Project -Configuration Example -WhatIf 6>$null } |
            Should -Throw '*Unsupported receipt schemaVersion*'
        (Get-FileHash $receiptPath).Hash | Should -BeExactly $beforeReceipt
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [IO.File]::ReadAllText($source) | Should -BeExactly "baseline:$relative"
    }

    It 'reports a missing selected receipt when no root is supplied' {
        Remove-Item -LiteralPath $receiptPath
        { & $syncScript -ProjectPath $fixture.Project -Configuration Example -WhatIf 6>$null } |
            Should -Throw '*No installation receipt*'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [IO.File]::ReadAllText($source) | Should -BeExactly "baseline:$relative"
    }

    It 'leaves files and receipt unchanged when neither side changed' {
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'Destination updates:\s+0'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $before
        [IO.File]::ReadAllText($source) | Should -BeExactly "baseline:$relative"
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
    }

    It 'plans the <Case> relationship without changing files or the receipt' -ForEach @(
        @{ Case = 'unchanged'; SourceText = 'baseline'; ProjectText = 'baseline'; Action = 'Unchanged'; Advance = $false }
        @{ Case = 'source-only'; SourceText = 'source'; ProjectText = 'baseline'; Action = 'ToProject'; Advance = $false }
        @{ Case = 'project-only'; SourceText = 'baseline'; ProjectText = 'project'; Action = 'ToSource'; Advance = $false }
        @{ Case = 'identical edits'; SourceText = 'same'; ProjectText = 'same'; Action = 'Unchanged'; Advance = $true }
        @{ Case = 'divergent edits'; SourceText = 'source'; ProjectText = 'project'; Action = 'Conflict'; Advance = $false }
    ) {
        $baseline = "baseline:$relative"
        $sourceContent = if ($SourceText -eq 'baseline') { $baseline } else { $SourceText }
        $projectContent = if ($ProjectText -eq 'baseline') { $baseline } else { $ProjectText }
        [IO.File]::WriteAllText($source, $sourceContent)
        [IO.File]::WriteAllText($projectFile, $projectContent)
        $receiptBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $plan = Get-ConfigurationSyncPlan -ProjectPath $fixture.Project `
            -ConfigurationRoot $fixture.ConfigurationRoot -Configuration Example
        $entry = @($plan.Entries)[0]
        $entry.Action | Should -BeExactly $Action
        $entry.BaselineAdvance | Should -Be $Advance
        $entry.SourceHash | Should -BeExactly (Get-FileHash $source -Algorithm SHA256).Hash.ToLowerInvariant()
        $entry.ProjectHash | Should -BeExactly (Get-FileHash $projectFile -Algorithm SHA256).Hash.ToLowerInvariant()
        $entry.SourceIdentity | Should -BeExactly (Get-ReceiptObjectIdentity -Path $source)
        $entry.ProjectIdentity | Should -BeExactly (Get-ReceiptObjectIdentity -Path $projectFile)
        if ($Action -eq 'Conflict') { $entry.Reason | Should -Match 'Both copies changed differently' }
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $receiptBefore
        [IO.File]::ReadAllText($source) | Should -BeExactly $sourceContent
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly $projectContent
    }

    It 'emits the receipt replacement record only after executing a project update' {
        $unchanged = @(& $syncScript -ProjectPath $fixture.Project -Configuration Example -Confirm:$false 6>$null)
        $unchanged.Count | Should -Be 0
        [IO.File]::WriteAllText($source, 'source update')
        $preview = @(& $syncScript -ProjectPath $fixture.Project -Configuration Example -WhatIf 6>$null)
        $preview.Count | Should -Be 0
        $output = @(& $syncScript -ProjectPath $fixture.Project -Configuration Example -Confirm:$false 6>$null)
        $output.Count | Should -Be 1
        $output[0].Path | Should -BeExactly $receiptPath
        $output[0].OriginalIdentity | Should -Not -BeNullOrEmpty
        $output[0].InstalledIdentity | Should -BeExactly (Get-ReceiptObjectIdentity -Path $receiptPath)
        Test-Path -LiteralPath $output[0].BackupPath | Should -BeFalse
    }

    It 'keeps project reporting and preferences unchanged when colouring the heading' {
        $rendering = $PSStyle.OutputRendering
        $beforeReceipt = (Get-FileHash $receiptPath).Hash
        $beforeSource = [IO.File]::ReadAllText($source)
        $beforeProject = [IO.File]::ReadAllText($projectFile)
        try {
            & (Get-Module ConfigurationSync) {
                $script:Host = [pscustomobject]@{ UI = [pscustomobject]@{ SupportsVirtualTerminal = $true } }
            }
            $PSStyle.OutputRendering = 'PlainText'
            $plain = @(& $syncScript -ProjectPath $fixture.Project -Configuration Example `
                -WhatIf -Confirm:$false -Verbose -Debug -InformationAction Ignore *>&1)
            $PSStyle.OutputRendering = 'ANSI'
            $coloured = @(& $syncScript -ProjectPath $fixture.Project -Configuration Example `
                -WhatIf -Confirm:$false -Verbose -Debug -InformationAction SilentlyContinue *>&1)
            $plainText = @($plain | ForEach-Object { $_.ToString() })
            @($coloured | ForEach-Object { [regex]::Replace($_.ToString(), '\x1b\[[0-9;]*m', '') }) |
                Should -BeExactly $plainText
            $records = @($coloured | Where-Object { $_ -is [Management.Automation.InformationRecord] })
            $records[0].MessageData | Should -BeExactly (
                "Project configuration synchronization: $($PSStyle.Foreground.Magenta)bidirectional`e[39m")
            @($records | Select-Object -Skip 1 | Where-Object { $_.MessageData.Contains([char]27) }) |
                Should -HaveCount 0
            @($coloured | Where-Object {
                $_ -isnot [Management.Automation.InformationRecord] -and
                $_ -isnot [Management.Automation.VerboseRecord] -and
                $_ -isnot [Management.Automation.DebugRecord]
            }) | Should -HaveCount 0
            & $syncScript -ProjectPath $fixture.Project -Configuration Example `
                -WhatIf -Confirm:$false -InformationAction Stop 6>$null | Should -BeNullOrEmpty
        }
        finally {
            $PSStyle.OutputRendering = $rendering
            & (Get-Module ConfigurationSync) { Remove-Variable Host -Scope Script }
        }
        (Get-FileHash $receiptPath).Hash | Should -BeExactly $beforeReceipt
        [IO.File]::ReadAllText($source) | Should -BeExactly $beforeSource
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly $beforeProject
    }

    It 'reports unchanged files only through the verbose stream' {
        $report = & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $fixture.ConfigurationRoot `
            -Configuration Example -WhatIf 6>&1 | Out-String
        $report | Should -Not -Match ([regex]::Escape($relative))
        $report | Should -Match 'Destination updates:\s+0'
        $report | Should -Match 'Configuration root:'
        $report | Should -Match 'Status: No changes required'
        $report | Should -Match 'Execution mode: WhatIf'
        $report | Should -Not -Match 'planned; not executed|Proposed updates have not been executed'

        $verbose = & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $fixture.ConfigurationRoot `
            -Configuration Example -WhatIf -Verbose 4>&1 6>&1
        ($verbose | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match "(?s)Unchanged files: 1.*Unchanged: $([regex]::Escape($relative))"
        $preferred = & {
            $previousPreference = $global:VerbosePreference
            try {
                $global:VerbosePreference = 'Continue'
                & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $fixture.ConfigurationRoot `
                    -Configuration Example -WhatIf 4>&1 6>&1
            }
            finally { $global:VerbosePreference = $previousPreference }
        }
        ($preferred | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match ([regex]::Escape($relative))
    }

    It 'shows proposed file updates and keeps baseline details verbose under WhatIf' {
        [IO.File]::WriteAllText($source, 'planned change')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $report = & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $fixture.ConfigurationRoot `
            -Configuration Example -WhatIf 6>&1 | Out-String
        $report | Should -Match ([regex]::Escape($relative))
        $report | Should -Match 'Destination updates \(proposed\):'
        $report | Should -Match 'planned; not executed'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt

        [IO.File]::WriteAllText($projectFile, 'planned change')
        $report = & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $fixture.ConfigurationRoot `
            -Configuration Example -WhatIf 6>&1 | Out-String
        $report | Should -Not -Match 'Baseline update:'
        $report | Should -Not -Match ([regex]::Escape($relative))
        $output = & $syncScript -ProjectPath $fixture.Project -ConfigurationRoot $fixture.ConfigurationRoot `
            -Configuration Example -WhatIf -Verbose 4>&1 6>&1
        ($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match "Baseline update: $([regex]::Escape($relative))"
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
    }

    It 'copies a source-only change to the project and updates its recorded identity' {
        $oldIdentity = (Get-SyncReceipt $fixture).Files[0].Identity
        [IO.File]::WriteAllText($source, 'source update')
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'Destination updates:\s+1'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'source update'
        $receipt = Get-SyncReceipt $fixture
        $receipt.Files[0].State | Should -BeExactly (Get-FileHash $projectFile -Algorithm SHA256).Hash.ToLowerInvariant()
        $receipt.Files[0].Identity | Should -BeExactly (Get-ReceiptObjectIdentity $projectFile)
        $receipt.Files[0].Identity | Should -Not -BeExactly $oldIdentity
    }

    It 'copies a project-only change to the configuration depot' {
        $projectIdentity = Get-ReceiptObjectIdentity $projectFile
        [IO.File]::WriteAllText($projectFile, 'project update')
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'Source updates:\s+1'
        [IO.File]::ReadAllText($source) | Should -BeExactly 'project update'
        (Get-ReceiptObjectIdentity $projectFile) | Should -BeExactly $projectIdentity
        (Get-SyncReceipt $fixture).Files[0].State |
            Should -BeExactly (Get-FileHash $source -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    It 'advances the baseline without transferring when both sides changed identically' {
        [IO.File]::WriteAllText($source, 'same update')
        [IO.File]::WriteAllText($projectFile, 'same update')
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'Destination updates:\s+0'
        (Get-SyncReceipt $fixture).Files[0].State |
            Should -BeExactly (Get-FileHash $source -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    It 'preserves both copies and the old baseline for different concurrent changes' {
        [IO.File]::WriteAllText($source, 'source version')
        [IO.File]::WriteAllText($projectFile, 'project version')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'Both copies changed differently'
        $output | Should -Match 'Conflicts:\s+1'
        $output | Should -Match 'Summary:'
        [IO.File]::ReadAllText($source) | Should -BeExactly 'source version'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'project version'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
    }

    It 'reports conflicts separately when independent destination updates are applied' {
        $other = Initialize-SyncFixture -FileNames @('conflict.txt', 'update.txt')
        try {
            [IO.File]::WriteAllText((Join-Path $other.FilesRoot 'conflict.txt'), 'source conflict')
            [IO.File]::WriteAllText((Join-Path $other.Project 'conflict.txt'), 'destination conflict')
            [IO.File]::WriteAllText((Join-Path $other.FilesRoot 'update.txt'), 'source update')
            $preview = & $syncScript -ProjectPath $other.Project -Configuration Example -WhatIf 6>&1 | Out-String
            $preview | Should -Match 'Status: Conflicts or unsupported files'
            $preview | Should -Not -Match 'Partially completed|Eligible updates completed'
            [IO.File]::ReadAllText((Join-Path $other.Project 'update.txt')) | Should -BeExactly 'baseline:update.txt'
            $report = & $syncScript -ProjectPath $other.Project -Configuration Example -Confirm:$false 6>&1 | Out-String
            $report | Should -Not -Match 'Status: Conflicts or unsupported files'
            $report | Should -Match 'Status: Partially completed \(conflicts or unsupported files\)'
            $report | Should -Match 'Destination updates:\s+1'
            $report | Should -Match 'Conflicts:\s+1'
            $report | Should -Not -Match 'Conflicts \(planned\)|Synchronization completed successfully'
            $report | Should -Match '(?m)^Conflicts:'
            [IO.File]::ReadAllText((Join-Path $other.Project 'update.txt')) | Should -BeExactly 'source update'
            [IO.File]::ReadAllText((Join-Path $other.Project 'conflict.txt')) | Should -BeExactly 'destination conflict'
        }
        finally { Complete-TestRepositoryFixture -CaseDirectory $other.CaseDirectory }
    }

    It 'does not modify files or receipt during WhatIf' {
        [IO.File]::WriteAllText($source, 'planned source change')
        $beforeSource = [Convert]::ToBase64String([IO.File]::ReadAllBytes($source))
        $beforeProject = [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectFile))
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $output = & $script:syncScript -ProjectPath $fixture.Project `
            -ConfigurationRoot $fixture.ConfigurationRoot -Configuration Example `
            -WhatIf *>&1 | Out-String
        $output | Should -Match 'planned; not executed'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($source)) | Should -BeExactly $beforeSource
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectFile)) | Should -BeExactly $beforeProject
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
    }

    It 'honors Confirm false and exposes the standard Confirm parameter' {
        (Get-Command $script:syncScript).Parameters.ContainsKey('Confirm') | Should -BeTrue
        [IO.File]::WriteAllText($source, 'confirm change')
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'Status: Completed'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'confirm change'
    }

    It 'reports missing project and source files as deletion conflicts without recreating them' {
        $temporary = Join-Path (Split-Path -Parent $projectFile) 'settings-restore.txt'
        [IO.File]::Move($projectFile, $temporary)
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'project file is missing'
        Test-Path -LiteralPath $source | Should -BeTrue
        Test-Path -LiteralPath $projectFile | Should -BeFalse

        [IO.File]::Move($temporary, $projectFile)
        Remove-Item -LiteralPath $source -Force
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'no longer selected by the package manifest'
        Test-Path -LiteralPath $projectFile | Should -BeTrue
    }

    It 'reports a missing explicitly mapped source as a deletion conflict' {
        $manifest = @{
            schemaVersion = 1
            name = 'Example'
            description = 'Explicit source deletion test'
            files = @(@{
                source = 'Files/nested folder/settings.json'
                destination = 'nested folder/settings.json'
                installMode = 'Copy'
            })
        }
        [IO.File]::WriteAllText(
            (Join-Path $fixture.Package 'manifest.json'),
            ($manifest | ConvertTo-Json -Depth 6)
        )
        Remove-Item -LiteralPath $source -Force
        $beforeProject = [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectFile))
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'source file is missing \(deletion conflict\)'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectFile)) | Should -BeExactly $beforeProject
        Test-Path -LiteralPath $source | Should -BeFalse
    }

    It 'does not adopt an unmanaged destination or create a receipt' {
        Remove-Item -LiteralPath $projectFile -Force
        [IO.File]::WriteAllText($projectFile, [IO.File]::ReadAllText($source))
        Remove-Item -LiteralPath $receiptPath -Force
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'not owned by this configuration receipt'
        Test-Path -LiteralPath $receiptPath | Should -BeFalse
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly ([IO.File]::ReadAllText($source))
    }

    It 'rejects a replaced managed project object even when its bytes are identical' {
        $replacement = Join-Path $fixture.CaseDirectory 'replacement.txt'
        [IO.File]::WriteAllText($replacement, [IO.File]::ReadAllText($projectFile))
        Remove-Item -LiteralPath $projectFile -Force
        [IO.File]::Move($replacement, $projectFile)
        { Invoke-SyncFixture $fixture } | Should -Throw '*identity has changed*'
    }

    It 'detects a source edit after planning and rolls back the project replacement' {
        [IO.File]::WriteAllText($source, 'planned source version')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterStage') {
                [IO.File]::WriteAllText($source, 'late source edit')
            }
        }
        { Invoke-SyncFixture $fixture } | Should -Throw '*Configuration source changed unexpectedly*'
        [IO.File]::ReadAllText($source) | Should -BeExactly 'late source edit'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
    }

    It 'cleans a partial staging file after a staging failure' {
        [IO.File]::WriteAllText($source, 'source update with staged bytes')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'DuringStage') { throw 'injected partial-stage failure' }
        }
        { Invoke-SyncFixture $fixture } | Should -Throw '*injected partial-stage failure*'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [IO.File]::ReadAllText($source) | Should -BeExactly 'source update with staged bytes'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $projectFile) `
                -Filter '.developer-environment-sync-*' -Force).Count | Should -Be 0
    }

    It 'detects a project edit after planning and rolls back source propagation' {
        [IO.File]::WriteAllText($projectFile, 'planned project version')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterStage') {
                [IO.File]::WriteAllText($projectFile, 'late project edit')
            }
        }
        { Invoke-SyncFixture $fixture } | Should -Throw '*Managed project file changed unexpectedly*'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'late project edit'
        [IO.File]::ReadAllText($source) | Should -BeExactly "baseline:$relative"
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $source) `
                -Filter '.developer-environment-sync-*.stage' -Force).Count | Should -Be 0
    }

    It 'detects project identity replacement after planning and cleans staging' {
        [IO.File]::WriteAllText($source, 'planned source version')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $originalIdentity = Get-ReceiptObjectIdentity $projectFile
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterStage') {
                [IO.File]::Delete($projectFile)
                [IO.File]::WriteAllText($projectFile, "baseline:$relative")
            }
        }
        $caught = $null
        try { Invoke-SyncFixture $fixture } catch { $caught = $_.Exception.Message }
        $caught | Should -Match 'identity changed unexpectedly'
        $caught | Should -Match 'Rollback failed'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        (Get-ReceiptObjectIdentity $projectFile) | Should -Not -BeExactly $originalIdentity
        [IO.File]::ReadAllText($source) | Should -BeExactly 'planned source version'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $projectFile) `
                -Filter '.developer-environment-sync-*' -Force).Count | Should -Be 0
    }

    It 'does not delete a same-content object substituted during installation rollback' {
        [IO.File]::WriteAllText($source, 'planned source version')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $raceContent = 'planned source version'
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterInstallMove') {
                [IO.File]::Delete($projectFile)
                [IO.File]::WriteAllText($projectFile, $raceContent)
            }
        }
        $caught = $null
        try { Invoke-SyncFixture $fixture } catch { $caught = $_.Exception.Message }
        $caught | Should -Match 'Staged file object changed during synchronization'
        $caught | Should -Match 'Rollback failed'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'planned source version'
        [IO.File]::ReadAllText($source) | Should -BeExactly 'planned source version'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        $backup = @(Get-ChildItem -LiteralPath (Split-Path -Parent $projectFile) `
                -Filter '.developer-environment-sync-*.backup' -Force)
        $backup.Count | Should -Be 1
        [IO.File]::ReadAllText($backup[0].FullName) | Should -BeExactly "baseline:$relative"
    }

    It 'preserves a symbolic link introduced after planning and cleans staging when possible' {
        if (-not $suite.LinkAvailable) {
            Set-ItResult -Skipped -Because $suite.LinkUnavailableReason
            return
        }
        [IO.File]::WriteAllText($source, 'planned source version')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterStage') {
                Remove-Item -LiteralPath $projectFile -Force
                Initialize-TestSymbolicLinkFixture -Path $projectFile -Target $source
            }
        }
        $caught = $null
        try { Invoke-SyncFixture $fixture } catch { $caught = $_.Exception.Message }
        $caught | Should -Match 'reparse point'
        $caught | Should -Match 'Rollback failed'
        (Get-Item -LiteralPath $projectFile -Force).LinkType | Should -BeExactly 'SymbolicLink'
        (Get-Item -LiteralPath $projectFile -Force).Target | Should -BeExactly $source
        [IO.File]::ReadAllText($source) | Should -BeExactly 'planned source version'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $projectFile) `
                -Filter '.developer-environment-sync-*' -Force).Count | Should -Be 0
    }

    It 'reports symbolic-link-managed files as unsupported' {
        if (-not $suite.LinkAvailable) {
            Set-ItResult -Skipped -Because $suite.LinkUnavailableReason
            return
        }
        Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory
        $script:fixture = Initialize-SyncFixture -LinkMode
        $script:source = Join-Path $fixture.FilesRoot $relative
        $script:projectFile = Join-Path $fixture.Project $relative
        $output = Invoke-SyncFixture $fixture
        $output | Should -Match 'Symbolic-link-managed files are not supported'
        (Get-Item -LiteralPath $projectFile -Force).LinkType | Should -BeExactly 'SymbolicLink'
    }

    It 'rolls back both directions and the receipt if a later commit step fails' {
        Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory
        $script:fixture = Initialize-SyncFixture -FileNames @(
            'a-source.txt'
            'b-project.txt'
        )
        $sourceA = Join-Path $fixture.FilesRoot 'a-source.txt'
        $projectA = Join-Path $fixture.Project 'a-source.txt'
        $sourceB = Join-Path $fixture.FilesRoot 'b-project.txt'
        $projectB = Join-Path $fixture.Project 'b-project.txt'
        [IO.File]::WriteAllText($sourceA, 'source to project')
        [IO.File]::WriteAllText($projectB, 'project to source')
        $beforeSourceA = [Convert]::ToBase64String([IO.File]::ReadAllBytes($sourceA))
        $beforeProjectA = [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectA))
        $beforeSourceB = [Convert]::ToBase64String([IO.File]::ReadAllBytes($sourceB))
        $beforeProjectB = [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectB))
        $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $fixture.Project -Configuration Example
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterReceiptReplace') { throw 'injected sync failure' }
        }
        { Invoke-SyncFixture $fixture } | Should -Throw '*injected sync failure*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($sourceA)) | Should -BeExactly $beforeSourceA
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectA)) | Should -BeExactly $beforeProjectA
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($sourceB)) | Should -BeExactly $beforeSourceB
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($projectB)) | Should -BeExactly $beforeProjectB
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
    }

    It 'rolls back file propagation when receipt staging fails' {
        [IO.File]::WriteAllText($source, 'source update')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $receiptDirectory = Split-Path -Parent $receiptPath
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'DuringStage' -and
                [IO.Path]::GetDirectoryName($Path) -eq $receiptDirectory) {
                throw 'injected receipt staging failure'
            }
        }
        { Invoke-SyncFixture $fixture } | Should -Throw '*injected receipt staging failure*'
        [IO.File]::ReadAllText($source) | Should -BeExactly 'source update'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        @(Get-ChildItem -LiteralPath $receiptDirectory -Filter '.developer-environment-sync-*' -Force).Count |
            Should -Be 0
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $projectFile) `
                -Filter '.developer-environment-sync-*' -Force).Count | Should -Be 0
    }

    It 'rolls back the first direction when the second direction fails' {
        Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory
        $script:fixture = Initialize-SyncFixture -FileNames @('a-source.txt', 'b-project.txt')
        $sourceA = Join-Path $fixture.FilesRoot 'a-source.txt'
        $projectA = Join-Path $fixture.Project 'a-source.txt'
        $sourceB = Join-Path $fixture.FilesRoot 'b-project.txt'
        $projectB = Join-Path $fixture.Project 'b-project.txt'
        [IO.File]::WriteAllText($sourceA, 'source update')
        [IO.File]::WriteAllText($projectB, 'project update')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes(
            (Get-ConfigurationReceiptPath -ProjectRoot $fixture.Project -Configuration Example)
        ))
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterBackup' -and $Path -eq $sourceB) {
                throw 'injected second-direction failure'
            }
        }
        { Invoke-SyncFixture $fixture } | Should -Throw '*injected second-direction failure*'
        [IO.File]::ReadAllText($sourceA) | Should -BeExactly 'source update'
        [IO.File]::ReadAllText($projectA) | Should -BeExactly 'baseline:a-source.txt'
        [IO.File]::ReadAllText($sourceB) | Should -BeExactly 'baseline:b-project.txt'
        [IO.File]::ReadAllText($projectB) | Should -BeExactly 'project update'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes(
            (Get-ConfigurationReceiptPath -ProjectRoot $fixture.Project -Configuration Example)
        )) | Should -BeExactly $beforeReceipt
        @(Get-ChildItem -LiteralPath $fixture.Project -Filter '.developer-environment-sync-*.backup' -Recurse -Force).Count |
            Should -Be 0
    }

    It 'restores an original backup if reading its identity fails immediately after the move' {
        [IO.File]::WriteAllText($source, 'source update')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $null = Get-ReceiptObjectIdentity $projectFile
        $identityFailure = @{ Injected = $false }
        Mock -ModuleName ConfigurationSync Get-ReceiptObjectIdentity {
            if ($Path.EndsWith('.backup') -and -not $identityFailure.Injected) {
                $identityFailure.Injected = $true
                throw 'injected backup identity lookup failure'
            }
            return [DeveloperEnvironment.ReceiptFileIdentity]::Read([IO.Path]::GetFullPath($Path))
        }
        $caught = $null
        try { Invoke-SyncFixture $fixture } catch { $caught = $_.Exception.Message }
        $caught | Should -Match 'injected backup identity lookup failure'
        $caught | Should -Not -Match 'Rollback failed'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly "baseline:$relative"
        [IO.File]::ReadAllText($source) | Should -BeExactly 'source update'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $projectFile) -Filter '.developer-environment-sync-*' -Force).Count |
            Should -Be 0
    }

    It 'reports rollback failure and preserves a concurrent edit and its backup' {
        [IO.File]::WriteAllText($source, 'source update')
        $beforeReceipt = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
            if ($Phase -eq 'AfterReplace') {
                [IO.File]::WriteAllText($Path, 'concurrent project edit')
                throw 'injected post-replacement failure'
            }
        }
        $caught = $null
        try { Invoke-SyncFixture $fixture } catch { $caught = $_.Exception.Message }
        $caught | Should -Match 'injected post-replacement failure'
        $caught | Should -Match 'Rollback failed'
        [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'concurrent project edit'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $beforeReceipt
        $backup = @(Get-ChildItem -LiteralPath (Split-Path -Parent $projectFile) `
                -Filter '.developer-environment-sync-*.backup' -Force)
        $backup.Count | Should -Be 1
        [IO.File]::ReadAllText($backup[0].FullName) | Should -BeExactly "baseline:$relative"
    }

    It 'keeps other configuration packages and receipt entries isolated' {
        Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $packageRoot = Join-Path $fixture.CaseDirectory 'multi packages'
        foreach ($name in @('One', 'Two')) {
            $package = Join-Path $packageRoot $name
            $filesRoot = Join-Path $package 'Files'
            New-Item -ItemType Directory -Path $filesRoot -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $filesRoot "$name.txt"), "base $name")
            [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), (@{
                schemaVersion = 1; name = $name; description = $name; include = @('**/*')
            } | ConvertTo-Json -Depth 5))
            & $script:installScript -ProjectPath $fixture.Repository -ConfigurationRoot $packageRoot `
                -Configuration $name -Confirm:$false *>&1 | Out-Null
        }
        $oneSource = Join-Path $packageRoot 'One\Files\One.txt'
        $twoProject = Join-Path $fixture.Repository 'Two.txt'
        $twoReceiptPath = Get-ConfigurationReceiptPath -ProjectRoot $fixture.Repository -Configuration Two
        $twoReceiptBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($twoReceiptPath))
        [IO.File]::WriteAllText($oneSource, 'changed One')
        & $script:syncScript -ProjectPath $fixture.Repository -ConfigurationRoot $packageRoot `
            -Configuration One -Confirm:$false *>&1 | Out-Null
        [IO.File]::ReadAllText((Join-Path $fixture.Repository 'One.txt')) | Should -BeExactly 'changed One'
        [IO.File]::ReadAllText($twoProject) | Should -BeExactly 'base Two'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($twoReceiptPath)) | Should -BeExactly $twoReceiptBefore
    }

    It 'preserves unrelated entries and directory ownership in the updated receipt' {
        Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory
        $script:fixture = Initialize-SyncFixture -FileNames @('update.txt', 'nested\unchanged.txt')
        $updateSource = Join-Path $fixture.FilesRoot 'update.txt'
        $unchangedProject = Join-Path $fixture.Project 'nested\unchanged.txt'
        $before = Get-SyncReceipt $fixture
        $unchangedBefore = @($before.Files | Where-Object Destination -eq 'nested\unchanged.txt')[0]
        $directoriesBefore = @($before.Directories | ForEach-Object {
            "$($_.Destination)|$($_.Identity)"
        })
        [IO.File]::WriteAllText($updateSource, 'update only one receipt entry')
        $null = Invoke-SyncFixture $fixture
        $after = Get-SyncReceipt $fixture
        $unchangedAfter = @($after.Files | Where-Object Destination -eq 'nested\unchanged.txt')[0]
        $after.InstallationId | Should -BeExactly $before.InstallationId
        $unchangedAfter.Type | Should -BeExactly $unchangedBefore.Type
        $unchangedAfter.State | Should -BeExactly $unchangedBefore.State
        $unchangedAfter.Identity | Should -BeExactly $unchangedBefore.Identity
        @($after.Directories | ForEach-Object { "$($_.Destination)|$($_.Identity)" }) |
            Should -Be $directoriesBefore
        [IO.File]::ReadAllText($unchangedProject) | Should -BeExactly 'baseline:nested\unchanged.txt'
    }

    It 'stores and updates receipts in a linked worktree Git directory' {
        Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory
        $script:fixture = Initialize-SyncFixture
        $worktree = Join-Path $fixture.CaseDirectory 'linked worktree'
        & git -C $fixture.Project worktree add --quiet --orphan -b sync-linked $worktree
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        & $script:installScript -ProjectPath $worktree -ConfigurationRoot $fixture.ConfigurationRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        $mainReceiptPath = Get-ConfigurationReceiptPath -ProjectRoot $fixture.Project -Configuration Example
        $linkedReceiptPath = Get-ConfigurationReceiptPath -ProjectRoot $worktree -Configuration Example
        $linkedReceiptPath | Should -Not -BeExactly $mainReceiptPath
        $linkedReceiptPath | Should -Match 'worktrees'
        [IO.File]::WriteAllText((Join-Path $fixture.FilesRoot $relative), 'linked update')
        & $script:syncScript -ProjectPath $worktree -ConfigurationRoot $fixture.ConfigurationRoot `
            -Configuration Example -Confirm:$false *>&1 | Out-Null
        [IO.File]::ReadAllText((Join-Path $worktree $relative)) | Should -BeExactly 'linked update'
        (Read-ConfigurationReceipt -Path $linkedReceiptPath -Configuration Example).Files[0].State |
            Should -BeExactly (Get-FileHash (Join-Path $worktree $relative) -Algorithm SHA256).Hash.ToLowerInvariant()
    }
}

Describe 'Synchronization heading presentation' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1') -Force
    }

    BeforeEach { $script:originalRendering = $PSStyle.OutputRendering }
    AfterEach {
        $PSStyle.OutputRendering = $script:originalRendering
        & (Get-Module ConfigurationSync) { Remove-Variable Host -Scope Script -ErrorAction SilentlyContinue }
    }

    It 'colours only <Direction> in <Rendering> rendering' -ForEach @(
        foreach ($rendering in 'Host', 'ANSI') {
            @{ Direction = 'ToSource'; Colour = 'Cyan'; Rendering = $rendering }
            @{ Direction = 'ToDestinations'; Colour = 'Green'; Rendering = $rendering }
            @{ Direction = 'All'; Colour = 'Magenta'; Rendering = $rendering }
            @{ Direction = 'bidirectional'; Colour = 'Magenta'; Rendering = $rendering }
        }
    ) {
        $PSStyle.OutputRendering = $Rendering
        $records = @(& (Get-Module ConfigurationSync) {
            param($Direction)
            $script:Host = [pscustomobject]@{ UI = [pscustomobject]@{ SupportsVirtualTerminal = $true } }
            Write-ConfigurationSyncHeading -Heading 'Synchronization' -Direction $Direction `
                -InformationAction Ignore
        } $Direction 6>&1)
        $records | Should -HaveCount 1
        $records[0] | Should -BeOfType ([Management.Automation.InformationRecord])
        $records[0].MessageData | Should -BeOfType ([string])
        $records[0].MessageData | Should -BeExactly (
            "Synchronization: $($PSStyle.Foreground.$Colour)$Direction`e[39m")
        $records[0].Tags | Should -HaveCount 0
    }

    It 'uses plain text for <Direction> with host support <Supported> and <Rendering> rendering' -ForEach @(
        foreach ($direction in 'ToSource', 'ToDestinations', 'All', 'bidirectional', 'FutureDirection') {
            @{ Direction = $direction; Supported = $true; Rendering = 'PlainText' }
            @{ Direction = $direction; Supported = $false; Rendering = 'Host' }
            @{ Direction = $direction; Supported = $false; Rendering = 'ANSI' }
        }
        @{ Direction = 'FutureDirection'; Supported = $true; Rendering = 'Host' }
        @{ Direction = 'FutureDirection'; Supported = $true; Rendering = 'ANSI' }
    ) {
        $PSStyle.OutputRendering = $Rendering
        $records = @(& (Get-Module ConfigurationSync) {
            param($Direction, $Supported)
            $script:Host = [pscustomobject]@{ UI = [pscustomobject]@{ SupportsVirtualTerminal = $Supported } }
            Write-ConfigurationSyncHeading -Heading 'Synchronization' -Direction $Direction
        } $Direction $Supported 6>&1)
        $records | Should -HaveCount 1
        $records[0].MessageData | Should -BeExactly "Synchronization: $Direction"
    }
}
