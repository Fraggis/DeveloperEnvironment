#Requires -Version 7.0
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Scripts\InstallerSafety.ps1')
Import-Module (Join-Path $PSScriptRoot 'ConfigurationPlan.psm1')
$script:committedBackupCleanup = @{}

function Invoke-TransactionCheckpoint {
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

function Get-TransactionDirectoryEntries {
    param([string]$Path)

    return @(
        Get-ChildItem -LiteralPath $Path -Force |
            Sort-Object Name |
            ForEach-Object { "$($_.Name)`0$([int]$_.Attributes)" }
    ) -join "`n"
}

function Write-AgentInstructionResult {
    param($Plan)

    $entry = $Plan.Entries[0]
    Write-Host ''
    Write-Host 'Installation check completed.' -ForegroundColor Green
    Write-Host "Source:      $($entry.SourcePath)"
    Write-Host "Destination: $($entry.DestinationPath)"
    Write-Host "Git exclude: $(ConvertTo-GitExcludePattern $entry.RelativePath)"
}

function Remove-CommittedInstallationBackup {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)][guid]$Token)

    $ErrorActionPreference = 'Stop'
    $key = $Token.ToString('N')
    if (-not $script:committedBackupCleanup.ContainsKey($key)) {
        throw 'Unknown cleanup token. Backups without a confirmed commit must be inspected manually.'
    }
    $cleanup = $script:committedBackupCleanup[$key]
    Assert-SafeDestinationParent -RepositoryRoot $cleanup.ProjectRoot -Path $cleanup.DestinationPath
    Assert-TransactionFile -Path $cleanup.BackupPath -Expected $cleanup.Original
    if ($cleanup.InstallMode -eq 'Copy') {
        Assert-TransactionFile -Path $cleanup.DestinationPath -Expected $cleanup.InstalledBytes
    }
    else {
        Assert-TransactionLink -Path $cleanup.DestinationPath -Target $cleanup.SourcePath
    }
    if (-not $PSCmdlet.ShouldProcess($cleanup.BackupPath, 'Remove committed installation backup')) { return }
    Assert-SafeDestinationParent -RepositoryRoot $cleanup.ProjectRoot -Path $cleanup.DestinationPath
    Assert-TransactionFile -Path $cleanup.BackupPath -Expected $cleanup.Original
    if ($cleanup.InstallMode -eq 'Copy') {
        Assert-TransactionFile -Path $cleanup.DestinationPath -Expected $cleanup.InstalledBytes
    }
    else {
        Assert-TransactionLink -Path $cleanup.DestinationPath -Target $cleanup.SourcePath
    }
    [IO.File]::Delete($cleanup.BackupPath)
    $script:committedBackupCleanup.Remove($key)
}

