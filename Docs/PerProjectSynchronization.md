# Per-project synchronization

`Sync-DEConfiguration` synchronizes files owned by one installed configuration.
Personal copies synchronize bidirectionally; published files refresh only
from their package sources to the project. Neither mode installs new files,
removes files, stages changes, commits, or pushes.

## Published repository files

Mark portable files with `"publishable": true` in explicit project manifest
mappings. Authorize the exact destination paths for the target worktree with
`Install-DEConfiguration -Publish`. Preview first with `-WhatIf`.
Adoption does not rewrite a byte-identical tracked copy. For personal
conversions, only installer-owned exclusions no other installation needs
are released. Uninstall leaves published files in the worktree.

```powershell
Sync-DEConfiguration -ProjectPath '<project>' -Configuration Example -Direction ToDestinations -WhatIf
```

Omitting `-Direction` also refreshes published files. `ToSource` and `All`
are rejected for a published installation. Personal mappings in a published
installation are not refreshed by this command. Staged changes, unexpected
identities and divergence from the recorded baseline block publication.
Unrelated unstaged text outside an owned managed section is preserved.
Inspect and commit a tracked-file update yourself before the next refresh.

Explicit `ToDestinations` can recover a pending refresh attributed to this
configuration and worktree. Recovery is subject to confirmation and
`-WhatIf`. If recovery completes an already-committed refresh, the command
reports that result and stops. Unrelated or unattributed pending transactions
block sync and must be handled through the indicated recovery entry point.
Global sync does not process published installations.

## Personal copies

Omit `-Direction` for personal synchronization. No force option is available.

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

Personal synchronization supports version 4 receipts. Published project
refresh supports version 4 and 5 receipts. Unsupported receipt versions are
rejected before changes.

## Safety and errors

`-WhatIf` reports proposed changes and conflicts without changing files or receipts; it does not
imply that an update is needed. The report lists source and destination updates separately,
alongside conflicts and unsupported paths. It counts updates per destination entry rather than
per distinct source file and distinguishes proposals from committed changes. Conflicts and
unsupported entries do not prevent independent eligible entries from being synchronized.
Use `-Verbose` for unchanged entries and receipt details; a matching entry may still need a
receipt baseline update. The command shows the proposal before any PowerShell confirmation
prompt and reports the outcome without repeating the file list. Replacements are staged beside their
targets and backed up; the receipt baseline is written only after file operations succeed.
Handled failures roll back project, source, and receipt changes together.

Symbolic-link-managed files and unsafe reparse-point paths are unsupported. The command validates filesystem identities and refuses externally modified or replaced objects. Concurrent changes, process interruption, and failed rollback can require manual recovery; backups are retained/reported rather than silently discarded.

See [receipt format](ReceiptCompatibility.md) for version requirements, [installation and receipts](InstallationAndReceipts.md) for ownership, and [global synchronization](GlobalSynchronization.md) for coordinating all installations.
