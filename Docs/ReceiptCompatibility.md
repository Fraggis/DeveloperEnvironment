# Receipt compatibility

Receipts are safety records, not an index from which missing ownership data is guessed. They are stored in each Git worktree's Git metadata directory. Installation writes the current receipt version; synchronization preserves the existing receipt schema version.

| Receipt version | Recorded capabilities | Compatibility |
|---|---|---|
| 2 | Object identity and single-owner file state; no provider provenance or configuration-root origin. | Usable for single-owner synchronization and uninstall. Sharing requires verified mapping. Global sync cannot verify root participation. |
| 3 | Provider package/source provenance and dependency claims; no configuration-root origin. | Usable for per-project synchronization and uninstall. Global sync reports `UnverifiedConfigurationRoot`. |
| 4 | Provider provenance plus configuration-root path and filesystem identity. | Required for global synchronization and root participation checks. |

Versions 2, 3, and 4 are supported. Other receipt versions are rejected as invalid, without modifying the receipt. Versions 2 and 3 remain supported for existing per-project operations; reinstalling through the current installer records version 4 and its configuration-root provenance.

## Compatibility limitations

Version 2 is a valid single-owner receipt without provider provenance. Per-project synchronization preserves v2. Before sharing a v2 claim, the installer verifies the current manifest mapping, source bytes, installed state, and filesystem identity, then upgrades related claims transactionally. If mapping cannot be proven, sharing is refused. Entries without a current source mapping remain owned by their receipt but cannot be shared or synchronized as dependency sources until a verifiable mapping is restored.

Versions 3 and 4 record provider provenance. Only v4 records configuration-root origin. Global synchronization never infers an older receipt's origin from package name or path; version 2 and 3 receipts produce `UnverifiedConfigurationRoot`. Reinstall the installation from its owning root to record v4 provenance. A matching v4 root identity at a different path is accepted as a same-volume rename; a copied root or move to another volume has a different identity even at the original path.

Reinstalling does not bypass modified-object, identity, ownership, or receipt validation. Inspect conflicts and recovery warnings before retrying. See [installation and receipts](InstallationAndReceipts.md) for transactional safeguards and [global synchronization](GlobalSynchronization.md) for provenance conflicts.
