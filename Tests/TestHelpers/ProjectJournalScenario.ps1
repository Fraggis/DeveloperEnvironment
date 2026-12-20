#Requires -Version 7.7.1
param(
    [string]$ModulePath,
    [string]$Project,
    [string]$Packages,
    [string]$ProfileRoot,
    [string]$Phase,
    [ValidateSet('Install','Uninstall','Sync')][string]$Action = 'Install',
    [switch]$Force,
    [switch]$WhatIf,
    [switch]$ConfirmRecovery,
    [switch]$Legacy
)

$ErrorActionPreference = 'Stop'
$env:USERPROFILE = Join-Path $ProfileRoot 'profile'
$env:LOCALAPPDATA = Join-Path $ProfileRoot 'local'
$env:DE_TEST_PROJECT_CHECKPOINT = $Phase
Import-Module -Name $ModulePath -Force
$execution = Get-Module ConfigurationExecution -All | Select-Object -First 1
& $execution {
    param([bool]$UseLegacy)
    if ($UseLegacy) {
        Set-Item Function:script:Test-JournalVolume -Value { $false }
    }
    Set-Item Function:script:Invoke-TransactionCheckpoint -Value {
        param([string]$Phase, [string]$Path)
        if ($env:DE_TEST_PROJECT_CHECKPOINT -ceq $Phase) {
            [Console]::Out.WriteLine("Interrupted $Phase at $Path")
            [Console]::Out.Flush()
            [Diagnostics.Process]::GetCurrentProcess().Kill()
        }
    }
} ([bool]$Legacy)
switch ($Action) {
    'Install' {
        Install-DEConfiguration -ProjectPath $Project -ConfigurationRoot $Packages -Configuration Example -Force:$Force -WhatIf:$WhatIf -Confirm:$ConfirmRecovery
    }
    'Uninstall' { Uninstall-DEConfiguration -ProjectPath $Project -Configuration Example -WhatIf:$WhatIf -Confirm:$ConfirmRecovery }
    'Sync' {
        Sync-DEConfiguration -ProjectPath $Project -ConfigurationRoot $Packages -Configuration Example -WhatIf:$WhatIf -Confirm:$ConfirmRecovery
    }
}
