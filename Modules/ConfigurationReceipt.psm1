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
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Configuration)

    $item = Get-ExistingItem $Path
    if ($null -eq $item) { return $null }
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Receipt '$Path' must be a regular file. Inspect it manually before retrying."
    }
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $document = [System.Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes))
        try {
            $root = Get-ReceiptPropertyMap $document.RootElement @(
                'schemaVersion', 'configuration', 'installationId', 'updatedUtc', 'files', 'directories'
            ) "Receipt '$Path'"
            if ($root['schemaVersion'].ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or
                $root['schemaVersion'].GetRawText() -cne '1') {
                throw 'schemaVersion must be the supported integer 1.'
            }
            $name = Get-ReceiptString $root 'configuration' 'receipt'
            if (-not [string]::Equals($name, $Configuration, [StringComparison]::OrdinalIgnoreCase)) {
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
            $comparer = if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
            $seen = [Collections.Generic.HashSet[string]]::new($comparer)
            $files = [Collections.Generic.List[object]]::new()
            $index = 0
            foreach ($entry in $root['files'].EnumerateArray()) {
                $location = "files[$index]"
                $fields = Get-ReceiptPropertyMap $entry @('destination', 'type', 'state') $location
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
                $files.Add([pscustomobject]@{ Destination = $destination; Type = $type; State = $state })
                $index++
            }
            $directories = [Collections.Generic.List[string]]::new()
            $index = 0
            foreach ($entry in $root['directories'].EnumerateArray()) {
                if ($entry.ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
                    throw "directories[$index]: expected a string."
                }
                $directory = ConvertTo-ReceiptRelativePath $entry.GetString() "directories[$index]"
                if (-not $seen.Add($directory)) { throw "directories[$index]: duplicate path '$directory'." }
                $directories.Add($directory)
                $index++
            }
            $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
            foreach ($file in $files) {
                foreach ($other in $seen) {
                    if ($other.StartsWith($file.Destination + [IO.Path]::DirectorySeparatorChar, $comparison)) {
                        throw "Receipt file destination conflicts with a descendant path: $($file.Destination)."
                    }
                }
            }
            return [pscustomobject]@{
                Path = $Path; OriginalBytes = $bytes; Configuration = $name; InstallationId = $id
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
    param([Parameter(Mandatory)]$Receipt, [Parameter(Mandatory)][string]$ProjectRoot)

    $root = [IO.Path]::GetFullPath($ProjectRoot)
    foreach ($entry in $Receipt.Files) {
        $relative = ConvertTo-ReceiptRelativePath $entry.Destination 'receipt destination'
        $path = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not (Test-PathIsWithinDirectory -ParentPath $root -ChildPath $path)) {
            throw "Receipt destination escapes the project: $relative"
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
        $item = Get-ExistingItem $path
        if ($null -eq $item) { throw "Receipt conflict: installed object is missing: $path" }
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
    }
    foreach ($directory in $Receipt.Directories) {
        $relative = ConvertTo-ReceiptRelativePath $directory 'receipt directory'
        $path = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not (Test-PathIsWithinDirectory -ParentPath $root -ChildPath $path)) {
            throw "Receipt directory escapes the project: $relative"
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
        $item = Get-ExistingItem $path
        if ($null -eq $item -or -not $item.PSIsContainer -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Receipt conflict: installed directory is missing or unsafe: $path"
        }
    }
}

Export-ModuleMember -Function Get-ConfigurationReceiptPath, Read-ConfigurationReceipt, Assert-ConfigurationReceiptState
