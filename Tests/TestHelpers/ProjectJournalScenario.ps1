#Requires -Version 7.7.1
param(
    [string]$ModulePath,
    [string]$Project,
    [string]$Packages,
    [string]$ProfileRoot,
    [string]$Phase,
    [string]$Configuration = 'Example',
    [ValidateSet('Install','Uninstall','Sync')][string]$Action = 'Install',
    [switch]$Force,
    [string]$Publish,
    [switch]$WhatIf,
    [switch]$ConfirmRecovery,
    [switch]$Legacy,
    [switch]$FailInsteadOfInterrupt
)

$ErrorActionPreference = 'Stop'
$env:USERPROFILE = Join-Path $ProfileRoot 'profile'
$env:LOCALAPPDATA = Join-Path $ProfileRoot 'local'
$env:DE_TEST_PROJECT_CHECKPOINT = $Phase
Import-Module -Name $ModulePath -Force
$execution = Get-Module ConfigurationExecution -All | Select-Object -First 1
& $execution {
    param([bool]$UseLegacy, [bool]$Fail)
    if ($UseLegacy) {
        Set-Item Function:script:Test-JournalVolume -Value { $false }
    }
    $script:failAtProjectCheckpoint = $Fail
    Set-Item Function:script:Invoke-TransactionCheckpoint -Value {
        param([string]$Phase, [string]$Path)
        if ($env:DE_TEST_PROJECT_CHECKPOINT -ceq $Phase) {
            if ($script:failAtProjectCheckpoint) { throw "Injected failure at $Phase ($Path)" }
            [Console]::Out.WriteLine("Interrupted $Phase at $Path")
            [Console]::Out.Flush()
            [Diagnostics.Process]::GetCurrentProcess().Kill()
        }
    }
} ([bool]$Legacy) ([bool]$FailInsteadOfInterrupt)
switch ($Action) {
    'Install' {
        $publication = if ($Publish) { @{ Publish = $Publish } } else { @{} }
        Install-DEConfiguration -ProjectPath $Project -ConfigurationRoot $Packages -Configuration $Configuration @publication -Force:$Force -WhatIf:$WhatIf -Confirm:$ConfirmRecovery
    }
    'Uninstall' {
        $selection = if ($Configuration -eq '*') { @{} } else { @{ Configuration = $Configuration } }
        Uninstall-DEConfiguration -ProjectPath $Project @selection -WhatIf:$WhatIf -Confirm:$ConfirmRecovery
    }
    'Sync' {
        $publication = if ($Publish) { @{ Direction = 'ToDestinations' } } else { @{} }
        Sync-DEConfiguration -ProjectPath $Project -ConfigurationRoot $Packages -Configuration $Configuration @publication -WhatIf:$WhatIf -Confirm:$ConfirmRecovery
    }
}
