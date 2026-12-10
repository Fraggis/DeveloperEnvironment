# Configuration package manifest

## Package layout

The configuration root may be any existing directory. A glob-based package is an immediate child directory containing a `manifest.json` (or `configuration.json`) and a `Files` directory:

```text
<configuration-root>/
└── LLVM/
    ├── manifest.json
    └── Files/
        ├── .github/instructions/coding.md
        ├── .vscode/settings.json
        └── llvm/toolchain.txt
```

The package directory name does not select the package; the manifest's `name` does. Names are matched case-insensitively and must be unique across the root. A package must not contain both manifest names. The configuration root itself does not need to be a Git repository.

## Dependencies

Either manifest format may declare an optional `dependencies` array. Omitting it preserves the package's existing behavior.

```json
{
  "schemaVersion": 1,
  "name": "LLVM",
  "description": "LLVM development environment configuration",
  "files": [
    { "source": "llvm.md", "destination": ".github/instructions/llvm.md" }
  ],
  "dependencies": [
    {
      "package": "OpenSource",
      "files": [
        ".github/instructions/project-standards.instructions.md",
        ".github/instructions/testing.instructions.md"
      ]
    }
  ]
}
```

`package` is matched case-insensitively against another manifest's `name`. Dependency packages are found directly under the same `ConfigurationRoot`; directory names are not references. Resolution is recursive, dependencies are planned before their consumers, and each package is resolved once. Missing packages, invalid manifests, duplicate declarations, undeclared selected files, and dependency cycles fail during planning before the target project is changed.

If `files` is omitted, every file declared by the dependency manifest is consumed. If present, `files` is an exact list of source paths relative to the dependency package directory. The paths must match files declared by its manifest; they do not support globs or arbitrary filesystem selection. For legacy `files` mappings the selection path is the mapping's `source`. For glob packages, source files live under `Files/`, so a path such as `Files/.github/instructions/testing.md` is selected relative to the package root. Empty `files` arrays are valid and select nothing. Rooted, traversing, invalid, missing, or undeclared paths are rejected.

For example, `OpenSource/configuration.json` can declare the files and destinations:

```json
{
  "schemaVersion": 1,
  "name": "OpenSource",
  "description": "Shared development instructions",
  "files": [
    {
      "source": ".github/instructions/project-standards.instructions.md",
      "destination": ".github/instructions/project-standards.instructions.md"
    },
    {
      "source": ".github/instructions/testing.instructions.md",
      "destination": ".github/instructions/testing.instructions.md"
    }
  ]
}
```

The LLVM manifest consumes only the two listed OpenSource files. Their definitions and contents remain in OpenSource; installation never copies them into LLVM or edits configuration packages. The selected package and its transitive dependencies contribute to one combined installation plan.

Different destinations install normally. Same-destination files with identical content can be deployed once while retaining all providers; their deployment methods must also agree. Different content or incompatible deployment methods cause a conflict. There is no package precedence or automatic override.

## Glob manifest

```json
{
  "schemaVersion": 1,
  "name": "LLVM",
  "description": "LLVM development environment configuration",
  "include": ["**/*"],
  "exclude": ["**/*.bak", "**/*.tmp"],
  "links": [".vscode/*.json", ".github/instructions/**/*.md"]
}
```

`name` and `description` are required nonblank strings. `schemaVersion`, when present, must be integer `1`; it is required in `configuration.json` and optional in `manifest.json`. JSON is strict: duplicate and unknown properties are rejected.

| Field | Behavior |
|---|---|
| `include` | Array of patterns for copies; defaults to `["**/*"]` when omitted. An explicit empty array selects no copies. |
| `exclude` | Array of patterns excluded from all installation; defaults to empty. |
| `links` | Array of patterns for symbolic links; defaults to empty. These patterns also select files not matched by `include`. |

Only regular files under `Files` are eligible, and their paths relative to `Files` become their destination paths in the target worktree. The package manifest is not a source file. Files and directories are enumerated including hidden items; the `Files` directory and its contents must not be reparse points, even if a pattern would exclude them. Selected destination paths must satisfy the same safety rules as legacy destinations below. An empty selection is valid.

Exclusion wins over everything, then a link match wins over a copy match. Files matching neither `include` nor `links` are ignored. Selected files are resolved before execution and sorted by their relative paths using ordinal ordering. `-WhatIf` displays the resolved copy and link actions.

Patterns match the **entire** relative file path, case-insensitively using invariant matching, with `/` separators. `*` matches zero or more characters within one component, `?` matches one character within one component, and `**` as an entire component matches zero or more complete path components. Thus `**/*` matches both `root.txt` and `nested/root.txt`, `a/**/b.txt` also matches `a/b.txt`, and `a/**` matches files anywhere beneath `a`. Wildcards match leading dots. Empty components, absolute paths, `.` or `..`, backslashes, embedded `**`, character classes (`[` or `]`), and backtick escapes are invalid; other Windows-invalid or reserved path components are also rejected. Patterns do not support negation or brace expansion.

