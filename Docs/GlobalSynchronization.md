# Global synchronization

The global parameter set of `Sync-DEConfiguration` discovers installations associated with one configuration root and coordinates their source, destination, and receipt changes in one plan and transaction.

```powershell
Sync-DEConfiguration `
    -ProjectSearchPath '<projects-root>' `
    -Direction ToSource -WhatIf -PassThru
```

The operation requires personal installations with version 4 receipts.
Discovery of a published installation blocks global sync to prevent
collection of repository edits. Use [single-project publication refresh](PerProjectSynchronization.md#published-repository-files)
instead. Configuration-root identity, not package name, determines participation.
A blocking conflict prevents all mutations, regardless of `-WhatIf`. There is no
`-Force`. Global-only parameters cannot be combined with the project parameter
set of `Sync-DEConfiguration`.

## Discovery

An explicitly supplied configuration root is validated before discovery. Otherwise discovery reads
the receipts first, then validates the resolved root before resolving manifests or planning changes.
The root must be an existing directory containing at least one valid immediate-child package
manifest. Missing explicitly mapped source files remain synchronization conflicts rather than root errors.

Receipts are stored in Git metadata, so discovery recursively searches `ProjectSearchPath` for Git worktrees. It also checks repositories containing a search path and includes linked worktrees registered with discovered repositories. Git metadata directories are not projects. Symbolic links and junctions below a search path are not traversed. A search path that is itself a reparse point is rejected.

`ExcludePath` omits directories below search roots from traversal. The default report summarizes limited discovery; `-Verbose` lists excluded and skipped paths. `Discovery.Complete` is false when discovery was limited. Registered linked worktrees may still be included through Git even when beneath an excluded path. Discovery failures, unreadable metadata, and relevant missing linked worktrees block the operation; installations are not silently skipped.

The `Discovery` result describes searched and excluded paths, links not traversed, inspected Git
worktrees, and worktrees without installations. The report counts each successfully inspected
worktree separately, including linked worktrees of the same Git repository. An installation is
one discovered configuration receipt in a worktree; a worktree can have several installations
or none. If discovery is blocked, the reported counts can be partial.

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

The heading colours only the direction: `ToSource` is cyan, `ToDestinations` is green,
and `All` is magenta. Colour requires a host supporting virtual-terminal output and
`$PSStyle.OutputRendering` set to `Host` or `ANSI`; `PlainText` and unsupported hosts
produce plain messages. Reporting still uses the information stream with explicit
`InformationAction Continue`, so caller information preferences do not suppress it.
Stream 6 can be redirected as before; raw captured `MessageData` may contain ANSI
sequences when colour is enabled. Direction names and structured `-PassThru` results are
unchanged.

## Conflicts and result

Examples of blocking conflicts include invalid or unsupported receipts, unverified or foreign roots, unresolved packages, ambiguous worktree paths, discovery errors, stale/remapped claims, missing or unsafe sources, modified/replaced destinations, divergent changes, and duplicate filesystem identities. Intact managed symbolic links already reference their sources directly; they appear only in verbose output and the structured `NotSynchronized` result. Missing, replaced, or retargeted managed links remain visible as conflicts.

With `-PassThru`, the command returns an object with `Status`, `Discovery`, `Projects`, `Collection`, `Distribution`, `BaselineUpdates`, `Conflicts`, `NotSynchronized`, `Notes`, `Failure`, and `Summary`. Planned outcomes and executed outcomes are distinct: a change is `Updated` only after commit. The summary keeps planned and executed counts separate.

The report identifies the search directories and separates the outcome from `-WhatIf` execution
mode. `NoChanges` means the selected direction requires no updates, not necessarily that every
source and destination matches: distribution can preserve locally modified destination files,
and collection can leave a source-only edit for a later distribution. `Planned` means updates
have been proposed but not executed; `Completed` means they were applied. A blocked or failed
operation reports the conflict or failure instead. The result status values remain available to
scripts through `-PassThru` or the error target object. Report sections use tree markers, and
label/value rows align within each section for easier scanning. Discovery shows configured
worktrees out of the total inspected, even when a worktree has several installations.
The report lists affected files under **Source updates** and **Destination updates**, labels
proposed or unexecuted changes explicitly, and omits empty update sections.
When `-Confirm` or the confirmation preference requests a prompt, the proposal is shown before
PowerShell asks whether to proceed. After the decision, the report states the outcome without
repeating the file list.

Preserved local edits appear separately from updates and conflicts. **Configuration updates
required** groups newly selected but uninstalled files by destination and lists their affected
projects and configurations; rerun installation to deploy them. Project paths are shown
relative to a search root where unambiguous, and as full paths when needed to distinguish them.

Collection groups destinations by source file path. Its count of source files requiring no collection
update includes sources with no eligible destination contribution, even if a source and
destination differ. Distribution instead counts distinct destination paths that match their
source files or have local modifications preserved. These counts are shown with `-Verbose`
when the corresponding phase was evaluated; `All` evaluates distribution against the proposed collection
result. Matching destination files can still require receipt baseline updates.

The default summary shows source updates, destination updates, and conflicts. A preview counts
proposed updates; a completed run counts committed updates. A blocked or rolled-back run
does not count proposed writes as executed. Conflict records can describe discovery, sources,
or several destinations; they are not file counts. Use `-Verbose` for installation counts,
full source and destination paths, unchanged files, receipt and baseline details, and detailed
discovery information. The structured result retains both planned and executed counts.

A blocked plan throws `GlobalSynchronizationBlocked` and includes the full result in the error's `TargetObject`. Handled execution failure throws `GlobalSynchronizationFailed`; failed rollback throws `GlobalSynchronizationRollbackFailed`. The result records original/rollback errors, affected paths, staging and backup information, and recovery guidance.

One shared journal covers package sources, project destinations, and receipts. Operations revalidate objects before writing and receipts are committed after file changes. Handled failures roll back in reverse order. Atomicity across processes and volumes is not guaranteed.

The project parameter set is documented in [per-project synchronization](PerProjectSynchronization.md). Ownership and receipt rules are in [installation and receipts](InstallationAndReceipts.md).
