#Requires -Version 7.7.1

Describe 'Stable installation receipt discovery' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationUserScope.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive

        function Write-StableReceiptFixture {
            param($Data, [string]$Path)
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force
            [IO.File]::WriteAllText($Path, ($Data | ConvertTo-Json -Depth 16))
        }

        function Get-ReceiptFixtureHash {
            param([string]$Value)
            [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                [Text.Encoding]::UTF8.GetBytes($Value))).ToLowerInvariant()
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $repo = $fixture.Repository
        $root = Join-Path $fixture.CaseDirectory 'packages'
        $profileRoot = Join-Path $fixture.CaseDirectory 'profile'
        $local = Join-Path $fixture.CaseDirectory 'local'
        $null = New-Item -ItemType Directory -Path $root, $profileRoot, $local
        $origin = Get-ConfigurationRootOrigin $root
        $block = "OLD BEGIN`nowned content`nOLD END"
        $destination = Join-Path $repo 'guide.md'
        [IO.File]::WriteAllText($destination, "notes`n$block`nmore notes")
        $legacySource = Join-Path $root 'legacy-payload.md'
        [IO.File]::Copy($destination, $legacySource)
        $data = @{
            schemaVersion = 5; configuration = 'OldName'; packageId = 'example.guide'
            installationId = [guid]::NewGuid().ToString('D'); configurationRoot = $origin
            destinationRoot = Get-ConfigurationRootOrigin $repo; updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
            dependencies = @(); directories = @()
            files = @(@{
                destination = 'guide.md'; type = 'Copy'; state = Get-ReceiptFixtureHash $block
                identity = Get-ReceiptObjectIdentity -Path $destination; strategy = 'merge'; createdByInstaller = $false
                merge = @{ format = 'historical-format'; defaultsVersion = 73; beginMarker = 'OLD BEGIN'
                    endMarker = 'OLD END'; separatorBefore = "`n"; separatorAfter = '' }
                provenance = @(@{ provider = 'OldName'; source = 'payload.md'; dependencyChains = @(,@('OldName')) })
            })
        }
        $script:manifest = [pscustomobject]@{
            Scope = 'project'; Name = 'NewName'; Id = $data.packageId; PreviousNames = @('OldName')
            Files = @([pscustomobject]@{
                Destination = 'guide.md'; SourceRelativePath = 'payload.md'; SourcePath = $legacySource; ProviderPackage = 'NewName'
                ProviderScope = 'project'; InstallMode = 'Copy'; DependencyChains = @(,@('NewName'))
            })
        }
        $script:idPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -PackageId $data.packageId -ConfigurationRootIdentity $origin.identity
        $script:legacyPath = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration 'OldName'
        $script:legacy = @{
            schemaVersion = 4; configuration = 'OldName'; installationId = [guid]::NewGuid().ToString('D')
            configurationRoot = $origin; updatedUtc = $data.updatedUtc; directories = @()
            files = @(@{
                destination = 'guide.md'; type = 'Copy'; state = Get-ReceiptFixtureHash ([IO.File]::ReadAllText($destination))
                identity = $data.files[0].identity; provenance = $data.files[0].provenance
            })
        }
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'discovers a renamed ID receipt by recorded block state without consulting defaults' {
        Write-StableReceiptFixture $data $idPath
        $receipt = Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest
        $receipt.Path | Should -BeExactly $idPath
        $receipt.Configuration | Should -BeExactly OldName
        $receipt.Files[0].Merge.DefaultsVersion | Should -Be 73
        [IO.File]::WriteAllText($destination, "different surrounding content`n$block`nmore notes")
        (Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest).InstallationId |
            Should -BeExactly $data.installationId
        [IO.File]::WriteAllText($destination, "notes`n$block`nOLD END")
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest } |
            Should -Throw '*duplicate*markers*'
    }

    It 'round trips project copy, symbolic-link and merge ownership' {
        $copy = $legacy.files[0].Clone()
        $copy.destination = 'copy.md'
        $copy.strategy = 'copy'
        $copy.createdByInstaller = $true
        $link = $copy.Clone()
        $link.destination = 'link.md'
        $link.type = 'SymbolicLink'
        $link.state = Join-Path $root 'payload.md'
        $data.files += @($copy, $link)
        Write-StableReceiptFixture $data $idPath
        $parsed = Read-ConfigurationReceipt -Path $idPath
        [IO.File]::WriteAllText($idPath, (ConvertTo-StableReceiptJson $parsed))
        $roundTrip = Read-ConfigurationReceipt -Path $idPath
        $roundTrip.Files.Type | Should -Be @('Copy', 'Copy', 'SymbolicLink')
        $roundTrip.Files.Strategy | Should -Be @('merge', 'copy', 'copy')
        $roundTrip.Files[0].Provenance[0].DependencyChains[0][0] | Should -BeExactly 'OldName'
        $roundTrip.Files[0].Merge.SeparatorBefore | Should -BeExactly "`n"
    }

    It 'reads legacy by <Case> without changing its bytes' -ForEach @(
        @{ Case = 'previous name'; Current = $false }
        @{ Case = 'current name'; Current = $true }
    ) {
        if ($Current) {
            $manifest.Name = 'OldName'
            $manifest.PreviousNames = @()
            $manifest.Files[0].ProviderPackage = 'OldName'
            $manifest.Files[0].DependencyChains = @(,@('OldName'))
        }
        Write-StableReceiptFixture $legacy $legacyPath
        $before = [IO.File]::ReadAllText($legacyPath)
        (Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest).SchemaVersion |
            Should -Be 4
        [IO.File]::ReadAllText($legacyPath) | Should -BeExactly $before
    }

    It 'does not infer legacy ownership from an alias without matching provenance' {
        $manifest.Files[0].SourceRelativePath = 'different.md'
        Write-StableReceiptFixture $legacy $legacyPath
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest } |
            Should -Throw '*provenance*'
    }

    It 'does not infer alias ownership from matching paths when the source has different bytes' {
        [IO.File]::WriteAllText($manifest.Files[0].SourcePath, 'unrelated content')
        Write-StableReceiptFixture $legacy $legacyPath
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest } |
            Should -Throw '*legacy alias source payload does not match*'
    }

    It 'rejects ambiguous legacy candidates and preserves both' {
        Write-StableReceiptFixture $legacy $legacyPath
        $legacy.configuration = 'NewName'
        $legacy.installationId = [guid]::NewGuid().ToString('D')
        $second = Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration 'NewName'
        Write-StableReceiptFixture $legacy $second
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest } |
            Should -Throw '*ambiguous*'
        Test-Path -LiteralPath $legacyPath, $second | Should -Be @($true, $true)
    }

    It 'reads mixed catalogs but reports ID and alias ambiguity without mutating either receipt' {
        $legacy.files = @()
        Write-StableReceiptFixture $data $idPath
        Write-StableReceiptFixture $legacy $legacyPath
        (Get-ConfigurationReceiptCatalog -ProjectRoot $repo).SchemaVersion | Sort-Object |
            Should -Be @(4, 5)
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest } |
            Should -Throw '*ambiguous*'
        $manifest.Id = ''
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest } |
            Should -Throw '*ambiguous*'
        $before = [IO.File]::ReadAllText($idPath)
        $legacyBefore = [IO.File]::ReadAllText($legacyPath)
        { Uninstall-DEConfiguration -ProjectPath $repo -Configuration OldName -Confirm:$false } |
            Should -Throw '*Expected one receipt*found 2*'
        [IO.File]::ReadAllText($legacyPath) | Should -BeExactly $legacyBefore
        [IO.File]::ReadAllText($idPath) | Should -BeExactly $before
        [IO.File]::ReadAllText($destination) | Should -BeExactly "notes`n$block`nmore notes"
    }

    It 'retains a BOM-only pre-existing file after removing its section and recorded trailing separator' {
        $data.files[0].merge.separatorBefore = ''
        $data.files[0].merge.separatorAfter = "`r`n"
        $encoding = [Text.UTF8Encoding]::new($true)
        [IO.File]::WriteAllText($destination, "$block`r`n", $encoding)
        Write-StableReceiptFixture $data $idPath
        $previousProfile = $env:USERPROFILE
        $previousLocal = $env:LOCALAPPDATA
        try {
            $env:USERPROFILE = $profileRoot
            $env:LOCALAPPDATA = $local
            Uninstall-DEConfiguration -ProjectPath $repo -Configuration OldName -Confirm:$false 6>$null
        }
        finally {
            $env:USERPROFILE = $previousProfile
            $env:LOCALAPPDATA = $previousLocal
        }
        $idPath | Should -Not -Exist
        [Convert]::ToHexString([IO.File]::ReadAllBytes($destination)) | Should -BeExactly 'EFBBBF'
    }

    It 'does not share merge destinations with other receipts' {
        Write-StableReceiptFixture $data $idPath
        Write-StableReceiptFixture $legacy $legacyPath
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*incompatible ownership*'
    }

    It 'blocks legacy project install and synchronization before either can write an ID receipt or its destination' {
        $package = Join-Path $root 'OldName'
        $null = New-Item -ItemType Directory -Path $package
        $source = Join-Path $package 'payload.md'
        [IO.File]::WriteAllText($source, 'different source')
        [IO.File]::WriteAllText((Join-Path $package 'manifest.json'),
            '{"name":"OldName","description":"Fixture","files":[{"source":"payload.md","destination":"guide.md"}]}')
        Write-StableReceiptFixture $data $idPath
        $before = [IO.File]::ReadAllText($idPath)
        { Install-DEConfiguration -ProjectPath $repo -ConfigurationRoot $root -Configuration OldName -Confirm:$false } |
            Should -Throw '*execution is not supported*'
        { Sync-DEConfiguration -ProjectPath $repo -ConfigurationRoot $root -Configuration OldName -Confirm:$false } |
            Should -Throw '*execution is not supported*'
        [IO.File]::ReadAllText($idPath) | Should -BeExactly $before
        [IO.File]::ReadAllText($source) | Should -BeExactly 'different source'
        [IO.File]::ReadAllText($destination) | Should -BeExactly "notes`n$block`nmore notes"
        Test-Path -LiteralPath $legacyPath | Should -BeFalse
    }

    It 'reads a legacy user holder and discovers its alias only when the payload matches' {
        $manifest.Scope = 'user'
        $manifest.Files[0].ProviderScope = 'user'
        $userDestination = Join-Path $profileRoot 'guide.md'
        $source = Join-Path $root 'payload.md'
        [IO.File]::WriteAllText($source, 'owned content')
        [IO.File]::WriteAllText($userDestination, "notes`n$block")
        $manifest.Files[0].SourcePath = $source
        $projectReceipt = Get-ProjectDependencyOwnerKey -ProjectRoot $repo -Configuration OldName -InstallationId $legacy.installationId
        Write-StableReceiptFixture $legacy $legacyPath
        $userLegacy = @{
            schemaVersion = 1; scope = 'user'; configuration = 'OldName'; installationId = [guid]::NewGuid().ToString('D')
            configurationRoot = $origin; updatedUtc = $data.updatedUtc; userRoot = Get-ConfigurationRootOrigin $profileRoot
            explicitInstall = $true; dependents = @(@{ Key = $projectReceipt }); dependencies = @()
            files = @(@{
                destination = $userDestination; identity = Get-ReceiptObjectIdentity -Path $userDestination
                createdByInstaller = $false; managedSection = $true; beginMarker = 'OLD BEGIN'; endMarker = 'OLD END'
                managedHash = Get-ReceiptFixtureHash $block; separatorAdded = $true; state = ''
            })
        }
        $path = Get-UserConfigurationReceiptPath $local OldName
        Write-StableReceiptFixture $userLegacy $path
        $before = [IO.File]::ReadAllText($path)
        $found = Find-UserConfigurationInstallation -LocalAppDataPath $local -UserProfilePath $profileRoot -ConfigurationRoot $root -Manifest $manifest
        $found.Dependents[0].Key | Should -BeExactly $projectReceipt
        $found.ExplicitInstall | Should -BeTrue
        $moved = Join-Path $fixture.CaseDirectory 'renamed-packages'
        [IO.Directory]::Move($root, $moved)
        $source = Join-Path $moved 'payload.md'
        $manifest.Files[0].SourcePath = $source
        (Find-UserConfigurationInstallation -LocalAppDataPath $local -UserProfilePath $profileRoot `
            -ConfigurationRoot $moved -Manifest $manifest).Path | Should -BeExactly $path
        [IO.File]::WriteAllText($source, 'other payload')
        { Find-UserConfigurationInstallation -LocalAppDataPath $local -UserProfilePath $profileRoot -ConfigurationRoot $moved -Manifest $manifest } |
            Should -Throw '*legacy source provenance*'
        [IO.File]::ReadAllText($path) | Should -BeExactly $before
    }

    It 'separates package identities across configuration roots' {
        Write-StableReceiptFixture $data $idPath
        $other = Join-Path $fixture.CaseDirectory 'other'
        $null = New-Item -ItemType Directory -Path $other
        $otherOrigin = Get-ConfigurationRootOrigin $other
        (Get-ConfigurationReceiptPath -ProjectRoot $repo -PackageId $data.packageId -ConfigurationRootIdentity $otherOrigin.identity) |
            Should -Not -Be $idPath
        Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $other -Manifest $manifest | Should -BeNullOrEmpty
        Write-StableReceiptFixture $legacy $legacyPath
        [IO.File]::Delete($idPath)
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $other -Manifest $manifest } |
            Should -Throw '*configuration root identity*'
    }

    It 'discovers relocated project receipt v<Version> without changing its address or bytes' -ForEach @(
        @{ Version = 4 }
        @{ Version = 5 }
    ) {
        $path = if ($Version -eq 4) { $legacyPath } else { $idPath }
        $record = if ($Version -eq 4) { $legacy } else { $data }
        Write-StableReceiptFixture $record $path
        $before = (Get-FileHash -LiteralPath $path).Hash
        $moved = Join-Path $fixture.CaseDirectory 'renamed-packages'
        [IO.Directory]::Move($root, $moved)
        $manifest.Files[0].SourcePath = Join-Path $moved 'legacy-payload.md'
        $movedOrigin = Get-ConfigurationRootOrigin $moved
        $movedOrigin.identity | Should -BeExactly $origin.identity
        (Get-ConfigurationReceiptPath -ProjectRoot $repo -PackageId $data.packageId -ConfigurationRootIdentity $movedOrigin.identity) |
            Should -BeExactly $idPath
        (Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $moved -Manifest $manifest).Path |
            Should -BeExactly $path
        (Get-FileHash -LiteralPath $path).Hash | Should -BeExactly $before

        $null = New-Item -ItemType Directory -Path $root
        if ($Version -eq 4) {
            { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest } |
                Should -Throw '*configuration root identity differs*'
        }
        else {
            Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest |
                Should -BeNullOrEmpty
        }
        (Get-FileHash -LiteralPath $path).Hash | Should -BeExactly $before
    }

    It 'does not accept an old legacy link target after source relocation' {
        $legacy.files[0].type = 'SymbolicLink'
        $legacy.files[0].state = $manifest.Files[0].SourcePath
        $manifest.Files[0].InstallMode = 'SymbolicLink'
        Write-StableReceiptFixture $legacy $legacyPath
        $moved = Join-Path $fixture.CaseDirectory 'renamed-packages'
        [IO.Directory]::Move($root, $moved)
        $manifest.Files[0].SourcePath = Join-Path $moved 'legacy-payload.md'
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $moved -Manifest $manifest } |
            Should -Throw '*legacy provenance does not match*'
    }

    It 'rejects mismatched destination roots and installation UUIDs' {
        $data.destinationRoot.identity = '0' * 40
        Write-StableReceiptFixture $data $idPath
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*destination root identity*'
        $data.destinationRoot = Get-ConfigurationRootOrigin $repo
        Write-StableReceiptFixture $data $idPath
        $different = [guid]::NewGuid()
        { Find-ConfigurationInstallation -ProjectRoot $repo -ConfigurationRoot $root -Manifest $manifest -InstallationId $different } |
            Should -Throw '*installation identity differs*'
        $legacy.installationId = $data.installationId
        $legacy.files = @()
        Write-StableReceiptFixture $legacy $legacyPath
        { Get-ConfigurationReceiptCatalog -ProjectRoot $repo } | Should -Throw '*duplicate installation identity*'
    }

    It 'rejects malformed strategy ownership: <Case>' -ForEach @(
        @{ Case = 'merge with link'; Change = 'link'; Error = '*inconsistent strategy*' }
        @{ Case = 'unknown strategy'; Change = 'strategy'; Error = '*inconsistent strategy*' }
        @{ Case = 'missing marker'; Change = 'missing'; Error = '*missing property*' }
        @{ Case = 'identical markers'; Change = 'identical'; Error = '*single-line markers*' }
        @{ Case = 'multiline marker'; Change = 'multiline'; Error = '*single-line markers*' }
        @{ Case = 'bad block hash'; Change = 'hash'; Error = '*invalid SHA-256*' }
        @{ Case = 'missing identity'; Change = 'identity'; Error = '*missing property*identity*' }
        @{ Case = 'invalid separator'; Change = 'separator'; Error = '*one line ending*' }
        @{ Case = 'creation and separator'; Change = 'creation'; Error = '*boundary separators*' }
    ) {
        $file = $data.files[0]
        switch ($Change) {
            'link' { $file.type = 'SymbolicLink'; $file.state = Join-Path $root 'payload.md' }
            'strategy' { $file.strategy = 'unknown' }
            'missing' { $file.merge.Remove('beginMarker') }
            'identical' { $file.merge.endMarker = $file.merge.beginMarker }
            'multiline' { $file.merge.endMarker = "END`nMARKER" }
            'hash' { $file.state = 'bad' }
            'identity' { $file.Remove('identity') }
            'separator' { $file.merge.separatorBefore = 'not a separator' }
            'creation' { $file.createdByInstaller = $true }
        }
        Write-StableReceiptFixture $data $idPath
        { Read-ConfigurationReceipt -Path $idPath } | Should -Throw $Error
    }

    It 'reads and round trips explicit user ownership and multiple stable holders' {
        $data.schemaVersion = 2
        $data.scope = 'user'
        $data.explicitInstall = $true
        $data.destinationRoot = Get-ConfigurationRootOrigin $profileRoot
        $data.dependents = @(
            @{ scope = 'project'; destinationRootIdentity = (Get-ConfigurationRootOrigin $repo).identity; installationId = [guid]::NewGuid().ToString('D') }
            @{ scope = 'user'; destinationRootIdentity = $data.destinationRoot.identity; installationId = [guid]::NewGuid().ToString('D') }
        )
        $userPath = Get-UserConfigurationReceiptPath -LocalAppData $local -PackageId $data.packageId -ConfigurationRootIdentity $origin.identity
        Write-StableReceiptFixture $data $userPath
        $receipt = Read-UserConfigurationReceipt $userPath
        $receipt.SchemaVersion | Should -Be 2
        $receipt.ExplicitInstall | Should -BeTrue
        $receipt.Configuration = 'Renamed'
        [IO.File]::WriteAllText($userPath, (ConvertTo-StableReceiptJson $receipt))
        $renamed = Get-UserConfigurationReceiptCatalog -LocalAppDataPath $local -UserProfilePath $profileRoot
        $renamed.Dependents.InstallationId | Should -Be $data.dependents.installationId
        $renamed.InstallationId | Should -BeExactly $data.installationId
        { Remove-UserConfigurationInstallation -Receipt $renamed -UserProfilePath $profileRoot -ClearExplicit } |
            Should -Throw '*execution is not supported*'
        $userDestination = Join-Path $profileRoot 'guide.md'
        [IO.File]::WriteAllText($userDestination, "notes`n$block")
        $data.files[0].identity = Get-ReceiptObjectIdentity -Path $userDestination
        Write-StableReceiptFixture $data $userPath
        $before = (Get-FileHash -LiteralPath $userPath).Hash
        $manifest.Scope = 'user'
        $moved = Join-Path $fixture.CaseDirectory 'renamed-packages'
        [IO.Directory]::Move($root, $moved)
        $movedOrigin = Get-ConfigurationRootOrigin $moved
        (Get-UserConfigurationReceiptPath -LocalAppData $local -PackageId $data.packageId -ConfigurationRootIdentity $movedOrigin.identity) |
            Should -BeExactly $userPath
        (Find-UserConfigurationInstallation -LocalAppDataPath $local -UserProfilePath $profileRoot `
            -ConfigurationRoot $moved -Manifest $manifest).Path | Should -BeExactly $userPath
        $movedProfile = Join-Path $fixture.CaseDirectory 'renamed-profile'
        [IO.Directory]::Move($profileRoot, $movedProfile)
        { Find-UserConfigurationInstallation -LocalAppDataPath $local -UserProfilePath $movedProfile `
            -ConfigurationRoot $moved -Manifest $manifest } | Should -Throw '*user-profile root identity or path differs*'
        (Get-FileHash -LiteralPath $userPath).Hash | Should -BeExactly $before
        $data.dependents += $data.dependents[0]
        Write-StableReceiptFixture $data $userPath
        { Read-UserConfigurationReceipt $userPath } | Should -Throw '*duplicate or self reference*'
        $data.dependents = @()
        $data.dependencies = @(@{ scope = 'project'; installationId = [guid]::NewGuid().ToString('D')
            destinationRootIdentity = $data.destinationRoot.identity })
        Write-StableReceiptFixture $data $userPath
        { Read-UserConfigurationReceipt $userPath } | Should -Throw '*invalid installation reference*'
    }

    It 'keeps a legacy user install usable beside a disjoint v2 claim but rejects an overlap' {
        $data.schemaVersion = 2
        $data.scope = 'user'
        $data.explicitInstall = $true
        $data.dependents = @()
        $data.destinationRoot = Get-ConfigurationRootOrigin $profileRoot
        $userDestination = Join-Path $profileRoot 'guide.md'
        [IO.File]::WriteAllText($userDestination, "notes`n$block")
        $data.files[0].identity = Get-ReceiptObjectIdentity -Path $userDestination
        $userPath = Get-UserConfigurationReceiptPath -LocalAppData $local -PackageId $data.packageId -ConfigurationRootIdentity $origin.identity
        Write-StableReceiptFixture $data $userPath
        $before = [IO.File]::ReadAllText($userPath)
        $package = Join-Path $root 'Other'
        $null = New-Item -ItemType Directory -Path $package
        $manifestPath = Join-Path $package 'manifest.json'
        [IO.File]::WriteAllText((Join-Path $package 'payload.md'), 'legacy')
        $definition = @{ name = 'Other'; scope = 'user'; description = 'Fixture'
            files = @(@{ source = 'payload.md'; destination = 'other.md' }) }
        Write-StableReceiptFixture $definition $manifestPath
        $install = @{ ConfigurationRoot = $root; UserProfilePath = $profileRoot; LocalAppDataPath = $local
            ExplicitInstall = $true; Confirm = $false }
        Invoke-UserConfigurationInstall @install -Manifest (Get-ConfigurationManifest $root Other)
        (Get-UserConfigurationReceiptCatalog -LocalAppDataPath $local -UserProfilePath $profileRoot).SchemaVersion |
            Sort-Object | Should -Be @(1, 2)
        $definition.files[0].destination = 'guide.md'
        Write-StableReceiptFixture $definition $manifestPath
        $legacyUserPath = Get-UserConfigurationReceiptPath $local Other
        $legacyBefore = [IO.File]::ReadAllText($legacyUserPath)
        { Invoke-UserConfigurationInstall @install -Manifest (Get-ConfigurationManifest $root Other) } |
            Should -Throw '*execution is not supported*claim*'
        [IO.File]::ReadAllText($legacyUserPath) | Should -BeExactly $legacyBefore
        [IO.File]::ReadAllText($userPath) | Should -BeExactly $before
        [IO.File]::ReadAllText($userDestination) | Should -BeExactly "notes`n$block"
    }

    It 'blocks update, explicit uninstall and dependency release for a duplicate user installation UUID only' {
        $package = Join-Path $root 'Other'
        $definition = @{ name = 'Other'; scope = 'user'; description = 'Fixture'
            files = @(@{ source = 'payload.md'; destination = 'other.md' }) }
        Write-StableReceiptFixture $definition (Join-Path $package 'manifest.json')
        [IO.File]::WriteAllText((Join-Path $package 'payload.md'), 'legacy')
        Write-StableReceiptFixture $legacy $legacyPath
        $holder = Get-ProjectDependencyOwnerKey -ProjectRoot $repo -Configuration OldName -InstallationId $legacy.installationId
        $install = @{ ConfigurationRoot = $root; UserProfilePath = $profileRoot; LocalAppDataPath = $local
            ExplicitInstall = $true; Confirm = $false }
        $otherManifest = Get-ConfigurationManifest $root Other
        Invoke-UserConfigurationInstall @install -Manifest $otherManifest -DependentInstallations $holder
        $legacyUserPath = Get-UserConfigurationReceiptPath $local Other
        $v1 = Read-UserConfigurationReceipt $legacyUserPath
        $data.schemaVersion = 2
        $data.scope = 'user'
        $data.explicitInstall = $true
        $data.dependents = @()
        $data.destinationRoot = Get-ConfigurationRootOrigin $profileRoot
        $data.installationId = ([guid]$v1.InstallationId).ToString('D').ToUpperInvariant()
        $userDestination = Join-Path $profileRoot 'guide.md'
        [IO.File]::WriteAllText($userDestination, "notes`n$block")
        $data.files[0].identity = Get-ReceiptObjectIdentity -Path $userDestination
        $userPath = Get-UserConfigurationReceiptPath -LocalAppData $local -PackageId $data.packageId -ConfigurationRootIdentity $origin.identity
        Write-StableReceiptFixture $data $userPath
        $observed = @($legacyUserPath, $userPath, $userDestination, (Join-Path $profileRoot 'other.md'))
        $before = @($observed | Get-FileHash | ForEach-Object Hash)

        { Invoke-UserConfigurationInstall @install -Manifest $otherManifest } | Should -Throw '*duplicate installation identity*'
        { Uninstall-UserConfiguration -LocalAppDataPath $local -Configuration Other -UserProfilePath $profileRoot } |
            Should -Throw '*duplicate installation identity*'
        { Remove-UserConfigurationDependency -LocalAppDataPath $local -DependentInstallation $holder -UserProfilePath $profileRoot } |
            Should -Throw '*duplicate installation identity*'

        $unrelated = Join-Path $root 'Independent'
        Write-StableReceiptFixture @{ name = 'Independent'; scope = 'user'; description = 'Fixture'
            files = @(@{ source = 'payload.md'; destination = 'independent.md' }) } (Join-Path $unrelated 'manifest.json')
        [IO.File]::WriteAllText((Join-Path $unrelated 'payload.md'), 'independent')
        Invoke-UserConfigurationInstall @install -Manifest (Get-ConfigurationManifest $root Independent)
        Uninstall-UserConfiguration -LocalAppDataPath $local -Configuration Independent -UserProfilePath $profileRoot
        Test-Path -LiteralPath (Join-Path $profileRoot 'independent.md') | Should -BeFalse
        @($observed | Get-FileHash | ForEach-Object Hash) | Should -Be $before
    }

    It 'rejects project removal involving a <Relationship> stable user reference' -ForEach @(
        @{ Relationship = 'direct'; Shared = $false }
        @{ Relationship = 'shared transitive'; Shared = $true }
    ) {
        Write-StableReceiptFixture $legacy $legacyPath
        $data.schemaVersion = 2
        $data.scope = 'user'
        $data.explicitInstall = $true
        $data.destinationRoot = Get-ConfigurationRootOrigin $profileRoot
        $data.files = @()
        $data.dependents = @(@{ scope = 'project'; destinationRootIdentity = (Get-ConfigurationRootOrigin $repo).identity
            installationId = $legacy.installationId })
        $userPath = Get-UserConfigurationReceiptPath -LocalAppData $local -PackageId $data.packageId -ConfigurationRootIdentity $origin.identity
        $paths = @($legacyPath, $userPath, $destination)
        if ($Shared) {
            $secondLegacy = $legacy.Clone()
            $secondLegacy.configuration = 'Second'
            $secondLegacy.installationId = [guid]::NewGuid().ToString('D')
            $secondLegacy.files = @()
            $secondPath = Get-ConfigurationReceiptPath $repo Second
            Write-StableReceiptFixture $secondLegacy $secondPath
            $shared = @{
                schemaVersion = 1; scope = 'user'; configuration = 'Shared'
                installationId = [guid]::NewGuid().ToString('D'); configurationRoot = $origin
                updatedUtc = $data.updatedUtc; userRoot = $data.destinationRoot; explicitInstall = $false
                files = @(); dependencies = @()
                dependents = @($legacy, $secondLegacy | ForEach-Object {
                    @{ Key = Get-ProjectDependencyOwnerKey -ProjectRoot $repo -Configuration $_.configuration -InstallationId $_.installationId }
                })
            }
            $sharedPath = Get-UserConfigurationReceiptPath $local Shared
            Write-StableReceiptFixture $shared $sharedPath
            $paths += @($secondPath, $sharedPath)
            $data.dependents = @()
            $data.dependencies = @(@{ scope = 'user'; destinationRootIdentity = $data.destinationRoot.identity
                installationId = $shared.installationId })
        }
        Write-StableReceiptFixture $data $userPath
        $before = @($paths | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
        $previousProfile = $env:USERPROFILE
        $previousLocal = $env:LOCALAPPDATA
        try {
            $env:USERPROFILE = $profileRoot
            $env:LOCALAPPDATA = $local
            { Uninstall-DEConfiguration -ProjectPath $repo -Confirm:$false } |
                Should -Throw '*Dependency execution is not supported*'
        }
        finally {
            $env:USERPROFILE = $previousProfile
            $env:LOCALAPPDATA = $previousLocal
        }
        @($paths | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash }) |
            Should -Be $before
    }
}
