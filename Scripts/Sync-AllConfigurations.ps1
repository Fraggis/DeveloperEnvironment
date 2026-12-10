<#
.SYNOPSIS
Synchronizes all discovered installations from one configuration root.

.DESCRIPTION
Compatibility script for the module's Sync-AllConfigurations command. Discovers receipt-bearing
Git worktrees and coordinates the selected direction in one operation. ToSource collects destination
edits, ToDestinations distributes source changes to unmodified destinations, and All does both in
that order. Any blocking conflict prevents mutation.

.PARAMETER ConfigurationRoot
Existing configuration root whose packages and installations are synchronized.

.PARAMETER ProjectSearchPath
One or more existing directories searched recursively for Git worktrees.

.PARAMETER ExcludePath
Optional directories below a search root to omit from discovery.

.PARAMETER Direction
ToSource, ToDestinations, or All; defaults to ToSource.

.PARAMETER PassThru
Returns the structured discovery, plan, conflict, and result object.

.PARAMETER WhatIf
Plans without mutation; conflicts still raise a blocking error.

.PARAMETER Confirm
Prompts before executing the coordinated transaction.

.EXAMPLE
& '.\Scripts\Sync-AllConfigurations.ps1' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -ProjectSearchPath '<projects-directory>' -Direction ToSource -WhatIf -PassThru

Previews collecting edits from all discovered installations.

.LINK
https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/GlobalSynchronization.md
#>
#Requires -Version 7.1
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$ConfigurationRoot,
    [Parameter(Mandatory)][string[]]$ProjectSearchPath,
    [string[]]$ExcludePath = @(),
    [ValidateSet('ToSource', 'ToDestinations', 'All')][string]$Direction = 'ToSource',
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\DeveloperEnvironment.psd1') -ErrorAction Stop
DeveloperEnvironment\Sync-AllConfigurations @PSBoundParameters
