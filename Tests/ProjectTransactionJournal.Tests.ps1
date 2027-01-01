#Requires -Version 7.7.1

Describe 'Packaged project installation recovery' -Tag 'Windows' -Skip:(-not $IsWindows) {
    BeforeAll {
        $script:fixturePowerShell = $null
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $build = Join-Path $PSScriptRoot '..\Build\Build-ModulePackage.ps1'
        $moduleRoot = & $build -OutputDirectory (Join-Path $TestDrive 'package-output')
        $manifest = Join-Path $moduleRoot 'DeveloperEnvironment.psd1'
        $scenario = Join-Path $PSScriptRoot 'TestHelpers\ProjectJournalScenario.ps1'
        $childPowerShell = Join-Path $PSHOME 'pwsh.exe'
        Import-Module (Join-Path $moduleRoot 'Modules\ConfigurationReceipt.psm1') -Force
        # Reuse the staged module for setup without importing it into Pester's runspace.
        $script:fixturePowerShell = [PowerShell]::Create()
        $null = $script:fixturePowerShell.AddCommand('Import-Module').AddParameters(@{
            Name = $manifest
            ErrorAction = 'Stop'
        }).Invoke()
        if ($script:fixturePowerShell.Streams.Error.Count) { throw $script:fixturePowerShell.Streams.Error[0] }
        $script:fixturePowerShell.Commands.Clear()
        $script:fixturePowerShell.Streams.ClearStreams()

        function Initialize-ProjectJournalInstallation {
            param([string]$Project, [string]$Name = 'Example', [switch]$Force, [switch]$UsePublicInstaller)

            # Arrange a fresh installation before any interruption is injected.
            # Interruption and recovery scenarios still run in separate child processes.
            $previousProfile = $env:USERPROFILE
            $previousLocalAppData = $env:LOCALAPPDATA
            try {
                $env:USERPROFILE = Join-Path $fixture.CaseDirectory 'profile'
                $env:LOCALAPPDATA = Join-Path $fixture.CaseDirectory 'local'
                if ($UsePublicInstaller) {
                    # This is successful fixture arrangement only, not a child exit-code surrogate.
                    $null = $script:fixturePowerShell.AddCommand('DeveloperEnvironment\Install-DEConfiguration').AddParameters(@{
                        ProjectPath = $Project
                        ConfigurationRoot = $packages
                        Configuration = $Name
                        Force = [bool]$Force
                        WhatIf = $false
                        Confirm = $false
                        ErrorAction = 'Stop'
                    }).Invoke()
                    if ($script:fixturePowerShell.Streams.Error.Count) { throw $script:fixturePowerShell.Streams.Error[0] }
                    if ($script:fixturePowerShell.InvocationStateInfo.State -ne [Management.Automation.PSInvocationState]::Completed) {
                        throw 'Packaged public fixture install did not complete.'
                    }
                    return
                }
                $pipeline = $script:fixturePowerShell.AddScript({
                    param($Project, $Packages, $Name, [bool]$Force)

                    & (Get-Module DeveloperEnvironment) {
                        param($Project, $Packages, $Name, [bool]$Force)

                        $plan = New-ConfigurationPlan -ProjectPath $Project -ConfigurationRoot $Packages `
                            -Configuration $Name -Force:$Force -EnableProjectV2
                        if ($plan.Receipt -or $plan.UserScopeDependencies.Count -gt 0) {
                            throw 'Journal fixture setup requires a fresh selected project installation without user dependencies.'
                        }
                        if (-not (Test-ProjectInstallationJournalCapability -Plan $plan)) {
                            throw 'Journal fixture setup requires a repository inside the supported journal boundary.'
                        }
                        $plan | Add-Member -NotePropertyName InstallationId -NotePropertyValue ([guid]::NewGuid().ToString('D'))
                        Invoke-DurableProjectInstallation -Plan $plan
                    } $Project $Packages $Name $Force
                }.ToString(), $true)
                $null = $pipeline.AddArgument($Project).AddArgument($packages).AddArgument($Name).AddArgument([bool]$Force).Invoke()
                if ($script:fixturePowerShell.Streams.Error.Count) { throw $script:fixturePowerShell.Streams.Error[0] }
            }
            finally {
                $env:USERPROFILE = $previousProfile
                $env:LOCALAPPDATA = $previousLocalAppData
                $script:fixturePowerShell.Commands.Clear()
                $script:fixturePowerShell.Streams.ClearStreams()
            }
        }

        function Invoke-ProjectJournalChild {
            param([string]$Project, [string]$Phase, [switch]$Force, [switch]$Preview, [switch]$Decline, [switch]$Legacy,
                [string]$Action = 'Install', [switch]$Fail, [string]$Name = 'Example')

            $arguments = @('-NoProfile','-File',$scenario,'-ModulePath',$manifest,'-Project',$Project,
                '-Packages',$packages,'-ProfileRoot',$fixture.CaseDirectory,'-Action',$Action,'-Configuration',$Name)
            if ($Phase) { $arguments += @('-Phase',$Phase) }
            if ($Force) { $arguments += '-Force' }
            if ($Preview) { $arguments += '-WhatIf' }
            if ($Legacy) { $arguments += '-Legacy' }
            if ($Fail) { $arguments += '-FailInsteadOfInterrupt' }
            if ($Decline) {
                $arguments += '-ConfirmRecovery'
                $output = @('N' | & $childPowerShell @arguments 2>&1)
            }
            else { $output = @(& $childPowerShell @arguments 2>&1) }
            @{ Code = $LASTEXITCODE; Text = $output -join [Environment]::NewLine }
        }

        function Assert-InterruptedProject {
            param($Result, [string]$Phase)
            $Result.Code | Should -Not -Be 0
            $Result.Text | Should -Match "Interrupted $Phase"
        }

        function Get-ProjectJournalEvidence {
            param([string]$Path)
            @(Get-ChildItem -LiteralPath $Path -Recurse -Force -File |
                Where-Object { $_.Extension -eq '.jsonl' -or $_.Name -like '.developer-environment-txn-*' })
        }

        function Install-ManagedUninstallFixture {
            param([switch]$Link)

            $configData.schemaVersion = 2
            $configData.id = 'example.project'
            foreach ($file in $configData.files) { $file.strategy = 'copy' }
            if ($Link) {
                $configData.files += @{ source = 'payload.txt'; destination = 'nested/deep/link.txt'
                    strategy = 'copy'; installMode = 'SymbolicLink' }
            }
            $configData.files += @(
                @{ source = 'payload.txt'; destination = 'guide.md'; strategy = 'merge'
                    format = 'custom'; markers = @{ start = 'OLD BEGIN'; end = 'OLD END' } }
                @{ source = 'payload.txt'; destination = 'nested/deep/created.md'; strategy = 'merge' }
            )
            [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 8))
            $guide = Join-Path $root 'guide.md'
            [IO.File]::WriteAllText($guide, "preserve `u{00E5}`r`nnotes", [Text.UTF8Encoding]::new($true))
            $originalBytes = [IO.File]::ReadAllBytes($guide)
            if ($Link) {
                $installed = Invoke-ProjectJournalChild -Project $root -Force
                $installed.Code | Should -Be 0 -Because $installed.Text
            }
            else { Initialize-ProjectJournalInstallation -Project $root -Force }
            return ,$originalBytes
        }

        function Install-UnrelatedUninstallFixture {
            $legacy = Join-Path $packages 'Legacy'
            $null = [IO.Directory]::CreateDirectory($legacy)
            [IO.File]::WriteAllText((Join-Path $legacy 'source.txt'), 'legacy')
            [IO.File]::WriteAllText((Join-Path $legacy 'configuration.json'), (@{
                schemaVersion = 1; name = 'Legacy'; description = 'Fixture'
                files = @(@{ source = 'source.txt'; destination = 'legacy.txt' })
            } | ConvertTo-Json -Depth 5))
            Initialize-ProjectJournalInstallation -Project $root -Name Legacy
            Get-ConfigurationReceiptCatalog -ProjectRoot $root | Where-Object Configuration -eq Legacy
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $root = $fixture.Repository
        $packages = Join-Path $fixture.CaseDirectory 'packages'
        $package = Join-Path $packages 'Example'
        $null = [IO.Directory]::CreateDirectory($package)
        foreach ($name in @('profile','local')) { $null = [IO.Directory]::CreateDirectory((Join-Path $fixture.CaseDirectory $name)) }
        [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'new')
        $configuration = Join-Path $package 'configuration.json'
        $configData = @{
            schemaVersion = 1; name = 'Example'; description = 'Fixture'
            files = @(@{ source = 'payload.txt'; destination = 'replace.txt' },
                @{ source = 'payload.txt'; destination = 'nested/deep/copy.txt' })
        }
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        $replace = Join-Path $root 'replace.txt'
        [IO.File]::WriteAllText($replace, 'old')
        $script:original = Get-ReceiptObjectIdentity -Path $replace
        $exclude = Get-TestExclude -Repository $root
        $script:originalExclude = [IO.File]::ReadAllText($exclude)
    }

    AfterAll {
        try {
            if ($script:fixturePowerShell) { $script:fixturePowerShell.Dispose() }
        }
        finally { Complete-InstallerTestSuite -Suite $script:suite }
    }

    It 'preserves or restores managed bytes and v4/v5 receipt addresses at <Phase>' -ForEach @(
        @{ Phase = 'DuringCopy'; Committed = $false; Fail = $false }
        @{ Phase = 'AfterCopy'; Committed = $false; Fail = $false }
        @{ Phase = 'AfterLegacyReceiptRemoval'; Committed = $false; Fail = $false }
        @{ Phase = 'DuringReceiptStage'; Committed = $false; Fail = $false }
        @{ Phase = 'AfterReceiptReplace'; Committed = $false; Fail = $false }
        @{ Phase = 'DuringCommitDecision'; Committed = $false; Fail = $false }
        @{ Phase = 'BeforeCommitDecision'; Committed = $false; Fail = $true }
        @{ Phase = 'AfterCommitDecision'; Committed = $true; Fail = $false }
    ) {
        Initialize-ProjectJournalInstallation -Project $root -Force
        $legacy = Get-ConfigurationReceiptCatalog -ProjectRoot $root
        $legacy.SchemaVersion | Should -Be 4
        $managed = Join-Path $root 'guide.md'
        [IO.File]::WriteAllText($managed, "preserve`r`nnotes", [Text.UTF8Encoding]::new($true))
        $before = [Convert]::ToHexString([IO.File]::ReadAllBytes($managed))
        $identity = Get-ReceiptObjectIdentity -Path $managed
        $legacyIdentity = Get-ReceiptObjectIdentity -Path $legacy.Path
        $stablePath = Get-ConfigurationReceiptPath -ProjectRoot $root -PackageId 'example.project' `
            -ConfigurationRootIdentity $legacy.ConfigurationRoot.Identity
        $configData.schemaVersion = 2
        $configData.id = 'example.project'
        foreach ($file in $configData.files) { $file.strategy = 'copy' }
        $configData.files += @{ source = 'payload.txt'; destination = 'guide.md'; strategy = 'merge' }
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 8))

        if ($Phase -eq 'AfterCommitDecision') {
            $preview = Invoke-ProjectJournalChild -Project $root -Preview
            $preview.Code | Should -Be 0 -Because $preview.Text
            $preview.Text | Should -Match 'Update \[Managed section\]'
            $declined = Invoke-ProjectJournalChild -Project $root -Decline
            $declined.Code | Should -Be 0 -Because $declined.Text
            $stablePath | Should -Not -Exist
            [Convert]::ToHexString([IO.File]::ReadAllBytes($managed)) | Should -BeExactly $before
        }

        $result = Invoke-ProjectJournalChild -Project $root -Phase $Phase -Fail:$Fail
        if ($Fail) {
            $result.Code | Should -Not -Be 0
            $result.Text | Should -Match 'Injected failure at BeforeCommitDecision'
        }
        else {
            Assert-InterruptedProject -Result $result -Phase $Phase
            if ($Committed) {
                $published = Read-ConfigurationReceipt -Path $stablePath
                $recovery = Invoke-ProjectJournalChild -Project $root
                $recovery.Code | Should -Be 0 -Because $recovery.Text
                $recovery.Text | Should -Match 'Pending installation recovery: Committed'
                $legacy.Path | Should -Not -Exist
                $published.InstallationId | Should -BeExactly $legacy.InstallationId
                $published.SchemaVersion | Should -Be 5
                Assert-ConfigurationReceiptState -Receipt $published -ProjectRoot $root
                [Convert]::ToHexString([IO.File]::ReadAllBytes($stablePath)) |
                    Should -BeExactly ([Convert]::ToHexString($published.OriginalBytes))
                @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
                return
            }
            # Recover, then stop the new attempt before it can modify the restored state.
            $recovery = Invoke-ProjectJournalChild -Project $root -Phase BeforeStart -Fail
            $recovery.Text | Should -Match 'Pending installation recovery: RolledBack'
            $recovery.Text | Should -Match 'Injected failure at BeforeStart'
        }
        [Convert]::ToHexString([IO.File]::ReadAllBytes($managed)) | Should -BeExactly $before
        (Get-ReceiptObjectIdentity -Path $managed) | Should -BeExactly $identity
        [Convert]::ToHexString([IO.File]::ReadAllBytes($legacy.Path)) |
            Should -BeExactly ([Convert]::ToHexString($legacy.OriginalBytes))
        (Get-ReceiptObjectIdentity -Path $legacy.Path) | Should -BeExactly $legacyIdentity
        $stablePath | Should -Not -Exist
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'previews, declines, and removes only the recorded section and installer-owned files' {
        $null = Install-ManagedUninstallFixture
        $guide = Join-Path $root 'guide.md'
        [IO.File]::AppendAllText($guide, "`n`r`noutside")
        $before = [Convert]::ToHexString([IO.File]::ReadAllBytes($guide))
        $receipt = Get-ConfigurationReceiptCatalog -ProjectRoot $root
        $configData.files[-2].markers = @{ start = 'NEW BEGIN'; end = 'NEW END' }
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 8))
        foreach ($mode in @('Preview', 'Decline')) {
            $options = @{ $mode = $true }
            $result = Invoke-ProjectJournalChild -Project $root -Action Uninstall @options
            $result.Code | Should -Be 0 -Because $result.Text
            $result.Text | Should -Match 'Remove \[Managed section\]: guide.md'
            $result.Text | Should -Match 'Remove file \[Managed section\]: created.md'
            $result.Text | Should -Match 'planned; not executed'
            $result.Text | Should -Not -Match 'Uninstall completed'
            $receipt.Path | Should -Exist
            [Convert]::ToHexString([IO.File]::ReadAllBytes($guide)) | Should -BeExactly $before
        }
        $unsupported = Invoke-ProjectJournalChild -Project $root -Action Uninstall -Legacy
        $unsupported.Code | Should -Not -Be 0
        $unsupported.Text | Should -Match 'not supported on this filesystem layout'
        [Convert]::ToHexString([IO.File]::ReadAllBytes($guide)) | Should -BeExactly $before
        Remove-Item -LiteralPath $configuration
        $result = Invoke-ProjectJournalChild -Project $root -Action Uninstall
        $result.Code | Should -Be 0 -Because $result.Text
        $result.Text | Should -Match 'Files removed:\s+3'
        $result.Text | Should -Match 'Sections removed from retained files:\s+1'
        $result.Text | Should -Match 'Directories removed:\s+2'
        $expected = [Text.UTF8Encoding]::new($true)
        $bytes = [byte[]]($expected.GetPreamble() + $expected.GetBytes("preserve `u{00E5}`r`nnotes`n`r`noutside"))
        [Convert]::ToHexString([IO.File]::ReadAllBytes($guide)) | Should -BeExactly ([Convert]::ToHexString($bytes))
        $receipt.Path | Should -Not -Exist
        (Join-Path $root 'nested') | Should -Not -Exist
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'rejects <Damage> managed-section evidence without relinquishing ownership' -ForEach @(
        @{ Damage = 'modified' }
        @{ Damage = 'missing-file' }
        @{ Damage = 'missing-markers' }
        @{ Damage = 'duplicate' }
        @{ Damage = 'malformed' }
        @{ Damage = 'tracked' }
    ) {
        $null = Install-ManagedUninstallFixture
        $receipt = Get-ConfigurationReceiptCatalog -ProjectRoot $root
        $guide = Join-Path $root 'guide.md'
        $text = [IO.File]::ReadAllText($guide)
        switch ($Damage) {
            'modified' { $text = $text.Replace('new', 'edited') }
            'missing-file' { Remove-Item -LiteralPath $guide }
            'missing-markers' { $text = 'outside only' }
            'duplicate' { $text += "`nOLD BEGIN`nnew`nOLD END" }
            'malformed' { $text = $text.Replace('OLD END', 'BROKEN') }
            'tracked' {
                & git -C $root add -f -- guide.md
                $LASTEXITCODE | Should -Be 0
            }
        }
        if ($Damage -ne 'missing-file') { [IO.File]::WriteAllText($guide, $text, [Text.UTF8Encoding]::new($true)) }
        $result = Invoke-ProjectJournalChild -Project $root -Action Uninstall
        $result.Code | Should -Not -Be 0
        $result.Text | Should -Match 'Managed section conflict|installed object is missing|tracked by Git'
        if ($Damage -eq 'missing-file') { $guide | Should -Not -Exist }
        else { [IO.File]::ReadAllText($guide) | Should -BeExactly $text }
        [Convert]::ToHexString([IO.File]::ReadAllBytes($receipt.Path)) |
            Should -BeExactly ([Convert]::ToHexString($receipt.OriginalBytes))
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'new'
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'recovers mixed payload and receipt state after uninstall interruption at <Phase>' -ForEach @(
        @{ Phase = 'DuringReceiptReplacement'; Committed = $false; Fail = $false }
        @{ Phase = 'BeforeCommitDecision'; Committed = $false; Fail = $true }
        @{ Phase = 'AfterCommitDecision'; Committed = $true; Fail = $false }
        @{ Phase = 'DuringDirectoryCleanup'; Committed = $true; Fail = $false }
    ) {
        $unrelated = if ($Committed) { Install-UnrelatedUninstallFixture }
        $original = Install-ManagedUninstallFixture
        $receipt = Get-ConfigurationReceiptCatalog -ProjectRoot $root | Where-Object Configuration -eq Example
        $receiptIdentity = Get-ReceiptObjectIdentity -Path $receipt.Path
        $guide = Join-Path $root 'guide.md'
        $identity = Get-ReceiptObjectIdentity -Path $guide
        $installed = [Convert]::ToHexString([IO.File]::ReadAllBytes($guide))
        $result = Invoke-ProjectJournalChild -Project $root -Action Uninstall -Phase $Phase -Fail:$Fail
        if ($Fail) {
            $result.Code | Should -Not -Be 0
            $result.Text | Should -Match 'Injected failure at BeforeCommitDecision'
        }
        else {
            Assert-InterruptedProject -Result $result -Phase $Phase
            if ($Phase -eq 'DuringDirectoryCleanup') {
                $evidence = @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash)
                $evidence.Count | Should -BeGreaterThan 0
                [IO.File]::AppendAllText($guide, 'post-commit external edit')
                $refused = Invoke-ProjectJournalChild -Project $root -Action Uninstall
                $refused.Code | Should -Not -Be 0
                $refused.Text | Should -Match 'Committed state does not match'
                [IO.File]::ReadAllText($guide) | Should -Match 'post-commit external edit'
                @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash) | Should -Be $evidence
                [IO.File]::WriteAllBytes($guide, $original)
            }
            $recovery = if ($Committed) {
                Invoke-ProjectJournalChild -Project $root -Action Uninstall
            }
            else {
                Invoke-ProjectJournalChild -Project $root -Action Uninstall -Phase BeforeStart -Fail
            }
            $outcome = if ($Committed) { 'Committed' } else { 'RolledBack' }
            $recovery.Text | Should -Match "Pending project recovery: $outcome"
        }
        if ($Committed) {
            $recovery.Code | Should -Be 0 -Because $recovery.Text
            $recovery.Text | Should -Match 'nothing to uninstall'
            $receipt.Path | Should -Not -Exist
            (Join-Path $root 'nested') | Should -Not -Exist
            [Convert]::ToHexString([IO.File]::ReadAllBytes($guide)) | Should -BeExactly ([Convert]::ToHexString($original))
            [Convert]::ToHexString([IO.File]::ReadAllBytes($unrelated.Path)) |
                Should -BeExactly ([Convert]::ToHexString($unrelated.OriginalBytes))
            Assert-ConfigurationReceiptState -Receipt $unrelated -ProjectRoot $root
            $missing = Invoke-ProjectJournalChild -Project $root -Action Uninstall
            $missing.Code | Should -Not -Be 0
            $missing.Text | Should -Match 'Expected one receipt.*found 0'
        }
        else {
            [Convert]::ToHexString([IO.File]::ReadAllBytes($guide)) | Should -BeExactly $installed
            (Get-ReceiptObjectIdentity -Path $guide) | Should -BeExactly $identity
            (Get-ReceiptObjectIdentity -Path $receipt.Path) | Should -BeExactly $receiptIdentity
            Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt -Path $receipt.Path) -ProjectRoot $root
        }
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'removes <Selection> from a mixed v4/v5 catalog without touching unselected installations' -ForEach @(
        @{ Selection = 'Legacy' }
        @{ Selection = 'Example' }
        @{ Selection = '*' }
    ) {
        $null = Install-UnrelatedUninstallFixture
        $null = Install-ManagedUninstallFixture
        $before = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root)
        $result = Invoke-ProjectJournalChild -Project $root -Action Uninstall -Name $Selection
        $result.Code | Should -Be 0 -Because $result.Text
        foreach ($receipt in $before) {
            if ($Selection -eq '*' -or $receipt.Configuration -eq $Selection) { $receipt.Path | Should -Not -Exist }
            else {
                [Convert]::ToHexString([IO.File]::ReadAllBytes($receipt.Path)) |
                    Should -BeExactly ([Convert]::ToHexString($receipt.OriginalBytes))
                Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root
            }
        }
    }

    It 'removes a link in the same transaction as a copy and managed section' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $null = Install-ManagedUninstallFixture -Link
        $link = Join-Path $root 'nested/deep/link.txt'
        (Get-Item -LiteralPath $link).LinkType | Should -Be 'SymbolicLink'
        $result = Invoke-ProjectJournalChild -Project $root -Action Uninstall
        $result.Code | Should -Be 0 -Because $result.Text
        $link | Should -Not -Exist
        [IO.File]::ReadAllText((Join-Path $package 'payload.txt')) | Should -BeExactly 'new'
        $result.Text | Should -Match 'Files removed:\s+4'
    }

    It 'preserves a dependency destination and exclusion still owned by a v4 receipt' -Tag 'pv-id:journal.uninstall-preserves-v4-owner' {
        $provider = Join-Path $packages 'Provider'
        $null = [IO.Directory]::CreateDirectory($provider)
        [IO.File]::WriteAllText((Join-Path $provider 'source.txt'), 'shared')
        [IO.File]::WriteAllText((Join-Path $provider 'configuration.json'),
            '{"schemaVersion":1,"name":"Provider","description":"Fixture","files":[{"source":"source.txt","destination":"shared.txt"}]}')
        Initialize-ProjectJournalInstallation -Project $root -Name Provider
        $configData.dependencies = @(@{ package = 'Provider' })
        $null = Install-ManagedUninstallFixture
        $shared = Join-Path $root 'shared.txt'
        $identity = Get-ReceiptObjectIdentity -Path $shared
        $result = Invoke-ProjectJournalChild -Project $root -Action Uninstall
        $result.Code | Should -Be 0 -Because $result.Text
        $result.Text | Should -Match 'Shared destinations retained:\s+1'
        (Get-ReceiptObjectIdentity -Path $shared) | Should -BeExactly $identity
        $providerReceipt = Get-ConfigurationReceiptCatalog -ProjectRoot $root
        $providerReceipt.Configuration | Should -BeExactly 'Provider'
        [IO.File]::ReadAllText($exclude) | Should -Match '/shared\.txt'
    }

    It 'rejects hard-linked destinations before bootstrapping transaction metadata' {
        $alias = Join-Path $root 'alias.txt'
        $null = New-Item -ItemType HardLink -Path $alias -Target $replace -ErrorAction Stop
        $configData.files[1].destination = 'alias.txt'
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))

        $result = Invoke-ProjectJournalChild -Project $root -Force
        $result.Code | Should -Not -Be 0
        $result.Text | Should -Match 'Multiple journal paths identify the same original object'
        (Join-Path $root '.git\developer-environment') | Should -Not -Exist
        (Get-ReceiptObjectIdentity -Path $alias) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $script:originalExclude
    }

    It 'rejects duplicate journal paths before bootstrapping transaction metadata' {
        $receiptModule = Get-Module ConfigurationReceipt | Select-Object -First 1
        {
            & $receiptModule {
                param($Project, $JournalScript)
                . $JournalScript
                $operation = @{ Area = 'Project'; Kind = 'File'; RelativePath = 'unused.txt'
                    Original = $null; Bytes = [byte[]]@(1); Target = $null }
                Invoke-ProjectConfigurationJournal -Root $Project -Operations @($operation, $operation)
            } $root (Join-Path $moduleRoot 'Scripts\ConfigurationTransactionJournal.ps1')
        } | Should -Throw '*Overlapping project transaction path*'
        (Join-Path $root '.git\developer-environment') | Should -Not -Exist
        (Join-Path $root 'unused.txt') | Should -Not -Exist
    }

    It 'preserves an incomplete initial project journal instead of authorizing recovery' {
        $phase = 'DuringJournalCreation'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase -Force) -Phase $phase
        $evidence = @(Get-ProjectJournalEvidence -Path $root)
        $evidence.Count | Should -Be 1
        [Array]::LastIndexOf([IO.File]::ReadAllBytes($evidence[0].FullName), [byte]10) | Should -Be -1
        $hashBefore = (Get-FileHash -LiteralPath $evidence[0].FullName).Hash
        $stateBefore = Get-Snapshot -Repository $root

        $retry = Invoke-ProjectJournalChild -Project $root -Force
        $retry.Code | Should -Not -Be 0
        # ConciseView can color the diagnostic and wrap it onto a new gutter line.
        $diagnostic = $retry.Text -replace '\x1b\[[0-9;]*m', '' -replace '\r?\n[ \t]*\|[ \t]*', ' '
        $diagnostic | Should -Match 'Incomplete journal bootstrap'
        (Get-FileHash -LiteralPath $evidence[0].FullName).Hash | Should -BeExactly $hashBefore
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 1
        Get-Snapshot -Repository $root | Should -BeExactly $stateBefore
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
    }

    It 'rolls back a packaged install killed at <Phase> in a fresh process' -ForEach @(
        @{ Phase = 'AfterDirectory' }
        @{ Phase = 'DuringCopy' }
        @{ Phase = 'AfterBackup' }
        @{ Phase = 'AfterCopy' }
        @{ Phase = 'DuringExclude' }
        @{ Phase = 'BeforeReceiptMaterialization' }
        @{ Phase = 'AfterReceiptReplace' }
        @{ Phase = 'DuringCommitDecision' }
    ) {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $Phase -Force) -Phase $Phase
        if ($Phase -eq 'AfterBackup') {
            $replace | Should -Not -Exist
            $backup = Get-ChildItem -LiteralPath $root -Filter '.developer-environment-txn-*.backup'
            (Get-ReceiptObjectIdentity -Path $backup.FullName) | Should -BeExactly $script:original
        }
        if ($Phase -eq 'DuringCopy') {
            $stages = @(Get-ProjectJournalEvidence -Path $root | Where-Object Extension -eq '.stage')
            $stages.Count | Should -Be 1
            $stages[0].Length | Should -Be 0
        }
        $preview = Invoke-ProjectJournalChild -Project $root -Preview
        $preview.Code | Should -Be 0 -Because $preview.Text
        $preview.Text | Should -Match 'Pending recovery'
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -BeGreaterThan 0

        # No Force: after rollback the old unmanaged file conflicts, so the
        # subsequent install does not republish anything.
        $recovery = Invoke-ProjectJournalChild -Project $root
        $recovery.Text | Should -Match 'Pending installation recovery: RolledBack'
        $recovery.Code | Should -Not -Be 0
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $script:originalExclude
        (Join-Path $root 'nested') | Should -Not -Exist
        (Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example) | Should -Not -Exist
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'refuses rollback without partial changes when a published directory contains an unrelated file' {
        $phase = 'AfterReceiptReplace'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase -Force) -Phase $phase
        $extra = Join-Path $root 'nested\deep\unrelated.txt'
        [IO.File]::WriteAllText($extra, 'keep this file')
        $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
        $paths = @($replace, $exclude, $receiptPath) + @(Get-ProjectJournalEvidence -Path $root).FullName
        $before = @(foreach ($path in $paths) {
            "$(Get-ReceiptObjectIdentity -Path $path) $((Get-FileHash -LiteralPath $path).Hash)"
        })
        $stateBefore = Get-Snapshot -Repository $root

        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Not -Be 0
        $retry.Text | Should -Match 'unexpected entry'
        $retry.Text | Should -Match 'unrelated\.txt'
        Get-Snapshot -Repository $root | Should -BeExactly $stateBefore
        $after = @(foreach ($path in $paths) {
            "$(Get-ReceiptObjectIdentity -Path $path) $((Get-FileHash -LiteralPath $path).Hash)"
        })
        $after | Should -Be $before
    }

    It 'resumes rollback interrupted after removing the published receipt' {
        $phase = 'AfterReceiptReplace'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase -Force) -Phase $phase
        $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
        $receiptPath | Should -Exist
        $nestedCopy = Join-Path $root 'nested\deep\copy.txt'

        $rollbackPhase = 'DuringRollback'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $rollbackPhase) -Phase $rollbackPhase
        $receiptPath | Should -Not -Exist
        $nestedCopy | Should -Exist
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -BeGreaterThan 0

        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
        $retry.Code | Should -Not -Be 0 -Because 'the restored unmanaged file still requires Force'
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $script:originalExclude
        (Join-Path $root 'nested') | Should -Not -Exist
        $receiptPath | Should -Not -Exist
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'keeps committed receipts and finishes cleanup on retry' {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterCommitDecision -Force) -Phase AfterCommitDecision
        $path = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
        $identity = Get-ReceiptObjectIdentity -Path $replace
        $receiptBytes = [IO.File]::ReadAllText($path)
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: Committed'
        [IO.File]::ReadAllText($path) | Should -BeExactly $receiptBytes
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $identity
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt -Path $path) -ProjectRoot $root
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
        $repeat = Invoke-ProjectJournalChild -Project $root
        $repeat.Code | Should -Be 0 -Because $repeat.Text
        [IO.File]::ReadAllText($path) | Should -BeExactly $receiptBytes
    }

    foreach ($linkedPhase in 'DuringReceiptReplacement', 'AfterReceiptReplace') {
        It 'protects unchanged exclude claims and restores the original file and receipt after <Phase>' -Tag "pv-id:journal.linked-claims-$($linkedPhase.ToLowerInvariant())" -ForEach @{ Phase = $linkedPhase } {
            $linked = Join-Path $fixture.CaseDirectory 'linked'
            & git -C $root worktree add --quiet --orphan -b sibling $linked
            if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
            Initialize-ProjectJournalInstallation -Project $root -Force -UsePublicInstaller
            $path = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
            $receiptIdentity = Get-ReceiptObjectIdentity -Path $path
            $fileIdentity = Get-ReceiptObjectIdentity -Path $replace
            $receiptBytes = [IO.File]::ReadAllText($path)
            $excludeBytes = [IO.File]::ReadAllText($exclude)
            (Read-ConfigurationReceipt -Path $path).ExcludePatterns.Count | Should -BeGreaterThan 0

            [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'updated')
            Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $Phase) -Phase $Phase
            if ($Phase -eq 'DuringReceiptReplacement') { $path | Should -Not -Exist }
            (Invoke-ProjectJournalChild -Project $linked -Preview).Text | Should -Match 'Pending recovery'
            [IO.File]::ReadAllText($exclude) | Should -BeExactly $excludeBytes
            [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'new')
            $retry = Invoke-ProjectJournalChild -Project $root
            $retry.Code | Should -Be 0 -Because $retry.Text
            $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
            [IO.File]::ReadAllText($path) | Should -BeExactly $receiptBytes
            (Get-ReceiptObjectIdentity -Path $path) | Should -BeExactly $receiptIdentity
            (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $fileIdentity
            Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt -Path $path) -ProjectRoot $root
        }
    }

    It 'finishes committed payload and receipt backup cleanup interrupted before deletion' -Tag 'pv-id:journal.committed-backup-cleanup' {
        Initialize-ProjectJournalInstallation -Project $root -Force
        [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'updated')

        $phase = 'BeforeBackupCleanup'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase) -Phase $phase
        $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
        $identity = Get-ReceiptObjectIdentity -Path $receiptPath
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'updated'
        @(Get-ChildItem -LiteralPath $root -Filter '.developer-environment-txn-*.backup' -Force).Count | Should -Be 1
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $receiptPath) -Filter '.developer-environment-txn-*.backup' -Force).Count |
            Should -Be 1
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: Committed'
        (Get-ReceiptObjectIdentity -Path $receiptPath) | Should -BeExactly $identity
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'leaves a pending transaction untouched when confirmation is declined' {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterCopy -Force) -Phase AfterCopy
        $before = @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash)
        $declined = Invoke-ProjectJournalChild -Project $root -Decline
        $declined.Code | Should -Be 0 -Because $declined.Text
        $declined.Text | Should -Match 'Pending recovery'
        @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash) | Should -Be $before
    }

    It 'blocks overlapping synchronization and previews or declines uninstall recovery without changing evidence' {
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterCopy -Force) -Phase AfterCopy
        $before = @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash)
        $sync = Invoke-ProjectJournalChild -Project $root -Action Sync
        $sync.Code | Should -Not -Be 0
        $sync.Text | Should -Match 'Pending installation recovery'
        (Invoke-ProjectJournalChild -Project $root -Action Uninstall -Preview).Text | Should -Match 'no uninstall plan was made'
        (Invoke-ProjectJournalChild -Project $root -Action Uninstall -Decline).Text | Should -Match 'no uninstall plan was made'
        @(Get-ProjectJournalEvidence -Path $root | Get-FileHash | ForEach-Object Hash) | Should -Be $before
    }

    It 'reports whole-transaction legacy fallback when capability is unavailable' {
        $installed = Invoke-ProjectJournalChild -Project $root -Legacy -Force
        $installed.Code | Should -Be 0 -Because $installed.Text
        $installed.Text | Should -Not -Match 'Automatic interruption recovery is unavailable'
        (Join-Path $root '.git\developer-environment\transactions') | Should -Not -Exist
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
        Assert-ConfigurationReceiptState -Receipt (Read-ConfigurationReceipt -Path (Get-ConfigurationReceiptPath $root Example)) -ProjectRoot $root
    }

    It 'reports a compact project-only plan when installation confirmation is declined' {
        $declined = Invoke-ProjectJournalChild -Project $root -Force -Decline
        $declined.Code | Should -Be 0 -Because $declined.Text
        $declined.Text | Should -Match 'Files \(proposed\)'
        $declined.Text | Should -Match 'Summary \(planned; not executed\)'
        $declined.Text | Should -Not -Match '(?m)[\u251c\u2514]\u2500 Project$|completed successfully'
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        (Join-Path $root 'nested') | Should -Not -Exist
        (Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example) | Should -Not -Exist
    }

    It 'does not fall back when the pending <Evidence> is corrupt' -ForEach @(
        @{ Evidence = 'marker'; Subdirectory = 'pending-exclude' }
        @{ Evidence = 'journal'; Subdirectory = 'transactions' }
    ) {
        $phase = 'AfterPendingRecordPublication'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Force -Phase $phase) -Phase $phase
        $directory = Join-Path $root ".git\developer-environment\$Subdirectory"
        $damaged = Get-ChildItem -LiteralPath $directory -File
        [IO.File]::AppendAllText($damaged.FullName, 'corrupt' + [Environment]::NewLine)
        $before = (Get-FileHash -LiteralPath $damaged.FullName).Hash
        foreach ($legacyPath in @($false, $true)) {
            $attempt = Invoke-ProjectJournalChild -Project $root -Force -Legacy:$legacyPath
            $attempt.Code | Should -Not -Be 0
            $attempt.Text | Should -Match 'Cannot validate pending transaction'
            $attempt.Text | Should -Not -Match 'Automatic interruption recovery is unavailable'
        }
        (Get-FileHash -LiteralPath $damaged.FullName).Hash | Should -BeExactly $before
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
    }

    It 'preserves a checksummed pending record that points to a different journal identity' {
        $phase = 'AfterPendingRecordPublication'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Force -Phase $phase) -Phase $phase
        $pending = Join-Path $root '.git\developer-environment\pending-exclude'
        $marker = Get-ChildItem -LiteralPath $pending -File
        $receiptModule = Get-Module ConfigurationReceipt | Select-Object -First 1
        & $receiptModule {
            param($Path, $JournalScript)
            . $JournalScript
            $record = @(Read-JournalRecord -Path $Path)[0]
            $record.OwnerIdentity = 'f' * 40
            [IO.File]::WriteAllText($Path, '')
            Add-JournalRecord -Path $Path -Identity $record.JournalIdentity -Record $record
        } $marker.FullName (Join-Path $moduleRoot 'Scripts\ConfigurationTransactionJournal.ps1')
        $before = (Get-FileHash -LiteralPath $marker.FullName).Hash
        $attempt = Invoke-ProjectJournalChild -Project $root -Force
        $attempt.Code | Should -Not -Be 0
        ($attempt.Text -replace '\r?\n\s*\|\s*', ' ') | Should -Match 'does not match its authoritative worktree journal'
        (Get-FileHash -LiteralPath $marker.FullName).Hash | Should -BeExactly $before
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
    }

    It 'recovers an interrupted file symbolic link without following the link' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $configData.files[0].installMode = 'SymbolicLink'
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Force -Phase AfterLink) -Phase AfterLink
        (Get-Item -LiteralPath $replace).LinkType | Should -Be 'SymbolicLink'
        $recovery = Invoke-ProjectJournalChild -Project $root
        $recovery.Text | Should -Match 'Pending installation recovery: RolledBack'
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'
        [IO.File]::ReadAllText((Join-Path $package 'payload.txt')) | Should -BeExactly 'new'
    }

    It 'restores the original symbolic-link object and receipt after an interrupted dependency release' {
        if (-not $script:suite.LinkAvailable) { Set-ItResult -Skipped -Because $script:suite.LinkUnavailableReason; return }
        $provider = Join-Path $packages 'Provider'
        $null = [IO.Directory]::CreateDirectory($provider)
        $source = Join-Path $provider 'link-target.txt'
        [IO.File]::WriteAllText($source, 'provider content')
        $providerManifest = @{
            schemaVersion = 1; name = 'Provider'; description = 'Fixture dependency'
            files = @(@{ source = 'link-target.txt'; destination = 'nested/deep/dependency.txt'; installMode = 'SymbolicLink' })
        }
        [IO.File]::WriteAllText((Join-Path $provider 'configuration.json'), ($providerManifest | ConvertTo-Json -Depth 4))
        $configData.dependencies = @(@{ package = 'Provider'; files = @('link-target.txt') })
        $manifestWithDependency = $configData | ConvertTo-Json -Depth 5
        [IO.File]::WriteAllText($configuration, $manifestWithDependency)

        $installed = Invoke-ProjectJournalChild -Project $root -Force
        $installed.Code | Should -Be 0 -Because $installed.Text
        $linkPath = Join-Path $root 'nested\deep\dependency.txt'
        $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $root -Configuration Example
        $receipt = Read-ConfigurationReceipt -Path $receiptPath
        $linkEntry = $receipt.Files | Where-Object Type -eq 'SymbolicLink'
        $linkEntry.Identity | Should -BeExactly (Get-ReceiptObjectIdentity -Path $linkPath)
        $linkEntry.State | Should -BeExactly (Get-Item -LiteralPath $linkPath).Target
        $receiptHash = (Get-FileHash -LiteralPath $receiptPath).Hash
        $receiptIdentity = Get-ReceiptObjectIdentity -Path $receiptPath

        $configData.Remove('dependencies')
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        $phase = 'AfterReceiptReplace'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase) -Phase $phase
        $linkPath | Should -Not -Exist
        [IO.File]::WriteAllText($configuration, $manifestWithDependency)

        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
        $restored = Get-Item -LiteralPath $linkPath
        $restored.LinkType | Should -Be 'SymbolicLink'
        $restored.Target | Should -BeExactly $linkEntry.State
        (Get-ReceiptObjectIdentity -Path $linkPath) | Should -BeExactly $linkEntry.Identity
        (Get-ReceiptObjectIdentity -Path $receiptPath) | Should -BeExactly $receiptIdentity
        (Get-FileHash -LiteralPath $receiptPath).Hash | Should -BeExactly $receiptHash
        [IO.File]::ReadAllText($source) | Should -BeExactly 'provider content'
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'publishes shared pending evidence for a receipt-only claim release' -Tag 'pv-id:journal.linked-receipt-only' {
        $linked = Join-Path $fixture.CaseDirectory 'linked'
        & git -C $root worktree add --quiet --orphan -b owner $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        foreach ($project in @($root,$linked)) {
            Initialize-ProjectJournalInstallation -Project $project -Force -UsePublicInstaller
        }
        $sharedExclude = [IO.File]::ReadAllText($exclude)
        foreach ($entry in $configData.files) { $entry.excludeFromGit = $false }
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        $phase = 'AfterPendingRecordPublication'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase) -Phase $phase
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $sharedExclude
        (Invoke-ProjectJournalChild -Project $linked -Preview).Text | Should -Match 'Pending recovery'
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $sharedExclude
        (Read-ConfigurationReceipt -Path (Get-ConfigurationReceiptPath $root Example)).ExcludePatterns.Count | Should -Be 0
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'recovers from a sibling before planning and leaves later shared changes alone' -Tag 'pv-id:journal.sibling-recovery-preserves-exclude' {
        $linked = Join-Path $fixture.CaseDirectory 'linked'
        & git -C $root worktree add --quiet --orphan -b owner $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $linked -Phase DuringExclude) -Phase DuringExclude
        $sibling = Invoke-ProjectJournalChild -Project $root -Force
        $sibling.Code | Should -Be 0 -Because $sibling.Text
        $sibling.Text | Should -Match 'Pending installation recovery: RolledBack'
        (Join-Path $linked 'replace.txt') | Should -Not -Exist

        [IO.File]::WriteAllText((Join-Path $package 'payload.txt'), 'updated')
        $configData.files[1].excludeFromGit = $false
        [IO.File]::WriteAllText($configuration, ($configData | ConvertTo-Json -Depth 4))
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase AfterPendingRecordRemoval) -Phase AfterPendingRecordRemoval
        [IO.File]::AppendAllText($exclude, '/later-legitimate.txt' + [Environment]::NewLine)
        $later = [IO.File]::ReadAllText($exclude)
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Code | Should -Be 0 -Because $retry.Text
        $retry.Text | Should -Match 'Pending installation recovery: Committed'
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $later
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'does not restore exclude bytes when interrupted before acquiring shared ownership' {
        $phase = 'AfterJournalPreparation'
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $root -Phase $phase -Force) -Phase $phase
        [IO.File]::AppendAllText($exclude, '/later-legitimate.txt' + [Environment]::NewLine)
        $later = [IO.File]::ReadAllText($exclude)
        $retry = Invoke-ProjectJournalChild -Project $root
        $retry.Text | Should -Match 'Pending installation recovery: RolledBack'
        $retry.Code | Should -Not -Be 0
        [IO.File]::ReadAllText($exclude) | Should -BeExactly $later
        @(Get-ProjectJournalEvidence -Path $root).Count | Should -Be 0
    }

    It 'preserves shared evidence when the authoritative linked worktree is removed' {
        $linked = Join-Path $fixture.CaseDirectory 'linked'
        & git -C $root worktree add --quiet --orphan -b owner $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed' }
        Assert-InterruptedProject -Result (Invoke-ProjectJournalChild -Project $linked -Phase AfterExclude) -Phase AfterExclude
        # All published files are ignored, with no tracked changes in the fixture.
        & git -C $root worktree remove $linked
        if ($LASTEXITCODE -ne 0) { throw 'git worktree remove failed' }
        $pending = Join-Path $root '.git\developer-environment\pending-exclude'
        @(Get-ChildItem -LiteralPath $pending -File).Count | Should -Be 1
        $attempt = Invoke-ProjectJournalChild -Project $root -Force
        $attempt.Code | Should -Not -Be 0
        $attempt.Text | Should -Match 'Cannot validate pending transaction'
        @(Get-ChildItem -LiteralPath $pending -File).Count | Should -Be 1
        (Get-ReceiptObjectIdentity -Path $replace) | Should -BeExactly $script:original
        [IO.File]::ReadAllText($replace) | Should -BeExactly 'old'

        $unrelatedRepository = Join-Path $fixture.CaseDirectory 'unrelated'
        & git init --quiet -- $unrelatedRepository
        if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
        $unrelatedInstall = Invoke-ProjectJournalChild -Project $unrelatedRepository
        $unrelatedInstall.Code | Should -Be 0 -Because $unrelatedInstall.Text
        (Join-Path $unrelatedRepository 'replace.txt') | Should -Exist
        @(Get-ChildItem -LiteralPath $pending -File).Count | Should -Be 1
    }
}
