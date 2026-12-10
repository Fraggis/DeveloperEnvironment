#Requires -Version 7.0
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
Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1')

$parameters = @{
    ConfigurationRoot = $ConfigurationRoot
    ProjectSearchPath = $ProjectSearchPath
    ExcludePath = $ExcludePath
    Direction = $Direction
    PassThru = $PassThru
}
if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
Invoke-ConfigurationGlobalSync @parameters
