# DeveloperEnvironment

DeveloperEnvironment installs development configuration packages into a target Git worktree. It contains the PowerShell installer and its safety/transaction infrastructure; it does not contain configuration packages.

## Separate repositories

Configuration packages are maintained separately from this installer, for example in `your configuration repository`. Supply the root directory containing packages when installing. That directory can be anywhere, does not need to be a Git repository, and is not inferred from the installer's location.

Each package is a child directory of the configuration root. A package is discovered by its `configuration.json` manifest; the manifest's `name` selects it. Package files are resolved relative to that package directory, while installation destinations are relative to the target project Git worktree. Multiple packages can share one configuration root. See [the manifest reference](Docs/ConfigurationManifest.md) for the schema and path rules.

## Preview and install

Requirements: PowerShell 7 or later, Windows, Git, and a filesystem that provides usable file identities for receipts.

Preview the operations first:

```powershell
.\Scripts\Install-Configuration.ps1 `
    -ProjectPath "<project-directory>" `
    -ConfigurationRoot "<configuration-repository-directory>" `
    -Configuration "LLVM" `
    -WhatIf
```

Remove `-WhatIf` to execute the installation. `-Confirm` can be used to approve or refuse the transaction interactively. `-Force` authorizes replacing a different, unowned regular file; it does not bypass ownership checks or allow replacing a symbolic link or other reparse point.

The public parameters are:

| Parameter | Meaning |
|---|---|
| `ProjectPath` | Target Git worktree or a directory within it. Installation paths are rooted at that worktree. |
| `ConfigurationRoot` | External directory containing package directories and their manifests. |
| `Configuration` | Package name as declared in its manifest (matched without regard to case). |
| `Force` | Authorize a replacement of an existing different, unowned regular file. |
| `WhatIf` | Build and display a read-only installation preview. |

## Safety and ownership

Planning validates package manifests and destination paths before making changes. Existing symlinks are never overwritten. Identical pre-existing files are left unclaimed; arbitrary existing files are not treated as installer-owned. Versioned receipts record owned files, their state and filesystem identity, and installer-created directories. Modified or replaced managed objects cause a conflict, including when `-Force` is supplied.

Installation changes, Git's local exclude entries, and receipts are executed as a transaction. The installer keeps backups until commit, verifies object identities and file contents, and rolls back handled failures. If rollback cannot complete, the error reports the remaining failures. Process interruption and concurrent filesystem changes are not recovered automatically; inspect any reported backup or conflict before retrying.

Receipts are stored in the target worktree's Git directory, not in the configuration root. Linked worktrees use their corresponding Git metadata. The installer does not clone, fetch, publish, or update configuration packages.

## Documentation and tests

The [configuration manifest reference](Docs/ConfigurationManifest.md) describes the package layout, manifest fields, path rules, and installation behavior. Regression tests and reusable temporary Git/package fixtures are in [Tests](Tests/).

Run the suite from the repository root with Pester 6.2 or later in the 6.x series:

```powershell
Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion 6.99.99
Invoke-Pester -Path .\Tests -Output Detailed
```
