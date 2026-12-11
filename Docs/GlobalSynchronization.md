# Global synchronization

The global parameter set of `Sync-DEConfiguration` discovers installations associated with one configuration root and coordinates their source, destination, and receipt changes in one plan and transaction.

```powershell
Sync-DEConfiguration `
    -ProjectSearchPath '<projects-root>' `
    -Direction ToSource -WhatIf -PassThru
```

The operation requires version 4 receipts. Configuration-root identity, not package name, determines participation. A blocking conflict prevents all mutations, regardless of `-WhatIf`. There is no `-Force`. Its global-only parameters cannot be combined with the project parameter set of `Sync-DEConfiguration`.

## Discovery

An explicitly supplied configuration root is validated before discovery. Otherwise discovery reads
the receipts first, then validates the resolved root before resolving manifests or planning changes.
The root must be an existing directory containing at least one valid immediate-child package
manifest. Missing explicitly mapped source files remain synchronization conflicts rather than root errors.

Receipts are stored in Git metadata, so discovery recursively searches `ProjectSearchPath` for Git worktrees. It also checks repositories containing a search path and includes linked worktrees registered with discovered repositories. Git metadata directories are not projects. Symbolic links and junctions below a search path are not traversed. A search path that is itself a reparse point is rejected.

`ExcludePath` omits directories below search roots from traversal. The default report summarizes limited discovery; `-Verbose` lists excluded and skipped paths. `Discovery.Complete` is false when discovery was limited. Registered linked worktrees may still be included through Git even when beneath an excluded path. Discovery failures, unreadable metadata, and relevant missing linked worktrees block the operation; installations are not silently skipped.

The `Discovery` result describes searched and excluded paths, links not traversed, inspected repositories, and repositories without installations.

## Configuration-root provenance

Version 4 receipts record `configurationRoot.path` and `configurationRoot.identity`. Identity matching governs participation:

- Without `-ConfigurationRoot`, all discovered receipts must identify one root. The command tries their recorded paths and uses one that still has the recorded identity. If no installations are discovered, the command terminates with `No installations were discovered to synchronize.`
- Different identities are ambiguous without an explicit root. Restrict the search to one collection and supply `-ConfigurationRoot` when needed; explicitly selecting a root still blocks foreign receipts.
- If no recorded path locates the original directory, restore it or supply its current path with `-ConfigurationRoot`. A move cannot be located automatically unless another receipt records the current path.
- Same identity at a different path is accepted as a rename/move within the same volume and reported as a note.
- Different identity is a `ForeignConfigurationRoot` conflict, even if the package name matches. Copying a root, moving it to another volume, or deleting and cloning it at the same path changes identity.
- Unsupported v2 and v3 receipts are rejected during receipt validation before discovery can modify state.

See [receipt compatibility](ReceiptCompatibility.md) for supported versions and limitations.

## Directions

| Direction | Behavior |
|---|---|
| `ToSource` (default) | Collects destination edits into package sources. One changed destination, or multiple destinations changed to identical content, may contribute. Divergent destination changes or an independent source change can conflict. Project files are not changed. |
| `ToDestinations` | Distributes changed package sources only to destinations still matching their receipt baseline. It never writes sources. A locally changed destination with an unchanged source is preserved and reported as `LocallyModified`; when the source also changed, it conflicts. |
| `All` | Evaluates collection first, then distribution from the collected result in one plan. A collection conflict prevents distribution from being evaluated. |

For all directions, shared physical destinations are written once and claims are updated together. Logical source paths include the provider package and source-relative path. Files are compared by hash, not timestamp. Sources from providers that would diverge cause a conflict.

## Conflicts and result

Examples of blocking conflicts include invalid or unsupported receipts, unverified or foreign roots, unresolved packages, ambiguous worktree paths, discovery errors, stale/remapped claims, missing or unsafe sources, modified/replaced destinations, divergent changes, and duplicate filesystem identities. Symbolic-link-managed files and selected-but-not-installed destinations are reported as not synchronized.

With `-PassThru`, the command returns an object with `Status`, `Discovery`, `Projects`, `Collection`, `Distribution`, `BaselineUpdates`, `Conflicts`, `NotSynchronized`, `Notes`, `Failure`, and `Summary`. Planned outcomes and executed outcomes are distinct: a change is `Updated` only after commit. The summary keeps planned and executed counts separate.

The default report lists planned changes and conflicts with summary counts. Use `-Verbose` to also
show individual already-current files and detailed discovery information.

A blocked plan throws `GlobalSynchronizationBlocked` and includes the full result in the error's `TargetObject`. Handled execution failure throws `GlobalSynchronizationFailed`; failed rollback throws `GlobalSynchronizationRollbackFailed`. The result records original/rollback errors, affected paths, staging and backup information, and recovery guidance.

One shared journal covers package sources, project destinations, and receipts. Operations revalidate objects before writing and receipts are committed after file changes. Handled failures roll back in reverse order. Atomicity across processes and volumes is not guaranteed.

The project parameter set is documented in [per-project synchronization](PerProjectSynchronization.md). Ownership and receipt rules are in [installation and receipts](InstallationAndReceipts.md).
