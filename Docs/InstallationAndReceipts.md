# Installation, receipts, and uninstall safety

Use `Install-DEConfiguration` to install a selected package and its resolved dependencies. Installation establishes ownership and records source, destination, deployed state, and filesystem identity in receipts. It is not a synchronization operation. Project v2 packages can insert or update a managed section without changing unrelated content; edits inside the owned block are conflicts even with `-Force`.

Preview before execution:

```powershell
Install-DEConfiguration `
    -ProjectPath '<project-directory>' `
    -ConfigurationRoot '<configuration-root>' `
    -Configuration LLVM -WhatIf
```

Remove `-WhatIf` to execute. `-Confirm` uses standard PowerShell confirmation. Installation validates the complete dependency graph and destination plan first. `-Force` adopts an identical unowned regular copy without rewriting it, or allows safe replacement of a different unowned regular file using a temporary backup. It never bypasses ownership checks or permits replacing/adopting a symbolic link or other reparse point. Personal installation refuses tracked Git destinations and unsafe parent paths.

An unowned identical copy is left unmanaged unless `-Force` is used. Adoption transfers responsibility to the installer; later managed changes require the recorded object identity and content state to match. A managed object modified or replaced outside the installer is protected even when `-Force` is supplied.

## Publish selected files as repository content

Mark reviewed, portable mappings with `"publishable": true` in the package's
explicit `files` array. Before marking a file eligible, remove personal
information, private references, machine-specific paths and private guidance.
Apply the same review to subsequent source edits before synchronization.
Neither package dependencies nor repository ownership authorize publication.

```powershell
Install-DEConfiguration -ProjectPath '<project>' -ConfigurationRoot '<collection>' `
    -Configuration Example -Publish '.github/agent-workflow/workflow.md' -WhatIf
Sync-DEConfiguration -ProjectPath '<project>' -Configuration Example -Direction ToDestinations -WhatIf
```

Authorize exact worktree-relative paths with `-Publish`, then remove
`-WhatIf` to apply the reviewed plan. Other mappings retain personal-install
behavior. Shared policy paths such as `.gitattributes`, `AGENTS.md`, and
GitHub workflow definitions require publication rather than personal installation.

A matching tracked file is adopted without rewriting it. A divergent whole
file, staged changes, and unexpected object replacement are conflicts, even
with `-Force`. For an owned managed section, unrelated unstaged edits can
remain in place; staged changes or edits to the owned block prevent refresh.
Commit published changes yourself before refreshing a tracked file again.
Publication never stages, commits, pushes or creates a Git exclusion. On
conversion from personal ownership it releases only tool-owned exclusions
that are no longer needed, including by linked worktrees. Existing ignore
rules not owned by the installer are left alone.

Single-project sync uses the existing authorization and refreshes only the
published files for that configuration. It does not collect repository edits,
publish newly eligible mappings, or update personal mappings in the same
invocation. `ToSource` and `All` are rejected for that installation; omit the
direction or use `ToDestinations`. Global sync blocks when it discovers a
published installation. Uninstall releases ownership without deleting or
editing the published files. Putting them under management again requires a
new explicit authorization.

### Installation output

Installation messages are visible by default on the information stream, not the
success pipeline. Use `-InformationAction SilentlyContinue` to suppress their
display, `6> '<log-file>'` to redirect them, or `6>$null` to discard them.
Explicit information-stream redirection captures records even with
`SilentlyContinue`, following standard PowerShell behavior.

Information records contain ordinary message strings without `PSHOST` tags or
host-specific message objects. Consumers should use message text or stream 6,
not rely on the former host metadata. Confirmation and `WhatIf` output are
separate from installation information messages.

Install groups destination files under paths relative to their project or user
profile. Mixed installations show separate Project and User branches in one
proposed file tree and combine their file counts in one summary. A shared
dependency appears once; registering a dependency is not a file change.
When a project dependency release deletes a file, the proposed tree shows
`Remove` and the summary includes a `Removed` count. Releases that preserve
the file are shown only with `-Verbose`. The legacy release of a user dependency
can also delete a file or remove a managed section, but those changes are
determined during execution and are not listed or counted in the preview.
Single-scope installations omit the scope branch. Uninstall groups destinations
beneath project-relative directories. Proposed operations are shown before
confirmation; summaries distinguish plans that were not executed from completed
transactions. Use
`-Verbose` to see full file paths (including installation sources), the full
configuration-root path, and individual Git exclusion patterns with their
outcomes, receipt and dependency details, and why automatic interruption recovery
is unavailable when installation uses legacy rollback. Actual recovery warnings
and errors are still reported. Normal Git exclusion output reports counts by outcome. Uninstall
continues to display its information messages even when `-InformationAction
SilentlyContinue` is supplied; stream 6 can still be redirected or discarded.

