# Receipt format

Installation receipts are safety records, not an index from which missing ownership data is guessed. They are stored in each Git worktree's Git metadata directory, including linked worktrees.

## Supported schema

Schema version 4 is the only supported **project installation** receipt format. Version 4 records configuration identity, object types and states, filesystem identities, provider/source provenance, configuration-root path and filesystem identity, and (for current installations) installer-owned Git exclude patterns. User-scoped installations use an independent schema-version-1 receipt under `%LOCALAPPDATA%\DeveloperEnvironment\Receipts\`; see [user-scoped configurations](UserScopedConfigurations.md). The two receipt formats are validated separately.

Version 2, version 3, and all other unsupported versions are rejected clearly before project installation state is changed. The module never upgrades, reinterprets, or rewrites an unsupported receipt. Preserve or inspect the unsupported receipt manually before deciding how to recreate an installation using version 4.

Receipt validation rejects missing, unknown, duplicate, malformed, unsafe, or identity-inconsistent fields. A malformed receipt or ownership conflict stops the operation; ownership is never inferred from package names or filesystem contents alone.

## Configuration-root provenance

The version 4 `configurationRoot` record contains the path and filesystem identity that created the installation. Global synchronization validates identity:

- The same identity at a different path is accepted as a directory rename or move within the same volume and reported as a note.
- A different identity is a `ForeignConfigurationRoot` conflict, even if the package name or path matches. Copying a root, moving it to another volume, or deleting and cloning it at the same path changes identity.

## Git exclude ownership

Current receipts can record the exact Git exclude patterns managed by the installer. Their entries are marked in the local exclude file with comment lines, which Git ignores. Uninstall removes only marked entries after the last receipt owner is removed, preserving untagged user entries and unrelated content.

Receipts created before this ownership record existed do not identify their exclude lines. Such untagged lines are deliberately preserved during uninstall because removing them could delete user-owned content.

## Configuration manifests

Receipt schema versioning is independent of configuration-manifest versioning. Configuration manifests using `schemaVersion: 1` remain supported. See the [configuration manifest reference](ConfigurationManifest.md).

Transaction and recovery safeguards are documented in [installation and receipts](InstallationAndReceipts.md); global provenance checks are covered in [global synchronization](GlobalSynchronization.md).
