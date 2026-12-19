#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')

function Get-UserConfigurationReceiptPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppData, [Parameter(Mandatory)][string]$Configuration)

    $nameBytes = [Text.Encoding]::UTF8.GetBytes($Configuration.ToUpperInvariant())
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($nameBytes)).ToLowerInvariant()
    return Join-Path (Join-Path $LocalAppData 'DeveloperEnvironment\Receipts') "$hash.json"
}

function Get-ProjectDependencyOwnerKey {
    param([Parameter(Mandatory)][string]$ProjectRoot, [Parameter(Mandatory)][string]$Configuration,
        [Parameter(Mandatory)][string]$InstallationId)
    $identity = Get-ReceiptObjectIdentity -Path $ProjectRoot
    $name = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($Configuration.ToUpperInvariant()))).ToLowerInvariant()
    $receiptPath = Get-ConfigurationReceiptPath -ProjectRoot $ProjectRoot -Configuration $Configuration
    $encode = { param([string]$Value) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Value)) }
    return "project|$identity|$InstallationId|$name|$(& $encode $ProjectRoot)|$(& $encode $Configuration)|$(& $encode $receiptPath)"
}

function Get-UserPackageDependencyOwnerKey {
    param([Parameter(Mandatory)]$Installation)
    $name = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Installation.Name))
    $path = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Installation.ReceiptPath))
    return "user|$($Installation.Id)|$name|$path"
}

function Get-UserManagedSection {
    param([byte[]]$Bytes, [string]$BeginMarker, [string]$EndMarker)

    $hasBom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $offset = if ($hasBom) { 3 } else { 0 }
    try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes, $offset, $Bytes.Length - $offset) }
    catch { throw "Managed destination is not valid UTF-8: $($_.Exception.Message)" }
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

function ConvertTo-UserFileBytes {
    param([string]$Text, [bool]$HasBom)
    $encoding = [Text.UTF8Encoding]::new($HasBom, $true)
    return ,$encoding.GetBytes($Text)
}

function Test-UserReceiptJsonObject {
    param([System.Text.Json.JsonElement]$Element)
    if ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($property in $Element.EnumerateObject()) {
            if (-not $seen.Add($property.Name) -or
                -not (Test-UserReceiptJsonObject $property.Value)) { return $false }
        }
    }
    elseif ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        foreach ($item in $Element.EnumerateArray()) {
            if (-not (Test-UserReceiptJsonObject $item)) { return $false }
        }
    }
    return $true
}

