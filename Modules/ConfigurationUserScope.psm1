#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationManifest.psm1')

function Get-UserConfigurationReceiptPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppData, [string]$Configuration,
        [string]$PackageId, [string]$ConfigurationRootIdentity)

    $leaf = Get-ReceiptFileName -Configuration $Configuration -PackageId $PackageId -ConfigurationRootIdentity $ConfigurationRootIdentity
    return Join-Path (Join-Path $LocalAppData 'DeveloperEnvironment\Receipts') $leaf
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
    $document = $null
    try {
        $document = [System.Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]::new($bytes))
        if ($document.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object -or
            -not (Test-UserReceiptJsonObject $document.RootElement)) {
            throw 'receipt must be an object with unique properties.'
        }
        $version = [System.Text.Json.JsonElement]::new()
        if (-not $document.RootElement.TryGetProperty('schemaVersion', [ref]$version) -or
            $version.ValueKind -ne [System.Text.Json.JsonValueKind]::Number -or $version.GetRawText() -cnotin @('1', '2')) {
            throw 'Unsupported user receipt schemaVersion; expected 1 or 2.'
        }
        if ($version.GetRawText() -ceq '2') {
            return Read-ConfigurationReceipt -Path $Path -Configuration $Configuration -UserScope
        }
        $allowed = @('schemaVersion', 'scope', 'configuration', 'installationId', 'configurationRoot',
            'userRoot', 'updatedUtc', 'files', 'explicitInstall', 'dependents', 'dependencies')
        foreach ($property in $document.RootElement.EnumerateObject()) {
            if ($property.Name -cnotin $allowed) { throw "unknown user receipt property '$($property.Name)'." }
        }
        $data = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    }
    catch { throw "Invalid user receipt '$Path': $($_.Exception.Message)" }
    finally { if ($null -ne $document) { $document.Dispose() } }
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
        Path = [IO.Path]::GetFullPath($Path); OriginalBytes = $bytes
        ObjectIdentity = Get-ReceiptObjectIdentity -Path $Path
        SchemaVersion = 1; Configuration = [string]$data.configuration; InstallationId = [string]$data.installationId
        ConfigurationRoot = $data.configurationRoot; UpdatedUtc = [string]$data.updatedUtc
        UserRoot = $data.userRoot
        Files = @($data.files); ExplicitInstall = [bool]$data.explicitInstall
        Dependents = @($data.dependents); Dependencies = @($data.dependencies)
    }
}

function Get-UserConfigurationReceiptCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppDataPath, [string]$UserProfilePath = $env:USERPROFILE,
        [switch]$StableOnly)

    if ($null -eq (Get-ExistingItem $LocalAppDataPath)) { return }
    $probe = Get-UserConfigurationReceiptPath $LocalAppDataPath '__catalog_probe__'
    Assert-SafeDestinationParent -RepositoryRoot $LocalAppDataPath -Path $probe
    $directory = Split-Path -Parent $probe
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return }
    $ids = [Collections.Generic.HashSet[guid]]::new()
    $catalog = [Collections.Generic.List[object]]::new()
    $claims = [Collections.Generic.List[object]]::new()
    foreach ($item in Get-ChildItem -LiteralPath $directory -Filter '*.json' -Force | Sort-Object Name) {
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "User receipt must be a regular file: $($item.FullName)"
        }
        $receipt = Read-UserConfigurationReceipt $item.FullName
        if ($StableOnly -and $receipt.SchemaVersion -eq 1 -and $item.Name -cnotlike 'id-*') { continue }
        $profileRoot = Get-ConfigurationRootOrigin $UserProfilePath
        $expectedLeaf = if ($receipt.SchemaVersion -eq 1) {
            Assert-ReceiptRootMatch -Recorded $receipt.UserRoot -Actual $profileRoot -Label 'user-profile root'
            Get-ReceiptFileName -Configuration $receipt.Configuration
        }
        else {
            Assert-ReceiptRootMatch -Recorded $receipt.DestinationRoot -Actual $profileRoot -Label 'user-profile root'
            Get-ReceiptFileName -PackageId $receipt.PackageId -ConfigurationRootIdentity $receipt.ConfigurationRoot.Identity
        }
        if ($item.Name -cne $expectedLeaf -or -not $ids.Add([guid]$receipt.InstallationId)) {
            throw "User receipt conflict: unexpected address or duplicate installation identity: $($item.FullName)"
        }
        $destinations = @(Get-UserReceiptClaimPath $receipt $profileRoot.Path)
        $directories = @(if ($receipt.SchemaVersion -eq 2) {
            $receipt.Directories | ForEach-Object { Join-Path $profileRoot.Path $_.Destination }
        })
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($path in ($destinations + $directories)) {
            if ($path -ieq $profileRoot.Path -or -not (Test-PathIsWithinDirectory $profileRoot.Path $path) -or -not $seen.Add($path)) {
                throw "User receipt conflict: invalid or duplicate destination '$path'."
            }
        }
        Assert-ReceiptOwnershipAvailable -Catalog $claims.ToArray() -Destinations $destinations -Directories $directories
        $claims.Add([pscustomobject]@{
            Configuration = $receipt.Configuration
            Files = @($destinations | ForEach-Object { [pscustomobject]@{ Destination = $_ } })
            Directories = @($directories | ForEach-Object { [pscustomobject]@{ Destination = $_ } })
        })
        $catalog.Add($receipt)
    }
    return $catalog.ToArray()
}

