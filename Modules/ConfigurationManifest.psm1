#Requires -Version 7.7.1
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

function Assert-MergeMarkerTemplate {
    param($Value, [string]$Location)

    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value) -or
        $Value -match '[\r\n\u0085\u2028\u2029]' -or $Value -cnotmatch '^([^{}]|\{PackageId\})+$') {
        throw "${Location}: must be a nonblank single-line marker template using only the {PackageId} token."
    }
}

function Assert-UniqueDefaultsJsonProperties {
    param([System.Text.Json.JsonElement]$Element, [string]$Location)

    if ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($property in $Element.EnumerateObject()) {
            if (-not $names.Add($property.Name)) {
                throw "Merge defaults resource has duplicate property '$($property.Name)' at $Location."
            }
            Assert-UniqueDefaultsJsonProperties $property.Value "$Location.$($property.Name)"
        }
    }
    elseif ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        $index = 0
        foreach ($item in $Element.EnumerateArray()) {
            Assert-UniqueDefaultsJsonProperties $item "$Location[$index]"
            $index++
        }
    }
}

function Read-MergeDefaults {
    param([string]$DefaultsPath)

    if ([string]::IsNullOrWhiteSpace($DefaultsPath)) {
        $DefaultsPath = Join-Path $PSScriptRoot '..\Resources\Defaults.json'
    }
    if (-not (Test-Path -LiteralPath $DefaultsPath -PathType Leaf)) {
        throw "Merge defaults resource is missing: $DefaultsPath"
    }
    $defaultsDocument = $null
    try {
        $defaultsBytes = [IO.File]::ReadAllBytes($DefaultsPath)
        $defaultsDocument = [System.Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($defaultsBytes))
        Assert-UniqueDefaultsJsonProperties $defaultsDocument.RootElement 'Defaults'
        $data = [Text.UTF8Encoding]::new($false, $true).GetString($defaultsBytes) |
            ConvertFrom-Json -AsHashtable -ErrorAction Stop
    }
    catch { throw "Merge defaults resource is invalid JSON: $($_.Exception.Message)" }
    finally { if ($null -ne $defaultsDocument) { $defaultsDocument.Dispose() } }
    if ($data -isnot [System.Collections.IDictionary] -or
        ($data.schemaVersion -isnot [int] -and $data.schemaVersion -isnot [long]) -or $data.schemaVersion -ne 1 -or
        ($data.defaultsVersion -isnot [int] -and $data.defaultsVersion -isnot [long]) -or $data.defaultsVersion -lt 1 -or
        $data.formats -isnot [System.Collections.IDictionary]) {
        throw 'Merge defaults resource must have schemaVersion 1, a positive defaultsVersion, and a formats object.'
    }
    foreach ($key in $data.Keys) {
        if ($key -cnotin @('schemaVersion', 'defaultsVersion', 'formats')) {
            throw "Merge defaults resource has unknown property '$key'."
        }
    }
    $extensions = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($formatId in $data.formats.Keys) {
        if ($formatId -cnotmatch '^[a-z][a-z0-9-]*$') { throw "Merge defaults format identifier is invalid: $formatId" }
        $format = $data.formats[$formatId]
        if ($format -isnot [System.Collections.IDictionary] -or
            $format.extensions -isnot [array] -or $format.mergeSupported -isnot [bool]) {
            throw "Merge defaults format '$formatId' must define extensions and Boolean mergeSupported."
        }
        foreach ($key in $format.Keys) {
            if ($key -cnotin @('extensions', 'mergeSupported', 'markers')) {
                throw "Merge defaults format '$formatId' has unknown property '$key'."
            }
        }
        if ($format.mergeSupported) {
            if ($formatId -ceq 'custom' -and -not $format.Contains('markers')) {
                # Custom formats intentionally have no defaults; every manifest must provide its own pair.
            }
            elseif (-not $format.Contains('markers') -or
                $format.markers -isnot [System.Collections.IDictionary] -or
                -not $format.markers.Contains('start') -or -not $format.markers.Contains('end')) {
                throw "Merge defaults format '$formatId' requires start/end marker templates."
            }
            if ($format.Contains('markers')) {
                foreach ($key in $format.markers.Keys) {
                    if ($key -cnotin @('start', 'end')) { throw "Merge defaults format '$formatId' has unknown marker property '$key'." }
                }
                Assert-MergeMarkerTemplate $format.markers.start "Defaults.formats.$formatId.markers.start"
                Assert-MergeMarkerTemplate $format.markers.end "Defaults.formats.$formatId.markers.end"
                if ($format.markers.start -ceq $format.markers.end) { throw "Merge defaults format '$formatId' markers must differ." }
            }
        }
        elseif ($format.Contains('markers')) {
            throw "Merge defaults format '$formatId' cannot declare markers when mergeSupported is false."
        }
        foreach ($extension in $format.extensions) {
            if ($extension -isnot [string] -or $extension -cnotmatch '^\.[A-Za-z0-9][A-Za-z0-9-]*$') {
                throw "Merge defaults format '$formatId' contains an invalid extension."
            }
            if ($extensions.ContainsKey($extension)) {
                throw "Merge defaults extension '$extension' is assigned to multiple formats."
            }
            $extensions.Add($extension, $formatId)
        }
    }
    return [pscustomobject]@{ Data = $data; Extensions = $extensions }
}

