#Requires -Version 7.7.1

Describe 'Get-ConfigurationManifest' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
        . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
        function Set-TestManifest {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test-only fixture writer in Pester TestDrive; must always prepare the fixture independently of caller WhatIf and Confirm preferences.')]
            param([string]$Json, [string]$Directory = $package)
            [IO.File]::WriteAllText((Join-Path $Directory 'configuration.json'), $Json)
        }
    }

        Context 'Glob configuration manifests' {
            BeforeAll {
                Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
                . (Join-Path $PSScriptRoot 'TestHelpers\InstallerTestHelpers.ps1')
                function Write-GlobManifest {
                    param([hashtable]$Fields = @{})
                    $manifest = @{ name = 'Example'; description = 'Glob package' }
                    foreach ($key in $Fields.Keys) { $manifest[$key] = $Fields[$key] }
                    [IO.File]::WriteAllText((Join-Path $package 'manifest.json'), ($manifest | ConvertTo-Json -Depth 5))
                }
            }
            BeforeEach {
                $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
                $package = Join-Path $root 'example'
                $filesRoot = Join-Path $package 'Files'
                New-Item -ItemType Directory -Path (Join-Path $filesRoot 'nested\deep'), (Join-Path $filesRoot '.vscode') -Force | Out-Null
                foreach ($path in @('root.txt', 'nested\a.md', 'nested\deep\b.MD', 'nested\deep\skip.tmp', '.vscode\settings.json')) {
                    [IO.File]::WriteAllText((Join-Path $filesRoot $path), $path)
                }
                Write-GlobManifest
            }

            It 'defaults to all files, including root and hidden files, in ordinal path order' {
                $files = (Get-ConfigurationManifest $root Example).Files
                $files.Count | Should -Be 5
                @($files.Destination) | Should -Be @('.vscode\settings.json', 'nested\a.md', 'nested\deep\b.MD', 'nested\deep\skip.tmp', 'root.txt')
                @($files | Where-Object InstallMode -ne 'Copy').Count | Should -Be 0
                @($files | Where-Object { -not $_.ExcludeFromGit }).Count | Should -Be 0
            }

            It 'combines includes, recursive wildcards, question marks, and case-insensitive matches' {
                Write-GlobManifest @{ include = @('**/?.md', 'ROOT.T?T') }
                $files = (Get-ConfigurationManifest $root Example).Files
                @($files.Destination) | Should -Be @('nested\a.md', 'nested\deep\b.MD', 'root.txt')
            }

            It 'matches zero or more components for recursive directory patterns' {
                Write-GlobManifest @{ include = @('nested/**/?.md') }
                $files = (Get-ConfigurationManifest $root Example).Files
                @($files.Destination) | Should -Be @('nested\a.md', 'nested\deep\b.MD')
            }

            It 'gives exclusions priority over links, and links priority over or independent of includes' {
                Write-GlobManifest @{
                    include = @('**/*.md')
                    links = @('nested/**/*.md', '.vscode/*.json', '**/*.tmp')
                    exclude = @('**/skip.*', '**/b.md')
                }
                $files = (Get-ConfigurationManifest $root Example).Files
                @($files.Destination) | Should -Be @('.vscode\settings.json', 'nested\a.md')
                @($files.InstallMode) | Should -Be @('SymbolicLink', 'SymbolicLink')
            }

            It 'allows empty patterns and empty selections' {
                Write-GlobManifest @{ include = @(); links = @(); exclude = @() }
                (Get-ConfigurationManifest $root Example).Files.Count | Should -Be 0
            }

            It 'validates invalid pattern <Pattern> in <Field>' -ForEach @(
                @{ Field = 'include'; Pattern = '../*.md' }
                @{ Field = 'include'; Pattern = '/absolute' }
                @{ Field = 'exclude'; Pattern = 'a//b' }
                @{ Field = 'links'; Pattern = 'a\*.md' }
                @{ Field = 'links'; Pattern = 'a**b' }
                @{ Field = 'include'; Pattern = '[ab].md' }
                @{ Field = 'include'; Pattern = 'a/`*.md' }
                @{ Field = 'exclude'; Pattern = '' }
            ) {
                Write-GlobManifest @{ $Field = @($Pattern) }
                { Get-ConfigurationManifest $root Example } | Should -Throw "*$Field*"
            }

            It 'rejects non-array and non-string glob values' {
                Write-GlobManifest @{ include = '*.md' }
                { Get-ConfigurationManifest $root Example } | Should -Throw '*include*array*'
                Write-GlobManifest @{ links = @(42) }
                { Get-ConfigurationManifest $root Example } | Should -Throw '*links*glob pattern*'
            }

            It 'rejects a missing Files directory and mixed legacy and glob selectors' {
                Write-GlobManifest @{ files = @(@{ source = 'root.txt'; destination = 'root.txt' }); include = @('**/*') }
                { Get-ConfigurationManifest $root Example } | Should -Throw '*cannot be combined*'
                Write-GlobManifest
                Remove-Item -LiteralPath $filesRoot -Recurse -Force
                { Get-ConfigurationManifest $root Example } | Should -Throw '*Files*directory*'
            }

            It 'rejects reparse points in the source tree even if excluded' {
                try {
                    Initialize-TestSymbolicLinkFixture -Path (Join-Path $filesRoot 'linked.txt') -Target (Join-Path $filesRoot 'root.txt')
                }
                catch [System.UnauthorizedAccessException] {
                    Set-ItResult -Skipped -Because "Symbolic links unavailable: $($_.Exception.Message)"; return
                }
                catch [System.IO.IOException] {
                    if ($_.Exception.Message -notmatch 'privilege|access|not permitted|denied') { throw }
                    Set-ItResult -Skipped -Because "Symbolic links unavailable: $($_.Exception.Message)"; return
                }
                Write-GlobManifest @{ exclude = @('linked.txt') }
                { Get-ConfigurationManifest $root Example } | Should -Throw '*reparse point*'
            }

            It 'rejects excluded junctions without traversing them' {
                if (-not $IsWindows) { Set-ItResult -Skipped -Because 'Junctions are Windows-specific.'; return }
                $outside = Join-Path $root 'outside'
                New-Item -ItemType Directory -Path $outside | Out-Null
                [IO.File]::WriteAllText((Join-Path $outside 'secret.txt'), 'outside')
                Initialize-TestJunctionFixture -Path (Join-Path $filesRoot 'redirect') -Target $outside
                Write-GlobManifest @{ exclude = @('redirect/**') }
                { Get-ConfigurationManifest $root Example } | Should -Throw '*reparse point*'
            }

            It 'accepts <Field> as a valid manifest property in manifest.json and configuration.json' -ForEach @(
                @{ Field = 'include' }
                @{ Field = 'exclude' }
                @{ Field = 'links' }
            ) {
                Write-GlobManifest @{ $Field = @('**/*.md') }
                { Get-ConfigurationManifest $root Example } | Should -Not -Throw
                Remove-Item -LiteralPath (Join-Path $package 'manifest.json')
                $json = '{"schemaVersion":1,"name":"Example","description":"d","' + $Field + '":["**/*.md"]}'
                [IO.File]::WriteAllText((Join-Path $package 'configuration.json'), $json)
                { Get-ConfigurationManifest $root Example } | Should -Not -Throw
            }

            It 'passes all three properties to selection' {
                Write-GlobManifest @{ include = @('**/*.md'); exclude = @('**/b.md'); links = @('root.txt') }
                $files = (Get-ConfigurationManifest $root Example).Files
                @($files.Destination) | Should -Be @('nested\a.md', 'root.txt')
                @($files.InstallMode) | Should -Be @('Copy', 'SymbolicLink')
            }

            It 'still rejects unknown and misspelled root properties' -ForEach @(
                @{ Property = 'link' }
                @{ Property = 'Include' }
                @{ Property = 'excludes' }
                @{ Property = 'unexpected' }
            ) {
                Write-GlobManifest @{ $Property = @('**/*') }
                { Get-ConfigurationManifest $root Example } | Should -Throw "*unknown property '$Property'*"
            }

            It 'rejects duplicate glob properties' {
                [IO.File]::WriteAllText((Join-Path $package 'manifest.json'),
                    '{"name":"Example","description":"d","links":[],"links":[]}')
                { Get-ConfigurationManifest $root Example } | Should -Throw '*duplicate property*links*'
            }

            It 'rejects legacy files combined with <Field> instead of ignoring either declaration' -ForEach @(
                @{ Field = 'include' }
                @{ Field = 'exclude' }
                @{ Field = 'links' }
            ) {
                Write-GlobManifest @{ files = @(@{ source = 'root.txt'; destination = 'root.txt' }); $Field = @('**/*') }
                { Get-ConfigurationManifest $root Example } | Should -Throw "*$Field*cannot be combined*"
            }

            It 'keeps legacy files mappings working, including symbolic-link mode, with the glob-aware parser' {
                [IO.File]::WriteAllText((Join-Path $package 'configuration.json'), (@{
                            schemaVersion = 1; name = 'Legacy'; description = 'd'
                            files = @(
                                @{ source = 'Files/root.txt'; destination = 'copy.txt' }
                                @{ source = 'Files/nested/a.md'; destination = 'link.md'; installMode = 'SymbolicLink' }
                            )
                        } | ConvertTo-Json -Depth 5))
                Remove-Item -LiteralPath (Join-Path $package 'manifest.json')
                $files = (Get-ConfigurationManifest $root Legacy).Files
                @($files.InstallMode) | Should -Be @('Copy', 'SymbolicLink')
                @($files.Destination) | Should -Be @('copy.txt', 'link.md')
            }

            It 'rejects two manifests in the same package' {
                [IO.File]::WriteAllText((Join-Path $package 'configuration.json'), '{}')
                { Get-ConfigurationManifest $root Example } | Should -Throw '*both configuration.json and manifest.json*'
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
        It 'resolves a selective transitive dependency closure in provider-first order' {
            $openSource = Join-Path $root 'open-source'
            $compiler = Join-Path $root 'compiler'
            New-Item -ItemType Directory -Path $openSource, $compiler | Out-Null
            [IO.File]::WriteAllText((Join-Path $openSource 'standards.md'), 'standards')
            [IO.File]::WriteAllText((Join-Path $openSource 'testing.md'), 'testing')
            [IO.File]::WriteAllText((Join-Path $openSource 'unused.md'), 'unused')
            [IO.File]::WriteAllText((Join-Path $compiler 'compiler.md'), 'compiler')
            [IO.File]::WriteAllText((Join-Path $openSource 'configuration.json'), (@{
                schemaVersion = 1; name = 'OpenSource'; description = 'Shared'
                files = @(
                    @{ source = 'standards.md'; destination = '.github/instructions/standards.md' }
                    @{ source = 'testing.md'; destination = '.github/instructions/testing.md' }
                    @{ source = 'unused.md'; destination = 'unused.md' }
                )
            } | ConvertTo-Json -Depth 6))
            [IO.File]::WriteAllText((Join-Path $compiler 'configuration.json'), (@{
                schemaVersion = 1; name = 'Compiler'; description = 'Compiler'
                files = @(@{ source = 'compiler.md'; destination = 'compiler.md' })
                dependencies = @(@{
                    package = 'OpenSource'
                    files = @('standards.md', 'testing.md')
                })
            } | ConvertTo-Json -Depth 6))
            Set-TestManifest (@{
                schemaVersion = 1; name = 'Example'; description = 'Example'
                files = @(@{ source = 'source.md'; destination = 'example.md' })
                dependencies = @(@{ package = 'Compiler' })
            } | ConvertTo-Json -Depth 6)

            $result = Get-ConfigurationManifest $root Example
            @($result.ResolvedPackages | ForEach-Object Name) |
                Should -Be @('OpenSource', 'Compiler', 'Example')
            @($result.Files | ForEach-Object ProviderPackage) |
                Should -Be @('OpenSource', 'OpenSource', 'Compiler', 'Example')
            @($result.Files | ForEach-Object SourceRelativePath) |
                Should -Contain 'standards.md'
            @($result.Files.Destination) | Should -Not -Contain 'unused.md'
            @($result.Files[0].DependencyChains[0]) |
                Should -Be @('Example', 'Compiler', 'OpenSource')
        }

        It 'selects all dependency files when files is omitted and permits an empty selection' {
            $dependency = Join-Path $root 'dependency'
            New-Item -ItemType Directory -Path $dependency | Out-Null
            [IO.File]::WriteAllText((Join-Path $dependency 'one.md'), 'one')
            [IO.File]::WriteAllText((Join-Path $dependency 'two.md'), 'two')
            [IO.File]::WriteAllText((Join-Path $dependency 'configuration.json'), (@{
                schemaVersion = 1; name = 'Dependency'; description = 'Dependency'
                files = @(
                    @{ source = 'one.md'; destination = 'one.md' }
                    @{ source = 'two.md'; destination = 'two.md' }
                )
            } | ConvertTo-Json -Depth 5))
            Set-TestManifest (@{
                schemaVersion = 1; name = 'Example'; description = 'Example'
                files = @(@{ source = 'source.md'; destination = 'example.md' })
                dependencies = @(@{ package = 'Dependency' })
            } | ConvertTo-Json -Depth 5)
            (Get-ConfigurationManifest $root Example).Files.Count | Should -Be 3

            Set-TestManifest (@{
                schemaVersion = 1; name = 'Example'; description = 'Example'
                files = @(@{ source = 'source.md'; destination = 'example.md' })
                dependencies = @(@{ package = 'Dependency'; files = @() })
            } | ConvertTo-Json -Depth 5)
            (Get-ConfigurationManifest $root Example).Files.Count | Should -Be 1
        }

        It 'rejects missing packages, cycles, duplicate declarations, undeclared files, and unsafe selections' {
            Set-TestManifest (@{
                schemaVersion = 1; name = 'Example'; description = 'Example'
                files = @(@{ source = 'source.md'; destination = 'example.md' })
                dependencies = @(@{ package = 'Missing' })
            } | ConvertTo-Json -Depth 5)
            { Get-ConfigurationManifest $root Example } | Should -Throw '*not found*'

            $other = Join-Path $root 'other'
            New-Item -ItemType Directory -Path $other | Out-Null
            [IO.File]::WriteAllText((Join-Path $other 'source.md'), 'other')
            [IO.File]::WriteAllText((Join-Path $other 'configuration.json'), (@{
                schemaVersion = 1; name = 'Other'; description = 'Other'
                files = @(@{ source = 'source.md'; destination = 'other.md' })
                dependencies = @(@{ package = 'Example' })
            } | ConvertTo-Json -Depth 5))
            Set-TestManifest (@{
                schemaVersion = 1; name = 'Example'; description = 'Example'
                files = @(@{ source = 'source.md'; destination = 'example.md' })
                dependencies = @(@{ package = 'Other' })
            } | ConvertTo-Json -Depth 5)
            { Get-ConfigurationManifest $root Example } | Should -Throw '*cycle*'

            [IO.File]::Delete((Join-Path $other 'configuration.json'))
            Set-TestManifest (@{
                schemaVersion = 1; name = 'Example'; description = 'Example'
                files = @(@{ source = 'source.md'; destination = 'example.md' })
                dependencies = @(@{ package = 'Example' }, @{ package = 'example' })
            } | ConvertTo-Json -Depth 5)
            { Get-ConfigurationManifest $root Example } | Should -Throw '*duplicate dependency*'
        }

        It 'rejects malformed, undeclared, and escaping dependency selections' {
            $dependency = Join-Path $root 'dependency'
            New-Item -ItemType Directory -Path $dependency | Out-Null
            [IO.File]::WriteAllText((Join-Path $dependency 'one.md'), 'one')
            [IO.File]::WriteAllText((Join-Path $dependency 'configuration.json'), (@{
                schemaVersion = 1; name = 'Dependency'; description = 'Dependency'
                files = @(@{ source = 'one.md'; destination = 'one.md' })
            } | ConvertTo-Json -Depth 5))
            Set-TestManifest (@{
                schemaVersion = 1; name = 'Example'; description = 'Example'
                files = @(@{ source = 'source.md'; destination = 'example.md' })
                dependencies = @(@{ package = 'Dependency'; files = @('missing.md') })
            } | ConvertTo-Json -Depth 5)
            { Get-ConfigurationManifest $root Example } | Should -Throw '*selected file*'
            Set-TestManifest '{"schemaVersion":1,"name":"Example","description":"Example","files":[{"source":"source.md","destination":"example.md"}],"dependencies":[{"package":"Dependency","files":["../outside.md"]}]}'
            { Get-ConfigurationManifest $root Example } | Should -Throw '*invalid or reserved file path*'
            Set-TestManifest '{"schemaVersion":1,"name":"Example","description":"Example","dependencies":[{"package":42}]}'
            { Get-ConfigurationManifest $root Example } | Should -Throw '*dependencies*package*'
        }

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
            @{ Case = 'unsupported version'; Json = '{"schemaVersion":3}'; ErrorText = '*schemaVersion*' }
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

Describe 'Configuration scope and cross-scope dependencies' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationManifest.psm1') -Force
    }
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $root | Out-Null
        function Write-ScopePackage {
            param([string]$Name, [string]$Scope = 'project', [object[]]$Dependencies = @())
            $directory = Join-Path $root $Name
            $files = Join-Path $directory 'Files'
            New-Item -ItemType Directory -Path $files -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $files "$Name.txt"), $Name)
            $manifest = @{ schemaVersion = 1; name = $Name; description = $Name; scope = $Scope
                files = @(@{ source = "Files/$Name.txt"; destination = "$Name.txt" }) }
            if ($Dependencies.Count) { $manifest.dependencies = $Dependencies }
            [IO.File]::WriteAllText((Join-Path $directory 'manifest.json'), ($manifest | ConvertTo-Json -Depth 8))
        }
    }

    It 'defaults omitted scope to project and recognizes explicit user scope' {
        Write-ScopePackage Project
        $project = Get-ConfigurationManifest $root Project
        $project.ResolvedPackages[0].Scope | Should -BeExactly 'project'
        Write-ScopePackage User user
        (Get-ConfigurationManifest $root User).ResolvedPackages[0].Scope | Should -BeExactly 'user'
    }

    It 'rejects unsupported scope values' {
        Write-ScopePackage Invalid machine
        { Get-ConfigurationManifest $root Invalid } | Should -Throw '*scope*project*user*'
    }

    It 'resolves transitive project-to-user dependencies provider-first' {
        Write-ScopePackage Base user
        Write-ScopePackage Codex user @(@{ package = 'Base' })
        Write-ScopePackage App project @(@{ package = 'Codex' })
        $manifest = Get-ConfigurationManifest $root App
        @($manifest.ResolvedPackages.Name) | Should -Be @('Base', 'Codex', 'App')
        @($manifest.Files.ProviderScope | Select-Object -Unique) | Should -Be @('user', 'project')
    }

    It 'rejects user-to-project dependencies' {
        Write-ScopePackage Project project
        Write-ScopePackage User user @(@{ package = 'Project' })
        { Get-ConfigurationManifest $root User } | Should -Throw '*cannot depend on project-scoped*'
    }
}
