# Destination-local transaction journals

The packaged module uses destination-local journals for eligible project-only
install and update transactions. Version 1 is the Stage 3A regular-file and
receipt prototype, and remains readable. Journal version 2 supports
project receipt v4 and v5 writes and v4-to-v5 migration as part of project
installation. Uninstall, synchronization and user execution still
use their existing transaction mechanisms.

## Project managed-section plans

Read-only plans remain non-executable. Install uses the same planner to
build executable plans for project-only v2 manifests. It rejects removal
proposals before installation can mutate any destination.

The planner records original bytes and object identity separately from the
complete intended destination bytes and the original source payload. It
also records the exact managed-block hash, resolved format, defaults
version and markers, creation flag, and installer-added boundary separators.
When a mapping is dropped, the plan carries a separate removal proposal
based only on the owning receipt. The proposal distinguishes deleting an
installer-created file with no remaining content from writing an empty
pre-existing file.

The content processor accepts strict UTF-8 text with or without a BOM. It
preserves the destination BOM and unrelated bytes, and chooses the owned
block's line ending on update. Changing defaults or marker overrides does
not change how the old block is located. An edit outside the block is
preserved if its identity, markers, block and recorded boundaries still
validate. An in-place UTF-8 BOM change alone is not part of the block hash;
unsupported encodings, line-ending changes inside the block or at recorded
boundaries, and object replacements are conflicts. Force cannot adopt
unreceipted markers, change ownership strategy, or override a claim.

Project tracked-path checks account for case-insensitive Windows destinations.
Legacy user v1 updates still use their original payload-BOM and newline
conventions so reinstalling the same payload does not change the owned hash.

The executor checks the original file's bytes and identity and verifies
the source payload independently. It stages the complete intended bytes
using the ordinary file operation. Unchanged bytes do not need a file
operation even when receipt metadata changes.

## Location and ownership

Project journals use the individual worktree's absolute Git directory
(from git rev-parse --absolute-git-dir, not the common directory).
User journals use the local app-data directory supplied by the caller
(normally LOCALAPPDATA). For one transaction the journal is:

    <worktree Git directory>/developer-environment/transactions/<uuid>.jsonl
    <LOCALAPPDATA>/DeveloperEnvironment/Transactions/<uuid>.jsonl

This is temporary state, not an installation catalog. Each operation has
UUID- and index-derived .stage and .backup siblings next to its target.
Keeping these files in the exact same directory as the target permits
same-volume renames even if the journals, worktree files and receipts are
on different volumes. The journal lives directly in Transactions rather
than in a per-UUID directory: deleting one verified record last leaves
no per-UUID directory whose ownership would be unverifiable after a
crash. The shared store directory is not deleted. Recovery does not
enumerate or recursively delete temporary files.

Invoke-ConfigurationJournal accepts a trusted Scope and Root, an optional
LocalAppDataPath and transaction Id, and an ordered Operations array.
Each operation supplies Kind, RelativePath, Original (the expected
snapshot from Get-JournalFileState), and Bytes (a byte array, or null for a
removal). Original is null for a creation. File paths are relative to the
project or profile; receipt paths are single JSON leaves relative to the
scope's receipt directory. Parents must already exist. The executor
verifies bytes and identity, not receipt meaning: receipt readers and
planners still own schema, provenance and installation-state validation.

Preflight rejects invalid operations before creating the journal, including
distinct destination paths that resolve to the same original filesystem
object (for example, NTFS hard links). Recovery validates the persisted plan
independently rather than assuming it passed preflight.

Repair-ConfigurationJournal takes the same scope and roots and the UUID
from the journal filename (32 hexadecimal digits). It returns RolledBack,
Committed, or Absent, or throws on a conflict. The caller, not this
primitive, decides which pending UUIDs to recover before subsequent
overlapping work.

## Version 1 format

Each frame is one uppercase SHA-256 digest, an ASCII space, compact UTF-8
JSON and a final LF. The digest covers the JSON bytes only. The reader
rejects invalid complete frames, unexpected fields and phase transitions.
An unterminated tail is not authoritative. Checksums detect corruption;
they do not authenticate the journal against someone able to rewrite it.

