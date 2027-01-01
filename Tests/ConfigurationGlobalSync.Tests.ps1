#Requires -Version 7.7.1

Describe 'Global configuration synchronization' {
    BeforeAll {
        Get-Module DeveloperEnvironment | Remove-Module -Force
        Get-Module ConfigurationSync, ConfigurationExecution, ConfigurationPlan,
            ConfigurationManifest, ConfigurationReceipt | Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $script:globalScript = 'DeveloperEnvironment\Sync-DEConfiguration'
        $script:syncScript = 'DeveloperEnvironment\Sync-DEConfiguration'
        $script:installScript = 'DeveloperEnvironment\Install-DEConfiguration'
        $script:policyDestination = '.github\instructions\policy.md'
        $script:settingsDestination = 'config\settings.json'

        function Write-GlobalPackage {
            param([string]$Name, [object[]]$Files, [object[]]$Dependencies = @())

            $directory = Join-Path $script:packageRoot $Name
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
            $manifest = @{ schemaVersion = 1; name = $Name; description = $Name; files = $Files }
            if ($Dependencies.Count -gt 0) { $manifest.dependencies = $Dependencies }
            [IO.File]::WriteAllText((Join-Path $directory 'configuration.json'), ($manifest | ConvertTo-Json -Depth 8))
            return $directory
        }

        function Initialize-GlobalProject {
            param([string]$Name)

            $path = Join-Path $script:projectsRoot $Name
            New-Item -ItemType Directory -Path $path -Force | Out-Null
            & git init --quiet -- $path
            if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
            return $path
        }

        function Install-GlobalConfiguration {
            param([string]$Project, [string]$Configuration, [switch]$FreshExample)

            # Only the ordinary shared BeforeEach calls opt in, immediately after Git init.
            $arranged = $false
            if ($FreshExample) {
                if ($Configuration -cne 'Example') {
                    throw 'The fresh GlobalSync fixture only arranges the Example package.'
                }
                if ($IsWindows) {
                    $arranged = & (Get-Module DeveloperEnvironment) {
                        param($ProjectPath, $Root)

                        $plan = New-ConfigurationPlan -ProjectPath $ProjectPath -ConfigurationRoot $Root `
                            -Configuration Example -EnableProjectV2
                        if ($plan.Receipt -or $plan.UserScopeDependencies.Count -gt 0 -or
                            $plan.HasPublication -or $plan.StableExecution -or $plan.SharedClaims.Count -gt 0) {
                            throw 'Expected a fresh, standalone v4 Example installation fixture.'
                        }
                        if (-not (Test-ProjectInstallationJournalCapability -Plan $plan)) { return $false }
                        $plan | Add-Member -NotePropertyName InstallationId -NotePropertyValue ([guid]::NewGuid().ToString('D'))
                        $null = Invoke-DurableProjectInstallation -Plan $plan
                        return $true
                    } $Project $script:packageRoot
                }
            }
            if (-not $arranged) {
                & $script:installScript -ProjectPath $Project -ConfigurationRoot $script:packageRoot `
                    -Configuration $Configuration -Confirm:$false *>&1 | Out-Null
            }
            Test-Path -LiteralPath (Get-ConfigurationReceiptPath $Project $Configuration) | Should -BeTrue
        }

        function Invoke-GlobalSync {
            param([string]$Direction = 'ToSource', [string[]]$SearchPath = @($script:projectsRoot), [switch]$Preview)

            return & $script:globalScript -ProjectSearchPath $SearchPath -ConfigurationRoot $script:packageRoot `
                -Direction $Direction -PassThru -WhatIf:$Preview -Confirm:$false 6>$null
        }

        function Get-BlockedGlobalSync {
            param([string]$Direction = 'ToSource', [string[]]$SearchPath = @($script:projectsRoot), [switch]$Preview)

            try {
                Invoke-GlobalSync -Direction $Direction -SearchPath $SearchPath -Preview:$Preview | Out-Null
            }
            catch {
                $_.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationBlocked'
                return $_.TargetObject
            }
            throw 'Expected global synchronization to be blocked.'
        }

        function Read-Text { param([string]$Path) return [IO.File]::ReadAllText($Path) }
        function Write-Text { param([string]$Path, [string]$Text) [IO.File]::WriteAllText($Path, $Text) }
        function Get-TextHash {
            param([string]$Text)
            return [Convert]::ToHexString(
                [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))
            ).ToLowerInvariant()
        }

        function Get-ReceiptState {
            param([string]$Project, [string]$Configuration, [string]$Destination)
            $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $Project $Configuration) $Configuration
            return @($receipt.Files | Where-Object Destination -eq $Destination)[0].State
        }

        function Get-GlobalState {
            $lines = [Collections.Generic.List[string]]::new()
            foreach ($project in @(Get-ChildItem -LiteralPath $script:projectsRoot -Directory | Sort-Object FullName)) {
                $lines.Add("PROJECT|$($project.Name)|$(Get-Snapshot $project.FullName)")
                $receiptDirectory = Split-Path -Parent (Get-ConfigurationReceiptPath $project.FullName Example)
                if (Test-Path -LiteralPath $receiptDirectory) {
                    foreach ($file in @(Get-ChildItem -LiteralPath $receiptDirectory -Force | Sort-Object Name)) {
                        $lines.Add("RECEIPT|$($project.Name)|$($file.Name)|$((Get-FileHash -LiteralPath $file.FullName).Hash)")
                    }
                }
            }
            foreach ($file in @(Get-ChildItem -LiteralPath $script:packageRoot -Recurse -Force -File | Sort-Object FullName)) {
                $lines.Add("SOURCE|$($file.FullName)|$((Get-FileHash -LiteralPath $file.FullName).Hash)")
            }
            return $lines -join "`n"
        }
    }

    BeforeEach {
        $script:caseDirectory = Join-Path $TestDrive ('scenario-' + [guid]::NewGuid().ToString('N'))
        $script:packageRoot = Join-Path $caseDirectory 'configuration packages'
        $script:projectsRoot = Join-Path $caseDirectory 'projects'
        New-Item -ItemType Directory -Path $packageRoot, $projectsRoot -Force | Out-Null
        $script:openSource = Write-GlobalPackage OpenSource @(
            @{ source = 'policy.md'; destination = '.github/instructions/policy.md' }
        )
        $script:llvm = Write-GlobalPackage LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
        )
        $script:example = Write-GlobalPackage Example @(
            @{ source = 'settings.json'; destination = 'config/settings.json' }
        )
        $script:policySource = Join-Path $openSource 'policy.md'
        $script:llvmSource = Join-Path $llvm 'llvm.md'
        $script:settingsSource = Join-Path $example 'settings.json'
        Write-Text $policySource 'shared policy'
        Write-Text $llvmSource 'llvm settings'
        Write-Text $settingsSource 'baseline settings'
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $caseDirectory }

    It 'only synchronizes project mappings with <Scenario>' -ForEach @(
        @{ Scenario = 'a newly declared user dependency'; LateDependency = $true; SameDestination = $false; ProjectCount = 1 }
        @{ Scenario = 'a shared user dependency'; LateDependency = $false; SameDestination = $false; ProjectCount = 2 }
        @{ Scenario = 'the same path in both scopes'; LateDependency = $false; SameDestination = $true; ProjectCount = 1 }
    ) {
        $profilePath = Join-Path $caseDirectory 'profile'
        $localPath = Join-Path $caseDirectory 'local'
        $null = New-Item -ItemType Directory -Path $profilePath, $localPath
        $originalProfile = $env:USERPROFILE
        $originalLocal = $env:LOCALAPPDATA
        try {
            $env:USERPROFILE = $profilePath
            $env:LOCALAPPDATA = $localPath
            $userDestination = if ($SameDestination) { $settingsDestination } else { '.codex/AGENTS.md' }
            $userPackage = Write-GlobalPackage UserRules @(
                @{ source = 'rules.md'; destination = $userDestination }
            )
            $userManifestPath = Join-Path $userPackage 'configuration.json'
            $userManifest = (Read-Text $userManifestPath) | ConvertFrom-Json -AsHashtable
            $userManifest.scope = 'user'
            Write-Text $userManifestPath ($userManifest | ConvertTo-Json -Depth 8)
            $userSource = Join-Path $userPackage 'rules.md'
            Write-Text $userSource 'initial user rules'

            $projectManifestPath = Join-Path $example 'configuration.json'
            $projectManifest = (Read-Text $projectManifestPath) | ConvertFrom-Json -AsHashtable
            $projectManifest.dependencies = @(@{ package = 'UserRules' })
            if (-not $LateDependency) {
                Write-Text $projectManifestPath ($projectManifest | ConvertTo-Json -Depth 8)
            }
            $projects = @(foreach ($index in 1..$ProjectCount) {
                $project = Initialize-GlobalProject "project-$index"
                Install-GlobalConfiguration $project Example
                $project
            })

            $projectManifest.files += @{ source = 'new.md'; destination = 'new.md' }
            Write-Text $projectManifestPath ($projectManifest | ConvertTo-Json -Depth 8)
            Write-Text (Join-Path $example 'new.md') 'not yet installed'
            Write-Text $settingsSource 'updated project settings'
            Write-Text $userSource 'do not propagate this user source change'
            $userBefore = @(Get-ChildItem -LiteralPath $profilePath, $localPath -Recurse -File -Force |
                Sort-Object FullName | Get-FileHash)
            $userBefore.Count | Should -Be $(if ($LateDependency) { 0 } else { 2 })
            $userSourceBefore = (Get-FileHash -LiteralPath $userSource).Hash

            $result = Invoke-GlobalSync -Direction ToDestinations
            $result.Conflicts.Count | Should -Be 0
            $result.NotSynchronized.Count | Should -Be $ProjectCount
            foreach ($project in $projects) {
                $skipped = @($result.NotSynchronized | Where-Object ProjectRoot -eq $project)
                $skipped.Count | Should -Be 1
                $skipped[0].Destination | Should -BeExactly 'new.md'
                $skipped[0].Reason | Should -BeExactly 'NotInstalled'
                (Read-Text (Join-Path $project $settingsDestination)) | Should -BeExactly 'updated project settings'
                Test-Path -LiteralPath (Join-Path $project 'new.md') | Should -BeFalse
                if (-not $SameDestination) {
                    Test-Path -LiteralPath (Join-Path $project $userDestination) | Should -BeFalse
                }
            }
            $userAfter = @(Get-ChildItem -LiteralPath $profilePath, $localPath -Recurse -File -Force |
                Sort-Object FullName | Get-FileHash)
            ($userAfter | ConvertTo-Json -Compress) | Should -BeExactly ($userBefore | ConvertTo-Json -Compress)
            (Get-FileHash -LiteralPath $userSource).Hash | Should -BeExactly $userSourceBefore
        }
        finally {
            $env:USERPROFILE = $originalProfile
            $env:LOCALAPPDATA = $originalLocal
        }
    }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    Context 'Configuration root preflight' {
        It 'rejects a <Kind> root before discovery without changing state (WhatIf: <Preview>)' -ForEach @(
            @{ Kind = 'missing'; Preview = $false }
            @{ Kind = 'missing'; Preview = $true }
            @{ Kind = 'unrelated'; Preview = $false }
            @{ Kind = 'unrelated'; Preview = $true }
            @{ Kind = 'malformed'; Preview = $false }
            @{ Kind = 'malformed'; Preview = $true }
        ) {
            $project = Initialize-GlobalProject 'project'
            Install-GlobalConfiguration $project Example
            Write-Text (Join-Path $project $settingsDestination) 'pending change'
            $invalidRoot = Join-Path $caseDirectory 'invalid root'
            if ($Kind -ne 'missing') {
                New-Item -ItemType Directory -Path $invalidRoot -Force | Out-Null
                Write-Text (Join-Path $invalidRoot 'output.txt') 'unrelated build output'
            }
            if ($Kind -eq 'malformed') {
                $invalidPackage = Join-Path $invalidRoot 'package'
                New-Item -ItemType Directory -Path $invalidPackage -Force | Out-Null
                Write-Text (Join-Path $invalidPackage 'manifest.json') '{ not json'
            }
            $before = Get-GlobalState
            Mock -ModuleName ConfigurationSync Find-GlobalSyncInstallation { throw 'Discovery must not run' }
            $captured = $null
            try {
                & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $invalidRoot `
                    -WhatIf:$Preview -Confirm:$false 6>$null
            }
            catch { $captured = $_ }

            $captured | Should -Not -BeNullOrEmpty
            $captured.Exception.Message | Should -Match ([regex]::Escape($invalidRoot))
            $captured.Exception.Message | Should -Match 'Invalid ConfigurationRoot'
            $captured.Exception.Message | Should -Not -Match 'Discovery must not run|ForeignConfigurationRoot'
            Should -Invoke -ModuleName ConfigurationSync Find-GlobalSyncInstallation -Times 0 -Exactly
            Get-GlobalState | Should -BeExactly $before
        }

        Context 'Receipt-driven root resolution' {
            It 'resolves the root and synchronizes without an explicit root (WhatIf: <Preview>)' -ForEach @(
                @{ Preview = $false }
                @{ Preview = $true }
            ) {
                $project = Initialize-GlobalProject 'project'
                Install-GlobalConfiguration $project Example
                Write-Text $settingsSource 'updated source'
                $before = Get-GlobalState
                $result = & $globalScript -ProjectSearchPath $projectsRoot -Direction ToDestinations `
                    -PassThru -WhatIf:$Preview -Confirm:$false 6>$null
                $result.ConfigurationRoot | Should -BeExactly ([IO.Path]::GetFullPath($packageRoot))
                $result.Summary.Installations | Should -Be 1
                if ($Preview) { Get-GlobalState | Should -BeExactly $before }
                else { Read-Text (Join-Path $project $settingsDestination) | Should -BeExactly 'updated source' }
            }

            It 'reports when there are no installations' {
                Initialize-GlobalProject 'empty' | Out-Null
                { & $globalScript -ProjectSearchPath $projectsRoot -WhatIf 6>$null } |
                    Should -Throw '*No installations*'
            }

            It 'rejects a missing recorded root without changing project or receipt' {
                $project = Initialize-GlobalProject 'project'
                Install-GlobalConfiguration $project Example
                $receipt = Get-ConfigurationReceiptPath $project Example
                $beforeReceipt = (Get-FileHash $receipt).Hash
                $beforeProject = Get-Snapshot $project
                $moved = Join-Path $caseDirectory 'moved packages'
                Rename-Item -LiteralPath $packageRoot -NewName (Split-Path -Leaf $moved)
                { & $globalScript -ProjectSearchPath $projectsRoot -WhatIf 6>$null } |
                    Should -Throw '*Cannot locate*ConfigurationRoot*'
                (Get-FileHash $receipt).Hash | Should -BeExactly $beforeReceipt
                Get-Snapshot $project | Should -BeExactly $beforeProject

                $result = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $moved `
                    -WhatIf -PassThru 6>$null
                $result.Summary.Installations | Should -Be 1
                @($result.Notes) -join "`n" | Should -Match 'rename or move'
            }

            It 'uses another receipt path for the same root after a rename' {
                $one = Initialize-GlobalProject 'one'
                Install-GlobalConfiguration $one Example
                $moved = Join-Path $caseDirectory 'moved packages'
                Rename-Item -LiteralPath $packageRoot -NewName (Split-Path -Leaf $moved)
                Write-Text $packageRoot 'replacement file'
                $script:packageRoot = $moved
                $two = Initialize-GlobalProject 'two'
                Install-GlobalConfiguration $two Example
                $before = Get-GlobalState
                $result = & $globalScript -ProjectSearchPath $projectsRoot -WhatIf -PassThru 6>$null
                $result.ConfigurationRoot | Should -BeExactly $moved
                $result.Summary.Installations | Should -Be 2
                @($result.Notes) -join "`n" | Should -Match 'rename or move'
                Get-GlobalState | Should -BeExactly $before
            }

            It 'does not resolve a recorded root through a junction' {
                $one = Initialize-GlobalProject 'one'
                Install-GlobalConfiguration $one Example
                $oldRoot = $packageRoot
                $moved = Join-Path $caseDirectory 'moved packages'
                Rename-Item -LiteralPath $oldRoot -NewName (Split-Path -Leaf $moved)
                Initialize-TestJunctionFixture -Path $oldRoot -Target $moved
                $script:packageRoot = $moved
                $before = Get-GlobalState

                { & $globalScript -ProjectSearchPath $projectsRoot -WhatIf 6>$null } |
                    Should -Throw '*Cannot locate*ConfigurationRoot*'
                { & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $oldRoot -WhatIf 6>$null } |
                    Should -Throw '*Invalid ConfigurationRoot*regular directory*'
                $result = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $moved `
                    -WhatIf -PassThru 6>$null
                $result.Summary.Installations | Should -Be 1
                Get-GlobalState | Should -BeExactly $before

                $two = Initialize-GlobalProject 'two'
                Install-GlobalConfiguration $two Example
                $before = Get-GlobalState
                $result = & $globalScript -ProjectSearchPath $projectsRoot -WhatIf -PassThru 6>$null
                $result.ConfigurationRoot | Should -BeExactly $moved
                $result.Summary.Installations | Should -Be 2
                Get-GlobalState | Should -BeExactly $before
            }

            It 'rejects an invalid inferred root before manifest resolution (WhatIf: <Preview>)' -ForEach @(
                @{ Preview = $false }
                @{ Preview = $true }
            ) {
                $project = Initialize-GlobalProject 'project'
                Install-GlobalConfiguration $project Example
                Write-Text (Join-Path $example 'configuration.json') '{ not json'
                $before = Get-GlobalState
                Mock -ModuleName ConfigurationSync Get-ConfigurationManifest { throw 'Manifest planning ran' }
                { & $globalScript -ProjectSearchPath $projectsRoot -WhatIf:$Preview 6>$null } |
                    Should -Throw '*Invalid ConfigurationRoot*'
                Should -Invoke -ModuleName ConfigurationSync Get-ConfigurationManifest -Times 0 -Exactly
                Get-GlobalState | Should -BeExactly $before
            }

            It 'rejects an inferred root without configuration definitions' {
                $project = Initialize-GlobalProject 'project'
                Install-GlobalConfiguration $project Example
                foreach ($package in @($openSource, $llvm, $example)) {
                    Remove-Item -LiteralPath (Join-Path $package 'configuration.json')
                }
                $before = Get-GlobalState
                { & $globalScript -ProjectSearchPath $projectsRoot -WhatIf 6>$null } |
                    Should -Throw '*Invalid ConfigurationRoot*No configuration manifests*'
                Get-GlobalState | Should -BeExactly $before
            }

            It 'blocks an unsupported receipt without an explicit root' {
                $project = Initialize-GlobalProject 'project'
                Install-GlobalConfiguration $project Example
                $receipt = Get-ConfigurationReceiptPath $project Example
                $data = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
                $data.schemaVersion = 3
                Write-Text $receipt ($data | ConvertTo-Json -Depth 20)
                $before = Get-GlobalState
                $captured = $null
                try { & $globalScript -ProjectSearchPath $projectsRoot -WhatIf 6>$null }
                catch { $captured = $_ }
                $captured.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationBlocked'
                @($captured.TargetObject.Conflicts.Kind) | Should -Contain 'InvalidReceipt'
                Get-GlobalState | Should -BeExactly $before
            }
        }

        It 'accepts a valid root and proceeds to discovery under WhatIf' {
            $project = Initialize-GlobalProject 'project'
            Install-GlobalConfiguration $project Example
            $before = Get-GlobalState
            $result = Invoke-GlobalSync -Preview
            $result.Discovery.RepositoriesInspected | Should -Be 1
            $result.Summary.Installations | Should -Be 1
            Get-GlobalState | Should -BeExactly $before
        }

        It 'reports a missing explicitly mapped source as a synchronization conflict after discovery' {
            $project = Initialize-GlobalProject 'project'
            Install-GlobalConfiguration $project Example
            Remove-Item -LiteralPath $settingsSource
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync -Preview
            @($blocked.Conflicts.Kind) | Should -Contain 'MissingSource'
            $blocked.Discovery.RepositoriesInspected | Should -Be 1
            Get-GlobalState | Should -BeExactly $before
        }
    }

    Context 'Discovery' {
        It 'preserves discovery errors and blocks partial planning with <RootSelection> root selection (WhatIf: <Preview>)' -ForEach @(
            @{ RootSelection = 'automatic'; Preview = $false }
            @{ RootSelection = 'automatic'; Preview = $true }
            @{ RootSelection = 'matching'; Preview = $false }
            @{ RootSelection = 'matching'; Preview = $true }
            @{ RootSelection = 'foreign'; Preview = $false }
            @{ RootSelection = 'foreign'; Preview = $true }
        ) {
            $one = Initialize-GlobalProject 'valid project'
            $two = Initialize-GlobalProject 'invalid project'
            Install-GlobalConfiguration $one Example
            Install-GlobalConfiguration $two Example
            Write-Text (Join-Path $one $settingsDestination) 'pending change'
            $invalidReceipt = Get-ConfigurationReceiptPath $two Example
            Write-Text $invalidReceipt '{ not json'
            $missingSearchPath = Join-Path $caseDirectory 'missing search path'
            $parameters = @{
                ProjectSearchPath = @($projectsRoot, $missingSearchPath)
                Direction = 'All'
                WhatIf = $Preview
                Confirm = $false
                PassThru = $true
            }
            if ($RootSelection -eq 'matching') { $parameters.ConfigurationRoot = $packageRoot }
            if ($RootSelection -eq 'foreign') {
                $foreignRoot = Join-Path $caseDirectory 'foreign packages'
                Copy-Item -LiteralPath $packageRoot -Destination $foreignRoot -Recurse
                $parameters.ConfigurationRoot = $foreignRoot
                $foreignHash = (Get-FileHash (Join-Path $foreignRoot 'Example\settings.json')).Hash
            }
            $before = Get-GlobalState
            Mock -ModuleName ConfigurationSync Resolve-SyncConfigurationRoot { throw 'Root resolution ran' }
            Mock -ModuleName ConfigurationSync Get-ConfigurationManifest { throw 'Manifest resolution ran' }
            $messages = [Collections.Generic.List[string]]::new()
            $captured = $null
            try {
                & $globalScript @parameters 6>&1 | ForEach-Object { $messages.Add("$_") }
            }
            catch { $captured = $_ }

            $captured.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationBlocked'
            $blocked = $captured.TargetObject
            $blocked.Status | Should -BeExactly 'Blocked'
            $blocked.Executed | Should -BeFalse
            $blocked.Discovery.Blocked | Should -BeTrue
            $blocked.CollectionEvaluated | Should -BeFalse
            $blocked.DistributionEvaluated | Should -BeFalse
            $blocked.Collection.Count | Should -Be 0
            $blocked.Distribution.Count | Should -Be 0
            $blocked.Summary.Planned.SourceUpdates | Should -Be 0
            $blocked.Summary.Planned.DestinationUpdates | Should -Be 0
            $blocked.Summary.Planned.BaselineUpdates | Should -Be 0
            $blocked.Summary.Planned.ReceiptUpdates | Should -Be 0
            @($blocked.Conflicts.Kind) | Should -Contain 'Discovery'
            @($blocked.Conflicts.Kind) | Should -Contain 'InvalidReceipt'
            ($blocked.Conflicts | Where-Object Kind -eq 'Discovery').Message |
                Should -Match ([regex]::Escape($missingSearchPath))
            ($blocked.Conflicts | Where-Object Kind -eq 'InvalidReceipt').Message |
                Should -Match ([regex]::Escape($invalidReceipt))
            $report = $messages -join "`n"
            $report | Should -Match ([regex]::Escape($missingSearchPath))
            $report | Should -Match ([regex]::Escape($invalidReceipt))
            $report | Should -Match 'Project search path does not exist'
            $report | Should -Match 'InvalidReceipt.*Inspect and resolve it manually'
            if ($RootSelection -eq 'foreign') {
                @($blocked.Conflicts.Kind) | Should -Contain 'ForeignConfigurationRoot'
                $report | Should -Match 'ForeignConfigurationRoot'
                (Get-FileHash (Join-Path $foreignRoot 'Example\settings.json')).Hash | Should -BeExactly $foreignHash
            }
            Should -Invoke -ModuleName ConfigurationSync Resolve-SyncConfigurationRoot -Times 0 -Exactly
            Should -Invoke -ModuleName ConfigurationSync Get-ConfigurationManifest -Times 0 -Exactly
            Get-GlobalState | Should -BeExactly $before
        }

        It 'discovers every project and configuration across independent roots and nested directories' -Tag 'pv-id:globalsync.discovery-disjoint-roots' {
            $one = Initialize-GlobalProject 'project one'
            $two = Initialize-GlobalProject 'group\project two'
            $otherRoot = Join-Path $caseDirectory 'other projects'
            $three = Join-Path $otherRoot 'project one'
            $null = New-Item -ItemType Directory -Path $three -Force
            & git init --quiet -- $three
            if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
            Install-GlobalConfiguration $one Example
            Install-GlobalConfiguration $one LLVM
            Install-GlobalConfiguration $two Example
            Install-GlobalConfiguration $three LLVM

            $result = Invoke-GlobalSync -SearchPath @($projectsRoot, $otherRoot)
            $result.Status | Should -BeExactly 'NoChanges'
            $result.Summary.Projects | Should -Be 3
            $result.Summary.Installations | Should -Be 4
            @($result.Projects.ProjectRoot | Sort-Object) | Should -Be @(@($one, $two, $three) | Sort-Object)
            @(($result.Projects | Where-Object ProjectRoot -eq $one).Configurations.Configuration | Sort-Object) |
                Should -Be @('Example', 'LLVM')
            $result.Conflicts.Count | Should -Be 0
        }

        It 'treats repeated search paths and a containing repository as one project' {
            $one = Initialize-GlobalProject 'project one'
            Install-GlobalConfiguration $one Example

            $result = Invoke-GlobalSync -SearchPath @($projectsRoot, $one, (Join-Path $one '.'))
            $result.Summary.Projects | Should -Be 1
            $result.Conflicts.Count | Should -Be 0
        }

        It 'discovers linked worktrees and blocks when a linked worktree with receipts is missing' {
            $one = Initialize-GlobalProject 'project one'
            & git -C $one -c user.name=Test -c user.email=test@example.invalid commit --quiet --allow-empty -m init
            $linked = Join-Path $caseDirectory 'outside\linked worktree'
            & git -C $one worktree add --quiet --detach -- $linked
            $LASTEXITCODE | Should -Be 0
            Install-GlobalConfiguration $linked Example

            $result = Invoke-GlobalSync
            @($result.Projects.ProjectRoot) | Should -Contain ([IO.Path]::GetFullPath($linked))

            Remove-Item -LiteralPath $linked -Recurse -Force
            $blocked = Get-BlockedGlobalSync
            @($blocked.Conflicts | Where-Object Kind -eq 'Discovery').Message -join "`n" |
                Should -Match 'directory is missing'
        }

        It 'blocks invalid receipts without mutating any participant' {
            $one = Initialize-GlobalProject 'project one'
            $two = Initialize-GlobalProject 'project two'
            Install-GlobalConfiguration $one Example
            Install-GlobalConfiguration $two Example
            Write-Text (Join-Path $one $settingsDestination) 'changed'
            Write-Text (Get-ConfigurationReceiptPath $two Example) '{ not json'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync
            $blocked.Status | Should -BeExactly 'Blocked'
            @($blocked.Conflicts.Kind) | Should -Contain 'InvalidReceipt'
            $blocked.Discovery.Blocked | Should -BeTrue
            $blocked.CollectionEvaluated | Should -BeFalse
            Get-GlobalState | Should -BeExactly $before
        }

        It 'blocks installations that cannot be resolved against the configuration root' {
            $one = Initialize-GlobalProject 'project one'
            Install-GlobalConfiguration $one Example
            Install-GlobalConfiguration $one LLVM
            Remove-Item -LiteralPath $llvm -Recurse -Force
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync
            $conflict = @($blocked.Conflicts | Where-Object Kind -eq 'UnresolvedConfiguration')
            $conflict.Count | Should -Be 1
            $conflict[0].Message | Should -Match "configuration 'LLVM'.*cannot be resolved"
            @($blocked.Conflicts.Kind) | Should -Not -Contain 'ForeignConfigurationRoot'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'counts a project reached through a junction alias once and does not traverse nested reparse points' {
            $realProjects = Join-Path $caseDirectory 'real'
            $script:projectsRoot = Join-Path $realProjects 'projects'
            $one = Initialize-GlobalProject 'project one'
            Install-GlobalConfiguration $one Example
            Write-Text (Join-Path $one $settingsDestination) 'changed once'
            $alias = Join-Path $caseDirectory 'alias'
            Initialize-TestJunctionFixture -Path $alias -Target $realProjects
            $nestedAlias = Join-Path $projectsRoot 'nested alias'
            Initialize-TestJunctionFixture -Path $nestedAlias -Target $one

            $result = Invoke-GlobalSync -SearchPath @($projectsRoot, (Join-Path $alias 'projects'))
            $result.Summary.Projects | Should -Be 1
            $result.Discovery.Complete | Should -BeFalse
            $skipped = @($result.Discovery.SkippedPaths | Where-Object Path -eq $nestedAlias)
            $skipped.Count | Should -Be 1
            $skipped[0].Reason | Should -BeExactly 'ReparsePoint'
            @(@($result.Collection)[0].Destinations).Count | Should -Be 1
            Read-Text $settingsSource | Should -BeExactly 'changed once'
            Remove-Item -LiteralPath $nestedAlias, $alias -Force
        }

        It 'rejects a search path that is itself a reparse point' {
            $one = Initialize-GlobalProject 'project one'
            Install-GlobalConfiguration $one Example
            $alias = Join-Path $caseDirectory 'alias'
            Initialize-TestJunctionFixture -Path $alias -Target $projectsRoot

            $blocked = Get-BlockedGlobalSync -SearchPath @($alias)
            ($blocked.Conflicts | Where-Object Kind -eq 'Discovery').Message | Should -Match 'reparse point'
            Remove-Item -LiteralPath $alias -Force
        }

        It 'blocks stale claims that the current manifest no longer selects' {
            $one = Initialize-GlobalProject 'project one'
            Install-GlobalConfiguration $one Example
            Write-GlobalPackage Example @(
                @{ source = 'settings.json'; destination = 'config/renamed.json' }
            ) | Out-Null

            $blocked = Get-BlockedGlobalSync
            @($blocked.Conflicts.Kind) | Should -Contain 'StaleClaim'
        }
    }

    Context 'ToSource' {
        BeforeEach {
            $script:one = Initialize-GlobalProject 'project one'
            $script:two = Initialize-GlobalProject 'project two'
            $script:three = Initialize-GlobalProject 'project three'
            foreach ($project in $one, $two, $three) { Install-GlobalConfiguration -Project $project -Configuration Example -FreshExample }
            $script:baselineHash = Get-TextHash 'baseline settings'
        }

        It 'is the default direction and collects one modified destination with provenance' {
            Write-Text (Join-Path $one $settingsDestination) 'changed in one'

            $result = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -PassThru -Confirm:$false 6>$null
            $result.Direction | Should -BeExactly 'ToSource'
            $result.Status | Should -BeExactly 'Completed'
            $result.DistributionEvaluated | Should -BeFalse
            Read-Text $settingsSource | Should -BeExactly 'changed in one'
            Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'baseline settings'
            Read-Text (Join-Path $three $settingsDestination) | Should -BeExactly 'baseline settings'

            $entry = @($result.Collection)[0]
            $entry.ProviderPackage | Should -BeExactly 'Example'
            $entry.SourceRelativePath | Should -BeExactly 'settings.json'
            $entry.Outcome | Should -BeExactly 'Updated'
            $entry.SourceUpdated | Should -BeTrue
            $entry.IdenticalContributions | Should -BeFalse
            @($entry.ContributingProjects) | Should -Be @($one)
            @($entry.Destinations).Count | Should -Be 3
            @($entry.Destinations | Where-Object Modified).ProjectRoot | Should -Be $one
            @($entry.Destinations | Where-Object { -not $_.Modified }).Count | Should -Be 2

            Get-ReceiptState $one Example $settingsDestination | Should -BeExactly (Get-TextHash 'changed in one')
            Get-ReceiptState $two Example $settingsDestination | Should -BeExactly $baselineHash
            Get-ReceiptState $three Example $settingsDestination | Should -BeExactly $baselineHash
        }

        It 'treats identical changes from several destinations as one change with all contributors' {
            Write-Text (Join-Path $one $settingsDestination) 'same change'
            Write-Text (Join-Path $three $settingsDestination) 'same change'

            $result = Invoke-GlobalSync
            Read-Text $settingsSource | Should -BeExactly 'same change'
            $entry = @($result.Collection)[0]
            $entry.IdenticalContributions | Should -BeTrue
            @($entry.ContributingProjects | Sort-Object) | Should -Be @(@($one, $three) | Sort-Object)
            @($entry.Destinations | Where-Object Contributed).Count | Should -Be 2
            Get-ReceiptState $two Example $settingsDestination | Should -BeExactly $baselineHash
            Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'baseline settings'
        }

        It 'reports different destination changes as a conflict without selecting a winner' {
            Write-Text (Join-Path $one $settingsDestination) 'change A'
            Write-Text (Join-Path $two $settingsDestination) 'change B'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync
            $conflict = @($blocked.Conflicts | Where-Object Kind -eq 'DivergentDestinationChanges')[0]
            @($conflict.Projects | Sort-Object) | Should -Be @(@($one, $two) | Sort-Object)
            @($conflict.Sources.SourcePath) | Should -Contain $settingsSource
            @($conflict.Destinations).Count | Should -Be 2
            Get-GlobalState | Should -BeExactly $before
        }

        It 'reports an independent source change together with a destination change as a three-way conflict' {
            Write-Text $settingsSource 'source change'
            Write-Text (Join-Path $two $settingsDestination) 'destination change'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync
            @($blocked.Conflicts.Kind) | Should -Contain 'SourceAndDestinationChanged'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'does not let unchanged destinations overwrite a changed source' -Tag 'pv-id:globalsync.source-only-real-outcome' {
            Write-Text $settingsSource 'source change'
            $before = Get-GlobalState

            $result = Invoke-GlobalSync
            $result.Status | Should -BeExactly 'NoChanges'
            Read-Text $settingsSource | Should -BeExactly 'source change'
            $result.Collection[0].Outcome | Should -BeExactly 'AlreadyCurrent'
            @($result.Collection[0].Destinations).Count | Should -Be 3
            foreach ($destination in $result.Collection[0].Destinations) {
                $destination.MatchesSource | Should -BeFalse
            }
            Get-GlobalState | Should -BeExactly $before
        }

        It 'writes a collected dependency change to the provider package rather than the consumer' -Tag 'pv-id:globalsync.real-provider-dependency' {
            Install-GlobalConfiguration $one LLVM
            Install-GlobalConfiguration $two LLVM
            Write-Text (Join-Path $two $policyDestination) 'policy from two'

            $result = Invoke-GlobalSync
            Read-Text $policySource | Should -BeExactly 'policy from two'
            Read-Text $llvmSource | Should -BeExactly 'llvm settings'
            Test-Path -LiteralPath (Join-Path $llvm 'policy.md') | Should -BeFalse
            $entry = @($result.Collection | Where-Object SourceUpdated)[0]
            $entry.ProviderPackage | Should -BeExactly 'OpenSource'
            $entry.SourcePath | Should -BeExactly $policySource
            @($entry.ContributingProjects) | Should -Be @($two)
            $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $two LLVM) LLVM
            $receipt.SchemaVersion | Should -Be 4
            $policyEntry = @($receipt.Files | Where-Object Destination -eq $policyDestination)[0]
            $policyEntry.Provenance[0].ProviderPackage | Should -BeExactly 'OpenSource'
            @($policyEntry.Provenance[0].DependencyChains[0]) | Should -Be @('LLVM', 'OpenSource')
        }
    }

    Context 'ToDestinations' {
        BeforeEach {
            $script:one = Initialize-GlobalProject 'project one'
            $script:two = Initialize-GlobalProject 'project two'
            foreach ($project in $one, $two) { Install-GlobalConfiguration -Project $project -Configuration Example -FreshExample }
        }

        It 'distributes a source change to every destination and advances their baselines' {
            Write-Text $settingsSource 'distributed'

            $result = Invoke-GlobalSync -Direction ToDestinations
            $result.CollectionEvaluated | Should -BeFalse
            foreach ($project in $one, $two) {
                Read-Text (Join-Path $project $settingsDestination) | Should -BeExactly 'distributed'
                Get-ReceiptState $project Example $settingsDestination | Should -BeExactly (Get-TextHash 'distributed')
            }
            $entries = @($result.Distribution | Where-Object Outcome -eq 'Updated')
            $entries.Count | Should -Be 2
            @($entries.ProjectRoot | Sort-Object) | Should -Be @(@($one, $two) | Sort-Object)
            $entries[0].DestinationPath | Should -BeLike "*$settingsDestination"
            @($entries[0].Sources)[0].ProviderPackage | Should -BeExactly 'Example'
            $result.Summary.Executed.DestinationUpdates | Should -Be 2
            $entries | ForEach-Object { $_.DestinationUpdated | Should -BeTrue }
        }

        It 'reports a destination that already matches the source as current and advances its baseline' -Tag 'pv-id:globalsync.baseline-current-integration' {
            Write-Text $settingsSource 'distributed'
            Write-Text (Join-Path $one $settingsDestination) 'distributed'

            $result = Invoke-GlobalSync -Direction ToDestinations
            ($result.Distribution | Where-Object ProjectRoot -eq $one).Outcome | Should -BeExactly 'AlreadyCurrent'
            ($result.Distribution | Where-Object ProjectRoot -eq $two).Outcome | Should -BeExactly 'Updated'
            Get-ReceiptState $one Example $settingsDestination | Should -BeExactly (Get-TextHash 'distributed')
        }

        It 'blocks every participant when the source and a destination changed independently' {
            Write-Text $settingsSource 'distributed'
            Write-Text (Join-Path $two $settingsDestination) 'local edit'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync -Direction ToDestinations
            $conflict = @($blocked.Conflicts | Where-Object Kind -eq 'DestinationModified')[0]
            @($conflict.Projects) | Should -Be @($two)
            ($blocked.Distribution | Where-Object ProjectRoot -eq $two).Outcome | Should -BeExactly 'Conflict'
            $notExecuted = @($blocked.Distribution | Where-Object ProjectRoot -eq $one)[0]
            $notExecuted.Outcome | Should -BeExactly 'NotExecuted'
            $notExecuted.UpdateProposed | Should -BeTrue
            $notExecuted.DestinationUpdated | Should -BeFalse
            $blocked.Summary.Planned.DestinationUpdates | Should -Be 1
            $blocked.Summary.Executed.DestinationUpdates | Should -Be 0
            Get-GlobalState | Should -BeExactly $before
            Read-Text $settingsSource | Should -BeExactly 'distributed'
        }

        It 'preserves a destination that is ahead of an unchanged source and distributes unrelated files' -Tag 'pv-id:globalsync.preserved-local-integration' {
            Install-GlobalConfiguration $one OpenSource
            Install-GlobalConfiguration $two OpenSource
            Write-Text (Join-Path $two $settingsDestination) 'local edit'
            Write-Text $policySource 'new policy'

            $result = Invoke-GlobalSync -Direction ToDestinations
            $result.Status | Should -BeExactly 'Completed'
            $result.Conflicts.Count | Should -Be 0
            $local = @($result.Distribution | Where-Object {
                $_.ProjectRoot -eq $two -and $_.Destination -eq $settingsDestination
            })[0]
            $local.Outcome | Should -BeExactly 'LocallyModified'
            $local.UpdateProposed | Should -BeFalse
            $local.DestinationUpdated | Should -BeFalse
            $local.Message | Should -Match 'ToSource'
            $result.Summary.LocallyModifiedDestinations | Should -Be 1
            Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'local edit'
            Get-ReceiptState $two Example $settingsDestination | Should -BeExactly (Get-TextHash 'baseline settings')
            Read-Text (Join-Path $one $settingsDestination) | Should -BeExactly 'baseline settings'
            Read-Text $settingsSource | Should -BeExactly 'baseline settings'
            foreach ($project in $one, $two) {
                Read-Text (Join-Path $project $policyDestination) | Should -BeExactly 'new policy'
            }
            $result.Summary.Executed.DestinationUpdates | Should -Be 2

            $collected = Invoke-GlobalSync
            Read-Text $settingsSource | Should -BeExactly 'local edit'
            @($collected.Collection | Where-Object SourceUpdated).ContributingProjects | Should -Be @($two)
        }

        It 'writes a shared physical destination once and updates every claim consistently' {
            Install-GlobalConfiguration $one OpenSource
            Install-GlobalConfiguration $one LLVM
            Write-Text $policySource 'new policy'
            $writes = [Collections.Generic.List[string]]::new()
            Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
                if ($Phase -eq 'AfterReplace') { $writes.Add($Path) }
            }

            $result = Invoke-GlobalSync -Direction ToDestinations
            $sharedPath = Join-Path $one $policyDestination
            @($writes | Where-Object { $_ -eq $sharedPath }).Count | Should -Be 1
            $entry = @($result.Distribution | Where-Object DestinationPath -eq $sharedPath)
            $entry.Count | Should -Be 1
            @($entry[0].Configurations | Sort-Object) | Should -Be @('LLVM', 'OpenSource')
            $newHash = Get-TextHash 'new policy'
            Get-ReceiptState $one OpenSource $policyDestination | Should -BeExactly $newHash
            Get-ReceiptState $one LLVM $policyDestination | Should -BeExactly $newHash
            @(Get-ConfigurationReceiptCatalog $one).Count | Should -Be 3

            DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $one -Configuration LLVM -Confirm:$false 6>$null
            Test-Path -LiteralPath $sharedPath | Should -BeTrue
            DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $one -Configuration OpenSource -Confirm:$false 6>$null
            Test-Path -LiteralPath $sharedPath | Should -BeFalse
        }
    }

    Context 'All' {
        BeforeEach {
            $script:one = Initialize-GlobalProject 'project one'
            $script:two = Initialize-GlobalProject 'project two'
            $script:three = Initialize-GlobalProject 'project three'
            foreach ($project in $one, $two, $three) { Install-GlobalConfiguration -Project $project -Configuration Example -FreshExample }
        }

        It 'collects then distributes and leaves every installation with the final baseline' {
            Write-Text (Join-Path $two $settingsDestination) 'round trip'

            $result = Invoke-GlobalSync -Direction All
            $result.CollectionEvaluated | Should -BeTrue
            $result.DistributionEvaluated | Should -BeTrue
            Read-Text $settingsSource | Should -BeExactly 'round trip'
            $finalHash = Get-TextHash 'round trip'
            foreach ($project in $one, $two, $three) {
                Read-Text (Join-Path $project $settingsDestination) | Should -BeExactly 'round trip'
                Get-ReceiptState $project Example $settingsDestination | Should -BeExactly $finalHash
            }
            ($result.Distribution | Where-Object ProjectRoot -eq $two).Outcome | Should -BeExactly 'AlreadyCurrent'
            @($result.Distribution | Where-Object Outcome -eq 'Updated').Count | Should -Be 2
        }

        It 'does not begin distribution when collection finds a conflict' {
            Write-Text (Join-Path $one $settingsDestination) 'change A'
            Write-Text (Join-Path $two $settingsDestination) 'change B'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync -Direction All
            $blocked.DistributionEvaluated | Should -BeFalse
            @($blocked.Distribution).Count | Should -Be 0
            Get-GlobalState | Should -BeExactly $before
        }

        It 'lets a later ToDestinations distribute a change collected by an earlier ToSource' {
            Write-Text (Join-Path $one $settingsDestination) 'collected'
            Invoke-GlobalSync | Out-Null

            $result = Invoke-GlobalSync -Direction ToDestinations
            $result.Conflicts.Count | Should -Be 0
            ($result.Distribution | Where-Object ProjectRoot -eq $one).Outcome | Should -BeExactly 'AlreadyCurrent'
            foreach ($project in $two, $three) {
                Read-Text (Join-Path $project $settingsDestination) | Should -BeExactly 'collected'
            }
            $hash = Get-TextHash 'collected'
            foreach ($project in $one, $two, $three) {
                Get-ReceiptState $project Example $settingsDestination | Should -BeExactly $hash
            }
        }

        It 'rolls back sources, destinations, and receipts when distribution fails' -Tag 'pv-id:globalsync.distribution-rollback' {
            Write-Text (Join-Path $one $settingsDestination) 'round trip'
            $before = Get-GlobalState
            $failingPath = Join-Path $three $settingsDestination
            Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
                if ($Phase -eq 'AfterInstallMove' -and $Path -eq $failingPath) { throw 'injected destination failure' }
            }

            { Invoke-GlobalSync -Direction All } | Should -Throw '*rolled back*injected destination failure*'
            Get-GlobalState | Should -BeExactly $before
        }
    }

    Context 'Safety and transactions' {
        BeforeEach {
            $script:one = Initialize-GlobalProject 'project one'
            $script:two = Initialize-GlobalProject 'project two'
            foreach ($project in $one, $two) {
                Install-GlobalConfiguration -Project $project -Configuration Example -FreshExample
                Install-GlobalConfiguration $project LLVM
            }
            Write-Text (Join-Path $one $settingsDestination) 'collected settings'
            Write-Text (Join-Path $two $policyDestination) 'collected policy'
        }

        It 'shows the global plan with provenance under WhatIf without mutating any participant' -Tag 'pv-id:globalsync.preview-provenance-nonmutation' {
            $before = Get-GlobalState

            $result = Invoke-GlobalSync -Direction All -Preview
            $result.Status | Should -BeExactly 'Planned'
            $result.Executed | Should -BeFalse
            $result.Summary.Planned.SourceUpdates | Should -Be 2
            $result.Summary.Executed.SourceUpdates | Should -Be 0
            $result.Summary.DestinationsAlreadyCurrent | Should -Be 4
            $settings = @($result.Collection | Where-Object ProviderPackage -eq 'Example')[0]
            @($settings.Destinations | Where-Object Contributed)[0].MatchesSource | Should -BeFalse
            @($result.Collection | Where-Object SourceUpdated).Count | Should -Be 0
            @($result.Collection | Where-Object SourceUpdateProposed).ProviderPackage | Sort-Object |
                Should -Be @('Example', 'OpenSource')
            @($result.Collection | Where-Object SourceUpdateProposed).Outcome | Sort-Object -Unique |
                Should -BeExactly 'Planned'
            Get-GlobalState | Should -BeExactly $before

            $report = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction All -WhatIf 6>&1 | Out-String
            $report | Should -Match '(?m)^Source updates \(proposed\):'
            $report | Should -Match 'Example[\\/]settings\.json'
            $report | Should -Not -Match 'Destination files already up to date:'
            $report | Should -Match 'project two'
            $report | Should -Match 'planned; not executed'
            ([regex]::Matches($report, 'Global configuration synchronization:')).Count | Should -Be 1
            $report | Should -Not -Match 'completed successfully'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'prints the plan once and summarizes completed work without repeating provenance' -Tag 'pv-id:globalsync.completed-real-report' {
            $report = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction All -Confirm:$false 6>&1 | Out-String

            ([regex]::Matches($report, 'Global configuration synchronization:')).Count | Should -Be 1
            $report | Should -Match 'Status:\s+Completed'
            $report | Should -Match 'Example[\\/]settings\.json'
            $report | Should -Match 'project two'
            $report | Should -Match '(?m)^Summary:'
            $report | Should -Match 'Source updates:\s+2'
            $report | Should -Match 'Destination updates:\s+2'
            $report | Should -Not -Match 'proposed|not executed|Receipt files'
            Read-Text $settingsSource | Should -BeExactly 'collected settings'
            Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'collected settings'
        }

        It 'rolls back every participant when <Name> fails' -ForEach @(
            @{ Name = 'a source update'; Phase = 'AfterBackup'; Target = 'Source' }
            @{ Name = 'a destination update'; Phase = 'DuringStage'; Target = 'Destination' }
            @{ Name = 'a receipt update'; Phase = 'AfterReplace'; Target = 'Receipt' }
            @{ Name = 'the final commit check'; Phase = 'BeforeGlobalCommit'; Target = 'Commit' }
        ) {
            $before = Get-GlobalState
            $failurePhase = $Phase
            $failureTarget = switch ($Target) {
                'Source' { $policySource }
                'Destination' { Join-Path $one $policyDestination }
                'Receipt' { Get-ConfigurationReceiptPath $two LLVM }
                'Commit' { [IO.Path]::GetFullPath($packageRoot) }
            }
            Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
                $matched = if ($Phase -eq 'DuringStage') {
                    (Split-Path -Parent $Path) -eq (Split-Path -Parent $failureTarget)
                }
                else { $Path -eq $failureTarget }
                if ($Phase -eq $failurePhase -and $matched) { throw 'injected failure' }
            }

            { Invoke-GlobalSync -Direction All } | Should -Throw '*rolled back*injected failure*'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'blocks a destination whose filesystem identity changed' {
            $path = Join-Path $two $settingsDestination
            Remove-Item -LiteralPath $path -Force
            Write-Text $path 'baseline settings'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync
            @($blocked.Conflicts.Kind) | Should -Contain 'ReplacedDestination'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'blocks a missing destination' {
            Remove-Item -LiteralPath (Join-Path $two $settingsDestination) -Force

            $blocked = Get-BlockedGlobalSync
            @($blocked.Conflicts.Kind) | Should -Contain 'MissingDestination'
        }

        It 'blocks unsupported version <Version> receipts before global synchronization changes state' -ForEach @(
            @{ Version = 2 }
            @{ Version = 3 }
        ) {
            $receiptPath = Get-ConfigurationReceiptPath $one LLVM
            $legacy = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable
            $legacy.schemaVersion = $Version
            $legacy.updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
            [IO.File]::WriteAllText($receiptPath, ($legacy | ConvertTo-Json -Depth 10))
            $before = Get-GlobalState

            foreach ($direction in 'ToSource', 'ToDestinations', 'All') {
                $blocked = Get-BlockedGlobalSync -Direction $direction
                $conflict = @($blocked.Conflicts | Where-Object Kind -eq 'InvalidReceipt')
                $conflict.Count | Should -Be 1
                $conflict[0].Message | Should -Match "Unsupported receipt schemaVersion '$Version'.*expected 4 or 5"
                @($conflict[0].Projects) | Should -Be @($one)
                Get-GlobalState | Should -BeExactly $before
            }
        }

        It 'blocks a valid project v5 receipt at the existing global receipt-conflict boundary' -Tag 'pv-id:globalsync.safety-v5-boundary' {
            $receiptPath = Get-ConfigurationReceiptPath $one LLVM
            $stable = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable -DateKind String
            $stable.schemaVersion = 5
            $stable.packageId = 'example.llvm'
            $stable.destinationRoot = Get-ConfigurationRootOrigin $one
            $stable.dependencies = @()
            foreach ($file in $stable.files) { $file.strategy = 'copy'; $file.createdByInstaller = $true }
            $idPath = Get-ConfigurationReceiptPath -ProjectRoot $one -PackageId $stable.packageId `
                -ConfigurationRootIdentity $stable.configurationRoot.identity
            [IO.File]::WriteAllText($idPath, ($stable | ConvertTo-Json -Depth 10))
            [IO.File]::Delete($receiptPath)
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync -Direction All
            $conflict = @($blocked.Conflicts | Where-Object Kind -eq 'InvalidReceipt')
            $conflict.Count | Should -Be 1
            $conflict[0].Message | Should -Match 'execution is not supported for project receipt v5'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'leaves the per-project command working after a global synchronization' {
            Invoke-GlobalSync -Direction All | Out-Null
            Write-Text $settingsSource 'per-project change'

            & $syncScript -ProjectPath $one -ConfigurationRoot $packageRoot -Configuration Example `
                -Confirm:$false *>&1 | Out-Null
            Read-Text (Join-Path $one $settingsDestination) | Should -BeExactly 'per-project change'
            Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'collected settings'

            $result = Invoke-GlobalSync -Direction ToDestinations
            ($result.Distribution | Where-Object {
                $_.ProjectRoot -eq $one -and $_.Destination -eq $settingsDestination
            }).Outcome | Should -BeExactly 'AlreadyCurrent'
            Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'per-project change'
        }

        It 'keeps intact symbolic-link installations in verbose output and structured results only' {
            if (-not $suite.LinkAvailable) {
                Set-ItResult -Skipped -Because $suite.LinkUnavailableReason
                return
            }
            $linked = Join-Path $packageRoot 'Linked'
            New-Item -ItemType Directory -Path (Join-Path $linked 'Files') -Force | Out-Null
            Write-Text (Join-Path $linked 'Files\linked.txt') 'linked'
            [IO.File]::WriteAllText((Join-Path $linked 'manifest.json'), (@{
                schemaVersion = 1; name = 'Linked'; description = 'Linked'
                include = @('**/*'); links = @('**/*')
            } | ConvertTo-Json))
            Install-GlobalConfiguration $one Linked

            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction All -PassThru -Confirm:$false -Verbose 4>&1 6>&1
            $result = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            @($result.NotSynchronized | Where-Object Reason -eq 'SymbolicLink').Count | Should -Be 1
            $report = $output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
            $report | Should -Not -Match 'Not synchronized:|Configuration updates required:|linked\.txt'
            ($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
                Should -Match 'Not synchronized \[SymbolicLink\].*linked\.txt'
            (Get-Item -LiteralPath (Join-Path $one 'linked.txt')).LinkType | Should -BeExactly 'SymbolicLink'
        }

        It 'keeps a valid change as NotExecuted with its provenance when another file conflicts' -Tag 'pv-id:globalsync.blocked-real-provenance' {
            Write-Text (Join-Path $one $policyDestination) 'policy A'
            Write-Text (Join-Path $two $policyDestination) 'policy B'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync -Direction All
            $blocked.Status | Should -BeExactly 'Blocked'
            @($blocked.Conflicts.Kind) | Should -Contain 'DivergentDestinationChanges'
            $valid = @($blocked.Collection | Where-Object ProviderPackage -eq 'Example')[0]
            $valid.Outcome | Should -BeExactly 'NotExecuted'
            $valid.SourceUpdateProposed | Should -BeTrue
            $valid.SourceUpdated | Should -BeFalse
            @($valid.ContributingProjects) | Should -Be @($one)
            @($valid.Destinations | Where-Object Contributed).ProjectRoot | Should -Be @($one)
            $valid.IdenticalContributions | Should -BeFalse
            $conflicting = @($blocked.Collection | Where-Object ProviderPackage -eq 'OpenSource')[0]
            $conflicting.Outcome | Should -BeExactly 'Conflict'
            $conflicting.SourceUpdateProposed | Should -BeFalse
            @($conflicting.ContributingProjects).Count | Should -Be 0
            @($conflicting.Destinations | Where-Object Contributed).Count | Should -Be 0
            $blocked.Summary.Planned.SourceUpdates | Should -Be 1
            foreach ($count in $blocked.Summary.Executed.PSObject.Properties.Value) { $count | Should -Be 0 }
            $blocked.Executed | Should -BeFalse
            Get-GlobalState | Should -BeExactly $before
        }

        It 'attaches the rolled-back result to an execution failure with or without PassThru' -Tag 'pv-id:globalsync.safety-rollback-result' {
            $before = Get-GlobalState
            $failingPath = Join-Path $one $policyDestination
            Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
                if ($Phase -eq 'AfterInstallMove' -and $Path -eq $failingPath) { throw 'injected destination failure' }
            }

            foreach ($passThru in $true, $false) {
                $captured = $null
                $messages = [Collections.Generic.List[object]]::new()
                try {
                    & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot -Direction All `
                        -PassThru:$passThru -Confirm:$false 6>&1 | ForEach-Object { $messages.Add($_) }
                }
                catch { $captured = $_ }
                $report = $messages | Out-String
                $report | Should -Match 'Status:\s+RolledBack'
                $report | Should -Match 'Source updates \(not executed\):'
                $report | Should -Match 'Destination updates:\s+0'
                $report | Should -Match 'Rollback: all modified participants were restored'
                $captured.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationFailed'
                $captured.Exception.InnerException.Message | Should -BeExactly 'injected destination failure'
                $result = $captured.TargetObject
                $result.Status | Should -BeExactly 'RolledBack'
                $result.Executed | Should -BeFalse
                $result.Failure.Message | Should -BeExactly 'injected destination failure'
                $result.Failure.RollbackSucceeded | Should -BeTrue
                @($result.Failure.RollbackErrors).Count | Should -Be 0
                @($result.Failure.Journal | Where-Object RollbackStatus -eq 'Restored').Path | Should -Contain $policySource
                @($result.Failure.AffectedPaths) | Should -Contain $failingPath
                @($result.Failure.Journal | Where-Object { $_.BackupPresent -or $_.StagePresent }).Count | Should -Be 0
                @($result.Collection + $result.Distribution | Where-Object Outcome -in 'Planned', 'Updated').Count |
                    Should -Be 0
                foreach ($count in $result.Summary.Executed.PSObject.Properties.Value) { $count | Should -Be 0 }
                Get-GlobalState | Should -BeExactly $before
            }
        }

        It 'reports the exact backup path when rollback cannot restore a participant' -Tag 'pv-id:globalsync.safety-backup-path' {
            $commitPath = [IO.Path]::GetFullPath($packageRoot)
            $tamperPath = $settingsSource
            Mock -ModuleName ConfigurationSync Invoke-SyncCheckpoint {
                if ($Phase -eq 'BeforeGlobalCommit' -and $Path -eq $commitPath) {
                    [IO.File]::WriteAllText($tamperPath, 'concurrent edit')
                    throw 'injected commit failure'
                }
            }

            $captured = $null
            $messages = [Collections.Generic.List[object]]::new()
            try {
                & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot -Direction All `
                    -Confirm:$false 6>&1 | ForEach-Object { $messages.Add($_) }
            }
            catch { $captured = $_ }
            $report = $messages | Out-String
            $report | Should -Match 'Status:\s+RollbackFailed'
            $report | Should -Match 'Rollback: INCOMPLETE'
            $report | Should -Match 'Source updates:\s+0'
            $captured.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationRollbackFailed'
            $captured.Exception.InnerException.Message | Should -BeExactly 'injected commit failure'
            $result = $captured.TargetObject
            $result.Status | Should -BeExactly 'RollbackFailed'
            $result.Failure.RollbackSucceeded | Should -BeFalse
            $record = @($result.Failure.Journal | Where-Object Path -eq $settingsSource)[0]
            $record.RollbackStatus | Should -BeExactly 'Failed'
            $record.BackupPresent | Should -BeTrue
            Read-Text $record.BackupPath | Should -BeExactly 'baseline settings'
            @($result.Failure.Recovery) -join "`n" | Should -Match ([regex]::Escape($record.BackupPath))
            $report | Should -Match "Recovery:.*$([regex]::Escape($record.BackupPath))"
            Read-Text $settingsSource | Should -BeExactly 'concurrent edit'
            Read-Text $policySource | Should -BeExactly 'shared policy'
            Read-Text (Join-Path $one $policyDestination) | Should -BeExactly 'shared policy'
        }
    }

    Context 'Configuration root provenance' {
        BeforeEach {
            $script:one = Initialize-GlobalProject 'project one'
            $script:two = Initialize-GlobalProject 'project two'
            Install-GlobalConfiguration $one Example
            $script:foreignRoot = Join-Path $caseDirectory 'foreign packages'
            $foreignExample = Join-Path $foreignRoot 'Example'
            New-Item -ItemType Directory -Path $foreignExample -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $example 'configuration.json') -Destination $foreignExample
            $script:foreignSource = Join-Path $foreignExample 'settings.json'
            Write-Text $foreignSource 'foreign settings'
            & $installScript -ProjectPath $two -ConfigurationRoot $foreignRoot -Configuration Example `
                -Confirm:$false *>&1 | Out-Null
            Write-Text (Join-Path $one $settingsDestination) 'local change'
            Write-Text (Join-Path $two $settingsDestination) 'foreign change'
            $script:foreignHash = (Get-FileHash -LiteralPath $foreignSource).Hash
        }

        It 'rejects multiple receipt identities without selecting either collection (WhatIf: <Preview>)' -ForEach @(
            @{ Preview = $false }
            @{ Preview = $true }
        ) {
            $before = Get-GlobalState
            { & $globalScript -ProjectSearchPath $projectsRoot -Direction All -WhatIf:$Preview -Confirm:$false 6>$null } |
                Should -Throw '*multiple configuration roots*ConfigurationRoot*'
            Get-GlobalState | Should -BeExactly $before
            (Get-FileHash -LiteralPath $foreignSource).Hash | Should -BeExactly $foreignHash
        }

        It 'detects an explicitly selected foreign root before resolving manifests' {
            $before = Get-GlobalState
            Mock -ModuleName ConfigurationSync Get-ConfigurationManifest { throw 'Manifest planning ran' }
            $blocked = Get-BlockedGlobalSync -Preview
            @($blocked.Conflicts.Kind) | Should -Contain 'ForeignConfigurationRoot'
            Should -Invoke -ModuleName ConfigurationSync Get-ConfigurationManifest -Times 0 -Exactly
            Get-GlobalState | Should -BeExactly $before
        }

        It 'blocks <Direction> (WhatIf: <Preview>) for an installation from another root with the same package name' -ForEach @(
            @{ Direction = 'ToSource'; Preview = $false }
            @{ Direction = 'ToDestinations'; Preview = $false }
            @{ Direction = 'All'; Preview = $false }
            @{ Direction = 'ToSource'; Preview = $true }
            @{ Direction = 'ToDestinations'; Preview = $true }
            @{ Direction = 'All'; Preview = $true }
        ) {
            $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $two Example) Example
            $receipt.ConfigurationRoot.Path | Should -BeExactly ([IO.Path]::GetFullPath($foreignRoot))
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync -Direction $Direction -Preview:$Preview
            $conflict = @($blocked.Conflicts | Where-Object Kind -eq 'ForeignConfigurationRoot')
            $conflict.Count | Should -Be 1
            @($conflict[0].Projects) | Should -Be @($two)
            $conflict[0].Message | Should -Match ([regex]::Escape([IO.Path]::GetFullPath($foreignRoot)))
            $blocked.Discovery.Blocked | Should -BeTrue
            $blocked.CollectionEvaluated | Should -BeFalse
            $blocked.DistributionEvaluated | Should -BeFalse
            Get-GlobalState | Should -BeExactly $before
            (Get-FileHash -LiteralPath $foreignSource).Hash | Should -BeExactly $foreignHash
        }

        It 'rejects a malformed package before reporting foreign receipts' {
            Write-Text (Join-Path $example 'configuration.json') '{ not json'
            $before = Get-GlobalState

            $captured = $null
            try { Invoke-GlobalSync }
            catch { $captured = $_ }
            $captured.Exception.Message | Should -Match 'Invalid ConfigurationRoot'
            $captured.Exception.Message | Should -Match 'not strict JSON'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'treats a configuration root replaced at the same path as foreign' {
            Remove-Item -LiteralPath $two -Recurse -Force
            $copy = Join-Path $caseDirectory 'copied packages'
            Copy-Item -LiteralPath $packageRoot -Destination $copy -Recurse
            Remove-Item -LiteralPath $packageRoot -Recurse -Force
            Rename-Item -LiteralPath $copy -NewName (Split-Path -Leaf $packageRoot)

            $blocked = Get-BlockedGlobalSync
            $conflict = @($blocked.Conflicts | Where-Object Kind -eq 'ForeignConfigurationRoot')[0]
            $conflict.Message | Should -Match 'replaced'
            Read-Text $settingsSource | Should -BeExactly 'baseline settings'
        }

        It 'accepts a renamed configuration root as the same origin and reports the relocation' {
            Remove-Item -LiteralPath $two -Recurse -Force
            $renamed = Join-Path $caseDirectory 'renamed packages'
            Rename-Item -LiteralPath $packageRoot -NewName (Split-Path -Leaf $renamed)
            $script:packageRoot = $renamed

            $result = Invoke-GlobalSync
            $result.Status | Should -BeExactly 'Completed'
            @($result.Notes) -join "`n" | Should -Match 'rename or move'
            Read-Text (Join-Path $renamed 'Example\settings.json') | Should -BeExactly 'local change'
        }
    }

    Context 'Baseline transitions' {
        BeforeEach {
            $script:one = Initialize-GlobalProject 'project one'
            $script:two = Initialize-GlobalProject 'project two'
            $script:three = Initialize-GlobalProject 'project three'
            foreach ($project in $one, $two, $three) { Install-GlobalConfiguration -Project $project -Configuration Example -FreshExample }
            $script:baselineHash = Get-TextHash 'baseline settings'
        }

        It 'plans a local edit according to the <Direction> policy without mutation' -ForEach @(
            @{ Direction = 'ToSource'; SourceWrites = 1; DestinationWrites = 0; Baselines = 1; Outcome = $null }
            @{ Direction = 'ToDestinations'; SourceWrites = 0; DestinationWrites = 0; Baselines = 0; Outcome = 'LocallyModified' }
            @{ Direction = 'All'; SourceWrites = 1; DestinationWrites = 2; Baselines = 3; Outcome = 'AlreadyCurrent' }
        ) {
            Write-Text (Join-Path $one $settingsDestination) 'local edit'
            $before = Get-GlobalState
            $plan = Get-ConfigurationGlobalSyncPlan -ProjectSearchPath $projectsRoot `
                -ConfigurationRoot $packageRoot -Direction $Direction
            $plan.Result.Conflicts.Count | Should -Be 0
            $plan.SourceWrites.Count | Should -Be $SourceWrites
            $plan.DestinationWrites.Count | Should -Be $DestinationWrites
            $plan.BaselineChanges.Count | Should -Be $Baselines
            if ($null -ne $Outcome) {
                ($plan.Result.Distribution | Where-Object ProjectRoot -eq $one).Outcome | Should -BeExactly $Outcome
            }
            Get-GlobalState | Should -BeExactly $before
        }

        It 'repeats ToSource and ToDestinations idempotently and detects a new edit between them' {
            Write-Text (Join-Path $one $settingsDestination) 'collected'
            (Invoke-GlobalSync).Status | Should -BeExactly 'Completed'
            $again = Invoke-GlobalSync
            $again.Status | Should -BeExactly 'NoChanges'
            $again.Conflicts.Count | Should -Be 0
            Get-ReceiptState $two Example $settingsDestination | Should -BeExactly $baselineHash

            Write-Text (Join-Path $two $settingsDestination) 'new edit in two'
            $blocked = Get-BlockedGlobalSync -Direction ToDestinations
            @($blocked.Conflicts | Where-Object Kind -eq 'DestinationModified').Projects | Should -Be @($two)
            Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'new edit in two'

            Write-Text (Join-Path $two $settingsDestination) 'baseline settings'
            (Invoke-GlobalSync -Direction ToDestinations).Status | Should -BeExactly 'Completed'
            $repeat = Invoke-GlobalSync -Direction ToDestinations
            $repeat.Status | Should -BeExactly 'NoChanges'
            @($repeat.Distribution.Outcome | Sort-Object -Unique) | Should -Be @('AlreadyCurrent')
            foreach ($project in $one, $two, $three) {
                Get-ReceiptState $project Example $settingsDestination | Should -BeExactly (Get-TextHash 'collected')
            }
            (Invoke-GlobalSync -Direction All).Status | Should -BeExactly 'NoChanges'
        }

        It 'treats a destination that already holds the collected change as current rather than conflicting' -Tag 'pv-id:globalsync.baseline-transitions-current' {
            Write-Text (Join-Path $one $settingsDestination) 'first'
            Invoke-GlobalSync | Out-Null
            Write-Text (Join-Path $one $settingsDestination) 'second'
            Write-Text (Join-Path $two $settingsDestination) 'second'

            $result = Invoke-GlobalSync
            $result.Conflicts.Count | Should -Be 0
            Read-Text $settingsSource | Should -BeExactly 'second'
            $entry = @($result.Collection)[0]
            @($entry.ContributingProjects) | Should -Be @($one)
            $twoReference = @($entry.Destinations | Where-Object ProjectRoot -eq $two)[0]
            $twoReference.Modified | Should -BeTrue
            $twoReference.Contributed | Should -BeFalse
            $twoReference.MatchesProposedSource | Should -BeTrue

            $distributed = Invoke-GlobalSync -Direction ToDestinations
            ($distributed.Distribution | Where-Object ProjectRoot -eq $two).Outcome | Should -BeExactly 'AlreadyCurrent'
            ($distributed.Distribution | Where-Object ProjectRoot -eq $three).Outcome | Should -BeExactly 'Updated'
            foreach ($project in $one, $two, $three) {
                Get-ReceiptState $project Example $settingsDestination | Should -BeExactly (Get-TextHash 'second')
            }
        }

        It 'still reports a genuinely different destination change after collection as a conflict' {
            Write-Text (Join-Path $one $settingsDestination) 'first'
            Invoke-GlobalSync | Out-Null
            Write-Text (Join-Path $one $settingsDestination) 'second'
            Write-Text (Join-Path $two $settingsDestination) 'different'
            $before = Get-GlobalState

            $blocked = Get-BlockedGlobalSync
            @($blocked.Conflicts | Where-Object Kind -eq 'SourceAndDestinationChanged').Projects | Should -Be @($two)
            Get-GlobalState | Should -BeExactly $before
        }
    }

    Context 'Discovery reporting' {
        BeforeAll {
            # Presentation fixtures enter through the public command after planning.
            function Get-GlobalReportingResultFixture {
                param([string]$Direction, [object[]]$Projects, [string]$Status = 'Planned')

                return [pscustomobject]@{
                    Direction = $Direction; ConfigurationRoot = $script:packageRoot; Status = $Status; Executed = $false
                    Discovery = @{
                        SearchPaths = @($script:projectsRoot); Complete = $true; Blocked = $false
                        RepositoriesInspected = $Projects.Count; RepositoriesWithoutInstallations = @(); SkippedPaths = @()
                    }
                    Projects = $Projects
                    CollectionEvaluated = $Direction -ne 'ToDestinations'; Collection = @()
                    DistributionEvaluated = $Direction -ne 'ToSource'; Distribution = @()
                    NotSynchronized = @(); BaselineUpdates = @(); Conflicts = @(); Notes = @(); Failure = $null
                    Summary = @{
                        Installations = @($Projects | ForEach-Object { $_.Configurations }).Count
                        Conflicts = 0; DestinationsAlreadyCurrent = 0; LocallyModifiedDestinations = 0
                        Planned = @{ SourceUpdates = 0; DestinationUpdates = 0; BaselineUpdates = 0; ReceiptUpdates = 0 }
                        Executed = @{ SourceUpdates = 0; DestinationUpdates = 0; BaselineUpdates = 0; ReceiptUpdates = 0 }
                    }
                }
            }

            function Get-BlockedGlobalReportingPlanFixture {
                param([string]$Direction)

                $one = Join-Path $script:projectsRoot 'project one'
                $two = Join-Path $script:projectsRoot 'project two'
                $projects = @(foreach ($project in $one, $two) {
                    @{
                        ProjectRoot = $project
                        Configurations = @(
                            @{ Configuration = 'Example'; SchemaVersion = 4 }
                            @{ Configuration = 'LLVM'; SchemaVersion = 4 }
                        )
                    }
                })
                $result = Get-GlobalReportingResultFixture -Direction $Direction -Projects $projects -Status Blocked
                $result.DistributionEvaluated = $false
                $result.Collection = @(@{
                    ProviderPackage = 'Example'; SourcePath = $script:settingsSource
                    Outcome = 'NotExecuted'; SourceUpdateProposed = $true
                    Destinations = @(); IdenticalContributions = $false
                })
                $result.Conflicts = @(@{
                    Kind = 'DivergentDestinationChanges'; Message = 'Destinations changed differently.'
                    Sources = @(@{
                        ProviderPackage = 'OpenSource'; SourceRelativePath = 'policy.md'; SourcePath = $script:policySource
                    })
                    Destinations = @(foreach ($project in $one, $two) {
                        @{
                            ProjectRoot = $project; Destination = $script:policyDestination
                            DestinationPath = Join-Path $project $script:policyDestination
                            Configurations = @('LLVM')
                        }
                    })
                })
                $result.Summary.Conflicts = 1
                $result.Summary.Planned.SourceUpdates = 1
                return @{ Result = $result; SourceWrites = @($result.Collection); DestinationWrites = @(); ReceiptUpdates = @() }
            }
        }

        It 'prints one blocked report with provenance and no completion summary' -Tag 'pv-id:globalsync.blocked-report-once' {
            $blockedPlan = Get-BlockedGlobalReportingPlanFixture -Direction All
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $blockedPlan }
            $messages = [Collections.Generic.List[object]]::new()
            $captured = $null
            try {
                & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                    -Direction All -Confirm:$false 6>&1 | ForEach-Object { $messages.Add($_) }
            }
            catch { $captured = $_ }
            $report = $messages | Out-String

            $captured.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationBlocked'
            ([regex]::Matches($report, 'Global configuration synchronization:')).Count | Should -Be 1
            $report | Should -Match 'Status:[ ]+Blocked'
            $report | Should -Match 'Source updates \(not executed\):'
            $report | Should -Match 'Example[\\/]settings\.json'
            $report | Should -Match 'Source updates:\s+0'
            $report | Should -Match 'Conflicts:'
            $report | Should -Match 'Summary:'
            $report | Should -Match '(?m)^Destination updates: not evaluated because source collection is blocked by conflicts\.\r?$'
            $captured.Exception.Message | Should -Match 'blocked by .* conflict'
            $report | Should -Not -Match 'completed successfully'
        }

        It 'fails a blocked plan under WhatIf with the result attached, with or without PassThru' -Tag 'pv-id:globalsync.blocked-preview-error' {
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $blockedPlan }
            foreach ($passThru in $true, $false) {
                $direction = if ($passThru) { 'All' } else { 'ToSource' }
                $blockedPlan = Get-BlockedGlobalReportingPlanFixture -Direction $direction

                $captured = $null
                try {
                    & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot -Direction $direction -WhatIf -PassThru:$passThru 6>$null
                }
                catch { $captured = $_ }
                $captured | Should -Not -BeNullOrEmpty
                $captured.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationBlocked'
                $captured.TargetObject.Status | Should -BeExactly 'Blocked'
                $captured.TargetObject.Direction | Should -BeExactly $direction
                $captured.TargetObject.Conflicts.Kind | Should -BeExactly 'DivergentDestinationChanges'
                $captured.TargetObject.Collection[0].Outcome | Should -BeExactly 'NotExecuted'
                $captured.TargetObject.Executed | Should -BeFalse
            }
        }

        It 'handles confirmation for <Scope> sync with <Mode>' -ForEach @(
            foreach ($scope in 'Project', 'Global') {
                @{ Scope = $scope; Mode = 'explicit approval'; Preference = 'High'; Options = '-Confirm'; Answer = 'Y'; Applied = $true }
                @{ Scope = $scope; Mode = 'preference-driven decline'; Preference = 'Medium'; Options = ''; Answer = 'N'; Applied = $false }
                @{ Scope = $scope; Mode = 'confirmation disabled'; Preference = 'Medium'; Options = '-Confirm:$false'; Answer = ''; Applied = $true }
                @{ Scope = $scope; Mode = 'ordinary execution'; Preference = 'High'; Options = ''; Answer = ''; Applied = $true }
                @{ Scope = $scope; Mode = 'WhatIf plus Confirm'; Preference = 'Medium'; Options = '-WhatIf -Confirm'; Answer = ''; Applied = $false }
            }
        ) {
            $project = Initialize-GlobalProject 'confirmation'
            Install-GlobalConfiguration $project Example
            Write-Text $settingsSource 'source update'
            $before = Get-GlobalState
            $module = Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1'
            $scopeArguments = if ($Scope -eq 'Global') {
                "-ProjectSearchPath '$($projectsRoot.Replace("'", "''"))' -Direction ToDestinations"
            } else {
                "-ProjectPath '$($project.Replace("'", "''"))' -Configuration Example"
            }
            $command = @"
`$ErrorActionPreference = 'Stop'
`$PSStyle.OutputRendering = 'PlainText'
Import-Module '$($module.Replace("'", "''"))'
`$global:ConfirmPreference = '$Preference'
Sync-DEConfiguration $scopeArguments -ConfigurationRoot '$($packageRoot.Replace("'", "''"))' $Options
"@
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
            $arguments = @('-NoLogo', '-NoProfile', '-EncodedCommand', $encoded)
            $pwsh = (Get-Process -Id $PID).Path
            $report = if ($Answer) { $Answer | & $pwsh @arguments 2>&1 | Out-String }
            else { & $pwsh -NonInteractive @arguments 2>&1 | Out-String }
            $LASTEXITCODE | Should -Be 0 -Because $report
            ([regex]::Matches($report, '(?m)^(Project|Global) configuration synchronization:')).Count | Should -Be 1
            if ($Answer) {
                $proposed = $report.IndexOf('Destination updates (proposed):')
                $proposed | Should -BeGreaterThan -1 -Because $report
                $response = [regex]::Match($report, "(?m)^$Answer\r?$")
                $response.Success | Should -BeTrue
                $response.Index | Should -BeGreaterThan $proposed
                $report.Substring($proposed, $response.Index - $proposed) | Should -Match 'settings\.json'
                $status = if ($Applied) { 'Completed' } else { 'Not executed' }
                ([regex]::Match($report, "(?m)^Status: $status\r?$")).Index | Should -BeGreaterThan $response.Index
                ([regex]::Matches($report, '(?m)^Destination updates \(proposed\):')).Count | Should -Be 1
                $report | Should -Not -Match '(?m)^Destination updates:\r?$'
            }
            elseif ($Applied) {
                $report | Should -Match 'Status:\s+Completed'
                $report | Should -Not -Match '\(proposed\)|planned; not executed'
            }
            else {
                $report | Should -Match 'Execution mode:\s+WhatIf'
                $report | Should -Match 'Destination updates \(proposed\):'
                $report | Should -Not -Match 'Status:\s+Completed'
            }
            if ($Applied) { Read-Text (Join-Path $project $settingsDestination) | Should -BeExactly 'source update' }
            else { Get-GlobalState | Should -BeExactly $before }
        }

        It 'reports the appropriate outcome for a managed symbolic link in <State> state' -ForEach @(
            @{ State = 'missing' }
            @{ State = 'replaced' }
            @{ State = 'retargeted' }
            @{ State = 'intact' }
        ) {
            $project = Initialize-GlobalProject 'link state'
            Install-GlobalConfiguration $project Example
            $destination = Join-Path $project $settingsDestination
            $receiptPath = Get-ConfigurationReceiptPath $project Example
            # Use a link receipt and simulate link metadata where needed so these
            # checks also run when Windows does not permit creating symbolic links.
            $receipt = (Read-Text $receiptPath) | ConvertFrom-Json -AsHashtable -DateKind String
            $receipt.files[0].type = 'SymbolicLink'
            $receipt.files[0].state = $settingsSource
            Write-Text $receiptPath ($receipt | ConvertTo-Json -Depth 10)
            $manifestPath = Join-Path $example 'configuration.json'
            $manifest = (Read-Text $manifestPath) | ConvertFrom-Json -AsHashtable
            $manifest.files[0].installMode = 'SymbolicLink'
            Write-Text $manifestPath ($manifest | ConvertTo-Json -Depth 10)
            if ($State -eq 'missing') { [IO.File]::Delete($destination) }
            if ($State -in 'intact', 'retargeted') {
                $target = if ($State -eq 'intact') { $settingsSource } else { $policySource }
                $readItem = & (Get-Module ConfigurationSync) { ${function:Get-ExistingItem} }
                Mock -ModuleName ConfigurationSync Get-ExistingItem {
                    if ($Path -eq $destination) { [pscustomobject]@{ LinkType = 'SymbolicLink'; Target = $target } }
                    else { & $readItem $Path }
                }
            }
            $before = Get-GlobalState
            $messages = [Collections.Generic.List[object]]::new()
            $failure = $null
            try {
                & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                    -Direction All -PassThru -Confirm:$false -Verbose 4>&1 6>&1 |
                    ForEach-Object { $messages.Add($_) }
            }
            catch { $failure = $_ }
            $report = $messages | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
            if ($State -eq 'intact') {
                $failure | Should -BeNullOrEmpty
                $report | Should -Not -Match 'SymbolicLink|Not synchronized:|settings\.json'
                ($messages | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
                    Should -Match 'Not synchronized \[SymbolicLink\].*settings\.json'
                $result = @($messages | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
                $result.NotSynchronized[0].Reason | Should -BeExactly 'SymbolicLink'
            }
            else {
                $failure.FullyQualifiedErrorId | Should -Match 'GlobalSynchronizationBlocked'
                $report | Should -Match '(?s)Conflicts:.*managed symbolic link that is missing, retargeted, or replaced'
                $failure.TargetObject.Conflicts[0].Kind | Should -BeExactly 'ModifiedDestination'
            }
            Get-GlobalState | Should -BeExactly $before
        }

        It 'counts configured worktrees separately from their installations in a current preview' -Tag 'pv-id:globalsync.current-preview-counts' {
            $one = Join-Path $projectsRoot 'project one'
            $two = Join-Path $projectsRoot 'project two'
            $projects = @(
                @{ ProjectRoot = $one; Configurations = @(
                    @{ Configuration = 'Example'; SchemaVersion = 4 }
                    @{ Configuration = 'OpenSource'; SchemaVersion = 4 }
                ) }
                @{ ProjectRoot = $two; Configurations = @(@{ Configuration = 'Example'; SchemaVersion = 4 }) }
            )
            $current = Get-GlobalReportingResultFixture -Direction All -Projects $projects -Status NoChanges
            $current.Discovery.RepositoriesInspected = 3
            $current.Discovery.RepositoriesWithoutInstallations = @(Join-Path $projectsRoot 'without installation')
            $current.Collection = @(
                @{ SourcePath = $settingsSource; Outcome = 'AlreadyCurrent'; SourceUpdateProposed = $false; IdenticalContributions = $false; Destinations = @() }
                @{ SourcePath = $policySource; Outcome = 'AlreadyCurrent'; SourceUpdateProposed = $false; IdenticalContributions = $false; Destinations = @() }
            )
            $current.Distribution = @(
                @{ ProjectRoot = $one; Destination = $settingsDestination; DestinationPath = Join-Path $one $settingsDestination
                    Outcome = 'AlreadyCurrent'; UpdateProposed = $false; Message = ''; Configurations = @('Example'); Sources = @(@{ SourcePath = $settingsSource }) }
                @{ ProjectRoot = $two; Destination = $settingsDestination; DestinationPath = Join-Path $two $settingsDestination
                    Outcome = 'AlreadyCurrent'; UpdateProposed = $false; Message = ''; Configurations = @('Example'); Sources = @(@{ SourcePath = $settingsSource }) }
                @{ ProjectRoot = $one; Destination = $policyDestination; DestinationPath = Join-Path $one $policyDestination
                    Outcome = 'AlreadyCurrent'; UpdateProposed = $false; Message = ''; Configurations = @('OpenSource'); Sources = @(@{ SourcePath = $policySource }) }
            )
            $current.Summary.DestinationsAlreadyCurrent = 3
            $currentPlan = @{ Result = $current; SourceWrites = @(); DestinationWrites = @(); ReceiptUpdates = @() }
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $currentPlan }

            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction All -WhatIf -PassThru -Verbose 4>&1 6>&1
            $result = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            $report = $output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
            $result.Status | Should -BeExactly 'NoChanges'
            $result.Discovery.RepositoriesInspected | Should -Be 3
            $result.Summary.Installations | Should -Be 3
            $result.Collection.Count | Should -Be 2
            $result.Distribution.Count | Should -Be 3
            $report | Should -Match 'Status:[ ]+NoChanges'
            $report | Should -Match 'Execution mode:[ ]+WhatIf'
            $report | Should -Match "Search path:[ ]+$([regex]::Escape($projectsRoot))"
            $report | Should -Match 'Configured worktrees:\s+2/3'
            $report | Should -Not -Match 'Git worktrees inspected|installations found|files unchanged|already up to date|planned; not executed'
            $report | Should -Not -Match '(?m)^(Source updates|Destination updates):'
            $output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String |
                Should -Match '(?s)Git worktrees inspected.*3.*Configuration installations found: 3.*Source files unchanged: 2.*Destination files already up to date: 3'
        }

        It 'distinguishes proposed and executed updates in both directions' {
            $one = Initialize-GlobalProject 'project one'
            $two = Initialize-GlobalProject 'project two'
            Install-GlobalConfiguration $one Example
            Install-GlobalConfiguration $two Example
            Write-Text (Join-Path $one $settingsDestination) 'collected change'
            $before = Get-GlobalState

            foreach ($preview in $true, $false) {
                $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                    -Direction All -WhatIf:$preview -Confirm:$false -PassThru 6>&1
                $result = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
                $report = $output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
                $suffix = if ($preview) { ' \(proposed\)' } else { '' }
                $report | Should -Match "(?m)^Source updates${suffix}:"
                $report | Should -Match "(?m)^Destination updates${suffix}:"
                $report | Should -Match 'Source updates:\s+1'
                $report | Should -Match 'Destination updates:\s+1'
                $report | Should -Not -Match 'Receipt files|Baseline update|files unchanged'
                if ($preview) {
                    $result.Status | Should -BeExactly 'Planned'
                    $result.Executed | Should -BeFalse
                    $report | Should -Not -Match 'completed successfully'
                    Get-GlobalState | Should -BeExactly $before
                }
                else {
                    $result.Status | Should -BeExactly 'Completed'
                    $result.Executed | Should -BeTrue
                    $report | Should -Match 'Status:\s+Completed'
                    $report | Should -Not -Match 'proposed|not executed'
                    Read-Text $settingsSource | Should -BeExactly 'collected change'
                    Read-Text (Join-Path $two $settingsDestination) | Should -BeExactly 'collected change'
                }
            }
        }

        It 'groups actionable files by project and directory for collection and distribution previews' -Tag 'pv-id:globalsync.report-grouped-preview' {
            $package = Join-Path $packageRoot 'Grouped'
            $one = Join-Path $projectsRoot 'project one'
            $two = Join-Path $projectsRoot 'project two'
            $projects = @(foreach ($project in $one, $two) {
                @{ ProjectRoot = $project; Configurations = @(@{ Configuration = 'Grouped'; SchemaVersion = 4 }) }
            })
            $collectionResult = Get-GlobalReportingResultFixture -Direction ToSource -Projects $projects
            $collectionResult.Collection = @(foreach ($name in 'alpha.txt', 'beta.txt', 'local.txt') {
                $proposed = $name -ne 'local.txt'
                @{
                    SourcePath = Join-Path $package $name
                    SourceUpdateProposed = $proposed
                    Outcome = $(if ($proposed) { 'Planned' } else { 'AlreadyCurrent' })
                    Destinations = @(foreach ($project in $one, $two) {
                        $contributed = $proposed -and ($project -eq $one -or $name -eq 'alpha.txt')
                        $destination = "config\$name"
                        @{
                            ProjectRoot = $project; Destination = $destination
                            DestinationPath = Join-Path $project $destination
                            Configurations = @('Grouped'); Contributed = $contributed; Modified = $contributed
                            MatchesSource = !$proposed
                        }
                    })
                    IdenticalContributions = $name -eq 'alpha.txt'
                    ContributingProjects = @(if ($proposed) { $one }; if ($name -eq 'alpha.txt') { $two })
                }
            })
            $collectionResult.Summary.Planned.SourceUpdates = 2
            $collectionPlan = @{
                Result = $collectionResult; SourceWrites = @($collectionResult.Collection | Where-Object SourceUpdateProposed)
                DestinationWrites = @(); ReceiptUpdates = @()
            }
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $collectionPlan } -ParameterFilter {
                $Direction -eq 'ToSource'
            }

            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToSource -WhatIf -PassThru -Verbose 4>&1 6>&1
            $information = @($output | Where-Object { $_ -is [Management.Automation.InformationRecord] })
            $report = $information | Out-String
            $report | Should -Match '(?ms)^Source updates \(proposed\):.*Grouped[\\/]alpha\.txt.*Grouped[\\/]beta\.txt'
            $report | Should -Not -Match '(?m)^Destination updates \(proposed\):|Source files unchanged:|local\.txt'
            $verbose = $output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String
            $verbose | Should -Match 'Source files unchanged:\s+1'
            $verbose | Should -Match ([regex]::Escape((Join-Path $package 'alpha.txt')))
            $verbose | Should -Match ([regex]::Escape((Join-Path $one 'config\alpha.txt')))

            $distributionResult = Get-GlobalReportingResultFixture -Direction ToDestinations -Projects $projects
            $distributionResult.Distribution = @(foreach ($project in $one, $two) {
                foreach ($name in 'alpha.txt', 'beta.txt', 'local.txt') {
                    $destination = "config\$name"
                    $proposed = $name -ne 'local.txt'
                    $outcome = if ($proposed) { 'Planned' } elseif ($project -eq $one) { 'LocallyModified' } else { 'AlreadyCurrent' }
                    @{
                        ProjectRoot = $project; Destination = $destination; DestinationPath = Join-Path $project $destination
                        Configurations = @('Grouped'); UpdateProposed = $proposed; Outcome = $outcome
                        Sources = @(@{ SourcePath = Join-Path $package $name }); Message = ''
                    }
                }
            })
            $distributionResult.Summary.Planned.DestinationUpdates = 4
            $distributionResult.Summary.DestinationsAlreadyCurrent = 1
            $distributionResult.Summary.LocallyModifiedDestinations = 1
            $distributionPlan = @{
                Result = $distributionResult; SourceWrites = @(); ReceiptUpdates = @()
                DestinationWrites = @($distributionResult.Distribution | Where-Object UpdateProposed)
            }
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $distributionPlan } -ParameterFilter {
                $Direction -eq 'ToDestinations'
            }

            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToDestinations -WhatIf -PassThru -Verbose 4>&1 6>&1
            $result = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            $report = @($output | Where-Object { $_ -is [Management.Automation.InformationRecord] }) | Out-String
            $distribution = [regex]::Match($report, '(?ms)^Destination updates \(proposed\):\r?\n(.*?)(?=^Local changes preserved:)')
            $distribution.Success | Should -BeTrue
            $distribution.Value | Should -Match '(?s)project one.*config[\\/]alpha\.txt.*config[\\/]beta\.txt.*project two.*config[\\/]alpha\.txt.*config[\\/]beta\.txt'
            $distribution.Value | Should -Not -Match 'local\.txt'
            $report | Should -Match '(?s)Local changes preserved:.*project one.*config[\\/]local\.txt'
            $report | Should -Match 'Use -Direction ToSource or All to collect these changes'
            $result.Summary.Planned.DestinationUpdates | Should -Be 4
            $verbose = $output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String
            $verbose | Should -Match 'Destination files already up to date:\s+1'
            $verbose | Should -Match 'Locally modified files preserved:\s+1'
            $verbose | Should -Match ([regex]::Escape((Join-Path $package 'alpha.txt')))
            $verbose | Should -Match ([regex]::Escape((Join-Path $two 'config\alpha.txt')))
            $verbose | Should -Match '\[AlreadyCurrent\].*local\.txt'
        }

        It 'does not describe an unchanged collection outcome as matching destinations' -Tag 'pv-id:globalsync.current-collection-report' {
            $project = Join-Path $projectsRoot 'project'
            $current = Get-GlobalReportingResultFixture -Direction ToSource -Status NoChanges -Projects @(
                @{ ProjectRoot = $project; Configurations = @(@{ Configuration = 'Example'; SchemaVersion = 4 }) }
            )
            $current.Collection = @(@{
                Outcome = 'AlreadyCurrent'; SourceUpdateProposed = $false; IdenticalContributions = $false; SourcePath = $settingsSource
                Destinations = @(@{
                    ProjectRoot = $project; Destination = $settingsDestination
                    DestinationPath = Join-Path $project $settingsDestination
                    Configurations = @('Example'); Contributed = $false; Modified = $false; MatchesSource = $false
                })
            })
            $currentPlan = @{ Result = $current; SourceWrites = @(); DestinationWrites = @(); ReceiptUpdates = @() }
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $currentPlan }

            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToSource -WhatIf -PassThru -Verbose 4>&1 6>&1
            $result = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            $result.Collection[0].Outcome | Should -BeExactly 'AlreadyCurrent'
            $result.Collection[0].Destinations[0].MatchesSource | Should -BeFalse
            ($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
                Should -Match 'Source files unchanged:\s+1'
            ($output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String) |
                Should -Not -Match 'Source files unchanged:|(?m)^Source updates:'
        }

        It 'reports proposed file and receipt updates under WhatIf and the executed updates after commit' -Tag 'pv-id:globalsync.preview-receipt-commit' {
            $one = Initialize-GlobalProject 'project one'
            $two = Initialize-GlobalProject 'project two'
            Install-GlobalConfiguration $one Example
            Install-GlobalConfiguration $two Example
            Write-Text $settingsSource 'source change'
            $before = Get-GlobalState

            $preview = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToDestinations -WhatIf -PassThru -Verbose 4>&1 6>&1
            $planned = @($preview | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            $planned.Status | Should -BeExactly 'Planned'
            $planned.Summary.Planned.DestinationUpdates | Should -Be 2
            $planned.Summary.Planned.BaselineUpdates | Should -Be 2
            $planned.Summary.Planned.ReceiptUpdates | Should -Be 2
            $planned.Summary.Executed.DestinationUpdates | Should -Be 0
            $previewReport = $preview | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
            $previewReport | Should -Match 'Execution mode:[ ]+WhatIf'
            $previewReport | Should -Match 'Destination updates:\s+2'
            $previewReport | Should -Not -Match 'Receipt|Status:\s+Completed'
            $verbose = $preview | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String
            $verbose | Should -Match 'Receipt baseline updates:\s+2 proposed, 0 executed'
            $verbose | Should -Match 'Receipt files to update:\s+2 proposed, 0 executed'
            Get-GlobalState | Should -BeExactly $before

            $executed = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToDestinations -Confirm:$false -PassThru 6>&1
            $result = @($executed | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            $result.Status | Should -BeExactly 'Completed'
            $result.Summary.Executed.DestinationUpdates | Should -Be 2
            $result.Summary.Executed.BaselineUpdates | Should -Be 2
            $result.Summary.Executed.ReceiptUpdates | Should -Be 2
            $executedReport = $executed | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
            $executedReport | Should -Match 'Destination updates:\s+2'
            $executedReport | Should -Not -Match 'proposed|Receipt|Baseline'
            foreach ($project in $one, $two) {
                Read-Text (Join-Path $project $settingsDestination) | Should -BeExactly 'source change'
                Get-ReceiptState $project Example $settingsDestination | Should -BeExactly (Get-TextHash 'source change')
            }
        }

        It 'distinguishes preserved locally modified destination files from conflict records' -Tag 'pv-id:globalsync.mixed-local-conflict-report' {
            # Keep all three real planner outcomes in a single installed package.
            $package = Write-GlobalPackage -Name Mixed -Files @(
                @{ source = 'settings.json'; destination = $settingsDestination }
                @{ source = 'policy.md'; destination = $policyDestination }
                @{ source = 'current.txt'; destination = 'current.txt' }
            )
            $mixedPolicySource = Join-Path $package 'policy.md'
            Write-Text (Join-Path $package 'settings.json') 'baseline settings'
            Write-Text $mixedPolicySource 'baseline policy'
            Write-Text (Join-Path $package 'current.txt') 'unchanged'
            $project = Initialize-GlobalProject 'project'
            Install-GlobalConfiguration $project Mixed
            Write-Text (Join-Path $project $settingsDestination) 'local settings'
            Write-Text $mixedPolicySource 'source policy'
            Write-Text (Join-Path $project $policyDestination) 'local policy'
            $before = Get-GlobalState
            $messages = [Collections.Generic.List[object]]::new()
            $captured = $null
            try {
                & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                    -Direction ToDestinations -WhatIf 6>&1 | ForEach-Object { $messages.Add($_) }
            }
            catch { $captured = $_ }
            $result = $captured.TargetObject
            $result.Status | Should -BeExactly 'Blocked'
            $result.Summary.DestinationsAlreadyCurrent | Should -Be 1
            $result.Summary.LocallyModifiedDestinations | Should -Be 1
            $result.Conflicts.Count | Should -Be 1
            $result.Conflicts[0].Kind | Should -BeExactly 'DestinationModified'
            ($result.Distribution | Where-Object Destination -eq $settingsDestination).Outcome | Should -BeExactly 'LocallyModified'
            ($result.Distribution | Where-Object Destination -eq $policyDestination).Outcome | Should -BeExactly 'Conflict'
            ($result.Distribution | Where-Object Destination -eq 'current.txt').Outcome | Should -BeExactly 'AlreadyCurrent'
            $report = $messages | Out-String
            $report | Should -Match '(?s)Local changes preserved:.*settings\.json'
            $report | Should -Match 'Conflicts:\s+1'
            $report | Should -Not -Match 'Use -Direction|files preserved:\s+1'
            $report | Should -Match '\[DestinationModified\]'
            Get-GlobalState | Should -BeExactly $before
        }

        It 'shows actionable changes by default and current file details only on the verbose stream' -Tag 'pv-id:globalsync.preview-verbose-current-files' {
            # The real WhatIf integration test covers planning, provenance, and non-mutation.
            # Here the public command exercises only rendering and verbose stream routing.
            $project = Join-Path $projectsRoot 'project'
            $distribution = @(foreach ($mapping in @(
                @{ Destination = $settingsDestination; Configuration = 'Example'; Source = $settingsSource; Outcome = 'Planned' }
                @{ Destination = $policyDestination; Configuration = 'LLVM'; Source = $policySource; Outcome = 'AlreadyCurrent' }
                @{ Destination = 'llvm.md'; Configuration = 'LLVM'; Source = $llvmSource; Outcome = 'AlreadyCurrent' }
            )) {
                @{
                    ProjectRoot = $project
                    Destination = $mapping.Destination
                    DestinationPath = Join-Path $project $mapping.Destination
                    Configurations = @($mapping.Configuration)
                    UpdateProposed = $mapping.Outcome -eq 'Planned'
                    Outcome = $mapping.Outcome
                    Sources = @(@{ SourcePath = $mapping.Source })
                    Message = ''
                }
            })
            $result = @{
                Direction = 'ToDestinations'; ConfigurationRoot = $packageRoot; Status = 'Planned'; Executed = $false
                Discovery = @{
                    SearchPaths = @($projectsRoot); Complete = $true; Blocked = $false; RepositoriesInspected = 1
                    RepositoriesWithoutInstallations = @(); SkippedPaths = @()
                }
                Projects = @(@{ ProjectRoot = $project; Configurations = @(
                    @{ Configuration = 'Example'; SchemaVersion = 4 }
                    @{ Configuration = 'LLVM'; SchemaVersion = 4 }
                ) })
                CollectionEvaluated = $false; Collection = @(); DistributionEvaluated = $true; Distribution = $distribution
                NotSynchronized = @(); BaselineUpdates = @(); Conflicts = @(); Notes = @(); Failure = $null
                Summary = @{
                    Installations = 2; Conflicts = 0; DestinationsAlreadyCurrent = 2; LocallyModifiedDestinations = 0
                    Planned = @{ SourceUpdates = 0; DestinationUpdates = 1; BaselineUpdates = 0; ReceiptUpdates = 0 }
                    Executed = @{ SourceUpdates = 0; DestinationUpdates = 0; BaselineUpdates = 0; ReceiptUpdates = 0 }
                }
            }
            $reportPlan = @{
                Result = $result
                SourceWrites = @()
                DestinationWrites = @($distribution | Where-Object UpdateProposed)
                ReceiptUpdates = @()
            }
            $before = $result | ConvertTo-Json -Depth 20
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $reportPlan }

            $report = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToDestinations -WhatIf 6>&1 | Out-String
            $report | Should -Match '(?s)Destination updates \(proposed\):.*settings\.json'
            $report | Should -Not -Match '\[AlreadyCurrent\]'
            $report | Should -Match 'Configured worktrees:\s+1/1'
            $report | Should -Match 'Status:[ ]+Planned'
            $report | Should -Match 'Summary \(planned; not executed\)'
            $report | Should -Not -Match 'Destination files already up to date:'
            $verbose = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToDestinations -WhatIf -Verbose 4>&1 6>&1
            ($verbose | Where-Object { $_ -is [Management.Automation.VerboseRecord] } |
                Out-String) | Should -Match '\[AlreadyCurrent\].*policy\.md'
            ($verbose | Out-String) | Should -Match '\[Planned\].*settings\.json'
            ($verbose | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
                Should -Match 'Destination files already up to date:\s+2'
            $preferred = & {
                $previousPreference = $global:VerbosePreference
                try {
                    $global:VerbosePreference = 'Continue'
                    & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                        -Direction ToDestinations -WhatIf 4>&1 6>&1
                }
                finally { $global:VerbosePreference = $previousPreference }
            }
            ($preferred | Where-Object { $_ -is [Management.Automation.VerboseRecord] } |
                Out-String) | Should -Match '\[AlreadyCurrent\].*policy\.md'
            ($result | ConvertTo-Json -Depth 20) | Should -BeExactly $before
            Should -Invoke -ModuleName ConfigurationSync Get-ConfigurationGlobalSyncPlan -Times 3 -Exactly -ParameterFilter {
                $Direction -eq 'ToDestinations' -and $ConfigurationRoot -eq $packageRoot -and
                    @($ProjectSearchPath).Count -eq 1 -and $ProjectSearchPath[0] -eq $projectsRoot
            }
        }

        It 'reports baseline-only updates on the verbose stream' -Tag 'pv-id:globalsync.report-baseline-only' {
            $project = Join-Path $projectsRoot 'project'
            $result = Get-GlobalReportingResultFixture -Direction ToDestinations -Projects @(
                @{ ProjectRoot = $project; Configurations = @(@{ Configuration = 'Example'; SchemaVersion = 4 }) }
            )
            $result.BaselineUpdates = @(@{
                ProjectRoot = $project; Destination = $settingsDestination; Configurations = @('Example')
                PreviousState = 'old baseline'; NewState = 'new baseline'
            })
            $result.Summary.Planned.BaselineUpdates = 1
            $result.Summary.Planned.ReceiptUpdates = 1
            $baselinePlan = @{ Result = $result; SourceWrites = @(); DestinationWrites = @(); ReceiptUpdates = @(@{}) }
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $baselinePlan }

            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction ToDestinations -WhatIf -Verbose 4>&1 6>&1
            ($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
                Should -Match 'Baseline update:.*settings\.json'
            ($output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String) |
                Should -Not -Match 'Baseline update:|settings\.json'
        }

        It 'groups new files and disambiguates project references across search roots' -Tag 'pv-id:globalsync.report-new-files' {
            $otherRoot = Join-Path $caseDirectory 'other projects'
            $one = Join-Path $projectsRoot 'same'
            $two = Join-Path $otherRoot 'same'
            $result = Get-GlobalReportingResultFixture -Direction All -Status NoChanges -Projects @(
                @{ ProjectRoot = $one; Configurations = @(
                    @{ Configuration = 'Example'; SchemaVersion = 4 }
                    @{ Configuration = 'LLVM'; SchemaVersion = 4 }
                ) }
                @{ ProjectRoot = $two; Configurations = @(@{ Configuration = 'Example'; SchemaVersion = 4 }) }
            )
            $result.Discovery.SearchPaths = @($projectsRoot, $otherRoot)
            $result.NotSynchronized = @(foreach ($project in $one, $two) {
                foreach ($name in 'new.md', 'other.md') {
                    @{
                        ProjectRoot = $project; Destination = $name; Configurations = @('Example')
                        Reason = 'NotInstalled'; Message = 'installation does not own it'
                    }
                }
            })
            $noChangePlan = @{ Result = $result; SourceWrites = @(); DestinationWrites = @(); ReceiptUpdates = @() }
            Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $noChangePlan }

            $output = & $globalScript -ProjectSearchPath $projectsRoot, $otherRoot -ConfigurationRoot $packageRoot `
                -Direction All -PassThru -Confirm:$false -Verbose 4>&1 6>&1
            $result = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            $result.Status | Should -BeExactly 'NoChanges'
            $result.Summary.Installations | Should -Be 3
            $result.NotSynchronized.Count | Should -Be 4
            $result.NotSynchronized.Reason | Sort-Object -Unique | Should -BeExactly 'NotInstalled'
            $report = $output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
            $report | Should -Match 'Configured worktrees:\s+2/2'
            foreach ($name in 'new.md', 'other.md') {
                ([regex]::Matches($report, "(?m)─ $([regex]::Escape($name))\r?$")).Count | Should -Be 1
            }
            foreach ($project in $one, $two) {
                ([regex]::Matches($report, [regex]::Escape("$project [Example]"))).Count | Should -Be 2
            }
            ([regex]::Matches($report, 'Run Install-DEConfiguration')).Count | Should -Be 1
            $report | Should -Not -Match 'installation does not own it'
            ($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
                Should -Match 'Not synchronized \[NotInstalled\].*installation does not own it'
        }

        It 'reports zero configured worktrees when the search finds no installations' {
            $null = Initialize-GlobalProject 'empty'
            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -Direction All -PassThru -Confirm:$false 6>&1
            $result = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            $result.Summary.Installations | Should -Be 0
            $result.Discovery.RepositoriesInspected | Should -Be 1
            $report = $output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
            $report | Should -Match 'Configured worktrees:\s+0/1'
            $report | Should -Match 'Status:\s+NoChanges'
            $report | Should -Not -Match '(?m)^(Source updates|Destination updates|Configuration updates required):'
        }

        It 'reports repositories without installations and excluded paths' -Tag 'pv-id:globalsync.discovery-unconfigured-control' {
            $one = Initialize-GlobalProject 'project one'
            $empty = Initialize-GlobalProject 'empty project'
            $excluded = Initialize-GlobalProject 'ignored\project'
            Install-GlobalConfiguration $one Example
            Install-GlobalConfiguration $excluded Example

            $complete = Invoke-GlobalSync
            $complete.Discovery.Complete | Should -BeTrue
            @($complete.Discovery.RepositoriesWithoutInstallations) | Should -Be @($empty)
            $complete.Summary.Projects | Should -Be 2

            $ignored = Join-Path $projectsRoot 'ignored'
            $output = & $globalScript -ProjectSearchPath $projectsRoot -ConfigurationRoot $packageRoot `
                -ExcludePath $ignored -PassThru -Confirm:$false -Verbose 4>&1 6>&1
            $limited = @($output | Where-Object { $_.PSObject.Properties['Discovery'] })[0]
            ($output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String) |
                Should -Match 'Discovery: limited'
            ($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
                Should -Match 'Not traversed \[Excluded\]'
            $limited.Discovery.Complete | Should -BeFalse
            @($limited.Discovery.ExcludedPaths) | Should -Be @($ignored)
            @($limited.Discovery.SkippedPaths | Where-Object Reason -eq 'Excluded').Path | Should -Be @($ignored)
            $limited.Summary.Projects | Should -Be 1
        }

        It 'converts unreadable linked worktree metadata into a discovery conflict' {
            $one = Initialize-GlobalProject 'project one'
            & git -C $one -c user.name=Test -c user.email=test@example.invalid commit --quiet --allow-empty -m init
            $linked = Join-Path $caseDirectory 'outside\linked'
            & git -C $one worktree add --quiet --detach -- $linked
            Install-GlobalConfiguration $linked Example
            $administration = @(Get-ChildItem -LiteralPath (Join-Path $one '.git\worktrees') -Directory)[0].FullName
            $gitdirFile = Join-Path $administration 'gitdir'
            Remove-Item -LiteralPath $gitdirFile -Force
            New-Item -ItemType Directory -Path $gitdirFile | Out-Null

            $blocked = Get-BlockedGlobalSync
            @($blocked.Conflicts | Where-Object Kind -eq 'Discovery').Message -join "`n" |
                Should -Match 'linked worktree metadata'
        }
    }
}
