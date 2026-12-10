#Requires -Version 7.0
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')

function Get-ReceiptPropertyMap {
    param($Element, [string[]]$Names, [string]$Location)

    if ($Element.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
        throw "${Location}: expected an object."
    }
    $result = [Collections.Generic.Dictionary[string, System.Text.Json.JsonElement]]::new(
        [StringComparer]::Ordinal
    )
    foreach ($property in $Element.EnumerateObject()) {
        if ($property.Name -cnotin $Names) { throw "${Location}: unknown property '$($property.Name)'." }
        if ($result.ContainsKey($property.Name)) { throw "${Location}: duplicate property '$($property.Name)'." }
        $result.Add($property.Name, $property.Value)
    }
    foreach ($name in $Names) {
        if (-not $result.ContainsKey($name)) { throw "${Location}: missing property '$name'." }
    }
    return ,$result
}

function Get-ReceiptString {
    param($Properties, [string]$Name, [string]$Location)

    if ($Properties[$Name].ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
        throw "${Location}.${Name}: expected a string."
    }
    $value = $Properties[$Name].GetString()
    if ([string]::IsNullOrWhiteSpace($value)) { throw "${Location}.${Name}: must not be blank." }
    return $value
}

function ConvertTo-ReceiptRelativePath {
    param([string]$Value, [string]$Location)

    if ([IO.Path]::IsPathRooted($Value) -or $Value -match '^[A-Za-z]:' -or
        $Value.StartsWith('\') -or $Value.StartsWith('/')) {
        throw "${Location}: expected a relative path."
    }
    $segments = $Value -split '[\\/]'
    foreach ($segment in $segments) {
        if ([string]::IsNullOrEmpty($segment) -or $segment -in @('.', '..') -or
            $segment -match '[\x00-\x1f<>:"|?*]' -or $segment -match '[. ]$' -or
            $segment -match '^(?i:CON|PRN|AUX|NUL|COM[1-9\u00b9\u00b2\u00b3]|LPT[1-9\u00b9\u00b2\u00b3])(?:\..*)?$' -or
            $segment -ieq '.git' -or $segment -ieq '.gitignore') {
            throw "${Location}: invalid path component '$segment'."
        }
    }
    return $segments -join [IO.Path]::DirectorySeparatorChar
}

function Get-ConfigurationReceiptPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectRoot, [Parameter(Mandatory)][string]$Configuration)

    if ([string]::IsNullOrWhiteSpace($Configuration)) { throw 'Configuration name must not be blank.' }
    $gitDirectory = [IO.Path]::GetFullPath(
        (Get-GitPath -RepositoryPath $ProjectRoot -GitArgument '--absolute-git-dir')
    )
    $nameBytes = [Text.Encoding]::UTF8.GetBytes($Configuration.ToUpperInvariant())
    $nameHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($nameBytes)).ToLowerInvariant()
    $path = Join-Path (Join-Path $gitDirectory 'developer-environment\receipts') "$nameHash.json"
    Assert-SafeDestinationParent -RepositoryRoot $gitDirectory -Path $path
    return $path
}

