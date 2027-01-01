#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')

function Get-ReceiptPropertyMap {
    param($Element, [string[]]$Names, [string]$Location, [string[]]$OptionalNames = @())

    if ($Element.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
        throw "${Location}: expected an object."
    }
    $result = [Collections.Generic.Dictionary[string, System.Text.Json.JsonElement]]::new(
        [StringComparer]::Ordinal
    )
    foreach ($property in $Element.EnumerateObject()) {
        if ($property.Name -cnotin ($Names + $OptionalNames)) {
            throw "${Location}: unknown property '$($property.Name)'."
        }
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
    param([Parameter(Mandatory)][string]$ProjectRoot, [string]$Configuration,
        [string]$PackageId, [string]$ConfigurationRootIdentity,
        [ValidateScript({ [IO.Path]::IsPathFullyQualified($_) })][string]$ResolvedGitDirectory)

    # Reuse only a Git directory just resolved for this same worktree.
    $gitDirectory = if ($PSBoundParameters.ContainsKey('ResolvedGitDirectory')) {
        [IO.Path]::GetFullPath($ResolvedGitDirectory)
    }
    else {
        [IO.Path]::GetFullPath((Get-GitPath -RepositoryPath $ProjectRoot -GitArgument '--absolute-git-dir'))
    }
    $leaf = Get-ReceiptFileName -Configuration $Configuration -PackageId $PackageId -ConfigurationRootIdentity $ConfigurationRootIdentity
    $path = Join-Path (Join-Path $gitDirectory 'developer-environment\receipts') $leaf
    Assert-SafeDestinationParent -RepositoryRoot $gitDirectory -Path $path
    return $path
}

function Get-ReceiptFileName {
    param([string]$Configuration, [string]$PackageId, [string]$ConfigurationRootIdentity)

    if ($PackageId -or $ConfigurationRootIdentity) {
        if ($PackageId -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*(?:\.[a-z0-9]+(?:-[a-z0-9]+)*)+$' -or
            $ConfigurationRootIdentity -cnotmatch '^[0-9a-f]{40}$' -or $Configuration) {
            throw 'An ID-addressed receipt requires a package ID and configuration-root identity, not a display name.'
        }
        # The prefix separates stable addresses from the legacy name namespace.
        $key = "$ConfigurationRootIdentity|${PackageId}"
        $prefix = 'id-'
    }
    else {
        if ([string]::IsNullOrWhiteSpace($Configuration)) { throw 'Configuration name must not be blank.' }
        $key = $Configuration.ToUpperInvariant()
        $prefix = ''
    }
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($key))).ToLowerInvariant()
    return "$prefix$hash.json"
}

function Read-ReceiptRootIdentity {
    param($Element, [string]$Location)

    $fields = Get-ReceiptPropertyMap $Element @('path', 'identity') $Location
    $path = Get-ReceiptString $fields 'path' $Location
    $identity = Get-ReceiptString $fields 'identity' $Location
    if (-not [IO.Path]::IsPathFullyQualified($path) -or $path -match '[\x00-\x1f]') {
        throw "$Location.path: expected an absolute path."
    }
    if ($identity -cnotmatch '^[0-9a-f]{40}$') { throw "$Location.identity: invalid object identity." }
    return [pscustomobject]@{ Path = $path; Identity = $identity }
}

function Read-ReceiptInstallationReference {
    param($Element, [string]$Location, [string[]]$AllowedScopes, [string]$OwningScope,
        [string]$RootIdentity, [guid]$InstallationId)

    if ($Element.ValueKind -ne [System.Text.Json.JsonValueKind]::Array) { throw "${Location}: expected an array." }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Element.EnumerateArray()) {
        $fields = Get-ReceiptPropertyMap $entry @('scope', 'destinationRootIdentity', 'installationId') $Location
        $scope = Get-ReceiptString $fields 'scope' $Location
        $root = Get-ReceiptString $fields 'destinationRootIdentity' $Location
        $id = Get-ReceiptString $fields 'installationId' $Location
        $uuid = [guid]::Empty
        if ($scope -cnotin $AllowedScopes -or $root -cnotmatch '^[0-9a-f]{40}$' -or
            ($scope -ceq $OwningScope -and $root -cne $RootIdentity) -or
            -not [guid]::TryParseExact($id, 'D', [ref]$uuid) -or $uuid -eq [guid]::Empty) {
            throw "${Location}: invalid installation reference."
        }
        $key = "$scope|$root|$uuid"
        if (($scope -ceq $OwningScope -and $uuid -eq $InstallationId) -or -not $seen.Add($key)) {
            throw "${Location}: duplicate or self reference."
        }
        [pscustomobject]@{ Scope = $scope; DestinationRootIdentity = $root; InstallationId = $uuid.ToString('D') }
    }
}

