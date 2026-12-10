<#
.SYNOPSIS
Installs a configuration package into a Git worktree.

.DESCRIPTION
Compatibility script for the DeveloperEnvironment module's Install-Configuration command.
Resolves package dependencies and transactionally installs selected files with receipt-backed
ownership. Installation is not synchronization. Use -WhatIf to preview before execution.

.PARAMETER ProjectPath
Existing directory in the target Git worktree; destinations are relative to the worktree root.

.PARAMETER ConfigurationRoot
Existing directory containing configuration package directories and manifests.

.PARAMETER Configuration
Unique package name declared by a manifest in ConfigurationRoot; matched case-insensitively.

.PARAMETER Force
Allows safe adoption or replacement of unowned regular files; never bypasses ownership or reparse-point checks.

.PARAMETER WhatIf
Previews the resolved installation plan without changing files or receipts.

.PARAMETER Confirm
Prompts before executing the transaction. Use -Confirm:$false to suppress prompts.

.EXAMPLE
& '.\Scripts\Install-Configuration.ps1' `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration LLVM -WhatIf

Previews installation of LLVM and its declared dependencies.

.LINK
https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/InstallationAndReceipts.md
#>
#Requires -Version 7.1
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$ProjectPath,
    [Parameter(Mandatory)][string]$ConfigurationRoot,
    [Parameter(Mandatory)][string]$Configuration,
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -ErrorAction Stop
DeveloperEnvironment\Install-Configuration @PSBoundParameters
