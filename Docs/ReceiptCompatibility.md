# Receipt format

Installation receipts are safety records, not an index from which missing ownership data is guessed. Project receipts live in each worktree's Git metadata directory, including linked worktrees. User receipts live under `%LOCALAPPDATA%\DeveloperEnvironment\Receipts\`.

## Supported schema

| Scope | Read and discover | Install, update or uninstall |
| --- | --- | --- |
| Project | v4 and v5 | Install/update: v4 for v1 manifests; v5 for supported v2 manifests. Uninstall: v4 and v5, including mixed catalogs. |
| User | v1 and v2 | v1 only |

Project v4 and user v1 keep their existing layouts and name-derived addresses:
`<sha256>.json` over the invariant uppercase display name encoded as UTF-8.
Do not create or migrate receipts manually. The version applies to the whole
receipt, not to individual files. Readers reject unsupported versions and
discovery never writes, renames, removes, or upgrades a receipt.

## Stable receipt representation

Project v5 and user v2 require a display name (`configuration`), a lowercase
reverse-domain `packageId`, a nonempty `installationId` UUID, a UTC
`updatedUtc` timestamp, and `configurationRoot` and `destinationRoot` records
containing absolute paths and filesystem identities. The package ID does not
identify a particular installation, and neither ID replaces a filesystem
identity. The file name is `id-<sha256>.json`, with SHA-256 over the UTF-8 bytes
of `configurationRoot.identity|packageId`. The two receipt directories
separate scopes; namespacing by configuration-root identity separates
unrelated collections. Display-name changes do not change this address.

`files` and `directories` use destinations relative to the recorded
destination root. Files retain filesystem identity and provider/source and
dependency-chain provenance. Directories retain their filesystem identities;
project receipts can also record exact installer-owned `excludePatterns`.

| File strategy | Object type | Meaning of `state` |
| --- | --- | --- |
| `copy` | `Copy` | SHA-256 of the entire file |
| `copy` | `SymbolicLink` | Exact absolute link target |
| `merge` | `Copy` | SHA-256 of the complete owned UTF-8 block, including both markers but not surrounding content or external separators |

Every file records the boolean `createdByInstaller`. Merge files also have a
`merge` object with the resolved `format`, positive `defaultsVersion`, exact
`beginMarker` and `endMarker`, and `separatorBefore` and `separatorAfter`.
Each separator is empty or the exact installer-added line ending; an
installer-created file has no added external separators. Discovery checks the
recorded markers, block and boundaries without consulting current defaults.
Two receipts cannot share a merge destination, even if they agree on the block
hash. Compatible project whole-file claims can still share destinations.

`dependencies` and user `dependents` reference installations by
`scope`, `destinationRootIdentity` and `installationId`, not display names or
receipt filenames. Same-scope relationships stay within the same destination
root. Project installations can depend on project or user installations;
user installations can depend only on user installations. User v2 records
`scope: "user"` and retains `explicitInstall` separately from its holder list.
The readers validate the references' structure; they do not register,
release, or convert holders, or reconcile reciprocal relationships.

## Read-only discovery and execution restrictions

Catalogs verify receipt addresses, reject duplicate installation UUIDs
within the destination, and detect incompatible ownership claims. Discovery
looks for the scoped ID address and for legacy receipts under the current
package name and declared `previousNames`. A legacy match requires the
recorded configuration root, expected address, and installed filesystem
state to validate. Project v4 also requires matching destination and
provider/source chains; an alias match for a copy requires matching source
bytes. User v1 does not record source provenance, so
discovery requires a unique current mapping and matching owned payload.
These checks apply before migration: a changed alias payload is not proof
that the legacy receipt belongs to the current package.
Changes that prevent these checks from proving a match are conflicts, not
permission to adopt a receipt. A caller can additionally require a known
installation UUID. Multiple candidates, including a legacy and stable
candidate together, are reported as conflicts and remain untouched.

Project-only v2 install and update require the durable journal. They write v5
at the stable ID address. A validated legacy match keeps its installation
UUID and dependency provenance; the journal backs up the old receipt and
publishes the new one as one decision. Raising the manifest version does not
permit changing whole-file ownership into managed-section ownership.

Unrelated v1 installs can still use v4 receipts in mixed catalogs. A v1
manifest cannot update a matching v5 installation, and sharing a whole-file
claim with a v5 receipt requires the durable journal and matching
configuration-root identities.
Uninstall validates the full catalog, and uses the durable project journal
when the selection includes v5. An unrelated v5 does not change how a v4-only
selection executes. Linked-worktree exclusion checks can read v5 exclusion
claims without executing the other receipt.

An explicitly published project file uses the optional `published: true`
field in either v4 or v5. Missing means personal ownership. Publication
requires an exclusive claim on a regular copy, including copies with an owned
managed section. Older readers that do not recognize the field reject these
receipts; use a publication-aware module to manage them. Updating a shared
personal file must preserve separate publication claims in the same receipt.

Single-project publication refresh supports both versions. Personal sync
uses v4 receipts and cannot update a shared destination whose other owner
uses v5, even if that receipt also contains an unrelated publication.
Global sync still rejects v5 catalogs and published v4 receipts. Broader
reconciliation is deferred to Stage 7.

Legacy user operations reject v2 receipts, conflicting v2 claims, and
dependency changes involving stable holder identities. A v1 installation
with the same installation UUID as a v2 receipt cannot be updated, explicitly
uninstalled, or released as a dependency, even if the names and destinations
differ. Unrelated valid v1 installations remain usable. User-scoped v2
installation and v2 cross-scope operations are not supported.

## Configuration-root provenance

The `configurationRoot` record contains the original path and filesystem
identity. Read-only discovery for both receipt generations accepts a renamed
or relocated configuration root when its identity is unchanged. The stable
receipt address and recorded bytes are unchanged. A replacement directory
at the same path does not inherit that identity: discovery rejects the
legacy candidate or finds no stable receipt in the replacement root's namespace.
Destination roots and user profiles still require matching paths and
identities; dependency locators and symbolic-link targets must also validate
independently. For example, relocating a source does not authorize retargeting
an installed link.

Global synchronization continues to validate project v4 provenance:

- The same identity at a different path is accepted as a directory rename or move within the same volume and reported as a note.
- A different identity is a `ForeignConfigurationRoot` conflict, even if the package name or path matches. Copying a root, moving it to another volume, or deleting and cloning it at the same path changes identity.

## Git exclude ownership

Current receipts can record the exact Git exclude patterns managed by the installer. Their entries are marked in the local exclude file with comment lines, which Git ignores. Uninstall removes only marked entries after the last receipt owner is removed, preserving untagged user entries and unrelated content.

Receipts created before this ownership record existed do not identify their exclude lines. Such untagged lines are deliberately preserved during uninstall because removing them could delete user-owned content.

## Configuration manifests

Receipt schema versioning is independent of configuration-manifest versioning. Configuration manifests using `schemaVersion: 1` remain supported. See the [configuration manifest reference](ConfigurationManifest.md).

Transaction and recovery safeguards are documented in [installation and receipts](InstallationAndReceipts.md); global provenance checks are covered in [global synchronization](GlobalSynchronization.md).