Glob-selected destinations are excluded from Git locally, as with the default legacy setting. Symbolic links point to the source files in the configuration repository: that location must remain available, and moving or removing it breaks the links.

## Legacy explicit mappings

Existing packages using explicit mappings remain supported:

```json
{
  "schemaVersion": 1,
  "name": "Example",
  "description": "Local development settings",
  "files": [
    {
      "source": "settings.json",
      "destination": ".vscode/settings.json",
      "installMode": "Copy",
      "excludeFromGit": true
    }
  ]
}
```

`files` must be a nonempty array and cannot be combined with `include`, `exclude`, or `links`. Each file entry allows only `source`, `destination`, `installMode`, and `excludeFromGit`. Legacy source paths are relative to the package directory, not `Files`.

| Field | Required | Behavior |
|---|---:|---|
| `source` | Yes | Relative path to an existing regular file inside the package. |
| `destination` | Yes | Relative path inside the target project Git worktree. It cannot overlap another manifest destination or a parent/child destination. |
| `installMode` | No | `Copy` (default) or `SymbolicLink`. Values are case-sensitive. |
| `excludeFromGit` | No | `true` by default; when enabled, the installer reports whether the destination is already ignored or adds it to the target worktree's local Git exclude file. |

Paths accept either slash style and are normalized for the current platform. Rooted paths, traversal, empty or dot components, reserved Windows names, Git metadata names, and invalid filename characters are rejected. Source paths are relative to the package directory; destination paths are relative to the target Git worktree.

Git exclusion reporting distinguishes entries already present in the local exclude file from paths covered by an effective Git ignore rule. `-WhatIf` reports the same planned outcomes without writing the exclude file.

Every immediate child directory containing either manifest name is treated as a package candidate. The installer validates discovered package manifests and reports malformed packages, duplicate names, missing source files, or unsafe source trees instead of silently ignoring those errors.

## Installation and ownership

Use the requested manifest `name` as `-Configuration` and pass the external package root as `-ConfigurationRoot` to `Scripts/Install-Configuration.ps1`. Dependencies are looked up in that same root. Use `-WhatIf` to review the combined plan before execution.

The installer refuses tracked Git destinations and unsafe destination parents. An identical unowned regular copy remains unmanaged unless `-Force` adopts it without replacement or rewriting. Adoption transfers management responsibility to the installer: a version 4 receipt records its expected content, filesystem identity, and provider provenance, and later managed updates use receipt-backed validation. A different unowned regular file requires `-Force` and is replaced using a temporary backup, not adopted. Existing symlinks and other reparse points are never replaced or adopted. Externally modified or replaced managed objects remain protected even with `-Force`. Changes to installed files, Git excludes, and every affected receipt are journaled and rolled back together when a handled transaction step fails.

File statuses distinguish unmanaged unchanged objects from managed ones. The summary counts installed, updated (including replacements), adopted, and unchanged selected files and their resulting ownership; `-WhatIf` labels these as planned outcomes and writes nothing.

## Bidirectional synchronization

Run `Scripts/Sync-Configuration.ps1` with the same `ProjectPath`, `ConfigurationRoot`, and `Configuration` selection arguments. Synchronization is bidirectional; there is no direction or force parameter. It only acts on files owned by the selected configuration's version 2 or later receipt. Version 3 and later provenance resolves dependency files against their actual provider package and source-relative path. The receipt's per-file SHA-256 `state` is reused as the common baseline, and its destination and filesystem identity continue to authorize the project copy. A shared source is synchronized once, with affected receipt baselines updated transactionally. If different provider sources would diverge, synchronization reports a conflict instead of choosing one.

For baseline hash **B**, current source hash **S**, and current project hash **P**:

| Source vs baseline | Project vs baseline | Result |
|---|---|---|
| Unchanged | Unchanged | No action |
| Changed | Unchanged | Copy source to project |
| Unchanged | Changed | Copy project to source |
| Changed | Changed identically | No content transfer; advance the common baseline |
| Changed | Changed differently | Conflict; preserve both copies and leave that baseline unchanged |

These decisions use hashes, not timestamps. Conflicts are not merged or resolved automatically. If either copy is missing, it is reported as a deletion conflict and the surviving copy is preserved. A receipt-owned path removed from or no longer selected by the current manifest is also reported as a conflict rather than silently deleted or recreated.

