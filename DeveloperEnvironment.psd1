@{
    RootModule = 'DeveloperEnvironment.psm1'
    ModuleVersion = '1.0.0'
    GUID = 'a4d66c80-9f4b-4c8d-92a1-0f170e9fcfa7'
    PowerShellVersion = '7.7.1'
    Description = 'Installs manifest-driven configuration packages into Windows Git worktrees, safely synchronizes receipt-owned files with their sources, and uninstalls validated installations.'
    CompatiblePSEditions = @('Core')
    FunctionsToExport = @(
        'Get-DEEngineeringPreflight'
        'Install-DEConfiguration'
        'Sync-DEConfiguration'
        'Uninstall-DEConfiguration'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
    PrivateData = @{
        PSData = @{
            Tags = @('PowerShell', 'Configuration', 'Development', 'Installer', 'Synchronization')
            ProjectUri = 'https://github.com/Fraggis/DeveloperEnvironment'
            LicenseUri = 'https://github.com/Fraggis/DeveloperEnvironment/blob/main/LICENSE'
            ReleaseNotes = 'Module-only public commands for installation, project/global synchronization, and receipt-based uninstall.'
        }
    }
}
