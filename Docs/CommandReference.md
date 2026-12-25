# Command reference

The module exports exactly three commands: `Install-DEConfiguration`, `Sync-DEConfiguration`,
and `Uninstall-DEConfiguration`. The imported module is the authoritative public interface;
forwarding scripts are not provided.

Run `Get-Help <command> -Full` for complete comment-based help. Each command supports standard `-WhatIf` and `-Confirm` behavior.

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

## Install-DEConfiguration

| Parameter | Type | Required/default | Requirements |
|---|---|---|---|
| `ProjectPath` | String | Optional, position 0 | Required for project-scoped packages; omit for a user-scoped package. |
| `ConfigurationRoot` | String | Required, position 1 | Existing directory containing configuration packages. |
| `Configuration` | String | Required, position 2 | Unique package name declared by a manifest; supports contextual completion. |
| `Force` | Switch | False | Allows safe adoption/replacement of unowned regular files only; never overrides ownership or reparse-point checks. |

Install validates the dependency graph and complete destination plan before changes. Project
installs use v4 for legacy manifests and v5 for supported project-only v2 manifests.
V2 installation requires the [durable project transaction](TransactionJournal.md#invoking-recovery-and-filesystem-compatibility).
User installations use separate user receipts.
If the selected manifest declares `scope: "user"`, `ProjectPath` is not used.

## Sync-DEConfiguration

This command has mutually exclusive `Project` and `Global` parameter sets.

### Project scope

| Parameter | Type | Required/default | Position |
|---|---|---|---|
| `ProjectPath` | String | Required | 0 |
| `ConfigurationRoot` | String | Resolved from receipt | 1 |
| `Configuration` | String | Required | 2 |

Project scope preserves the existing bidirectional, receipt-owned synchronization and conflict behavior. It has no direction or force option.

### Global scope

| Parameter | Type | Required/default | Position |
|---|---|---|---|
| `ProjectSearchPath` | String[] | Required | 0 |
| `ConfigurationRoot` | String | Resolved from receipts | 1 |
| `ExcludePath` | String[] | Empty | Named |
| `Direction` | String | `ToSource` | Named |
| `PassThru` | Switch | False | Named |

`Direction` accepts `ToSource`, `ToDestinations`, or `All`. Global scope discovers worktrees and coordinates source, destination, and receipt changes in one transaction. With `-PassThru`, it returns a structured result containing discovery, proposals, conflicts, notes, failures, and planned/executed counts.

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
any selected v5 receipt requires durable execution. Synchronization still requires a v4-only
worktree catalog. Installation,
project synchronization, and uninstall report operations without structured pipeline output. Global
synchronization returns structured output only with `-PassThru`. See the detailed installation,
synchronization, receipt, and [user-scope](UserScopedConfigurations.md) guides linked above.
