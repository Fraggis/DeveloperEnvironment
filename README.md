# DeveloperEnvironment

DeveloperEnvironment is a PowerShell module for installing configuration packages into Git worktrees, synchronizing installed copies with their sources, and safely uninstalling receipt-owned files.

It manages files declared by configuration packages. It does not contain those packages, clone or publish them, edit Git history, or automatically merge conflicting edits. Configuration packages are maintained in separate repositories from this installer.

## Requirements and support

- Windows, PowerShell 7.1 or later, and Git available on `PATH`. PowerShell 7.1 is required for the .NET 5 cryptographic and hexadecimal APIs used by the implementation.
- Installation and synchronization require a Git worktree and reliable filesystem object identities. The implementation currently rejects these operations on non-Windows systems.
- Symbolic-link creation may require Windows Developer Mode or elevated privileges. Link-managed files are not supported by either synchronization command.

## Import and quick start

Clone this repository and import the manifest. Import works independently of the caller's current directory:

```powershell
Import-Module '.\DeveloperEnvironment.psd1'
```

For regular use, place the repository (or a Gallery installation in the future) in a module directory named `DeveloperEnvironment` on `PSModulePath`, then import it with `Import-Module DeveloperEnvironment`.

Preview and install a package:

```powershell
Install-Configuration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration 'LLVM' -WhatIf

Install-Configuration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration 'LLVM'
```

Then synchronize that installation in either direction, or coordinate all installations from the root:

```powershell
Sync-Configuration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration 'LLVM' -WhatIf

Sync-AllConfigurations `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -ProjectSearchPath '<projects-directory>' -Direction ToSource -WhatIf -PassThru
```

Remove the selected configuration when it is no longer needed:

```powershell
Uninstall-Configuration `
    -ProjectPath '<project-directory>' `
    -Configuration 'LLVM' -WhatIf
```

`-WhatIf` previews changes and `-Confirm` controls execution through standard PowerShell confirmation. Review the output before omitting `-WhatIf`.

## Configuration packages

Configuration packages are maintained separately from this module. Pass the directory containing package subdirectories as `ConfigurationRoot`. A package is selected by the `name` in its manifest, not by its directory name. Glob packages put their sources under `Files`; legacy packages may declare explicit source-to-destination mappings. Packages can depend on other packages in the same root. Compatible claims for identical destinations are shared; conflicts do not silently override one another. See the [manifest schema and package example](Docs/ConfigurationManifest.md) for field and path rules, and the [dependency and shared-ownership guide](Docs/DependenciesAndSharedOwnership.md) for package resolution and ownership.

## Documentation

- [Command reference](Docs/CommandReference.md)
- [Configuration manifest schema and paths](Docs/ConfigurationManifest.md)
- [Dependencies and shared ownership](Docs/DependenciesAndSharedOwnership.md)
- [Installation, receipts, and uninstall safety](Docs/InstallationAndReceipts.md)
- [Per-project synchronization](Docs/PerProjectSynchronization.md)
- [Global synchronization](Docs/GlobalSynchronization.md)
- [Receipt compatibility](Docs/ReceiptCompatibility.md)
- [Development and testing](https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/Development.md)

Use `Get-Help <command>`, `Get-Help <command> -Detailed`, `Get-Help <command> -Full`, and `Get-Help <command> -Examples` for installed command help.

## Compatibility scripts

The scripts in `Scripts` remain as thin compatibility entry points. They import this module and forward their parameters to the corresponding public command; the module commands are the supported API. For example:

```powershell
& '<projects-directory>\DeveloperEnvironment\Scripts\Install-Configuration.ps1' `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration LLVM -WhatIf
```

Each script has help available with `Get-Help .\Scripts\Install-Configuration.ps1 -Full` (use the corresponding path for other wrappers).

The other wrappers forward the equivalent public commands:

```powershell
& '.\Scripts\Sync-Configuration.ps1' `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' -Configuration LLVM -WhatIf

& '.\Scripts\Sync-AllConfigurations.ps1' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -ProjectSearchPath '<projects-directory>' -Direction ToDestinations -WhatIf -PassThru

& '.\Scripts\Uninstall-Configuration.ps1' `
    -ProjectPath '<project-directory>' -Configuration LLVM -WhatIf
```

Receipt versions 2, 3, and 4 are supported. Version 2 has no provider provenance, and versions 2 and 3 cannot establish configuration-root origin for global synchronization. See [receipt compatibility](Docs/ReceiptCompatibility.md).

## Local packaging

From a repository checkout, build a curated package without publishing it:

```powershell
.\Build\Build-ModulePackage.ps1 -OutputDirectory '<output-directory>'
Import-Module '<output-directory>\DeveloperEnvironment\DeveloperEnvironment.psd1'
```

The staging script includes module runtime files, wrappers, the README, and user documentation, while excluding tests, repository metadata, and development-only documentation. See [development and testing](https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/Development.md) for validation steps.

## Packaging status

The repository root is the `DeveloperEnvironment` module directory and contains the manifest and root module expected by PowerShell module tooling. Nothing is published by this repository workflow. The manifest omits author, company, and license metadata because those decisions are not recorded in the repository. The module is not published to the PowerShell Gallery.
