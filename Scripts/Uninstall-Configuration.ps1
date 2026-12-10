<#
.SYNOPSIS
Safely uninstalls one receipt-owned configuration from a Git worktree.

.DESCRIPTION
Compatibility script for the module's Uninstall-Configuration command. Validates receipt ownership,
object state, and filesystem identity before removing unshared files. No package root is required.

.PARAMETER ProjectPath
Existing directory in the target Git worktree.

.PARAMETER Configuration
Configuration name recorded in the receipt; matched case-insensitively.

.PARAMETER WhatIf
Previews removal without changing files, directories, or receipts.

.PARAMETER Confirm
Prompts before executing the uninstall transaction.

.EXAMPLE
& '.\Scripts\Uninstall-Configuration.ps1' `
    -ProjectPath '<project-directory>' -Configuration LLVM -WhatIf

Previews removal while preserving objects claimed by other configurations.

.LINK
https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/InstallationAndReceipts.md
#>
#Requires -Version 7.1
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$ProjectPath,
    [Parameter(Mandatory)][string]$Configuration
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -ErrorAction Stop
DeveloperEnvironment\Uninstall-Configuration @PSBoundParameters
