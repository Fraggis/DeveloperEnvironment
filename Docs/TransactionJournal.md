# Destination-local transaction journals

Stage 3A implements an internal executor and recovery primitive for regular
file creation, replacement and removal, including receipt creation and
replacement. Nothing in the shipped module calls this code yet. Receipt
versions, ownership rules and public command behavior are unchanged. The
curated build packages only the script helpers the public module loads;
the inactive journal and test harnesses stay in the source checkout.

The existing install executor and uninstall use in-memory records for
created objects, moved originals or receipts, and in-place Git exclusion
edits; Undo-TransactionRecord restores them on handled failures. Sync
already stages replacements beside the target, moves originals aside and
verifies replacement identity across renames. The user installer keeps
original byte snapshots and restores them in place. Stage 3A reuses
receipt identity and relative-path validation, Git path resolution, safe
parent checks, and the stage/backup/checkpoint pattern. The old rollback
routines are not recovery entry points because they depend on live records
or streams.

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

## Stage 3B handoff

No production path uses the durable journal yet. The initial integration
target is a complete project-only install or update. Today its executor
creates worktree directories, applies planned copies or links, edits the
Git exclude file in place, releases obsolete project dependency claims
and moves aside their final-owned destinations, then writes the primary
and affected shared-owner v4 receipts. Existing directory claims and
ordinary obsolete mappings are not removed during install. Handled
rollback runs the in-memory records in reverse, including restoring
parent timestamps when directory contents match. User dependencies can
register before the project write or release an existing registration
after it, including when a manifest no longer lists a user dependency.
Those cases still need a clearly reported whole-transaction legacy
path until Stage 6.

### Shared Git exclude recovery boundary

The worktree Git directory owns the receipts and project journal;
`git rev-parse --git-path info/exclude` can resolve to the *common* Git
directory. A sibling can rely on a pending managed rule even without
changing the exclude file. In an isolated Git fixture, removing a clean
linked worktree deleted its administrative directory and the journal in
it, but an edit to the common exclude file survived. Scanning registered
worktrees alone would make this pending shared state disappear from
discovery.

Proposed: keep the authoritative journal worktree-local and publish a
temporary pending-exclude record in the repository's common Git directory
before the first shared mutation. Bind it to independently resolved Git
metadata and the owner journal's identity. Install, uninstall and sync
must honor overlapping pending state before trusting excludes or receipts;
the record is not a global index or a permanent lock. Missing or
ambiguous owner evidence must block affected operations. The protocol
must durably record that shared state is finalized before releasing the
record, and make cleanup retryable after either record is removed.
Separately, install/update planning now uses the same sibling-receipt
ownership check as uninstall before removing a marked rule. A rule stays
until the final worktree claim is released. This corrects the legacy
planner but does not detect or recover pending transactions.

Alternatives are making the shared Git directory an authoritative
participant, which changes the worktree-local journal design, or leaving
entire transactions that touch shared excludes on the legacy path,
which does not complete linked-worktree integration. A worktree-only
scan can be sufficient only with an explicit limitation that removing
the owner worktree can silently lose overlap evidence.

### Compatibility and write-ahead staging

Legacy project installation requires Windows and usable filesystem
identities, not a local fixed NTFS drive. Applying the Stage 3A eligibility
check as a new installation requirement would reject working
configurations outside that set. Check the worktree and actual Git
metadata volumes separately. Retaining and reporting the complete legacy
transaction outside the verified recovery envelope avoids dropping
support. Wider durable support requires filesystem-specific evidence for
object identity and same-parent moves, not just a successful legacy
install. For example, [Microsoft documents that FAT file IDs can change
on rename and that ReFS's 64-bit IDs are not necessarily unique](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/ns-fileapi-by_handle_file_information#remarks);
the current network API can also [return partial identity data](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-getfileinformationbyhandle#remarks).
An unresolved journal must never trigger legacy fallback.

For versioned production operations, reserve the exact primary and
affected receipt paths and their original states in the initial plan.
Persist each directory or link operation before publishing it; verify
already-created parents by identity and roll back children first. Read
actual installed identities before generating v4 receipt bytes, then
persist and verify the resulting receipt intent and its stage *before*
moving a receipt. A receipt that has not been materialized must remain
untouched. No completion record should be valid until all planned
receipts, payloads, link targets, ownership and excludes validate.

Make preview read-only and use ShouldProcess before recovery; plan again
after recovery. Extend the existing reader and rollback engine rather
than layering a second rollback implementation over the planner. Package
the private helpers only when production invokes them, and verify process
interruption through the packaged public path. Keep Stage 6 coordination
and Stage 7 independent global-sync outcomes separate.