function Get-UserReceiptClaimPath {
    param($Receipt, [string]$profileRoot)

    foreach ($file in $Receipt.Files) {
        if ($Receipt.SchemaVersion -eq 1) { [IO.Path]::GetFullPath($file.destination) }
        else { [IO.Path]::GetFullPath((Join-Path $profileRoot $file.Destination)) }
    }
}

function Assert-LegacyUserReceiptAvailable {
    param([object[]]$StableReceipts, [string]$Configuration, [string[]]$Destinations, [string]$profileRoot,
        [guid]$InstallationId = [guid]::Empty)

    foreach ($receipt in $StableReceipts) {
        if ([guid]$receipt.InstallationId -eq $InstallationId) {
            throw "User receipt conflict: duplicate installation identity '$InstallationId' in user receipt v2: $($receipt.Path)"
        }
        if ($receipt.Configuration -ieq $Configuration) {
            throw "Receipt execution is not supported for user receipt v2: $($receipt.Path)"
        }
        foreach ($path in @(Get-UserReceiptClaimPath $receipt $profileRoot)) {
            foreach ($destination in $Destinations) {
                if ($destination -ieq $path -or (Test-PathIsWithinDirectory $path $destination) -or
                    (Test-PathIsWithinDirectory $destination $path)) {
                    throw "Receipt execution is not supported for user receipt v2 claim at '$path'."
                }
            }
        }
        foreach ($directory in $receipt.Directories) {
            $path = Join-Path $profileRoot $directory.Destination
            foreach ($destination in $Destinations) {
                if (Test-PathIsWithinDirectory $destination $path) {
                    throw "Receipt execution is not supported for user receipt v2 directory claim at '$path'."
                }
            }
        }
    }
}

