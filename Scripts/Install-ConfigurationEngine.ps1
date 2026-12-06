#Requires -Version 7.0
# Shared installation implementation.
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

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1')
Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1')

$plan = New-DeveloperEnvironmentPlan -ProjectPath $ProjectPath -InstructionFile $InstructionFile `
    -Destination $Destination -InstallMode $InstallMode -Force:$Force
$parameters = @{ Plan = $plan }
if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
Invoke-ConfigurationPlan @parameters