function Read-UserConfigurationReceipt {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [string]$Configuration)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "User receipt is a reparse point: $Path" }
    $bytes = [IO.File]::ReadAllBytes($Path)
    try {
        $document = [System.Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes))
        if ($document.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object -or
            -not (Test-UserReceiptJsonObject $document.RootElement)) {
            throw 'receipt must be an object with unique properties.'
        }
        $allowed = @('schemaVersion', 'scope', 'configuration', 'installationId', 'configurationRoot',
            'userRoot', 'updatedUtc', 'files', 'explicitInstall', 'dependents', 'dependencies')
        foreach ($property in $document.RootElement.EnumerateObject()) {
            if ($property.Name -cnotin $allowed) { throw "unknown user receipt property '$($property.Name)'." }
        }
        $data = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        $document.Dispose()
    }
    catch { throw "Invalid user receipt '$Path': $($_.Exception.Message)" }
    if ($data.schemaVersion -ne 1 -or $data.scope -cne 'user') { throw "Unsupported or invalid user receipt '$Path'." }
    if ($Configuration -and $data.configuration -ine $Configuration) { throw "User receipt configuration mismatch at '$Path'." }
    foreach ($field in @('configuration', 'installationId', 'configurationRoot', 'userRoot', 'updatedUtc', 'files', 'explicitInstall', 'dependents')) {
        if (-not $data.ContainsKey($field)) { throw "Invalid user receipt '$Path': missing '$field'." }
    }
    if ($data.files -isnot [array] -or $data.dependents -isnot [array] -or
        $data.dependencies -isnot [array] -or $data.configurationRoot -isnot [Collections.IDictionary] -or
        -not $data.configurationRoot.Contains('path') -or -not $data.configurationRoot.Contains('identity') -or
        -not [IO.Path]::IsPathFullyQualified([string]$data.configurationRoot.path) -or
        [string]$data.configurationRoot.identity -cnotmatch '^[0-9a-f]{40}$' -or
        $data.userRoot -isnot [Collections.IDictionary] -or -not $data.userRoot.Contains('path') -or
        -not $data.userRoot.Contains('identity') -or
        -not [IO.Path]::IsPathFullyQualified([string]$data.userRoot.path) -or
        [string]$data.userRoot.identity -cnotmatch '^[0-9a-f]{40}$') {
        throw "Invalid user receipt '$Path': invalid collection or configuration-root fields."
    }
    $guid = [guid]::Empty
    if (-not [guid]::TryParseExact([string]$data.installationId, 'D', [ref]$guid) -or $guid -eq [guid]::Empty) {
        throw "Invalid installation identity in user receipt '$Path'."
    }
    if ($data.explicitInstall -isnot [bool]) { throw "Invalid explicit-install ownership in user receipt '$Path'." }
    foreach ($entry in $data.files) {
        if ($entry -isnot [Collections.IDictionary] -or -not $entry.Contains('destination') -or
            -not $entry.Contains('identity') -or -not $entry.Contains('createdByInstaller') -or
            -not $entry.Contains('managedSection') -or -not $entry.Contains('state') -or
            -not [IO.Path]::IsPathFullyQualified([string]$entry.destination) -or
            [string]$entry.identity -cnotmatch '^[0-9a-f]{40}$' -or
            $entry.createdByInstaller -isnot [bool] -or $entry.managedSection -isnot [bool]) {
            throw "Invalid user receipt '$Path': malformed file ownership entry."
        }
        if ($entry.managedSection -and (
            -not $entry.Contains('beginMarker') -or -not $entry.Contains('endMarker') -or
            -not $entry.Contains('managedHash') -or [string]$entry.managedHash -cnotmatch '^[0-9a-f]{64}$' -or
            $entry.separatorAdded -isnot [bool])) {
            throw "Invalid user receipt '$Path': malformed managed-section entry."
        }
        if (-not $entry.managedSection -and [string]$entry.state -cnotmatch '^[0-9a-f]{64}$') {
            throw "Invalid user receipt '$Path': malformed file content hash."
        }
    }
    foreach ($dependent in $data.dependents) {
        if ($dependent -isnot [Collections.IDictionary] -or -not $dependent.Contains('Key') -or
            [string]::IsNullOrWhiteSpace([string]$dependent.Key)) {
            throw "Invalid user receipt '$Path': malformed dependency registration."
        }
    }
    return [pscustomobject]@{
        Path = [IO.Path]::GetFullPath($Path); OriginalBytes = [IO.File]::ReadAllBytes($Path)
        ObjectIdentity = Get-ReceiptObjectIdentity -Path $Path
        SchemaVersion = 1; Configuration = [string]$data.configuration; InstallationId = [string]$data.installationId
        ConfigurationRoot = $data.configurationRoot; UpdatedUtc = [string]$data.updatedUtc
        UserRoot = $data.userRoot
        Files = @($data.files); ExplicitInstall = [bool]$data.explicitInstall
        Dependents = @($data.dependents); Dependencies = @($data.dependencies)
    }
}

function Assert-UserScopeSnapshot {
    param([string]$Path, $Snapshot)
    $item = Get-ExistingItem $Path
    if (-not $Snapshot.Existed) {
        if ($null -ne $item) { throw "User destination appeared after planning: $Path" }
        return
    }
    if ($null -eq $item -or $item.PSIsContainer -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ReceiptObjectIdentity -Path $Path) -cne $Snapshot.Identity -or
        -not (Test-BytesEqual ([IO.File]::ReadAllBytes($Path)) $Snapshot.Bytes)) {
        throw "User destination changed after planning: $Path"
    }
}

