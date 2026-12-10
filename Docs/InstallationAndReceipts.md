# Installation, receipts, and uninstall safety

Use `Install-Configuration` to install a selected package and its resolved dependencies. Installation establishes ownership and records source, destination, deployed state, and filesystem identity in receipts. It is not a synchronization operation and does not merge later edits.

Preview before execution:

```powershell
Install-Configuration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration LLVM -WhatIf
```

Remove `-WhatIf` to execute. `-Confirm` uses standard PowerShell confirmation. Installation validates the complete dependency graph and destination plan first. `-Force` adopts an identical unowned regular copy without rewriting it, or allows safe replacement of a different unowned regular file using a temporary backup. It never bypasses ownership checks or permits replacing/adopting a symbolic link or other reparse point. Tracked Git destinations and unsafe parent paths are refused.

An unowned identical copy is left unmanaged unless `-Force` is used. Adoption transfers responsibility to the installer; later managed changes require the recorded object identity and content state to match. A managed object modified or replaced outside the installer is protected even when `-Force` is supplied.

## Receipts and transactions

Receipts versions 2, 3, and 4 are supported; other versions are rejected without modification. Receipts are stored under the target worktree's Git metadata directory, including linked worktrees. They do not live in the package root. Version 3 and later entries record each consumer claim, provider package, provider-relative source path, dependency chain, deployed state, and object identity. Version 4 also records the configuration root path and filesystem identity used for the installation.

Installation changes, Git's local exclude entries, and all affected receipts are journaled together. Replacements use staging and backups, identity/content checks, and rollback for handled failures. Backups are removed after commit. This does not guarantee recovery from process interruption, concurrent filesystem changes, or failed rollback; inspect reported backup paths and conflicts before retrying. Git exclusion entries are retained on uninstall because receipts do not prove exclusive ownership of them.

### Committed backup cleanup warning

A cleanup warning after installation means the transaction committed but a backup was retained. Do not restore that backup over the active destination or receipt. The warning identifies the backup and active path:

1. For a file backup, compare the active destination to the declared source with `Get-FileHash`. For a symbolic link, verify its link type and target with `Get-Item -Force`. For a receipt backup, parse the active receipt with `Get-Content -Raw | ConvertFrom-Json` and confirm its configuration and schema version.
2. If verification fails or is uncertain, leave the backup in place for investigation.
3. If the active object and receipt are correct and the backup is only stale, preview removal of the exact backup path with `Remove-Item -LiteralPath '<backup path>' -WhatIf`. After reviewing the path, remove only that backup with `Remove-Item -LiteralPath '<backup path>'`. Never target the active destination or receipt.
4. If the backup was already removed, verify its path with `Test-Path`; do not retry deletion. The active installation remains committed.

This manual recovery avoids depending on a session-local helper token, which is not part of the public module API.

Symbolic links point to source files under the configuration package. The package must remain available at the same location. Links cannot be replaced or adopted by `-Force`; link-managed files are not synchronized. Uninstall removes a validated link itself without following its target.

## Uninstall

Uninstall needs only the target worktree and configuration name; the package root and manifest are not required:

```powershell
Uninstall-Configuration `
    -ProjectPath '<project-directory>' `
    -Configuration LLVM -WhatIf
```

Before removing anything, the command validates the receipt and every present managed object's type, recorded content or link target, and filesystem identity. Missing objects are reported and skipped. Modified/replaced objects, invalid receipts, or unsafe paths stop the operation. Shared destinations are preserved while any other receipt claims them. Installer-created directories are removed only if their identities match and they are empty; pre-existing and nonempty directories remain.

Uninstall stages removals on the same volume so handled failures can be rolled back. Process interruption, concurrent changes, failed rollback, or post-commit cleanup failure may require manual recovery.

Receipt version support and compatibility limitations are covered in [receipt compatibility](ReceiptCompatibility.md). Shared claim behavior is covered in [dependencies and shared ownership](DependenciesAndSharedOwnership.md).