function Resolve-MergeConfiguration {
    param($FileFields, [string]$Destination, [string]$PackageId, [string]$Location, $Defaults)

    $formatId = $null
    if ($FileFields.ContainsKey('format')) {
        $formatId = Get-ManifestString $FileFields 'format' $Location
        if (@($Defaults.Data.formats.Keys | Where-Object { $_ -ceq $formatId }).Count -ne 1) {
            throw "${Location}.format: unknown format '$formatId'."
        }
    }
    else {
        $extension = [IO.Path]::GetExtension($Destination)
        if (-not $Defaults.Extensions.ContainsKey($extension)) {
            throw "${Location}.format: destination extension '$extension' is unknown; specify format explicitly."
        }
        $formatId = $Defaults.Extensions[$extension]
    }
    $format = $Defaults.Data.formats[$formatId]
    if (-not $format.mergeSupported) { throw "${Location}.format: format '$formatId' does not support managed-section merging." }
    $markers = $null
    if ($FileFields.ContainsKey('markers')) {
        $markers = Get-ManifestObject $FileFields['markers'] @('start', 'end') "${Location}.markers"
        if ($markers.Count -ne 2) { throw "${Location}.markers: both start and end are required." }
        $start = Get-ManifestString $markers 'start' "${Location}.markers"
        $end = Get-ManifestString $markers 'end' "${Location}.markers"
    }
    elseif ($formatId -ceq 'custom') {
        throw "${Location}.markers: custom format requires explicit start and end markers."
    }
    elseif ($null -ne $format.markers) {
        $start = [string]$format.markers.start
        $end = [string]$format.markers.end
    }
    else { throw "${Location}.markers: format '$formatId' requires explicit start and end markers." }
    Assert-MergeMarkerTemplate $start "${Location}.markers.start"
    Assert-MergeMarkerTemplate $end "${Location}.markers.end"
    if ($start -ceq $end) { throw "${Location}.markers: start and end must differ." }
    $resolvedStart = $start.Replace('{PackageId}', $PackageId)
    $resolvedEnd = $end.Replace('{PackageId}', $PackageId)
    if ($resolvedStart -ceq $resolvedEnd) { throw "${Location}.markers: resolved start and end must differ." }
    return [pscustomobject]@{
        Strategy = 'merge'; Format = $formatId
        BeginMarker = $resolvedStart
        EndMarker = $resolvedEnd
        DefaultsVersion = $Defaults.Data.defaultsVersion
    }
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
            SourceRelativePath = Join-Path 'Files' $destination
                Destination = $destination
                InstallMode = if ($isLink) { 'SymbolicLink' } else { 'Copy' }
                Strategy = 'copy'
                Publishable = $false
                Format = $null
                BeginMarker = $null
                EndMarker = $null
                DefaultsVersion = $null
                ExcludeFromGit = $true
            })
    }
    return ,$files.ToArray()
}

