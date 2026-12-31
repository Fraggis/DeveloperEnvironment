#Requires -Version 7.7.1

Describe 'Global configuration synchronization reporting' {
    BeforeAll {
        $script:syncModule = Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1') -PassThru -Force
    }

    It 'formats report sections as aligned trees with final-entry markers' {
        $projectsRoot = Join-Path $TestDrive 'projects'
        $otherSearchRoot = Join-Path $TestDrive 'other projects'
        $result = [pscustomobject]@{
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
                Planned = @{ BaselineUpdates = 0; ReceiptUpdates = 0 }
                Executed = @{ SourceUpdates = 0; DestinationUpdates = 0; BaselineUpdates = 0; ReceiptUpdates = 0 }
            }
        }

        $report = & $script:syncModule {
            param($Value)
            Write-ConfigurationGlobalSyncReport -Result $Value -WhatIfMode
        } $result 6>&1 | Out-String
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
}
