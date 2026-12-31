# Command reference

The module exports `Get-DEEngineeringPreflight`, `Install-DEConfiguration`,
`Sync-DEConfiguration`, and `Uninstall-DEConfiguration`. The imported module is the authoritative public interface;
forwarding scripts are not provided.

Run `Get-Help <command> -Full` for complete comment-based help. The modifying commands support standard `-WhatIf` and `-Confirm` behavior.

## Naming convention

Public commands use PowerShell's `Verb-Noun` form with a specific, singular noun:
`Verb-DEConfiguration`. `DE` is the concise product-derived prefix for DeveloperEnvironment; it
distinguishes the otherwise generic `Configuration` noun while keeping command names readable.
`DevEnv` and the full `DeveloperEnvironment` prefix were considered, but add length without
improving identification in this module.

`Install`, `Sync`, and `Uninstall` are approved PowerShell verbs. In particular, `Sync` is
approved in the Data group and accurately describes both the existing bidirectional project
operation and coordinated global synchronization. The supported PowerShell version's `Get-Verb`
list is also checked by the module tests.

## Parameter ordering

Project-scoped positional arguments follow `ProjectPath`, `ConfigurationRoot`, then `Configuration`. Global synchronization positional arguments follow `ProjectSearchPath`, then `ConfigurationRoot`; global-only options are named parameters. Prefer named parameters in scripts.

## Get-DEEngineeringPreflight

