#Requires -Version 7.7.1

Describe 'DeveloperEnvironment module packaging and public interface' {
    BeforeAll {
        Get-Module DeveloperEnvironment, ConfigurationExecution, ConfigurationPlan,
            ConfigurationManifest, ConfigurationReceipt, ConfigurationSync |
            Remove-Module -Force -ErrorAction SilentlyContinue
        $script:sourceRoot = Split-Path -Parent $PSScriptRoot
        $script:stageParent = Join-Path $TestDrive 'curated-package-output'
        $script:stagedModuleRoot = & (Join-Path $script:sourceRoot 'Build\Build-ModulePackage.ps1') `
            -OutputDirectory $script:stageParent
        $script:manifestPath = Join-Path $script:stagedModuleRoot 'DeveloperEnvironment.psd1'
        $script:expectedCommands = @(
            'Get-DEEngineeringPreflight'
            'Install-DEConfiguration'
            'Sync-DEConfiguration'
            'Uninstall-DEConfiguration'
        )
        $script:previousPSModulePath = $env:PSModulePath
        $env:PSModulePath = $script:stageParent + [IO.Path]::PathSeparator + $env:PSModulePath
        $script:completionWorkingDirectory = Join-Path $TestDrive 'completion-working-directory'
        New-Item -ItemType Directory -Path $script:completionWorkingDirectory -Force | Out-Null

        function Get-IsolatedCompletion {
            param([string]$Line, [string]$Directory)

            Push-Location $Directory
            try {
                [Management.Automation.CommandCompletion]::CompleteInput(
                    $Line, $Line.Length, [hashtable]@{}
                ).CompletionMatches
            }
            finally { Pop-Location }
        }
    }

    AfterAll {
        Remove-Module DeveloperEnvironment -Force -ErrorAction SilentlyContinue
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationManifest,
            ConfigurationReceipt, ConfigurationSync |
            Remove-Module -Force -ErrorAction SilentlyContinue
        $env:PSModulePath = $script:previousPSModulePath
    }

    It 'validates the manifest and imports by module name from an unrelated directory' {
        $manifest = Test-ModuleManifest -Path $script:manifestPath -ErrorAction Stop
        $manifest.Name | Should -BeExactly 'DeveloperEnvironment'
        $manifest.Version | Should -Be ([version](Import-PowerShellDataFile -LiteralPath (
                    Join-Path $script:sourceRoot 'DeveloperEnvironment.psd1')).ModuleVersion)
        $manifest.PowerShellVersion | Should -Be ([version]'7.7.1')
        $manifest.PrivateData.PSData.LicenseUri |
            Should -BeExactly 'https://github.com/Fraggis/DeveloperEnvironment/blob/main/LICENSE'
        $manifest.ExportedFunctions.Keys | Sort-Object |
            Should -Be ($script:expectedCommands | Sort-Object)

        $callerDirectory = Join-Path $TestDrive 'independent-caller-directory'
        New-Item -ItemType Directory -Path $callerDirectory -Force | Out-Null
        Push-Location $callerDirectory
        try {
            $script:module = Import-Module DeveloperEnvironment -Force -PassThru -ErrorAction Stop
        }
        finally {
            Pop-Location
        }
        $script:module.Path | Should -BeExactly (Join-Path $script:stagedModuleRoot 'DeveloperEnvironment.psm1')
    }

    It 'contains only curated module runtime files and user documentation' {
        $expected = @(
            'DeveloperEnvironment.psd1'
            'DeveloperEnvironment.psm1'
            'README.md'
            'LICENSE'
            'Modules\ConfigurationExecution.psm1'
            'Modules\ConfigurationManifest.psm1'
            'Modules\ConfigurationPlan.psm1'
            'Modules\ConfigurationReceipt.psm1'
            'Modules\ConfigurationSync.psm1'
            'Modules\ConfigurationUserScope.psm1'
            'Public\Get-DEEngineeringPreflight.ps1'
            'Public\Install-DEConfiguration.ps1'
            'Public\Sync-DEConfiguration.ps1'
            'Public\Uninstall-DEConfiguration.ps1'
            'Scripts\InstallerSafety.ps1'
            'Scripts\ConfigurationPresentation.ps1'
            'Scripts\ConfigurationTransactionJournal.ps1'
            'Scripts\ProjectTransactionJournal.ps1'
            'Resources\Defaults.json'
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
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Build') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Example.Configurations') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Scripts\Install-DEConfiguration.ps1') |
            Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Scripts\Sync-AllConfigurations.ps1') |
            Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Docs\Development.md') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:stagedModuleRoot 'Resources\Defaults.json') | Should -BeTrue
        $packagedManifestModule = Import-Module `
            (Join-Path $script:stagedModuleRoot 'Modules\ConfigurationManifest.psm1') -Force -PassThru
        $v2Root = Join-Path $TestDrive 'packaged-defaults-fixture'
        $v2Package = Join-Path $v2Root 'Example'
        $null = New-Item -ItemType Directory -Path $v2Package -Force
        [IO.File]::WriteAllText((Join-Path $v2Package 'payload.md'), 'payload')
        [IO.File]::WriteAllText((Join-Path $v2Package 'manifest.json'),
            '{"schemaVersion":2,"id":"example.packaged","name":"Example","description":"Fixture","files":[{"source":"payload.md","destination":"docs/guide.md","strategy":"merge"}]}')
        try {
            $packagedManifest = Get-ConfigurationManifest -ConfigurationRoot $v2Root -Configuration Example
            $packagedManifest.Files[0].BeginMarker | Should -BeExactly '<!-- BEGIN DeveloperEnvironment: example.packaged -->'
        }
        finally { Remove-Module $packagedManifestModule -Force }
        { & (Join-Path $script:sourceRoot 'Build\Build-ModulePackage.ps1') -OutputDirectory $script:stageParent } |
            Should -Throw '*Package destination already exists*'
        { & (Join-Path $script:sourceRoot 'Build\Build-ModulePackage.ps1') `
                -OutputDirectory (Join-Path $script:sourceRoot 'package-output') } |
            Should -Throw '*outside the repository*'
        Test-Path -LiteralPath (Join-Path $script:sourceRoot 'package-output') | Should -BeFalse
        $packageText = Get-ChildItem -LiteralPath $script:stagedModuleRoot -File -Recurse |
            ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw } | Out-String
        $privacyPatterns = @(
            '(?i)[A-Z]:\\(?:Users|Development|Projects|Source|Repos|Work|Temp|Desktop|Documents)\\[^\s"''<>]+'
            '\\\\[A-Za-z0-9._-]+\\[A-Za-z0-9.$_-]+'
            '(?i)/(?:home|Users)/[A-Za-z0-9._-]+/'
            '(?i)gh[pousr]_[A-Za-z0-9]{20,}'
            '(?i)AKIA[0-9A-Z]{16}'
            '(?i)-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----'
            '(?i)Authorization:\s*Bearer\s+\S+'
        )
        foreach ($pattern in $privacyPatterns) {
            $packageText | Should -Not -Match $pattern
        }
    }

    It 'exports exactly the intended commands and isolates the sync parameter sets' {
        @($script:module.ExportedFunctions.Keys | Sort-Object) |
            Should -Be ($script:expectedCommands | Sort-Object)
        @(Get-Command -Module DeveloperEnvironment).Name | Sort-Object |
            Should -Be ($script:expectedCommands | Sort-Object)
        $script:module.ExportedAliases.Count | Should -Be 0
        $script:module.ExportedCmdlets.Count | Should -Be 0
        Get-Command Sync-AllConfigurations -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Get-Command New-ConfigurationPlan -Module DeveloperEnvironment -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
        Get-Command Invoke-ConfigurationGlobalSync -Module DeveloperEnvironment -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
        Get-Command Invoke-ConfigurationUninstall -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        $approvedVerbs = @(Get-Verb | Select-Object -ExpandProperty Verb)
        foreach ($commandName in $script:expectedCommands) {
            $verb = $commandName.Split('-', 2)[0]
            $approvedVerbs | Should -Contain $verb
        }
        (Get-Command Sync-DEConfiguration).ParameterSets.Name | Should -Be @('Project', 'Global')
        $projectSet = (Get-Command Sync-DEConfiguration).ParameterSets |
            Where-Object Name -eq 'Project'
        $globalSet = (Get-Command Sync-DEConfiguration).ParameterSets |
            Where-Object Name -eq 'Global'
        ($projectSet.Parameters | Where-Object Name -eq 'ProjectPath').Position | Should -Be 0
        ($projectSet.Parameters | Where-Object Name -eq 'ConfigurationRoot').Position | Should -Be 1
        ($projectSet.Parameters | Where-Object Name -eq 'Configuration').Position | Should -Be 2
        ($globalSet.Parameters | Where-Object Name -eq 'ProjectSearchPath').Position | Should -Be 0
        ($globalSet.Parameters | Where-Object Name -eq 'ConfigurationRoot').Position | Should -Be 1
        @($projectSet.Parameters | Where-Object Position -ge 0 | Sort-Object Position |
            ForEach-Object Name) | Should -Be @('ProjectPath', 'ConfigurationRoot', 'Configuration')
        @($globalSet.Parameters | Where-Object Position -ge 0 | Sort-Object Position |
            ForEach-Object Name) | Should -Be @('ProjectSearchPath', 'ConfigurationRoot')
        $projectSet.Parameters.Name | Should -Contain 'Direction'
        $globalSet.Parameters.Name | Should -Not -Contain 'ProjectPath'
        { Sync-DEConfiguration -ProjectPath '<project>' -ConfigurationRoot '<root>' `
                -Configuration Example -ProjectSearchPath '<search>' } |
            Should -Throw '*parameter set*'
    }

    It 'keeps internal helpers invisible to consumers in a fresh process' {
        $quotedManifest = $script:manifestPath.Replace("'", "''")
        $command = @"
`$ErrorActionPreference = 'Stop'
Import-Module '$quotedManifest' -ErrorAction Stop
`$PSModuleAutoLoadingPreference = 'None'
foreach (`$name in @('Get-DEEngineeringPreflight', 'Install-DEConfiguration', 'Sync-DEConfiguration', 'Uninstall-DEConfiguration')) {
    `$resolved = Get-Command -Name `$name -ErrorAction SilentlyContinue
    if (`$null -eq `$resolved -or `$resolved.ModuleName -ne 'DeveloperEnvironment') {
        throw "Public command not available from DeveloperEnvironment: `$name"
    }
}
foreach (`$name in @(
    'Get-GitPath', 'Test-PathIsWithinDirectory', 'Get-ExistingItem', 'Assert-SafeDestinationParent',
    'Get-MissingDirectory', 'ConvertTo-GitExcludePattern', 'Get-ManagedGitExcludeMarker',
    'Get-GitExcludeLineRecord', 'Get-ManagedGitExcludePattern', 'Remove-ManagedGitExcludePattern',
    'Test-BytesEqual', 'Invoke-ConfigurationTransaction', 'Assert-ConfigurationPlanContract',
    'Write-InstallConfigurationSummary', 'Write-ConfigurationTreeRow', 'Write-ConfigurationFileTree',
    'Assert-TransactionIgnored', 'Invoke-TransactionCheckpoint',
    'Read-TransactionStream', 'Assert-TransactionFile', 'Undo-TransactionRecord',
    'Assert-UninstallObject', 'Get-OtherWorktreeExcludePattern'
)) {
    if (Get-Command -Name `$name -ErrorAction SilentlyContinue) {
        throw "Internal helper is visible to the consumer: `$name"
    }
}
'Visibility verified'
"@
        $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $display = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -OutputFormat Text `
            -EncodedCommand $encodedCommand 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $display
        $display.Trim() | Should -BeExactly 'Visibility verified'
    }

    It 'provides help and examples for every exported command' {
        $requiredParameters = @{
            'Get-DEEngineeringPreflight' = @{ SourceRevision = 'explicit pin'; Portable = 'allowlisted' }
            'Install-DEConfiguration' = @{
                ProjectPath = 'worktree root'
                ConfigurationRoot = 'configuration packages'
                Configuration = 'Tab completion'
                Force = 'regular file'
            }
            'Sync-DEConfiguration' = @{
                ProjectPath = 'selects project scope'
                ConfigurationRoot = 'filesystem identity'
                Configuration = 'bidirectional'
                ProjectSearchPath = 'linked worktrees'
                ExcludePath = 'omitted'
                Direction = 'ToSource'
                PassThru = 'structured'
            }
            'Uninstall-DEConfiguration' = @{
                ProjectPath = 'worktree root'
                Configuration = 'Omit this parameter'
                OrphanedProjectPath = 'former checkout root'
                ConfirmDeletedProject = 'deleted and not relocated'
                RecoverUserDependencyTransaction = 'recover the interrupted receipt replacement'
            }
        }
        $expectedHelpDetails = @{
            'Get-DEEngineeringPreflight' = @('receipt discovery', 'installer planning')
            'Install-DEConfiguration' = @(
                'dependency graph', 'destination', 'transaction', 'symbolic links', 'v5 receipts', 'v4-only worktrees'
            )
            'Sync-DEConfiguration' = @(
                'Project parameter set', 'Global parameter set', 'bidirectionally',
                'conflict', 'structured plan/result'
            )
            'Uninstall-DEConfiguration' = @(
                'all configurations', 'shared claims', 'transaction', 'package repository is not required'
            )
        }
        foreach ($commandName in $script:expectedCommands) {
            $help = Get-Help -Name $commandName -Full
            $renderedHelp = $help | Out-String
            $normalizedHelp = $renderedHelp -replace '\s+', ' '
            $help.Synopsis | Should -Not -BeNullOrEmpty
            $help.Description.Text | Should -Not -BeNullOrEmpty
            $help.Examples.Example.Count | Should -BeGreaterThan 0
            $normalizedHelp | Should -Match 'https://github\.com/Fraggis/DeveloperEnvironment/blob/main/Docs/'
            foreach ($detail in $expectedHelpDetails[$commandName]) {
                $normalizedHelp | Should -Match ([regex]::Escape($detail))
            }
            foreach ($parameterName in $requiredParameters[$commandName].Keys) {
                @($help.Parameters.Parameter.Name) | Should -Contain $parameterName
                $parameterHelp = @($help.Parameters.Parameter |
                    Where-Object Name -eq $parameterName)[0]
                (($parameterHelp.Description.Text -join ' ') -replace '\s+', ' ') |
                    Should -Match ([regex]::Escape($requiredParameters[$commandName][$parameterName]))
            }
        }
        (Get-Help Sync-DEConfiguration -Full | Out-String) | Should -Not -Match 'Sync-AllConfigurations'
        ((Get-Help Uninstall-DEConfiguration -Full | Out-String) -replace '\s+', ' ') |
            Should -Match 'Omit this parameter to uninstall all configurations'
    }

    It 'completes install names from the bound root and uninstall names from project receipts' {
        if (-not $IsWindows) {
            Set-ItResult -Skipped -Because 'Receipt-backed completion requires Windows filesystem identities.'
            return
        }
        $caseRoot = Join-Path $TestDrive 'completion-context'
        $project = Join-Path $caseRoot 'project'
        $firstRoot = Join-Path $caseRoot 'first-configurations'
        $secondRoot = Join-Path $caseRoot 'second-configurations'
        $firstPackage = Join-Path $firstRoot 'example'
        $secondPackage = Join-Path $secondRoot 'other'
        New-Item -ItemType Directory -Path (Join-Path $firstPackage 'Files') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $secondPackage 'Files') -Force | Out-Null
        New-Item -ItemType Directory -Path $project -Force | Out-Null
        & git init --quiet -- $project
        if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
        [IO.File]::WriteAllText((Join-Path $firstPackage 'Files\settings.json'), '{}')
        [IO.File]::WriteAllText((Join-Path $firstPackage 'manifest.json'), '{"name":"Example","description":"Example"}')
        [IO.File]::WriteAllText((Join-Path $secondPackage 'Files\other.json'), '{}')
        [IO.File]::WriteAllText((Join-Path $secondPackage 'manifest.json'), '{"name":"Other","description":"Other"}')

        $before = Get-ChildItem -LiteralPath $project -Force -Recurse | Measure-Object | Select-Object -ExpandProperty Count
        $line = "Install-DEConfiguration -ProjectPath '$project' -ConfigurationRoot '$firstRoot' -Configuration Ex"
        $installMatches = Get-IsolatedCompletion -Line $line -Directory $script:completionWorkingDirectory
        @($installMatches.CompletionText) | Should -Contain 'Example'
        @($installMatches.CompletionText) | Should -Not -Contain 'Other'
        $missingRoot = Join-Path $caseRoot 'missing'
        $line = "Install-DEConfiguration -ConfigurationRoot '$missingRoot' -Configuration E"
        $missingMatches = Get-IsolatedCompletion -Line $line -Directory $script:completionWorkingDirectory
        @($missingMatches) | Should -BeNullOrEmpty
        $after = Get-ChildItem -LiteralPath $project -Force -Recurse | Measure-Object | Select-Object -ExpandProperty Count
        $after | Should -Be $before

        Install-DEConfiguration -ProjectPath $project -ConfigurationRoot $firstRoot `
            -Configuration Example -Confirm:$false 6>$null
        $line = "Uninstall-DEConfiguration -ProjectPath '$project' -Configuration Ex"
        $uninstallMatches = Get-IsolatedCompletion -Line $line -Directory $script:completionWorkingDirectory
        @($uninstallMatches.CompletionText) | Should -Be @('Example')
        $line = "Uninstall-DEConfiguration -ProjectPath '$caseRoot' -Configuration E"
        $invalidMatches = Get-IsolatedCompletion -Line $line -Directory $script:completionWorkingDirectory
        @($invalidMatches) | Should -BeNullOrEmpty
    }

    It 'completes only synchronizable project installations using bound sync context without modifying state' {
        if (-not $IsWindows) {
            Set-ItResult -Skipped -Because 'Receipt-backed completion requires Windows filesystem identities.'
            return
        }
        $caseRoot = Join-Path $TestDrive 'sync completion with spaces'
        $project = Join-Path $caseRoot 'project'
        $configurationRoot = Join-Path $caseRoot 'configurations'
        $foreignRoot = Join-Path $caseRoot 'foreign-configurations'
        $otherProject = Join-Path $caseRoot 'other-project'
        foreach ($repository in @($project, $otherProject)) {
            New-Item -ItemType Directory -Path $repository -Force | Out-Null
            & git init --quiet -- $repository
            if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
        }
        foreach ($name in @('Example', 'Extra', 'Available', 'Foreign')) {
            $root = if ($name -eq 'Foreign') { $foreignRoot } else { $configurationRoot }
            $package = Join-Path $root $name
            New-Item -ItemType Directory -Path (Join-Path $package 'Files') -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $package "Files\$name.txt"), 'baseline')
            [IO.File]::WriteAllText((Join-Path $package 'manifest.json'),
                (@{ name = $name; description = $name } | ConvertTo-Json))
            if ($name -ne 'Available') {
                Install-DEConfiguration $project $root $name -Confirm:$false 6>$null
            }
        }
        function Get-CompletionState {
            @(Get-ChildItem -LiteralPath $caseRoot -Force -Recurse | Sort-Object FullName | ForEach-Object {
                $relative = [IO.Path]::GetRelativePath($caseRoot, $_.FullName)
                if ($_.PSIsContainer) { "$relative|Directory" }
                else { "$relative|$((Get-FileHash -LiteralPath $_.FullName).Hash)|$($_.LastWriteTimeUtc.Ticks)" }
            })
        }
        function Assert-SyncCompletion {
            param(
                [string]$Line,
                [string[]]$Expected = @(),
                [string]$Directory = $script:completionWorkingDirectory
            )

            $before = Get-CompletionState
            $completionMatches = Get-IsolatedCompletion -Line $Line -Directory $Directory 2>&1
            $completionErrors = @($completionMatches | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
            $completionErrors | Should -BeNullOrEmpty
            @($completionMatches | ForEach-Object CompletionText) |
                Should -Be $Expected
            Get-CompletionState | Should -Be $before
        }

        $context = "Sync-DEConfiguration -ProjectPath '$project' -ConfigurationRoot '$configurationRoot'"
        Assert-SyncCompletion "$context -Configuration Ex" @('Example', 'Extra')
        Assert-SyncCompletion "$context -Configuration exa" @('Example')
        Assert-SyncCompletion "$context -Configuration Av"
        Assert-SyncCompletion "$context -Configuration Fo"
        Assert-SyncCompletion "Sync-DEConfiguration -ProjectPath '$project' -ConfigurationRoot '$foreignRoot' -Configuration Fo" @('Foreign')
        Assert-SyncCompletion "Sync-DEConfiguration -ProjectPath '$otherProject' -ConfigurationRoot '$configurationRoot' -Configuration Ex"
        Assert-SyncCompletion "Sync-DEConfiguration -ProjectPath '.\project' -ConfigurationRoot '.\configurations' -Configuration Ex" @('Example', 'Extra') -Directory $caseRoot
        Assert-SyncCompletion "Sync-DEConfiguration '.\project' '.\configurations' -Configuration Ex" @('Example', 'Extra') -Directory $caseRoot

        foreach ($line in @(
            'Sync-DEConfiguration -Configuration Ex'
            "Sync-DEConfiguration -ProjectPath '$project' -Configuration Ex"
            "Sync-DEConfiguration -ConfigurationRoot '$configurationRoot' -Configuration Ex"
            "Sync-DEConfiguration -ProjectPath '$caseRoot' -ConfigurationRoot '$configurationRoot' -Configuration Ex"
            "Sync-DEConfiguration -ProjectPath '$project' -ConfigurationRoot '$caseRoot\missing' -Configuration Ex"
            "Sync-DEConfiguration -ProjectPath '$caseRoot\missing' -ConfigurationRoot '$configurationRoot' -Configuration Ex"
            "Sync-DEConfiguration -ProjectPath '' -ConfigurationRoot '$configurationRoot' -Configuration Ex"
            "Sync-DEConfiguration -ProjectPath '$project' -ConfigurationRoot '' -Configuration Ex"
            "Sync-DEConfiguration -ProjectSearchPath '$project' -ConfigurationRoot '$configurationRoot' -Configuration Ex"
            "$context -Direction All -Configuration Ex"
            "$context -PassThru -Configuration Ex"
            "$context -ExcludePath '$otherProject' -Configuration Ex"
        )) {
            Assert-SyncCompletion $line
        }
        (Get-Command Sync-DEConfiguration).ParameterSets |
            Where-Object Name -eq Global | ForEach-Object { $_.Parameters.Name } |
            Should -Not -Contain 'Configuration'

        [IO.File]::WriteAllText((Join-Path $project 'Extra.txt'), 'project edit')
        Assert-SyncCompletion "$context -Configuration Ex" @('Example', 'Extra')
        [IO.File]::WriteAllText((Join-Path $configurationRoot 'Extra\Files\Extra.txt'), 'different source edit')
        Assert-SyncCompletion "$context -Configuration Ex" @('Example')
        [IO.File]::Delete((Join-Path $configurationRoot 'Example\Files\Example.txt'))
        Assert-SyncCompletion "$context -Configuration Ex"
        [IO.File]::WriteAllText((Join-Path $configurationRoot 'Example\Files\Example.txt'), 'baseline')
        [IO.File]::WriteAllText((Join-Path $configurationRoot 'Example\manifest.json'),
            '{"name":"Example","description":"Example","include":[],"links":["**/*"]}')
        Assert-SyncCompletion "$context -Configuration Ex"
        [IO.File]::WriteAllText((Join-Path $configurationRoot 'Example\manifest.json'), '{')
        Assert-SyncCompletion "$context -Configuration Ex"
        [IO.File]::WriteAllText((Join-Path $project '.git\developer-environment\receipts\invalid.json'), '{')
        Assert-SyncCompletion "$context -Configuration Ex"
    }

    It 'runs installed public commands from the staged package' {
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

        Install-DEConfiguration $project $configurationRoot Example -WhatIf -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeFalse
        Install-DEConfiguration $project $configurationRoot Example -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeTrue
        Sync-DEConfiguration $project $configurationRoot Example -WhatIf -Confirm:$false 6>$null
        $globalResult = Sync-DEConfiguration @($project) $configurationRoot `
            -WhatIf -PassThru -Confirm:$false 6>$null
        $globalResult.Status | Should -Be 'NoChanges'
        Uninstall-DEConfiguration -ProjectPath $project -WhatIf -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeTrue
        Uninstall-DEConfiguration -ProjectPath $project -Confirm:$false 6>$null
        Test-Path -LiteralPath $destination | Should -BeFalse
    }

    It 'preserves installation display and pipeline behavior with <Mode>' -ForEach @(
        @{ Mode = 'default output'; Options = ''; Visible = $true; Redirected = $false }
        @{ Mode = 'SilentlyContinue'; Options = '-InformationAction SilentlyContinue'; Visible = $false; Redirected = $false }
        @{ Mode = 'stream redirection'; Options = ''; Visible = $false; Redirected = $true }
        @{ Mode = 'SilentlyContinue and redirection'; Options = '-InformationAction SilentlyContinue'; Visible = $false; Redirected = $true }
    ) {
        $caseRoot = Join-Path $TestDrive $Mode
        $project = Join-Path $caseRoot 'project'
        $configurationRoot = Join-Path $caseRoot 'packages'
        $files = Join-Path $configurationRoot 'example\Files'
        $logPath = Join-Path $caseRoot 'installation.log'
        $null = New-Item -ItemType Directory -Path $project, $files -Force
        & git init --quiet -- $project
        if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
        [IO.File]::WriteAllText((Join-Path $files 'settings.json'), '{}')
        [IO.File]::WriteAllText((Join-Path $configurationRoot 'example\manifest.json'),
            '{"name":"Example","description":"Output test"}')
        $quotedManifest = $script:manifestPath.Replace("'", "''")
        $quotedProject = $project.Replace("'", "''")
        $quotedRoot = $configurationRoot.Replace("'", "''")
        $redirection = if ($Redirected) { "6> '$($logPath.Replace("'", "''"))'" } else { '' }
        $command = @"
`$ErrorActionPreference = 'Stop'
Import-Module '$quotedManifest' -Force
`$result = @(Install-DEConfiguration '$quotedProject' '$quotedRoot' Example -Confirm:`$false $Options $redirection)
Write-Output ('SuccessCount:' + `$result.Count)
"@
        $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $display = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encodedCommand 2>&1 |
            Out-String
        if ($LASTEXITCODE -ne 0) { throw "Installation subprocess failed: $display" }
        $display | Should -Match 'SuccessCount:0'
        if ($Visible) {
            $display | Should -Match 'Configuration:\s+Example'
            $display | Should -Match 'Summary:'
        }
        else {
            $display.Trim() | Should -BeExactly 'SuccessCount:0'
        }
        if ($Redirected) {
            $log = Get-Content -LiteralPath $logPath -Raw
            $log | Should -Match 'Configuration:\s+Example'
            $log | Should -Match 'Summary:'
        }
        Test-Path -LiteralPath (Join-Path $project 'settings.json') | Should -BeTrue
    }

    It 'removes cleanly without retaining public commands or implementation modules' {
        Remove-Module DeveloperEnvironment -Force
        Get-Module DeveloperEnvironment | Should -BeNullOrEmpty
        Get-Module ConfigurationExecution, ConfigurationPlan, ConfigurationManifest,
            ConfigurationReceipt, ConfigurationSync |
            Should -BeNullOrEmpty
    }
}