function Assert-UserConfigurationReceiptState {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Receipt, [string[]]$IgnoreDependentInstallation = @(),
        [string]$UserProfilePath = $env:USERPROFILE)

    $currentUserRoot = [IO.Path]::GetFullPath($UserProfilePath)
    $userRootItem = Get-ExistingItem $currentUserRoot
    if ($null -eq $userRootItem -or -not $userRootItem.PSIsContainer -or
        ($userRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        -not [string]::Equals([IO.Path]::GetFullPath($Receipt.UserRoot.path), $currentUserRoot,
            $(if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal })) -or
        (Get-ReceiptObjectIdentity -Path $currentUserRoot) -cne $Receipt.UserRoot.identity) {
        throw 'User receipt conflict: recorded user-profile root identity or path differs.'
    }

    foreach ($file in $Receipt.Files) {
        if (-not (Test-PathIsWithinDirectory -ParentPath $currentUserRoot -ChildPath $file.destination)) {
            throw "User receipt conflict: destination escapes the user profile: $($file.destination)"
        }
        if (-not (Test-Path -LiteralPath $file.destination -PathType Leaf)) {
            throw "User receipt conflict: managed destination is missing: $($file.destination)"
        }
        $item = Get-Item -LiteralPath $file.destination -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "User receipt conflict: destination is a reparse point: $($file.destination)"
        }
        if ((Get-ReceiptObjectIdentity -Path $file.destination) -cne $file.identity) {
            throw "User receipt conflict: destination identity changed: $($file.destination)"
        }
        $bytes = [IO.File]::ReadAllBytes($file.destination)
        if ($file.managedSection) {
            $section = Get-UserManagedSection $bytes $file.beginMarker $file.endMarker
            if (-not $section.Found -or $section.BlockHash -cne $file.managedHash) {
                throw "User receipt conflict: managed section was removed or modified: $($file.destination)"
            }
        }
        elseif ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() -cne $file.state) {
            throw "User receipt conflict: managed file was modified: $($file.destination)"
        }
    }
    foreach ($dependent in $Receipt.Dependents) {
        $key = [string]$dependent.Key
        if ($IgnoreDependentInstallation -contains $key) { continue }
        $parts = $key.Split('|')
        if ($parts[0] -eq 'project') {
            if ($parts.Count -ne 7) { throw "User receipt conflict: malformed project dependency relationship '$key'." }
            try {
                $projectRoot = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($parts[4]))
                $configuration = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($parts[5]))
                $projectReceiptPath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($parts[6]))
            }
            catch { throw "User receipt conflict: malformed project dependency relationship '$key'." }
            if ((Get-ReceiptObjectIdentity -Path $projectRoot) -cne $parts[1]) {
                throw "User receipt conflict: dependent project identity changed: $projectRoot"
            }
            $projectReceipt = Read-ConfigurationReceipt -Path $projectReceiptPath -Configuration $configuration
            if ($null -eq $projectReceipt -or $projectReceipt.InstallationId -cne $parts[2]) {
                throw "User receipt conflict: orphaned project dependency relationship '$key'."
            }
            Assert-ConfigurationReceiptState -Receipt $projectReceipt -ProjectRoot $projectRoot
        }
        elseif ($parts[0] -eq 'user') {
            if ($parts.Count -ne 4) { throw "User receipt conflict: malformed user dependency relationship '$key'." }
            try {
                $configuration = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($parts[2]))
                $userReceiptPath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($parts[3]))
            }
            catch { throw "User receipt conflict: malformed user dependency relationship '$key'." }
            $userReceipt = Read-UserConfigurationReceipt -Path $userReceiptPath -Configuration $configuration
            if ($null -eq $userReceipt -or $userReceipt.InstallationId -cne $parts[1]) {
                throw "User receipt conflict: orphaned user dependency relationship '$key'."
            }
            $expectedOwner = Get-UserPackageDependencyOwnerKey ([pscustomobject]@{
                Id = $Receipt.InstallationId; Name = $Receipt.Configuration; ReceiptPath = $Receipt.Path
            })
            if (-not @($userReceipt.Dependents | Where-Object Key -eq $expectedOwner).Count) {
                throw "User receipt conflict: inconsistent user dependency relationship '$key'."
            }
        }
        else { throw "User receipt conflict: unknown dependency relationship '$key'." }
    }
}