## Receipts and transactions

Project receipt versions 4 and 5 are supported for installation. Receipts are
stored under the target worktree's Git metadata directory, including linked
worktrees. They record provider, source, dependency chain, deployed state,
object identity and configuration-root provenance. Version 5 also records
stable package identity and managed-section ownership. Discovery alone
never changes a receipt; a supported v2 install can migrate a matching v4
receipt as part of the journaled transaction.

This describes **project-scoped** receipts. User-scoped installations use separate schema-version-1
receipts under `%LOCALAPPDATA%\DeveloperEnvironment\Receipts\`; see
[user-scoped configurations](UserScopedConfigurations.md). Existing project receipt-v4 files and
their Git-metadata locations are unchanged.

Project-only installs and updates, and project uninstalls that select a v5
receipt, use a durable transaction on supported local NTFS worktrees and Git
metadata locations. The transaction covers files, directories, file links, Git
excludes and affected receipts. Install and uninstall request approval to
recover overlapping transactions before planning. WhatIf and declined recovery
leave the evidence unchanged. Personal synchronization blocks overlapping transactions.
For publication, explicit single-project `-Direction ToDestinations` can
recover a pending refresh only when its journal identifies the selected
configuration and worktree. An already-committed refresh is reported as
recovered without starting a second refresh. Unrelated or unattributed
pending transactions still block synchronization.
If recovery cannot verify the journal or objects, preserve the reported
evidence and resolve the conflict before retrying.

Otherwise supported legacy installations can fall back to the complete legacy
transaction outside the verified recovery envelope or when registering or
releasing user dependencies. V2 project installs and updates that write a
v5 receipt do not fall back. Legacy execution rolls back handled failures
only. Neither mode guarantees recovery after a power loss or concurrent
filesystem changes.

Newly managed Git exclude entries carry a tool-owned comment marker and are recorded in the corresponding project receipt. During update or uninstall, shared patterns remain until the final receipt releases its claim, including receipts in linked worktrees that share the same Git exclude file. If linked-worktree ownership cannot be validated, removal of a managed rule stops. Untagged entries, including entries created by older installations that did not record exclude ownership, are preserved because their ownership cannot be proven.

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
Uninstall-DEConfiguration `
    -ProjectPath '<project-directory>' `
    -Configuration LLVM -WhatIf
```

Omit `-Configuration` to uninstall every configuration recorded in that project:

```powershell
Uninstall-DEConfiguration -ProjectPath '<project-directory>' -WhatIf
```

Project v4 and v5 receipts can coexist and can be selected together. Uninstall
validates the ownership catalog and the selected managed objects before changing
anything. Missing whole-file objects are reported and skipped; missing, edited,
duplicated or malformed managed sections stop the operation. Git-tracked
managed sections are not changed. The receipt supplies the exact markers and
installer-owned separators, not the current manifest or defaults. Uninstall
preserves surrounding UTF-8 bytes, including any BOM and original line endings.
It preserves a pre-existing file even when the result is empty, and deletes
an installer-created file only if no unrelated text remains. The preview
distinguishes removing a section from deleting the file.

Shared destinations remain while an unselected receipt claims them. Empty
installer-created directories are removed only after validating their
identities. Selecting v5 requires the durable path, including for mixed
selections. Cross-scope dependency release is not supported in that path:
remove v4 installations with legacy user holders separately. A v4-only
selection retains legacy rollback for handled failures; an interrupted legacy
uninstall may require manual recovery.

Retry a named uninstall with the same configuration. If recovery completes a
committed uninstall in that worktree and the named receipt is now absent, the
command reports that there is nothing further to remove.

User-scoped packages are uninstalled without `ProjectPath`:

```powershell
Uninstall-DEConfiguration -Configuration Codex -WhatIf
Uninstall-DEConfiguration -Configuration Codex -Confirm:$false
```

An explicit user installation remains while dependency holders exist. Project uninstall releases its
user dependency holders; the last dependent release may remove a dependency-held user installation.
Managed sections are removed only when their user receipt, block hash, and filesystem identity
validate. Pre-existing files and all surrounding bytes are preserved.

The supported receipt format is described in [receipt format](ReceiptCompatibility.md). Shared claim behavior is covered in [dependencies and shared ownership](DependenciesAndSharedOwnership.md).
