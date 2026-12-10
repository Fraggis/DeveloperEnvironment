<#
.SYNOPSIS
Synchronizes receipt-owned configuration files with their package sources.

.DESCRIPTION
Compatibility script for the module's bidirectional Sync-Configuration command. Only eligible
regular copies owned by the selected receipt are synchronized; conflicts are preserved and
reported rather than merged automatically.

.PARAMETER ProjectPath
Existing directory in the target Git worktree.

.PARAMETER ConfigurationRoot
Existing configuration root from which the selected installation was made.

.PARAMETER Configuration
Configuration name recorded by the receipt; matched case-insensitively.

.PARAMETER WhatIf
Reports the complete synchronization plan without changing files or receipts.

.PARAMETER Confirm
Prompts before executing synchronization. Use -Confirm:$false to suppress prompts.

.EXAMPLE
& '.\Scripts\Sync-Configuration.ps1' `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration LLVM -WhatIf

Previews changes in either direction for the selected installation.

.LINK
https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/PerProjectSynchronization.md
#>
#Requires -Version 7.1
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$ProjectPath,
    [Parameter(Mandatory)][string]$ConfigurationRoot,
    [Parameter(Mandatory)][string]$Configuration
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -ErrorAction Stop
DeveloperEnvironment\Sync-Configuration @PSBoundParameters
