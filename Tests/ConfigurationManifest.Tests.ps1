#Requires -Version 7.0

Describe 'Get-ConfigurationManifest' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        function Set-TestManifest {
            param([string]$Json, [string]$Directory = $package)
            [IO.File]::WriteAllText((Join-Path $Directory 'configuration.json'), $Json)
        }
    }

    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $package = Join-Path $root 'package one'
        New-Item -ItemType Directory -Path $package -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $package 'source.md'), 'source content')
        $valid = '{"schemaVersion":1,"name":"Example","description":"Example package","files":[{"source":"source.md","destination":"docs/policy.md"}]}'
        Set-TestManifest $valid
    }

    Context 'Discovery and result' {
        It 'discovers by manifest name ignoring case, normalizes paths, and applies defaults without writes' {
            New-Item -ItemType Directory -Path (Join-Path $root 'unrelated') | Out-Null
            $before = @(Get-ChildItem -LiteralPath $root -Recurse -Force | Sort-Object FullName | ForEach-Object {
                    if ($_.PSIsContainer) { $_.FullName } else { "$($_.FullName):$((Get-FileHash -LiteralPath $_.FullName).Hash)" }
                }) -join "`n"
            $result = Get-ConfigurationManifest -ConfigurationRoot $root -Configuration 'example'
            $result.Name | Should -BeExactly 'Example'
            $result.Description | Should -BeExactly 'Example package'
            $result.PackagePath | Should -BeExactly $package
            $result.Files.Count | Should -Be 1
            $result.Files[0].SourcePath | Should -BeExactly (Join-Path $package 'source.md')
            $result.Files[0].Destination | Should -BeExactly (Join-Path 'docs' 'policy.md')
            $result.Files[0].InstallMode | Should -BeExactly 'Copy'
            $result.Files[0].ExcludeFromGit | Should -BeTrue
            $after = @(Get-ChildItem -LiteralPath $root -Recurse -Force | Sort-Object FullName | ForEach-Object {
                    if ($_.PSIsContainer) { $_.FullName } else { "$($_.FullName):$((Get-FileHash -LiteralPath $_.FullName).Hash)" }
                }) -join "`n"
            $after | Should -BeExactly $before
        }

        It 'preserves explicit modes and Boolean values for multiple files' {
            [IO.File]::WriteAllText((Join-Path $package 'other.md'), 'other')
            Set-TestManifest '{"schemaVersion":1,"name":"Example","description":"d","files":[{"source":"source.md","destination":"a","installMode":"SymbolicLink","excludeFromGit":false},{"source":"other.md","destination":"b","installMode":"Copy","excludeFromGit":true}]}'
            $result = Get-ConfigurationManifest $root Example
            $result.Files.Count | Should -Be 2
            $result.Files[0].InstallMode | Should -BeExactly 'SymbolicLink'
            $result.Files[0].ExcludeFromGit | Should -BeFalse
            $result.Files[1].ExcludeFromGit | Should -BeTrue
        }

        It 'accepts UTF-8 BOM and nested source paths' {
            $nested = Join-Path $package 'nested'
            New-Item -ItemType Directory -Path $nested | Out-Null
            [IO.File]::WriteAllText((Join-Path $nested 'source.md'), 'nested')
            [IO.File]::WriteAllText((Join-Path $package 'configuration.json'),
                $valid.Replace('source.md', 'nested/source.md'), [Text.UTF8Encoding]::new($true))
            $result = Get-ConfigurationManifest $root Example
            $result.Files[0].SourcePath | Should -BeExactly (Join-Path $nested 'source.md')
        }

        It 'rejects duplicate names regardless of case' {
            $other = Join-Path $root 'other'
            New-Item -ItemType Directory -Path $other | Out-Null
            [IO.File]::WriteAllText((Join-Path $other 'source.md'), 'other')
            Set-TestManifest ($valid.Replace('"Example"', '"example"')) $other
            { Get-ConfigurationManifest $root Example } | Should -Throw '*duplicate configuration name*'
        }

        It 'rejects invalid unrelated packages rather than silently selecting one' {
            $other = Join-Path $root 'bad'
            New-Item -ItemType Directory -Path $other | Out-Null
            Set-TestManifest '{}' $other
            { Get-ConfigurationManifest $root Example } | Should -Throw "*bad*schemaVersion*"
        }

        It 'reports missing configurations' {
            { Get-ConfigurationManifest $root Missing } | Should -Throw "*Missing*not found*"
        }

        It 'discovers packages under a caller-supplied root that is not a Git repository' {
            $other = Join-Path $root 'second-package'
            New-Item -ItemType Directory -Path $other | Out-Null
            [IO.File]::WriteAllText((Join-Path $other 'other.txt'), 'other')
            [IO.File]::WriteAllText(
                (Join-Path $other 'configuration.json'),
                '{"schemaVersion":1,"name":"Other","description":"Second package","files":[{"source":"other.txt","destination":"other.txt"}]}'
            )
            Test-Path -LiteralPath (Join-Path $root '.git') | Should -BeFalse
            (Get-ConfigurationManifest -ConfigurationRoot $root -Configuration Other).PackagePath |
                Should -BeExactly $other
        }

        It 'rejects a configuration root that is not a directory' {
            { Get-ConfigurationManifest (Join-Path $package 'source.md') Example } | Should -Throw '*ConfigurationRoot*directory*'
        }
    }

    Context 'Strict schema' {
        It 'rejects invalid UTF-8 with package diagnostics' {
            [IO.File]::WriteAllBytes((Join-Path $package 'configuration.json'), [byte[]](0x7B, 0xFF, 0x7D))
            { Get-ConfigurationManifest $root Example } | Should -Throw '*package one*strict JSON*'
        }

        It 'rejects a BOM without JSON' {
            [IO.File]::WriteAllBytes((Join-Path $package 'configuration.json'), [byte[]](0xEF, 0xBB, 0xBF))
            { Get-ConfigurationManifest $root Example } | Should -Throw '*package one*strict JSON*'
        }

        It 'rejects invalid JSON and schema: <Case>' -ForEach @(
            @{ Case = 'trailing comma'; Json = '{"schemaVersion":1,}'; ErrorText = '*strict JSON*' }
            @{ Case = 'comment'; Json = '{/*comment*/"schemaVersion":1}'; ErrorText = '*strict JSON*' }
            @{ Case = 'root array'; Json = '[]'; ErrorText = '*must be an object*' }
            @{ Case = 'duplicate key'; Json = '{"schemaVersion":1,"schemaVersion":1}'; ErrorText = '*duplicate property*schemaVersion*' }
            @{ Case = 'unknown root field'; Json = '{"unexpected":1}'; ErrorText = '*unknown property*unexpected*' }
            @{ Case = 'case-sensitive fields'; Json = '{"SchemaVersion":1}'; ErrorText = '*unknown property*SchemaVersion*' }
            @{ Case = 'missing version'; Json = '{}'; ErrorText = '*schemaVersion*' }
            @{ Case = 'fractional version'; Json = '{"schemaVersion":1.0}'; ErrorText = '*schemaVersion*' }
            @{ Case = 'unsupported version'; Json = '{"schemaVersion":2}'; ErrorText = '*schemaVersion*' }
            @{ Case = 'blank name'; Json = '{"schemaVersion":1,"name":" "}'; ErrorText = '*name*' }
            @{ Case = 'description type'; Json = '{"schemaVersion":1,"name":"x","description":false}'; ErrorText = '*description*' }
            @{ Case = 'files type'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":{}}'; ErrorText = '*files*' }
            @{ Case = 'empty files'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[]}'; ErrorText = '*files*' }
            @{ Case = 'entry type'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[null]}'; ErrorText = '*files[[]0[]]*object*' }
            @{ Case = 'duplicate entry field'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[{"source":"source.md","source":"source.md"}]}'; ErrorText = '*duplicate property*source*' }
            @{ Case = 'unknown entry field'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[{"extra":1}]}'; ErrorText = '*unknown property*extra*' }
            @{ Case = 'missing source'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[{"destination":"a"}]}'; ErrorText = '*source*' }
            @{ Case = 'missing destination'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[{"source":"source.md"}]}'; ErrorText = '*destination*' }
            @{ Case = 'mode casing'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[{"source":"source.md","destination":"a","installMode":"copy"}]}'; ErrorText = '*installMode*' }
            @{ Case = 'null mode'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[{"source":"source.md","destination":"a","installMode":null}]}'; ErrorText = '*installMode*' }
            @{ Case = 'string Boolean'; Json = '{"schemaVersion":1,"name":"x","description":"d","files":[{"source":"source.md","destination":"a","excludeFromGit":"true"}]}'; ErrorText = '*excludeFromGit*' }
        ) {
            Set-TestManifest $Json
            { Get-ConfigurationManifest $root Example } | Should -Throw $ErrorText
            { Get-ConfigurationManifest $root Example } | Should -Throw '*package one*'
        }
    }

    Context 'Path safety' {
        It 'rejects unsafe <Property> path <Path>' -ForEach @(
            @{ Property = 'source'; Path = '../source.md' }
            @{ Property = 'source'; Path = 'folder/../source.md' }
            @{ Property = 'source'; Path = 'C:\source.md' }
            @{ Property = 'destination'; Path = '/absolute' }
            @{ Property = 'destination'; Path = '\rooted' }
            @{ Property = 'destination'; Path = 'C:relative' }
            @{ Property = 'destination'; Path = 'a//b' }
            @{ Property = 'destination'; Path = 'a/./b' }
            @{ Property = 'destination'; Path = 'a/' }
            @{ Property = 'destination'; Path = 'file:stream' }
            @{ Property = 'destination'; Path = 'a/*.md' }
            @{ Property = 'destination'; Path = 'a/file.' }
            @{ Property = 'destination'; Path = 'a/file ' }
            @{ Property = 'destination'; Path = 'CON.txt' }
            @{ Property = 'destination'; Path = '.git/config' }
            @{ Property = 'destination'; Path = 'dir/.GITIGNORE' }
        ) {
            $entry = @{ source = 'source.md'; destination = 'safe.md' }
            $entry[$Property] = $Path
            $json = @{ schemaVersion = 1; name = 'Example'; description = 'd'; files = @($entry) } | ConvertTo-Json -Depth 5 -Compress
            Set-TestManifest $json
            { Get-ConfigurationManifest $root Example } | Should -Throw "*$Property*"
        }

        It 'rejects missing and directory sources' -ForEach @(
            @{ Source = 'missing.md' }
            @{ Source = 'dir' }
            @{ Source = 'source.md/child' }
        ) {
            New-Item -ItemType Directory -Path (Join-Path $package 'dir') | Out-Null
            Set-TestManifest $valid.Replace('source.md', $Source)
            { Get-ConfigurationManifest $root Example } | Should -Throw '*source*'
        }

        It 'does not modify the package when validation fails' {
            Set-TestManifest $valid.Replace('docs/policy.md', '../outside')
            $manifestPath = Join-Path $package 'configuration.json'
            $before = (Get-FileHash -LiteralPath $manifestPath).Hash
            { Get-ConfigurationManifest $root Example } | Should -Throw '*destination*'
            (Get-FileHash -LiteralPath $manifestPath).Hash | Should -BeExactly $before
            @(Get-ChildItem -LiteralPath $package -Force).Count | Should -Be 2
            Test-Path -LiteralPath (Join-Path $root 'outside') | Should -BeFalse
        }

        It 'rejects duplicate and file-parent destination conflicts' -ForEach @(
            @{ First = 'a/b'; Second = 'a\b' }
            @{ First = 'a'; Second = 'a/b' }
            @{ First = 'a/b'; Second = 'a' }
        ) {
            $entries = @(@{ source = 'source.md'; destination = $First }, @{ source = 'source.md'; destination = $Second })
            Set-TestManifest (@{ schemaVersion = 1; name = 'Example'; description = 'd'; files = $entries } | ConvertTo-Json -Depth 5 -Compress)
            { Get-ConfigurationManifest $root Example } | Should -Throw '*destination*conflicts*'
        }

        It 'uses case-insensitive destination conflict detection on Windows' {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Windows comparison behavior'; return }
            $entries = @(@{ source = 'source.md'; destination = 'A' }, @{ source = 'source.md'; destination = 'a/b' })
            Set-TestManifest (@{ schemaVersion = 1; name = 'Example'; description = 'd'; files = $entries } | ConvertTo-Json -Depth 5 -Compress)
            { Get-ConfigurationManifest $root Example } | Should -Throw '*destination*conflicts*'
        }

        It 'rejects a junction in a source path' {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Junctions are Windows-specific'; return }
            $outside = Join-Path $root 'outside'
            New-Item -ItemType Directory -Path $outside | Out-Null
            [IO.File]::WriteAllText((Join-Path $outside 'source.md'), 'outside')
            Initialize-TestJunctionFixture -Path (Join-Path $package 'redirect') -Target $outside
            Set-TestManifest $valid.Replace('source.md', 'redirect/source.md')
            { Get-ConfigurationManifest $root Example } | Should -Throw '*source*reparse point*'
        }

        It 'rejects a package directory junction' {
            if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Junctions are Windows-specific'; return }
            $outside = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $outside | Out-Null
            [IO.File]::WriteAllText((Join-Path $outside 'configuration.json'), $valid)
            Initialize-TestJunctionFixture -Path (Join-Path $root 'linked-package') -Target $outside
            { Get-ConfigurationManifest $root Example } | Should -Throw '*linked-package*reparse point*'
        }

        It 'rejects a manifest that is a directory' {
            Remove-Item -LiteralPath (Join-Path $package 'configuration.json')
            New-Item -ItemType Directory -Path (Join-Path $package 'configuration.json') | Out-Null
            { Get-ConfigurationManifest $root Example } | Should -Throw '*configuration.json*regular file*'
        }

        It 'rejects a source file symlink' {
            try {
                Initialize-TestSymbolicLinkFixture -Path (Join-Path $package 'link.md') -Target (Join-Path $package 'source.md')
            }
            catch [System.UnauthorizedAccessException] {
                Set-ItResult -Skipped -Because "Symbolic links unavailable: $($_.Exception.Message)"
                return
            }
            catch [System.IO.IOException] {
                if ($_.Exception.Message -notmatch 'privilege|access|not permitted|denied') { throw }
                Set-ItResult -Skipped -Because "Symbolic links unavailable: $($_.Exception.Message)"
                return
            }
            Set-TestManifest $valid.Replace('source.md', 'link.md')
            { Get-ConfigurationManifest $root Example } | Should -Throw '*source*reparse point*'
        }
    }
}