function New-UserManagedFileContent {
    param([byte[]]$Original, [byte[]]$Payload, [string]$BeginMarker, [string]$EndMarker,
        [bool]$HasReceipt, $PreviousFile)

    $bom = $Original.Length -ge 3 -and $Original[0] -eq 0xEF -and $Original[1] -eq 0xBB -and $Original[2] -eq 0xBF
    $parsed = Get-UserManagedSection $Original $BeginMarker $EndMarker
    if ($parsed.Found -and -not $HasReceipt) { throw 'Managed section conflict: markers exist without a DeveloperEnvironment receipt.' }
    if ($HasReceipt -and -not $parsed.Found) { throw 'Managed section conflict: receipt exists but its managed section is missing.' }
    if ($parsed.Found -and $parsed.BlockHash -cne $PreviousFile.managedHash) {
        throw "Managed section conflict: content was externally modified: $($PreviousFile.destination)"
    }
    $newline = if ($parsed.Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $payloadText = $utf8.GetString($Payload)
    $payloadText = $payloadText -replace "`r`n|`r|`n", $newline
    $payloadText = $payloadText.TrimEnd("`r", "`n")
    $blockText = $BeginMarker + $newline + $payloadText + $newline + $EndMarker
    if ($parsed.Found) {
        $updated = $parsed.PrefixText + $blockText + $parsed.SuffixText
        $blockHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
            [Text.Encoding]::UTF8.GetBytes($blockText))).ToLowerInvariant()
        return [pscustomobject]@{
            Bytes = (ConvertTo-UserFileBytes $updated $bom); Hash = $blockHash
            SeparatorAdded = [bool]$PreviousFile.separatorAdded; HasBom = $bom
        }
    }
    $separator = if ($parsed.Text.Length -gt 0 -and $parsed.Text -notmatch '(?:\r\n|\n|\r)$') { $newline } else { '' }
    $updated = $parsed.Text + $separator + $blockText
    $bytes = ConvertTo-UserFileBytes $updated $bom
    $blockHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($blockText))).ToLowerInvariant()
    return [pscustomobject]@{ Bytes = $bytes; Hash = $blockHash; SeparatorAdded = [bool]$separator; HasBom = $bom }
}