function Read-ConfigurationReceipt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [string]$Configuration)

    $item = Get-ExistingItem $Path
    if ($null -eq $item) { return $null }
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Receipt '$Path' must be a regular file. Inspect it manually before retrying."
    }
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $document = [System.Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes))
        try {
            $rootNames = @('schemaVersion', 'configuration', 'installationId', 'updatedUtc', 'files', 'directories')
            $versionElement = [System.Text.Json.JsonElement]::new()
            if ($document.RootElement.ValueKind -eq [System.Text.Json.JsonValueKind]::Object -and
                $document.RootElement.TryGetProperty('schemaVersion', [ref]$versionElement) -and
                $versionElement.ValueKind -eq [System.Text.Json.JsonValueKind]::Number -and
                $versionElement.GetRawText() -ceq '4') {
                $rootNames += 'configurationRoot'
            }
            $root = Get-ReceiptPropertyMap $document.RootElement $rootNames "Receipt '$Path'"
            if ($root['schemaVersion'].ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or
                $root['schemaVersion'].GetRawText() -cnotin @('1', '2', '3', '4')) {
                throw 'schemaVersion must be the supported integer 1, 2, 3, or 4.'
            }
            $version = [int]$root['schemaVersion'].GetRawText()
            $configurationRoot = $null
            if ($version -ge 4) {
                $originFields = Get-ReceiptPropertyMap $root['configurationRoot'] @('path', 'identity') 'configurationRoot'
                $originPath = Get-ReceiptString $originFields 'path' 'configurationRoot'
                if (-not [IO.Path]::IsPathFullyQualified($originPath) -or $originPath -match '[\x00-\x1f]') {
                    throw 'configurationRoot.path: expected an absolute path.'
                }
                $originIdentity = Get-ReceiptString $originFields 'identity' 'configurationRoot'
                if ($originIdentity -cnotmatch '^[0-9a-f]{40}$') {
                    throw 'configurationRoot.identity: invalid object identity.'
                }
                $configurationRoot = [pscustomobject]@{ Path = $originPath; Identity = $originIdentity }
            }
            $name = Get-ReceiptString $root 'configuration' 'receipt'
            if (-not [string]::IsNullOrEmpty($Configuration) -and
                -not [string]::Equals($name, $Configuration, [StringComparison]::OrdinalIgnoreCase)) {
                throw "configuration '$name' does not match '$Configuration'."
            }
            $id = Get-ReceiptString $root 'installationId' 'receipt'
            $parsedId = [guid]::Empty
            if (-not [guid]::TryParseExact($id, 'D', [ref]$parsedId) -or $parsedId -eq [guid]::Empty) {
                throw 'installationId must be a nonempty UUID in D format.'
            }
            $timestamp = Get-ReceiptString $root 'updatedUtc' 'receipt'
            $parsedTime = [DateTimeOffset]::MinValue
            if (-not [DateTimeOffset]::TryParseExact($timestamp, 'O',
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$parsedTime) -or
                $parsedTime.Offset -ne [TimeSpan]::Zero) {
                throw 'updatedUtc must be a round-trip UTC timestamp.'
            }
            if ($root['files'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array -or
                $root['directories'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
                throw 'files and directories must be arrays.'
            }
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $files = [Collections.Generic.List[object]]::new()
            $index = 0
            foreach ($entry in $root['files'].EnumerateArray()) {
                $location = "files[$index]"
                $names = if ($version -eq 1) { @('destination', 'type', 'state') } elseif ($version -eq 2) {
                    @('destination', 'type', 'state', 'identity')
                } else {
                    @('destination', 'type', 'state', 'identity', 'provenance')
                }
                $fields = Get-ReceiptPropertyMap $entry $names $location
                $destination = ConvertTo-ReceiptRelativePath (Get-ReceiptString $fields 'destination' $location) "$location.destination"
                if (-not $seen.Add($destination)) { throw "$location.destination: duplicate path '$destination'." }
                $type = Get-ReceiptString $fields 'type' $location
                $state = Get-ReceiptString $fields 'state' $location
                if ($type -ceq 'Copy') {
                    if ($state -cnotmatch '^[0-9a-f]{64}$') { throw "$location.state: invalid SHA-256." }
                }
                elseif ($type -ceq 'SymbolicLink') {
                    if (-not [IO.Path]::IsPathRooted($state) -or $state -match '[\x00-\x1f]') {
                        throw "$location.state: expected an absolute link target."
                    }
                }
                else { throw "$location.type: unsupported object type '$type'." }
                $identity = if ($version -ge 2) {
                    $value = Get-ReceiptString $fields 'identity' $location
                    if ($value -cnotmatch '^[0-9a-f]{40}$') { throw "$location.identity: invalid object identity." }
                    $value
                } else { $null }
                $provenance = @()
                if ($version -ge 3) {
                    if ($fields['provenance'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
                        throw "$location.provenance: expected an array."
                    }
                    $parsedProvenance = [Collections.Generic.List[object]]::new()
                    foreach ($sourceEntry in $fields['provenance'].EnumerateArray()) {
                        $sourceFields = Get-ReceiptPropertyMap $sourceEntry @(
                            'provider', 'source', 'dependencyChains'
                        ) "$location.provenance"
                        $provider = Get-ReceiptString $sourceFields 'provider' "$location.provenance"
                        $source = ConvertTo-ReceiptRelativePath (
                            Get-ReceiptString $sourceFields 'source' "$location.provenance"
                        ) "$location.provenance.source"
                        if ($sourceFields['dependencyChains'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
                            throw "$location.provenance.dependencyChains: expected an array."
                        }
                        if ($sourceFields['dependencyChains'].GetArrayLength() -eq 0) {
                            throw "$location.provenance.dependencyChains: expected at least one package chain."
                        }
                        $parsedChains = [Collections.Generic.List[object]]::new()
                        foreach ($chain in $sourceFields['dependencyChains'].EnumerateArray()) {
                            if ($chain.ValueKind -ne [System.Text.Json.JsonValueKind]::Array -or
                                $chain.GetArrayLength() -eq 0) {
                                throw "$location.provenance.dependencyChains: each chain must be a nonempty array."
                            }
                            $parts = [Collections.Generic.List[string]]::new()
                            foreach ($part in $chain.EnumerateArray()) {
                                if ($part.ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
                                    [string]::IsNullOrWhiteSpace($part.GetString())) {
                                    throw "$location.provenance.dependencyChains: package names must be nonblank strings."
                                }
                                $parts.Add($part.GetString())
                            }
                            $parsedChains.Add($parts.ToArray())
                        }
                        $parsedProvenance.Add([pscustomobject]@{
                            ProviderPackage = $provider
                            SourceRelativePath = $source
                            DependencyChains = $parsedChains.ToArray()
                        })
                    }
                    if ($parsedProvenance.Count -eq 0) {
                        $parsedProvenance.Add([pscustomobject]@{
                            ProviderPackage = $null; SourceRelativePath = $null; DependencyChains = @()
                        })
                    }
                    $provenance = $parsedProvenance.ToArray()
                }
                $files.Add([pscustomobject]@{
                    Destination = $destination; Type = $type; State = $state; Identity = $identity
                    Provenance = $provenance
                })
                $index++
            }
            $directories = [Collections.Generic.List[object]]::new()
            $index = 0
            foreach ($entry in $root['directories'].EnumerateArray()) {
                $location = "directories[$index]"
                if ($version -eq 1) {
                    if ($entry.ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
                        throw "${location}: expected a string."
                    }
                    $directory = ConvertTo-ReceiptRelativePath $entry.GetString() $location
                    $value = $directory
                }
                else {
                    $fields = Get-ReceiptPropertyMap $entry @('destination', 'identity') $location
                    $directory = ConvertTo-ReceiptRelativePath (Get-ReceiptString $fields 'destination' $location) "$location.destination"
                    $identity = Get-ReceiptString $fields 'identity' $location
                    if ($identity -cnotmatch '^[0-9a-f]{40}$') { throw "$location.identity: invalid object identity." }
                    $value = [pscustomobject]@{ Destination = $directory; Identity = $identity }
                }
                if (-not $seen.Add($directory)) { throw "directories[$index]: duplicate path '$directory'." }
                $directories.Add($value)
                $index++
            }
            $comparison = [StringComparison]::OrdinalIgnoreCase
            foreach ($file in $files) {
                foreach ($other in $seen) {
                    if ($other.StartsWith($file.Destination + [IO.Path]::DirectorySeparatorChar, $comparison)) {
                        throw "Receipt file destination conflicts with a descendant path: $($file.Destination)."
                    }
                }
            }
            return [pscustomobject]@{
                Path = $Path; OriginalBytes = $bytes; SchemaVersion = $version
                Configuration = $name; InstallationId = $id; ConfigurationRoot = $configurationRoot
                UpdatedUtc = $timestamp; Files = $files.ToArray(); Directories = $directories.ToArray()
            }
        }
        finally { $document.Dispose() }
    }
    catch {
        throw "Invalid receipt '$Path': $($_.Exception.Message) Inspect and resolve it manually before retrying."
    }
}

function Assert-ConfigurationReceiptState {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Receipt, [Parameter(Mandatory)][string]$ProjectRoot,
        [switch]$AllowMissing)

    $root = [IO.Path]::GetFullPath($ProjectRoot)
    foreach ($entry in $Receipt.Files) {
        $relative = ConvertTo-ReceiptRelativePath $entry.Destination 'receipt destination'
        $path = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not (Test-PathIsWithinDirectory -ParentPath $root -ChildPath $path)) {
            throw "Receipt destination escapes the project: $relative"
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
        $item = Get-ExistingItem $path
        if ($null -eq $item) {
            if ($AllowMissing) { continue }
            throw "Receipt conflict: installed object is missing: $path"
        }
        if ($entry.Type -ceq 'Copy') {
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Receipt conflict: expected a regular file: $path"
            }
            $actual = [Convert]::ToHexString(
                [Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($path))
            ).ToLowerInvariant()
            if ($actual -cne $entry.State) { throw "Receipt conflict: installed file has changed: $path" }
        }
        elseif ($entry.Type -ceq 'SymbolicLink') {
            if ($item.LinkType -ne 'SymbolicLink' -or [string]$item.Target -cne $entry.State) {
                throw "Receipt conflict: symbolic link or its target has changed: $path"
            }
        }
        else { throw "Receipt conflict: invalid object type at $path" }
        if ($Receipt.SchemaVersion -ge 2 -and (Get-ReceiptObjectIdentity -Path $path) -cne $entry.Identity) {
            throw "Receipt conflict: installed object identity has changed: $path"
        }
    }
    foreach ($directory in $Receipt.Directories) {
        $relative = ConvertTo-ReceiptRelativePath $(if ($Receipt.SchemaVersion -ge 2) {
            $directory.Destination
        } else { $directory }) 'receipt directory'
        $path = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not (Test-PathIsWithinDirectory -ParentPath $root -ChildPath $path)) {
            throw "Receipt directory escapes the project: $relative"
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
        $item = Get-ExistingItem $path
        if ($null -eq $item -and $AllowMissing) { continue }
        if ($null -eq $item -or -not $item.PSIsContainer -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Receipt conflict: installed directory is missing or unsafe: $path"
        }
        if ($Receipt.SchemaVersion -ge 2 -and (Get-ReceiptObjectIdentity -Path $path) -cne $directory.Identity) {
            throw "Receipt conflict: installed directory identity has changed: $path"
        }
    }
}

