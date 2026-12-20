# Destination-local transaction journals

Stage 3A implements an internal executor and recovery primitive for regular
file creation, replacement and removal, including receipt creation and
replacement. Nothing in the shipped module calls this code yet. Receipt
versions, ownership rules and public command behavior are unchanged.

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

Integrate recovery before overlapping mutation, at the existing
install/sync/uninstall failure boundaries. Start by mapping one
production planner into the shared journal operations while keeping its
receipt validation, confirmation and reporting contracts. Account for
directory, link and Git exclusion operations and any sync source writes
before putting an entire production transaction under the new protocol.
Do not mix legacy unjournaled mutations into a transaction advertised as
recoverable. Include validation of the actual receipt and payload before
deciding commit, legacy receipt compatibility, packaging the private
helper, and public end-to-end interruption tests. Keep Stage 6
coordination and Stage 7 independent global-sync outcomes separate.