function Read-ConfigurationPackage {
    param([IO.DirectoryInfo]$Package, [string]$ManifestName, [switch]$AllowMissingSources, [string]$DefaultsPath)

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
        $properties = Get-ManifestObject $document.RootElement @(
            'schemaVersion', 'id', 'name', 'previousNames', 'description', 'scope', 'managedSection', 'files', 'include', 'exclude', 'links', 'dependencies'
        ) $location
        $schemaVersion = 1
        if ($properties.ContainsKey('schemaVersion')) {
            if ($properties['schemaVersion'].ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or
                $properties['schemaVersion'].GetRawText() -notin @('1', '2')) {
                throw "${location}.schemaVersion: must be the integer 1 or 2."
            }
            $schemaVersion = [int]$properties['schemaVersion'].GetRawText()
        }
        elseif ($ManifestName -ceq 'configuration.json') {
            throw "${location}.schemaVersion: must be the integer 1 or 2."
        }
        $name = Get-ManifestString $properties 'name' $location
        $description = Get-ManifestString $properties 'description' $location
        if ($schemaVersion -eq 1 -and ($properties.ContainsKey('id') -or $properties.ContainsKey('previousNames'))) {
            throw "${location}: id and previousNames require schemaVersion 2."
        }
        $packageId = $null
        $previousNames = @()
        if ($schemaVersion -eq 2) {
            $packageId = Get-ManifestString $properties 'id' $location
            if ($packageId -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*(?:\.[a-z0-9]+(?:-[a-z0-9]+)*)+$') {
                throw "${location}.id: must be a lowercase reverse-domain-style identifier (for example, 'fraggis.codex')."
            }
            if (-not $properties.ContainsKey('files')) { throw "${location}.files: schema version 2 requires explicit file mappings." }
            if ($properties.ContainsKey('include') -or $properties.ContainsKey('exclude') -or $properties.ContainsKey('links')) {
                throw "${location}: schema version 2 uses explicit files and cannot contain include, exclude, or links."
            }
            if ($properties.ContainsKey('managedSection')) {
                throw "${location}.managedSection: schema version 2 uses per-file merge strategies and cannot declare managedSection."
            }
            if ($properties.ContainsKey('previousNames')) {
                if ($properties['previousNames'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
                    throw "${location}.previousNames: must be an array of nonblank package names."
                }
                $seenNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                $aliasIndex = 0
                foreach ($alias in $properties['previousNames'].EnumerateArray()) {
                    if ($alias.ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
                        [string]::IsNullOrWhiteSpace($alias.GetString())) {
                        throw "${location}.previousNames[$aliasIndex]: must be a nonblank package name."
                    }
                    $aliasName = $alias.GetString()
                    if ([string]::Equals($aliasName, $name, [StringComparison]::OrdinalIgnoreCase) -or
                        -not $seenNames.Add($aliasName)) {
                        throw "${location}.previousNames[$aliasIndex]: duplicate alias or alias conflicts with current name '$name'."
                    }
                    $previousNames += $aliasName
                    $aliasIndex++
                }
            }
        }
        $defaults = if ($schemaVersion -eq 2) { Read-MergeDefaults $DefaultsPath } else { $null }
        $scope = 'project'
        if ($properties.ContainsKey('scope')) {
            $scope = Get-ManifestString $properties 'scope' $location
            if ($scope -cnotin @('project', 'user')) {
                throw "${location}.scope: must be exactly 'project' or 'user'."
            }
        }
        $managedSection = $null
        if ($properties.ContainsKey('managedSection')) {
            $section = Get-ManifestObject $properties['managedSection'] @('beginMarker', 'endMarker') "${location}.managedSection"
            $begin = Get-ManifestString $section 'beginMarker' "${location}.managedSection"
            $end = Get-ManifestString $section 'endMarker' "${location}.managedSection"
            if ($begin -eq $end -or $begin -match '[\r\n]' -or $end -match '[\r\n]') {
                throw "${location}.managedSection: markers must be distinct single-line strings."
            }
            $managedSection = [pscustomobject]@{ BeginMarker = $begin; EndMarker = $end }
            if ($scope -ne 'user') { throw "${location}.managedSection: is supported only for user-scoped packages." }
        }
        $dependencies = [Collections.Generic.List[object]]::new()
        $dependencyNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        if ($properties.ContainsKey('dependencies')) {
            if ($properties['dependencies'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
                throw "${location}.dependencies: must be an array."
            }
            $dependencyIndex = 0
            foreach ($dependency in $properties['dependencies'].EnumerateArray()) {
                $dependencyLocation = "${location}.dependencies[$dependencyIndex]"
                $fields = Get-ManifestObject $dependency @('package', 'files') $dependencyLocation
                $packageName = Get-ManifestString $fields 'package' $dependencyLocation
                if (-not $dependencyNames.Add($packageName)) {
                    throw "${dependencyLocation}.package: duplicate dependency '$packageName'."
                }
                $selectedFiles = $null
                if ($fields.ContainsKey('files')) {
                    if ($fields['files'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
                        throw "${dependencyLocation}.files: must be an array of relative file paths."
                    }
                    $selectedFiles = [Collections.Generic.List[string]]::new()
                    $selectedNames = [Collections.Generic.HashSet[string]]::new(
                        $(if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal })
                    )
                    $fileIndex = 0
                    foreach ($selectedFile in $fields['files'].EnumerateArray()) {
                        $fileLocation = "${dependencyLocation}.files[$fileIndex]"
                        if ($selectedFile.ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
                            [string]::IsNullOrWhiteSpace($selectedFile.GetString())) {
                            throw "${fileLocation}: must be a nonblank relative file path."
                        }
                        $relativePath = ConvertTo-ManifestPath $selectedFile.GetString() $fileLocation
                        if (-not $selectedNames.Add($relativePath)) {
                            throw "${fileLocation}: duplicate selected file '$relativePath'."
                        }
                        $selectedFiles.Add($relativePath)
                        $fileIndex++
                    }
                }
                $dependencies.Add([pscustomobject]@{
                    Package = $packageName
                    Files = $selectedFiles
                    SelectAll = -not $fields.ContainsKey('files')
                })
                $dependencyIndex++
            }
        }
        if (-not $properties.ContainsKey('files')) {
            $resolved = Get-ManifestGlobFile $Package $properties $location
            if ($scope -eq 'user' -and @($resolved | Where-Object InstallMode -ne 'Copy').Count -gt 0) {
                throw "${location}: user-scoped packages cannot contain symbolic-link files."
            }
            return [pscustomobject]@{
                SchemaVersion = $schemaVersion; Id = $packageId; PreviousNames = $previousNames
                Name = $name; Description = $description; Scope = $scope; ManagedSection = $managedSection; PackagePath = $Package.FullName
                Files = $resolved; Dependencies = $dependencies.ToArray()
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
            $allowedFileProperties = if ($schemaVersion -eq 2) {
                @('source', 'destination', 'strategy', 'installMode', 'excludeFromGit', 'format', 'markers', 'publishable')
            } else { @('source', 'destination', 'installMode', 'excludeFromGit', 'publishable') }
            $fields = Get-ManifestObject $entry $allowedFileProperties $fileLocation
            $source = ConvertTo-ManifestPath (Get-ManifestString $fields 'source' $fileLocation) "$fileLocation.source"
            $destination = ConvertTo-ManifestPath (Get-ManifestString $fields 'destination' $fileLocation) "$fileLocation.destination"
            $mode = 'Copy'
            if ($fields.ContainsKey('installMode')) {
                $mode = Get-ManifestString $fields 'installMode' $fileLocation
                if ($mode -cne 'Copy' -and $mode -cne 'SymbolicLink') {
                    throw "${fileLocation}.installMode: must be exactly Copy or SymbolicLink."
                }
            }
            $publishable = $false
            if ($fields.ContainsKey('publishable')) {
                if ($fields['publishable'].ValueKind -notin @('True', 'False')) {
                    throw "${fileLocation}.publishable: must be a Boolean."
                }
                $publishable = $fields['publishable'].GetBoolean()
                if ($publishable -and ($scope -ne 'project' -or $mode -ne 'Copy')) {
                    throw "${fileLocation}.publishable: only project copies and managed sections can be published."
                }
            }
            $strategy = 'copy'
            $merge = $null
            if ($schemaVersion -eq 2) {
                $strategy = Get-ManifestString $fields 'strategy' $fileLocation
                if ($strategy -cnotin @('copy', 'merge')) { throw "${fileLocation}.strategy: must be exactly 'copy' or 'merge'." }
                if ($strategy -eq 'merge' -and $mode -eq 'SymbolicLink') {
                    throw "${fileLocation}: merge strategy cannot be combined with SymbolicLink installMode."
                }
                if ($strategy -eq 'copy' -and ($fields.ContainsKey('format') -or $fields.ContainsKey('markers'))) {
                    throw "${fileLocation}: format and markers are valid only for merge strategy."
                }
                if ($strategy -eq 'merge') { $merge = Resolve-MergeConfiguration $fields $destination $packageId $fileLocation $defaults }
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
                    SourceRelativePath = $source
                    Destination    = $destination
                    InstallMode    = $mode
                    Strategy       = $strategy
                    Publishable    = $publishable
                    Format         = if ($null -ne $merge) { $merge.Format } else { $null }
                    BeginMarker    = if ($null -ne $merge) { $merge.BeginMarker } else { $null }
                    EndMarker      = if ($null -ne $merge) { $merge.EndMarker } else { $null }
                    DefaultsVersion = if ($null -ne $merge) { $merge.DefaultsVersion } else { $null }
                    ExcludeFromGit = $exclude
                })
            $index++
        }
        if ($scope -eq 'user' -and @($files | Where-Object InstallMode -ne 'Copy').Count -gt 0) {
            throw "${location}: user-scoped packages cannot contain symbolic-link files."
        }
        return [pscustomobject]@{
            SchemaVersion = $schemaVersion
            Id = $packageId
            PreviousNames = $previousNames
            Name        = $name
            Description = $description
            Scope       = $scope
            ManagedSection = $managedSection
            PackagePath = $Package.FullName
            Files       = $files.ToArray()
            Dependencies = $dependencies.ToArray()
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

function Get-ConfigurationPackageCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigurationRoot, [switch]$AllowMissingSources, [string]$DefaultsPath)

    $root = Get-Item -LiteralPath $ConfigurationRoot -Force -ErrorAction Stop
    if ($root -isnot [IO.DirectoryInfo] -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "ConfigurationRoot must be a directory without a reparse point: $ConfigurationRoot"
    }
    $packages = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $packageIds = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($directory in Get-ChildItem -LiteralPath $root.FullName -Directory -Force) {
        $manifestNames = @(@('configuration.json', 'manifest.json') | Where-Object {
                $null -ne (Get-ManifestExistingItem (Join-Path $directory.FullName $_))
            })
        if ($manifestNames.Count -eq 0) { continue }
        if ($manifestNames.Count -gt 1) {
            throw "Package '$($directory.Name)': contains both configuration.json and manifest.json."
        }
        $package = Read-ConfigurationPackage $directory $manifestNames[0] -AllowMissingSources:$AllowMissingSources -DefaultsPath $DefaultsPath
        if ($packages.ContainsKey($package.Name)) {
            throw "Package '$($directory.Name)'.name: duplicate configuration name '$($package.Name)' (also in '$($packages[$package.Name].PackagePath)')."
        }
        $packages.Add($package.Name, $package)
        if ($package.SchemaVersion -eq 2) {
            if ($packageIds.ContainsKey($package.Id)) {
                throw "Package '$($directory.Name)'.id: duplicate package ID '$($package.Id)' (also in '$($packageIds[$package.Id].PackagePath)')."
            }
            $packageIds.Add($package.Id, $package)
        }
    }
    $aliases = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($package in $packages.Values) {
        foreach ($alias in $package.PreviousNames) {
            if ($packages.ContainsKey($alias)) {
                throw "Package '$($package.Name)'.previousNames: alias '$alias' conflicts with a current package name."
            }
            if ($aliases.ContainsKey($alias)) {
                throw "Package '$($package.Name)'.previousNames: duplicate alias '$alias' (also declared by '$($aliases[$alias])')."
            }
            $aliases.Add($alias, $package.Name)
        }
    }
    return ,$packages
}

function Get-ConfigurationManifestName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigurationRoot)

    $packages = Get-ConfigurationPackageCatalog -ConfigurationRoot $ConfigurationRoot
    return @($packages.Values | ForEach-Object Name | Sort-Object)
}

