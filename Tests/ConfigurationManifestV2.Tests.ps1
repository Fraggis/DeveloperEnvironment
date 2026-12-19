#Requires -Version 7.7.1

Describe 'Configuration manifest schema version 2' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -Force

        function Write-V2Package {
            param([string]$Name = 'Sample', [string]$Id = 'example.sample', [object[]]$Files = @(
                @{ source = 'payload.md'; destination = 'docs/guide.md'; strategy = 'merge' }
            ), [hashtable]$Extra = @{}, [string]$Root = $script:root)
            $directory = Join-Path $Root $Name
            $null = New-Item -ItemType Directory -Path $directory -Force
            [IO.File]::WriteAllText((Join-Path $directory 'payload.md'), 'payload')
            $data = @{ schemaVersion = 2; id = $Id; name = $Name; description = 'Fixture'; files = $Files }
            foreach ($key in $Extra.Keys) { $data[$key] = $Extra[$key] }
            [IO.File]::WriteAllText((Join-Path $directory 'manifest.json'), ($data | ConvertTo-Json -Depth 10))
            return $directory
        }
    }

    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:root -Force
    }

    It 'parses valid IDs and resolves inferred format markers using the package ID' {
        Write-V2Package | Out-Null
        $manifest = Get-ConfigurationManifest $script:root Sample
        $manifest.SchemaVersion | Should -Be 2
        $manifest.Id | Should -BeExactly 'example.sample'
        $manifest.Files[0].Strategy | Should -BeExactly 'merge'
        $manifest.Files[0].Format | Should -BeExactly 'markdown'
        $manifest.Files[0].BeginMarker | Should -BeExactly '<!-- BEGIN DeveloperEnvironment: example.sample -->'
    }

    It 'rejects missing and malformed stable IDs' {
        Write-V2Package -Id '' | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*id*nonblank*'
        [IO.File]::WriteAllText((Join-Path $script:root 'Sample\manifest.json'),
            '{"schemaVersion":2,"id":"Bad ID","name":"Sample","description":"x","files":[{"source":"payload.md","destination":"docs/a.md","strategy":"copy"}]}')
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*reverse-domain*'
    }

    It 'rejects duplicate package IDs in a catalog' {
        Write-V2Package -Name First -Id same.id | Out-Null
        Write-V2Package -Name Second -Id same.id | Out-Null
        { Get-ConfigurationPackageCatalog $script:root } | Should -Throw '*duplicate package ID*'
    }

    It 'validates aliases and rejects duplicate or current-name aliases' {
        Write-V2Package -Extra @{ previousNames = @('OldSample') } | Out-Null
        (Get-ConfigurationManifest $script:root Sample).PreviousNames | Should -Be @('OldSample')
        Write-V2Package -Extra @{ previousNames = @('OldSample', 'OldSample') } | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*duplicate alias*'
        [IO.File]::WriteAllText((Join-Path $script:root 'Sample\manifest.json'),
            '{"schemaVersion":2,"id":"example.sample","name":"Sample","description":"x","previousNames":["sample"],"files":[{"source":"payload.md","destination":"docs/a.md","strategy":"copy"}]}')
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*conflicts with current name*'
    }

    It 'requires strategy and rejects unknown strategies and merge symbolic links' {
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'a.md' }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*strategy*nonblank*'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'a.md'; strategy = 'move' }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*strategy*copy*merge*'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'a.md'; strategy = 'merge'; installMode = 'SymbolicLink' }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*merge strategy*SymbolicLink*'
    }

    It 'accepts copy links but rejects format or markers on copy' {
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'a.md'; strategy = 'copy'; installMode = 'SymbolicLink' }) | Out-Null
        (Get-ConfigurationManifest $script:root Sample).Files[0].InstallMode | Should -BeExactly 'SymbolicLink'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'a.md'; strategy = 'copy'; format = 'markdown' }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*format and markers*only for merge*'
    }

    It 'validates marker overrides and resolves both custom markers' {
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.unknown'; strategy = 'merge'; format = 'custom'; markers = @{ start = 'BEGIN {PackageId}'; end = 'END {PackageId}' } }) | Out-Null
        $manifest = Get-ConfigurationManifest $script:root Sample
        $manifest.Files[0].BeginMarker | Should -BeExactly 'BEGIN example.sample'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.unknown'; strategy = 'merge'; format = 'custom'; markers = @{ start = 'BEGIN' } }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*both start and end*'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.unknown'; strategy = 'merge'; format = 'custom'; markers = @{ start = 'SAME'; end = 'SAME' } }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*must differ*'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.unknown'; strategy = 'merge'; format = 'custom'; markers = @{ start = "BEGIN`n{PackageId}"; end = 'END' } }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*single-line*'
    }

    It 'rejects unknown extensions, unknown formats, and unsupported JSON merge' {
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.unknown'; strategy = 'merge' }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*extension*unknown*specify format*'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.unknown'; strategy = 'merge'; format = 'missing' }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*unknown format*'
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.json'; strategy = 'merge' }) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*does not support*'
    }

    It 'applies explicit format and marker overrides before defaults' {
        Write-V2Package -Files @(@{ source = 'payload.md'; destination = 'x.unknown'; strategy = 'merge'; format = 'powershell'; markers = @{ start = '# CUSTOM {PackageId}'; end = '# DONE {PackageId}' } }) | Out-Null
        $manifest = Get-ConfigurationManifest $script:root Sample
        $manifest.Files[0].Format | Should -BeExactly 'powershell'
        $manifest.Files[0].EndMarker | Should -BeExactly '# DONE example.sample'
    }

    It 'rejects missing, malformed, version-invalid, and ambiguous defaults resources' {
        Write-V2Package | Out-Null
        { Get-ConfigurationManifest $script:root Sample -DefaultsPath (Join-Path $TestDrive 'missing.json') } | Should -Throw '*resource is missing*'
        $bad = Join-Path $TestDrive 'bad.json'
        [IO.File]::WriteAllText($bad, '{')
        { Get-ConfigurationManifest $script:root Sample -DefaultsPath $bad } | Should -Throw '*invalid JSON*'
        [IO.File]::WriteAllText($bad, '{"schemaVersion":2,"defaultsVersion":1,"formats":{}}')
        { Get-ConfigurationManifest $script:root Sample -DefaultsPath $bad } | Should -Throw '*schemaVersion 1*'
        [IO.File]::WriteAllText($bad, '{"schemaVersion":1,"defaultsVersion":0,"formats":{}}')
        { Get-ConfigurationManifest $script:root Sample -DefaultsPath $bad } | Should -Throw '*positive defaultsVersion*'
        [IO.File]::WriteAllText($bad, '{"schemaVersion":1,"defaultsVersion":1,"formats":{"one":{"extensions":[".md"],"mergeSupported":false},"two":{"extensions":[".md"],"mergeSupported":false}}}')
        { Get-ConfigurationManifest $script:root Sample -DefaultsPath $bad } | Should -Throw '*assigned to multiple formats*'
        [IO.File]::WriteAllText($bad, '{"schemaVersion":1,"defaultsVersion":1,"formats":{"markdown":{"extensions":[".md"],"mergeSupported":true}}}')
        { Get-ConfigurationManifest $script:root Sample -DefaultsPath $bad } | Should -Throw '*requires start/end marker templates*'
    }

    It 'rejects normalized destination collisions' {
        Write-V2Package -Files @(
            @{ source = 'payload.md'; destination = 'docs/a.md'; strategy = 'copy' },
            @{ source = 'payload.md'; destination = 'docs\a.md'; strategy = 'copy' }
        ) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*conflicts with destination*'
    }

    It 'rejects invalid marker values in defaults and overrides: <Value>' -ForEach @(
        @{ Value = '{packageid}' }
        @{ Value = '{Unknown}' }
        @{ Value = 42 }
        @{ Value = $true }
        @{ Value = @('BEGIN') }
        @{ Value = @{ text = 'BEGIN' } }
    ) {
        Write-V2Package -Files @(
            @{ source = 'payload.md'; destination = 'guide.md'; strategy = 'merge'
                markers = @{ start = $Value; end = 'END' } }
        ) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*markers.start*'
        Write-V2Package | Out-Null
        $defaults = @{ schemaVersion = 1; defaultsVersion = 1; formats = @{
            markdown = @{ extensions = @('.md'); mergeSupported = $true; markers = @{ start = $Value; end = 'END' } }
        } }
        $defaultsPath = Join-Path $script:root 'defaults.json'
        [IO.File]::WriteAllText($defaultsPath, ($defaults | ConvertTo-Json -Depth 8))
        { Get-ConfigurationManifest $script:root Sample -DefaultsPath $defaultsPath } | Should -Throw '*markers.start*'
    }

    It 'accepts literal markers but rejects markers that become equal after substitution' {
        $mapping = @{ source = 'payload.md'; destination = 'guide.md'; strategy = 'merge'
            markers = @{ start = 'BEGIN'; end = 'END' } }
        Write-V2Package -Files @($mapping) | Out-Null
        (Get-ConfigurationManifest $script:root Sample).Files[0].BeginMarker | Should -BeExactly 'BEGIN'
        $mapping.markers.start = '{PackageId}'
        $mapping.markers.end = 'example.sample'
        Write-V2Package -Files @($mapping) | Out-Null
        { Get-ConfigurationManifest $script:root Sample } | Should -Throw '*resolved start and end must differ*'
    }

    It 'rejects v2 installation before writing files or receipts: <Scenario>' -ForEach @(
        @{ Scenario = 'project merge'; Scope = 'project'; Strategy = 'merge'; Dependency = $false }
        @{ Scenario = 'user merge'; Scope = 'user'; Strategy = 'merge'; Dependency = $false }
        @{ Scenario = 'v1 project with v2 user dependency'; Scope = 'user'; Strategy = 'copy'; Dependency = $true }
    ) {
        $profilePath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $localPath = Join-Path $profilePath 'local'
        $projectPath = Join-Path $profilePath 'project'
        $null = New-Item -ItemType Directory -Path $profilePath, $projectPath
        git init --quiet -- $projectPath
        if ($LASTEXITCODE) { throw 'git init failed' }
        $userFile = Join-Path $profilePath 'guide.md'
        $projectFile = Join-Path $projectPath 'guide.md'
        [IO.File]::WriteAllText($userFile, 'user content')
        [IO.File]::WriteAllText($projectFile, 'project content')
        Write-V2Package -Extra @{ scope = $Scope } -Files @(
            @{ source = 'payload.md'; destination = 'guide.md'; strategy = $Strategy }
        ) | Out-Null
        $parameters = @{ ConfigurationRoot = $script:root; Configuration = 'Sample'; Confirm = $false }
        if ($Scope -eq 'project' -or $Dependency) { $parameters.ProjectPath = $projectPath }
        if ($Dependency) {
            $app = Join-Path $script:root 'App'
            $null = New-Item -ItemType Directory -Path $app
            [IO.File]::WriteAllText((Join-Path $app 'payload.md'), 'app')
            [IO.File]::WriteAllText((Join-Path $app 'manifest.json'),
                '{"schemaVersion":1,"name":"App","description":"Fixture","dependencies":[{"package":"Sample"}],"files":[{"source":"payload.md","destination":"app.md"}]}')
            $parameters.Configuration = 'App'
        }
        $previousProfile = $env:USERPROFILE
        $previousLocal = $env:LOCALAPPDATA
        try {
            $env:USERPROFILE = $profilePath
            $env:LOCALAPPDATA = $localPath
            { Install-DEConfiguration @parameters -Force } | Should -Throw "*Package 'Sample'*schema version 2 execution is not supported*"
            [IO.File]::ReadAllText($userFile) | Should -BeExactly 'user content'
            [IO.File]::ReadAllText($projectFile) | Should -BeExactly 'project content'
            Test-Path -LiteralPath (Join-Path $projectPath 'app.md') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $projectPath '.git/developer-environment') | Should -BeFalse
            Test-Path -LiteralPath $localPath | Should -BeFalse
        }
        finally {
            $env:USERPROFILE = $previousProfile
            $env:LOCALAPPDATA = $previousLocal
        }
    }
}