function Find-UserConfigurationInstallation {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppDataPath, [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)]$Manifest, [string]$UserProfilePath = $env:USERPROFILE,
        [guid]$InstallationId = [guid]::Empty)

    if ($Manifest.Scope -cne 'user') { throw 'Discovery requires a user manifest.' }
    $profileRoot = [IO.Path]::GetFullPath($UserProfilePath)
    $catalog = @(Get-UserConfigurationReceiptCatalog -LocalAppDataPath $LocalAppDataPath -UserProfilePath $profileRoot)
    $receipt = Select-ConfigurationReceiptCandidate -Catalog $catalog -Manifest $Manifest -LegacyVersion 1 `
        -Origin (Get-ConfigurationRootOrigin $ConfigurationRoot) -InstallationId $InstallationId
    if ($null -eq $receipt) { return }
    if ($receipt.SchemaVersion -eq 2) {
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $profileRoot
        return $receipt
    }
    if ($receipt.Files.Count -eq 0 -and $receipt.Configuration -ine $Manifest.Name) {
        throw 'Receipt conflict: an alias alone cannot establish ownership of an empty legacy receipt.'
    }
    # V1 has no source provenance. Require a matching package mapping and payload,
    # in addition to the recorded filesystem identity and owned content.
    Assert-UserConfigurationReceiptState -Receipt $receipt -UserProfilePath $profileRoot -ForDiscovery
    foreach ($file in $receipt.Files) {
        $mapping = @($Manifest.Files | Where-Object {
            $_.ProviderPackage -ieq $Manifest.Name -and $_.ProviderScope -ceq 'user' -and
            $_.InstallMode -ceq 'Copy' -and (Join-Path $profileRoot $_.Destination) -ieq $file.destination
        })
        if ($mapping.Count -ne 1) { throw "Receipt conflict: no unique source mapping for '$($file.destination)'." }
        $source = [IO.File]::ReadAllBytes($mapping[0].SourcePath)
        if ($file.managedSection) {
            $section = Get-ReceiptManagedSection ([IO.File]::ReadAllBytes($file.destination)) $file.beginMarker $file.endMarker
            $payload = $section.BlockText.Substring($file.beginMarker.Length,
                $section.BlockText.Length - $file.beginMarker.Length - $file.endMarker.Length).TrimEnd("`r", "`n")
            $payload = $payload -replace '^(?:\r\n|\n|\r)', ''
            $sourceText = [Text.UTF8Encoding]::new($false, $true).GetString($source).TrimEnd("`r", "`n")
            $matchesSource = ($payload -replace '\r\n|\r', "`n") -ceq ($sourceText -replace '\r\n|\r', "`n")
        }
        else {
            $matchesSource = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($source)).ToLowerInvariant() -ceq $file.state
        }
        if (-not $matchesSource) { throw "Receipt conflict: legacy source provenance cannot be confirmed for '$($file.destination)'." }
    }
    return $receipt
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
        [string]$UserProfilePath = $env:USERPROFILE, [switch]$ForDiscovery)

    if ($Receipt.SchemaVersion -ne 1) { throw "Receipt execution is not supported for user receipt v2: $($Receipt.Path)" }
    $currentUserRoot = [IO.Path]::GetFullPath($UserProfilePath)
    if (-not $ForDiscovery) {
        $local = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $Receipt.Path))
        Assert-LegacyUserReceiptAvailable -StableReceipts @(Get-UserConfigurationReceiptCatalog -LocalAppDataPath $local `
            -UserProfilePath $currentUserRoot -StableOnly) -Configuration $Receipt.Configuration `
            -Destinations @($Receipt.Files | ForEach-Object destination) -ProfileRoot $currentUserRoot `
            -InstallationId $Receipt.InstallationId
    }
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
        if ($ForDiscovery) { Assert-SafeDestinationParent -RepositoryRoot $currentUserRoot -Path $file.destination }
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
            $section = Get-ReceiptManagedSection $bytes $file.beginMarker $file.endMarker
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
            if ($ForDiscovery -and (
                $projectReceiptPath -ine (Get-ConfigurationReceiptPath $projectRoot $configuration) -or
                [IO.Path]::GetFileNameWithoutExtension($projectReceiptPath) -cne $parts[3])) {
                throw "User receipt conflict: unexpected legacy project holder address '$projectReceiptPath'."
            }
            $projectReceipt = Read-ConfigurationReceipt -Path $projectReceiptPath -Configuration $configuration
            if ($null -eq $projectReceipt -or $projectReceipt.InstallationId -cne $parts[2] -or
                (-not $ForDiscovery -and $projectReceipt.SchemaVersion -ne 4)) {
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
            if ($ForDiscovery -and $userReceiptPath -ine (Join-Path (Split-Path -Parent $Receipt.Path) (
                Get-ReceiptFileName -Configuration $configuration))) {
                throw "User receipt conflict: unexpected legacy user holder address '$userReceiptPath'."
            }
            $userReceipt = Read-UserConfigurationReceipt -Path $userReceiptPath -Configuration $configuration
            if ($null -eq $userReceipt -or $userReceipt.InstallationId -cne $parts[1] -or $userReceipt.SchemaVersion -ne 1) {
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
    $parsed = Get-ReceiptManagedSection $Original $BeginMarker $EndMarker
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

function Get-UserConfigurationInstallPlan {
    [CmdletBinding()]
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
    if ($userPackages.Count -eq 0) { return }
    $stableReceipts = @(Get-UserConfigurationReceiptCatalog -LocalAppDataPath $local -UserProfilePath $root -StableOnly)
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
        Assert-LegacyUserReceiptAvailable -StableReceipts $stableReceipts -Configuration $package.Name -ProfileRoot $root `
            -Destinations @($files | ForEach-Object { [IO.Path]::GetFullPath((Join-Path $root $_.Destination)) })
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
            $action = if (-not $existing) { 'CreateCopy' }
                elseif ($null -eq $oldEntry -or -not (Test-BytesEqual $oldBytes $newBytes)) { 'ReplaceCopy' }
                else { 'Unchanged' }
            $entries.Add([pscustomobject]@{
                Path = $destination; Bytes = $newBytes; Entry = $entry
                DestinationPath = $destination; SourcePath = $file.SourcePath
                Action = $action; InstallMode = $(if ($package.ManagedSection) { 'Merge' } else { 'Copy' })
                ReceiptOwned = $true; SharedClaims = @()
            })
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
    @{
        Root = $root; Local = $local; RootOrigin = $rootOrigin; Snapshots = $snapshots
        Operations = $operations; Entries = @($operations | ForEach-Object Entries)
    }
}

function Invoke-UserConfigurationInstall {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)]$Manifest,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [string]$UserProfilePath = $env:USERPROFILE,
        [string]$LocalAppDataPath = $env:LOCALAPPDATA,
        [switch]$ExplicitInstall,
        [string[]]$DependentInstallations = @(),
        $PreparedPlan
    )

    $plan = $PreparedPlan
    Assert-ConfigurationExecutionSupported $Manifest.ResolvedPackages
    if (-not $plan) {
        $plan = Get-UserConfigurationInstallPlan -Manifest $Manifest -ConfigurationRoot $ConfigurationRoot `
            -UserProfilePath $UserProfilePath -LocalAppDataPath $LocalAppDataPath `
            -ExplicitInstall:$ExplicitInstall -DependentInstallations $DependentInstallations
    }
    if (-not $plan) { return }
    if (-not $PSCmdlet.ShouldProcess($Manifest.Name, 'Install user-scoped configuration')) { return }
    $root = $plan.Root
    $local = $plan.Local
    $rootOrigin = $plan.RootOrigin
    $snapshots = $plan.Snapshots
    $operations = $plan.Operations
    $written = [Collections.Generic.List[string]]::new()
    try {
        foreach ($path in $snapshots.Keys) { Assert-UserScopeSnapshot $path $snapshots[$path] }
        foreach ($operation in $operations) {
            Write-Verbose "User receipt for '$($operation.Name)': $($operation.ReceiptPath); dependency holders: $($operation.Dependents.Count)."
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

    Assert-LegacyDependencyExecution -LocalAppDataPath $LocalAppDataPath -DependentInstallation $DependentInstallation `
        -UserProfilePath $UserProfilePath
    $directory = Join-Path $LocalAppDataPath 'DeveloperEnvironment\Receipts'
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return }
    foreach ($path in Get-ChildItem -LiteralPath $directory -Filter '*.json' -File) {
        $receipt = Read-UserConfigurationReceipt $path.FullName
        if ($receipt.SchemaVersion -ne 1 -or -not @($receipt.Dependents | Where-Object Key -eq $DependentInstallation).Count) {
            continue
        }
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

    Assert-LegacyDependencyExecution -LocalAppDataPath $LocalAppDataPath -DependentInstallation $DependentInstallation
    $directory = Join-Path $LocalAppDataPath 'DeveloperEnvironment\Receipts'
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return $false }
    foreach ($path in Get-ChildItem -LiteralPath $directory -Filter '*.json' -File) {
        $receipt = Read-UserConfigurationReceipt $path.FullName
        if ($null -ne $receipt -and $receipt.SchemaVersion -eq 1 -and
            @($receipt.Dependents | Where-Object Key -eq $DependentInstallation).Count) {
            return $true
        }
    }
    return $false
}

function Assert-LegacyDependencyExecution {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalAppDataPath, [Parameter(Mandatory)][string[]]$DependentInstallation,
        [string]$UserProfilePath = $env:USERPROFILE)

    $stable = @(Get-UserConfigurationReceiptCatalog -LocalAppDataPath $LocalAppDataPath -UserProfilePath $UserProfilePath -StableOnly)
    if ($stable.Count -eq 0) { return }
    $profileRoot = Get-ConfigurationRootOrigin $UserProfilePath
    $directory = Split-Path -Parent $stable[0].Path
    $legacy = @(Get-ChildItem -LiteralPath $directory -Filter '*.json' -File | Where-Object Name -cnotlike 'id-*' |
        ForEach-Object { Read-UserConfigurationReceipt $_.FullName } | Where-Object SchemaVersion -eq 1)
    $pending = [Collections.Generic.Queue[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($key in $DependentInstallation) { $pending.Enqueue($key) }
    while ($pending.Count -gt 0) {
        $key = $pending.Dequeue()
        if (-not $seen.Add($key)) { continue }
        $parts = $key.Split('|')
        $scope = $parts[0]
        if ($scope -ceq 'project' -and $parts.Count -eq 7) {
            $root = $parts[1]
            $id = $parts[2]
        }
        elseif ($scope -ceq 'user' -and $parts.Count -eq 4) {
            $root = $profileRoot.identity
            $id = $parts[1]
        }
        else { throw 'Malformed legacy dependency holder identity.' }
        foreach ($receipt in $stable) {
            if (@(($receipt.Dependents + $receipt.Dependencies) | Where-Object {
                $_.Scope -ceq $scope -and $_.DestinationRootIdentity -ceq $root -and $_.InstallationId -ieq $id
            }).Count) {
                throw "Dependency execution is not supported for user receipt v2: $($receipt.Path)"
            }
        }
        foreach ($receipt in $legacy) {
            if (-not @($receipt.Dependents | Where-Object Key -eq $key).Count) { continue }
            Assert-LegacyUserReceiptAvailable -StableReceipts $stable -Configuration $receipt.Configuration `
                -Destinations @($receipt.Files | ForEach-Object destination) -ProfileRoot $profileRoot.path `
                -InstallationId $receipt.InstallationId
            # A bulk uninstall can release every holder even if none is the
            # last holder when considered individually.
            if (-not $receipt.ExplicitInstall -and
                -not @($receipt.Dependents | Where-Object { -not $seen.Contains($_.Key) }).Count) {
                $pending.Enqueue((Get-UserPackageDependencyOwnerKey ([pscustomobject]@{
                    Id = $receipt.InstallationId; Name = $receipt.Configuration; ReceiptPath = $receipt.Path
                })))
            }
        }
    }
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
    $localAppData = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $Receipt.Path))
    Assert-LegacyDependencyExecution -LocalAppDataPath $localAppData -UserProfilePath $UserProfilePath `
        -DependentInstallation (Get-UserPackageDependencyOwnerKey ([pscustomobject]@{
            Id = $Receipt.InstallationId; Name = $Receipt.Configuration; ReceiptPath = $Receipt.Path
        }))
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
                $section = Get-ReceiptManagedSection $bytes $file.beginMarker $file.endMarker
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
    Assert-LegacyUserReceiptAvailable -StableReceipts @(Get-UserConfigurationReceiptCatalog -LocalAppDataPath $LocalAppDataPath `
        -UserProfilePath $UserProfilePath -StableOnly) -Configuration $Configuration -ProfileRoot $UserProfilePath
    if ($null -eq $receipt) { throw "No user-scoped receipt found for '$Configuration'." }
    Remove-UserConfigurationInstallation -Receipt $receipt -ClearExplicit -UserProfilePath $UserProfilePath
}

Export-ModuleMember -Function Get-UserConfigurationReceiptPath, Read-UserConfigurationReceipt,
    Assert-UserConfigurationReceiptState, Invoke-UserConfigurationInstall, Get-UserConfigurationInstallPlan,
    Remove-UserConfigurationDependency, Remove-UserConfigurationInstallation,
    Get-ProjectDependencyOwnerKey, Test-UserConfigurationDependencyRegistration, Uninstall-UserConfiguration,
    Get-UserConfigurationReceiptCatalog, Find-UserConfigurationInstallation, Assert-LegacyDependencyExecution
