# DeveloperEnvironment

DeveloperEnvironment installs development configuration packages into a target Git worktree. It contains the PowerShell installer and its safety/transaction infrastructure; it does not contain configuration packages.

## Separate repositories

Configuration packages are maintained separately from this installer, for example in `your configuration repository`. Supply the root directory containing packages when installing. That directory can be anywhere, does not need to be a Git repository, and is not inferred from the installer's location.

Each package is a child directory of the configuration root. A package is discovered by `manifest.json` or `configuration.json`; the manifest's `name` selects it. Glob-based packages place source files under `Files/`; their relative paths become destinations in the target project Git worktree. Existing explicit `files` mappings remain supported. Multiple packages can share one configuration root. See [the manifest reference](Docs/ConfigurationManifest.md) for the schema and path rules.

For example, `LLVM/manifest.json` can select files from `LLVM/Files/`:

```json
{
  "name": "LLVM",
  "description": "LLVM development environment configuration",
  "include": ["**/*"],
  "exclude": ["**/*.bak", "**/*.tmp"],
  "links": [".vscode/*.json", ".github/instructions/**/*.md"]
}
```

`include` defaults to `["**/*"]` when omitted. `exclude` takes precedence over `links`, which takes precedence over copying; links also select files outside `include`. Matching is case-insensitive against the entire relative path, using `/`: `*` and `?` match within a path component, and a whole-component `**` matches zero or more directories, so `**/*` includes root files. `-WhatIf` reports the concrete operations. Links refer back to the configuration repository, which must remain available at the same location.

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

Remove `-WhatIf` to execute the installation. `-Confirm` can be used to approve or refuse the transaction interactively. `-Force` transfers management of an identical unowned regular copy to the installer without replacing it, or authorizes safe replacement of a different, unowned regular file with a temporary backup. It does not bypass ownership checks or allow replacing a symbolic link or other reparse point. Previews label their summary as planned and do not change files, receipts, backups, or Git exclusions.

The public parameters are:

| Parameter | Meaning |
|---|---|
| `ProjectPath` | Target Git worktree or a directory within it. Installation paths are rooted at that worktree. |
| `ConfigurationRoot` | External directory containing package directories and their manifests. |
| `Configuration` | Package name as declared in its manifest (matched without regard to case). |
| `Force` | Adopt an identical unowned regular copy or authorize safe replacement of a different unowned regular file. |
| `WhatIf` | Build and display a read-only installation preview. |

## Safety and ownership

Planning validates package manifests and destination paths before making changes. Existing symlinks are never overwritten or adopted. Identical pre-existing copies remain unclaimed unless `-Force` adopts them: adoption transfers management responsibility, not just content equality, and records the existing object's identity and expected content in the receipt. Subsequent updates use receipt-backed validation. Arbitrary existing files are not treated as installer-owned. Versioned receipts record owned files, their state and filesystem identity, and installer-created directories. Externally modified or replaced managed objects cause a conflict, including when `-Force` is supplied.

Each selected file receives a concise action and ownership status, followed by installation and resulting ownership counts for the selected files. Replacements count as updates. Counts in a `-WhatIf` summary describe planned outcomes rather than completed changes.

Installation changes, Git's local exclude entries, and receipts are executed as a transaction. The installer keeps backups until commit, verifies object identities and file contents, and rolls back handled failures. If rollback cannot complete, the error reports the remaining failures. Process interruption and concurrent filesystem changes are not recovered automatically; inspect any reported backup or conflict before retrying.

Receipts are stored in the target worktree's Git directory, not in the configuration root. Linked worktrees use their corresponding Git metadata. The installer does not clone, fetch, publish, or update configuration packages.

## Documentation and tests

The [configuration manifest reference](Docs/ConfigurationManifest.md) describes the package layout, manifest fields, path rules, and installation behavior. Regression tests and reusable temporary Git/package fixtures are in [Tests](Tests/).

Run the suite from the repository root with Pester 6.2 or later in the 6.x series:

```powershell
Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion 6.99.99
Invoke-Pester -Path .\Tests -Output Detailed
```