function Get-ConfigurationReceiptCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectRoot)

    $probePath = Get-ConfigurationReceiptPath -ProjectRoot $ProjectRoot -Configuration '__catalog_probe__'
    $directory = Split-Path -Parent $probePath
    $item = Get-ExistingItem $directory
    if ($null -eq $item) { return @() }
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Receipt directory must be a regular directory: $directory"
    }

    $receipts = [Collections.Generic.List[object]]::new()
    foreach ($entry in @(Get-ChildItem -LiteralPath $directory -Force | Sort-Object Name)) {
        if ($entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $entry.Name -cnotmatch '^[0-9a-f]{64}\.json$') {
            throw "Unexpected item in receipt directory '$directory': $($entry.Name). Inspect it manually before retrying."
        }
        $receipt = Read-ConfigurationReceipt -Path $entry.FullName
        $expected = Get-ConfigurationReceiptPath -ProjectRoot $ProjectRoot -Configuration $receipt.Configuration
        if (-not [string]::Equals($entry.FullName, $expected, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Receipt '$($entry.FullName)' is not stored under the expected configuration identity. Inspect it manually before retrying."
        }
        $receipts.Add($receipt)
    }
    $claimsByDestination = [Collections.Generic.Dictionary[string, Collections.Generic.List[object]]]::new(
        [StringComparer]::OrdinalIgnoreCase
    )
    foreach ($receipt in $receipts) {
        foreach ($file in $receipt.Files) {
            if (-not $claimsByDestination.ContainsKey($file.Destination)) {
                $claimsByDestination.Add($file.Destination, [Collections.Generic.List[object]]::new())
            }
            $claimsByDestination[$file.Destination].Add([pscustomobject]@{
                Receipt = $receipt
                File = $file
            })
        }
    }
    foreach ($destination in $claimsByDestination.Keys) {
        $claims = $claimsByDestination[$destination]
        if ($claims.Count -lt 2) { continue }
        $first = $claims[0]
        foreach ($claim in $claims | Select-Object -Skip 1) {
            if ($first.Receipt.SchemaVersion -lt 3 -or $claim.Receipt.SchemaVersion -lt 3 -or
                $first.File.Type -cne $claim.File.Type -or $first.File.State -cne $claim.File.State -or
                $first.File.Identity -cne $claim.File.Identity -or
                @($first.File.Provenance | Where-Object ProviderPackage).Count -eq 0 -or
                @($claim.File.Provenance | Where-Object ProviderPackage).Count -eq 0) {
                throw "Receipt ownership conflict: shared destination '$destination' has incompatible ownership claims."
            }
        }
    }
    foreach ($receipt in $receipts) {
        $directories = @($receipt.Directories | ForEach-Object {
            if ($receipt.SchemaVersion -eq 1) { $_ } else { $_.Destination }
        })
        Assert-ReceiptOwnershipAvailable -Catalog $receipts.ToArray() `
            -Destinations @($receipt.Files | ForEach-Object { $_.Destination }) `
            -Directories $directories -Configuration $receipt.Configuration -AllowSharedFiles
    }
    return $receipts.ToArray()
}