function Get-ReceiptManagedSection {
    param([byte[]]$Bytes, [string]$BeginMarker, [string]$EndMarker)

    if ([string]::IsNullOrWhiteSpace($BeginMarker) -or [string]::IsNullOrWhiteSpace($EndMarker) -or
        $BeginMarker.Contains($EndMarker, [StringComparison]::Ordinal) -or
        $EndMarker.Contains($BeginMarker, [StringComparison]::Ordinal)) {
        throw 'Managed section conflict: markers are ambiguous.'
    }
    $hasBom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $offset = if ($hasBom) { 3 } else { 0 }
    try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes, $offset, $Bytes.Length - $offset) }
    catch { throw "Managed destination is not valid UTF-8: $($_.Exception.Message)" }
    if ($text.Contains([char]0)) { throw 'Managed destination contains NUL characters; expected UTF-8 text.' }
    $beginCount = [regex]::Matches($text, [regex]::Escape($BeginMarker)).Count
    $endCount = [regex]::Matches($text, [regex]::Escape($EndMarker)).Count
    if ($beginCount -eq 0 -and $endCount -eq 0) {
        return [pscustomobject]@{ Found = $false; HasBom = $hasBom; Text = $text }
    }
    if ($beginCount -ne 1 -or $endCount -ne 1) {
        throw 'Managed section conflict: duplicate or incomplete DeveloperEnvironment markers.'
    }
    $beginAt = $text.IndexOf($BeginMarker, [StringComparison]::Ordinal)
    $endAt = $text.IndexOf($EndMarker, [StringComparison]::Ordinal)
    if ($endAt -le $beginAt) { throw 'Managed section conflict: markers are reversed.' }
    if (($beginAt -gt 0 -and $text[$beginAt - 1] -notin @("`n", "`r")) -or
        ($beginAt + $BeginMarker.Length -lt $text.Length -and
            $text.Substring($beginAt + $BeginMarker.Length, 1) -notin @("`n", "`r"))) {
        throw 'Managed section conflict: begin marker must occupy a complete line.'
    }
    if (($endAt -gt 0 -and $text[$endAt - 1] -notin @("`n", "`r")) -or
        ($endAt + $EndMarker.Length -lt $text.Length -and
            $text.Substring($endAt + $EndMarker.Length, 1) -notin @("`n", "`r"))) {
        throw 'Managed section conflict: end marker must occupy a complete line.'
    }
    $endAfter = $endAt + $EndMarker.Length
    $prefixText = $text.Substring(0, $beginAt)
    $blockText = $text.Substring($beginAt, $endAfter - $beginAt)
    $suffixText = $text.Substring($endAfter)
    return [pscustomobject]@{
        Found = $true; HasBom = $hasBom; Text = $text; PrefixText = $prefixText
        BlockText = $blockText; SuffixText = $suffixText; BeginAt = $beginAt; EndAfter = $endAfter
        BlockHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
            [Text.Encoding]::UTF8.GetBytes($blockText))).ToLowerInvariant()
    }
}

function Get-ValidatedManagedSection {
    param([byte[]]$Bytes, $Merge, [string]$Hash, [string]$Path)

    $section = Get-ReceiptManagedSection $Bytes $Merge.BeginMarker $Merge.EndMarker
    if (-not $section.Found) { throw "Managed section conflict: recorded markers are missing: $Path" }
    if ($section.BlockHash -cne $Hash) {
        throw "Managed section conflict: owned content or its line endings changed: $Path"
    }
    if (($Merge.SeparatorBefore -and
            [regex]::Match($section.PrefixText, '(?:\r\n|\n|\r)\z').Value -cne $Merge.SeparatorBefore) -or
        ($Merge.SeparatorAfter -and
            [regex]::Match($section.SuffixText, '\A(?:\r\n|\n|\r)').Value -cne $Merge.SeparatorAfter)) {
        throw "Managed section conflict: an installer-added boundary changed: $Path"
    }
    return $section
}

function Get-ManagedSectionContent {
    <#
    .SYNOPSIS
    Computes a managed-section change without touching the filesystem.
    #>
    param([byte[]]$Original, [byte[]]$Payload, [string]$BeginMarker, [string]$EndMarker,
        $Previous, [bool]$CreatedByInstaller, [string]$Path, [switch]$Remove, [switch]$LegacyUserV1)

    $before = ''
    $after = ''
    if ($null -ne $Previous) {
        $parsed = Get-ValidatedManagedSection $Original $Previous.Merge $Previous.State $Path
        $prefix = $parsed.PrefixText
        $suffix = $parsed.SuffixText
        $before = $Previous.Merge.SeparatorBefore
        $after = $Previous.Merge.SeparatorAfter
    }
    else {
        $parsed = Get-ReceiptManagedSection $Original $BeginMarker $EndMarker
        if ($parsed.Found) { throw "Managed section conflict: markers exist without a DeveloperEnvironment receipt: $Path" }
        $prefix = $parsed.Text
        $suffix = ''
    }
    $encoding = [Text.UTF8Encoding]::new($parsed.HasBom, $true)
    if ($Remove) {
        $text = $prefix.Substring(0, $prefix.Length - $before.Length) + $suffix.Substring($after.Length)
        return [pscustomobject]@{
            Bytes = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes($text))
            RemoveDestination = $CreatedByInstaller -and $text.Length -eq 0
        }
    }

    # Reuse the owned block's newline on update, even after edits to surrounding text.
    $lineSource = if ($parsed.Found) { $parsed.BlockText } else { $parsed.Text }
    $newline = if ($LegacyUserV1) {
        if ($parsed.Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    } else { [regex]::Match($lineSource, '\r\n|\n|\r').Value }
    if (-not $newline) { $newline = "`n" }
    if (-not $parsed.Found -and $prefix.Length -gt 0 -and $prefix -notmatch '(?:\r\n|\n|\r)\z') {
        $before = $newline
        $prefix += $before
    }
    # Project payload BOMs are encoding signatures; legacy user receipts hash them as body text.
    $body = (Get-ReceiptManagedSection $Payload $BeginMarker $EndMarker)
    if ($body.Found) { throw "Managed section conflict: source payload contains managed markers: $Path" }
    $payloadText = ($body.Text -replace '\r\n|\n|\r', $newline).TrimEnd("`r", "`n")
    if ($LegacyUserV1 -and $body.HasBom) { $payloadText = ([string][char]0xFEFF) + $payloadText }
    $block = $BeginMarker + $newline + $payloadText + $newline + $EndMarker
    $bytes = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes($prefix + $block + $suffix))
    # Re-parse the full result: new markers may collide with surrounding content.
    $updated = Get-ReceiptManagedSection $bytes $BeginMarker $EndMarker
    return [pscustomobject]@{
        Bytes = $bytes; Hash = $updated.BlockHash; SeparatorBefore = $before; SeparatorAfter = $after
        RemoveDestination = $false
    }
}

