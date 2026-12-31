#Requires -Version 7.7.1

Describe 'Global configuration synchronization reporting' {
    BeforeAll {
        $script:syncModule = Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1') -PassThru -Force
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force

        function Invoke-GlobalSyncReportFixture {
            param($Result)

            & $script:syncModule {
                param($Value)
                $VerbosePreference = 'Continue'
                Write-ConfigurationGlobalSyncReport -Result $Value -WhatIfMode
            } $Result 4>&1 6>&1
        }
    }

    BeforeEach {
        $projectsRoot = Join-Path $TestDrive 'projects'
        $otherSearchRoot = Join-Path $TestDrive 'other projects'
        $script:reportFixtureResult = [pscustomobject]@{
            Direction = 'ToSource'
            ConfigurationRoot = Join-Path $TestDrive 'packages'
            Status = 'NoChanges'
            Executed = $false
            Discovery = @{
                SearchPaths = @($projectsRoot, $otherSearchRoot)
                Complete = $true
                Blocked = $false
                RepositoriesInspected = 1
                RepositoriesWithoutInstallations = @()
                SkippedPaths = @()
            }
            Projects = @([pscustomobject]@{
                ProjectRoot = Join-Path $projectsRoot 'project'
                Configurations = @(@{ Configuration = 'Example'; SchemaVersion = 4 })
            })
            CollectionEvaluated = $true
            Collection = @()
            DistributionEvaluated = $false
            Distribution = @()
            NotSynchronized = @()
            BaselineUpdates = @()
            Conflicts = @()
            Notes = @()
            Failure = $null
            Summary = @{
                Installations = 1
                Conflicts = 0
                DestinationsAlreadyCurrent = 0
                LocallyModifiedDestinations = 0
                Planned = @{ SourceUpdates = 0; DestinationUpdates = 0; BaselineUpdates = 0; ReceiptUpdates = 0 }
                Executed = @{ SourceUpdates = 0; DestinationUpdates = 0; BaselineUpdates = 0; ReceiptUpdates = 0 }
            }
        }
    }

    It 'formats report sections as aligned trees with final-entry markers' {
        $report = & $script:syncModule {
            param($Value)
            Write-ConfigurationGlobalSyncReport -Result $Value -WhatIfMode
        } $reportFixtureResult 6>&1 | Out-String
        $lines = @($report -split '\r?\n' | Where-Object { $_ })

        $discoveryIndex = [Array]::FindIndex($lines, [Predicate[string]]{ param($line) $line -like 'Discovery:*' })
        $summaryIndex = [Array]::IndexOf($lines, 'Summary:')
        $discoveryRows = @($lines[($discoveryIndex + 1)..($summaryIndex - 1)])
        $discoveryRows.Count | Should -Be 3
        $discoveryRows[0] | Should -Match '^  ├─ Search path:'
        $discoveryRows[1] | Should -Match '^  ├─ Search path:'
        $discoveryRows[2] | Should -BeExactly '  └─ Configured worktrees: 1/1'
        @($discoveryRows | ForEach-Object {
            $match = [regex]::Match($_, ':\s*\S')
            $match.Index + $match.Length - 1
        } | Sort-Object -Unique) | Should -HaveCount 1
        $lines[$discoveryIndex - 1] | Should -Match '^  └─ Execution mode:'
        $lines[($summaryIndex + 1)..($summaryIndex + 3)] | Should -Be @(
            '  ├─ Source updates:      0'
            '  ├─ Destination updates: 0'
            '  └─ Conflicts:           0'
        )
    }

    It 'distinguishes same-named projects and identifies their full paths in verbose output' {
        $one = Join-Path $projectsRoot 'group one/same'
        $two = Join-Path $projectsRoot 'group two/same'
        $reportFixtureResult.Direction = 'ToDestinations'
        $reportFixtureResult.Status = 'Planned'
        $reportFixtureResult.CollectionEvaluated = $false
        $reportFixtureResult.DistributionEvaluated = $true
        $reportFixtureResult.Discovery.RepositoriesInspected = 2
        $reportFixtureResult.Summary.Installations = 2
        $reportFixtureResult.Summary.Planned.DestinationUpdates = 2
        $reportFixtureResult.Projects = @(foreach ($project in $one, $two) {
            @{ ProjectRoot = $project; Configurations = @(@{ Configuration = 'Example'; SchemaVersion = 4 }) }
        })
        $reportFixtureResult.Distribution = @(foreach ($project in $one, $two) {
            @{
                ProjectRoot = $project
                Destination = 'config/settings.json'
                DestinationPath = Join-Path $project 'config/settings.json'
                Configurations = @('Example')
                UpdateProposed = $true
                Outcome = 'Planned'
                Sources = @(@{ SourcePath = Join-Path $reportFixtureResult.ConfigurationRoot 'Example/settings.json' })
                Message = ''
            }
        })

        $output = Invoke-GlobalSyncReportFixture -Result $reportFixtureResult
        $report = $output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
        $report | Should -Match 'group one[\\/]same'
        $report | Should -Match 'group two[\\/]same'
        $verbose = $output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String
        $verbose | Should -Match ([regex]::Escape($one))
        $verbose | Should -Match ([regex]::Escape($two))
    }

    It 'keeps unchanged collection destinations verbose while retaining contributors by default' {
        $one = $reportFixtureResult.Projects[0].ProjectRoot
        $two = Join-Path $projectsRoot 'other project'
        $reportFixtureResult.Status = 'Planned'
        $reportFixtureResult.Discovery.RepositoriesInspected = 2
        $reportFixtureResult.Summary.Installations = 2
        $reportFixtureResult.Summary.Planned.SourceUpdates = 1
        $reportFixtureResult.Projects += @{ ProjectRoot = $two; Configurations = @(@{ Configuration = 'Example'; SchemaVersion = 4 }) }
        $reportFixtureResult.Collection = @(@{
            Outcome = 'Planned'
            SourcePath = Join-Path $reportFixtureResult.ConfigurationRoot 'Example/settings.json'
            SourceUpdateProposed = $true
            ContributingProjects = @($one)
            IdenticalContributions = $false
            Destinations = @(foreach ($project in $one, $two) {
                @{
                    ProjectRoot = $project
                    Destination = 'config/settings.json'
                    DestinationPath = Join-Path $project 'config/settings.json'
                    Configurations = @('Example')
                    Contributed = $project -eq $one
                    Modified = $project -eq $one
                    MatchesSource = $false
                }
            })
        })

        $output = Invoke-GlobalSyncReportFixture -Result $reportFixtureResult
        $report = $output | Where-Object { $_ -is [Management.Automation.InformationRecord] } | Out-String
        $report | Should -Match 'Example[\\/]settings\.json'
        $report | Should -Not -Match 'Unchanged: project'
        ($output | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | Out-String) |
            Should -Match 'Unchanged: project'
    }

    It 'keeps global reporting, results, and preferences unchanged when colouring <Direction>' -ForEach @(
        @{ Direction = 'ToSource'; Colour = 'Cyan' }
        @{ Direction = 'ToDestinations'; Colour = 'Green' }
        @{ Direction = 'All'; Colour = 'Magenta' }
    ) {
        $expectedDirection = $Direction
        $expectedConfigurationRoot = $reportFixtureResult.ConfigurationRoot
        $reportFixtureResult.Direction = $Direction
        $reportFixtureResult.CollectionEvaluated = $Direction -ne 'ToDestinations'
        $reportFixtureResult.DistributionEvaluated = $Direction -ne 'ToSource'
        $project = $reportFixtureResult.Projects[0].ProjectRoot
        $source = Join-Path $expectedConfigurationRoot 'Example/settings.json'
        $reference = @{
            ProjectRoot = $project
            Destination = 'config/settings.json'
            DestinationPath = Join-Path $project 'config/settings.json'
            Configurations = @('Example')
            Outcome = 'AlreadyCurrent'
            Contributed = $false
            Modified = $false
            MatchesSource = $true
            UpdateProposed = $false
            Sources = @(@{ SourcePath = $source })
            Message = ''
        }
        if ($reportFixtureResult.CollectionEvaluated) {
            $reportFixtureResult.Collection = @(@{
                Outcome = 'AlreadyCurrent'
                SourcePath = $source
                SourceUpdateProposed = $false
                Destinations = @($reference)
                IdenticalContributions = $false
            })
        }
        if ($reportFixtureResult.DistributionEvaluated) {
            $reportFixtureResult.Distribution = @($reference)
            $reportFixtureResult.Summary.DestinationsAlreadyCurrent = 1
        }
        $reportPlan = @{ Result = $reportFixtureResult; SourceWrites = @(); DestinationWrites = @(); ReceiptUpdates = @() }
        Mock Get-ConfigurationGlobalSyncPlan -ModuleName ConfigurationSync { $reportPlan }
        $before = $reportPlan.Result | ConvertTo-Json -Depth 30
        $rendering = $PSStyle.OutputRendering
        try {
            & $script:syncModule {
                $script:Host = [pscustomobject]@{ UI = [pscustomobject]@{ SupportsVirtualTerminal = $true } }
            }
            $PSStyle.OutputRendering = 'PlainText'
            $plain = @(& 'DeveloperEnvironment\Sync-DEConfiguration' -ProjectSearchPath $projectsRoot -ConfigurationRoot $expectedConfigurationRoot `
                -Direction $Direction -WhatIf -Confirm:$false -PassThru -Verbose -Debug `
                -InformationAction Ignore *>&1)
            $plainResult = @($plain | Where-Object { $_.PSObject.Properties['Discovery'] })
            $plainResult | Should -HaveCount 1
            ($plainResult[0] | ConvertTo-Json -Depth 30) | Should -BeExactly $before
            $PSStyle.OutputRendering = 'ANSI'
            $coloured = @(& 'DeveloperEnvironment\Sync-DEConfiguration' -ProjectSearchPath $projectsRoot -ConfigurationRoot $expectedConfigurationRoot `
                -Direction $Direction -WhatIf -Confirm:$false -PassThru -Verbose -Debug `
                -InformationAction SilentlyContinue *>&1)
            $plainRecords = @($plain | Where-Object { $_ -is [Management.Automation.InformationRecord] })
            $records = @($coloured | Where-Object { $_ -is [Management.Automation.InformationRecord] })
            @($records | ForEach-Object { [regex]::Replace($_.MessageData, '\x1b\[[0-9;]*m', '') }) |
                Should -BeExactly @($plainRecords | ForEach-Object { $_.MessageData })
            $records[0].MessageData | Should -BeExactly (
                "Global configuration synchronization: $($PSStyle.Foreground.$Colour)$Direction`e[39m")
            @($records | Select-Object -Skip 1 | Where-Object { $_.MessageData.Contains([char]27) }) |
                Should -HaveCount 0
            foreach ($type in [Management.Automation.VerboseRecord], [Management.Automation.DebugRecord]) {
                @($coloured | Where-Object { $_ -is $type } | ForEach-Object { $_.ToString() }) |
                    Should -BeExactly @($plain | Where-Object { $_ -is $type } | ForEach-Object { $_.ToString() })
            }
            $colouredResult = @($coloured | Where-Object { $_.PSObject.Properties['Discovery'] })
            $colouredResult | Should -HaveCount 1
            ($colouredResult[0] | ConvertTo-Json -Depth 30) | Should -BeExactly $before
            & 'DeveloperEnvironment\Sync-DEConfiguration' -ProjectSearchPath $projectsRoot -ConfigurationRoot $expectedConfigurationRoot `
                -Direction $Direction -WhatIf -Confirm:$false -InformationAction Stop 6>$null |
                Should -BeNullOrEmpty
        }
        finally {
            $PSStyle.OutputRendering = $rendering
            & $script:syncModule { Remove-Variable Host -Scope Script }
        }
        ($reportPlan.Result | ConvertTo-Json -Depth 30) | Should -BeExactly $before
        Should -Invoke -ModuleName ConfigurationSync Get-ConfigurationGlobalSyncPlan -Times 3 -Exactly -ParameterFilter {
            $Direction -eq $expectedDirection -and $ConfigurationRoot -eq $expectedConfigurationRoot -and
                @($ProjectSearchPath).Count -eq 1 -and $ProjectSearchPath[0] -eq $projectsRoot
        }
    }
}
