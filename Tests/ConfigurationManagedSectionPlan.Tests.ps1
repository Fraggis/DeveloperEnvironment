#Requires -Version 7.7.1

Describe 'Read-only project managed-section planning' {
    BeforeAll {
        Get-Module ConfigurationPlan, ConfigurationManifest, ConfigurationReceipt | Remove-Module -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1')
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1') -Function Invoke-ConfigurationTransaction, Invoke-DurableProjectInstallation
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive

        function Write-MergeManifest {
            param([object[]]$Files, [hashtable]$Extra = @{}, [int]$Version = 2)

            $data = @{ schemaVersion = $Version; name = 'Example'; description = 'Fixture'; files = $Files }
            if ($Version -eq 2) { $data.id = 'example.merge' }
            foreach ($key in $Extra.Keys) { $data[$key] = $Extra[$key] }
            [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), ($data | ConvertTo-Json -Depth 10))
        }

        function Write-MergeFixtureReceipt {
            param([string]$Block, [bool]$Created = $false, [string]$Before = '', [string]$After = '',
                [string]$Begin = 'OLD BEGIN', [string]$End = 'OLD END', [string]$Id = 'example.merge',
                [int]$Version = 5)

            $origin = Get-ConfigurationRootOrigin -ConfigurationRoot $packageRoot
            $file = @{
                destination = 'guide.md'; type = 'Copy'; identity = Get-ReceiptObjectIdentity -Path $destination
                state = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                    [Text.Encoding]::UTF8.GetBytes($Block))).ToLowerInvariant()
                provenance = @(@{ provider = 'Example'; source = 'payload.md'; dependencyChains = @(,@('Example')) })
            }
            $data = @{
                schemaVersion = $Version; configuration = 'Example'; installationId = [guid]::NewGuid().ToString('D')
                configurationRoot = $origin; updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
                files = @($file); directories = @()
            }
            $path = if ($Version -eq 5) {
                $data.packageId = $Id
                $data.destinationRoot = Get-ConfigurationRootOrigin -ConfigurationRoot $repo
                $data.dependencies = @()
                $file.strategy = 'merge'
                $file.createdByInstaller = $Created
                $file.merge = @{ format = 'historical'; defaultsVersion = 73; beginMarker = $Begin
                    endMarker = $End; separatorBefore = $Before; separatorAfter = $After }
                Get-ConfigurationReceiptPath -ProjectRoot $repo -PackageId $Id -ConfigurationRootIdentity $origin.identity
            } else {
                Get-ConfigurationReceiptPath -ProjectRoot $repo -Configuration 'Example'
            }
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
            [IO.File]::WriteAllText($path, ($data | ConvertTo-Json -Depth 16))
            return $path
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $repo = $fixture.Repository
        $packageRoot = Join-Path $fixture.CaseDirectory 'packages'
        $package = Join-Path $packageRoot 'Example'
        $null = New-Item -ItemType Directory -Path $package -Force
        $script:destination = Join-Path $repo 'guide.md'
        $source = Join-Path $package 'payload.md'
        [IO.File]::WriteAllText($source, "new`r`nbody`r`n")
        $mapping = @{ source = 'payload.md'; destination = 'guide.md'; strategy = 'merge' }
        Write-MergeManifest @($mapping)
        $script:start = '<!-- BEGIN DeveloperEnvironment: example.merge -->'
        $script:end = '<!-- END DeveloperEnvironment: example.merge -->'
    }

    AfterEach { Complete-TestRepositoryFixture -CaseDirectory $fixture.CaseDirectory }
    AfterAll { Complete-InstallerTestSuite -Suite $script:suite }

    It 'plans <Label> with exact output bytes and does not change the destination' -ForEach @(
        @{ Label = 'a missing file'; Prefix = $null; Bom = $false; Newline = "`n"; Boundary = '' }
        @{ Label = 'an existing empty file'; Prefix = ''; Bom = $false; Newline = "`n"; Boundary = '' }
        @{ Label = 'an existing BOM-only file'; Prefix = ''; Bom = $true; Newline = "`n"; Boundary = '' }
        @{ Label = 'an LF file without final newline'; Prefix = "head`nnotes"; Bom = $false; Newline = "`n"; Boundary = "`n" }
        @{ Label = 'a CRLF file with BOM'; Prefix = "head`r`nnotes`r`n"; Bom = $true; Newline = "`r`n"; Boundary = '' }
    ) {
        $encoding = [Text.UTF8Encoding]::new($Bom, $true)
        $exists = $null -ne $Prefix
        if ($exists) { [IO.File]::WriteAllText($destination, $Prefix, $encoding) }
        $entry = (New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections).Entries[0]
        $expected = $Prefix + $Boundary + (@($start, 'new', 'body', $end) -join $Newline)
        [Convert]::ToHexString($entry.ManagedSection.IntendedBytes) |
            Should -BeExactly ([Convert]::ToHexString([byte[]]($encoding.GetPreamble() + $encoding.GetBytes($expected))))
        $entry.ManagedSection.CreatedByInstaller | Should -Be (-not $exists)
        $entry.ManagedSection.Merge.SeparatorBefore | Should -BeExactly $Boundary
        [Convert]::ToHexString($entry.SourceBytes) | Should -BeExactly ([Convert]::ToHexString([IO.File]::ReadAllBytes($source)))
        if ($exists) {
            $entry.ManagedSection.OriginalIdentity | Should -BeExactly (Get-ReceiptObjectIdentity -Path $destination)
            [Convert]::ToHexString([IO.File]::ReadAllBytes($destination)) |
                Should -BeExactly ([Convert]::ToHexString($entry.OriginalBytes))
        } else { Test-Path -LiteralPath $destination | Should -BeFalse }
    }

    It 'uses recorded markers and retains surrounding bytes when defaults or overrides change' {
        $block = "OLD BEGIN`r`nold`r`nOLD END"
        $encoding = [Text.UTF8Encoding]::new($true)
        [IO.File]::WriteAllText($destination, "notes`n$block`nafter", $encoding)
        $receiptPath = Write-MergeFixtureReceipt $block
        $receiptBytes = [Convert]::ToHexString([IO.File]::ReadAllBytes($receiptPath))
        $mapping.markers = @{ start = 'OVERRIDE BEGIN'; end = 'OVERRIDE END' }
        Write-MergeManifest @($mapping)
        $entry = (New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections).Entries[0]
        $entry.Action | Should -BeExactly 'UpdateManagedSection'
        $expected = "notes`nOVERRIDE BEGIN`r`nnew`r`nbody`r`nOVERRIDE END`nafter"
        [Convert]::ToHexString($entry.ManagedSection.IntendedBytes) |
            Should -BeExactly ([Convert]::ToHexString([byte[]]($encoding.GetPreamble() + $encoding.GetBytes($expected))))
        $entry.ManagedSection.Merge.Format | Should -BeExactly 'markdown'
        $entry.ManagedSection.Merge.DefaultsVersion | Should -Be 1
        [Convert]::ToHexString([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $receiptBytes
    }

    It 'repeatedly plans unchanged owned content without adding a second block' {
        $block = "$start`nnew`nbody`n$end"
        [IO.File]::WriteAllText($destination, "outside`n$block")
        $null = Write-MergeFixtureReceipt $block -Begin $start -End $end
        $receiptPath = (New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections).ReceiptPath
        $data = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        $data.files[0].merge.format = 'markdown'
        $data.files[0].merge.defaultsVersion = 1
        [IO.File]::WriteAllText($receiptPath, ($data | ConvertTo-Json -Depth 16))
        foreach ($attempt in 1..2) {
            $entry = (New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections).Entries[0]
            $entry.Action | Should -BeExactly 'Unchanged' -Because "planning attempt $attempt is read-only"
            [Text.Encoding]::UTF8.GetString($entry.ManagedSection.IntendedBytes) | Should -BeExactly "outside`n$block"
            $entry.ManagedSection.ManagedHash | Should -BeExactly $data.files[0].state
        }
    }

    It 'plans removal from <Label> without writing bytes or deleting files' -ForEach @(
        @{ Label = 'a pre-existing empty file'; Created = $false; Prefix = ''; Suffix = ''; Before = ''; After = ''; Delete = $false }
        @{ Label = 'an installer-created file'; Created = $true; Prefix = ''; Suffix = ''; Before = ''; After = ''; Delete = $true }
        @{ Label = 'a file with unrelated content'; Created = $false; Prefix = "notes`r`n"; Suffix = "`n`nafter"; Before = "`r`n"; After = "`n"; Delete = $false }
    ) {
        $block = "OLD BEGIN`nold`nOLD END"
        $original = $Prefix + $block + $Suffix
        [IO.File]::WriteAllText($destination, $original)
        $null = Write-MergeFixtureReceipt $block -Created $Created -Before $Before -After $After
        Write-MergeManifest @(@{ source = 'payload.md'; destination = 'other.md'; strategy = 'copy' })
        $removal = (New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections).ManagedSectionRemovals[0]
        $removal.Action | Should -BeExactly 'RemoveManagedSection'
        $removal.ManagedSection.RemoveDestination | Should -Be $Delete
        $expected = $Prefix.Substring(0, $Prefix.Length - $Before.Length) + $Suffix.Substring($After.Length)
        [Convert]::ToHexString($removal.ManagedSection.IntendedBytes) |
            Should -BeExactly ([Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($expected)))
        [IO.File]::ReadAllText($destination) | Should -BeExactly $original
    }

    It 'rejects <Label> even with Force' -ForEach @(
        @{ Label = 'missing markers'; Edited = 'notes'; ErrorText = '*markers are missing*' }
        @{ Label = 'duplicated markers'; Edited = "OLD BEGIN`nOLD BEGIN`nold`nOLD END"; ErrorText = '*duplicate*markers*' }
        @{ Label = 'reversed markers'; Edited = "OLD END`nold`nOLD BEGIN"; ErrorText = '*markers are reversed*' }
        @{ Label = 'modified marker'; Edited = "OLD BEGIN!`nold`nOLD END"; ErrorText = '*complete line*' }
        @{ Label = 'modified content'; Edited = "OLD BEGIN`nchanged`nOLD END"; ErrorText = '*owned content*changed*' }
        @{ Label = 'changed owned line endings'; Edited = "OLD BEGIN`r`nold`r`nOLD END"; ErrorText = '*line endings changed*' }
    ) {
        $block = "OLD BEGIN`nold`nOLD END"
        [IO.File]::WriteAllText($destination, $block)
        $null = Write-MergeFixtureReceipt $block
        [IO.File]::WriteAllText($destination, $Edited)
        { New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections -Force } | Should -Throw $ErrorText
    }

    It 'rejects byte-identical replacement with a different filesystem identity' {
        $block = "OLD BEGIN`nold`nOLD END"
        [IO.File]::WriteAllText($destination, $block)
        $null = Write-MergeFixtureReceipt $block
        [IO.File]::Move($destination, "$destination.old")
        [IO.File]::WriteAllText($destination, $block)
        { New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections -Force } | Should -Throw '*identity has changed*'
    }

    It 'rejects unmanaged markers, unsupported encodings and a foreign merge claim' {
        [IO.File]::WriteAllText($destination, "$start`nbody`n$end")
        { New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections -Force } |
            Should -Throw '*without a DeveloperEnvironment receipt*'
        [IO.File]::WriteAllText($destination, 'notes', [Text.Encoding]::Unicode)
        { New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections } | Should -Throw '*not valid UTF-8*'
        $block = "OLD BEGIN`nold`nOLD END"
        [IO.File]::WriteAllText($destination, $block)
        $null = Write-MergeFixtureReceipt $block -Id 'other.package'
        { New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections -Force } | Should -Throw '*ownership conflict*'
    }

    It 'retains mixed copy and link planning and leaves the executable planner guarded' {
        Write-MergeManifest @(
            $mapping
            @{ source = 'payload.md'; destination = 'other.md'; strategy = 'merge' }
            @{ source = 'payload.md'; destination = 'copy.md'; strategy = 'copy' }
            @{ source = 'payload.md'; destination = 'link.md'; strategy = 'copy'; installMode = 'SymbolicLink' }
        )
        $plan = New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections
        $plan.Entries.Action | Should -Be @('CreateManagedSection', 'CreateManagedSection', 'CreateCopy', 'CreateSymbolicLink')
        { New-ConfigurationPlan $repo $packageRoot Example } | Should -Throw '*schema version 2 execution is not supported*'
        { Invoke-ConfigurationTransaction -Plan $plan } | Should -Throw '*read-only configuration plan*'
        { Invoke-DurableProjectInstallation -Plan $plan } | Should -Throw '*read-only configuration plan*'
    }

    It 'rejects a case-variant tracked path when planning <Action>' -ForEach @(
        @{ Action = 'insertion'; DropMapping = $false }
        @{ Action = 'removal'; DropMapping = $true }
    ) {
        $block = "OLD BEGIN`nold`nOLD END"
        [IO.File]::WriteAllText((Join-Path $repo 'Guide.md'), $block)
        & git -C $repo add -- Guide.md
        if ($LASTEXITCODE -ne 0) { throw 'Could not stage tracked-file fixture.' }
        if ($DropMapping) {
            $null = Write-MergeFixtureReceipt $block
            Write-MergeManifest @(@{ source = 'payload.md'; destination = 'other.md'; strategy = 'copy' })
        }
        { New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections -Force } |
            Should -Throw '*tracked by Git*'
    }

    It 'resolves a shared whole-file claim by destination and type when its provider reuses the source' {
        $providerFiles = @(
            @{ source = 'payload.md'; destination = 'guide.md'; strategy = 'copy' }
            @{ source = 'payload.md'; destination = 'link.md'; strategy = 'copy'; installMode = 'SymbolicLink' }
            @{ source = 'payload.md'; destination = 'notes.md'; strategy = 'merge' }
        )
        Write-MergeManifest $providerFiles
        [IO.File]::Copy($source, $destination)
        $null = Write-MergeFixtureReceipt ([IO.File]::ReadAllText($source)) -Version 4
        $other = Join-Path $packageRoot 'Other'
        $null = New-Item -ItemType Directory -Path $other
        [IO.File]::Copy($source, (Join-Path $other 'payload.md'))
        $data = @{
            schemaVersion = 2; name = 'Other'; id = 'example.other'; description = 'Fixture'
            files = @($providerFiles[0])
        }
        [IO.File]::WriteAllText((Join-Path $other 'manifest.json'), ($data | ConvertTo-Json -Depth 10))
        $entry = (New-ConfigurationPlan $repo $packageRoot Other -PlanManagedSections).Entries[0]
        $entry.Action | Should -BeExactly 'Unchanged'
        $entry.SharedClaims.Receipt.Configuration | Should -BeExactly 'Example'
    }

    It 'retains legacy whole-file ownership without reinterpreting it as a merge' {
        [IO.File]::WriteAllText($destination, 'legacy')
        $null = Write-MergeFixtureReceipt 'legacy' -Version 4
        { New-ConfigurationPlan $repo $packageRoot Example -PlanManagedSections -Force } |
            Should -Throw '*cannot change between whole-file and managed-section*'
        Write-MergeManifest @(@{ source = 'payload.md'; destination = 'guide.md' }) -Version 1
        (New-ConfigurationPlan $repo $packageRoot Example).Entries[0].Action | Should -BeExactly 'ReplaceCopy'
    }
}