function Read-ReceiptMergeRecord {
    param($Element, [string]$Location)

    $fields = Get-ReceiptPropertyMap $Element @('format', 'defaultsVersion', 'beginMarker', 'endMarker',
        'separatorBefore', 'separatorAfter') $Location
    $format = Get-ReceiptString $fields 'format' $Location
    $version = 0
    if ($format -cnotmatch '^[a-z][a-z0-9-]*$' -or $format -ceq 'json' -or
        $fields['defaultsVersion'].ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or
        -not $fields['defaultsVersion'].TryGetInt32([ref]$version) -or $version -lt 1) {
        throw "${Location}: invalid format or defaults version."
    }
    $begin = Get-ReceiptString $fields 'beginMarker' $Location
    $end = Get-ReceiptString $fields 'endMarker' $Location
    if ($begin -match '[\x00-\x1f\x7f-\x9f\u2028\u2029]' -or $end -match '[\x00-\x1f\x7f-\x9f\u2028\u2029]' -or
        $begin.Contains($end, [StringComparison]::Ordinal) -or $end.Contains($begin, [StringComparison]::Ordinal)) {
        throw "${Location}: expected distinct, non-overlapping single-line markers."
    }
    foreach ($name in @('separatorBefore', 'separatorAfter')) {
        if ($fields[$name].ValueKind -ne [System.Text.Json.JsonValueKind]::String -or
            $fields[$name].GetString() -cnotin @('', "`n", "`r`n", "`r")) {
            throw "$Location.$name must be empty or one line ending."
        }
    }
    return [pscustomobject]@{
        Format = $format; DefaultsVersion = $version; BeginMarker = $begin; EndMarker = $end
        SeparatorBefore = $fields['separatorBefore'].GetString(); SeparatorAfter = $fields['separatorAfter'].GetString()
    }
}