function Invoke-UserConfigurationInstall {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)]$Manifest,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [string]$UserProfilePath = $env:USERPROFILE,
        [string]$LocalAppDataPath = $env:LOCALAPPDATA,
        [switch]$ExplicitInstall,
        [string[]]$DependentInstallations = @()
    )

    Assert-ConfigurationExecutionSupported $Manifest.ResolvedPackages
    if (-not $IsWindows) { throw 'User configuration receipts require Windows filesystem identities.' }
    $root = [IO.Path]::GetFullPath($UserProfilePath)
    $local = [IO.Path]::GetFullPath($LocalAppDataPath)
    $profileItem = Get-ExistingItem $root
    $localItem = Get-ExistingItem $local
    if ($null -eq $profileItem -or -not $profileItem.PSIsContainer -or
        ($profileItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "User profile root must be a regular directory: $root"
    }
    if ($null -eq $localItem -or -not $localItem.PSIsContainer -or
        ($localItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Local app data root must be a regular directory: $local"
    }
    $rootOrigin = Get-ConfigurationRootOrigin -ConfigurationRoot $ConfigurationRoot
    $snapshots = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $operations = [Collections.Generic.List[object]]::new()
    $userPackages = @($Manifest.ResolvedPackages | Where-Object Scope -eq 'user')
    $planned = [Collections.Generic.List[object]]::new()
    $userDestinations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($package in $userPackages) {
        $receiptPath = Get-UserConfigurationReceiptPath $local $package.Name
        Assert-SafeDestinationParent -RepositoryRoot $local -Path $receiptPath
        $receipt = Read-UserConfigurationReceipt $receiptPath $package.Name
        if ($null -ne $receipt) {
            if ($receipt.ConfigurationRoot.identity -cne $rootOrigin.identity) {
                throw "User receipt conflict: configuration root identity differs for '$($package.Name)'."
            }
            Assert-UserConfigurationReceiptState $receipt -UserProfilePath $root
        }
        $currentFiles = if ($receipt) { @($receipt.Files) } else { @() }
        $files = @($Manifest.Files | Where-Object ProviderPackage -eq $package.Name)
        $entries = [Collections.Generic.List[object]]::new()
        foreach ($file in $files) {
            $destination = [IO.Path]::GetFullPath((Join-Path $root $file.Destination))
            if (-not (Test-PathIsWithinDirectory $root $destination)) { throw "User destination escapes the user profile: $($file.Destination)" }
            if (-not $userDestinations.Add($destination)) {
                throw "User dependency destination conflict: more than one package targets '$destination'."
            }
            Assert-SafeDestinationParent -RepositoryRoot $root -Path $destination
            $oldEntry = @($currentFiles | Where-Object { $_.destination -ieq $destination }) | Select-Object -First 1
            $destinationItem = Get-ExistingItem $destination
            if ($null -ne $destinationItem -and ($destinationItem.PSIsContainer -or
                ($destinationItem.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
                throw "User destination must be a regular file: $destination"
            }
            $existing = $null -ne $destinationItem
            [byte[]]$oldBytes = @()
            if ($existing) { $oldBytes = [IO.File]::ReadAllBytes($destination) }
            if ($package.ManagedSection) {
                $result = New-UserManagedFileContent $oldBytes ([IO.File]::ReadAllBytes($file.SourcePath)) `
                    $package.ManagedSection.BeginMarker $package.ManagedSection.EndMarker `
                    ($null -ne $oldEntry) $oldEntry
                $entry = [ordered]@{
                    destination = $destination; identity = ''
                    createdByInstaller = if ($oldEntry) { [bool]$oldEntry.createdByInstaller } else { -not $existing }
                    managedSection = $true; beginMarker = $package.ManagedSection.BeginMarker
                    endMarker = $package.ManagedSection.EndMarker; managedHash = $result.Hash
                    separatorAdded = [bool]$result.SeparatorAdded; state = ''
                }
                $newBytes = $result.Bytes
            }
            else {
                if ($existing -and ($null -eq $oldEntry -or $oldEntry.managedSection)) {
                    throw "User destination already exists and is not receipt-owned as a whole file: $destination"
                }
                $newBytes = [IO.File]::ReadAllBytes($file.SourcePath)
                $entry = [ordered]@{ destination = $destination; identity = ''
                    createdByInstaller = if ($oldEntry) { [bool]$oldEntry.createdByInstaller } else { -not $existing }
                    managedSection = $false; state = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($newBytes)).ToLowerInvariant() }
            }
            $entries.Add([pscustomobject]@{ Path = $destination; Bytes = $newBytes; Entry = $entry; Existing = $existing })
            if (-not $snapshots.ContainsKey($destination)) {
                $snapshots.Add($destination, [pscustomobject]@{
                    Existed = $existing; Bytes = $oldBytes; ExpectedBytes = $null
                    Identity = if ($existing) { Get-ReceiptObjectIdentity -Path $destination } else { $null }
                })
            }
        }
        $id = if ($receipt) { $receipt.InstallationId } else { [guid]::NewGuid().ToString('D') }
        $priorDependencies = if ($receipt) { @($receipt.Dependents) } else { @() }
        $allDependents = [Collections.Generic.List[object]]::new()
        foreach ($existingDependent in $priorDependencies) { $allDependents.Add($existingDependent) }
        foreach ($owner in $DependentInstallations) {
            if (-not @($allDependents | Where-Object Key -eq $owner).Count) {
                $allDependents.Add([pscustomobject]@{ Key = $owner })
            }
        }
        $planned.Add([pscustomobject]@{
            Name = $package.Name; ReceiptPath = $receiptPath; Receipt = $receipt; Entries = $entries.ToArray()
            Id = $id; Package = $package
            Explicit = ([bool]$ExplicitInstall -and $package.Name -eq $Manifest.Name) -or ($receipt -and $receipt.ExplicitInstall)
            Dependents = $allDependents.ToArray(); Dependencies = @($package.Dependencies | ForEach-Object Package)
        })
        if ($receipt) { $snapshots[$receiptPath] = [pscustomobject]@{
            Existed = $true; Bytes = $receipt.OriginalBytes; Identity = $receipt.ObjectIdentity; ExpectedBytes = $null
        } }
        else { $snapshots[$receiptPath] = [pscustomobject]@{
            Existed = $false; Bytes = [byte[]]@(); Identity = $null; ExpectedBytes = $null
        } }
    }
    foreach ($operation in $planned) {
        foreach ($dependencyName in $operation.Dependencies) {
            $dependency = @($planned | Where-Object Name -eq $dependencyName)
            if ($dependency.Count -ne 1) { throw "Resolved user dependency '$dependencyName' has no unique installation." }
            $dependencyKey = Get-UserPackageDependencyOwnerKey $operation
            if (-not @($dependency[0].Dependents | Where-Object Key -eq $dependencyKey).Count) {
                $dependency[0].Dependents += [pscustomobject]@{ Key = $dependencyKey }
            }
        }
    }
    foreach ($operation in $planned) { $operations.Add($operation) }
    if (-not $PSCmdlet.ShouldProcess($Manifest.Name, 'Install user-scoped configuration')) { return }
    $written = [Collections.Generic.List[string]]::new()
    try {
        foreach ($path in $snapshots.Keys) { Assert-UserScopeSnapshot $path $snapshots[$path] }
        foreach ($operation in $operations) {
            foreach ($entry in $operation.Entries) {
                $parent = Split-Path -Parent $entry.Path
                if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                Assert-SafeDestinationParent -RepositoryRoot $root -Path $entry.Path
                Assert-UserScopeSnapshot $entry.Path $snapshots[$entry.Path]
                $snapshots[$entry.Path].ExpectedBytes = $entry.Bytes
                $written.Add($entry.Path)
                [IO.File]::WriteAllBytes($entry.Path, $entry.Bytes)
                $entry.Entry.identity = Get-ReceiptObjectIdentity -Path $entry.Path
            }
            $data = [ordered]@{
                schemaVersion = 1; scope = 'user'; configuration = $operation.Name; installationId = $operation.Id
                configurationRoot = $rootOrigin; updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
                userRoot = [ordered]@{ path = $root; identity = Get-ReceiptObjectIdentity -Path $root }
                files = @($operation.Entries | ForEach-Object Entry)
                explicitInstall = [bool]$operation.Explicit; dependents = @($operation.Dependents)
                dependencies = @($operation.Dependencies)
            }
            $receiptDirectory = Split-Path -Parent $operation.ReceiptPath
            if (-not (Test-Path -LiteralPath $receiptDirectory -PathType Container)) { New-Item -ItemType Directory -Path $receiptDirectory -Force | Out-Null }
            Assert-SafeDestinationParent -RepositoryRoot $local -Path $operation.ReceiptPath
            Assert-UserScopeSnapshot $operation.ReceiptPath $snapshots[$operation.ReceiptPath]
            $receiptBytes = [Text.UTF8Encoding]::new($false).GetBytes(($data | ConvertTo-Json -Depth 12))
            $snapshots[$operation.ReceiptPath].ExpectedBytes = $receiptBytes
            $written.Add($operation.ReceiptPath)
            [IO.File]::WriteAllBytes($operation.ReceiptPath, $receiptBytes)
            $null = Read-UserConfigurationReceipt $operation.ReceiptPath $operation.Name
        }
    }
    catch {
        $failure = $_
        foreach ($path in $written) {
            try {
                $snapshot = $snapshots[$path]
                $item = Get-ExistingItem $path
                if ($null -eq $item -or $item.PSIsContainer -or
                    ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'The changed object is missing or unsafe; preserving it for inspection.'
                }
                if ($snapshot.Existed) {
                    if ((Get-ReceiptObjectIdentity -Path $path) -cne $snapshot.Identity) {
                        throw 'The changed object identity no longer matches the planned object.'
                    }
                    [IO.File]::WriteAllBytes($path, $snapshot.Bytes)
                }
                elseif (Test-BytesEqual ([IO.File]::ReadAllBytes($path)) $snapshot.ExpectedBytes) {
                    [IO.File]::Delete($path)
                }
                else { throw 'The newly written object changed; preserving it for inspection.' }
            }
            catch { Write-Warning "User configuration rollback failed at '$path': $($_.Exception.Message)" }
        }
        throw "User configuration installation failed and was rolled back: $($failure.Exception.Message)"
    }
}

function Remove-UserConfigurationDependency {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppDataPath, [Parameter(Mandatory)][string]$DependentInstallation,
        [string]$UserProfilePath = $env:USERPROFILE)

    $directory = Join-Path $LocalAppDataPath 'DeveloperEnvironment\Receipts'
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return }
    foreach ($path in Get-ChildItem -LiteralPath $directory -Filter '*.json' -File) {
        $receipt = Read-UserConfigurationReceipt $path.FullName
        if (-not @($receipt.Dependents | Where-Object Key -eq $DependentInstallation).Count) { continue }
        Assert-UserConfigurationReceiptState $receipt -IgnoreDependentInstallation $DependentInstallation `
            -UserProfilePath $UserProfilePath
        if ((Get-ReceiptObjectIdentity -Path $receipt.Path) -cne $receipt.ObjectIdentity -or
            -not (Test-BytesEqual ([IO.File]::ReadAllBytes($receipt.Path)) $receipt.OriginalBytes)) {
            throw "User receipt changed before dependency release: $($receipt.Path)"
        }
        $remaining = @($receipt.Dependents | Where-Object Key -ne $DependentInstallation)
        if ($remaining.Count -eq 0 -and -not $receipt.ExplicitInstall) {
            Remove-UserConfigurationInstallation -Receipt $receipt -IgnoreDependentInstallation $DependentInstallation `
                -UserProfilePath $UserProfilePath
        }
        else {
            $data = [IO.File]::ReadAllText($receipt.Path) | ConvertFrom-Json -AsHashtable
            $data.dependents = $remaining
            $data.updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
            [IO.File]::WriteAllText($receipt.Path, ($data | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
        }
    }
}

function Test-UserConfigurationDependencyRegistration {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppDataPath,
        [Parameter(Mandatory)][string]$DependentInstallation)

    $directory = Join-Path $LocalAppDataPath 'DeveloperEnvironment\Receipts'
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return $false }
    foreach ($path in Get-ChildItem -LiteralPath $directory -Filter '*.json' -File) {
        $receipt = Read-UserConfigurationReceipt $path.FullName
        if ($null -ne $receipt -and @($receipt.Dependents | Where-Object Key -eq $DependentInstallation).Count) {
            return $true
        }
    }
    return $false
}