function Get-ReceiptObjectIdentity {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not $IsWindows) {
        throw 'Reliable receipt object identity is currently available only on Windows.'
    }
    if ($null -eq ('DeveloperEnvironment.ReceiptFileIdentity' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace DeveloperEnvironment {
    public static class ReceiptFileIdentity {
        [StructLayout(LayoutKind.Sequential)]
        private struct FileTime {
            public uint Low;
            public uint High;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct FileInformation {
            public uint Attributes;
            public FileTime CreationTime;
            public FileTime LastAccessTime;
            public FileTime LastWriteTime;
            public uint VolumeSerialNumber;
            public uint FileSizeHigh;
            public uint FileSizeLow;
            public uint NumberOfLinks;
            public uint FileIndexHigh;
            public uint FileIndexLow;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(
            string path, uint access, uint share, IntPtr security, uint creation,
            uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(
            SafeFileHandle handle, out FileInformation information);

        public static string Read(string path) {
            const uint FileReadAttributes = 0x80;
            const uint ShareReadWriteDelete = 0x7;
            const uint OpenExisting = 3;
            const uint BackupSemantics = 0x02000000;
            const uint OpenReparsePoint = 0x00200000;
            using (SafeFileHandle handle = CreateFileW(path, FileReadAttributes, ShareReadWriteDelete,
                    IntPtr.Zero, OpenExisting, BackupSemantics | OpenReparsePoint, IntPtr.Zero)) {
                if (handle.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
                FileInformation info;
                if (!GetFileInformationByHandle(handle, out info))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                if ((info.FileIndexHigh == 0 && info.FileIndexLow == 0) ||
                    (info.CreationTime.High == 0 && info.CreationTime.Low == 0))
                    throw new InvalidOperationException("The filesystem did not provide a usable file identifier and creation time.");
                return String.Format("{0:x8}{1:x8}{2:x8}{3:x8}{4:x8}",
                    info.VolumeSerialNumber, info.FileIndexHigh, info.FileIndexLow,
                    info.CreationTime.High, info.CreationTime.Low);
            }
        }
    }
}
'@
    }
    try { return [DeveloperEnvironment.ReceiptFileIdentity]::Read([IO.Path]::GetFullPath($Path)) }
    catch { throw "Cannot establish receipt object identity at '$Path': $($_.Exception.Message)" }
}

function Get-ConfigurationRootOrigin {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigurationRoot)

    $path = [IO.Path]::GetFullPath($ConfigurationRoot).TrimEnd([IO.Path]::DirectorySeparatorChar,
        [IO.Path]::AltDirectorySeparatorChar)
    if ($path.EndsWith(':')) { $path += [IO.Path]::DirectorySeparatorChar }
    $item = Get-ExistingItem $path
    if ($null -eq $item -or -not $item.PSIsContainer -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Configuration root must be an existing regular directory to record installation origin: $path"
    }
    return [ordered]@{ path = $path; identity = Get-ReceiptObjectIdentity -Path $path }
}

function Add-ConfigurationRootOrigin {
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.Specialized.OrderedDictionary]$Data, [Parameter(Mandatory)]$Receipt)

    if ($Receipt.SchemaVersion -lt 4) { return }
    $Data.Insert(3, 'configurationRoot', [ordered]@{
        path = $Receipt.ConfigurationRoot.Path
        identity = $Receipt.ConfigurationRoot.Identity
    })
}

function Assert-ReceiptOwnershipAvailable {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Catalog,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Destinations,
        [AllowEmptyCollection()][string[]]$Directories = @(),
        [string]$Configuration,
        [switch]$AllowSharedFiles
    )

    $separator = [IO.Path]::DirectorySeparatorChar
    $comparison = [StringComparison]::OrdinalIgnoreCase
    foreach ($receipt in $Catalog) {
        if (-not [string]::IsNullOrEmpty($Configuration) -and
            [string]::Equals($receipt.Configuration, $Configuration, $comparison)) { continue }
        foreach ($destination in $Destinations) {
            foreach ($file in $receipt.Files) {
                if ([string]::Equals($destination, $file.Destination, $comparison) -or
                    $destination.StartsWith("$($file.Destination)$separator", $comparison) -or
                    $file.Destination.StartsWith("$destination$separator", $comparison)) {
                    if ($AllowSharedFiles -and
                        [string]::Equals($destination, $file.Destination, $comparison)) { continue }
                    throw "Receipt ownership conflict: '$destination' overlaps configuration '$($receipt.Configuration)' at '$($file.Destination)'."
                }
            }
            foreach ($directory in $receipt.Directories) {
                $path = if ($receipt.SchemaVersion -eq 1) { $directory } else { $directory.Destination }
                if ([string]::Equals($destination, $path, $comparison) -or
                    $path.StartsWith("$destination$separator", $comparison)) {
                    throw "Receipt ownership conflict: '$destination' overlaps a directory owned by configuration '$($receipt.Configuration)' at '$path'."
                }
            }
        }
        foreach ($directory in $Directories) {
            foreach ($file in $receipt.Files) {
                if ([string]::Equals($directory, $file.Destination, $comparison) -or
                    $directory.StartsWith("$($file.Destination)$separator", $comparison)) {
                    throw "Receipt ownership conflict: directory '$directory' overlaps file '$($file.Destination)' owned by configuration '$($receipt.Configuration)'."
                }
            }
            foreach ($ownedDirectory in $receipt.Directories) {
                $path = if ($receipt.SchemaVersion -eq 1) { $ownedDirectory } else { $ownedDirectory.Destination }
                if ([string]::Equals($directory, $path, $comparison)) {
                    throw "Receipt ownership conflict: directory '$directory' is already owned by configuration '$($receipt.Configuration)'."
                }
            }
        }
    }
}

Export-ModuleMember -Function Get-ConfigurationReceiptPath, Read-ConfigurationReceipt, Assert-ConfigurationReceiptState, Get-ConfigurationReceiptCatalog, Get-ReceiptObjectIdentity, Assert-ReceiptOwnershipAvailable, Get-ConfigurationRootOrigin, Add-ConfigurationRootOrigin