function Read-ConfigurationReceipt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [string]$Configuration, [switch]$UserScope)

    $item = Get-ExistingItem $Path
    if ($null -eq $item) { return $null }
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Receipt '$Path' must be a regular file. Inspect it manually before retrying."
    }
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $document = [System.Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes))
        try {
            $versionElement = [System.Text.Json.JsonElement]::new()
            if ($document.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object -or
                -not $document.RootElement.TryGetProperty('schemaVersion', [ref]$versionElement)) {
                throw "Receipt '$Path': missing property 'schemaVersion'."
            }
            $versionText = $versionElement.GetRawText()
            $versions = if ($UserScope) { @('2') } else { @('4', '5') }
            if ($versionElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or $versionText -cnotin $versions) {
                throw "Unsupported receipt schemaVersion '$versionText'; expected $($versions -join ' or ')."
            }
            $version = [int]$versionText
            $stable = $version -ne 4
            $required = @(
                'schemaVersion', 'configuration', 'installationId', 'updatedUtc', 'files', 'directories',
                'configurationRoot'
            )
            $optional = @('excludePatterns')
            if ($stable) { $required += @('packageId', 'destinationRoot', 'dependencies') }
            if ($UserScope) {
                $required += @('scope', 'explicitInstall', 'dependents')
                $optional = @()
            }
            $root = Get-ReceiptPropertyMap $document.RootElement $required "Receipt '$Path'" $optional
            $configurationRoot = Read-ReceiptRootIdentity $root['configurationRoot'] 'configurationRoot'
            $excludePatterns = [Collections.Generic.List[string]]::new()
            if ($root.ContainsKey('excludePatterns')) {
                if ($root['excludePatterns'].ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
                    throw 'excludePatterns: expected an array.'
                }
                foreach ($patternElement in $root['excludePatterns'].EnumerateArray()) {
                    if ($patternElement.ValueKind -ne [System.Text.Json.JsonValueKind]::String) {
                        throw 'excludePatterns: entries must be strings.'
                    }
                    $pattern = $patternElement.GetString()
                    if ([string]::IsNullOrWhiteSpace($pattern) -or $pattern -match '[\r\n\x00]') {
                        throw 'excludePatterns: entries must be nonblank single-line patterns.'
                    }
                    if ($excludePatterns.Contains($pattern)) {
                        throw "excludePatterns: duplicate pattern '$pattern'."
                    }
                    $excludePatterns.Add($pattern)
                }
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
            if ($stable) {
                $packageId = Get-ReceiptString $root 'packageId' 'receipt'
                $null = Get-ReceiptFileName -PackageId $packageId -ConfigurationRootIdentity $configurationRoot.Identity
                $destinationRoot = Read-ReceiptRootIdentity $root['destinationRoot'] 'destinationRoot'
                $scope = if ($UserScope) { 'user' } else { 'project' }
                $allowedScopes = if ($UserScope) { @('user') } else { @('project', 'user') }
                $referenceOwner = @{ OwningScope = $scope; RootIdentity = $destinationRoot.Identity; InstallationId = $parsedId }
                $dependencies = @(Read-ReceiptInstallationReference $root['dependencies'] 'dependencies' $allowedScopes @referenceOwner)
                if ($UserScope) {
                    if ((Get-ReceiptString $root 'scope' 'receipt') -cne 'user' -or
                        $root['explicitInstall'].ValueKind -notin @('True', 'False')) {
                        throw 'Expected user scope and a boolean explicitInstall.'
                    }
                    $dependents = @(Read-ReceiptInstallationReference $root['dependents'] 'dependents' @('project', 'user') @referenceOwner)
                }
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
                $names = @('destination', 'type', 'state', 'identity', 'provenance')
                $optionalFile = @('published')
                if ($stable) {
                    $names += @('strategy', 'createdByInstaller')
                    $optionalFile += 'merge'
                }
                $fields = Get-ReceiptPropertyMap $entry $names $location $optionalFile
                $destination = ConvertTo-ReceiptRelativePath (Get-ReceiptString $fields 'destination' $location) "$location.destination"
                if (-not $seen.Add($destination)) { throw "$location.destination: duplicate path '$destination'." }
                $type = Get-ReceiptString $fields 'type' $location
                $state = Get-ReceiptString $fields 'state' $location
                if ($type -ceq 'Copy') {
                    if ($state -cnotmatch '^[0-9a-f]{64}$') { throw "$location.state: invalid SHA-256." }
                }
                elseif ($type -ceq 'SymbolicLink') {
                    if (-not [IO.Path]::IsPathRooted($state) -or $state -match '[\x00-\x1f]' -or
                        ($stable -and -not [IO.Path]::IsPathFullyQualified($state))) {
                        throw "$location.state: expected an absolute link target."
                    }
                }
                else { throw "$location.type: unsupported object type '$type'." }
                $published = $fields.ContainsKey('published')
                if ($published -and ($fields['published'].ValueKind -ne 'True' -or $type -cne 'Copy')) {
                    throw "${location}.published: expected true on a regular copy."
                }
                $identity = Get-ReceiptString $fields 'identity' $location
                if ($identity -cnotmatch '^[0-9a-f]{40}$') { throw "$location.identity: invalid object identity." }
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
                    throw "$location.provenance: expected at least one provider."
                }
                $provenance = $parsedProvenance.ToArray()
                $file = [pscustomobject]@{
                    Destination = $destination; Type = $type; State = $state; Identity = $identity
                    Provenance = $provenance; Published = $published
                }
                if ($stable) {
                    $strategy = Get-ReceiptString $fields 'strategy' $location
                    $isMerge = $strategy -ceq 'merge'
                    if ($strategy -cnotin @('copy', 'merge') -or $isMerge -ne $fields.ContainsKey('merge') -or
                        ($isMerge -and $type -cne 'Copy') -or $fields['createdByInstaller'].ValueKind -notin @('True', 'False')) {
                        throw "${location}: inconsistent strategy, object type or creation metadata."
                    }
                    $file | Add-Member -NotePropertyMembers @{
                        Strategy = $strategy
                        CreatedByInstaller = $fields['createdByInstaller'].GetBoolean()
                        Merge = if ($isMerge) { Read-ReceiptMergeRecord $fields['merge'] "$location.merge" } else { $null }
                    }
                    if ($isMerge -and $file.CreatedByInstaller -and ($file.Merge.SeparatorBefore -or $file.Merge.SeparatorAfter)) {
                        throw "${location}: an installer-created destination cannot have installer-added boundary separators."
                    }
                }
                $files.Add($file)
                $index++
            }
            $directories = [Collections.Generic.List[object]]::new()
            $index = 0
            foreach ($entry in $root['directories'].EnumerateArray()) {
                $location = "directories[$index]"
                $fields = Get-ReceiptPropertyMap $entry @('destination', 'identity') $location
                $directory = ConvertTo-ReceiptRelativePath (Get-ReceiptString $fields 'destination' $location) "$location.destination"
                $identity = Get-ReceiptString $fields 'identity' $location
                if ($identity -cnotmatch '^[0-9a-f]{40}$') { throw "$location.identity: invalid object identity." }
                $value = [pscustomobject]@{ Destination = $directory; Identity = $identity }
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
            $receipt = [pscustomobject]@{
                Path = $Path; OriginalBytes = $bytes; SchemaVersion = $version
                Configuration = $name; InstallationId = $id; ConfigurationRoot = $configurationRoot
                UpdatedUtc = $timestamp; Files = $files.ToArray(); Directories = $directories.ToArray()
                ExcludePatterns = $excludePatterns.ToArray()
            }
            if ($stable) {
                $receipt | Add-Member -NotePropertyMembers @{
                    Scope = $scope; PackageId = $packageId; DestinationRoot = $destinationRoot; Dependencies = $dependencies
                }
                if ($UserScope) {
                    $receipt | Add-Member -NotePropertyMembers @{
                        ExplicitInstall = $root['explicitInstall'].GetBoolean(); Dependents = $dependents
                        ObjectIdentity = Get-ReceiptObjectIdentity -Path $Path
                    }
                }
            }
            return $receipt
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
        [switch]$AllowMissing, [switch]$SkipPublishedFiles)

    $root = [IO.Path]::GetFullPath($ProjectRoot)
    if ($Receipt.SchemaVersion -ne 4) {
        Assert-ReceiptRootMatch -Recorded $Receipt.DestinationRoot -Actual (Get-ConfigurationRootOrigin $root) -Label 'destination root'
    }
    foreach ($entry in $Receipt.Files) {
        if ($SkipPublishedFiles -and $entry.Published) { continue }
        $relative = ConvertTo-ReceiptRelativePath $entry.Destination 'receipt destination'
        $path = [IO.Path]::GetFullPath((Join-Path $root $relative))
        if (-not (Test-PathIsWithinDirectory -ParentPath $root -ChildPath $path)) {
            throw "Receipt destination escapes the project: $relative"
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
        $item = Get-ExistingItem $path
        if ($null -eq $item) {
            if ($AllowMissing -and ($Receipt.SchemaVersion -eq 4 -or $entry.Strategy -cne 'merge')) { continue }
            throw "Receipt conflict: installed object is missing: $path"
        }
        if ($entry.Type -ceq 'Copy') {
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Receipt conflict: expected a regular file: $path"
            }
            if ($Receipt.SchemaVersion -ne 4 -and $entry.Strategy -ceq 'merge') {
                if ((Get-ReceiptObjectIdentity -Path $path) -cne $entry.Identity) {
                    throw "Receipt conflict: installed object identity has changed: $path"
                }
                $null = Get-ValidatedManagedSection ([IO.File]::ReadAllBytes($path)) $entry.Merge $entry.State $path
                continue
            }
            $bytes = [IO.File]::ReadAllBytes($path)
            $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            if ($actual -cne $entry.State) { throw "Receipt conflict: installed file has changed: $path" }
        }
        elseif ($entry.Type -ceq 'SymbolicLink') {
            if ($item.LinkType -ne 'SymbolicLink' -or [string]$item.Target -cne $entry.State) {
                throw "Receipt conflict: symbolic link or its target has changed: $path"
            }
        }
        else { throw "Receipt conflict: invalid object type at $path" }
        if ((Get-ReceiptObjectIdentity -Path $path) -cne $entry.Identity) {
            throw "Receipt conflict: installed object identity has changed: $path"
        }
    }
    foreach ($directory in $Receipt.Directories) {
        $relative = ConvertTo-ReceiptRelativePath $directory.Destination 'receipt directory'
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
        if ((Get-ReceiptObjectIdentity -Path $path) -cne $directory.Identity) {
            throw "Receipt conflict: installed directory identity has changed: $path"
        }
    }
}

