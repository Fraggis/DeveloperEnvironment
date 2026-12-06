#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$ProjectPath,
    [Parameter(Mandatory)][string]$ConfigurationRoot,
    [Parameter(Mandatory)][string]$Configuration
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationSync.psm1')

$parameters = @{
    ProjectPath = $ProjectPath
    ConfigurationRoot = $ConfigurationRoot
    Configuration = $Configuration
}
if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
Invoke-ConfigurationSync @parameters
