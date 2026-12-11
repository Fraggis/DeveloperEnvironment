# DeveloperEnvironment

DeveloperEnvironment is a PowerShell module for installing configuration packages into Git worktrees, synchronizing installed copies with their sources, and safely uninstalling receipt-owned files.

The module manages files declared by configuration packages; it does not contain or publish those packages, clone repositories, edit Git history, or automatically merge conflicting edits. Configuration packages are maintained separately.

## Requirements

- Windows, PowerShell 7.7.1 or later, and Git available on `PATH`.
- A Git worktree for installation, synchronization, and uninstallation.
- Windows Developer Mode or elevated privileges may be needed to create symbolic links.

## Install and import

Make the `DeveloperEnvironment` module directory available beneath a directory listed in `$env:PSModulePath`. For a repository checkout, the checkout itself is the module directory. For a curated local package, see [Development and packaging](Docs/Development.md).

Import by module name, independent of the current working directory:

```powershell
Import-Module DeveloperEnvironment -ErrorAction Stop
```

The module is the only supported public interface. It exports `Install-DEConfiguration`,
`Sync-DEConfiguration`, and `Uninstall-DEConfiguration`. The `DEConfiguration` noun uses a
concise prefix derived from DeveloperEnvironment; each command uses an approved PowerShell verb.
See the [command reference](Docs/CommandReference.md) for the naming rationale.

## Configuration repository

The module does not include or depend on a private configuration repository. Supply any configuration repository you control, or create one with a package directory per configuration. For a glob-based package, put a `manifest.json` at the package root and its source files under `Files`; see the [manifest reference](Docs/ConfigurationManifest.md) for layouts and validation rules. Make the repository available locally and pass its root directory as `ConfigurationRoot`. It does not need to be beside this module or itself be a Git repository. The `-Configuration` value selects the package by its manifest `name`.

## Quick start

Preview and install a package:

```powershell
Install-DEConfiguration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration Example -WhatIf

Install-DEConfiguration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration Example
```

Synchronize one installed configuration bidirectionally, or coordinate synchronization across discovered projects:

```powershell
Sync-DEConfiguration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration Example -WhatIf

Sync-DEConfiguration `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -ProjectSearchPath '<projects-directory>' `
    -Direction ToSource -WhatIf -PassThru
```

Uninstall one configuration, or omit `-Configuration` to uninstall all configurations in the project:

```powershell
Uninstall-DEConfiguration -ProjectPath '<project-directory>' -Configuration Example -WhatIf

Uninstall-DEConfiguration -ProjectPath '<project-directory>' -WhatIf
```

All commands support `-WhatIf` and `-Confirm`. Review previews and conflicts before applying changes.

## Receipts and safety

Installation receipts use schema version 4 only. Unsupported or malformed receipts are rejected without reinterpretation. Receipts record object identity, provider provenance, and configuration-root identity; shared ownership, dependency claims, conflict checks, and transaction rollback are validated before changes. Git exclude entries created by current installations are receipt-backed and removed only after their final owner—including owners in linked worktrees—is uninstalled. See [installation and receipts](Docs/InstallationAndReceipts.md) and [shared ownership](Docs/DependenciesAndSharedOwnership.md).

## Documentation

- [Command reference](Docs/CommandReference.md)
- [Configuration manifest](Docs/ConfigurationManifest.md)
- [Dependencies and shared ownership](Docs/DependenciesAndSharedOwnership.md)
- [Installation, receipts, and uninstall](Docs/InstallationAndReceipts.md)
- [Per-project synchronization](Docs/PerProjectSynchronization.md)
- [Global synchronization](Docs/GlobalSynchronization.md)
- [Receipt format](Docs/ReceiptCompatibility.md)
- [Development and packaging](https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/Development.md)

Use `Get-Help <command> -Full` for installed command help and examples.

## License

Licensed under the [MIT License](LICENSE).