function Get-ConfigurationReceiptCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectRoot, [switch]$ForExecution,
        [switch]$AllowPublicationClaims, [string[]]$TransactionBackups = @(),
        [string]$ResolvedGitDirectory)

    $probe = @{ ProjectRoot = $ProjectRoot; Configuration = '__catalog_probe__' }
    if ($PSBoundParameters.ContainsKey('ResolvedGitDirectory')) {
        $probe.ResolvedGitDirectory = $ResolvedGitDirectory
    }
    $probePath = Get-ConfigurationReceiptPath @probe
    $directory = Split-Path -Parent $probePath
    $item = Get-ExistingItem $directory
    if ($null -eq $item) { return @() }
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Receipt directory must be a regular directory: $directory"
    }

    $receipts = [Collections.Generic.List[object]]::new()
    $installationIds = [Collections.Generic.HashSet[guid]]::new()
    foreach ($entry in @(Get-ChildItem -LiteralPath $directory -Force | Sort-Object Name)) {
        if ($entry.Name -cmatch '^\.developer-environment-txn-[0-9a-f]{32}-[0-9]+\.backup$' -and
            $entry.FullName -in $TransactionBackups) { continue }
        if ($entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $entry.Name -cnotmatch '^(?:id-)?[0-9a-f]{64}\.json$') {
            throw "Unexpected item in receipt directory '$directory': $($entry.Name). Inspect it manually before retrying."
        }
        $receipt = Read-ConfigurationReceipt -Path $entry.FullName
        $hasPublication = $receipt.Files.Where({ $_.Published }, 'First').Count -gt 0
        if ($ForExecution -and $hasPublication -and -not $AllowPublicationClaims) {
            throw "Publication for '$($receipt.Configuration)' requires single-project synchronization."
        }
        $expectedLeaf = if ($receipt.SchemaVersion -eq 4) {
            Get-ReceiptFileName -Configuration $receipt.Configuration
        }
        else {
            if ($ForExecution -and -not ($hasPublication -and $AllowPublicationClaims)) {
                throw "Receipt execution is not supported for project receipt v5: $($entry.FullName)"
            }
            Assert-ReceiptRootMatch -Recorded $receipt.DestinationRoot -Actual (Get-ConfigurationRootOrigin $ProjectRoot) -Label 'destination root'
            Get-ReceiptFileName -PackageId $receipt.PackageId -ConfigurationRootIdentity $receipt.ConfigurationRoot.Identity
        }
        $expected = Join-Path $directory $expectedLeaf
        if (-not [string]::Equals($entry.FullName, $expected, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Receipt '$($entry.FullName)' is not stored under the expected configuration identity. Inspect it manually before retrying."
        }
        if (-not $installationIds.Add([guid]$receipt.InstallationId)) {
            throw "Receipt conflict: duplicate installation identity '$($receipt.InstallationId)'."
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
            if ($first.File.Published -or $claim.File.Published -or
                ($first.Receipt.SchemaVersion -eq 5 -and $first.File.Strategy -ceq 'merge') -or
                ($claim.Receipt.SchemaVersion -eq 5 -and $claim.File.Strategy -ceq 'merge') -or
                $first.File.Type -cne $claim.File.Type -or $first.File.State -cne $claim.File.State -or
                $first.File.Identity -cne $claim.File.Identity -or
                @($first.File.Provenance | Where-Object ProviderPackage).Count -eq 0 -or
                @($claim.File.Provenance | Where-Object ProviderPackage).Count -eq 0) {
                throw "Receipt ownership conflict: shared destination '$destination' has incompatible ownership claims."
            }
        }
    }
    foreach ($receipt in $receipts) {
        $directories = @($receipt.Directories | ForEach-Object { $_.Destination })
        Assert-ReceiptOwnershipAvailable -Catalog @($receipts | Where-Object Path -ne $receipt.Path) `
            -Destinations @($receipt.Files | ForEach-Object { $_.Destination }) `
            -Directories $directories -AllowSharedFiles
    }
    return $receipts.ToArray()
}

