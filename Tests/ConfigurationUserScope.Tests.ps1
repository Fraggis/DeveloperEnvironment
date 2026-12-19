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