function Undo-TransactionRecord {
    param($Record, [string]$ProjectRoot)

    Invoke-TransactionCheckpoint -Phase 'BeforeRollback' -Path $Record.Path
    switch ($Record.Kind) {
        'DirectoryMetadata' {
            if (Test-PathIsWithinDirectory -ParentPath $ProjectRoot -ChildPath $Record.Path) {
                Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            }
            $item = Get-ExistingItem $Record.Path
            if ($null -eq $item -or -not $item.PSIsContainer -or
                ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                (Get-TransactionDirectoryEntries $Record.Path) -cne $Record.Entries) {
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
            Remove-Item -LiteralPath $Record.Path -Force -Confirm:$false -WhatIf:$false
        }
        'Backup' {
            Assert-SafeDestinationParent -RepositoryRoot $ProjectRoot -Path $Record.Path
            if ($null -ne (Get-ExistingItem $Record.Path)) {
                throw "Destination occupied; refusing to restore backup: $($Record.Path)"
            }
            Assert-TransactionFile -Path $Record.BackupPath -Expected $Record.Original
            [IO.File]::Move($Record.BackupPath, $Record.Path)
            Assert-TransactionFile -Path $Record.Path -Expected $Record.Original
        }
        'Exclude' {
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

function Invoke-ConfigurationPlan {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param([Parameter(Mandatory)]$Plan)

    $ErrorActionPreference = 'Stop'
    $legacy = $null -ne $Plan.PSObject.Properties['Kind'] -and $Plan.Kind -eq 'AgentInstruction'
    if ($legacy) {
        $current = New-AgentInstructionPlan -ProjectPath $Plan.ProjectRoot -InstructionFile $Plan.InstructionFile `
            -Destination $Plan.Destination -InstallMode $Plan.InstallMode -Force:$Plan.Force
    }
    else {
        $current = New-ConfigurationPlan -ProjectPath $Plan.ProjectRoot -RepositoryRoot $Plan.RepositoryRoot `
            -Configuration $Plan.Configuration -Force:$Plan.Force
    }
    if (($Plan | ConvertTo-Json -Depth 20 -Compress) -cne
        ($current | ConvertTo-Json -Depth 20 -Compress)) {
        throw 'Configuration plan is stale or has been modified; create a new plan.'
    }
    $Plan = $current

    Write-Host "Configuration: $($Plan.Configuration)"
    foreach ($directory in $Plan.Directories) { Write-Host "Create directory: $directory" }
    foreach ($directory in $Plan.ExcludeDirectories) { Write-Host "Create Git directory: $directory" }
    foreach ($entry in $Plan.Entries) {
        Write-Host "$($entry.Action) [$($entry.InstallMode)]: $($entry.SourcePath) -> $($entry.DestinationPath)"
        if ($entry.Action -in @('ReplaceCopy', 'ReplaceWithSymbolicLink')) {
            Write-Host "  Existing regular file will be moved to a temporary sibling backup."
        }
    }
    foreach ($pattern in $Plan.NewExcludePatterns) {
        if ($legacy) { Write-Host "Add exclusion $pattern to $($Plan.ExcludePath)" }
        else { Write-Host "Add Git exclusion: $pattern -> $($Plan.ExcludePath)" }
    }
    $hasChanges = @($Plan.Entries | Where-Object Action -ne 'Unchanged').Count -gt 0 -or
        $Plan.NewExcludePatterns.Count -gt 0
    if (-not $hasChanges) {
        Assert-TransactionIgnored $Plan
        if ($legacy) { Write-AgentInstructionResult $Plan }
        return
    }
    if (-not $PSCmdlet.ShouldProcess($Plan.ProjectRoot, "Install configuration $($Plan.Configuration)")) {
        if ($legacy) { Write-Host 'Installation preview or cancellation completed; no changes were made.' }
        return
    }

    $journal = [Collections.Generic.List[object]]::new()
    try {
        Invoke-TransactionCheckpoint -Phase 'BeforeStart' -Path $Plan.ProjectRoot
        $excludeRecord = $null
        if ($Plan.NewExcludePatterns.Count -gt 0 -and $Plan.ExcludeExisted) {
            Assert-TransactionFile -Path $Plan.ExcludePath -Expected $Plan.ExcludeOriginalBytes
            $lastWrite = [IO.File]::GetLastWriteTimeUtc($Plan.ExcludePath)
            $stream = [IO.File]::Open($Plan.ExcludePath, [IO.FileMode]::Open,
                [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $excludeRecord = [pscustomobject]@{
                Kind = 'Exclude'; Path = $Plan.ExcludePath; Stream = $stream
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
            if ($entry.Action -ne 'Unchanged') {
                $null = $parents.Add((Split-Path -Parent $entry.DestinationPath))
            }
        }
        if ($Plan.NewExcludePatterns.Count -gt 0) {
            $null = $parents.Add((Split-Path -Parent $Plan.ExcludePath))
        }
        foreach ($parent in @($parents | Sort-Object)) {
            $item = Get-ExistingItem $parent
            if ($null -eq $item) { continue }
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Transaction parent is not a regular directory: $parent"
            }
            $children = Get-TransactionDirectoryEntries $parent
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
            $record = [pscustomobject]@{ Kind = 'Directory'; Path = $directory; Completed = $false }
            $journal.Add($record)
            New-Item -ItemType Directory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
            $record.Completed = $true
            Invoke-TransactionCheckpoint -Phase 'AfterDirectory' -Path $directory
        }

        foreach ($entry in $Plan.Entries) {
            Assert-SafeDestinationParent -RepositoryRoot $Plan.ProjectRoot -Path $entry.DestinationPath
            if (-not (Test-BytesEqual ([IO.File]::ReadAllBytes($entry.SourcePath)) $entry.SourceBytes)) {
                throw "Source changed after planning: $($entry.SourcePath)"
            }
            if ($entry.Action -eq 'Unchanged') {
                if ($entry.InstallMode -eq 'Copy') {
                    Assert-TransactionFile -Path $entry.DestinationPath -Expected $entry.SourceBytes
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
                $journal.Add([pscustomobject]@{
                        Kind = 'Backup'; Path = $entry.DestinationPath
                        BackupPath = $backup; Original = $entry.OriginalBytes
                    })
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
                    Stream = $stream; Expected = $entry.SourceBytes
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
                    Target = $entry.SourcePath; Completed = $false
                }
                $journal.Add($record)
                New-Item -ItemType SymbolicLink -Path $entry.DestinationPath -Target $entry.SourcePath `
                    -Confirm:$false -WhatIf:$false | Out-Null
                $record.Completed = $true
                Assert-TransactionLink -Path $entry.DestinationPath -Target $entry.SourcePath
                Invoke-TransactionCheckpoint -Phase 'AfterLink' -Path $entry.DestinationPath
            }
        }

        if ($Plan.NewExcludePatterns.Count -gt 0) {
            foreach ($directory in $Plan.ExcludeDirectories) {
                Invoke-TransactionCheckpoint -Phase 'BeforeDirectory' -Path $directory
                if ($null -ne (Get-ExistingItem $directory)) { throw "Directory appeared after planning: $directory" }
                $null = Get-MissingDirectory (Split-Path -Parent $directory)
                $record = [pscustomobject]@{ Kind = 'Directory'; Path = $directory; Completed = $false }
                $journal.Add($record)
                New-Item -ItemType Directory -Path $directory -Confirm:$false -WhatIf:$false | Out-Null
                $record.Completed = $true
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
                    Kind = 'Exclude'; Path = $Plan.ExcludePath; Stream = $stream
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
            $prefix = if ($Plan.ExcludeOriginalBytes.Length -gt 0 -and
                $Plan.ExcludeOriginalBytes[-1] -ne [byte][char]"`n") { "`n" } else { '' }
            $append = [Text.UTF8Encoding]::new($false, $true).GetBytes(
                $prefix + ($Plan.NewExcludePatterns -join "`n") + "`n"
            )
            $stream.Position = $stream.Length
            $firstLength = [int][Math]::Floor($append.Length / 2)
            $record.Modified = $true
            $stream.Write($append, 0, $firstLength)
            Invoke-TransactionCheckpoint -Phase 'DuringExclude' -Path $Plan.ExcludePath
            $stream.Write($append, $firstLength, $append.Length - $firstLength)
            $stream.Flush()
            $record.Expected = [byte[]]($Plan.ExcludeOriginalBytes + $append)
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
        Assert-TransactionIgnored $Plan
        foreach ($record in $journal) {
            if ($record.Kind -eq 'CreatedFile' -and $null -ne $record.Stream) {
                try { $record.Stream.Dispose() }
                finally { $record.Stream = $null }
            }
        }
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
    foreach ($record in $journal) {
        if ($record.Kind -eq 'Backup') {
            try {
                Invoke-TransactionCheckpoint -Phase 'BeforeBackupCleanup' -Path $record.BackupPath
                Assert-TransactionFile -Path $record.BackupPath -Expected $record.Original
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
                $entry = @($Plan.Entries | Where-Object DestinationPath -eq $record.Path)[0]
                $token = [guid]::NewGuid()
                $script:committedBackupCleanup[$token.ToString('N')] = [pscustomobject]@{
                    ProjectRoot = $Plan.ProjectRoot; BackupPath = $record.BackupPath
                    DestinationPath = $record.Path; Original = $record.Original
                    InstallMode = $entry.InstallMode; InstalledBytes = $entry.SourceBytes
                    SourcePath = $entry.SourcePath
                }
                Write-Warning "Installation committed, but backup cleanup failed at '$($record.BackupPath)': $($_.Exception.Message) In this PowerShell session, import '$PSCommandPath' and retry with Remove-CommittedInstallationBackup -Token $token; after restarting, inspect the backup manually." -WarningAction Continue
            }
        }
    }
    if ($legacy) { Write-AgentInstructionResult $Plan }
}

Export-ModuleMember -Function Invoke-ConfigurationPlan, Remove-CommittedInstallationBackup
