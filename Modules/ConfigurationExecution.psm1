#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationPlan.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')

function Invoke-TransactionCheckpoint {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Intentionally empty test seam; mocks use Phase and Path to inject failures at transaction boundaries.')]
    param([string]$Phase, [string]$Path)
    # Tests replace this hook to inject failures at transaction boundaries.
}

function Read-TransactionStream {
    param([IO.Stream]$Stream)

    $Stream.Position = 0
    $buffer = [IO.MemoryStream]::new()
    try {
        $Stream.CopyTo($buffer)
        return ,$buffer.ToArray()
    }
    finally { $buffer.Dispose() }
}

function Assert-TransactionFile {
    param([string]$Path, [byte[]]$Expected)

    $item = Get-ExistingItem $Path
    if ($null -eq $item -or $item.PSIsContainer -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a regular file: $Path"
    }
    if (-not (Test-BytesEqual ([IO.File]::ReadAllBytes($Path)) $Expected)) {
        throw "File changed unexpectedly: $Path"
    }
}

function Assert-TransactionLink {
    param([string]$Path, [string]$Target)

    $item = Get-ExistingItem $Path
    if ($null -eq $item -or $item.LinkType -ne 'SymbolicLink') {
        throw "Expected a symbolic link: $Path"
    }
    $actual = [string]$item.Target
    if (-not [IO.Path]::IsPathRooted($actual)) {
        $actual = Join-Path (Split-Path -Parent $Path) $actual
    }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    if (-not [string]::Equals([IO.Path]::GetFullPath($actual), $Target, $comparison) -or
        -not (Test-Path -LiteralPath $Target -PathType Leaf)) {
        throw "Symbolic link has an unexpected or unavailable target: $Path"
    }
}

function Assert-TransactionIgnored {
    param($Plan)

    foreach ($entry in $Plan.Entries) {
        if ($entry.ExcludeFromGit) {
            $relative = $entry.RelativePath.Replace([IO.Path]::DirectorySeparatorChar, '/')
            & git -C $Plan.ProjectRoot check-ignore --quiet -- $relative
            if ($LASTEXITCODE -ne 0) { throw "Git does not ignore the destination: $relative" }
        }
    }
}

function Get-TransactionDirectoryEntry {
    param([string]$Path)

    return @(
        Get-ChildItem -LiteralPath $Path -Force |
            Sort-Object Name |
            ForEach-Object { "$($_.Name)`0$([int]$_.Attributes)" }
    ) -join "`n"
}

function Assert-CommittedBackupIdentity {
    param($Cleanup)

    if ($IsWindows) {
        if ([string]::IsNullOrEmpty($Cleanup.BackupIdentity) -or
            [string]::IsNullOrEmpty($Cleanup.InstalledIdentity)) {
            throw 'Backup cleanup requires recorded filesystem identities.'
        }
        if ((Get-ReceiptObjectIdentity $Cleanup.BackupPath) -cne $Cleanup.BackupIdentity -or
            (Get-ReceiptObjectIdentity $Cleanup.DestinationPath) -cne $Cleanup.InstalledIdentity) {
            throw 'Backup or installed object identity changed; refusing cleanup.'
        }
    }
}