function Remove-UserConfigurationInstallation {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Receipt, [switch]$ClearExplicit,
        [string[]]$IgnoreDependentInstallation = @(), [string]$UserProfilePath = $env:USERPROFILE)

    Assert-UserConfigurationReceiptState $Receipt -IgnoreDependentInstallation $IgnoreDependentInstallation `
        -UserProfilePath $UserProfilePath
    if ((Get-ReceiptObjectIdentity -Path $Receipt.Path) -cne $Receipt.ObjectIdentity -or
        -not (Test-BytesEqual ([IO.File]::ReadAllBytes($Receipt.Path)) $Receipt.OriginalBytes)) {
        throw "User receipt changed before uninstall: $($Receipt.Path)"
    }
    $remainingDependents = @($Receipt.Dependents | Where-Object {
        $IgnoreDependentInstallation -notcontains $_.Key
    })
    if ($ClearExplicit -and $remainingDependents.Count -gt 0) {
        if (-not $Receipt.ExplicitInstall) {
            throw "User configuration '$($Receipt.Configuration)' is held only by dependent installations and cannot be explicitly uninstalled."
        }
        if ((Get-ReceiptObjectIdentity -Path $Receipt.Path) -cne $Receipt.ObjectIdentity -or
            -not (Test-BytesEqual ([IO.File]::ReadAllBytes($Receipt.Path)) $Receipt.OriginalBytes)) {
            throw "User receipt changed before explicit ownership update: $($Receipt.Path)"
        }
        $data = [IO.File]::ReadAllText($Receipt.Path) | ConvertFrom-Json -AsHashtable
        $data.explicitInstall = $false
        $data.updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        [IO.File]::WriteAllText($Receipt.Path, ($data | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
        return
    }
    if ($remainingDependents.Count -gt 0 -or ($Receipt.ExplicitInstall -and -not $ClearExplicit)) {
        throw "User configuration '$($Receipt.Configuration)' is still explicitly installed or required by dependent installations."
    }
    $fileSnapshots = @($Receipt.Files | ForEach-Object {
        [pscustomobject]@{ Path = $_.destination; Bytes = [IO.File]::ReadAllBytes($_.destination); Entry = $_ }
    })
    $journal = [Collections.Generic.List[object]]::new()
    $receiptBackup = Join-Path (Split-Path -Parent $Receipt.Path) (
        '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.user-uninstall'
    )
    try {
        foreach ($snapshot in $fileSnapshots) {
            $file = $snapshot.Entry
            $bytes = $snapshot.Bytes
            if ($file.managedSection) {
                $section = Get-UserManagedSection $bytes $file.beginMarker $file.endMarker
                $updatedText = $section.PrefixText + $section.SuffixText
                if ($file.separatorAdded) {
                    if ($section.PrefixText.EndsWith("`r`n", [StringComparison]::Ordinal)) {
                        $updatedText = $updatedText.Substring(0, $updatedText.Length - 2) + $section.SuffixText
                    }
                    elseif ($section.PrefixText.EndsWith("`n", [StringComparison]::Ordinal) -or
                        $section.PrefixText.EndsWith("`r", [StringComparison]::Ordinal)) {
                        $updatedText = $updatedText.Substring(0, $updatedText.Length - 1) + $section.SuffixText
                    }
                }
                $out = ConvertTo-UserFileBytes $updatedText $section.HasBom
                if ($file.createdByInstaller -and $out.Length -le $(if ($section.HasBom) { 3 } else { 0 })) {
                    $backup = Join-Path (Split-Path -Parent $file.destination) (
                        '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.user-uninstall'
                    )
                    [IO.File]::Move($file.destination, $backup)
                    $journal.Add([pscustomobject]@{ Path = $file.destination; Backup = $backup })
                }
                else { [IO.File]::WriteAllBytes($file.destination, $out) }
            }
            elseif ($file.createdByInstaller) {
                $backup = Join-Path (Split-Path -Parent $file.destination) (
                    '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.user-uninstall'
                )
                [IO.File]::Move($file.destination, $backup)
                $journal.Add([pscustomobject]@{ Path = $file.destination; Backup = $backup })
            }
        }
        [IO.File]::Move($Receipt.Path, $receiptBackup)
    }
    catch {
        $failure = $_
        foreach ($snapshot in $fileSnapshots) {
            try {
                if (Test-Path -LiteralPath $snapshot.Path -PathType Leaf) {
                    [IO.File]::WriteAllBytes($snapshot.Path, $snapshot.Bytes)
                }
                else {
                    $fileBackupRecord = @($journal | Where-Object Path -eq $snapshot.Path | Select-Object -First 1)
                    if ($fileBackupRecord.Count -eq 1) { [IO.File]::Move($fileBackupRecord[0].Backup, $snapshot.Path) }
                }
            }
            catch { Write-Warning "User uninstall rollback failed at '$($snapshot.Path)': $($_.Exception.Message)" }
        }
        if (Test-Path -LiteralPath $receiptBackup -PathType Leaf) {
            try { [IO.File]::Move($receiptBackup, $Receipt.Path) }
            catch { Write-Warning "User receipt rollback failed at '$($Receipt.Path)': $($_.Exception.Message)" }
        }
        throw "User configuration uninstall failed and was rolled back: $($failure.Exception.Message)"
    }
    foreach ($record in $journal) {
        try { [IO.File]::Delete($record.Backup) }
        catch { Write-Warning "User configuration uninstall committed; retained backup '$($record.Backup)': $($_.Exception.Message)" }
    }
    try { [IO.File]::Delete($receiptBackup) }
    catch { Write-Warning "User configuration uninstall committed; retained receipt backup '$receiptBackup': $($_.Exception.Message)" }
    foreach ($dependency in $Receipt.Dependencies) {
        $localAppData = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $Receipt.Path))
        try {
            Remove-UserConfigurationDependency -LocalAppDataPath $localAppData -UserProfilePath $UserProfilePath `
                -DependentInstallation (Get-UserPackageDependencyOwnerKey ([pscustomobject]@{
                    Id = $Receipt.InstallationId; Name = $Receipt.Configuration; ReceiptPath = $Receipt.Path
                }))
        }
        catch {
            Write-Warning "User configuration was removed, but dependency '$dependency' could not be released: $($_.Exception.Message) The dependent receipt is preserved for safe recovery."
        }
    }
}

function Uninstall-UserConfiguration {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppDataPath, [Parameter(Mandatory)][string]$Configuration,
        [string]$UserProfilePath = $env:USERPROFILE)
    $path = Get-UserConfigurationReceiptPath $LocalAppDataPath $Configuration
    $receipt = Read-UserConfigurationReceipt $path $Configuration
    if ($null -eq $receipt) { throw "No user-scoped receipt found for '$Configuration'." }
    Remove-UserConfigurationInstallation -Receipt $receipt -ClearExplicit -UserProfilePath $UserProfilePath
}

Export-ModuleMember -Function Get-UserConfigurationReceiptPath, Read-UserConfigurationReceipt,
    Assert-UserConfigurationReceiptState, Invoke-UserConfigurationInstall,
    Remove-UserConfigurationDependency, Remove-UserConfigurationInstallation,
    Get-ProjectDependencyOwnerKey, Test-UserConfigurationDependencyRegistration, Uninstall-UserConfiguration
