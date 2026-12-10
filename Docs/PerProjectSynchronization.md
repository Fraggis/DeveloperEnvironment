# Per-project synchronization

`Sync-Configuration` synchronizes files owned by one installed configuration between the project and their package sources. It is bidirectional; it has no direction or force parameter. It does not install new files, remove files, stage changes, or commit Git history.

```powershell
Sync-Configuration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-repository-directory>' `
    -Configuration LLVM -WhatIf
```

Use the configuration root that created the installation. Only regular copy-managed files owned by the selected receipt are eligible. Existing unmanaged files are not adopted. Missing files and claims no longer selected by the current manifest are deletion/remapping conflicts; the command does not recreate or delete them.

## Baseline decisions

The receipt's per-file SHA-256 state is the common baseline. For baseline `B`, source `S`, and project copy `P`:

| Source relative to baseline | Project relative to baseline | Result |
|---|---|---|
| Unchanged | Unchanged | No action |
| Changed | Unchanged | Copy source to project |
| Unchanged | Changed | Copy project to source |
| Changed | Changed identically | Transfer no content; advance baseline |
| Changed | Changed differently | Conflict; preserve both and leave baseline unchanged |

No timestamps or automatic merge are used. Dependency files resolve to their recorded provider package and source-relative path. A shared source is processed once; all affected receipt baselines are updated transactionally.

The command supports version 2, 3, and 4 receipts. Version 3 and later provenance identifies dependency providers; v2 single-owner receipts can synchronize but have no such provenance. Synchronization preserves the receipt schema version. Other receipt versions are rejected.

## Safety and errors

`-WhatIf` reports the complete plan without changing files or receipts. `-Confirm` controls execution. Replacements are staged beside their targets and backed up; the receipt baseline is written only after file operations succeed. Handled failures roll back project, source, and receipt changes together.

Symbolic-link-managed files and unsafe reparse-point paths are unsupported. The command validates filesystem identities and refuses externally modified or replaced objects. Concurrent changes, process interruption, and failed rollback can require manual recovery; backups are retained/reported rather than silently discarded.

See [receipt compatibility](ReceiptCompatibility.md) for version requirements, [installation and receipts](InstallationAndReceipts.md) for ownership, and [global synchronization](GlobalSynchronization.md) for coordinating all installations.
