# Per-project synchronization

`Sync-DEConfiguration` synchronizes files owned by one installed configuration between the project and their package sources. It is bidirectional; it has no direction or force parameter. It does not install new files, remove files, stage changes, or commit Git history.

```powershell
Sync-DEConfiguration `
    -ProjectPath '<project-directory>' `
    -Configuration LLVM -WhatIf
```

The root is resolved from the selected installation receipt. If it has moved, supply its current
path with `-ConfigurationRoot`; its filesystem identity must match the receipt. Only regular
copy-managed files owned by the selected receipt are eligible. Existing unmanaged files are not
adopted. Missing files and claims no longer selected by the current manifest are deletion/remapping
conflicts; the command does not recreate or delete them.

The heading's `bidirectional` value is magenta on colour-capable hosts when
`$PSStyle.OutputRendering` permits ANSI output. The heading text and information-stream
behaviour are unchanged; see [global synchronization](GlobalSynchronization.md#directions)
for plain-text fallback and capture details.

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

The command supports version 4 receipts only. Version 2, version 3, and other unsupported receipt versions are rejected before files or receipts are changed. Synchronization preserves v4 provider provenance, configuration-root identity, and receipt ownership metadata.

## Safety and errors

`-WhatIf` reports proposed changes and conflicts without changing files or receipts; it does not
imply that an update is needed. The report counts destination entries, one per selected or
previously claimed destination path, rather than distinct source files. It separately counts
entries proposing destination updates, entries proposing source updates, entries whose destination
matches its source, conflicted entries, and unsupported entries. A matching entry may still need a
receipt baseline update. Conflicts and unsupported entries do not prevent independent eligible
entries from being synchronized. The default report summarizes matching entries; use `-Verbose`
to list them individually. `-Confirm` controls execution. Replacements are staged beside their
targets and backed up; the receipt baseline is written only after file operations succeed.
Handled failures roll back project, source, and receipt changes together.

Symbolic-link-managed files and unsafe reparse-point paths are unsupported. The command validates filesystem identities and refuses externally modified or replaced objects. Concurrent changes, process interruption, and failed rollback can require manual recovery; backups are retained/reported rather than silently discarded.

See [receipt format](ReceiptCompatibility.md) for version requirements, [installation and receipts](InstallationAndReceipts.md) for ownership, and [global synchronization](GlobalSynchronization.md) for coordinating all installations.
