#Requires -Version 7.1

Describe 'Manifest-declared configuration dependencies' {
    BeforeAll {
        Get-Module DeveloperEnvironment | Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive

        function Write-DependencyPackage {
            param(
                [string]$Directory,
                [string]$Name,
                [object[]]$Files,
                [object[]]$Dependencies = @()
            )

            New-Item -ItemType Directory -Path $Directory -Force | Out-Null
            $manifest = @{
                schemaVersion = 1
                name = $Name
                description = $Name
                files = $Files
            }
            if ($Dependencies.Count -gt 0) { $manifest.dependencies = $Dependencies }
            [IO.File]::WriteAllText(
                (Join-Path $Directory 'configuration.json'),
                ($manifest | ConvertTo-Json -Depth 8)
            )
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $script:caseDirectory = $fixture.CaseDirectory
        $script:repo = $fixture.Repository
        $script:packageRoot = Join-Path $caseDirectory 'configuration packages'
        $script:openSource = Join-Path $packageRoot 'OpenSource'
        $script:consumer = Join-Path $packageRoot 'LLVM'
        New-Item -ItemType Directory -Path $openSource, $consumer -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $openSource 'policy.md'), 'shared policy')
        [IO.File]::WriteAllText((Join-Path $consumer 'llvm.md'), 'llvm settings')
        Write-DependencyPackage $openSource OpenSource @(
            @{ source = 'policy.md'; destination = '.github/instructions/policy.md' }
        )
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
        )
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $caseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'installs the resolved dependency files from their provider and records provenance' {
        $before = Get-Snapshot $repo
        $plan = New-ConfigurationPlan $repo $packageRoot LLVM
        @($plan.Entries.RelativePath) | Should -Contain (Join-Path '.github' 'instructions\policy.md')
        @($plan.Entries.SourcePath) | Should -Contain (Join-Path $openSource 'policy.md')
        Get-Snapshot $repo | Should -BeExactly $before

        Invoke-ConfigurationPlan $plan -Confirm:$false
        [IO.File]::ReadAllText((Join-Path $repo 'llvm.md')) | Should -BeExactly 'llvm settings'
        [IO.File]::ReadAllText((Join-Path $repo '.github\instructions\policy.md')) |
            Should -BeExactly 'shared policy'
        $receipt = Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo LLVM) LLVM
        $receipt.SchemaVersion | Should -Be 4
        $dependencyEntry = @($receipt.Files | Where-Object Destination -eq '.github\instructions\policy.md')[0]
        $dependencyEntry.Provenance[0].ProviderPackage | Should -BeExactly 'OpenSource'
        $dependencyEntry.Provenance[0].SourceRelativePath | Should -BeExactly 'policy.md'
        @($dependencyEntry.Provenance[0].DependencyChains[0]) |
            Should -Be @('LLVM', 'OpenSource')
        [IO.File]::ReadAllText((Join-Path $openSource 'policy.md')) | Should -BeExactly 'shared policy'
        [IO.File]::ReadAllText((Join-Path $consumer 'llvm.md')) | Should -BeExactly 'llvm settings'
    }

    It 'shares identical destinations and preserves them until the final receipt is uninstalled' {
        $clang = Join-Path $packageRoot 'Clang'
        New-Item -ItemType Directory -Path $clang -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $clang 'clang.md'), 'clang settings')
        Write-DependencyPackage $clang Clang @(
            @{ source = 'clang.md'; destination = 'clang.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
        )
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Clang) -Confirm:$false

        $catalog = @(Get-ConfigurationReceiptCatalog $repo)
        @($catalog | ForEach-Object { $_.Files | Where-Object Destination -eq '.github\instructions\policy.md' }).Count |
            Should -Be 3
        $sharedPath = Join-Path $repo '.github\instructions\policy.md'
        Test-Path -LiteralPath $sharedPath | Should -BeTrue

        Invoke-ConfigurationUninstall -ProjectPath $repo -Configuration LLVM -Confirm:$false
        Test-Path -LiteralPath $sharedPath | Should -BeTrue
        Test-Path -LiteralPath (Get-ConfigurationReceiptPath $repo OpenSource) | Should -BeTrue

        Invoke-ConfigurationUninstall -ProjectPath $repo -Configuration OpenSource -Confirm:$false
        Test-Path -LiteralPath $sharedPath | Should -BeTrue
        Invoke-ConfigurationUninstall -ProjectPath $repo -Configuration Clang -Confirm:$false
        Test-Path -LiteralPath $sharedPath | Should -BeFalse
    }

    It 'refuses to uninstall a modified shared file' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        $sharedPath = Join-Path $repo '.github\instructions\policy.md'
        [IO.File]::WriteAllText($sharedPath, 'modified by user')
        $before = Get-Snapshot $repo

        { Invoke-ConfigurationUninstall -ProjectPath $repo -Configuration LLVM -Confirm:$false } |
            Should -Throw '*has changed*'
        Get-Snapshot $repo | Should -BeExactly $before
        (Get-ConfigurationReceiptCatalog $repo).Count | Should -Be 2
    }

    It 'upgrades a verifiable version 2 dependency receipt before sharing it' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo OpenSource
        $legacy = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable
        $legacy.schemaVersion = 2
        $legacy.Remove('configurationRoot')
        $legacy.updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        foreach ($file in $legacy.files) { $file.Remove('provenance') }
        [IO.File]::WriteAllText($receiptPath, ($legacy | ConvertTo-Json -Depth 10))

        $plan = New-ConfigurationPlan $repo $packageRoot LLVM
        $plan.SharedReceiptUpdates.Count | Should -Be 1
        Invoke-ConfigurationPlan $plan -Confirm:$false

        (Read-ConfigurationReceipt $receiptPath OpenSource).SchemaVersion | Should -Be 3
        @(Get-ConfigurationReceiptCatalog $repo | ForEach-Object {
            $_.Files | Where-Object Destination -eq '.github\instructions\policy.md'
        }).Count | Should -Be 2
    }

    It 'rejects different package content targeting a dependency-owned destination' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        [IO.File]::WriteAllText((Join-Path $consumer 'llvm.md'), 'conflicting content')
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = '.github/instructions/policy.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
        )
        $before = Get-Snapshot $repo
        { New-ConfigurationPlan $repo $packageRoot LLVM } | Should -Throw '*destination conflict*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'updates every shared receipt when a provider source changes' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        [IO.File]::WriteAllText((Join-Path $openSource 'policy.md'), 'updated policy')

        $plan = New-ConfigurationPlan $repo $packageRoot OpenSource
        $plan.SharedReceiptUpdates.Count | Should -Be 1
        Invoke-ConfigurationPlan $plan -Confirm:$false

        [IO.File]::ReadAllText((Join-Path $repo '.github\instructions\policy.md')) |
            Should -BeExactly 'updated policy'
        $catalog = @(Get-ConfigurationReceiptCatalog $repo)
        $sharedEntries = @($catalog | ForEach-Object {
            $_.Files | Where-Object Destination -eq '.github\instructions\policy.md'
        })
        $sharedEntries.Count | Should -Be 2
        @($sharedEntries.State | Select-Object -Unique).Count | Should -Be 1
        @($sharedEntries.Identity | Select-Object -Unique).Count | Should -Be 1
    }

    It 'rolls back a file and every receipt if a later shared receipt update fails' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        $openSourceReceipt = Get-ConfigurationReceiptPath $repo OpenSource
        $llvmReceipt = Get-ConfigurationReceiptPath $repo LLVM
        $openSourceReceiptBefore = [IO.File]::ReadAllBytes($openSourceReceipt)
        $llvmReceiptBefore = [IO.File]::ReadAllBytes($llvmReceipt)
        [IO.File]::WriteAllText((Join-Path $openSource 'policy.md'), 'failed update')
        $before = Get-Snapshot $repo

        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            if ($Phase -eq 'BeforeReceiptReplace' -and $Path -eq $llvmReceipt) {
                throw 'injected shared receipt update failure'
            }
        }
        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false } |
            Should -Throw '*injected shared receipt update failure*'

        Get-Snapshot $repo | Should -BeExactly $before
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($openSourceReceipt)) |
            Should -BeExactly ([Convert]::ToBase64String($openSourceReceiptBefore))
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($llvmReceipt)) |
            Should -BeExactly ([Convert]::ToBase64String($llvmReceiptBefore))
        { Get-ConfigurationReceiptCatalog $repo } | Should -Not -Throw
    }

    It 'synchronizes dependency files against the provider and updates shared receipts' {
        $compiler = Join-Path $packageRoot 'Compiler'
        New-Item -ItemType Directory -Path $compiler -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $compiler 'compiler.md'), 'compiler settings')
        Write-DependencyPackage $compiler Compiler @(
            @{ source = 'compiler.md'; destination = 'compiler.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
        )
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'Compiler' }
        )
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        [IO.File]::WriteAllText((Join-Path $openSource 'policy.md'), 'sync from provider')

        $syncPlan = Get-ConfigurationSyncPlan $repo $packageRoot LLVM
        $dependencySync = @($syncPlan.Entries | Where-Object RelativePath -eq '.github\instructions\policy.md')[0]
        $dependencySync.Action | Should -BeExactly 'ToProject'
        $dependencySync.ProviderPackage | Should -BeExactly 'OpenSource'
        $dependencySync.SourcePath | Should -BeExactly (Join-Path $openSource 'policy.md')
        (Invoke-ConfigurationSync $repo $packageRoot LLVM -Confirm:$false) | Out-Null

        [IO.File]::ReadAllText((Join-Path $repo '.github\instructions\policy.md')) |
            Should -BeExactly 'sync from provider'
        $receipts = @(Get-ConfigurationReceiptCatalog $repo)
        @($receipts | ForEach-Object {
            $_.Files | Where-Object Destination -eq '.github\instructions\policy.md'
        } | Select-Object -ExpandProperty State -Unique).Count | Should -Be 1
    }

    It 'keeps a legacy version 2 receipt at version 2 when synchronizing a dependency source' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        $receiptPath = Get-ConfigurationReceiptPath $repo LLVM
        $legacy = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable
        $legacy.schemaVersion = 2
        $legacy.Remove('configurationRoot')
        $legacy.updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        foreach ($file in $legacy.files) { $file.Remove('provenance') }
        [IO.File]::WriteAllText($receiptPath, ($legacy | ConvertTo-Json -Depth 10))
        [IO.File]::WriteAllText((Join-Path $openSource 'policy.md'), 'updated provider source')

        $syncPlan = Get-ConfigurationSyncPlan $repo $packageRoot LLVM
        @($syncPlan.Entries | Where-Object RelativePath -eq '.github\instructions\policy.md')[0].Action |
            Should -BeExactly 'ToProject'
        (Invoke-ConfigurationSync $repo $packageRoot LLVM -Confirm:$false) | Out-Null

        (Read-ConfigurationReceipt $receiptPath LLVM).SchemaVersion | Should -Be 2
        $savedReceipt = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json -AsHashtable
        $savedReceipt.files | ForEach-Object { $_.ContainsKey('provenance') | Should -BeFalse }
        [IO.File]::ReadAllText((Join-Path $repo '.github\instructions\policy.md')) |
            Should -BeExactly 'updated provider source'
    }

    It 'releases an unshared dependency claim and removes its file on consumer reinstall' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        $sharedPath = Join-Path $repo '.github\instructions\policy.md'
        $consumerReceipt = Get-ConfigurationReceiptPath $repo LLVM
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @() }
        )

        $plan = New-ConfigurationPlan $repo $packageRoot LLVM
        $plan.DependencyReleases.Count | Should -Be 1
        $plan.DependencyReleases[0].RemoveDestination | Should -BeTrue
        Invoke-ConfigurationPlan $plan -Confirm:$false

        Test-Path -LiteralPath $sharedPath | Should -BeFalse
        @((Read-ConfigurationReceipt $consumerReceipt LLVM).Files.Destination) |
            Should -Not -Contain '.github\instructions\policy.md'
    }

    It 'releases a consumer claim but preserves the dependency file required by another consumer' {
        $clang = Join-Path $packageRoot 'Clang'
        New-Item -ItemType Directory -Path $clang -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $clang 'clang.md'), 'clang settings')
        Write-DependencyPackage $clang Clang @(
            @{ source = 'clang.md'; destination = 'clang.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
        )
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot Clang) -Confirm:$false
        $sharedPath = Join-Path $repo '.github\instructions\policy.md'
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @() }
        )

        $plan = New-ConfigurationPlan $repo $packageRoot LLVM
        $plan.DependencyReleases[0].RemoveDestination | Should -BeFalse
        @($plan.DependencyReleases[0].RemainingClaims.Configuration) | Should -Contain 'Clang'
        Invoke-ConfigurationPlan $plan -Confirm:$false

        Test-Path -LiteralPath $sharedPath | Should -BeTrue
        $catalog = @(Get-ConfigurationReceiptCatalog $repo)
        @($catalog | ForEach-Object {
            $_.Files | Where-Object Destination -eq '.github\instructions\policy.md'
        }).Count | Should -Be 1
    }

    It 'releases a consumer claim but preserves the dependency file independently installed by its provider' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        $sharedPath = Join-Path $repo '.github\instructions\policy.md'
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @() }
        )

        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        Test-Path -LiteralPath $sharedPath | Should -BeTrue
        @((Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo OpenSource) OpenSource).Files.Destination) |
            Should -Contain '.github\instructions\policy.md'
        @((Read-ConfigurationReceipt (Get-ConfigurationReceiptPath $repo LLVM) LLVM).Files.Destination) |
            Should -Not -Contain '.github\instructions\policy.md'
    }

    It 'restores the dependency destination and old claim when receipt writing fails during release' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        $sharedPath = Join-Path $repo '.github\instructions\policy.md'
        $receiptPath = Get-ConfigurationReceiptPath $repo LLVM
        $receiptBefore = [IO.File]::ReadAllBytes($receiptPath)
        $fileBefore = [IO.File]::ReadAllBytes($sharedPath)
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @() }
        )
        $plan = New-ConfigurationPlan $repo $packageRoot LLVM

        Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint {
            if ($Phase -eq 'BeforeReceiptReplace' -and $Path -eq $receiptPath) {
                throw 'injected dependency release receipt failure'
            }
        }
        { Invoke-ConfigurationPlan $plan -Confirm:$false } |
            Should -Throw '*injected dependency release receipt failure*'

        [Convert]::ToBase64String([IO.File]::ReadAllBytes($sharedPath)) |
            Should -BeExactly ([Convert]::ToBase64String($fileBefore))
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBefore))
        { Get-ConfigurationReceiptCatalog $repo } | Should -Not -Throw
    }

    It 'refuses to release a modified dependency destination' {
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -Confirm:$false
        $sharedPath = Join-Path $repo '.github\instructions\policy.md'
        [IO.File]::WriteAllText($sharedPath, 'user modification')
        $receiptPath = Get-ConfigurationReceiptPath $repo LLVM
        $receiptBefore = [IO.File]::ReadAllBytes($receiptPath)
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @() }
        )

        { New-ConfigurationPlan $repo $packageRoot LLVM } | Should -Throw '*installed file has changed*'
        Test-Path -LiteralPath $sharedPath | Should -BeTrue
        [IO.File]::ReadAllText($sharedPath) | Should -BeExactly 'user modification'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) |
            Should -BeExactly ([Convert]::ToBase64String($receiptBefore))
    }

    It 'detects case-insensitive ancestor conflicts in either dependency path order before WhatIf execution' -ForEach @(
        @{ ProviderDestination = 'A/child.txt'; ConsumerDestination = 'a' }
        @{ ProviderDestination = 'a'; ConsumerDestination = 'A/child.txt' }
    ) {
        Write-DependencyPackage $openSource OpenSource @(
            @{ source = 'policy.md'; destination = $ProviderDestination }
        )
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = $ConsumerDestination }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
        )
        $before = Get-Snapshot $repo

        { Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) -WhatIf -Confirm:$false } |
            Should -Throw '*Dependency destination conflict*'
        { Get-ConfigurationSyncPlan $repo $packageRoot LLVM } |
            Should -Throw '*Dependency destination conflict*'
        Get-Snapshot $repo | Should -BeExactly $before
    }

    It 'names the providers when different contents target the same dependency destination' {
        $otherProvider = Join-Path $packageRoot 'OtherProvider'
        New-Item -ItemType Directory -Path $otherProvider -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $otherProvider 'policy.md'), 'different policy')
        Write-DependencyPackage $otherProvider OtherProvider @(
            @{ source = 'policy.md'; destination = '.github/instructions/policy.md' }
        )
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
            @{ package = 'OtherProvider'; files = @('policy.md') }
        )

        { New-ConfigurationPlan $repo $packageRoot LLVM } |
            Should -Throw '*OpenSource*OtherProvider*source contents differ*'
    }

    It 'names the providers when deployment methods conflict at one destination' {
        $otherProvider = Join-Path $packageRoot 'OtherProvider'
        New-Item -ItemType Directory -Path $otherProvider -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $otherProvider 'policy.md'), 'shared policy')
        Write-DependencyPackage $otherProvider OtherProvider @(
            @{ source = 'policy.md'; destination = '.github/instructions/policy.md'; installMode = 'SymbolicLink' }
        )
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OpenSource'; files = @('policy.md') }
            @{ package = 'OtherProvider'; files = @('policy.md') }
        )

        { New-ConfigurationPlan $repo $packageRoot LLVM } |
            Should -Throw '*OpenSource*OtherProvider*deployment methods differ*'
    }

    It 'identifies the existing receipt owner when provider content conflicts' {
        $otherProvider = Join-Path $packageRoot 'OtherProvider'
        New-Item -ItemType Directory -Path $otherProvider -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $otherProvider 'policy.md'), 'different policy')
        Write-DependencyPackage $otherProvider OtherProvider @(
            @{ source = 'policy.md'; destination = '.github/instructions/policy.md' }
        )
        Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot OpenSource) -Confirm:$false
        Write-DependencyPackage $consumer LLVM @(
            @{ source = 'llvm.md'; destination = 'llvm.md' }
        ) @(
            @{ package = 'OtherProvider'; files = @('policy.md') }
        )

        { New-ConfigurationPlan $repo $packageRoot LLVM } |
            Should -Throw "*configuration 'OpenSource'*provider 'OpenSource'*different content*OtherProvider*"
    }

    It 'keeps WhatIf read-only for a combined dependency plan' {
        $before = Get-Snapshot $repo
        $output = Invoke-ConfigurationPlan (New-ConfigurationPlan $repo $packageRoot LLVM) `
            -WhatIf -Confirm:$false *>&1 | Out-String
        $output | Should -Match 'Install \[Copy\].*policy\.md'
        Get-Snapshot $repo | Should -BeExactly $before
        @(Get-ConfigurationReceiptCatalog $repo).Count | Should -Be 0
    }
}
