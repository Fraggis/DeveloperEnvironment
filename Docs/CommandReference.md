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
| `ProjectPath` | String | Required, position 0 | Existing directory in the target Git worktree. |
| `ConfigurationRoot` | String | Required, position 1 | Existing directory containing configuration packages. |
| `Configuration` | String | Required, position 2 | Unique package name declared by a manifest; supports contextual completion. |
| `Force` | Switch | False | Allows safe adoption/replacement of unowned regular files only; never overrides ownership or reparse-point checks. |

Install validates the dependency graph and complete destination plan before changes, then records v4 ownership receipts transactionally.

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
| `ProjectPath` | String | Required | 0 |
| `Configuration` | String | Optional; omitted means all installed configurations | 1 |

Uninstall uses validated receipt ownership. Shared resources remain while another receipt claims them; an omitted configuration removes every installation in one transaction. Configuration name completion is based on valid project receipts.

```powershell
Uninstall-DEConfiguration -ProjectPath '<project>' -Configuration Example -WhatIf
Uninstall-DEConfiguration -ProjectPath '<project>' -WhatIf
```

## Requirements and behavior

Configuration operations require Windows, PowerShell 7.7.1 or later, Git, and reliable filesystem object identities. Project paths may point to worktree subdirectories; destinations remain rooted at the worktree root. Configuration roots and search paths must exist.

Receipts use schema version 4 only. Configuration manifests may use `schemaVersion: 1`; this is independent of receipt schema versioning. Installation, project synchronization, and uninstall report operations without structured pipeline output. Global synchronization returns structured output only with `-PassThru`. See the detailed installation, synchronization, and receipt guides linked above.
