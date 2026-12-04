#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [string]$ProjectPath,

    [Parameter(Mandatory)]
    [string]$InstructionFile,

    [Parameter(Mandatory)]
    [string]$Destination,

    [ValidateSet('Copy', 'SymbolicLink')]
    [string]$InstallMode = 'Copy',

    [switch]$Force
)

& (Join-Path $PSScriptRoot 'Install-ConfigurationEngine.ps1') @PSBoundParameters