Bidirectional synchronization is initially limited to regular copy-managed files. Symbolic-link-managed files are explicitly reported as unsupported; synchronization will not read through, replace, or overwrite their links. Unsafe reparse-point paths and project files whose recorded filesystem identity no longer matches are rejected. `-WhatIf` displays the complete action plan and planned counts without changing files or receipts. `-Confirm` uses standard PowerShell confirmation.

Replacements are staged beside their target and backed up. The receipt baseline is written only after all planned file replacements have succeeded; handled failures roll back both directions and the receipt. An interrupted process or a concurrent filesystem change may require manual inspection of a reported backup before retrying. Changes copied from the project into the configuration depot remain ordinary working-tree changes; synchronization does not stage, commit, or otherwise manipulate Git history.

## Global synchronization

`Scripts/Sync-AllConfigurations.ps1 -ConfigurationRoot <path> -ProjectSearchPath <path[]> [-ExcludePath <path[]>] [-Direction ToSource|ToDestinations|All] [-PassThru]` coordinates every installation that was created from one configuration root. The default direction is `ToSource`.

**Discovery.** Receipts are stored per worktree in the Git directory. Discovery therefore scans:

- each search path, for Git worktrees
- any repository that contains a search path
- the linked worktrees of each discovered repository

Repository detection looks for a `.git` marker and then asks Git, so it does not depend on localized Git messages. A Git failure after a marker is found blocks the operation. Nested reparse points and `-ExcludePath` directories are not traversed. They are listed in `Discovery.SkippedPaths`, and `Discovery.Complete` becomes `$false`. Repositories without receipts are listed in `Discovery.RepositoriesWithoutInstallations`.

Every receipt is validated with the same catalog rules as installation, including shared-claim consistency. These block the operation:

| Conflict | Cause |
|---|---|
| `InvalidReceipt` | An invalid receipt. |
| `UnsupportedReceipt` | A version 1 receipt. |
| `UnverifiedConfigurationRoot` | A version 2 or 3 receipt. |
| `ForeignConfigurationRoot` | A receipt from another root. |
| `UnresolvedConfiguration` | A receipt from this root whose package cannot be resolved. |
| `AmbiguousInstallation` | The same worktree reached through two different paths. |
| `Discovery` | A missing linked worktree that still has receipts, unreadable worktree metadata, or an enumeration failure. |

**Configuration root identity.** A version 4 receipt records `configurationRoot.path` and `configurationRoot.identity`, the filesystem identity of the root directory. An installation belongs to the selected root only when the identities match:

- A matching identity at a different path means the root was renamed or moved within its volume. It is accepted with a note.
- A different identity is foreign, even when a package of the same name exists in the selected root. This includes a root that was copied, moved to another volume, or deleted and cloned again.

The origin of an older receipt is never inferred. Reinstall from the correct root to migrate it.

**Mapping.** Each receipt claim is matched against the current manifest closure of its configuration:

- The claim must still be selected, and it must use the same deployment method.
- The claim must record exactly the current provider package and source-relative path.

Files are grouped by their actual provider source path and by physical destination (project root plus destination). A physical destination claimed by several receipts is processed once, and all of its claims are updated together.

**Decisions.** For baseline **B**, source **S** and each installed destination **D**:

| Direction | Condition | Result |
|---|---|---|
| ToSource | `D = B` or `D = S` | Not a contribution |
| ToSource | `D ≠ B`, `D ≠ S`, `S = B` | Contribution; one distinct contributed content updates the source |
| ToSource | Contributions with different content | `DivergentDestinationChanges` conflict |
| ToSource | `D ≠ B`, `S ≠ B`, `D` equals the single contributed content | Agrees with the collected change; reported as already matching, not a contributor |
| ToSource | `D ≠ B`, `D ≠ S`, `S ≠ B`, otherwise | `SourceAndDestinationChanged` conflict |
| ToDestinations | `D = S` | `AlreadyCurrent`; baseline advanced to `S` |
| ToDestinations | `D = B`, `S ≠ B` | `Planned`, then `Updated`; baseline set to `S` |
| ToDestinations | `D ≠ B`, `S = B` | `LocallyModified`; the destination is ahead of the source. It is preserved, not distributed, and does not block |
| ToDestinations | `D ≠ B`, `D ≠ S`, `S ≠ B` | `DestinationModified` conflict; destination preserved |

After `ToSource`, only destinations matching the resulting source content advance their baselines. Destinations that still hold the old content keep their old baseline. A later `ToDestinations` therefore sees a source change, not a destination change, and a repeated `ToSource` reports no changes. `All` applies distribution to the collected source state within the same plan. A file whose sources from different providers would diverge is a `SharedProviderDivergence` conflict.

These conditions are also blocking conflicts:

- stale or remapped claims
- missing, replaced, or modified destinations
- missing or unsafe sources
- unsafe destination paths
- duplicate filesystem identities across participants