function Assert-ReceiptRootMatch {
    param($Recorded, $Actual, [string]$Label)

    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    if ($Recorded.identity -cne $Actual.identity -or
        -not [string]::Equals([IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Recorded.path)),
            [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Actual.path)), $comparison)) {
        throw "Receipt conflict: recorded $Label identity or path differs."
    }
}

function ConvertTo-StableReceiptJson {
    param([Parameter(Mandatory)]$Receipt)

    if ($Receipt.SchemaVersion -notin @(2, 5)) { throw 'Expected a stable receipt representation.' }
    $data = [ordered]@{
        schemaVersion = $Receipt.SchemaVersion
        configuration = $Receipt.Configuration
        packageId = $Receipt.PackageId
        installationId = $Receipt.InstallationId
        updatedUtc = $Receipt.UpdatedUtc
        configurationRoot = @{ path = $Receipt.ConfigurationRoot.Path; identity = $Receipt.ConfigurationRoot.Identity }
        destinationRoot = @{ path = $Receipt.DestinationRoot.Path; identity = $Receipt.DestinationRoot.Identity }
        dependencies = @(ConvertTo-ReceiptReferenceData $Receipt.Dependencies)
        files = @(foreach ($file in $Receipt.Files) {
            $entry = [ordered]@{
                destination = $file.Destination; type = $file.Type; state = $file.State; identity = $file.Identity
                strategy = $file.Strategy; createdByInstaller = $file.CreatedByInstaller
                provenance = @(foreach ($provider in $file.Provenance) {
                    @{ provider = $provider.ProviderPackage; source = $provider.SourceRelativePath
                        dependencyChains = $provider.DependencyChains }
                })
            }
            if ($Receipt.SchemaVersion -eq 5 -and $file.PSObject.Properties['Published'] -and $file.Published) {
                $entry.published = $true
            }
            if ($file.Strategy -ceq 'merge') {
                $entry.merge = @{
                    format = $file.Merge.Format; defaultsVersion = $file.Merge.DefaultsVersion
                    beginMarker = $file.Merge.BeginMarker; endMarker = $file.Merge.EndMarker
                    separatorBefore = $file.Merge.SeparatorBefore; separatorAfter = $file.Merge.SeparatorAfter
                }
            }
            $entry
        })
        directories = @(foreach ($directory in $Receipt.Directories) {
            @{ destination = $directory.Destination; identity = $directory.Identity }
        })
    }
    if ($Receipt.SchemaVersion -eq 2) {
        $data.scope = 'user'
        $data.explicitInstall = $Receipt.ExplicitInstall
        $data.dependents = @(ConvertTo-ReceiptReferenceData $Receipt.Dependents)
    }
    else { $data.excludePatterns = $Receipt.ExcludePatterns }
    return ($data | ConvertTo-Json -Depth 16)
}

