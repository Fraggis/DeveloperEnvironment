#Requires -Version 7.7.1
param(
    [string]$Root,
    [string]$Id,
    [string]$StopAt,
    [string]$ThrowAt,
    [ValidateSet('Apply', 'Recover')][string]$Action,
    [ValidateSet('Project', 'User')][string]$Scope = 'Project',
    [string]$LocalAppDataPath
)

$ErrorActionPreference = 'Stop'
$repository = Join-Path $PSScriptRoot '..\..'
$receiptModule = Import-Module (Join-Path $repository 'Modules\ConfigurationReceipt.psm1') -PassThru
$journalScript = Join-Path $repository 'Scripts\ConfigurationTransactionJournal.ps1'
& $receiptModule {
    param($journalScript, $Root, $Id, $Fault, $Action, $Scope, $LocalAppDataPath)

    . $journalScript
    $checkpoint = {
        param($Phase)
        if ($Phase -eq $Fault.ThrowAt) { throw "Injected failure at $Phase" }
        if ($Phase -eq $Fault.StopAt) {
            # Flush directly: the child cannot return through the PowerShell host.
            [Console]::Out.WriteLine("Interrupted $Phase")
            [Console]::Out.Flush()
            # Kill rather than throw: no catch/finally in the executor should run.
            [Diagnostics.Process]::GetCurrentProcess().Kill()
        }
    }
    $arguments = @{ Scope = $Scope; Root = $Root; Id = $Id; Checkpoint = $checkpoint }
    if ($LocalAppDataPath) { $arguments.LocalAppDataPath = $LocalAppDataPath }
    if ($Action -eq 'Recover') {
        Repair-ConfigurationJournal @arguments
        return
    }

    $location = Get-ConfigurationJournalLocation -Scope $Scope -Root $Root -LocalAppDataPath $LocalAppDataPath
    $arguments.Operations = @(
        @{ Kind = 'File'; RelativePath = 'replace.txt'; Original = Get-JournalFileState -Path (Join-Path $Root 'replace.txt')
            Bytes = [Text.Encoding]::UTF8.GetBytes('new file') }
        @{ Kind = 'File'; RelativePath = 'create.txt'; Original = $null; Bytes = [byte[]]@() }
        @{ Kind = 'File'; RelativePath = 'remove.txt'; Original = Get-JournalFileState -Path (Join-Path $Root 'remove.txt'); Bytes = $null }
        @{ Kind = 'Receipt'; RelativePath = 'package.json'; Original = Get-JournalFileState -Path (Join-Path $location.Receipts 'package.json')
            Bytes = [Text.Encoding]::UTF8.GetBytes('{"state":"new"}') }
    )
    Invoke-ConfigurationJournal @arguments
} $journalScript $Root $Id @{ StopAt = $StopAt; ThrowAt = $ThrowAt } $Action $Scope $LocalAppDataPath