function Undo-TransactionRecord {
    param($Record, [string]$ProjectRoot)

    if ($null -ne $Record.PSObject.Properties['Root']) { $ProjectRoot = $Record.Root }
    Invoke-TransactionCheckpoint -Phase 'BeforeRollback' -Path $Record.Path
    switch ($Record.Kind) {
        'DirectoryMetadata' {
            if (Test-PathIsWithinDirectory -ParentPath $ProjectRoot -ChildPath $Record.Path) {
                Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            }
            $item = Get-ExistingItem $Record.Path
            if ($null -eq $item -or -not $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                (Get-TransactionDirectoryEntry $Record.Path) -cne $Record.Entries) {
                throw "Directory changed; refusing to restore metadata: $($Record.Path)"
            }
            if ($item.LastWriteTimeUtc -ne $Record.LastWriteTimeUtc) {
                [IO.Directory]::SetLastWriteTimeUtc($Record.Path, $Record.LastWriteTimeUtc)
                if ([IO.Directory]::GetLastWriteTimeUtc($Record.Path) -ne $Record.LastWriteTimeUtc) {
                    throw "Directory timestamp restoration failed: $($Record.Path)"
                }
            }
        }
        'Directory' {
            if (Test-PathIsWithinDirectory -ParentPath $ProjectRoot -ChildPath $Record.Path) {
                Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            }
            $item = Get-ExistingItem $Record.Path
            if ($null -eq $item -and -not $Record.Completed) { return }
            if ($null -eq $item -or -not $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Created directory changed: $($Record.Path)"
            }
            if ($null -ne $Record.PSObject.Properties['RequireIdentity'] -and
                $Record.RequireIdentity -and [string]::IsNullOrEmpty($Record.Identity)) {
                throw "Created directory identity unavailable; inspect before cleanup: $($Record.Path)"
            }
            if ($null -ne $Record.PSObject.Properties['Identity'] -and $null -ne $Record.Identity -and
                (Get-ReceiptObjectIdentity $Record.Path) -cne $Record.Identity) {
                throw "Created directory identity changed: $($Record.Path)"
            }
            [IO.Directory]::Delete($Record.Path, $false)
        }
        'CreatedFile' {
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            if ($null -ne $Record.Stream) {
                try { $expected = Read-TransactionStream $Record.Stream }
                finally { $Record.Stream.Dispose(); $Record.Stream = $null }
            }
            else { $expected = $Record.Expected }
            Assert-TransactionFile -Path $Record.Path -Expected $expected
            if ($null -ne $Record.PSObject.Properties['Identity'] -and $null -ne $Record.Identity -and
                (Get-ReceiptObjectIdentity $Record.Path) -cne $Record.Identity) {
                throw "Created file identity changed: $($Record.Path)"
            }
            [IO.File]::Delete($Record.Path)
        }
        'CreatedLink' {
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            $item = Get-ExistingItem $Record.Path
            if ($null -eq $item -and -not $Record.Completed) { return }
            if ($null -eq $item -or $item.LinkType -ne 'SymbolicLink' -or
                [string]$item.Target -cne $Record.Target) {
                throw "Created symbolic link changed: $($Record.Path)"
            }
            if ($null -ne $Record.PSObject.Properties['Identity'] -and $null -ne $Record.Identity -and
                (Get-ReceiptObjectIdentity $Record.Path) -cne $Record.Identity) {
                throw "Created symbolic link identity changed: $($Record.Path)"
            }
            Remove-Item -LiteralPath $Record.Path -Force -Confirm:$false -WhatIf:$false
        }
        'Backup' {
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            if ($null -ne (Get-ExistingItem $Record.Path)) {
                throw "Destination occupied; refusing to restore backup: $($Record.Path)"
            }
            Assert-TransactionFile -Path $Record.BackupPath -Expected $Record.Original
            if ($null -ne $Record.PSObject.Properties['Identity'] -and $null -ne $Record.Identity -and
                (Get-ReceiptObjectIdentity $Record.BackupPath) -cne $Record.Identity) {
                throw "Backup identity changed: $($Record.BackupPath)"
            }
            [IO.File]::Move($Record.BackupPath, $Record.Path)
            Assert-TransactionFile -Path $Record.Path -Expected $Record.Original
        }
        'DependencyRelease' {
            if (-not $Record.Completed) { return }
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.BackupPath
            if ($null -ne (Get-ExistingItem $Record.Path)) {
                throw "Destination occupied; refusing to restore released dependency file: $($Record.Path)"
            }
            Assert-UninstallObject -ProjectRoot $ProjectRoot -Path $Record.BackupPath -Entry $Record.Entry
            [IO.File]::Move($Record.BackupPath, $Record.Path)
            Assert-UninstallObject -ProjectRoot $ProjectRoot -Path $Record.Path -Entry $Record.Entry
        }
        'UninstallMove' {
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.BackupPath
            if ($null -ne (Get-ExistingItem $Record.Path)) {
                throw "Destination occupied; refusing to restore uninstalled object: $($Record.Path)"
            }
            Assert-UninstallObject -ProjectRoot $ProjectRoot -Path $Record.BackupPath `
                -Entry $Record.Entry -Directory:$Record.Directory
            if ($Record.Directory) {
                [IO.Directory]::Move($Record.BackupPath, $Record.Path)
            }
            else {
                [IO.File]::Move($Record.BackupPath, $Record.Path)
            }
            Assert-UninstallObject -ProjectRoot $ProjectRoot -Path $Record.Path `
                -Entry $Record.Entry -Directory:$Record.Directory
        }
        'ReceiptMove' {
            Assert-SafeDestinationParent -RepositoryRoot $Record.Root -Path $Record.Path
            Assert-SafeDestinationParent -RepositoryRoot $Record.Root -Path $Record.BackupPath
            if ($null -ne (Get-ExistingItem $Record.Path)) {
                throw "Receipt path occupied; refusing to restore receipt: $($Record.Path)"
            }
            Assert-TransactionFile -Path $Record.BackupPath -Expected $Record.Original
            if ((Get-ReceiptObjectIdentity $Record.BackupPath) -cne $Record.Identity) {
                throw "Receipt backup identity changed: $($Record.BackupPath)"
            }
            [IO.File]::Move($Record.BackupPath, $Record.Path)
            Assert-TransactionFile -Path $Record.Path -Expected $Record.Original
            if ((Get-ReceiptObjectIdentity $Record.Path) -cne $Record.Identity) {
                throw "Restored receipt identity changed: $($Record.Path)"
            }
        }
        'Exclude' {
            if ($null -ne $Record.PSObject.Properties['Root']) {
                Assert-SafeDestinationParent -RepositoryRoot $Record.Root -Path $Record.Path
            }
            $stream = $Record.Stream
            if (-not $Record.Modified -and $Record.Existed) {
                if ($null -ne $stream) { $stream.Dispose(); $Record.Stream = $null }
                return
            }
            if ($null -eq $stream) {
                Assert-TransactionFile -Path $Record.Path -Expected $Record.Expected
                $stream = [IO.File]::Open($Record.Path, [IO.FileMode]::Open,
                    [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                if (-not (Test-BytesEqual (Read-TransactionStream $stream) $Record.Expected)) {
                    $stream.Dispose()
                    throw "Git exclude changed during rollback: $($Record.Path)"
                }
            }
            try {
                if ($Record.Existed) {
                    $stream.Position = 0
                    $stream.SetLength(0)
                    $stream.Write($Record.Original, 0, $Record.Original.Length)
                    $stream.Flush()
                    if (-not (Test-BytesEqual (Read-TransactionStream $stream) $Record.Original)) {
                        throw "Git exclude restoration verification failed: $($Record.Path)"
                    }
                }
                else {
                    $expected = Read-TransactionStream $stream
                }
            }
            finally { $stream.Dispose(); $Record.Stream = $null }
            if ($Record.Existed) {
                Assert-TransactionFile -Path $Record.Path -Expected $Record.Original
                [IO.File]::SetLastWriteTimeUtc($Record.Path, $Record.LastWriteTimeUtc)
            }
            else {
                Assert-TransactionFile -Path $Record.Path -Expected $expected
                [IO.File]::Delete($Record.Path)
            }
        }
        default { throw "Unknown rollback record: $($Record.Kind)" }
    }
}

function Get-TransactionReceiptContent {
    param($Plan)

    $files = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $directories = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $Plan.Receipt) {
        foreach ($entry in $Plan.Receipt.Files) {
            $files[$entry.Destination] = [ordered]@{
                destination = $entry.Destination; type = $entry.Type
                state = $entry.State; identity = $entry.Identity
                provenance = @($entry.Provenance | Where-Object {
                    $null -ne $_.ProviderPackage
                } | ForEach-Object {
                    [ordered]@{
                        provider = $_.ProviderPackage
                        source = $_.SourceRelativePath
                        dependencyChains = @($_.DependencyChains)
                    }
                })
            }
        }
        foreach ($directory in $Plan.Receipt.Directories) {
            $directories[$directory.Destination] = [ordered]@{
                destination = $directory.Destination; identity = $directory.Identity
            }
        }
    }
    foreach ($entry in $Plan.Entries) {
        if ($entry.Action -eq 'Unchanged' -and -not $entry.ReceiptOwned -and
            @($entry.SharedClaims).Count -eq 0) { continue }
        if ($entry.Action -eq 'AdoptCopy') {
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path $entry.DestinationPath
            Assert-TransactionFile -Path $entry.DestinationPath -Expected $entry.SourceBytes
            if ((Get-ReceiptObjectIdentity -Path $entry.DestinationPath) -cne $entry.AdoptionIdentity) {
                throw "Adoption conflict: object identity has changed: $($entry.DestinationPath)"
            }
            $files[$entry.RelativePath] = [ordered]@{
                destination = $entry.RelativePath; type = 'Copy'
                state = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                    $entry.SourceBytes)).ToLowerInvariant()
                identity = $entry.AdoptionIdentity
                provenance = @($entry.Provenance | ForEach-Object {
                    [ordered]@{
                        provider = $_.ProviderPackage
                        source = $_.SourceRelativePath
                        dependencyChains = @($_.DependencyChains)
                    }
                })
            }
            continue
        }
        $state = if ($entry.InstallMode -eq 'Copy') {
            [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
                [IO.File]::ReadAllBytes($entry.DestinationPath))).ToLowerInvariant()
        } else { [string](Get-ExistingItem $entry.DestinationPath).Target }
        $files[$entry.RelativePath] = [ordered]@{
            destination = $entry.RelativePath; type = $entry.InstallMode
            state = $state; identity = Get-ReceiptObjectIdentity -Path $entry.DestinationPath
            provenance = @($entry.Provenance | ForEach-Object {
                [ordered]@{
                    provider = $_.ProviderPackage
                    source = $_.SourceRelativePath
                    dependencyChains = @($_.DependencyChains)
                }
            })
        }
    }
    foreach ($release in $Plan.DependencyReleases) {
        $null = $files.Remove($release.Entry.Destination)
    }
    foreach ($directory in $Plan.Directories) {
        $relative = [IO.Path]::GetRelativePath($Plan.ProjectRoot, $directory)
        $directories[$relative] = [ordered]@{
            destination = $relative; identity = Get-ReceiptObjectIdentity -Path $directory
        }
    }
    $id = if ($null -ne $Plan.Receipt) { $Plan.Receipt.InstallationId } else { [guid]::NewGuid().ToString('D') }
    $data = [ordered]@{
        schemaVersion = 4
        configuration = $Plan.Configuration
        installationId = $id
        configurationRoot = Get-ConfigurationRootOrigin -ConfigurationRoot $Plan.ConfigurationRoot
        updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        files = @($files.Values | Sort-Object { $_.destination })
        directories = @($directories.Values | Sort-Object { $_.destination })
        excludePatterns = @($Plan.ManagedExcludePatterns)
    }
    return ,[Text.UTF8Encoding]::new($false, $true).GetBytes(($data | ConvertTo-Json -Depth 10))
}