function ConvertTo-ReceiptReferenceData {
    param([object[]]$References)

    foreach ($reference in $References) {
        @{ scope = $reference.Scope; destinationRootIdentity = $reference.DestinationRootIdentity
            installationId = $reference.InstallationId }
    }
}

function Select-ConfigurationReceiptCandidate {
    param([object[]]$Catalog, $Manifest, $Origin, [int]$LegacyVersion, [guid]$InstallationId)

    $names = @($Manifest.Name) + @($Manifest.PreviousNames)
    $legacy = @($Catalog | Where-Object { $_.SchemaVersion -eq $LegacyVersion -and $_.Configuration -in $names })
    $candidates = @($Catalog | Where-Object {
        $_.SchemaVersion -ne $LegacyVersion -and $_.ConfigurationRoot.Identity -ceq $Origin.Identity -and
            ($_.PackageId -ceq $Manifest.Id -or ($legacy.Count -gt 0 -and $_.Configuration -in $names))
    }) + $legacy
    if ($candidates.Count -gt 1) {
        throw "Receipt conflict: ambiguous installation for '$($Manifest.Name)': $($candidates.Path -join ', ')."
    }
    if ($candidates.Count -eq 0) { return }
    $receipt = $candidates[0]
    # The recorded path describes provenance; the directory identity survives a move.
    if ($receipt.ConfigurationRoot.identity -cne $Origin.identity) {
        throw 'Receipt conflict: recorded configuration root identity differs.'
    }
    if ($InstallationId -ne [guid]::Empty -and [guid]$receipt.InstallationId -ne $InstallationId) {
        throw "Receipt conflict: recorded installation identity differs for '$($Manifest.Name)'."
    }
    return $receipt
}

function Find-ConfigurationInstallation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectRoot, [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)]$Manifest, [guid]$InstallationId = [guid]::Empty,
        [AllowEmptyCollection()][object[]]$Catalog, [switch]$SkipPublishedFiles)

    if ($Manifest.Scope -cne 'project') { throw 'Discovery requires a project manifest.' }
    $origin = Get-ConfigurationRootOrigin $ConfigurationRoot
    if (-not $PSBoundParameters.ContainsKey('Catalog')) {
        $Catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $ProjectRoot)
    }
    $receipt = Select-ConfigurationReceiptCandidate -Catalog $Catalog `
        -Manifest $Manifest -Origin $origin -LegacyVersion 4 -InstallationId $InstallationId
    if ($null -eq $receipt) { return }
    if ($receipt.SchemaVersion -eq 4) {
        $isAlias = $receipt.Configuration -ine $Manifest.Name
        if ($receipt.Files.Count -eq 0 -and $isAlias) {
            throw 'Receipt conflict: an alias alone cannot establish ownership of an empty legacy receipt.'
        }
        $mappings = @($Manifest.Files | Where-Object ProviderScope -eq 'project')
        foreach ($file in $receipt.Files) {
            foreach ($source in $file.Provenance) {
                $provider = if ($source.ProviderPackage -ieq $receipt.Configuration) {
                    $Manifest.Name
                }
                else { $source.ProviderPackage }
                $matching = @($mappings | Where-Object {
                    $_.Destination -ieq $file.Destination -and $_.ProviderPackage -ieq $provider -and
                    $_.SourceRelativePath -ieq $source.SourceRelativePath -and $_.InstallMode -ceq $file.Type
                })
                if ($matching.Count -ne 1 -or ($file.Type -ceq 'SymbolicLink' -and $file.State -ine $matching[0].SourcePath)) {
                    throw "Receipt conflict: legacy provenance does not match '$($file.Destination)'."
                }
                if ($isAlias -and $file.Type -ceq 'Copy' -and
                    (Get-FileHash -LiteralPath $matching[0].SourcePath -Algorithm SHA256 -ErrorAction Stop).Hash -ine $file.State) {
                    throw "Receipt conflict: legacy alias source payload does not match '$($file.Destination)'."
                }
                foreach ($chain in $source.DependencyChains) {
                    $expected = [string[]]$chain.Clone()
                    if ($expected[0] -ine $receipt.Configuration -or $expected[-1] -ine $source.ProviderPackage) {
                        throw "Receipt conflict: invalid legacy dependency chain for '$($file.Destination)'."
                    }
                    $expected[0] = $Manifest.Name
                    $expected[-1] = $provider
                    $chainKey = $expected -join "`0"
                    if (-not @($matching[0].DependencyChains | Where-Object { ($_ -join "`0") -ieq $chainKey }).Count) {
                        throw "Receipt conflict: legacy dependency provenance does not match '$($file.Destination)'."
                    }
                }
            }
        }
    }
    Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $ProjectRoot -SkipPublishedFiles:$SkipPublishedFiles
    return $receipt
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

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetFileTime(
            SafeFileHandle handle, ref long creation, IntPtr access, IntPtr write);

        public static void RestoreLinkCreationTime(string path, long fileTime) {
            const uint FileWriteAttributes = 0x100;
            const uint ShareReadWriteDelete = 0x7;
            const uint OpenExisting = 3;
            const uint OpenReparsePoint = 0x00200000;
            using (SafeFileHandle handle = CreateFileW(path, FileWriteAttributes, ShareReadWriteDelete,
                    IntPtr.Zero, OpenExisting, OpenReparsePoint, IntPtr.Zero)) {
                if (handle.IsInvalid || !SetFileTime(handle, ref fileTime, IntPtr.Zero, IntPtr.Zero))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
            }
        }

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
    try {
        $nativePath = [IO.Path]::GetFullPath($Path)
        # Match .NET file operations for paths beyond the Win32 MAX_PATH limit.
        if ($nativePath.Length -ge 260 -and -not $nativePath.StartsWith('\\?\')) {
            $nativePath = if ($nativePath.StartsWith('\\')) { '\\?\UNC\' + $nativePath.Substring(2) }
            else { '\\?\' + $nativePath }
        }
        return [DeveloperEnvironment.ReceiptFileIdentity]::Read($nativePath)
    }
    catch { throw "Cannot establish receipt object identity at '$Path': $($_.Exception.Message)" }
}

function Set-ReceiptLinkCreationTime {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'The public command approves recovery before the journal restores a verified link.')]
    param([string]$Path, [long]$FileTime)

    $nativePath = [IO.Path]::GetFullPath($Path)
    if ($nativePath.Length -ge 260) { $nativePath = '\\?\' + $nativePath }
    [DeveloperEnvironment.ReceiptFileIdentity]::RestoreLinkCreationTime($nativePath, $FileTime)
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
                $path = $directory.Destination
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
                $path = $ownedDirectory.Destination
                if ([string]::Equals($directory, $path, $comparison)) {
                    throw "Receipt ownership conflict: directory '$directory' is already owned by configuration '$($receipt.Configuration)'."
                }
            }
        }
    }
}

