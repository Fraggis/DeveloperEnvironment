#Requires -Version 7.7.1

Describe 'Managed repository publication' -Tag 'Windows' -Skip:(-not $IsWindows) {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers/InstallerTestHelpers.ps1')
        $suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $moduleRoot = & (Join-Path $PSScriptRoot '../Build/Build-ModulePackage.ps1') -OutputDirectory (Join-Path $TestDrive 'package-output')
        $modulePath = Join-Path $moduleRoot 'DeveloperEnvironment.psd1'
        Import-Module $modulePath -Force
        Import-Module (Join-Path $moduleRoot 'Modules/ConfigurationReceipt.psm1')
        $originalLocalAppData = $env:LOCALAPPDATA

        function Invoke-FixtureGit {
            & git --no-optional-locks -C $root @args
            if ($LASTEXITCODE -ne 0) { throw "Git failed: $args" }
        }

        function Save-FixtureManifest {
            [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), ($data | ConvertTo-Json -Depth 8))
        }

        function Initialize-MixedPublicationOwners {
            param([int]$ManifestVersion)

            $provider = Join-Path $packages 'SharedProvider'
            $other = Join-Path $packages 'Other'
            $null = [IO.Directory]::CreateDirectory($provider)
            $null = [IO.Directory]::CreateDirectory($other)
            $sharedSource = Join-Path $provider 'source.txt'
            [IO.File]::WriteAllText($sharedSource, 'shared baseline')
            [IO.File]::WriteAllText((Join-Path $other 'source.txt'), 'other personal file')
            [IO.File]::WriteAllText((Join-Path $provider 'manifest.json'), (@{
                name = 'SharedProvider'; description = 'Common personal fixture'
                files = @(@{ source = 'source.txt'; destination = 'shared.txt' })
            } | ConvertTo-Json -Depth 8))
            [IO.File]::WriteAllText((Join-Path $other 'manifest.json'), (@{
                name = 'Other'; description = 'Personal configuration fixture'
                files = @(@{ source = 'source.txt'; destination = 'other.txt' })
                dependencies = @(@{ package = 'SharedProvider' })
            } | ConvertTo-Json -Depth 8))
            $data.dependencies = @(@{ package = 'SharedProvider' })
            if ($ManifestVersion -eq 2) {
                $data.schemaVersion = 2
                $data.id = 'example.publication'
                $data.files[0].strategy = 'copy'
            }
            Save-FixtureManifest
            Install-DEConfiguration @install -Publish policy.txt
            Install-DEConfiguration @install -Configuration Other
            return $sharedSource
        }

        function Invoke-PublicationChild {
            param([string]$Phase, [switch]$Fail, [ValidateSet('Y','N')][string]$Response,
                [switch]$Preview, [switch]$Unsupported,
                [string]$Action = 'Install')

            $scenario = Join-Path $PSScriptRoot 'TestHelpers/ProjectJournalScenario.ps1'
            $arguments = @('-NoProfile', '-File', $scenario, '-ModulePath', $modulePath, '-Project', $root,
                '-Packages', $packages, '-ProfileRoot', $fixture.CaseDirectory, '-Publish', 'policy.txt', '-Action', $Action)
            if ($Phase) { $arguments += @('-Phase', $Phase) }
            if ($Fail) { $arguments += '-FailInsteadOfInterrupt' }
            if ($Preview) { $arguments += '-WhatIf' }
            if ($Unsupported) { $arguments += '-Legacy' }
            if ($Response) { $arguments += '-ConfirmRecovery' }
            $pwsh = Join-Path $PSHOME 'pwsh.exe'
            $output = if ($Response) { $Response | & $pwsh @arguments 2>&1 } else { & $pwsh @arguments 2>&1 }
            @{ Code = $LASTEXITCODE; Text = $output -join [Environment]::NewLine }
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $root = $fixture.Repository
        $packages = Join-Path $fixture.CaseDirectory 'packages'
        $package = Join-Path $packages 'Example'
        $null = [IO.Directory]::CreateDirectory($package)
        foreach ($name in @('profile', 'local')) {
            $null = [IO.Directory]::CreateDirectory((Join-Path $fixture.CaseDirectory $name))
        }
        $env:LOCALAPPDATA = Join-Path $fixture.CaseDirectory 'local'
        $source = Join-Path $package 'source.txt'
        $destination = Join-Path $root 'policy.txt'
        [IO.File]::WriteAllText($source, 'initial')
        $data = @{
            name = 'Example'; description = 'Publication fixture'
            files = @(@{ source = 'source.txt'; destination = 'policy.txt'; publishable = $true })
        }
        Save-FixtureManifest
        Invoke-FixtureGit config user.name Fixture
        Invoke-FixtureGit config user.email fixture@example.invalid
        Invoke-FixtureGit config commit.gpgsign false
        Invoke-FixtureGit config core.autocrlf false
        Invoke-FixtureGit commit --allow-empty -qm initial
        $install = @{ ProjectPath = $root; ConfigurationRoot = $packages; Configuration = 'Example'; Confirm = $false }
        $sync = @{ ProjectPath = $root; Configuration = 'Example'; Confirm = $false }
        $exclude = Get-TestExclude $root
    }

    AfterAll {
        $env:LOCALAPPDATA = $originalLocalAppData
        Remove-Module DeveloperEnvironment -ErrorAction SilentlyContinue
        Complete-InstallerTestSuite -Suite $suite
    }

    It 'adopts an identical tracked file in place, refreshes it, and stays current after a manual commit' {
        [IO.File]::WriteAllText($destination, 'initial')
        Invoke-FixtureGit add policy.txt
        Invoke-FixtureGit commit -qm tracked
        $identity = Get-ReceiptObjectIdentity $destination
        $originalHead = Invoke-FixtureGit rev-parse HEAD
        $excludeHash = (Get-FileHash $exclude).Hash

        { Install-DEConfiguration @install -Force } | Should -Throw '*tracked by Git*'
        Install-DEConfiguration @install -Publish policy.txt
        Get-ReceiptObjectIdentity $destination | Should -Be $identity
        [IO.File]::WriteAllText($source, 'updated')
        Sync-DEConfiguration @sync -Direction ToDestinations -WhatIf
        [IO.File]::ReadAllText($destination) | Should -Be 'initial'
        Sync-DEConfiguration @sync -Direction ToDestinations
        [IO.File]::ReadAllText($destination) | Should -Be 'updated'
        @(Invoke-FixtureGit diff --cached --name-only).Count | Should -Be 0
        Invoke-FixtureGit rev-parse HEAD | Should -Be $originalHead
        (Get-FileHash $exclude).Hash | Should -Be $excludeHash

        Invoke-FixtureGit add policy.txt
        Invoke-FixtureGit commit -qm refreshed
        $identity = Get-ReceiptObjectIdentity $destination
        Sync-DEConfiguration @sync
        Get-ReceiptObjectIdentity $destination | Should -Be $identity
        @(Invoke-FixtureGit status --porcelain).Count | Should -Be 0
        { Sync-DEConfiguration @sync -Direction ToSource } | Should -Throw '*only to the project*'
        { Sync-DEConfiguration @sync -Direction All } | Should -Throw '*only to the project*'
    }

    It 'creates a new published file without staging or excluding it, and leaves it on uninstall' {
        Install-DEConfiguration @install -Publish policy.txt -WhatIf
        $destination | Should -Not -Exist
        @(Get-ConfigurationReceiptCatalog -ProjectRoot $root).Count | Should -Be 0
        $declined = Invoke-PublicationChild -Response N
        $declined.Code | Should -Be 0 -Because $declined.Text
        $destination | Should -Not -Exist

        Install-DEConfiguration @install -Publish policy.txt
        Invoke-FixtureGit status --porcelain | Should -Be '?? policy.txt'
        [IO.File]::WriteAllText($destination, 'contributor edit')
        Uninstall-DEConfiguration -ProjectPath $root -Configuration Example -Confirm:$false
        [IO.File]::ReadAllText($destination) | Should -Be 'contributor edit'
        @(Get-ConfigurationReceiptCatalog -ProjectRoot $root).Count | Should -Be 0
    }

    It 'preserves <State> content even with Force' -ForEach @(
        @{ State = 'staged'; Expected = '*staged changes*' }
        @{ State = 'unstaged'; Expected = '*unstaged changes*' }
        @{ State = 'committed'; Expected = '*publication baseline*' }
    ) {
        Install-DEConfiguration @install -Publish policy.txt
        Invoke-FixtureGit add policy.txt
        Invoke-FixtureGit commit -qm published
        [IO.File]::WriteAllText($destination, 'local')
        if ($State -in @('staged', 'committed')) { Invoke-FixtureGit add policy.txt }
        if ($State -eq 'committed') { Invoke-FixtureGit commit -qm local }
        [IO.File]::WriteAllText($source, 'upstream')
        { Install-DEConfiguration @install -Publish policy.txt -Force } | Should -Throw $Expected
        { Sync-DEConfiguration @sync } | Should -Throw $Expected
        [IO.File]::ReadAllText($destination) | Should -Be 'local'
        [IO.File]::ReadAllText($source) | Should -Be 'upstream'
    }

    It 'preserves tracked content that differs from the source at first adoption' {
        [IO.File]::WriteAllText($destination, 'local')
        Invoke-FixtureGit add policy.txt
        Invoke-FixtureGit commit -qm local
        { Install-DEConfiguration @install -Publish policy.txt -Force } | Should -Throw '*differs*'
        [IO.File]::ReadAllText($destination) | Should -Be 'local'
    }

    It 'updates an authorized managed section without touching unrelated edits' {
        $data.schemaVersion = 2
        $data.id = 'example.publication'
        $data.files[0].destination = 'guide.md'
        $data.files[0].strategy = 'merge'
        $data.files[0].format = 'custom'
        $data.files[0].markers = @{ start = 'BEGIN SECTION'; end = 'END SECTION' }
        Save-FixtureManifest
        $guide = Join-Path $root 'guide.md'
        [IO.File]::WriteAllText($guide, "unrelated`nBEGIN SECTION`ninitial`nEND SECTION`n")
        Invoke-FixtureGit add guide.md
        Invoke-FixtureGit commit -qm guide
        $identity = Get-ReceiptObjectIdentity $guide
        $preview = @(Install-DEConfiguration @install -Publish guide.md -WhatIf 6>&1) -join "`n"
        $preview | Should -Match 'Adopt \[Managed section, published\]: guide\.md'
        $preview | Should -Match 'Unmanaged:\s+0'
        $applied = @(Install-DEConfiguration @install -Publish guide.md 6>&1) -join "`n"
        $applied | Should -Match 'Adopt \[Managed section, published\]: guide\.md'
        $applied | Should -Match 'Unmanaged:\s+0'
        Get-ReceiptObjectIdentity $guide | Should -Be $identity
        [IO.File]::WriteAllText($guide, "local edit`n" + [IO.File]::ReadAllText($guide))
        [IO.File]::WriteAllText($source, 'updated')
        Sync-DEConfiguration @sync
        [IO.File]::ReadAllText($guide) | Should -BeExactly "local edit`nunrelated`nBEGIN SECTION`nupdated`nEND SECTION`n"
        Uninstall-DEConfiguration -ProjectPath $root -Configuration Example -Confirm:$false
        $guide | Should -Exist
    }

    It 'converts a personal install, retaining exclusions and behavior for ordinary files' {
        $data.files += @{ source = 'source.txt'; destination = 'personal.txt' }
        Save-FixtureManifest
        Install-DEConfiguration @install
        (Get-Content $exclude -Raw) | Should -Match '/policy\.txt'
        Install-DEConfiguration @install -Publish policy.txt
        (Get-Content $exclude -Raw) | Should -Not -Match '/policy\.txt'
        (Get-Content $exclude -Raw) | Should -Match '/personal\.txt'
        [IO.File]::WriteAllText($source, 'updated')
        Sync-DEConfiguration @sync
        [IO.File]::ReadAllText((Join-Path $root 'personal.txt')) | Should -Be 'initial'
        (Get-Content $exclude -Raw) | Should -Match '/personal\.txt'
        Uninstall-DEConfiguration -ProjectPath $root -Configuration Example -Confirm:$false
        $destination | Should -Exist
        Join-Path $root 'personal.txt' | Should -Not -Exist
    }

    It 'preserves an exclusion still required by a linked worktree' {
        Install-DEConfiguration @install
        $sibling = Join-Path $fixture.CaseDirectory 'sibling'
        Invoke-FixtureGit worktree add --quiet --detach $sibling
        Install-DEConfiguration -ProjectPath $sibling -ConfigurationRoot $packages -Configuration Example -Confirm:$false
        Install-DEConfiguration @install -Publish policy.txt
        (Get-Content $exclude -Raw) | Should -Match '/policy\.txt'
    }

    It 'does not install a shared policy implicitly or let global sync collect published edits' {
        $data.files[0].destination = '.gitattributes'
        Save-FixtureManifest
        { Install-DEConfiguration @install -Force } | Should -Throw '*explicit publication authorization*'
        Join-Path $root '.gitattributes' | Should -Not -Exist
        Install-DEConfiguration @install -Publish .gitattributes
        { Sync-DEConfiguration -ProjectSearchPath $root -ConfigurationRoot $packages -PassThru } |
            Should -Throw '*Global synchronization is blocked*'
        [IO.File]::ReadAllText($source) | Should -Be 'initial'
    }

    It 'preserves the personal file and exclusion across <Phase> and supports durable retry' -ForEach @(
        @{ Phase = 'BeforeCommitDecision'; Fail = $true }
        @{ Phase = 'AfterReceiptReplace'; Fail = $false }
    ) {
        Install-DEConfiguration @install
        $before = Get-Snapshot $root
        [IO.File]::WriteAllText($source, 'updated')
        $attempt = Invoke-PublicationChild -Phase $Phase -Fail:$Fail
        $attempt.Code | Should -Not -Be 0
        if ($Fail) {
            $attempt.Text | Should -Match 'Injected failure'
            Get-Snapshot $root | Should -BeExactly $before
        }
        else {
            $attempt.Text | Should -Match 'Interrupted'
            $preview = Invoke-PublicationChild -Preview
            $preview.Code | Should -Be 0 -Because $preview.Text
            $preview.Text | Should -Match 'Pending recovery'
        }
        Install-DEConfiguration @install -Publish policy.txt
        [IO.File]::ReadAllText($destination) | Should -Be 'updated'
        (Get-Content $exclude -Raw) | Should -Not -Match '/policy\.txt'
    }

    It 'preserves publication ownership when <Operation> updates a shared personal file' -ForEach @(
        @{ Operation = 'installation' }
        @{ Operation = 'synchronization' }
    ) {
        $sharedSource = Initialize-MixedPublicationOwners -ManifestVersion 1
        [IO.File]::WriteAllText($sharedSource, 'shared update')
        if ($Operation -eq 'installation') { Install-DEConfiguration @install -Configuration Other }
        else { Sync-DEConfiguration @sync -Configuration Other }

        [IO.File]::ReadAllText((Join-Path $root 'shared.txt')) | Should -Be 'shared update'
        $published = Get-ConfigurationReceiptCatalog -ProjectRoot $root | Where-Object Configuration -eq Example
        @($published.Files | Where-Object { $_.Destination -eq 'policy.txt' -and $_.Published }).Count | Should -Be 1
        Uninstall-DEConfiguration -ProjectPath $root -Configuration Example -Confirm:$false
        [IO.File]::ReadAllText($destination) | Should -Be 'initial'
    }

    It 'blocks shared v5 receipt writes during personal sync, including baseline-only advances' {
        $sharedSource = Initialize-MixedPublicationOwners -ManifestVersion 2
        $sharedDestination = Join-Path $root 'shared.txt'
        $receipts = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root)
        $receiptHashes = @($receipts.Path | Get-FileHash | ForEach-Object Hash)
        [IO.File]::WriteAllText($sharedSource, 'shared update')
        $report = @(Sync-DEConfiguration @sync -Configuration Other 6>&1) -join "`n"
        $report | Should -Match 'personal sync cannot update'
        [IO.File]::ReadAllText($sharedDestination) | Should -Be 'shared baseline'
        [IO.File]::WriteAllText($sharedDestination, 'shared update')
        $report = @(Sync-DEConfiguration @sync -Configuration Other 6>&1) -join "`n"
        $report | Should -Match 'personal sync cannot update'
        @($receipts.Path | Get-FileHash | ForEach-Object Hash) | Should -Be $receiptHashes
        (Get-ConfigurationReceiptCatalog -ProjectRoot $root | Where-Object Configuration -eq Example).SchemaVersion |
            Should -Be 5
    }

    It 'refuses publication instead of falling back on unsupported storage' {
        $attempt = Invoke-PublicationChild -Unsupported
        $attempt.Code | Should -Not -Be 0
        $attempt.Text | Should -Match 'verified NTFS recovery envelope'
        $destination | Should -Not -Exist
    }

    It 'recovers a published refresh interrupted at <Phase> for manifest v<Version>' -ForEach @(
        @{ Phase = 'AfterReceiptReplace'; Outcome = 'RolledBack'; Version = 1 }
        @{ Phase = 'AfterCommitDecision'; Outcome = 'Committed'; Version = 2 }
    ) {
        if ($Version -eq 2) {
            $data.schemaVersion = 2
            $data.id = 'example.publication'
            $data.files[0].strategy = 'copy'
            Save-FixtureManifest
        }
        Install-DEConfiguration @install -Publish policy.txt
        Invoke-FixtureGit add policy.txt
        Invoke-FixtureGit commit -qm published
        [IO.File]::WriteAllText($source, 'updated')
        $interrupted = Invoke-PublicationChild -Action Sync -Phase $Phase
        $interrupted.Code | Should -Not -Be 0
        $interrupted.Text | Should -Match 'Interrupted'
        $preview = Invoke-PublicationChild -Action Sync -Preview
        $preview.Code | Should -Be 0 -Because $preview.Text
        $preview.Text | Should -Match 'Pending project recovery'
        $before = Get-Snapshot $root
        $journal = @(Get-ChildItem (Join-Path $root '.git/developer-environment/transactions') -Filter '*.jsonl')
        $journal.Count | Should -Be 1
        $journalHash = (Get-FileHash $journal[0].FullName).Hash
        $declined = Invoke-PublicationChild -Action Sync -Response N
        $declined.Code | Should -Be 0 -Because $declined.Text
        $declined.Text | Should -Match 'no synchronization was performed'
        (Get-FileHash $journal[0].FullName).Hash | Should -Be $journalHash
        Get-Snapshot $root | Should -BeExactly $before

        $recovered = if ($Outcome -eq 'Committed') {
            $approval = Invoke-PublicationChild -Action Sync -Response Y
            $approval.Code | Should -Be 0 -Because $approval.Text
            $approval.Text
        }
        else { @(Sync-DEConfiguration @sync -Direction ToDestinations 6>&1) -join "`n" }
        $recovered | Should -Match "Pending project recovery: $Outcome"
        $journal[0].FullName | Should -Not -Exist
        if ($Outcome -eq 'Committed') {
            $recovered | Should -Not -Match 'Published configuration synchronization'
        }
        [IO.File]::ReadAllText($destination) | Should -Be 'updated'
        @(Invoke-FixtureGit diff --cached --name-only).Count | Should -Be 0
        Invoke-FixtureGit add policy.txt
        Invoke-FixtureGit commit -qm refreshed
        Sync-DEConfiguration @sync
    }

    It 'keeps a pending refresh intact when the selection or collection does not match' {
        Install-DEConfiguration @install -Publish policy.txt
        [IO.File]::WriteAllText($source, 'updated')
        $interrupted = Invoke-PublicationChild -Action Sync -Phase AfterReceiptReplace
        $interrupted.Code | Should -Not -Be 0
        $interrupted.Text | Should -Match 'Interrupted'
        $before = Get-Snapshot $root
        $journal = @(Get-ChildItem (Join-Path $root '.git/developer-environment/transactions') -Filter '*.jsonl')
        $journal.Count | Should -Be 1
        $hash = (Get-FileHash $journal[0].FullName).Hash
        $foreign = Join-Path $fixture.CaseDirectory 'foreign'
        $null = [IO.Directory]::CreateDirectory($foreign)

        { Sync-DEConfiguration @sync -Configuration Missing -Direction ToDestinations } |
            Should -Throw '*not attributable*'
        { Sync-DEConfiguration @sync -ConfigurationRoot $foreign -Direction ToDestinations } |
            Should -Throw '*does not match the pending publication refresh*'
        (Get-FileHash $journal[0].FullName).Hash | Should -Be $hash
        Get-Snapshot $root | Should -BeExactly $before
        Sync-DEConfiguration @sync -Direction ToDestinations
        $journal[0].FullName | Should -Not -Exist
    }

    It 'does not recover a pending installation even when its configuration name matches' {
        $interrupted = Invoke-PublicationChild -Phase AfterReceiptReplace
        $interrupted.Code | Should -Not -Be 0
        $interrupted.Text | Should -Match 'Interrupted'
        $before = Get-Snapshot $root
        { Sync-DEConfiguration @sync -Direction ToDestinations } | Should -Throw '*not attributable*'
        Get-Snapshot $root | Should -BeExactly $before
        Install-DEConfiguration @install -Publish policy.txt
        [IO.File]::ReadAllText($destination) | Should -Be 'initial'
    }
}
