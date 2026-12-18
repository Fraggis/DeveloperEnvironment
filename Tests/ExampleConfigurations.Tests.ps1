#Requires -Version 7.7.1

Describe 'Example configuration collection' {
    BeforeAll {
        Get-Module DeveloperEnvironment, ConfigurationManifest | Remove-Module -Force -ErrorAction SilentlyContinue
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        $script:suite = Initialize-InstallerTestSuite -TestDrive $TestDrive
        $script:examples = Join-Path $PSScriptRoot '..\Example.Configurations'
        $script:sharedFile = '.github\instructions\testing.instructions.md'

        function Initialize-ExampleProject {
            param([string]$Name)
            $path = Join-Path $script:projects $Name
            New-Item -ItemType Directory -Path $path -Force | Out-Null
            & git init --quiet -- $path
            if ($LASTEXITCODE -ne 0) { throw 'git init failed' }
            return $path
        }

        function Install-Example {
            param([string]$Project, [string]$Name)
            DeveloperEnvironment\Install-DEConfiguration -ProjectPath $Project -ConfigurationRoot $script:root `
                -Configuration $Name -Confirm:$false 6>$null
        }
    }

    BeforeEach {
        $fixture = Initialize-TestRepositoryFixture -TestDrive $TestDrive
        $script:caseDirectory = $fixture.CaseDirectory
        $script:previousUserProfile = $env:USERPROFILE
        $script:previousLocalAppData = $env:LOCALAPPDATA
        $env:USERPROFILE = Join-Path $caseDirectory 'user-profile'
        $env:LOCALAPPDATA = Join-Path $caseDirectory 'local-app-data'
        New-Item -ItemType Directory -Path $env:USERPROFILE, $env:LOCALAPPDATA | Out-Null
        $script:root = Join-Path $caseDirectory 'configurations'
        $script:projects = Join-Path $caseDirectory 'projects'
        Copy-Item -LiteralPath $script:examples -Destination $script:root -Recurse -Force
        New-Item -ItemType Directory -Path $script:projects | Out-Null
    }

    AfterEach {
        $env:USERPROFILE = $script:previousUserProfile
        $env:LOCALAPPDATA = $script:previousLocalAppData
        Complete-TestRepositoryFixture -CaseDirectory $caseDirectory
    }
    AfterAll {
        Complete-InstallerTestSuite -Suite $script:suite
        Get-Module DeveloperEnvironment, ConfigurationManifest | Remove-Module -Force -ErrorAction SilentlyContinue
    }

    It 'discovers and validates every package and its source files' {
        $names = @(Get-ConfigurationManifestName -ConfigurationRoot $root)
        $names | Should -Be @('CMake', 'Codex', 'Cpp', 'OpenSource', 'PowerShell', 'SampleProject')
        $catalog = Get-ConfigurationPackageCatalog -ConfigurationRoot $root
        foreach ($name in $names) {
            $package = $catalog[$name]
            $package.Files.Count | Should -BeGreaterThan 0
            foreach ($file in $package.Files) {
                Test-Path -LiteralPath $file.SourcePath -PathType Leaf | Should -BeTrue
            }
            { Get-ConfigurationManifest -ConfigurationRoot $root -Configuration $name } | Should -Not -Throw
        }
    }

    It 'composes independent packages and preserves a project dependency until its final owner is removed' {
        $cpp = Initialize-ExampleProject 'unregistered-cpp-project'
        $cmake = Initialize-ExampleProject 'unregistered-cmake-project'
        $calculator = Initialize-ExampleProject 'calculator'
        $powershell = Initialize-ExampleProject 'powershell-project'
        $dependencyOnly = Initialize-ExampleProject 'calculator-dependency-only'
        Install-Example $cpp OpenSource
        Install-Example $cpp Cpp
        Install-Example $cmake OpenSource
        Install-Example $cmake CMake
        Install-Example $calculator OpenSource
        Install-Example $calculator Cpp
        Install-Example $calculator SampleProject
        Install-Example $powershell PowerShell
        Install-Example $dependencyOnly SampleProject

        Test-Path -LiteralPath (Join-Path $cpp $sharedFile) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $cpp '.vscode\cpp.code-snippets') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $cmake $sharedFile) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $cmake '.vscode\cmake.code-snippets') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $powershell '.vscode\powershell.code-snippets') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $calculator '.github\instructions\calculator.instructions.md') |
            Should -BeTrue
        Test-Path -LiteralPath (Join-Path $dependencyOnly $sharedFile) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $dependencyOnly '.github\instructions\collaboration.instructions.md') |
            Should -BeFalse

        DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $calculator -Configuration OpenSource `
            -Confirm:$false 6>$null
        Test-Path -LiteralPath (Join-Path $calculator $sharedFile) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $calculator '.github\instructions\collaboration.instructions.md') |
            Should -BeFalse
        DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $calculator -Configuration SampleProject `
            -Confirm:$false 6>$null
        Test-Path -LiteralPath (Join-Path $calculator $sharedFile) | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $calculator '.vscode\cpp.code-snippets') | Should -BeTrue

        foreach ($project in $cpp, $cmake, $calculator, $powershell, $dependencyOnly) {
            DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $project -Confirm:$false 6>$null
            $remaining = @(Get-ChildItem -LiteralPath $project -Force | Where-Object Name -ne '.git')
            @($remaining | Where-Object { -not $_.PSIsContainer }).Count | Should -Be 0
            @($remaining | Where-Object PSIsContainer |
                Get-ChildItem -Recurse -Force -File).Count | Should -Be 0
        }
    }

    It 'synchronizes project and global copies and blocks divergent edits without losing them' {
        $first = Initialize-ExampleProject 'first'
        $second = Initialize-ExampleProject 'second'
        Install-Example $first OpenSource
        Install-Example $second OpenSource
        $source = Join-Path $root "OpenSource\Files\$sharedFile"
        $firstFile = Join-Path $first $sharedFile
        $secondFile = Join-Path $second $sharedFile

        [IO.File]::AppendAllText($firstFile, "`nProject edit`n")
        DeveloperEnvironment\Sync-DEConfiguration -ProjectPath $first -ConfigurationRoot $root `
            -Configuration OpenSource -Confirm:$false 6>$null
        [IO.File]::ReadAllText($source) | Should -Match 'Project edit'
        $result = DeveloperEnvironment\Sync-DEConfiguration -ProjectSearchPath $projects -ConfigurationRoot $root `
            -Direction ToDestinations -PassThru -Confirm:$false 6>$null
        $result.Conflicts.Count | Should -Be 0
        [IO.File]::ReadAllText($secondFile) | Should -BeExactly ([IO.File]::ReadAllText($source))

        [IO.File]::AppendAllText($source, "`nSource edit`n")
        [IO.File]::AppendAllText($secondFile, "`nDifferent project edit`n")
        $sourceBefore = [IO.File]::ReadAllText($source)
        $projectBefore = [IO.File]::ReadAllText($secondFile)
        { DeveloperEnvironment\Sync-DEConfiguration -ProjectSearchPath $projects -ConfigurationRoot $root `
                -Direction ToDestinations -PassThru -Confirm:$false 6>$null } |
            Should -Throw '*Global synchronization is blocked*'
        [IO.File]::ReadAllText($source) | Should -BeExactly $sourceBefore
        [IO.File]::ReadAllText($secondFile) | Should -BeExactly $projectBefore
        { DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $second -Configuration OpenSource `
                -Confirm:$false 6>$null } | Should -Throw '*has changed*'
        [IO.File]::ReadAllText($secondFile) | Should -BeExactly $projectBefore
    }

    It 'shares one dependency-held user Codex installation across projects and preserves explicit installs' {
        $first = Initialize-ExampleProject 'codex-dependent-first'
        $second = Initialize-ExampleProject 'codex-dependent-second'
        Install-Example $first SampleProject
        Install-Example $second SampleProject
        $codexFile = Join-Path $env:USERPROFILE '.codex\AGENTS.md'
        $codexReceiptPath = Get-UserConfigurationReceiptPath $env:LOCALAPPDATA Codex
        Test-Path -LiteralPath $codexFile | Should -BeTrue
        (Read-UserConfigurationReceipt $codexReceiptPath Codex).Dependents.Count | Should -Be 2

        DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $first -Configuration SampleProject `
            -Confirm:$false 6>$null
        Test-Path -LiteralPath $codexFile | Should -BeTrue
        (Read-UserConfigurationReceipt $codexReceiptPath Codex).Dependents.Count | Should -Be 1
        DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $second -Configuration SampleProject `
            -Confirm:$false 6>$null
        Test-Path -LiteralPath $codexFile | Should -BeFalse

        DeveloperEnvironment\Install-DEConfiguration -ConfigurationRoot $root -Configuration Codex `
            -Confirm:$false 6>$null
        Install-Example $first SampleProject
        Install-Example $second SampleProject
        DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $first -Configuration SampleProject `
            -Confirm:$false 6>$null
        DeveloperEnvironment\Uninstall-DEConfiguration -ProjectPath $second -Configuration SampleProject `
            -Confirm:$false 6>$null
        Test-Path -LiteralPath $codexFile | Should -BeTrue
        (Read-UserConfigurationReceipt $codexReceiptPath Codex).ExplicitInstall | Should -BeTrue
        DeveloperEnvironment\Uninstall-DEConfiguration -Configuration Codex -Confirm:$false 6>$null
        Test-Path -LiteralPath $codexFile | Should -BeFalse
    }
}