function Get-OtherWorktreeExcludePattern {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$CommonGitDirectory
    )

    $output = @(& git -C $ProjectRoot worktree list --porcelain 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "Git could not enumerate linked worktrees for '$ProjectRoot': $($output -join ' ')"
    }
    $worktreePaths = @($output | Where-Object { $_ -is [string] -and $_.StartsWith('worktree ') } |
        ForEach-Object { $_.Substring('worktree '.Length) })
    $currentRoot = [IO.Path]::GetFullPath($ProjectRoot)
    if (-not @($worktreePaths | Where-Object {
        [string]::Equals([IO.Path]::GetFullPath($_), $currentRoot, [StringComparison]::OrdinalIgnoreCase)
    }).Count) {
        throw "Git worktree metadata did not include the current project '$ProjectRoot'."
    }

    $patterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($worktreePath in $worktreePaths) {
        $worktreeRoot = [IO.Path]::GetFullPath($worktreePath)
        if ([string]::Equals($worktreeRoot, $currentRoot, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $item = Get-ExistingItem $worktreeRoot
        if ($null -eq $item -or -not $item.PSIsContainer -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Cannot validate shared Git exclude ownership because linked worktree '$worktreeRoot' is missing or unsafe."
        }
        $linkedCommonDirectory = Get-GitPath -RepositoryPath $worktreeRoot -GitArgument '--git-common-dir'
        if (-not [IO.Path]::IsPathRooted($linkedCommonDirectory)) {
            $linkedCommonDirectory = Join-Path $worktreeRoot $linkedCommonDirectory
        }
        $linkedCommonDirectory = [IO.Path]::GetFullPath($linkedCommonDirectory)
        if (-not [string]::Equals(
                $linkedCommonDirectory, $CommonGitDirectory, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Linked worktree '$worktreeRoot' resolved to an unexpected Git metadata directory."
        }
        foreach ($receipt in @(Get-ConfigurationReceiptCatalog -ProjectRoot $worktreeRoot)) {
            foreach ($pattern in $receipt.ExcludePatterns) { $null = $patterns.Add($pattern) }
        }
    }
    return ,$patterns
}


Export-ModuleMember -Function Get-ConfigurationReceiptPath, Read-ConfigurationReceipt, Assert-ConfigurationReceiptState, Get-ConfigurationReceiptCatalog, Get-ReceiptObjectIdentity, Assert-ReceiptOwnershipAvailable, Get-ConfigurationRootOrigin, Add-ConfigurationRootOrigin,
    Get-ReceiptFileName, Get-ReceiptManagedSection, Get-ManagedSectionContent, Assert-ReceiptRootMatch, Select-ConfigurationReceiptCandidate,
    Find-ConfigurationInstallation, ConvertTo-StableReceiptJson, Get-OtherWorktreeExcludePattern,
    Set-ReceiptLinkCreationTime, ConvertTo-ReceiptRelativePath
