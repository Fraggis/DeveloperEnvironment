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

function Get-ManifestPattern {
    param($Properties, [string]$Property, [string]$Location, [string[]]$Default = @())

    if (-not $Properties.ContainsKey($Property)) { return ,$Default }
    if ($Properties[$Property].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
        throw "${Location}.${Property}: must be an array of glob patterns."
    }
    $patterns = [Collections.Generic.List[object]]::new()
    $index = 0
    foreach ($element in $Properties[$Property].EnumerateArray()) {
        $patternLocation = "${Location}.${Property}[$index]"
        if ($element.ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
            [string]::IsNullOrWhiteSpace($element.GetString())) {
            throw "${patternLocation}: must be a nonblank glob pattern."
        }
        $value = $element.GetString()
        if ($value.Contains('\') -or $value.StartsWith('/') -or $value -match '[\[\]`]' -or
            ($value -match '\*\*' -and @($value.Split('/') | Where-Object { $_ -ne '**' -and $_.Contains('**') }).Count -gt 0)) {
            throw "${patternLocation}: invalid glob pattern '$value'; use / separators and ** only as a whole component."
        }
        $null = ConvertTo-ManifestPath ($value.Replace('*', 'x').Replace('?', 'x')) $patternLocation
        $patterns.Add($value)
        $index++
    }
    return ,$patterns.ToArray()
}

function Test-ManifestGlob {
    param([string]$Path, [string[]]$Patterns)

    $parts = $Path.Split('/')
    foreach ($pattern in $Patterns) {
        $segments = $pattern.Split('/')
        $matched = [bool[]]::new($parts.Length + 1)
        $matched[0] = $true
        foreach ($segment in $segments) {
            $next = [bool[]]::new($parts.Length + 1)
            if ($segment -ceq '**') {
                $next[0] = $matched[0]
                for ($i = 1; $i -le $parts.Length; $i++) {
                    $next[$i] = $matched[$i] -or $next[$i - 1]
                }
            }
            else {
                $wildcard = [Management.Automation.WildcardPattern]::new(
                    $segment, [Management.Automation.WildcardOptions]::IgnoreCase -bor
                    [Management.Automation.WildcardOptions]::CultureInvariant)
                for ($i = 1; $i -le $parts.Length; $i++) {
                    $next[$i] = $matched[$i - 1] -and $wildcard.IsMatch($parts[$i - 1])
                }
            }
            $matched = $next
        }
        if ($matched[$parts.Length]) { return $true }
    }
    return $false
}

function Get-ManifestGlobFile {
    param([IO.DirectoryInfo]$Package, $Properties, [string]$Location)

    $include = Get-ManifestPattern $Properties 'include' $Location @('**/*')
    $exclude = Get-ManifestPattern $Properties 'exclude' $Location
    $links = Get-ManifestPattern $Properties 'links' $Location
    $filesRoot = Join-Path $Package.FullName 'Files'
    $rootItem = Get-ManifestExistingItem $filesRoot
    if ($null -eq $rootItem -or $rootItem -isnot [IO.DirectoryInfo] -or
        ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "${Location}.Files: must be an existing directory without a reparse point."
    }

    $paths = [Collections.Generic.List[string]]::new()
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($filesRoot)
    while ($pending.Count -gt 0) {
        foreach ($item in Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "${Location}.Files: source path is a reparse point: $($item.FullName)"
            }
            if ($item -is [IO.DirectoryInfo]) { $pending.Push($item.FullName) }
            elseif ($item -is [IO.FileInfo]) {
                $paths.Add([IO.Path]::GetRelativePath($filesRoot, $item.FullName).Replace('\', '/'))
            }
            else { throw "${Location}.Files: source is not a regular file or directory: $($item.FullName)" }
        }
    }
    $paths.Sort([StringComparer]::Ordinal)
    $files = [Collections.Generic.List[object]]::new()
    $destinations = [Collections.Generic.List[string]]::new()
    foreach ($path in $paths) {
        if (Test-ManifestGlob $path $exclude) { continue }
        $isLink = Test-ManifestGlob $path $links
        if (-not $isLink -and -not (Test-ManifestGlob $path $include)) { continue }
        $destination = ConvertTo-ManifestPath $path "${Location}.Files"
        foreach ($previous in $destinations) {
            $separator = [IO.Path]::DirectorySeparatorChar
            if ([string]::Equals($destination, $previous, [StringComparison]::OrdinalIgnoreCase) -or
                $destination.StartsWith("$previous$separator", [StringComparison]::OrdinalIgnoreCase) -or
                $previous.StartsWith("$destination$separator", [StringComparison]::OrdinalIgnoreCase)) {
                throw "${Location}.Files: destination '$destination' conflicts with '$previous'."
            }
        }
        $destinations.Add($destination)
        $files.Add([pscustomobject]@{
                SourcePath = [IO.Path]::GetFullPath((Join-Path $filesRoot $destination))
                Destination = $destination
                InstallMode = if ($isLink) { 'SymbolicLink' } else { 'Copy' }
                ExcludeFromGit = $true
            })
    }
    return ,$files.ToArray()
}

function Read-ConfigurationPackage {
    param([IO.DirectoryInfo]$Package, [string]$ManifestName, [switch]$AllowMissingSources)

    $location = "Package '$($Package.Name)'"
    if ($Package.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "${location}: package directory is a reparse point."
    }
    $manifestPath = Join-Path $Package.FullName $ManifestName
    $manifest = Get-Item -LiteralPath $manifestPath -Force -ErrorAction Stop
    if ($manifest.PSIsContainer -or ($manifest.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "${location}: $ManifestName must be a regular file without a reparse point."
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
        throw "${location}: $ManifestName is not strict JSON: $($_.Exception.Message)"
    }
    try {
        $properties = Get-ManifestObject $document.RootElement @('schemaVersion', 'name', 'description', 'files', 'include', 'exclude', 'links') $location
        if (($properties.ContainsKey('schemaVersion') -and (
            $properties['schemaVersion'].ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or
            $properties['schemaVersion'].GetRawText() -cne '1')) -or
            (-not $properties.ContainsKey('schemaVersion') -and $ManifestName -ceq 'configuration.json')) {
            throw "${location}.schemaVersion: must be the integer 1."
        }
        $name = Get-ManifestString $properties 'name' $location
        $description = Get-ManifestString $properties 'description' $location
        if (-not $properties.ContainsKey('files')) {
            $resolved = Get-ManifestGlobFile $Package $properties $location
            return [pscustomobject]@{
                Name = $name; Description = $description; PackagePath = $Package.FullName; Files = $resolved
            }
        }
        foreach ($property in @('include', 'exclude', 'links')) {
            if ($properties.ContainsKey($property)) {
                throw "${location}.${property}: cannot be combined with legacy files mappings."
            }
        }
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
                    if ($AllowMissingSources) {
                        for ($remaining = $part + 1; $remaining -lt $components.Length; $remaining++) {
                            $current = Join-Path $current $components[$remaining]
                        }
                        break
                    }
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
        throw "${location}: invalid ${ManifestName}: $($_.Exception.Message)"
    }
    finally {
        $document.Dispose()
    }
}

function Get-ConfigurationManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration,
        [switch]$AllowMissingSources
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
        $manifestNames = @(@('configuration.json', 'manifest.json') | Where-Object {
                $null -ne (Get-ManifestExistingItem (Join-Path $directory.FullName $_))
            })
        if ($manifestNames.Count -eq 0) { continue }
        if ($manifestNames.Count -gt 1) {
            throw "Package '$($directory.Name)': contains both configuration.json and manifest.json."
        }
        $package = Read-ConfigurationPackage $directory $manifestNames[0] -AllowMissingSources:$AllowMissingSources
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