function Get-SharedTransactionReceiptContent {
    param($Update)

    $receipt = $Update.Receipt
    $files = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $receipt.Files) {
        $files[$entry.Destination] = [ordered]@{
            destination = $entry.Destination
            type = $entry.Type
            state = $entry.State
            identity = $entry.Identity
            provenance = @($entry.Provenance | Where-Object {
                $null -ne $_.ProviderPackage
            } | ForEach-Object {
                [ordered]@{
                    provider = $_.ProviderPackage
                    source = $_.SourceRelativePath
                    dependencyChains = @($_.DependencyChains)
                }
            })
        }
    }
    foreach ($entry in $Update.Entries) {
        $copy = $files[$entry.RelativePath]
        $copy.state = [Convert]::ToHexString(
            [Security.Cryptography.SHA256]::HashData($entry.SourceBytes)
        ).ToLowerInvariant()
        $copy.identity = Get-ReceiptObjectIdentity -Path $entry.DestinationPath
    }
    $directories = @($receipt.Directories | ForEach-Object {
        [ordered]@{ destination = $_.Destination; identity = $_.Identity }
    })
    $data = [ordered]@{
        schemaVersion = 4
        configuration = $receipt.Configuration
        installationId = $receipt.InstallationId
        updatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        files = @($files.Values | Sort-Object { $_.destination })
        directories = @($directories | Sort-Object { $_.destination })
        excludePatterns = @($receipt.ExcludePatterns)
    }
    Add-ConfigurationRootOrigin -Data $data -Receipt $receipt
    return ,[Text.UTF8Encoding]::new($false, $true).GetBytes(($data | ConvertTo-Json -Depth 10))
}