Any conflict blocks the entire operation before mutation. Conflicts never fall back to discovery order or package and project names. Symbolic-link-managed destinations and manifest-selected destinations that are not installed are reported as not synchronized.

**Results.** Outcomes separate planning from execution:

| Outcome | Meaning |
|---|---|
| `Planned` | A valid proposed change. |
| `Updated` | The change has been committed. |
| `NotExecuted` | A valid proposal in a blocked or failed run. |
| `Conflict` | The change is in conflict. |
| `Blocked` | The change was not evaluated because of a related validation failure. |
| `AlreadyCurrent` | No change is needed. |
| `LocallyModified` | The destination is ahead of an unchanged source and was preserved. |

`SourceUpdateProposed` and `UpdateProposed` mark proposals. `SourceUpdated` and `DestinationUpdated` are true only after commit. `Summary.Planned` and `Summary.Executed` count source, destination, baseline, and receipt updates separately.

A blocked plan throws `GlobalSynchronizationBlocked`, with or without `-WhatIf`. A handled execution failure throws `GlobalSynchronizationFailed`; if rollback fails, it throws `GlobalSynchronizationRollbackFailed`. Each error's `TargetObject` is the full result. After an execution failure, the result's `Failure` member contains:

- the original error
- rollback errors
- affected paths
- per-journal-record rollback status and backup and staging paths
- recovery instructions

**Transactions.** Execution first re-verifies receipts, including their configuration root identity, along with affected destinations and sources. It then writes sources, destinations, and finally receipts with one shared journal. Every write uses the per-project staging, backup, and identity checks. Receipts keep their schema version, configuration root, installation ID, and provenance; only the baselines and identities of affected claims change. Handled failures roll back every journaled replacement in reverse order, and backups are removed only after commit. Atomicity across processes and volumes is not guaranteed. Interruptions or a failed rollback require manual recovery from the reported backup paths.

## Uninstall

Run `Scripts/Uninstall-Configuration.ps1` with `ProjectPath` and `Configuration`; no package root or manifest is needed. A version 2 or later receipt is required because version 1 does not record filesystem identities. Before removing anything, uninstall verifies the recorded type, hash or link target, and identity of every present managed object, and the identities of installer-created directories. Missing objects are reported and skipped. Modified or replaced objects, invalid receipts, and unsafe paths stop the operation. Links are never followed, and their targets need not exist.

Each version 3 or 4 receipt represents one consuming configuration's claims. Version 4 adds a root `configurationRoot` object recording the path and filesystem identity of the configuration root it was installed from; it is used only to establish global synchronization participation. Reinstalling records the root even when no file changes, and reinstalling from a different root re-points it. Sharing or synchronizing a receipt never adds or changes its origin. A file's `provenance` array records its provider package, source-relative path, and dependency chains; the receipt's `configuration` identifies the consumer. Shared receipts are accepted only when type, content/target state, and filesystem identity match. Updating or synchronizing a shared destination updates the affected receipts in the same transaction. Uninstall releases only its own claim and preserves a destination while any other receipt claims it. Direct installation of a dependency creates a separate claim, so uninstalling a consumer or that dependency alone cannot remove files still needed by another installed configuration. The last owner's uninstall performs the existing identity-checked staged removal.

On reinstall, dependency-provided claims no longer selected by the consumer are released transactionally. Their destination is removed only when no other receipt claims it; otherwise it is preserved for the remaining owners. The old receipt state and filesystem identity are checked before release, and handled failures restore both the receipt and any staged destination. Ordinary files previously managed by a configuration but later removed from its manifest retain the existing behavior: their receipt ownership is preserved until explicit uninstall.

Version 1 receipts are never upgraded into update or uninstall authority. A version 2 receipt remains a valid single-owner receipt; reinstalling/updating it upgrades it to version 4. Synchronizing a v2 receipt preserves schema version 2 because it has no recorded provider provenance; reinstallation is required to upgrade it. Before sharing a v2 claim, the installer must verify the current manifest mapping, source bytes, installed state, and filesystem identity, then upgrade the related receipt in the same transaction. If that mapping cannot be proven, sharing is refused. Old entries retained in a migrated receipt without a current source mapping remain owned by that receipt but cannot be shared or synchronized as dependency sources until reinstalled with verifiable provenance.

Only empty, identity-matching installer-created directories are removed; pre-existing directories and directories containing user data are kept. Git exclusions are retained because the receipt does not establish exclusive ownership of them. `-WhatIf` previews without changes and `-Confirm` uses standard PowerShell confirmation. Same-volume staging preserves identities for rollback of handled failures before receipt removal; failed rollback, interruption, concurrent changes, or post-commit cleanup failures require manual inspection.