| Record | Fields and purpose |
| --- | --- |
| Header (Preparing) | Version selects the format. Id is the UUID in the filename and sibling paths. Scope, Root and Anchor locate the independently resolved worktree/profile and Git/local-app-data boundary. RootIdentity, AnchorIdentity, StoreIdentity and JournalIdentity bind those paths to filesystem objects so replacing a directory or journal with a copy does not authorize recovery. Operations is the ordered plan. |
| Operation | Kind selects the trusted path base (File or Receipt); RelativePath identifies the destination. ParentIdentity detects directory substitution. Original is null or an identity and SHA-256 pair. IntendedHash is null or the desired SHA-256. Stage and backup paths are derived, not arbitrary paths accepted from JSON. The backup must be the original file object. |
| Stage | Index selects one operation. Identity binds its empty staging file before any payload bytes are written. |
| Prepared | All originals and sibling backups (expected absent) have been checked, and every needed stage exists with the intended bytes. |
| Applying | Write-ahead permission to begin destination mutations. It does not assert that a move happened. |
| CommitDecided | The authoritative decision. Installed contains each verified installed identity in operation order, or null for a removal. The plan's hashes still describe the intended bytes. |

Operations carry no original or intended file contents in JSON. Distinct
identities are recorded for the original, the stage and the installed
object. A future version can add explicit coordinator and participant
references tied to a transaction UUID and destination identity. Version 1
does not accept an unknown record or infer a cross-scope decision.

## Lifecycle and interrupted recovery

1. **Preparing:** Create the journal exclusively and flush the complete
   plan before creating any stages. Create each stage exclusively, record
   its identity and flush that record before writing payload bytes.
   Originals have not been touched. An incomplete first frame cannot
   authorize mutation or deletion and remains for inspection. An empty
   store is harmless; a journal missing its initial frame or an
   unidentified staging file is not grounds for deleting anything.
2. **Prepared:** Verify every stage against its recorded identity and
   intended digest. Verify every original snapshot and the absence of each
   backup. Persist Prepared and then Applying before moving destinations.
3. **Applying:** Move each original to its reserved backup, then move the
   stage into the now-empty destination, without overwrite. Each move is
   within a previously verified parent. After the last operation, verify
   the complete intended state and that all necessary backups exist.
4. **CommitDecided:** Flush the checksummed decision with its LF. A
   temporary or incomplete frame — even one with complete JSON and a
   checksum but no LF — is not a decision. A malformed complete frame is
   a conflict, not a successful commit or permission to roll back.
5. **Cleanup:** Verify the committed state first, remove only verified
   backups, recheck all operations, then delete the unchanged journal.
   A valid committed journal never triggers rollback.

Before a valid decision, recovery reconciles originals, backups and stages
against actual identities and bytes. It removes only verified staged
replacements and restores verified originals with no-overwrite moves in
reverse order. The original, backed-up, installed, and partially rolled
back states are distinguishable without a log update after each move.
Recovery validates all operations before changing any of them, rechecks
objects before mutations, and verifies the final state before deleting
the journal. Missing optional stages or already-cleaned backups do not
block recovery when the remaining evidence establishes the outcome.
An unverifiable object or missing required backup stops recovery and
preserves the evidence. Recovery is scoped to the supplied root and UUID;
failure does not establish a global lock. A missing journal returns
Absent, never Committed.

## Windows behavior and limits

- Stage 3A requires local fixed NTFS volumes and Windows file identities.
  It rejects reparse points along every path it uses. It is not a
  handle-relative filesystem sandbox against writers racing between
  validation and mutation. The trust model is a trusted caller and
  serialized installer activity; unexpected state seen at validation is
  preserved. It does not promise to detect changes outside the recorded
  data stream, such as a permissions-only edit.