Inspect one Git worktree, its installed configurations and their user dependencies.
Use `-UserConfiguration` to name additional user packages relevant to the
invocation (for example, the active client's shared instructions). Omitting it
does not attest to unrelated shared-user packages. The command does not select
or install new packages, fetch, recover journals, or apply any plan.

```powershell
$record = Get-DEEngineeringPreflight -ProjectPath '<worktree>' `
    -ConfigurationRoot '<clean source checkout>' -SourceRepository $approvedOrigin `
    -SourceRevision $approvedCommit -UserConfiguration Codex
$record.portable | ConvertTo-Json -Depth 10 -Compress
```

The caller supplies the approved origin URL and full commit ID after resolving
its approved rolling ref or pin. The producer compares the local origin and
HEAD and checks worktree cleanliness before and after inspection. It does not
verify remote freshness or approve the source. Use a trusted, ordinary source
checkout (no sparse/assume-unchanged entries, ignored files or local content
filters that change the meaning of the checkout). Inspection is a point-in-time
observation, not a transaction or an atomic snapshot. Rerun after relevant
changes; the consuming integration owns freshness and invocation binding.

The success stream returns one record with schema
`developer-environment.engineering-preflight`, version `1`. Parameter binding
errors are PowerShell errors, not records. Inspect `status`, not process exit:

| Status | Meaning |
| --- | --- |
| `up-to-date` | Inspected receipt-backed packages have no applicable changes in preview. |
| `update-required` | An existing package's preview proposes changes. Review its operation and file actions before separately authorizing an installer command. |
| `conflict` | An existing discovery or planner rule detected conflicting state. |
| `unavailable` | Required evidence could not be established; do not treat partial results as a pass. |
| `not-managed` | No project receipt or requested user package was observed; not proof of client configuration. |

Per-check statuses also include `observed` for successful discovery and
`not-requested` for unselected shared-user coverage. Aggregate precedence is
conflict, unavailable, update required, up to date, then not managed.
The local record includes the worktree and Git directory, project HEAD,
approved-source inputs, receipt paths and SHA-256 receipt hashes, installation
identity, ownership/coverage, plan actions and available payload/file hashes.
Project expected payload hashes identify source bytes, not complete rendered
managed-section files. Observed file hashes are absent where planning does not
read file bytes (for example, validated symbolic links). Local diagnostics
may include paths. The plan is advisory, never an apply token.

The embedded `portable` record (or the sole result with `-Portable`) is an
allowlist: schema, version, projection, producer-generated observation ID,
timing, overall status, check kinds/statuses and explicit `not-observed`
values for client discovery, role dispatch and execution capabilities. It
contains no source locator or revision, paths, package names, receipt IDs,
hashes or diagnostics. Bind it to the private local record using its
observation ID. This is not a native thread or invocation identifier and
cannot establish what a client actually discovered, dispatched or executed.

## Install-DEConfiguration

| Parameter | Type | Required/default | Requirements |
|---|---|---|---|
| `ProjectPath` | String | Optional, position 0 | Required for project-scoped packages; omit for a user-scoped package. |
| `ConfigurationRoot` | String | Required, position 1 | Existing directory containing configuration packages. |
| `Configuration` | String | Required, position 2 | Unique package name declared by a manifest; supports contextual completion. |
| `Force` | Switch | False | Allows safe adoption/replacement of unowned regular files only; never overrides ownership or reparse-point checks. |
| `Publish` | String[] | Empty | Authorizes the named worktree-relative paths for publication in this worktree. Each path must have an explicit manifest mapping with `"publishable": true`. |

Install validates the dependency graph and complete destination plan before changes. Project
installs use v4 for legacy manifests and v5 for supported project-only v2 manifests.
V2 installation requires the [durable project transaction](TransactionJournal.md#invoking-recovery-and-filesystem-compatibility).
User installations use separate user receipts.
If the selected manifest declares `scope: "user"`, `ProjectPath` is not used.
Publication can adopt an identical, clean tracked file without rewriting it, or
convert a matching personal installation while releasing only exclusions no
other installation needs. Neither eligibility, a dependency nor `-Force`
authorizes publication. See [publication](InstallationAndReceipts.md#publish-selected-files-as-repository-content).

## Sync-DEConfiguration

This command has mutually exclusive `Project` and `Global` parameter sets.

### Project scope

| Parameter | Type | Required/default | Position |
|---|---|---|---|
| `ProjectPath` | String | Required | 0 |
| `ConfigurationRoot` | String | Resolved from receipt | 1 |
| `Configuration` | String | Required | 2 |
| `Direction` | String | Omit for personal sync; published files accept `ToDestinations` | Named |

Personal sync remains bidirectional. For a published installation, project
sync refreshes only published files from the authoritative collection; it
never collects repository edits. Omit `Direction` or specify
`ToDestinations`. See [per-project synchronization](PerProjectSynchronization.md).

### Global scope

| Parameter | Type | Required/default | Position |
|---|---|---|---|
| `ProjectSearchPath` | String[] | Required | 0 |
| `ConfigurationRoot` | String | Resolved from receipts | 1 |
| `ExcludePath` | String[] | Empty | Named |
| `Direction` | String | `ToSource` | Named |
| `PassThru` | Switch | False | Named |

`Direction` accepts `ToSource`, `ToDestinations`, or `All`. Global scope discovers worktrees and coordinates source, destination, and receipt changes in one transaction. With `-PassThru`, it returns a structured result containing discovery, proposals, conflicts, notes, failures, and planned/executed counts.
Discovery of a published installation blocks global synchronization. Use
per-project refresh instead.

Project-only parameters cannot be combined with global-only parameters. Supplying `ProjectPath` selects project scope; supplying `ProjectSearchPath` selects global scope. Common `-WhatIf` and `-Confirm` options apply to either scope. Use `-Verbose` for individual already-current files and discovery details.

```powershell
Sync-DEConfiguration -ProjectPath '<project>' -ConfigurationRoot '<configuration-root>' -Configuration Example -WhatIf
Sync-DEConfiguration -ProjectPath '<project>' -Configuration Example -WhatIf
Sync-DEConfiguration -ProjectSearchPath '<projects-root>' -Direction All -WhatIf -PassThru
Sync-DEConfiguration -ProjectSearchPath '<projects-root>' -ConfigurationRoot '<configuration-root>' -Direction All -WhatIf -PassThru
Sync-DEConfiguration '<projects-root>' '<configuration-root>' -Direction All -WhatIf -PassThru
```

## Uninstall-DEConfiguration

| Parameter | Type | Required/default | Position |
|---|---|---|---|
| `ProjectPath` | String | Optional; omit for user scope | 0 |
| `Configuration` | String | Optional; omitted means all installations in selected scope | 1 |

Uninstall uses validated receipt ownership. Shared resources remain while another receipt claims them; an omitted configuration removes every installation in one transaction. Configuration name completion is based on valid project receipts.
Published files remain in the worktree; uninstall releases only their management.

Without `ProjectPath`, uninstall operates on user-scoped receipts. Explicit installations remain while
dependent installations hold them; removing the final dependent may release a dependency-only user
installation. User scope does not support synchronization.

```powershell
Uninstall-DEConfiguration -ProjectPath '<project>' -Configuration Example -WhatIf
Uninstall-DEConfiguration -ProjectPath '<project>' -WhatIf
```

For the separate receipt-only repair and interrupted-transaction recovery
parameter sets, see [Retire a deleted project registration](UserScopedConfigurations.md#retire-a-deleted-project-registration).

## Requirements and behavior

Configuration operations require Windows, PowerShell 7.7.1 or later, Git, and reliable filesystem object identities. Project paths may point to worktree subdirectories; destinations remain rooted at the worktree root. Configuration roots and search paths must exist.

Project receipts use schema version 4 or 5; user installations write their separate schema version 1.
Manifest and receipt versioning are independent. Project uninstall supports mixed v4/v5 catalogs;
any selected v5 receipt or publication requires durable execution. Personal sync
uses v4 receipts; single-project publication refresh supports both v4 and v5
project receipts. Global sync is limited to personal v4 installations. Installation,
project synchronization, and uninstall report operations without structured pipeline output. Global
synchronization returns structured output only with `-PassThru`. See the detailed installation,
synchronization, receipt, and [user-scope](UserScopedConfigurations.md) guides linked above.