function Invoke-TransactionReceiptWrite {
    param(
        $Plan,
        [Parameter(Mandatory)][string]$Path,
        $Receipt,
        [Parameter(Mandatory)][byte[]]$ReceiptBytes,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Journal
    )

    $stage = Join-Path (Split-Path -Parent $Path) (
        '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.stage'
    )
    Invoke-TransactionCheckpoint -Phase 'BeforeReceiptStage' -Path $stage
    Assert-SafeDestinationParent -RepositoryRoot $Plan.ReceiptRoot -Path $stage
    $stream = [IO.File]::Open($stage, [IO.FileMode]::CreateNew,
        [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $record = [pscustomobject]@{
        Kind = 'CreatedFile'; Path = $stage; Root = $Plan.ReceiptRoot
        Stream = $stream; Expected = $ReceiptBytes; Identity = $null
    }
    $Journal.Add($record)
    $stream.Write($ReceiptBytes, 0, $ReceiptBytes.Length)
    $stream.Flush()
    Invoke-TransactionCheckpoint -Phase 'DuringReceiptStage' -Path $stage
    if (-not (Test-BytesEqual (Read-TransactionStream $stream) $ReceiptBytes)) {
        throw "Receipt staging verification failed: $stage"
    }
    $stream.Dispose()
    $record.Stream = $null
    if ($IsWindows) { $record.Identity = Get-ReceiptObjectIdentity $stage }
    Invoke-TransactionCheckpoint -Phase 'BeforeReceiptReplace' -Path $Path
    Assert-SafeDestinationParent -RepositoryRoot $Plan.ReceiptRoot -Path $Path
    if ($null -ne $Receipt) {
        Assert-TransactionFile -Path $Path -Expected $Receipt.OriginalBytes
        if ((Get-ReceiptObjectIdentity -Path $Path) -cne $Receipt.ObjectIdentity) {
            throw "Receipt identity changed: $Path"
        }
        $backup = Join-Path (Split-Path -Parent $Path) (
            '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.backup'
        )
        [IO.File]::Move($Path, $backup)
        $backupRecord = [pscustomobject]@{
            Kind = 'Backup'; Path = $Path; Root = $Plan.ReceiptRoot
            BackupPath = $backup; Original = $Receipt.OriginalBytes; Receipt = $true
            InstalledBytes = $ReceiptBytes; Identity = $null
        }
        $Journal.Add($backupRecord)
        if ($IsWindows) { $backupRecord.Identity = Get-ReceiptObjectIdentity $backup }
    }
    elseif ($null -ne (Get-ExistingItem $Path)) {
        throw "Receipt appeared after planning: $Path"
    }
    $null = $Journal.Remove($record)
    $Journal.Add($record)
    [IO.File]::Move($stage, $Path)
    $record.Path = $Path
    if ($IsWindows) { $record.Identity = Get-ReceiptObjectIdentity $Path }
    Assert-TransactionFile -Path $Path -Expected $ReceiptBytes
    $writtenReceipt = Read-ConfigurationReceipt -Path $Path -Configuration $(if ($null -ne $Receipt) {
        $Receipt.Configuration
    } else { $Plan.Configuration })
    if ($writtenReceipt.SchemaVersion -ne 4) {
        throw "Receipt verification failed: expected schema version 4 at '$Path'."
    }
    Assert-ConfigurationReceiptState -Receipt $writtenReceipt -ProjectRoot $Plan.ProjectRoot
    Invoke-TransactionCheckpoint -Phase 'AfterReceiptReplace' -Path $Path
}

function Get-TransactionBackupAssociation {
    param([Parameter(Mandatory)][Collections.Generic.List[object]]$Journal)

    $associations = [Collections.Generic.List[object]]::new()
    $comparison = if ($IsWindows) {
        [StringComparison]::OrdinalIgnoreCase
    } else {
        [StringComparison]::Ordinal
    }
    foreach ($backup in @($Journal | Where-Object Kind -eq 'Backup')) {
        $associatedEntries = @($Journal | Where-Object {
            $_.Kind -in @('CreatedFile', 'CreatedLink') -and
            [string]::Equals($_.Path, $backup.Path, $comparison)
        })
        if ($associatedEntries.Count -ne 1) {
            throw "Transaction journal integrity failure: backup '$($backup.BackupPath)' must have exactly one corresponding installed object at '$($backup.Path)'; found $($associatedEntries.Count)."
        }
        if ($IsWindows -and [string]::IsNullOrWhiteSpace($backup.Identity)) {
            throw "Transaction journal integrity failure: backup object identity is missing for '$($backup.BackupPath)'."
        }
        if ($IsWindows -and [string]::IsNullOrWhiteSpace($associatedEntries[0].Identity)) {
            throw "Transaction journal integrity failure: installed object identity is missing for '$($backup.Path)'."
        }
        $associations.Add([pscustomobject]@{
            Backup = $backup
            Installed = $associatedEntries[0]
        })
    }
    return $associations.ToArray()
}

function Assert-ConfigurationPlanContract {
    param($Plan)

    $required = @('Entries', 'DependencyReleases', 'ReceiptCatalog', 'Receipt', 'ReceiptPath', 'ReceiptRoot',
        'ReceiptDirectories', 'ExclusionOutcomes')
    foreach ($name in $required) {
        if ($null -eq $Plan.PSObject.Properties[$name]) {
            throw "Incompatible configuration plan: missing '$name'. Restart PowerShell to load matching installer modules."
        }
    }
    foreach ($entry in $Plan.Entries) {
        if ($null -eq $entry.PSObject.Properties['ReceiptOwned'] -or $entry.ReceiptOwned -isnot [bool]) {
            throw "Incompatible configuration plan: entry must contain a Boolean 'ReceiptOwned'. Restart PowerShell to load matching installer modules."
        }
        if ($null -eq $entry.PSObject.Properties['AdoptionIdentity']) {
            throw "Incompatible configuration plan: entry must contain 'AdoptionIdentity'. Restart PowerShell to load matching installer modules."
        }
    }
}

function Write-ConfigurationSummary {
    param($Plan, [bool]$Planned)

    $installed = @($Plan.Entries | Where-Object Action -in @('CreateCopy', 'CreateSymbolicLink')).Count
    $updated = @($Plan.Entries | Where-Object Action -in @('ReplaceCopy', 'ReplaceWithSymbolicLink')).Count
    $adopted = @($Plan.Entries | Where-Object Action -eq 'AdoptCopy').Count
    $unchanged = @($Plan.Entries | Where-Object Action -eq 'Unchanged').Count
    $unmanaged = @($Plan.Entries | Where-Object {
        $_.Action -eq 'Unchanged' -and -not $_.ReceiptOwned -and @($_.SharedClaims).Count -eq 0
    }).Count
    $managed = $Plan.Entries.Count - $unmanaged
    $lines = @(
        $(if ($Planned) { 'Summary (planned; not executed):' } else { 'Summary:' })
        "  Installed: $installed"
        "  Updated:   $updated"
        "  Adopted:   $adopted"
        "  Unchanged: $unchanged"
        "  Managed:   $managed"
        "  Unmanaged: $unmanaged"
    )
    if (@($Plan.Entries | Where-Object {
        $_.Action -eq 'Unchanged' -and -not $_.ReceiptOwned -and
        @($_.SharedClaims).Count -eq 0 -and $_.InstallMode -eq 'Copy'
    }).Count -gt 0) {
        $lines += 'Use -Force to adopt identical existing files.'
    }
    Write-Information -MessageData ($lines -join [Environment]::NewLine)
}

function Invoke-ConfigurationPlan {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param([Parameter(Mandatory)]$Plan)

    $ErrorActionPreference = 'Stop'
    if (-not $PSBoundParameters.ContainsKey('InformationAction')) {
        $InformationPreference = 'Continue'
    }
    Assert-ConfigurationPlanContract $Plan
    $current = New-ConfigurationPlan -ProjectPath $Plan.ProjectRoot -ConfigurationRoot $Plan.ConfigurationRoot `
        -Configuration $Plan.Configuration -Force:$Plan.Force
    Assert-ConfigurationPlanContract $current
    if (($Plan | ConvertTo-Json -Depth 20 -Compress) -cne
        ($current | ConvertTo-Json -Depth 20 -Compress)) {
        throw 'Configuration plan is stale or has been modified; create a new plan.'
    }
    $Plan = $current

    Write-Information -MessageData "Configuration: $($Plan.Configuration)"
    foreach ($directory in $Plan.Directories) {
        Write-Information -MessageData "Create directory: $directory"
    }
    foreach ($directory in $Plan.ExcludeDirectories) {
        Write-Information -MessageData "Create Git directory: $directory"
    }
    foreach ($entry in $Plan.Entries) {
        $status = switch ($entry.Action) {
            { $_ -in @('CreateCopy', 'CreateSymbolicLink') } { 'Install' }
            { $_ -in @('ReplaceCopy', 'ReplaceWithSymbolicLink') } { 'Update' }
            'AdoptCopy' { 'Adopt' }
            'Unchanged' { 'Unchanged' }
            default { throw "Unknown configuration action: $($entry.Action)" }
        }
        $mode = $entry.InstallMode
        if ($entry.Action -eq 'Unchanged' -and -not $entry.ReceiptOwned -and
            @($entry.SharedClaims).Count -eq 0) { $mode += ', unmanaged' }
        elseif ($entry.Action -eq 'Unchanged' -and @($entry.SharedClaims).Count -gt 0) { $mode += ', shared' }
        Write-Information -MessageData "${status} [${mode}]: $($entry.SourcePath) -> $($entry.DestinationPath)"
    }
    foreach ($release in $Plan.DependencyReleases) {
        if ($release.RemoveDestination) {
            Write-Information -MessageData "Release dependency claim and remove final file: $($release.Entry.Destination)"
        }
        else {
            $owners = @($release.RemainingClaims.Configuration | Sort-Object -Unique) -join ', '
            Write-Information -MessageData "Release dependency claim; preserve file required by: $owners ($($release.Entry.Destination))"
        }
    }
    foreach ($exclusion in $Plan.ExclusionOutcomes) {
        $message = switch ($exclusion.Outcome) {
            'Add' { "Add Git exclusion: $($exclusion.Pattern) -> $($Plan.ExcludePath)" }
            'Existing' { "Git exclusion already exists: $($exclusion.Pattern) -> $($Plan.ExcludePath)" }
            'Covered' { "Git exclusion already covered: $($exclusion.Pattern)" }
        }
        Write-Information -MessageData $message
    }
    $originChanged = $false
    if ($null -ne $Plan.Receipt) {
        $origin = Get-ConfigurationRootOrigin -ConfigurationRoot $Plan.ConfigurationRoot
        $originChanged = $Plan.Receipt.ConfigurationRoot.Identity -cne $origin.identity -or
            $Plan.Receipt.ConfigurationRoot.Path -cne $origin.path
        if ($originChanged) {
            Write-Information -MessageData "Record configuration root in receipt: $($origin.path)"
        }
    }
    $hasChanges = @($Plan.Entries | Where-Object Action -ne 'Unchanged').Count -gt 0 -or
        $Plan.DependencyReleases.Count -gt 0 -or $Plan.ExcludeChanged -or
        $null -eq $Plan.Receipt -or $originChanged
    if (-not $hasChanges) {
        Assert-TransactionIgnored $Plan
        Write-ConfigurationSummary -Plan $Plan -Planned ([bool]$WhatIfPreference)
        return
    }
    if (-not $PSCmdlet.ShouldProcess($Plan.ProjectRoot, "Install configuration $($Plan.Configuration)")) {
        Write-ConfigurationSummary -Plan $Plan -Planned $true
        return
    }

    $journal = [Collections.Generic.List[object]]::new()
    try {
        Invoke-TransactionCheckpoint -Phase 'BeforeStart' -Path $Plan.ProjectRoot
        $excludeRecord = $null
        if ($Plan.ExcludeChanged -and $Plan.ExcludeExisted) {
            Assert-TransactionFile -Path $Plan.ExcludePath -Expected $Plan.ExcludeOriginalBytes
            $lastWrite = [IO.File]::GetLastWriteTimeUtc($Plan.ExcludePath)
            $stream = [IO.File]::Open($Plan.ExcludePath, [IO.FileMode]::Open,
                [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $excludeRecord = [pscustomobject]@{
                Kind = 'Exclude'; Path = $Plan.ExcludePath; Root = $Plan.ExcludeRoot; Stream = $stream
                Original = $Plan.ExcludeOriginalBytes; Existed = $true
                Expected = $null; LastWriteTimeUtc = $lastWrite; Modified = $false
            }
            $journal.Add($excludeRecord)
            if (-not (Test-BytesEqual (Read-TransactionStream $stream) $Plan.ExcludeOriginalBytes)) {
                throw "Git exclude changed after planning: $($Plan.ExcludePath)"
            }
        }
        $comparer = if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
        $parents = [Collections.Generic.HashSet[string]]::new($comparer)
        foreach ($directory in @($Plan.Directories) + @($Plan.ExcludeDirectories)) {
            $null = $parents.Add((Split-Path -Parent $directory))
        }
        foreach ($entry in $Plan.Entries) {
            if ($entry.Action -notin @('Unchanged', 'AdoptCopy')) {
                $null = $parents.Add((Split-Path -Parent $entry.DestinationPath))
            }
        }
        foreach ($release in $Plan.DependencyReleases | Where-Object RemoveDestination) {
            $null = $parents.Add((Split-Path -Parent $release.DestinationPath))
        }
        if ($Plan.ExcludeChanged) {
            $null = $parents.Add((Split-Path -Parent $Plan.ExcludePath))
        }
        foreach ($parent in @($parents | Sort-Object)) {
            $item = Get-ExistingItem $parent
            if ($null -eq $item) { continue }
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Transaction parent is not a regular directory: $parent"
            }
            $children = Get-TransactionDirectoryEntry $parent
            $item = Get-Item -LiteralPath $parent -Force
            $journal.Add([pscustomobject]@{
                    Kind = 'DirectoryMetadata'; Path = $parent; Entries = $children
                    LastWriteTimeUtc = $item.LastWriteTimeUtc
                })
        }
        foreach ($directory in $Plan.Directories) {
            Invoke-TransactionCheckpoint -Phase 'BeforeDirectory' -Path $directory
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path (Join-Path $directory 'entry')
            if ($null -ne (Get-ExistingItem $directory)) { throw "Directory appeared after planning: $directory" }
            $record = [pscustomobject]@{ Kind = 'Directory'; Path = $directory; Completed = $false; Identity = $null }
            $journal.Add($record)
            New-Item -ItemType Directory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
            $record.Completed = $true
            if ($IsWindows) { $record.Identity = Get-ReceiptObjectIdentity $directory }
            Invoke-TransactionCheckpoint -Phase 'AfterDirectory' -Path $directory
        }

        foreach ($entry in $Plan.Entries) {
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path $entry.DestinationPath
            if ($entry.ReceiptOwned) {
                $ownedEntry = @($Plan.Receipt.Files | Where-Object {
                    [string]::Equals($_.Destination, $entry.RelativePath, [StringComparison]::OrdinalIgnoreCase)
                })[0]
                if ((Get-ReceiptObjectIdentity -Path $entry.DestinationPath) -cne $ownedEntry.Identity) {
                    throw "Receipt conflict: installed object identity has changed: $($entry.DestinationPath)"
                }
            }
            if (-not (Test-BytesEqual ([IO.File]::ReadAllBytes($entry.SourcePath)) $entry.SourceBytes)) {
                throw "Source changed after planning: $($entry.SourcePath)"
            }
            if ($entry.Action -in @('Unchanged', 'AdoptCopy')) {
                if ($entry.InstallMode -eq 'Copy') {
                    Assert-TransactionFile -Path $entry.DestinationPath -Expected $entry.SourceBytes
                    if ($entry.Action -eq 'AdoptCopy' -and
                        (Get-ReceiptObjectIdentity -Path $entry.DestinationPath) -cne $entry.AdoptionIdentity) {
                        throw "Adoption conflict: object identity has changed: $($entry.DestinationPath)"
                    }
                }
                else {
                    Assert-TransactionLink -Path $entry.DestinationPath -Target $entry.SourcePath
                }
                continue
            }
            if ($entry.Action -in @('ReplaceCopy', 'ReplaceWithSymbolicLink')) {
                Assert-TransactionFile -Path $entry.DestinationPath -Expected $entry.OriginalBytes
                $originalStream = [IO.File]::Open($entry.DestinationPath, [IO.FileMode]::Open,
                    [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                try {
                    $item = Get-ExistingItem $entry.DestinationPath
                    if ($null -eq $item -or $item.PSIsContainer -or
                        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                        -not (Test-BytesEqual (Read-TransactionStream $originalStream) $entry.OriginalBytes)) {
                        throw "Destination changed after planning: $($entry.DestinationPath)"
                    }
                }
                finally { $originalStream.Dispose() }
                $backup = Join-Path (Split-Path -Parent $entry.DestinationPath) (
                    '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.backup'
                )
                [IO.File]::Move($entry.DestinationPath, $backup)
                $backupRecord = [pscustomobject]@{
                        Kind = 'Backup'; Path = $entry.DestinationPath
                        BackupPath = $backup; Original = $entry.OriginalBytes; Identity = $null
                    }
                $journal.Add($backupRecord)
                if ($IsWindows) { $backupRecord.Identity = Get-ReceiptObjectIdentity $backup }
                Assert-TransactionFile -Path $backup -Expected $entry.OriginalBytes
                Invoke-TransactionCheckpoint -Phase 'AfterBackup' -Path $entry.DestinationPath
            }
            elseif ($null -ne (Get-ExistingItem $entry.DestinationPath)) {
                throw "Destination appeared after planning: $($entry.DestinationPath)"
            }

            if ($entry.InstallMode -eq 'Copy') {
                Invoke-TransactionCheckpoint -Phase 'BeforeCopy' -Path $entry.DestinationPath
                $stream = [IO.File]::Open($entry.DestinationPath, [IO.FileMode]::CreateNew,
                    [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                $record = [pscustomobject]@{
                    Kind = 'CreatedFile'; Path = $entry.DestinationPath
                    Stream = $stream; Expected = $entry.SourceBytes; Identity = $null
                }
                $journal.Add($record)
                $firstLength = [int][Math]::Floor($entry.SourceBytes.Length / 2)
                $stream.Write($entry.SourceBytes, 0, $firstLength)
                Invoke-TransactionCheckpoint -Phase 'DuringCopy' -Path $entry.DestinationPath
                $stream.Write($entry.SourceBytes, $firstLength, $entry.SourceBytes.Length - $firstLength)
                $stream.Flush()
                if (-not (Test-BytesEqual (Read-TransactionStream $stream) $entry.SourceBytes)) {
                    throw "Copied file does not match source: $($entry.DestinationPath)"
                }
                Invoke-TransactionCheckpoint -Phase 'AfterCopy' -Path $entry.DestinationPath
            }
            else {
                Invoke-TransactionCheckpoint -Phase 'BeforeLink' -Path $entry.DestinationPath
                $record = [pscustomobject]@{
                    Kind = 'CreatedLink'; Path = $entry.DestinationPath
                    Target = $entry.SourcePath; Completed = $false; Identity = $null
                }
                $journal.Add($record)
                New-Item -ItemType SymbolicLink -Path $entry.DestinationPath -Target $entry.SourcePath `
                    -Confirm:$false -WhatIf:$false | Out-Null
                $record.Completed = $true
                if ($IsWindows) { $record.Identity = Get-ReceiptObjectIdentity $entry.DestinationPath }
                Assert-TransactionLink -Path $entry.DestinationPath -Target $entry.SourcePath
                Invoke-TransactionCheckpoint -Phase 'AfterLink' -Path $entry.DestinationPath
            }
        }

        if ($Plan.ExcludeChanged) {
            foreach ($directory in $Plan.ExcludeDirectories) {
                Invoke-TransactionCheckpoint -Phase 'BeforeDirectory' -Path $directory
                if ($null -ne (Get-ExistingItem $directory)) { throw "Directory appeared after planning: $directory" }
                $null = Get-MissingDirectory (Split-Path -Parent $directory)
                $record = [pscustomobject]@{ Kind = 'Directory'; Path = $directory; Completed = $false; Identity = $null }
                $journal.Add($record)
                New-Item -ItemType Directory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
                $record.Completed = $true
                if ($IsWindows) { $record.Identity = Get-ReceiptObjectIdentity $directory }
                Invoke-TransactionCheckpoint -Phase 'AfterDirectory' -Path $directory
            }
            Invoke-TransactionCheckpoint -Phase 'BeforeExclude' -Path $Plan.ExcludePath
            if ($null -eq $excludeRecord) {
                if ($null -ne (Get-ExistingItem $Plan.ExcludePath)) {
                    throw "Git exclude appeared after planning: $($Plan.ExcludePath)"
                }
                $stream = [IO.File]::Open($Plan.ExcludePath, [IO.FileMode]::CreateNew,
                    [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                $excludeRecord = [pscustomobject]@{
                    Kind = 'Exclude'; Path = $Plan.ExcludePath; Root = $Plan.ExcludeRoot; Stream = $stream
                    Original = $Plan.ExcludeOriginalBytes; Existed = $false
                    Expected = $null; LastWriteTimeUtc = [datetime]::MinValue; Modified = $false
                }
                $journal.Add($excludeRecord)
            }
            $record = $excludeRecord
            $stream = $record.Stream
            if (-not (Test-BytesEqual (Read-TransactionStream $stream) $Plan.ExcludeOriginalBytes)) {
                throw "Git exclude changed after planning: $($Plan.ExcludePath)"
            }
            $record.Modified = $true
            $stream.Position = 0
            $stream.SetLength(0)
            $firstLength = [int][Math]::Floor($Plan.ExcludeUpdatedBytes.Length / 2)
            $stream.Write($Plan.ExcludeUpdatedBytes, 0, $firstLength)
            Invoke-TransactionCheckpoint -Phase 'DuringExclude' -Path $Plan.ExcludePath
            $stream.Write($Plan.ExcludeUpdatedBytes, $firstLength,
                $Plan.ExcludeUpdatedBytes.Length - $firstLength)
            $stream.Flush()
            $record.Expected = $Plan.ExcludeUpdatedBytes
            if (-not (Test-BytesEqual (Read-TransactionStream $stream) $record.Expected)) {
                throw "Git exclude verification failed: $($Plan.ExcludePath)"
            }
            $stream.Dispose()
            $record.Stream = $null
            Invoke-TransactionCheckpoint -Phase 'AfterExclude' -Path $Plan.ExcludePath
        }

        foreach ($entry in $Plan.Entries) {
            if (-not (Test-BytesEqual ([IO.File]::ReadAllBytes($entry.SourcePath)) $entry.SourceBytes)) {
                throw "Source changed during installation: $($entry.SourcePath)"
            }
        }
        foreach ($release in $Plan.DependencyReleases | Where-Object RemoveDestination) {
            $path = $release.DestinationPath
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path $path
            Assert-UninstallObject -ProjectRoot $Plan.ProjectRoot -Path $path -Entry $release.Entry
            $backup = Join-Path (Split-Path -Parent $path) (
                '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.release'
            )
            if ($null -ne (Get-ExistingItem $backup)) {
                throw "Dependency release staging path already exists: $backup"
            }
            $record = [pscustomobject]@{
                Kind = 'DependencyRelease'
                Path = $path
                BackupPath = $backup
                Entry = $release.Entry
                Completed = $false
            }
            $journal.Add($record)
            Invoke-TransactionCheckpoint -Phase 'BeforeDependencyRelease' -Path $path
            [IO.File]::Move($path, $backup)
            $record.Completed = $true
            Assert-UninstallObject -ProjectRoot $Plan.ProjectRoot -Path $backup -Entry $release.Entry
            Invoke-TransactionCheckpoint -Phase 'AfterDependencyRelease' -Path $path
        }
        Assert-TransactionIgnored $Plan
        foreach ($record in $journal) {
            if ($record.Kind -eq 'CreatedFile' -and $null -ne $record.Stream) {
                try { $record.Stream.Dispose() }
                finally { $record.Stream = $null }
                if ($IsWindows) { $record.Identity = Get-ReceiptObjectIdentity $record.Path }
            }
        }
        foreach ($directory in $Plan.ReceiptDirectories) {
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ReceiptRoot -Path (Join-Path $directory 'entry')
            if ($null -ne (Get-ExistingItem $directory)) { throw "Receipt directory appeared after planning: $directory" }
            $record = [pscustomobject]@{
                Kind = 'Directory'; Path = $directory; Root = $Plan.ReceiptRoot; Completed = $false; Identity = $null
            }
            $journal.Add($record)
            New-Item -ItemType Directory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
            $record.Completed = $true
            if ($IsWindows) { $record.Identity = Get-ReceiptObjectIdentity $directory }
        }
        $receiptBytes = Get-TransactionReceiptContent $Plan
        Invoke-TransactionReceiptWrite -Plan $Plan -Path $Plan.ReceiptPath `
            -Receipt $Plan.Receipt -ReceiptBytes $receiptBytes -Journal $journal
        foreach ($update in $Plan.SharedReceiptUpdates) {
            $relatedBytes = Get-SharedTransactionReceiptContent -Update $update
            Invoke-TransactionReceiptWrite -Plan $Plan -Path $update.Receipt.Path `
                -Receipt $update.Receipt -ReceiptBytes $relatedBytes -Journal $journal
        }
        $backupAssociations = @(Get-TransactionBackupAssociation -Journal $journal)
    }
    catch {
        $failure = $_
        $errors = [Collections.Generic.List[string]]::new()
        for ($i = $journal.Count - 1; $i -ge 0; $i--) {
            try { Undo-TransactionRecord -Record $journal[$i] -ProjectRoot $Plan.ProjectRoot }
            catch { $errors.Add("$($journal[$i].Path): $($_.Exception.Message)") }
        }
        foreach ($record in $journal) {
            if ($record.Kind -in @('CreatedFile', 'Exclude') -and $null -ne $record.Stream) {
                try { $record.Stream.Dispose() }
                catch { $errors.Add("Could not close $($record.Path): $($_.Exception.Message)") }
                finally { $record.Stream = $null }
            }
        }
        if ($errors.Count -gt 0) {
            throw "Installation failed: $($failure.Exception.Message) Rollback failed: $($errors -join '; ')"
        }
        throw $failure
    }

    # Commit: all installation operations and verifications have completed.
    foreach ($association in $backupAssociations) {
        $record = $association.Backup
        $installedIdentity = $association.Installed.Identity
        $cleanupIdentity = [pscustomobject]@{
            BackupPath = $record.BackupPath; DestinationPath = $record.Path
            BackupIdentity = $record.Identity; InstalledIdentity = $installedIdentity
        }
        try {
            Invoke-TransactionCheckpoint -Phase 'BeforeBackupCleanup' -Path $record.BackupPath
            if ($null -ne $record.PSObject.Properties['Receipt']) {
                Assert-SafeDestinationParent -RepositoryRoot $record.Root -Path $record.Path
            }
            Assert-TransactionFile -Path $record.BackupPath -Expected $record.Original
            Assert-CommittedBackupIdentity $cleanupIdentity
            if ($null -ne $record.PSObject.Properties['Receipt']) {
                Assert-TransactionFile -Path $record.Path -Expected $record.InstalledBytes
                [IO.File]::Delete($record.BackupPath)
                continue
            }
            $entry = @($Plan.Entries | Where-Object DestinationPath -eq $record.Path)[0]
            if ($entry.InstallMode -eq 'Copy') {
                Assert-TransactionFile -Path $record.Path -Expected $entry.SourceBytes
            }
            else {
                Assert-TransactionLink -Path $record.Path -Target $entry.SourcePath
            }
            [IO.File]::Delete($record.BackupPath)
        }
        catch {
            if ($null -ne $record.PSObject.Properties['Receipt']) {
                $quotedBackup = "'" + $record.BackupPath.Replace("'", "''") + "'"
                Write-Warning "Installation committed, but receipt backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) The active receipt is '$($record.Path)'. Verify it is valid JSON and describes the committed configuration; do not restore this backup over it. If it is only a stale backup, preview manual cleanup with Remove-Item -LiteralPath $quotedBackup -WhatIf, then remove only that backup after review. If uncertain, preserve it for inspection." -WarningAction Continue
                continue
            }
            $entry = @($Plan.Entries | Where-Object DestinationPath -eq $record.Path)[0]
            $quotedBackup = "'" + $record.BackupPath.Replace("'", "''") + "'"
            $verification = if ($entry.InstallMode -eq 'Copy') {
                "compare Get-FileHash for source '$($entry.SourcePath)' and destination '$($record.Path)'"
            }
            else {
                "verify that '$($record.Path)' is a symbolic link to '$($entry.SourcePath)'"
            }
            Write-Warning "Installation committed, but backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Verify the active destination and receipt are correct ($verification); do not restore this backup over the destination. If it is only a stale backup, preview manual cleanup with Remove-Item -LiteralPath $quotedBackup -WhatIf, then remove only that backup after review. If uncertain, preserve it for inspection." -WarningAction Continue
        }
    }
    foreach ($record in @($journal | Where-Object {
        $_.Kind -eq 'DependencyRelease' -and $_.Completed
    })) {
        try {
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path $record.Path
            Assert-UninstallObject -ProjectRoot $Plan.ProjectRoot -Path $record.BackupPath -Entry $record.Entry
            if ($record.Entry.Type -ceq 'SymbolicLink') {
                Remove-Item -LiteralPath $record.BackupPath -Force -Confirm:$false -WhatIf:$false
            }
            else {
                [IO.File]::Delete($record.BackupPath)
            }
        }
        catch {
            Write-Warning "Installation committed, but released dependency cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
        }
    }
    Write-ConfigurationSummary -Plan $Plan -Planned $false
}

