#Requires -Version 7.7.1
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationPlan.psm1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationReceipt.psm1')
. (Join-Path $PSScriptRoot '..\Scripts\ConfigurationTransactionJournal.ps1')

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

function Assert-TransactionSource {
    param($Plan, $Entry)

    if ($Entry.ProviderSourcePaths) {
        foreach ($path in $Entry.ProviderSourcePaths) {
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ConfigurationRoot -Path $path
            Assert-TransactionFile -Path $path -Expected $Entry.SourceBytes
        }
    }
    else { Assert-TransactionFile -Path $Entry.SourcePath -Expected $Entry.SourceBytes }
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

function Get-StableProjectReceiptContent {
    param($Plan)

    $files = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $directories = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $dependencies = @()
    if ($Plan.Receipt) {
        foreach ($directory in $Plan.Receipt.Directories) { $directories[$directory.Destination] = $directory }
        if ($Plan.Receipt.SchemaVersion -eq 5) {
            foreach ($file in $Plan.Receipt.Files) { $files[$file.Destination] = $file }
            $dependencies = $Plan.Receipt.Dependencies
        }
    }
    foreach ($entry in $Plan.Entries) {
        if ($entry.Action -eq 'Unchanged' -and -not $entry.ReceiptOwned -and -not $entry.SharedClaims.Count -and
            -not ($entry.PSObject.Properties['Published'] -and $entry.Published)) { continue }
        $previous = $files[$entry.RelativePath]
        $state = if ($entry.ManagedSection) { $entry.ManagedSection.ManagedHash }
            elseif ($entry.InstallMode -ceq 'Copy') { (Get-JournalHash -Bytes $entry.SourceBytes).ToLowerInvariant() }
            else { [string](Get-ExistingItem $entry.DestinationPath).Target }
        $created = if ($entry.ManagedSection) { $entry.ManagedSection.CreatedByInstaller }
        elseif ($previous) { $previous.CreatedByInstaller }
            else { $entry.Action -in @('CreateCopy', 'CreateSymbolicLink') }
        $files[$entry.RelativePath] = [pscustomobject]@{
            Destination = $entry.RelativePath; Type = $entry.InstallMode; State = $state
            Identity = Get-ReceiptObjectIdentity -Path $entry.DestinationPath
            Strategy = $entry.Strategy; CreatedByInstaller = $created
            Merge = if ($entry.ManagedSection) { $entry.ManagedSection.Merge }
            Provenance = $entry.Provenance
            Published = $entry.PSObject.Properties['Published'] -and $entry.Published
        }
    }
    foreach ($release in $Plan.DependencyReleases) { $null = $files.Remove($release.Entry.Destination) }
    foreach ($directory in $Plan.Directories) {
        $relative = [IO.Path]::GetRelativePath($Plan.ProjectRoot, $directory)
        $directories[$relative] = @{ Destination = $relative; Identity = Get-ReceiptObjectIdentity -Path $directory }
    }
    $receipt = @{
        SchemaVersion = 5; Configuration = $Plan.Configuration; PackageId = $Plan.PackageId
        InstallationId = $Plan.InstallationId; UpdatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        ConfigurationRoot = $Plan.ConfigurationOrigin; DestinationRoot = Get-ConfigurationRootOrigin $Plan.ProjectRoot
        Dependencies = $dependencies; ExcludePatterns = $Plan.ManagedExcludePatterns
        Files = @($files.Values | Sort-Object { $_.Destination }); Directories = @($directories.Values | Sort-Object { $_.Destination })
    }
    return ,[Text.Encoding]::UTF8.GetBytes((ConvertTo-StableReceiptJson -Receipt $receipt))
}

function Get-TransactionReceiptContent {
    param($Plan)

    if ($Plan.PSObject.Properties['StableExecution'] -and $Plan.StableExecution) {
        return ,(Get-StableProjectReceiptContent -Plan $Plan)
    }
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
            if ($entry.Published) { $files[$entry.Destination].published = $true }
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
            if ($entry.PSObject.Properties['Published'] -and $entry.Published) { $files[$entry.RelativePath].published = $true }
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
        if ($entry.PSObject.Properties['Published'] -and $entry.Published) { $files[$entry.RelativePath].published = $true }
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
    $id = if ($Plan.PSObject.Properties.Name -contains 'InstallationId' -and $Plan.InstallationId) {
        $Plan.InstallationId
    } elseif ($null -ne $Plan.Receipt) { $Plan.Receipt.InstallationId }
    else { [guid]::NewGuid().ToString('D') }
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
    if ($receipt.SchemaVersion -eq 5) {
        $copy = $receipt.PSObject.Copy()
        $copy.UpdatedUtc = [DateTimeOffset]::UtcNow.ToString('O')
        $copy.Files = @(foreach ($file in $receipt.Files) {
            $entry = $Update.Entries | Where-Object RelativePath -eq $file.Destination
            $record = $file.PSObject.Copy()
            if ($entry) {
                $record.State = (Get-JournalHash -Bytes $entry.SourceBytes).ToLowerInvariant()
                $record.Identity = Get-ReceiptObjectIdentity -Path $entry.DestinationPath
            }
            $record
        })
        return ,[Text.Encoding]::UTF8.GetBytes((ConvertTo-StableReceiptJson -Receipt $copy))
    }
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
        if ($entry.Published) { $files[$entry.Destination].published = $true }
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

    if ($Plan.PSObject.Properties['PlanningOnly'] -and $Plan.PlanningOnly) {
        throw 'This read-only configuration plan cannot be executed.'
    }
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

function Test-ProjectInstallationJournalCapability {
    param($Plan)

    $gitLocation = Get-ProjectJournalGitLocation -Root $Plan.ProjectRoot
    foreach ($directory in @($gitLocation.Root, $gitLocation.Anchor, $gitLocation.Common)) {
        if (-not (Test-JournalVolume -Path $directory)) { return $false }
        for ($parent = $directory; $parent; $parent = [IO.Path]::GetDirectoryName($parent)) {
            if ((Get-Item -LiteralPath $parent -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                return $false
            }
        }
    }
    if ($Plan.ExcludeChanged -and $Plan.ExcludeExisted -and
        (Get-Item -LiteralPath $Plan.ExcludePath -Force -ErrorAction Stop).LinkType -eq 'HardLink') { return $false }
    return $true
}

function Repair-ProjectInstallation {
    param([string]$Root, [string]$Id)

    Repair-ConfigurationJournal -Scope Project -Root $Root -Id $Id -Checkpoint {
        param($Phase, $Path)
        Invoke-TransactionCheckpoint -Phase $Phase -Path $Path
    }
}

function Invoke-DurableProjectInstallation {
    param($Plan, [switch]$PublicationRefresh)

    Assert-ConfigurationPlanContract $Plan
    Invoke-TransactionCheckpoint -Phase 'BeforeStart' -Path $Plan.ProjectRoot
    $stable = $Plan.PSObject.Properties['StableExecution'] -and $Plan.StableExecution
    if ($stable -and $Plan.Receipt) {
        Assert-ConfigurationReceiptState -Receipt $Plan.Receipt -ProjectRoot $Plan.ProjectRoot
    }
    $gitLocation = Get-ProjectJournalGitLocation -Root $Plan.ProjectRoot
    $operations = [Collections.Generic.List[object]]::new()
    foreach ($directory in $Plan.Directories) {
        $operations.Add(@{ Area = 'Project'; Kind = 'Directory'; RelativePath = [IO.Path]::GetRelativePath($Plan.ProjectRoot, $directory)
            Original = $null; Bytes = $null; Target = $null })
    }
    foreach ($entry in $Plan.Entries) {
        Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path $entry.DestinationPath
        Assert-TransactionSource -Plan $Plan -Entry $entry
        $section = $entry.ManagedSection
        if ($entry.PSObject.Properties['Published'] -and $entry.Published) {
            $index = Get-PublicationGitState -Root $Plan.ProjectRoot -RelativePath $entry.RelativePath `
                -AllowWorktreeChanges:($entry.ReceiptOwned -and $null -ne $section)
            if ($index -cne $entry.PublicationIndex) { throw "Git index changed after planning: $($entry.RelativePath)" }
            $item = Get-ExistingItem $entry.DestinationPath
            if (($item -and ($item.LinkType -or $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))) -or
                $(if ($item) { Get-ReceiptObjectIdentity -Path $entry.DestinationPath }) -cne $entry.PublicationIdentity) {
                throw "Publication destination identity changed after planning: $($entry.RelativePath)"
            }
        }
        elseif ($stable) {
            Assert-UntrackedPlanDestination -Root $Plan.ProjectRoot -RelativePath $entry.RelativePath
        }
        if ($entry.ReceiptOwned) {
            $owned = @($Plan.Receipt.Files | Where-Object Destination -eq $entry.RelativePath)[0]
            if ((Get-ReceiptObjectIdentity -Path $entry.DestinationPath) -cne $owned.Identity) {
                throw "Receipt conflict: installed object identity has changed: $($entry.DestinationPath)"
            }
        }
        $original = $null
        if ($section) {
            if ($section.DestinationExisted) {
                Assert-TransactionFile -Path $entry.DestinationPath -Expected $section.OriginalBytes
                $original = Get-JournalFileState -Path $entry.DestinationPath
                if (-not (Test-JournalState -Actual $original -Expected @{
                    Identity = $section.OriginalIdentity; Hash = Get-JournalHash -Bytes $section.OriginalBytes
                }) -or (Get-ExistingItem $entry.DestinationPath).LinkType -eq 'HardLink') {
                    throw "Managed section conflict: destination changed after planning: $($entry.DestinationPath)"
                }
            }
            elseif (Get-ExistingItem $entry.DestinationPath) {
                throw "Managed section conflict: destination appeared after planning: $($entry.DestinationPath)"
            }
        }
        if ($entry.Action -in @('Unchanged','AdoptCopy')) { continue }
        if ($entry.Action -in @('ReplaceCopy','ReplaceWithSymbolicLink')) {
            Assert-TransactionFile -Path $entry.DestinationPath -Expected $entry.OriginalBytes
            $original = Get-JournalFileState -Path $entry.DestinationPath
        }
        $link = $entry.InstallMode -ceq 'SymbolicLink'
        $bytes = if ($section) { ,$section.IntendedBytes } elseif (-not $link) { ,$entry.SourceBytes }
        $operations.Add(@{ Area = 'Project'; Kind = $(if ($link) { 'Link' } else { 'File' }); RelativePath = $entry.RelativePath
            Original = $original; Bytes = $bytes; Target = $(if ($link) { $entry.SourcePath }) })
    }
    if ($Plan.ExcludeChanged) {
        if ($Plan.ExcludePath -ne $gitLocation.Exclude -or $Plan.ExcludeRoot -ne $gitLocation.Common) {
            throw 'Git exclude location changed after installation planning.'
        }
        foreach ($directory in $Plan.ExcludeDirectories) {
            $operations.Add(@{ Area = 'Exclude'; Kind = 'Directory'; RelativePath = [IO.Path]::GetRelativePath($gitLocation.Common, $directory)
                Original = $null; Bytes = $null; Target = $null })
        }
        $original = $null
        if ($Plan.ExcludeExisted) {
            Assert-SafeDestinationParent -RepositoryRoot $gitLocation.Common -Path $gitLocation.Exclude
            Assert-TransactionFile -Path $gitLocation.Exclude -Expected $Plan.ExcludeOriginalBytes
            $original = Get-JournalFileState -Path $gitLocation.Exclude
        }
        $operations.Add(@{ Area = 'Exclude'; Kind = 'File'; RelativePath = [IO.Path]::GetRelativePath($gitLocation.Common, $gitLocation.Exclude)
            Original = $original; Bytes = $Plan.ExcludeUpdatedBytes; Target = $null })
    }
    foreach ($release in $Plan.DependencyReleases | Where-Object RemoveDestination) {
        Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path $release.DestinationPath
        if ($stable) {
            Assert-UntrackedPlanDestination -Root $Plan.ProjectRoot -RelativePath $release.Entry.Destination
        }
        Assert-UninstallObject -ProjectRoot $Plan.ProjectRoot -Path $release.DestinationPath -Entry $release.Entry
        $original = Get-JournalFileState -Path $release.DestinationPath -Typed
        $operations.Add(@{ Area = 'Project'; Kind = 'File'; RelativePath = $release.Entry.Destination
            Original = $original; Bytes = $null; Target = $null })
    }
    foreach ($directory in $Plan.ReceiptDirectories) {
        # The transaction store itself initializes its metadata container.
        if ($directory -eq (Join-Path $Plan.ReceiptRoot 'developer-environment')) { continue }
        $operations.Add(@{ Area = 'Receipt'; Kind = 'Directory'; RelativePath = 'receipts'
            Original = $null; Bytes = $null; Target = $null })
    }
    $sameAddress = $Plan.Receipt -and $Plan.Receipt.Path -eq $Plan.ReceiptPath
    $retiredReceipt = if ($Plan.Receipt -and -not $sameAddress) { $Plan.Receipt }
    if ($retiredReceipt) {
        $operations.Add(@{ Area = 'Receipt'; Kind = 'File'; RelativePath = [IO.Path]::GetFileName($retiredReceipt.Path)
            Original = @{ Identity = $retiredReceipt.ObjectIdentity; Hash = Get-JournalHash -Bytes $retiredReceipt.OriginalBytes }
            Bytes = $null; Target = $null })
    }
    $receipts = @(@{ Path = $Plan.ReceiptPath; Original = $(if ($sameAddress) { $Plan.Receipt })
        Configuration = $Plan.Configuration; Update = $null; Version = $(if ($stable) { 5 } else { 4 }) })
    $receipts += @(foreach ($update in $Plan.SharedReceiptUpdates) {
        @{ Path = $update.Receipt.Path; Original = $update.Receipt; Configuration = $update.Receipt.Configuration
            Update = $update; Version = $update.Receipt.SchemaVersion }
    })
    foreach ($receipt in $receipts) {
        $original = if ($receipt.Original) {
            @{ Identity = $receipt.Original.ObjectIdentity; Hash = Get-JournalHash -Bytes $receipt.Original.OriginalBytes }
        }
        $operations.Add(@{ Area = 'Receipt'; Kind = 'Receipt'; RelativePath = [IO.Path]::GetFileName($receipt.Path)
            Original = $original; Bytes = $null; Target = $null; Update = $receipt.Update })
    }
    # A receipt is briefly absent while its original is backed up. Protect
    # existing exclude claims even when the replacement preserves them.
    $hasExistingExcludeClaims = @($receipts | Where-Object {
        $_.Original -and $_.Original.ExcludePatterns.Count -gt 0
    }).Count -gt 0 -or ($retiredReceipt -and $retiredReceipt.ExcludePatterns.Count -gt 0)
    $parameters = @{
        Root = $Plan.ProjectRoot; Operations = $operations.ToArray()
        Shared = $Plan.ExcludeChanged -or $hasExistingExcludeClaims -or $Plan.ManagedExcludePatterns.Count -gt 0
        Context = @{ Plan = $Plan; Receipts = $receipts }
        Checkpoint = { param($Phase, $Path) Invoke-TransactionCheckpoint -Phase $Phase -Path $Path }
        Materialize = {
            param($InputOperation, $Context)
            if ($InputOperation.Update) { Get-SharedTransactionReceiptContent -Update $InputOperation.Update }
            else { Get-TransactionReceiptContent -Plan $Context.Plan }
        }
        Validate = {
            param($Context, $ReceiptBackups)
            $currentPlan = $Context.Plan
            $stablePlan = $currentPlan.PSObject.Properties['StableExecution'] -and $currentPlan.StableExecution
            if ($currentPlan.ConfigurationOrigin) {
                Assert-ReceiptRootMatch -Recorded $currentPlan.ConfigurationOrigin `
                    -Actual (Get-ConfigurationRootOrigin $currentPlan.ConfigurationRoot) -Label 'configuration root'
            }
            if ($stablePlan) {
                foreach ($release in $currentPlan.DependencyReleases | Where-Object RemoveDestination) {
                    Assert-UntrackedPlanDestination -Root $currentPlan.ProjectRoot -RelativePath $release.Entry.Destination
                }
            }
            foreach ($entry in $currentPlan.Entries) {
                Assert-TransactionSource -Plan $currentPlan -Entry $entry
                if ($entry.PSObject.Properties['Published'] -and $entry.Published) {
                    if ((Get-PublicationGitState -Root $currentPlan.ProjectRoot -RelativePath $entry.RelativePath -AllowWorktreeChanges) -cne
                        $entry.PublicationIndex) { throw "Git index changed during publication: $($entry.RelativePath)" }
                }
                elseif ($stablePlan) {
                    Assert-UntrackedPlanDestination -Root $currentPlan.ProjectRoot -RelativePath $entry.RelativePath
                }
                if ($entry.InstallMode -eq 'Copy') {
                    $expected = if ($entry.ManagedSection) { ,$entry.ManagedSection.IntendedBytes } else { ,$entry.SourceBytes }
                    Assert-TransactionFile -Path $entry.DestinationPath -Expected $expected
                    $expectedIdentity = if ($entry.Action -eq 'AdoptCopy') { $entry.AdoptionIdentity }
                        elseif ($entry.ManagedSection -and $entry.Action -eq 'Unchanged') { $entry.ManagedSection.OriginalIdentity }
                        elseif ($entry.Action -eq 'Unchanged' -and $entry.PSObject.Properties['Published'] -and $entry.Published) {
                            $entry.PublicationIdentity
                        }
                    if ($expectedIdentity -and (Get-ReceiptObjectIdentity -Path $entry.DestinationPath) -cne $expectedIdentity) {
                        throw "Receipt conflict: installed object identity has changed: $($entry.DestinationPath)"
                    }
                }
                else { Assert-TransactionLink -Path $entry.DestinationPath -Target $entry.SourcePath }
            }
            Assert-TransactionIgnored -Plan $currentPlan
            Assert-SafeDestinationParent -RepositoryRoot $currentPlan.ExcludeRoot -Path $currentPlan.ExcludePath
            if ($currentPlan.ExcludeChanged -or $currentPlan.ExcludeExisted) {
                Assert-TransactionFile -Path $currentPlan.ExcludePath -Expected $currentPlan.ExcludeUpdatedBytes
            }
            elseif (Get-ExistingItem $currentPlan.ExcludePath) { throw 'Git exclude appeared during installation.' }
            $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $currentPlan.ProjectRoot -TransactionBackups $ReceiptBackups)
            foreach ($targetReceipt in $Context.Receipts) {
                $written = @($catalog | Where-Object Path -eq $targetReceipt.Path)
                if ($written.Count -ne 1 -or $written[0].SchemaVersion -ne $targetReceipt.Version -or
                    $written[0].Configuration -cne $targetReceipt.Configuration) {
                    throw "Installed receipt did not validate: '$($targetReceipt.Path)'."
                }
                Assert-ConfigurationReceiptState -Receipt $written[0] -ProjectRoot $currentPlan.ProjectRoot
            }
        }
    }
    if ($PublicationRefresh) {
        $parameters.Description = 'Publication refresh'
        $parameters.PublicationRefresh = @{
            Configuration = $Plan.Configuration
            SourceIdentity = $Plan.ConfigurationOrigin.Identity
            PackageId = $Plan.PackageId
        }
    }
    Invoke-ProjectConfigurationJournal @parameters
}

function Invoke-ConfigurationTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Plan)

    $ErrorActionPreference = 'Stop'
    Assert-ConfigurationPlanContract $Plan
    if (($Plan.PSObject.Properties['StableExecution'] -and $Plan.StableExecution) -or
        @($Plan.SharedClaims | Where-Object { $_.Receipt.SchemaVersion -eq 5 }).Count) {
        throw 'Stable project plans require the durable installation transaction.'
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

function Invoke-DurableProjectUninstallation {
    param($Plan)

    $root = $Plan.ProjectRoot
    Assert-NoPendingProjectJournal -Root $root
    Invoke-TransactionCheckpoint -Phase 'BeforeStart' -Path $root
    $gitLocation = Get-ProjectJournalGitLocation -Root $root
    if ($Plan.ExcludePath -ne $gitLocation.Exclude -or $Plan.ExcludeRoot -ne $gitLocation.Common) {
        throw 'Git exclude location changed after uninstall planning.'
    }
    if (-not (Test-ProjectInstallationJournalCapability -Plan $Plan)) {
        throw 'Durable project uninstall is not supported on this filesystem layout.'
    }
    $operations = [Collections.Generic.List[object]]::new()
    foreach ($receipt in $Plan.Receipts) {
        Assert-ConfigurationReceiptState -Receipt $receipt -ProjectRoot $root -AllowMissing -SkipPublishedFiles
    }
    foreach ($entry in $Plan.Files.Values) {
        $relative = $entry.Destination
        $path = Join-Path $root $relative
        Assert-UntrackedPlanDestination -Root $root -RelativePath $relative
        $section = $Plan.Sections[$relative]
        $bytes = $null
        $original = @{ Identity = $entry.Identity }
        if ($section) {
            if ((Get-ExistingItem $path).LinkType -eq 'HardLink') {
                throw "Managed section destination must be a regular file without links: $path"
            }
            $original.Hash = Get-JournalHash -Bytes $section.OriginalBytes
            if (-not $section.RemoveDestination) { $bytes = $section.IntendedBytes }
        }
        elseif ($entry.Type -ceq 'SymbolicLink') {
            $original.Type = 'Link'
            $original.Hash = Get-JournalHash -Bytes ([Text.Encoding]::UTF8.GetBytes($entry.State))
        }
        else { $original.Hash = $entry.State.ToUpperInvariant() }
        $operations.Add(@{ Area = 'Project'; Kind = 'File'; RelativePath = $relative
            Original = $original; Bytes = $bytes; Target = $null })
    }
    $prunePaths = @(foreach ($entry in $Plan.Directories) {
        $path = Join-Path $root $entry.Destination
        if (-not (Get-ExistingItem $path)) { continue }
        $operations.Add(@{ Area = 'Project'; Kind = 'Prune'; RelativePath = $entry.Destination
            Original = @{ Identity = $entry.Identity; Hash = Get-JournalHash -Bytes @(); Type = 'Directory' }
            Bytes = $null; Target = $null })
        $path
    })
    if ($Plan.ExcludeChanged) {
        $operations.Add(@{ Area = 'Exclude'; Kind = 'File'
            RelativePath = [IO.Path]::GetRelativePath($gitLocation.Common, $gitLocation.Exclude)
            Original = @{ Identity = $Plan.ExcludeIdentity; Hash = Get-JournalHash -Bytes $Plan.ExcludeOriginalBytes }
            Bytes = $Plan.ExcludeUpdatedBytes; Target = $null })
    }
    foreach ($receipt in $Plan.Receipts) {
        $operations.Add(@{ Area = 'Receipt'; Kind = 'File'; RelativePath = [IO.Path]::GetFileName($receipt.Path)
            Original = @{ Identity = $Plan.ReceiptIdentities[$receipt.Path]; Hash = Get-JournalHash -Bytes $receipt.OriginalBytes }
            Bytes = $null; Target = $null })
    }
    $parameters = @{
        Root = $root; Operations = $operations.ToArray(); Description = 'Uninstall'
        Shared = $Plan.Shared; Context = $Plan
        Checkpoint = { param($Phase, $Path) Invoke-TransactionCheckpoint -Phase $Phase -Path $Path }
        Validate = {
            param($Plan, $ReceiptBackups)

            foreach ($entry in $Plan.Files.Values) {
                Assert-UntrackedPlanDestination -Root $Plan.ProjectRoot -RelativePath $entry.Destination
            }
            $catalog = @(Get-ConfigurationReceiptCatalog -ProjectRoot $Plan.ProjectRoot -TransactionBackups $ReceiptBackups)
            if ($catalog.Count -ne $Plan.RemainingReceipts.Count) { throw 'Receipt catalog changed during uninstall.' }
            foreach ($receipt in $catalog) {
                $original = @($Plan.RemainingReceipts | Where-Object Path -eq $receipt.Path)
                if ($original.Count -ne 1 -or -not (Test-BytesEqual $receipt.OriginalBytes $original[0].OriginalBytes)) {
                    throw "Receipt catalog changed during uninstall: $($receipt.Path)"
                }
                foreach ($entry in $receipt.Files) {
                    if (-not $Plan.SharedDestinations.Contains($entry.Destination)) { continue }
                    $path = Join-Path $Plan.ProjectRoot $entry.Destination
                    if (Get-ExistingItem $path) {
                        Assert-UninstallObject -ProjectRoot $Plan.ProjectRoot -Path $path -Entry $entry
                    }
                }
            }
            if (-not $Plan.ExcludeChanged -and $Plan.ExcludeExisted) {
                Assert-TransactionFile -Path $Plan.ExcludePath -Expected $Plan.ExcludeOriginalBytes
            }
            elseif (-not $Plan.ExcludeExisted -and (Get-ExistingItem $Plan.ExcludePath)) {
                throw 'Git exclude appeared during uninstall.'
            }
            if ($Plan.PatternsToRemove.Count) {
                $otherPatterns = Get-OtherWorktreeExcludePattern -ProjectRoot $Plan.ProjectRoot -CommonGitDirectory $Plan.ExcludeRoot
                foreach ($pattern in $Plan.PatternsToRemove) {
                    if ($otherPatterns.Contains($pattern)) { throw "Git exclude ownership changed during uninstall: $pattern" }
                }
            }
        }
    }
    Invoke-ProjectConfigurationJournal @parameters
    return @($prunePaths | Where-Object { -not (Get-ExistingItem $_) }).Count
}

Export-ModuleMember -Function Invoke-ConfigurationTransaction, Assert-ConfigurationPlanContract,
    Assert-TransactionIgnored,
    Invoke-TransactionCheckpoint, Read-TransactionStream, Assert-TransactionFile,
    Undo-TransactionRecord, Assert-UninstallObject, Test-ProjectInstallationJournalCapability,
    Invoke-DurableProjectInstallation, Invoke-DurableProjectUninstallation,
    Get-PendingProjectJournal, Repair-ProjectInstallation, Assert-NoPendingProjectJournal