- The [Windows .NET implementation of File.Move](https://github.com/dotnet/runtime/blob/main/src/libraries/System.Private.CoreLib/src/System/IO/FileSystem.Windows.cs)
  calls native MoveFile without overwrite for this overload. A move API
  can perform copy/delete across volumes (see
  [MoveFileExW](https://learn.microsoft.com/windows/win32/api/winbase/nf-winbase-movefileexw));
  this design uses siblings and checks the moved object rather than
  relying on cross-volume behavior.
- NTFS name tunneling can transfer a prior filename's creation timestamp
  to a renamed object. Child-process tests with distinct original times
  exposed this difference. When reconciling a rename, the executor uses
  the volume/file-index part of the existing receipt identity plus the
  hash; the commit record pins the full observed installed identity.
  Rollback preserves the original file object and restores its recorded
  creation time if necessary. A file index is not a permanent globally
  unique identifier; this relies on the local filesystem's identity
  behavior across short-lived renames.
- [FileStream.Flush(true)](https://learn.microsoft.com/dotnet/api/system.io.filestream.flush)
  requests a flush through intermediate file buffers. The log appends
  frames rather than replacing a snapshot, so no recovery step depends
  on a competing temporary journal or on File.Replace behavior. Once a
  complete frame is visible, recovery can use it even if the writer was
  killed before its flush returned. Application only proceeds after
  required flushes return. The design does not establish ordered,
  power-loss-durable directory updates or protect against storage faults,
  loss of the whole log, or truncation that removes the only decision.
- If the process dies between exclusive stage creation and recording its
  identity, or leaves unrecognized partial bytes, recovery cannot prove
  it owns a cleanable object. It retains the journal and stage rather than
  deleting on the strength of a name. The same rule applies to corrupt
  complete frames and unverified replacements.

## Production project install and update (journal version 2)

The installer reuses the project plan and existing receipt validators.
Before applying anything, it reserves project directories, file and link
destinations, dependency releases, Git exclude changes, and primary and
shared-owner receipt paths. An original file or file link is moved, not
copied, to a sibling backup. A new directory starts as an empty sibling
stage. Records identify newly created parents before child operations use
them. Cleanup deletes directories only when empty and never follows file
links to their targets. Rollback restores original file identities and, when
the verified inventory is unchanged, restores captured parent timestamps.

Receipt paths and original states are reserved in the header, but their new
bytes are deferred until the actual installed identities are available.
Before a receipt is replaced, its staged bytes and identity are bound to
its reserved operation by a flushed Stage record. The same record protocol
binds payload stages before publishing them. The commit frame requires
validated source and installed content, Git excludes, shared ownership,
affected receipts, and actual installed identities for all planned replacements.
Handled failures and process recovery use the same rollback code.

A v4-to-v5 migration reserves both receipt addresses in the same journal.
The legacy address is a receipt-area removal restricted to a verified
name-derived leaf with no intended content. The new ID-derived receipt is
materialized like any other receipt after the payload is installed. Before
the decision, rollback restores the original receipt and file objects;
after the decision, recovery retains the verified v5 receipt and finishes
cleanup. The pending shared record protects exclusion claims across this
transition.

Publication refresh journals additionally record the selected configuration
and authoritative collection identity. Sync may recover only an attributed
refresh belonging to the selected worktree and configuration; older or
unrelated journals remain recoverable through the normal project recovery
entry points.

The version 2 header binds the Git common directory and resolved exclude
path as well as the worktree Git directory. It records operation areas,
parent identities, original and intended states, and existing parent
metadata. Applying authorizes ordered staging and publication; a
CommitDecided frame binds the installed identities. A terminal Finalized
frame is written only after verified rollback or commit cleanup.

### Shared Git exclude recovery boundary

Git resolves both the common directory and the individual worktree's Git
directory; the implementation does not assume either is a local .git
directory. Before applying shared exclude bytes or publishing, replacing
or releasing receipt exclusion claims, the journal publishes a checksummed
pending record at the path below. Replacing a receipt can temporarily hide
its claims even when the replacement records the same patterns.

    <Git common directory>/developer-environment/pending-exclude/<id>.jsonl

This temporary record binds the journal, owner root and worktree Git
directory identities to the common directory's identity. It makes pending
state visible to siblings even if Git removes the owner's metadata. It is
not a second commit record, an installation catalog or a lock. Recovery
resolves the owner against Git's registered worktrees and authenticates
neither paths nor outcomes merely from the pending file. The referenced
journal and its actual identities must agree. A missing, inaccessible or
inconsistent owner blocks affected operations and preserves the evidence.

Publication and cleanup order:

1. Flush the worktree header and then publish the common pending record.
   Only then authorize application. A header interrupted before application
   cannot have published or replaced a destination; it is not permission
   to restore older excludes over later changes.
2. On recovery or normal completion, validate and finish rollback or
   committed cleanup, with the pending record still present.
3. Flush Finalized in the worktree journal. Verify and remove the pending
   record, then remove the unchanged worktree journal last. Recovery of a
   finalized journal only cleans up its own records; it does not revalidate
   or undo the exclude bytes or receipt claims that a sibling can now change.

Before rolling back a transaction that started applying, recovery checks the
immediate children of each verified transaction-created directory. It accepts
only paths whose current objects match the journal's target, stage or backup
state, including when a previous recovery already removed some objects. Nested
transaction directories are checked separately, and directory stages must have
no children. Unexpected entries present at this check stop rollback before any
transaction state is changed. Directory deletion remains non-recursive; this
check does not extend the guarantee to concurrent writers.

Empty infrastructure directories may remain. A process killed between
creating a stage and obtaining its recorded identity can leave evidence
requiring inspection. An unrecognized partially written stage, an
unexpected file in a directory being rolled back, or a corrupt complete
record also stops recovery rather than authorizing deletion. There is no
power-loss or concurrent-writer guarantee.

### Invoking recovery and filesystem compatibility

Install and uninstall discover pending worktree and shared records before planning.
WhatIf reports valid pending recovery and does not change it; an invalid
record reports a conflict. For a live operation, ShouldProcess approves
recovery first. After successful recovery the installer constructs a new
plan from current state. Declining recovery does not proceed to planning.
Synchronization refuses overlapping pending state.
Global synchronization continues to
block the overall run on conflicts, including pending state in a destination
or a worktree containing a source to be written.

Check local fixed NTFS capability for the project, worktree metadata
and common Git metadata independently. Configurations outside the verified
capabilities, including hard-linked excludes that legacy edits in place,
use the whole legacy transaction only where legacy execution supports the
operation. Legacy cross-scope dependency registration or release also uses
the whole legacy path until Stage 6. V2 project operations require the
durable boundary and reject cross-scope transactions. An unresolved journal, ownership failure or ambiguous evidence
never authorizes fallback. The installer does not claim portable durable
recovery from merely obtaining a Windows file ID; see the filesystem
differences in Microsoft's [file information documentation](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/ns-fileapi-by_handle_file_information#remarks).

### Project uninstall

Selecting a v5 receipt requires the same project journal, including in
a mixed v4/v5 selection. Whole-file deletions and managed-section replacements
record the original identity and full byte hash. The existing managed-section
planner validates the block and constructs the replacement without consulting
the package. Related project payload claims and excludes are released with
the selected receipts; other owners and installations remain.

Directory cleanup is a journaled post-decision operation, not a recursive
rename or removal. Each candidate records the directory and parent identities.
Before removing any candidate, recovery verifies committed payload, excludes
and receipts, removes the verified sibling backups, then persists
`PayloadCleaned`. Recovery then rechecks committed destinations and artifacts
around deepest-first cleanup. A missing parent is allowed only for a removed
target under a recorded prune. Cleanup never removes a nonempty directory
or a replacement object. The pending shared record is released only after
finalization. Neither cleanup progress nor a retained nonempty directory
changes the commit decision.

Stage 5 user receipt migration, Stage 6 cross-scope coordination and Stage 7
independent synchronization remain outside this boundary.
