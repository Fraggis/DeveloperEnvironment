#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$ProjectPath,
    [Parameter(Mandatory)][string]$ConfigurationRoot,
    [Parameter(Mandatory)][string]$Configuration,
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationPlan.psm1')
Import-Module (Join-Path $PSScriptRoot '..\Modules\ConfigurationExecution.psm1')

$plan = New-ConfigurationPlan -ProjectPath $ProjectPath -ConfigurationRoot $ConfigurationRoot `
    -Configuration $Configuration -Force:$Force
$parameters = @{ Plan = $plan }
if ($PSBoundParameters.ContainsKey('WhatIf')) { $parameters.WhatIf = $PSBoundParameters.WhatIf }
if ($PSBoundParameters.ContainsKey('Confirm')) { $parameters.Confirm = $PSBoundParameters.Confirm }
Invoke-ConfigurationPlan @parameters