function Assert-ConfigurationExecutionSupported {
    param($Packages)

    foreach ($package in $Packages) {
        if ($package.SchemaVersion -eq 2) {
            throw "Package '$($package.Name)': schema version 2 execution is not supported yet. Use a schema version 1 package."
        }
    }
}

function Get-ConfigurationManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$Configuration,
        [switch]$AllowMissingSources,
        [string]$DefaultsPath,
        [switch]$RequireExecutable
    )

    if ([string]::IsNullOrWhiteSpace($Configuration)) {
        throw 'Configuration must be a nonblank package name.'
    }
    $configurationRootFullPath = [IO.Path]::GetFullPath($ConfigurationRoot)
    $packages = Get-ConfigurationPackageCatalog -ConfigurationRoot $ConfigurationRoot `
        -AllowMissingSources:$AllowMissingSources -DefaultsPath $DefaultsPath
    if (-not $packages.ContainsKey($Configuration)) {
        throw "Configuration '$Configuration' was not found in '$configurationRootFullPath'."
    }
    $selected = $packages[$Configuration]
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $state = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $chains = [Collections.Generic.Dictionary[string, Collections.Generic.List[object]]]::new(
        [StringComparer]::OrdinalIgnoreCase
    )
    $order = [Collections.Generic.List[object]]::new()
    $stack = [Collections.Generic.List[string]]::new()
    $visitState = $null
    $visit = $null
    $visit = {
        param($Package, [string[]]$Chain)

        if ($state.TryGetValue($Package.Name, [ref]$visitState) -and $visitState -eq 'visiting') {
            $cycleStart = $stack.FindIndex([Predicate[string]]{ param($item) $item -ieq $Package.Name })
            $cycle = @($stack | Select-Object -Skip $cycleStart) + $Package.Name
            throw "Dependency cycle detected: $($cycle -join ' -> ')."
        }
        if (-not $chains.ContainsKey($Package.Name)) {
            $chains.Add($Package.Name, [Collections.Generic.List[object]]::new())
        }
        $chainKey = $Chain -join [char]0
        if (-not @($chains[$Package.Name] | Where-Object { ($_ -join [char]0) -ieq $chainKey }).Count) {
            $chains[$Package.Name].Add($Chain)
        }
        if ($state.ContainsKey($Package.Name) -and $state[$Package.Name] -eq 'visited') { return }

        $state[$Package.Name] = 'visiting'
        $stack.Add($Package.Name)
        foreach ($dependency in $Package.Dependencies) {
            if (-not $packages.ContainsKey($dependency.Package)) {
                throw "Package '$($Package.Name)'.dependencies: package '$($dependency.Package)' was not found in '$configurationRootFullPath'."
            }
            $dependencyPackage = $packages[$dependency.Package]
            if ($Package.Scope -eq 'user' -and $dependencyPackage.Scope -eq 'project') {
                throw "User-scoped package '$($Package.Name)' cannot depend on project-scoped package '$($dependencyPackage.Name)'."
            }
            $dependencyChain = @($Chain) + $dependencyPackage.Name
            & $visit $dependencyPackage $dependencyChain

            if ($dependency.SelectAll) { continue }
            foreach ($selectedFile in $dependency.Files) {
                $sourceMatches = @($dependencyPackage.Files | Where-Object {
                    [string]::Equals($_.SourceRelativePath, $selectedFile, $comparison)
                })
                if ($sourceMatches.Count -eq 0) {
                    throw "Package '$($Package.Name)'.dependencies for '$($dependency.Package)': selected file '$selectedFile' is not declared by that package."
                }
            }
        }
        $stack.RemoveAt($stack.Count - 1)
        $state[$Package.Name] = 'visited'
        $order.Add($Package)
    }
    & $visit $selected @($selected.Name)
    if ($RequireExecutable) {
        Assert-ConfigurationExecutionSupported $order
    }

    $resolvedFiles = [Collections.Generic.List[object]]::new()
    foreach ($package in $order) {
        $chainsForPackage = $chains[$package.Name].ToArray()
        $isRoot = [string]::Equals($package.Name, $selected.Name, [StringComparison]::OrdinalIgnoreCase)
        $selections = @($package.Files)
        if (-not $isRoot) {
            $selections = [Collections.Generic.List[object]]::new()
            foreach ($parent in $order) {
                foreach ($dependency in $parent.Dependencies) {
                    if (-not [string]::Equals($dependency.Package, $package.Name, [StringComparison]::OrdinalIgnoreCase)) {
                        continue
                    }
                    $dependencyFiles = if ($dependency.SelectAll) { @($package.Files) } else {
                        @($package.Files | Where-Object {
                            $sourceRelativePath = $_.SourceRelativePath
                            @($dependency.Files | Where-Object {
                                [string]::Equals($_, $sourceRelativePath, $comparison)
                            }).Count -gt 0
                        })
                    }
                    foreach ($file in $dependencyFiles) {
                        if (-not @($selections | Where-Object {
                            [string]::Equals($_.SourcePath, $file.SourcePath, $comparison) -and
                            [string]::Equals($_.Destination, $file.Destination, $comparison)
                        }).Count) { $selections.Add($file) }
                    }
                }
            }
        }
        foreach ($file in $selections) {
            $resolvedFiles.Add([pscustomobject]@{
                SourcePath = $file.SourcePath
                SourceRelativePath = $file.SourceRelativePath
                ProviderPackage = $package.Name
                ProviderPackageId = $package.Id
                ProviderScope = $package.Scope
                ConsumerConfiguration = $selected.Name
                DependencyChains = $chainsForPackage
                Destination = $file.Destination
                InstallMode = $file.InstallMode
                Strategy = $file.Strategy
                Publishable = $file.Publishable
                Format = $file.Format
                BeginMarker = $file.BeginMarker
                EndMarker = $file.EndMarker
                DefaultsVersion = $file.DefaultsVersion
                ExcludeFromGit = $file.ExcludeFromGit
            })
        }
    }
    return [pscustomobject]@{
        SchemaVersion = $selected.SchemaVersion
        Id = $selected.Id
        PreviousNames = $selected.PreviousNames
        Name = $selected.Name
        Description = $selected.Description
        Scope = $selected.Scope
        ManagedSection = $selected.ManagedSection
        PackagePath = $selected.PackagePath
        Dependencies = $selected.Dependencies
        DeclaredFiles = $selected.Files
        ResolvedPackages = $order.ToArray()
        Files = $resolvedFiles.ToArray()
    }
}

Export-ModuleMember -Function Get-ConfigurationManifest, Get-ConfigurationPackageCatalog, Get-ConfigurationManifestName, Assert-ConfigurationExecutionSupported
