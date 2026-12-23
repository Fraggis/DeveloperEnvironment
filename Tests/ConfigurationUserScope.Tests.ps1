#Requires -Version 7.7.1

Describe 'User-scoped configuration receipts and managed sections' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationReceipt.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationUserScope.psm1') -Force
    }
    BeforeEach {
        $case = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $configurationRoot = Join-Path $case 'packages'
        $package = Join-Path $configurationRoot 'Codex'
        $files = Join-Path $package 'Files'
        $profile = Join-Path $case 'profile'
        $local = Join-Path $case 'local'
        New-Item -ItemType Directory -Path $files, $profile, $local | Out-Null
        $script:payload = "## Codex rules`nFollow the project guidance."
        [IO.File]::WriteAllText((Join-Path $files 'AGENTS.md'), $script:payload, [Text.UTF8Encoding]::new($false))
        $manifestData = @{
            schemaVersion = 1; name = 'Codex'; description = 'Codex user rules'; scope = 'user'
            managedSection = @{ beginMarker = '<!-- BEGIN DeveloperEnvironment: Codex -->'; endMarker = '<!-- END DeveloperEnvironment: Codex -->' }
            files = @(@{ source = 'Files/AGENTS.md'; destination = '.codex/AGENTS.md' })
        }
        [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), ($manifestData | ConvertTo-Json -Depth 6))
        $script:manifest = Get-ConfigurationManifest $configurationRoot Codex
        $script:configurationRoot = $configurationRoot
        $script:profile = $profile
        $script:local = $local
        $script:destination = Join-Path $profile '.codex\AGENTS.md'
    }

    It 'stores the receipt under the configurable local app data path' {
        $receiptPath = Get-UserConfigurationReceiptPath $local Codex
        $receiptPath | Should -Match ([regex]::Escape((Join-Path $local 'DeveloperEnvironment\Receipts')))
        [IO.Path]::GetFileName($receiptPath) | Should -Match '^[0-9a-f]{64}\.json$'
    }

    It 'reports direct and mixed installations without counting dependency registrations as file changes' {
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        $previousProfile = $env:USERPROFILE
        $previousLocal = $env:LOCALAPPDATA
        try {
            $env:USERPROFILE = $profile
            $env:LOCALAPPDATA = $local
            $userInstall = @{ ConfigurationRoot = $configurationRoot; Configuration = 'Codex'; Confirm = $false }
            $preview = (Install-DEConfiguration @userInstall -WhatIf 6>&1) -join "`n"
            $preview | Should -Match 'Install \[Merge\]: AGENTS\.md'
            $preview | Should -Match 'Summary \(planned; not executed\)'
            $destination | Should -Not -Exist
            (Get-UserConfigurationReceiptPath $local Codex) | Should -Not -Exist

            $direct = (Install-DEConfiguration @userInstall 6>&1) -join "`n"
            $direct | Should -Match 'Installed:\s+1'
            $direct | Should -Not -Match '(?m)[\u251c\u2514]\u2500 User$'

            $repo = Join-Path $case 'repository'
            $app = Join-Path $configurationRoot 'App'
            New-Item -ItemType Directory -Path $repo, $app | Out-Null
            & git -C $repo init --quiet
            if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
            [IO.File]::WriteAllText((Join-Path $app 'app.txt'), 'project content')
            [IO.File]::WriteAllText((Join-Path $app 'manifest.json'),
                '{"name":"App","description":"Fixture","dependencies":[{"package":"Codex"}],"files":[{"source":"app.txt","destination":"app.txt"}]}')
            $mixedInstall = @{ ProjectPath = $repo; ConfigurationRoot = $configurationRoot; Configuration = 'App'; Confirm = $false }
            $mixed = (Install-DEConfiguration @mixedInstall 6>&1) -join "`n"
            $mixed | Should -Match '(?m)[\u251c\u2514]\u2500 Project$'
            $mixed | Should -Match '(?m)[\u251c\u2514]\u2500 User$'
            ([regex]::Matches($mixed, 'Unchanged \[Merge\]: AGENTS\.md')).Count | Should -Be 1
            $mixed | Should -Match 'Installed:\s+1'
            $mixed | Should -Match 'Unchanged:\s+1'
            $mixed | Should -Match 'Managed:\s+2'
            $mixed | Should -Not -Match 'Automatic interruption recovery is unavailable'
            Write-Information -MessageData $mixed

            [IO.File]::WriteAllText((Join-Path $files 'AGENTS.md'), 'updated guidance')
            $updated = @(Install-DEConfiguration @mixedInstall -Verbose 6>&1 4>&1)
            ($updated | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }) -join "`n" |
                Should -Match 'Update \[Merge\]: AGENTS\.md'
            ($updated -join "`n") | Should -Match 'Updated:\s+1'
            ($updated | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] }) -join "`n" |
                Should -Match 'Automatic interruption recovery is unavailable'

            Mock -ModuleName ConfigurationExecution Invoke-TransactionCheckpoint { throw 'injected project failure' }
            $failed = @(try { Install-DEConfiguration @mixedInstall 6>&1 } catch { $_.Exception.Message })
            ($failed -join "`n") | Should -Match 'injected project failure'
            ($failed -join "`n") | Should -Not -Match 'successfully|(?m)^Summary:'

            [IO.File]::WriteAllText($destination, 'externally edited')
            $failed = @(try { Install-DEConfiguration @userInstall 6>&1 } catch { $_.Exception.Message })
            ($failed -join "`n") | Should -Match 'conflict'
            ($failed -join "`n") | Should -Not -Match 'successfully|(?m)^Summary:'
        }
        finally {
            $env:USERPROFILE = $previousProfile
            $env:LOCALAPPDATA = $previousLocal
        }
    }

    It 'updates owned whole files and adds only destinations that do not already exist' {
        $manifestPath = Join-Path $package 'manifest.json'
        $manifestData.Remove('managedSection')
        [IO.File]::WriteAllText($manifestPath, ($manifestData | ConvertTo-Json -Depth 6))
        $install = @{ ConfigurationRoot = $configurationRoot; UserProfilePath = $profile
            LocalAppDataPath = $local; ExplicitInstall = $true; Confirm = $false }
        Invoke-UserConfigurationInstall @install -Manifest (Get-ConfigurationManifest $configurationRoot Codex)
        $receiptPath = Get-UserConfigurationReceiptPath $local Codex
        $receiptBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath))
        $ownedBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($destination))
        $newDestination = Join-Path $profile 'extra.md'
        [IO.File]::WriteAllText($newDestination, 'unmanaged')
        $unmanagedBefore = [Convert]::ToBase64String([IO.File]::ReadAllBytes($newDestination))
        [IO.File]::WriteAllText((Join-Path $files 'AGENTS.md'), 'updated payload')
        $manifestData.files += @{ source = 'Files/AGENTS.md'; destination = 'extra.md' }
        [IO.File]::WriteAllText($manifestPath, ($manifestData | ConvertTo-Json -Depth 6))
        $updated = Get-ConfigurationManifest $configurationRoot Codex
        { Invoke-UserConfigurationInstall @install -Manifest $updated } | Should -Throw '*not receipt-owned as a whole file*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($destination)) | Should -BeExactly $ownedBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($newDestination)) | Should -BeExactly $unmanagedBefore
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($receiptPath)) | Should -BeExactly $receiptBefore

        [IO.File]::Delete($newDestination)
        Invoke-UserConfigurationInstall @install -Manifest $updated
        [IO.File]::ReadAllText($destination) | Should -BeExactly 'updated payload'
        [IO.File]::ReadAllText($newDestination) | Should -BeExactly 'updated payload'
    }

    It 'rejects changing an existing managed section to whole-file ownership' {
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $destination)
        [IO.File]::WriteAllText($destination, 'surrounding user content')
        $install = @{ ConfigurationRoot = $configurationRoot; UserProfilePath = $profile
            LocalAppDataPath = $local; ExplicitInstall = $true; Confirm = $false }
        Invoke-UserConfigurationInstall @install -Manifest $manifest
        [IO.File]::ReadAllText($destination) | Should -Match '^surrounding user content'
        $receiptPath = Get-UserConfigurationReceiptPath $local Codex
        $before = @($destination, $receiptPath | ForEach-Object { [Convert]::ToBase64String([IO.File]::ReadAllBytes($_)) })
        $manifestData.Remove('managedSection')
        [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), ($manifestData | ConvertTo-Json -Depth 6))
        $updated = Get-ConfigurationManifest $configurationRoot Codex
        { Invoke-UserConfigurationInstall @install -Manifest $updated } | Should -Throw '*not receipt-owned as a whole file*'
        @($destination, $receiptPath | ForEach-Object { [Convert]::ToBase64String([IO.File]::ReadAllBytes($_)) }) | Should -Be $before
    }

    It 'rejects parsed v2 at the execution boundary, including through a v1 dependency' {
        $install = @{ ConfigurationRoot = $configurationRoot; UserProfilePath = $profile
            LocalAppDataPath = $local; Confirm = $false }
        Invoke-UserConfigurationInstall @install -Manifest $manifest -ExplicitInstall
        $receiptPath = Get-UserConfigurationReceiptPath $local Codex
        $before = @($destination, $receiptPath | ForEach-Object { [Convert]::ToBase64String([IO.File]::ReadAllBytes($_)) })
        $manifestData.Remove('managedSection')
        $manifestData.schemaVersion = 2
        $manifestData.id = 'example.codex'
        $manifestData.files[0].strategy = 'merge'
        [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), ($manifestData | ConvertTo-Json -Depth 6))
        $app = Join-Path $configurationRoot 'App'
        $null = New-Item -ItemType Directory -Path $app
        [IO.File]::WriteAllText((Join-Path $app 'app.txt'), 'app')
        [IO.File]::WriteAllText((Join-Path $app 'manifest.json'),
            '{"name":"App","description":"Fixture","scope":"user","dependencies":[{"package":"Codex"}],"files":[{"source":"app.txt","destination":"app.txt"}]}')
        foreach ($name in 'Codex', 'App') {
            $parsed = Get-ConfigurationManifest $configurationRoot $name
            { Invoke-UserConfigurationInstall @install -Manifest $parsed -DependentInstallations 'not-registered' } |
                Should -Throw "*Package 'Codex'*schema version 2 execution is not supported*"
        }
        @($destination, $receiptPath | ForEach-Object { [Convert]::ToBase64String([IO.File]::ReadAllBytes($_)) }) | Should -Be $before
        Test-Path -LiteralPath (Join-Path $profile 'app.txt') | Should -BeFalse
        Test-Path -LiteralPath (Get-UserConfigurationReceiptPath $local App) | Should -BeFalse
    }

    It 'creates a marked file and repeated install is byte-idempotent' {
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        $first = [IO.File]::ReadAllBytes($destination)
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($destination)) | Should -BeExactly ([Convert]::ToBase64String($first))
        $receiptPath = Get-UserConfigurationReceiptPath $local Codex
        (Read-UserConfigurationReceipt $receiptPath Codex).ExplicitInstall | Should -BeTrue
    }

    It 'appends to existing CRLF BOM content and preserves the original prefix bytes on uninstall' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        $original = [Text.UTF8Encoding]::new($true).GetBytes("User text  `r`n`r`n")
        [IO.File]::WriteAllBytes($destination, $original)
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        $installed = [Text.UTF8Encoding]::new($true, $true).GetString([IO.File]::ReadAllBytes($destination))
        $installed | Should -Match "User text  `r`n`r`n<!-- BEGIN DeveloperEnvironment: Codex -->"
        $receipt = Read-UserConfigurationReceipt (Get-UserConfigurationReceiptPath $local Codex) Codex
        Remove-UserConfigurationInstallation -Receipt $receipt -ClearExplicit -UserProfilePath $profile
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($destination)) | Should -BeExactly ([Convert]::ToBase64String($original))
    }

    It 'preserves existing non-newline-terminated bytes when uninstall removes the appended section' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        $original = [Text.UTF8Encoding]::new($false).GetBytes('user text')
        [IO.File]::WriteAllBytes($destination, $original)
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        $receipt = Read-UserConfigurationReceipt (Get-UserConfigurationReceiptPath $local Codex) Codex
        Remove-UserConfigurationInstallation -Receipt $receipt -ClearExplicit -UserProfilePath $profile
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($destination)) | Should -BeExactly ([Convert]::ToBase64String($original))
    }

    It 'preserves legacy payload BOM and CRLF selection across repeated public installations' {
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        $original = "first`nsecond`r`nthird"
        $encoding = [Text.UTF8Encoding]::new($true)
        [IO.File]::WriteAllText($destination, $original, $encoding)
        [IO.File]::WriteAllText((Join-Path $files 'AGENTS.md'), 'payload', $encoding)
        $expected = $original + "`r`n<!-- BEGIN DeveloperEnvironment: Codex -->`r`n$([char]0xFEFF)payload" +
            "`r`n<!-- END DeveloperEnvironment: Codex -->"
        $expectedHex = [Convert]::ToHexString([byte[]]($encoding.GetPreamble() + $encoding.GetBytes($expected)))

        $previousProfile = $env:USERPROFILE
        $previousLocal = $env:LOCALAPPDATA
        try {
            $env:USERPROFILE = $profile
            $env:LOCALAPPDATA = $local
            $install = @{ ConfigurationRoot = $configurationRoot; Configuration = 'Codex'; Confirm = $false }
            Install-DEConfiguration @install -InformationAction SilentlyContinue
            [Convert]::ToHexString([IO.File]::ReadAllBytes($destination)) | Should -BeExactly $expectedHex
            $identity = Get-ReceiptObjectIdentity -Path $destination
            Install-DEConfiguration @install -InformationAction SilentlyContinue
            [Convert]::ToHexString([IO.File]::ReadAllBytes($destination)) | Should -BeExactly $expectedHex
            Get-ReceiptObjectIdentity -Path $destination | Should -BeExactly $identity
        }
        finally {
            $env:USERPROFILE = $previousProfile
            $env:LOCALAPPDATA = $previousLocal
        }
    }

    It 'rejects markers without a receipt and externally modified managed content' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        [IO.File]::WriteAllText($destination, "<!-- BEGIN DeveloperEnvironment: Codex -->`nunknown`n<!-- END DeveloperEnvironment: Codex -->")
        { Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
                -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false } |
            Should -Throw '*without a DeveloperEnvironment receipt*'
        [IO.File]::Delete($destination)
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        $installed = [IO.File]::ReadAllText($destination)
        [IO.File]::WriteAllText($destination, $installed.Replace('Follow the project guidance.', 'changed'))
        { Uninstall-UserConfiguration -LocalAppDataPath $local -Configuration Codex -UserProfilePath $profile } |
            Should -Throw '*modified*'
    }

    It 'rejects duplicate, incomplete, reversed, and malformed markers' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        $begin = '<!-- BEGIN DeveloperEnvironment: Codex -->'
        $end = '<!-- END DeveloperEnvironment: Codex -->'
        foreach ($invalid in @(
            "$begin`n$begin`nbody`n$end",
            "$begin`nbody",
            "$end`nbody`n$begin",
            "prefix $begin`nbody`n$end"
        )) {
            [IO.File]::WriteAllText($destination, $invalid)
            { Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
                    -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false } |
                Should -Throw '*Managed section conflict*'
        }
    }

    It 'detects a receipt whose managed section was removed' {
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        [IO.File]::WriteAllText($destination, 'user content')
        { Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
                -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false } |
            Should -Throw '*managed section was removed or modified*'
        { Uninstall-UserConfiguration -LocalAppDataPath $local -Configuration Codex -UserProfilePath $profile } |
            Should -Throw '*managed section was removed or modified*'
    }

    It 'removes an installer-created file on uninstall but retains a pre-existing file' {
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        $receipt = Read-UserConfigurationReceipt (Get-UserConfigurationReceiptPath $local Codex) Codex
        Remove-UserConfigurationInstallation -Receipt $receipt -ClearExplicit -UserProfilePath $profile
        Test-Path -LiteralPath $destination | Should -BeFalse

        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        [IO.File]::WriteAllText($destination, 'pre-existing')
        Invoke-UserConfigurationInstall -Manifest $manifest -ConfigurationRoot $configurationRoot `
            -UserProfilePath $profile -LocalAppDataPath $local -ExplicitInstall -Confirm:$false
        $receipt = Read-UserConfigurationReceipt (Get-UserConfigurationReceiptPath $local Codex) Codex
        Remove-UserConfigurationInstallation -Receipt $receipt -ClearExplicit -UserProfilePath $profile
        Test-Path -LiteralPath $destination | Should -BeTrue
        [IO.File]::ReadAllText($destination) | Should -BeExactly 'pre-existing'
    }
}
