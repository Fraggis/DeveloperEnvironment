#Requires -Version 7.0
Set-StrictMode -Version Latest

function Get-ManifestExistingItem {
    param([string]$Path)

    try {
        return Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    }
    catch [System.Management.Automation.ItemNotFoundException] {
        return $null
    }
}

function Get-ManifestObject {
    param($Element, [string[]]$Allowed, [string]$Location)

    if ($Element.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
        throw "${Location}: must be an object."
    }
    $properties = [Collections.Generic.Dictionary[string, System.Text.Json.JsonElement]]::new(
        [StringComparer]::Ordinal
    )
    foreach ($property in $Element.EnumerateObject()) {
        if ($properties.ContainsKey($property.Name)) {
            throw "${Location}: duplicate property '$($property.Name)'."
        }
        if (-not [Linq.Enumerable]::Contains([string[]]$Allowed, $property.Name, [StringComparer]::Ordinal)) {
            throw "${Location}: unknown property '$($property.Name)'."
        }
        $properties.Add($property.Name, $property.Value)
    }
    return ,$properties
}

function Get-ManifestString {
    param($Properties, [string]$Property, [string]$Location)

    if (-not $Properties.ContainsKey($Property) -or
        $Properties[$Property].ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
        throw "${Location}.${Property}: must be a nonblank string."
    }
    $value = $Properties[$Property].GetString()
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "${Location}.${Property}: must be a nonblank string."
    }
    return $value
}

