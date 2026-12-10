#Requires -Version 7.1

Describe 'DeveloperEnvironment module packaging' {
    BeforeAll {
        Get-Module DeveloperEnvironment, ConfigurationExecution, ConfigurationPlan,
            ConfigurationManifest, ConfigurationReceipt, ConfigurationSync |
            Remove-Module -Force
        $script:sourceRoot = Split-Path -Parent $PSScriptRoot
        $script:stageParent = Join-Path $TestDrive 'curated-package-output'
        $script:stagedModuleRoot = Join-Path $script:stageParent 'DeveloperEnvironment'
        $script:packageBuilder = Join-Path $script:sourceRoot 'Build\Build-ModulePackage.ps1'
        $script:stagedModuleRoot = & $script:packageBuilder -OutputDirectory $script:stageParent
        $script:manifestPath = Join-Path $script:stagedModuleRoot 'DeveloperEnvironment.psd1'
        $script:wrapperDirectory = Join-Path $script:stagedModuleRoot 'Scripts'
        $script:expectedCommands = @(
            'Install-Configuration'
            'Sync-Configuration'
            'Sync-AllConfigurations'
            'Uninstall-Configuration'
        )
    }

    AfterAll {
        Remove-Module DeveloperEnvironment -Force -ErrorAction SilentlyContinue
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationManifest,
            ConfigurationReceipt, ConfigurationSync |
            Remove-Module -Force -ErrorAction SilentlyContinue
    }

    It 'passes Test-ModuleManifest and imports from a different caller directory' {
        $manifest = Test-ModuleManifest -Path $script:manifestPath -ErrorAction Stop
        $manifest.Name | Should -BeExactly 'DeveloperEnvironment'
        $manifest.Version | Should -Be ([version]'1.0.0')
        $manifest.Guid | Should -Be ([guid]'a4d66c80-9f4b-4c8d-92a1-0f170e9fcfa7')
        $manifest.PowerShellVersion | Should -Be ([version]'7.1')
        $manifest.Description | Should -Match 'configuration packages'
        $manifest.ExportedFunctions.Keys | Sort-Object |
            Should -Be ($script:expectedCommands | Sort-Object)

        $callerDirectory = Join-Path $TestDrive 'independent-caller-directory'
        New-Item -ItemType Directory -Path $callerDirectory -Force | Out-Null
        Push-Location $callerDirectory
        try {
            $script:module = Import-Module $script:manifestPath -Force -PassThru -ErrorAction Stop
        }
        finally {
            Pop-Location
        }

        $script:module.Path | Should -BeExactly (Join-Path $script:stagedModuleRoot 'DeveloperEnvironment.psm1')
    }

    It 'contains only curated runtime and user-documentation files' {
        $expected = @(
            'DeveloperEnvironment.psd1'
            'DeveloperEnvironment.psm1'
            'README.md'
            'Modules\ConfigurationExecution.psm1'
            'Modules\ConfigurationManifest.psm1'
            'Modules\ConfigurationPlan.psm1'
            'Modules\ConfigurationReceipt.psm1'
            'Modules\ConfigurationSync.psm1'
            'Scripts\Install-Configuration.ps1'
            'Scripts\InstallerSafety.ps1'
            'Scripts\Sync-AllConfigurations.ps1'
            'Scripts\Sync-Configuration.ps1'
            'Scripts\Uninstall-Configuration.ps1'
            'Docs\CommandReference.md'
            'Docs\ConfigurationManifest.md'
            'Docs\DependenciesAndSharedOwnership.md'
            'Docs\GlobalSynchronization.md'
            'Docs\InstallationAndReceipts.md'
            'Docs\PerProjectSynchronization.md'
            'Docs\ReceiptCompatibility.md'
        )
        $actual = @(
            Get-ChildItem -LiteralPath $script:stagedModuleRoot -File -Recurse |
                ForEach-Object { [IO.Path]::GetRelativePath($script:stagedModuleRoot, $_.FullName) } |
                Sort-Object
        )
        $actual | Should -Be ($expected | Sort-Object)
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Tests') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot '.git') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Build') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Docs\Development.md') | Should -BeFalse
        { & $script:packageBuilder -OutputDirectory $script:stageParent } |
            Should -Throw '*Package destination already exists*'
        { & $script:packageBuilder -OutputDirectory (Join-Path $script:sourceRoot 'package-output') } |
            Should -Throw '*outside the repository*'
        Test-Path -LiteralPath (Join-Path $script:sourceRoot 'package-output') | Should -BeFalse
    }

    It 'exports only the four public commands and no implementation helpers' {
        @($script:module.ExportedFunctions.Keys | Sort-Object) |
            Should -Be ($script:expectedCommands | Sort-Object)
        @(Get-Command -Module DeveloperEnvironment).Name | Sort-Object |
            Should -Be ($script:expectedCommands | Sort-Object)
        $script:module.ExportedAliases.Count | Should -Be 0
        $script:module.ExportedCmdlets.Count | Should -Be 0
        Get-Command -Name New-ConfigurationPlan -Module DeveloperEnvironment -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
        Get-Command -Name Invoke-ConfigurationPlan -Module DeveloperEnvironment -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
        Get-Command -Name Invoke-ConfigurationGlobalSync -Module DeveloperEnvironment -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
        foreach ($implementationCommand in @(
            'New-ConfigurationPlan'
            'Invoke-ConfigurationPlan'
            'Invoke-ConfigurationSync'
            'Invoke-ConfigurationGlobalSync'
            'Invoke-ConfigurationUninstall'
        )) {
            Get-Command -Name $implementationCommand -ErrorAction SilentlyContinue |
                Should -BeNullOrEmpty
        }
    }

    It 'provides detailed comment-based help, parameter documentation, and examples for every command' {
        $requiredParameters = @{
            'Install-Configuration' = @('ProjectPath', 'ConfigurationRoot', 'Configuration', 'Force', 'WhatIf', 'Confirm')
            'Sync-Configuration' = @('ProjectPath', 'ConfigurationRoot', 'Configuration', 'WhatIf', 'Confirm')
            'Sync-AllConfigurations' = @(
                'ConfigurationRoot', 'ProjectSearchPath', 'ExcludePath', 'Direction', 'PassThru', 'WhatIf', 'Confirm'
            )
            'Uninstall-Configuration' = @('ProjectPath', 'Configuration', 'WhatIf', 'Confirm')
        }

        foreach ($commandName in $script:expectedCommands) {
            $help = Get-Help -Name $commandName -Full
            $detailedHelp = Get-Help -Name $commandName -Detailed
            $exampleHelp = Get-Help -Name $commandName -Examples
            $renderedHelp = $help | Out-String
            $help.Synopsis | Should -Not -BeNullOrEmpty
            $help.Description.Text | Should -Not -BeNullOrEmpty
            $help.Description.Text | Should -Match '__AllParameterSets'
            $detailedHelp.Synopsis | Should -Not -BeNullOrEmpty
            $help.Examples.Example.Count | Should -BeGreaterThan 0
            $exampleHelp.Examples.Example.Count | Should -BeGreaterThan 0
            $renderedHelp | Should -Match 'https://github\.com/Fraggis/DeveloperEnvironment/blob/main/Docs/'
            $renderedHelp | Should -Not -Match '\.\./Docs/'
            $documentedParameters = @($help.Parameters.Parameter.Name)
            foreach ($parameterName in $requiredParameters[$commandName]) {
                $documentedParameters | Should -Contain $parameterName
                $parameterHelp = @($help.Parameters.Parameter | Where-Object Name -eq $parameterName)
                $parameterHelp.Count | Should -Be 1
                $parameterHelp[0].Description.Text | Should -Not -BeNullOrEmpty
            }
        }

        $syncOutputType = (Get-Command Sync-AllConfigurations -Module DeveloperEnvironment).OutputType.Name
        $syncOutputType | Should -Contain 'System.Management.Automation.PSObject'
        $wrapperHelp = Get-Help -Name (Join-Path $script:wrapperDirectory 'Install-Configuration.ps1') -Full
        $wrapperHelp.Synopsis | Should -Not -BeNullOrEmpty
        $wrapperHelp.Examples.Example.Count | Should -BeGreaterThan 0
        ($wrapperHelp | Out-String) | Should -Match 'https://github\.com/Fraggis/DeveloperEnvironment/blob/main/Docs/'
        foreach ($scriptName in @(
            'Install-Configuration.ps1'
            'Sync-Configuration.ps1'
            'Sync-AllConfigurations.ps1'
            'Uninstall-Configuration.ps1'
        )) {
            $scriptHelp = Get-Help -Name (Join-Path $script:wrapperDirectory $scriptName) -Full
            $scriptHelp.Synopsis | Should -Not -BeNullOrEmpty
            $scriptHelp.Examples.Example.Count | Should -BeGreaterThan 0
            ($scriptHelp | Out-String) | Should -Match 'https://github\.com/Fraggis/DeveloperEnvironment/blob/main/Docs/'
        }
    }

    It 'runs all public operations after import and keeps WhatIf non-mutating' {
        if (-not $IsWindows) {
            Set-ItResult -Skipped -Because 'Configuration operations require Windows filesystem identities.'
            return
        }

        $caseRoot = Join-Path $TestDrive 'module invocation with spaces'
        $project = Join-Path $caseRoot 'project'
        $configurationRoot = Join-Path $caseRoot 'packages'
        $package = Join-Path $configurationRoot 'example'
        $files = Join-Path $package 'Files'
        New-Item -ItemType Directory -Path $project -Force | Out-Null
        New-Item -ItemType Directory -Path $files -Force | Out-Null
        & git init --quiet -- $project
        if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
        [IO.File]::WriteAllText((Join-Path $files 'settings.json'), '{"editor":"module-test"}')
        [IO.File]::WriteAllText(
            (Join-Path $package 'manifest.json'),
            '{"name":"Example","description":"Module import test"}'
        )
        $destination = Join-Path $project 'settings.json'

        Install-Configuration -ProjectPath $project -ConfigurationRoot $configurationRoot `
            -Configuration Example -WhatIf -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeFalse

        $installWrapper = Join-Path $script:wrapperDirectory 'Install-Configuration.ps1'
        & $installWrapper -ProjectPath $project -ConfigurationRoot $configurationRoot `
            -Configuration Example -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeTrue

        $syncWrapper = Join-Path $script:wrapperDirectory 'Sync-Configuration.ps1'
        & $syncWrapper -ProjectPath $project -ConfigurationRoot $configurationRoot `
            -Configuration Example -WhatIf -Confirm:$false 6>$null
        $globalWrapper = Join-Path $script:wrapperDirectory 'Sync-AllConfigurations.ps1'
        $globalResult = & $globalWrapper -ConfigurationRoot $configurationRoot `
            -ProjectSearchPath @($project) -WhatIf -PassThru -Confirm:$false 6>$null
        $globalResult.Status | Should -Be 'NoChanges'

        $uninstallWrapper = Join-Path $script:wrapperDirectory 'Uninstall-Configuration.ps1'
        & $uninstallWrapper -ProjectPath $project -Configuration Example -WhatIf -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeTrue
        & $uninstallWrapper -ProjectPath $project -Configuration Example -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeFalse
    }

    It 'removes cleanly without retaining public commands or implementation modules' {
        Remove-Module DeveloperEnvironment -Force
        Get-Command -Module DeveloperEnvironment -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationManifest,
            ConfigurationReceipt, ConfigurationSync |
            Should -BeNullOrEmpty
    }
}