function Assert-UninstallObject {
    param([string]$ProjectRoot, [string]$Path, $Entry, [switch]$Directory)

    $relative = [IO.Path]::GetRelativePath($ProjectRoot, $Path)
    $record = if ($Directory) {
        [pscustomobject]@{ Destination = $relative; Identity = $Entry.Identity }
    }
    else {
        [pscustomobject]@{
            Destination = $relative; Identity = $Entry.Identity; Type = $Entry.Type; State = $Entry.State
        }
    }
    $receipt = [pscustomobject]@{
        SchemaVersion = 4
        Files = $(if ($Directory) { @() } else { @($record) })
        Directories = $(if ($Directory) { @($record) } else { @() })
    }
    Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $ProjectRoot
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

function Invoke-ConfigurationUninstall {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param([Parameter(Mandatory)][string]$ProjectPath, [string]$Configuration)

    $ErrorActionPreference = 'Stop'
    if (-not $IsWindows) {
        throw 'Configuration uninstall requires reliable filesystem object identities, currently supported only on Windows.'
    }
    if (-not (Test-Path -LiteralPath $ProjectPath -PathType Container)) {
        throw "Project directory does not exist: $ProjectPath"
    }
    $root = [IO.Path]::GetFullPath((Get-GitPath $ProjectPath '--show-toplevel'))
    $receiptRoot = [IO.Path]::GetFullPath((Get-GitPath $root '--absolute-git-dir'))
    $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $root)
    if ($PSBoundParameters.ContainsKey('Configuration') -and [string]::IsNullOrWhiteSpace($Configuration)) {
        throw 'Configuration name must not be blank when specified.'
    }
    if ($PSBoundParameters.ContainsKey('Configuration')) {
        $selectedReceipts = @($catalog | Where-Object { $_.Configuration -ieq $Configuration })
    }
    else {
        $selectedReceipts = @($catalog)
    }
    if ($PSBoundParameters.ContainsKey('Configuration') -and $selectedReceipts.Count -ne 1) {
        throw "Expected one receipt for configuration '$Configuration'; found $($selectedReceipts.Count)."
    }
    if ($selectedReceipts.Count -eq 0) {
        $description = if ($PSBoundParameters.ContainsKey('Configuration')) {
            "configuration '$Configuration'"
        } else { 'any installed configurations' }
        Write-Information -MessageData "No receipt found for $description; nothing to uninstall." -InformationAction Continue
        return
    }
    $selectedNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receipt in $selectedReceipts) { $null = $selectedNames.Add($receipt.Configuration) }
    $remainingReceipts = @($catalog | Where-Object { -not $selectedNames.Contains($_.Configuration) })
    $sharedDestinations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $filesToRemove = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receipt in $selectedReceipts) {
        foreach ($entry in $receipt.Files) {
            $remainingOwner = $false
            foreach ($otherReceipt in $remainingReceipts) {
                if (@($otherReceipt.Files | Where-Object {
                    [string]::Equals($_.Destination, $entry.Destination, [StringComparison]::OrdinalIgnoreCase)
                }).Count -gt 0) {
                    $null = $sharedDestinations.Add($entry.Destination)
                    $remainingOwner = $true
                    break
                }
            }
            if (-not $remainingOwner) { $filesToRemove[$entry.Destination] = $entry }
        }
    }
    $receiptIdentities = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($receipt in $selectedReceipts) {
        $receiptIdentities[$receipt.Path] = Get-ReceiptObjectIdentity $receipt.Path
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root -AllowMissing
    }
    foreach ($entry in $filesToRemove.Values) {
        $path = Join-Path $root $entry.Destination
        if ($null -eq (Get-ExistingItem $path)) {
            Write-Information -MessageData "Already missing [$($entry.Type)]: $path" -InformationAction Continue
        }
        else {
            Write-Information -MessageData "Remove [$($entry.Type)]: $path" -InformationAction Continue
        }
    }
    foreach ($destination in $sharedDestinations) {
        Write-Information -MessageData "Preserve shared destination: $(Join-Path $root $destination)" -InformationAction Continue
    }
    $directoriesToConsider = @($selectedReceipts | ForEach-Object { $_.Directories } |
        Sort-Object { $_.Destination.Length } -Descending)
    foreach ($entry in $directoriesToConsider) {
        $path = Join-Path $root $entry.Destination
        if ($null -eq (Get-ExistingItem $path)) {
            Write-Information -MessageData "Already missing [Directory]: $path" -InformationAction Continue
        }
        else {
            Write-Information -MessageData "Remove if empty [Directory]: $path" -InformationAction Continue
        }
    }
    $selectedPatterns = @($selectedReceipts | ForEach-Object { $_.ExcludePatterns } | Sort-Object -Unique)
    $excludePath = Get-GitPath -RepositoryPath $root -GitArgument @('--git-path', 'info/exclude')
    if (-not [IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $root $excludePath }
    $excludePath = [IO.Path]::GetFullPath($excludePath)
    $commonGitDirectory = Get-GitPath -RepositoryPath $root -GitArgument '--git-common-dir'
    if (-not [IO.Path]::IsPathRooted($commonGitDirectory)) {
        $commonGitDirectory = Join-Path $root $commonGitDirectory
    }
    $commonGitDirectory = [IO.Path]::GetFullPath($commonGitDirectory)
    if (-not (Test-PathIsWithinDirectory -ParentPath $commonGitDirectory -ChildPath $excludePath)) {
        throw "Git exclude path is outside the Git metadata directory: $excludePath"
    }
    $otherWorktreePatterns = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($selectedPatterns.Count -gt 0) {
        $otherWorktreePatterns = Get-OtherWorktreeExcludePattern `
            -ProjectRoot $root -CommonGitDirectory $commonGitDirectory
    }
    $patternsToRemove = @($selectedPatterns | Where-Object {
        $pattern = $_
        -not @($remainingReceipts | Where-Object { $_.ExcludePatterns -contains $pattern }).Count -and
        -not $otherWorktreePatterns.Contains($pattern)
    })
    Assert-SafeDestinationParent -RepositoryRoot $commonGitDirectory -Path $excludePath
    $excludeItem = Get-ExistingItem $excludePath
    if ($null -ne $excludeItem -and
        ($excludeItem.PSIsContainer -or ($excludeItem.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
        throw "Git exclude path is not a regular file: $excludePath"
    }
    [byte[]]$excludeOriginal = @()
    if ($null -ne $excludeItem) { $excludeOriginal = [IO.File]::ReadAllBytes($excludePath) }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $excludeText = $utf8.GetString($excludeOriginal)
    $excludeUpdatedBytes = $utf8.GetBytes((Remove-ManagedGitExcludePattern `
        -Text $excludeText -Patterns $patternsToRemove))
    $excludeChanged = -not (Test-BytesEqual $excludeOriginal $excludeUpdatedBytes)

    $scopeDescription = if ($PSBoundParameters.ContainsKey('Configuration')) {
        "Uninstall configuration $($selectedReceipts[0].Configuration)"
    } else { "Uninstall all $($selectedReceipts.Count) configurations" }
    if (-not $PSCmdlet.ShouldProcess($root, $scopeDescription)) { return }

    $journal = [Collections.Generic.List[object]]::new()
    $stage = Join-Path $root ('.developer-environment-uninstall-' + [guid]::NewGuid().ToString('N'))
    try {
        foreach ($receipt in $selectedReceipts) {
            Assert-SafeDestinationParent -RepositoryRoot $receiptRoot -Path $receipt.Path
            Assert-TransactionFile -Path $receipt.Path -Expected $receipt.OriginalBytes
            if ((Get-ReceiptObjectIdentity $receipt.Path) -cne $receiptIdentities[$receipt.Path]) {
                throw "Receipt identity changed: $($receipt.Path)"
            }
            Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root -AllowMissing
        }
        Assert-SafeDestinationParent -RepositoryRoot $root -Path $stage
        if ($null -ne (Get-ExistingItem $stage)) { throw "Uninstall staging path already exists: $stage" }
        New-Item -ItemType Directory -Path $stage -Confirm:$false -WhatIf:$false | Out-Null
        $stageRecord = [pscustomobject]@{
            Kind = 'Directory'; Path = $stage; Completed = $true; Identity = $null; RequireIdentity = $true
        }
        $journal.Add($stageRecord)
        $stageRecord.Identity = Get-ReceiptObjectIdentity $stage

        foreach ($entry in $filesToRemove.Values) {
            $path = Join-Path $root $entry.Destination
            Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
            if ($null -eq (Get-ExistingItem $path)) { continue }
            Assert-UninstallObject -ProjectRoot $root -Path $path -Entry $entry
            $backup = Join-Path $stage ([guid]::NewGuid().ToString('N'))
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallMove' -Path $path
            [IO.File]::Move($path, $backup)
            $record = [pscustomobject]@{
                Kind = 'UninstallMove'; Path = $path; BackupPath = $backup; Entry = $entry; Directory = $false
            }
            $journal.Add($record)
            Assert-UninstallObject -ProjectRoot $root -Path $backup -Entry $entry
            Invoke-TransactionCheckpoint -Phase 'AfterUninstallMove' -Path $path
        }
        foreach ($entry in $directoriesToConsider) {
            $path = Join-Path $root $entry.Destination
            Assert-SafeDestinationParent -RepositoryRoot $root -Path $path
            if ($null -eq (Get-ExistingItem $path)) { continue }
            Assert-UninstallObject -ProjectRoot $root -Path $path -Entry $entry -Directory
            if (@(Get-ChildItem -LiteralPath $path -Force).Count -gt 0) {
                Write-Information -MessageData "Preserve nonempty directory: $path" -InformationAction Continue
                continue
            }
            $backup = Join-Path $stage ([guid]::NewGuid().ToString('N'))
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallMove' -Path $path
            [IO.Directory]::Move($path, $backup)
            $record = [pscustomobject]@{
                Kind = 'UninstallMove'; Path = $path; BackupPath = $backup; Entry = $entry; Directory = $true
            }
            $journal.Add($record)
            Assert-UninstallObject -ProjectRoot $root -Path $backup -Entry $entry -Directory
            if (@(Get-ChildItem -LiteralPath $backup -Force).Count -gt 0) {
                throw "Directory became nonempty during uninstall: $path"
            }
            Invoke-TransactionCheckpoint -Phase 'AfterUninstallMove' -Path $path
        }
        foreach ($record in @($journal | Where-Object Kind -eq 'UninstallMove')) {
            Assert-UninstallObject -ProjectRoot $root -Path $record.BackupPath `
                -Entry $record.Entry -Directory:$record.Directory
            if ($null -ne (Get-ExistingItem $record.Path)) {
                throw "Uninstalled destination reappeared: $($record.Path)"
            }
        }
        if ($excludeChanged) {
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallExclude' -Path $excludePath
            Assert-TransactionFile -Path $excludePath -Expected $excludeOriginal
            $lastWrite = [IO.File]::GetLastWriteTimeUtc($excludePath)
            $stream = [IO.File]::Open($excludePath, [IO.FileMode]::Open,
                [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $excludeRecord = [pscustomobject]@{
                Kind = 'Exclude'; Path = $excludePath; Root = $commonGitDirectory; Stream = $stream
                Original = $excludeOriginal; Existed = $true; Expected = $null
                LastWriteTimeUtc = $lastWrite; Modified = $false
            }
            $journal.Add($excludeRecord)
            if (-not (Test-BytesEqual (Read-TransactionStream $stream) $excludeOriginal)) {
                throw "Git exclude changed after planning: $excludePath"
            }
            $excludeRecord.Modified = $true
            $stream.Position = 0
            $stream.SetLength(0)
            $stream.Write($excludeUpdatedBytes, 0, $excludeUpdatedBytes.Length)
            $stream.Flush()
            $excludeRecord.Expected = $excludeUpdatedBytes
            if (-not (Test-BytesEqual (Read-TransactionStream $stream) $excludeUpdatedBytes)) {
                throw "Git exclude verification failed: $excludePath"
            }
            $stream.Dispose()
            $excludeRecord.Stream = $null
            Invoke-TransactionCheckpoint -Phase 'AfterUninstallExclude' -Path $excludePath
        }
        foreach ($receipt in $selectedReceipts) {
            Invoke-TransactionCheckpoint -Phase 'BeforeUninstallReceipt' -Path $receipt.Path
            Assert-SafeDestinationParent -RepositoryRoot $receiptRoot -Path $receipt.Path
            Assert-TransactionFile -Path $receipt.Path -Expected $receipt.OriginalBytes
            if ((Get-ReceiptObjectIdentity $receipt.Path) -cne $receiptIdentities[$receipt.Path]) {
                throw "Receipt identity changed: $($receipt.Path)"
            }
            $backup = Join-Path (Split-Path -Parent $receipt.Path) (
                '.developer-environment-' + [guid]::NewGuid().ToString('N') + '.uninstall'
            )
            if ($null -ne (Get-ExistingItem $backup)) {
                throw "Receipt staging path already exists: $backup"
            }
            [IO.File]::Move($receipt.Path, $backup)
            $journal.Add([pscustomobject]@{
                Kind = 'ReceiptMove'; Path = $receipt.Path; Root = $receiptRoot
                BackupPath = $backup; Original = $receipt.OriginalBytes
                Identity = $receiptIdentities[$receipt.Path]
            })
        }
    }
    catch {
        $failure = $_
        $errors = [Collections.Generic.List[string]]::new()
        for ($i = $journal.Count - 1; $i -ge 0; $i--) {
            try { Undo-TransactionRecord -Record $journal[$i] -ProjectRoot $root }
            catch { $errors.Add("$($journal[$i].Path): $($_.Exception.Message)") }
        }
        if ($errors.Count -gt 0) {
            throw "Uninstall failed: $($failure.Exception.Message) Rollback failed: $($errors -join '; ')"
        }
        throw $failure
    }

    foreach ($record in @($journal | Where-Object Kind -eq 'UninstallMove')) {
        try {
            Assert-UninstallObject -ProjectRoot $root -Path $record.BackupPath `
                -Entry $record.Entry -Directory:$record.Directory
            if ($record.Directory) { [IO.Directory]::Delete($record.BackupPath, $false) }
            elseif ($record.Entry.Type -ceq 'SymbolicLink') {
                Remove-Item -LiteralPath $record.BackupPath -Force -Confirm:$false -WhatIf:$false
            }
            else { [IO.File]::Delete($record.BackupPath) }
        }
        catch {
            Write-Warning "Uninstall committed, but backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
        }
    }
    foreach ($record in @($journal | Where-Object Kind -eq 'ReceiptMove')) {
        try {
            Assert-SafeDestinationParent -RepositoryRoot $record.Root -Path $record.BackupPath
            Assert-TransactionFile -Path $record.BackupPath -Expected $record.Original
            if ((Get-ReceiptObjectIdentity $record.BackupPath) -cne $record.Identity) {
                throw "Receipt backup identity changed: $($record.BackupPath)"
            }
            [IO.File]::Delete($record.BackupPath)
        }
        catch {
            Write-Warning "Uninstall committed, but receipt backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
        }
    }
    try { Undo-TransactionRecord -Record $stageRecord -ProjectRoot $root }
    catch {
        Write-Warning "Uninstall committed, but staging directory cleanup failed at '$stage': $($_.Exception.Message) Inspect it manually." -WarningAction Continue
    }
    Write-Information -MessageData "Uninstall completed successfully for $($selectedReceipts.Count) configuration(s)." -InformationAction Continue
}

Export-ModuleMember -Function Invoke-ConfigurationPlan, Invoke-ConfigurationUninstall