function ConvertTo-ManifestPath {
    param([string]$Value, [string]$Location)

    # Apply Windows path restrictions on all platforms so manifests are portable.
    if ([IO.Path]::IsPathRooted($Value) -or $Value -match '^[A-Za-z]:' -or
        $Value.StartsWith('\') -or $Value.StartsWith('/')) {
        throw "${Location}: must be a relative file path."
    }
    $segments = $Value -split '[\\/]'
    foreach ($segment in $segments) {
        if ([string]::IsNullOrEmpty($segment) -or $segment -eq '.' -or $segment -eq '..' -or
            $segment -match '[\x00-\x1f<>:"|?*]' -or $segment -match '[. ]$' -or
            $segment -match '^(?i:CON|PRN|AUX|NUL|COM[1-9\u00b9\u00b2\u00b3]|LPT[1-9\u00b9\u00b2\u00b3])(?:\..*)?$' -or
            $segment -ieq '.git' -or $segment -ieq '.gitignore') {
            throw "${Location}: invalid or reserved file path component '$segment'."
        }
    }
    return $segments -join [IO.Path]::DirectorySeparatorChar
}

function Read-ConfigurationPackage {
    param([IO.DirectoryInfo]$Package)

    $location = "Package '$($Package.Name)'"
    if ($Package.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "${location}: package directory is a reparse point."
    }
    $manifestPath = Join-Path $Package.FullName 'configuration.json'
    $manifest = Get-Item -LiteralPath $manifestPath -Force -ErrorAction Stop
    if ($manifest.PSIsContainer -or ($manifest.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "${location}: configuration.json must be a regular file without a reparse point."
    }
    try {
        $bytes = [IO.File]::ReadAllBytes($manifestPath)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $bytes = [byte[]]($bytes | Select-Object -Skip 3)
        }
        $null = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        $document = [System.Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes))
    }
    catch {
        throw "${location}: configuration.json is not strict JSON: $($_.Exception.Message)"
    }
    try {
        $properties = Get-ManifestObject $document.RootElement @('schemaVersion', 'name', 'description', 'files') $location
        if (-not $properties.ContainsKey('schemaVersion') -or
            $properties['schemaVersion'].ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or
            $properties['schemaVersion'].GetRawText() -cne '1') {
            throw "${location}.schemaVersion: must be the integer 1."
        }
        $name = Get-ManifestString $properties 'name' $location
        $description = Get-ManifestString $properties 'description' $location
        if (-not $properties.ContainsKey('files') -or
            $properties['files'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array -or
            $properties['files'].GetArrayLength() -eq 0) {
            throw "${location}.files: must be a nonempty array."
        }

        $files = [Collections.Generic.List[object]]::new()
        $destinations = [Collections.Generic.List[string]]::new()
        $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        $index = 0
        foreach ($entry in $properties['files'].EnumerateArray()) {
            $fileLocation = "${location}.files[$index]"
            $fields = Get-ManifestObject $entry @('source', 'destination', 'installMode', 'excludeFromGit') $fileLocation
            $source = ConvertTo-ManifestPath (Get-ManifestString $fields 'source' $fileLocation) "$fileLocation.source"
            $destination = ConvertTo-ManifestPath (Get-ManifestString $fields 'destination' $fileLocation) "$fileLocation.destination"
            $mode = 'Copy'
            if ($fields.ContainsKey('installMode')) {
                $mode = Get-ManifestString $fields 'installMode' $fileLocation
                if ($mode -cne 'Copy' -and $mode -cne 'SymbolicLink') {
                    throw "${fileLocation}.installMode: must be exactly Copy or SymbolicLink."
                }
            }
            $exclude = $true
            if ($fields.ContainsKey('excludeFromGit')) {
                if ($fields['excludeFromGit'].ValueKind -notin @(
                        [System.Text.Json.JsonValueKind]::True, [System.Text.Json.JsonValueKind]::False)) {
                    throw "${fileLocation}.excludeFromGit: must be a Boolean."
                }
                $exclude = $fields['excludeFromGit'].GetBoolean()
            }
            foreach ($previous in $destinations) {
                $separator = [IO.Path]::DirectorySeparatorChar
                if ([string]::Equals($destination, $previous, $comparison) -or
                    $destination.StartsWith("$previous$separator", $comparison) -or
                    $previous.StartsWith("$destination$separator", $comparison)) {
                    throw "${fileLocation}.destination: conflicts with destination '$previous'."
                }
            }
            $destinations.Add($destination)

            $current = $Package.FullName
            $components = $source.Split([IO.Path]::DirectorySeparatorChar)
            for ($part = 0; $part -lt $components.Length; $part++) {
                $current = Join-Path $current $components[$part]
                $item = Get-ManifestExistingItem $current
                if ($null -eq $item) {
                    throw "${fileLocation}.source: path does not exist: $current"
                }
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    throw "${fileLocation}.source: path traverses a reparse point: $current"
                }
                if ($part -lt $components.Length - 1 -and -not $item.PSIsContainer) {
                    throw "${fileLocation}.source: parent is not a directory: $current"
                }
                if ($part -eq $components.Length - 1 -and ($item.PSIsContainer -or $item -isnot [IO.FileInfo])) {
                    throw "${fileLocation}.source: must be a regular file: $current"
                }
            }
            $files.Add([pscustomobject]@{
                    SourcePath     = [IO.Path]::GetFullPath($current)
                    Destination    = $destination
                    InstallMode    = $mode
                    ExcludeFromGit = $exclude
                })
            $index++
        }
        return [pscustomobject]@{
            Name        = $name
            Description = $description
            PackagePath = $Package.FullName
            Files       = $files.ToArray()
        }
    }
    catch {
        if ($_.Exception.Message.StartsWith($location, [StringComparison]::Ordinal)) { throw }
        throw "${location}: invalid configuration.json: $($_.Exception.Message)"
    }
    finally {
        $document.Dispose()
    }
}

function Get-ConfigurationManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration
    )

    if ([string]::IsNullOrWhiteSpace($Configuration)) {
        throw 'Configuration must be a nonblank package name.'
    }
    $root = Get-Item -LiteralPath $ConfigurationRoot -Force -ErrorAction Stop
    if ($root -isnot [IO.DirectoryInfo] -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "ConfigurationRoot must be a directory without a reparse point: $ConfigurationRoot"
    }
    $packages = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($directory in Get-ChildItem -LiteralPath $root.FullName -Directory -Force) {
        $manifestPath = Join-Path $directory.FullName 'configuration.json'
        if ($null -eq (Get-ManifestExistingItem $manifestPath)) { continue }
        $package = Read-ConfigurationPackage $directory
        if ($packages.ContainsKey($package.Name)) {
            throw "Package '$($directory.Name)'.name: duplicate configuration name '$($package.Name)' (also in '$($packages[$package.Name].PackagePath)')."
        }
        $packages.Add($package.Name, $package)
    }
    if (-not $packages.ContainsKey($Configuration)) {
        throw "Configuration '$Configuration' was not found in '$($root.FullName)'."
    }
    return $packages[$Configuration]
}

Export-ModuleMember -Function Get-ConfigurationManifest
