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

## Local package dependencies

Select only the package the user needs; its manifest can declare other packages from the same `ConfigurationRoot`. Package references use the dependency manifest's `name`, matched case-insensitively, not its directory name. Resolution is recursive, detects missing packages and cycles, and produces one combined plan before any project changes.

`dependencies` is optional. Omitting `files` consumes every file declared by the dependency manifest; providing `files` selects exact declared source paths relative to that package root. The selection is not a glob and cannot introduce undeclared files. Legacy mapping sources are relative to the package root; glob package sources live under `Files/`, so a glob file is selected as `Files/<path>`. An empty selection is allowed.

For example, `OpenSource/configuration.json` provides shared instructions:

```json
{
  "schemaVersion": 1,
  "name": "OpenSource",
  "description": "Shared development instructions",
  "files": [
    {
      "source": ".github/instructions/project-standards.instructions.md",
      "destination": ".github/instructions/project-standards.instructions.md"
    },
    {
      "source": ".github/instructions/testing.instructions.md",
      "destination": ".github/instructions/testing.instructions.md"
    }
  ]
}
```

`LLVM/configuration.json` can consume just those files without copying their definitions or contents into LLVM:

```json
{
  "schemaVersion": 1,
  "name": "LLVM",
  "description": "LLVM development environment configuration",
  "files": [
    { "source": "llvm.md", "destination": ".github/instructions/llvm.md" }
  ],
  "dependencies": [
    {
      "package": "OpenSource",
      "files": [
        ".github/instructions/project-standards.instructions.md",
        ".github/instructions/testing.instructions.md"
      ]
    }
  ]
}
```

Different destinations install normally. Identical content at the same destination can be installed once with each provider and consumer recorded. All claims must agree on deployed content and method; different content or incompatible methods fail with a conflict. There is no precedence or implicit override.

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

## Bidirectional synchronization

After installation, synchronize a selected configuration in both directions with:

```powershell
.\Scripts\Sync-Configuration.ps1 `
    -ProjectPath "<project-directory>" `
    -ConfigurationRoot "<configuration-repository-directory>" `
    -Configuration "LLVM" `
    -WhatIf
```

Synchronization requires a version 2 or 3 configuration receipt. Version 3 receipts let the command resolve dependency files to their actual provider package and source-relative path. Its recorded SHA-256 file state is the common baseline. For each receipt-owned regular copy, the command compares the current source and project hashes to that baseline: a change on only one side is copied to the other; identical changes on both sides only advance the baseline; different changes on both sides are reported as conflicts and neither copy is changed. Shared sources are processed once and affected receipt baselines are updated transactionally. No timestamps or automatic merge are used. `-WhatIf` shows the complete plan without changing files or receipts, and `-Confirm` controls execution through standard PowerShell confirmation.

Missing source or project files are deletion conflicts: synchronization does not recreate or delete either copy. Files no longer selected by the manifest are also reported as conflicts. Symbolic-link-managed files and unsafe reparse-point paths are unsupported and are not synchronized. Only files owned by the selected configuration receipt are eligible; an existing unmanaged file is never adopted.

Synchronization stages each replacement beside its file, retains backups, and updates only the affected receipt baselines after the file operations succeed. Handled failures roll back project, depot, and receipt changes together. Changes copied from the project into the configuration depot remain ordinary depot working-tree changes for review and commit with Git; this command does not stage, commit, or otherwise manipulate Git history.

The public parameters are `ProjectPath`, `ConfigurationRoot`, and `Configuration`; synchronization is bidirectional and has no direction or force option. See [the configuration manifest reference](Docs/ConfigurationManifest.md) for additional ownership and synchronization details.

## Uninstall

Remove an installation using its receipt, even if the package or manifest is no longer available:

```powershell
.\Scripts\Uninstall-Configuration.ps1 `
    -ProjectPath "<project-directory>" `
    -Configuration "LLVM" `
    -WhatIf
```

Remove `-WhatIf` to execute, or use `-Confirm` to approve the transaction. Uninstall requires a version 2 or 3 receipt. It validates every present managed object's type, recorded state, and filesystem identity before changing anything. Missing managed objects are reported and skipped; modified or replaced objects and unsafe paths cause a conflict. Links are removed without accessing their targets. Installer-created directories are removed only if their recorded identities still match and they are empty; pre-existing and nonempty directories are preserved.

Uninstall releases only the selected configuration's receipt claims. A shared destination stays installed while any other configuration receipt still claims it, including a direct installation of its provider package. It is removed only after the final claim is uninstalled.

On reinstall, dependency-provided claims no longer selected by the consumer are released in the same transaction. Their destination is removed only if no other receipt claims it; otherwise it is preserved. Ordinary managed files removed from a package manifest retain their receipt claim until uninstall.

Objects are moved to same-volume staging so handled failures before commit can be rolled back with their identities intact. The receipt is removed at commit. As with installation, interrupted processes, concurrent changes, or failed rollback can require manual recovery; post-commit staging cleanup failures are reported with paths for inspection. Local Git exclusions are retained because receipts do not record which exclusions belong exclusively to an installation.

## Safety and ownership

Planning validates package manifests, dependency graphs, source mappings, and destination paths before making changes. Existing symlinks are never overwritten or adopted. Identical pre-existing copies remain unclaimed unless `-Force` adopts them: adoption transfers management responsibility, not just content equality, and records the existing object's identity and expected content in the receipt. Subsequent updates use receipt-backed validation. Arbitrary existing files are not treated as installer-owned. Version 3 receipts record each consuming configuration's claim, provider package, provider-relative source path, dependency chain, deployed state and filesystem identity, plus installer-created directories. Externally modified or replaced managed objects cause a conflict, including when `-Force` is supplied.

Each selected file receives a concise action and ownership status, followed by installation and resulting ownership counts for the selected files. Replacements count as updates. Counts in a `-WhatIf` summary describe planned outcomes rather than completed changes.

Installation changes, Git's local exclude entries, and receipts are executed as a transaction. The installer keeps backups until commit, verifies object identities and file contents, and rolls back handled failures. If rollback cannot complete, the error reports the remaining failures. Process interruption and concurrent filesystem changes are not recovered automatically; inspect any reported backup or conflict before retrying.

Receipts are stored in the target worktree's Git directory, not in the configuration root. Linked worktrees use their corresponding Git metadata. The installer does not clone, fetch, publish, or update configuration packages.

Version 1 receipts are not upgraded into update or uninstall authority because they lack object identities. Version 2 receipts continue to work as single-owner receipts; synchronization preserves v2 because those receipts have no provider provenance, while a validated reinstall/update upgrades them to v3. Before a v2 claim can be shared, the installer verifies its current manifest mapping, source bytes, installed state, and object identity and upgrades all affected receipts in the same transaction. If the mapping cannot be proven, sharing is refused. Retained old receipt entries without provider provenance remain owned by their existing receipt but cannot be shared or synchronized as dependency sources until reinstalled with a verifiable mapping.

## Documentation and tests

The [configuration manifest reference](Docs/ConfigurationManifest.md) describes the package layout, manifest fields, path rules, and installation behavior. Regression tests and reusable temporary Git/package fixtures are in [Tests](Tests/).

Run the suite from the repository root with Pester 6.2 or later in the 6.x series:

```powershell
Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion 6.99.99
Invoke-Pester -Path .\Tests -Output Detailed
```

Keep the suite sequential: Pester's experimental file-level parallel mode shares
process-wide Git environment settings between workers, and Pester 6.2's
temporary-directory allocation can collide between concurrent test containers.
