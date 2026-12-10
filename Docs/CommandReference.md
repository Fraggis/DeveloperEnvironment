# Command reference

The module exports exactly four commands: `Install-Configuration`, `Sync-Configuration`, `Sync-AllConfigurations`, and `Uninstall-Configuration`. Each command has one parameter set (`__AllParameterSets`); `-WhatIf` and `-Confirm` are the standard common parameters provided by `SupportsShouldProcess`.

Run `Get-Help <command> -Full` for complete parameter descriptions, examples, output details, error conditions, and links.

## Install-Configuration

Installs a manifest-selected package and its resolved dependencies into a Git worktree. It creates receipt-backed ownership; it does not synchronize later edits.

| Parameter | Type | Required/default | Requirements |
|---|---|---|---|
| `ProjectPath` | String | Required | Existing directory in the target Git worktree. |
| `ConfigurationRoot` | String | Required | Existing directory containing package directories. |
| `Configuration` | String | Required | Unique package `name` declared by a manifest; case-insensitive match. |
| `Force` | Switch | False | Allows safe adoption/replacement of unowned regular files only; never overrides ownership or reparse-point checks. |
| `WhatIf` | Switch | False | Previews the combined plan without mutation. |
| `Confirm` | Switch | Prompt behavior | Controls confirmation before execution; use `-Confirm:$false` to suppress. |

## Sync-Configuration

Synchronizes eligible receipt-owned copies bidirectionally with their source files.

| Parameter | Type | Required/default | Requirements |
|---|---|---|---|
| `ProjectPath` | String | Required | Existing directory in the target Git worktree. |
| `ConfigurationRoot` | String | Required | Existing root used by the installation. |
| `Configuration` | String | Required | Configuration name recorded by the receipt; case-insensitive match. |
| `WhatIf` | Switch | False | Reports the plan without mutation. |
| `Confirm` | Switch | Prompt behavior | Controls confirmation before execution. |

## Sync-AllConfigurations

Discovers installations from one configuration root and coordinates the selected synchronization direction.

| Parameter | Type | Required/default | Requirements |
|---|---|---|---|
| `ConfigurationRoot` | String | Required | Existing configuration root. |
| `ProjectSearchPath` | String[] | Required | One or more existing directories to search for Git worktrees. |
| `ExcludePath` | String[] | Empty | Optional directories below a search root to omit from recursive discovery. |
| `Direction` | String | `ToSource` | ValidateSet: `ToSource`, `ToDestinations`, or `All`. |
| `PassThru` | Switch | False | Returns the structured global result object. |
| `WhatIf` | Switch | False | Plans without mutation; conflicts still raise a blocking error. |
| `Confirm` | Switch | Prompt behavior | Controls confirmation before a non-empty transaction. |

With `-PassThru`, the result includes status, discovery details, project/source/destination outcomes, conflicts, notes, failure details, and separate planned/executed counts. See [global synchronization](GlobalSynchronization.md).

## Uninstall-Configuration

Removes one configuration's validated receipt claims and objects that no other receipt owns.

| Parameter | Type | Required/default | Requirements |
|---|---|---|---|
| `ProjectPath` | String | Required | Existing directory in the target Git worktree. |
| `Configuration` | String | Required | Configuration name recorded by the receipt; case-insensitive match. |
| `WhatIf` | Switch | False | Previews removals without mutation. |
| `Confirm` | Switch | Prompt behavior | Controls confirmation before execution. |

## General requirements and behavior

Configuration operations require Windows, PowerShell 7.1 or later, Git, and reliable filesystem object identities. Project paths may point to a worktree subdirectory; destinations remain rooted at the worktree root. Configuration roots and search paths must exist. `Direction` is validated against its three exact values. Receipt versions 2, 3, and 4 are supported; see [receipt compatibility](ReceiptCompatibility.md).

All commands support `-WhatIf` and `-Confirm`. Installation, per-project synchronization, and uninstall report operations but do not return structured results. Global synchronization returns a structured result only with `-PassThru`. Important errors include receipt and manifest validation failures, ownership conflicts, unsupported receipt versions, root provenance conflicts, and the blocking global synchronization error `GlobalSynchronizationBlocked`.

Examples use the module commands, not the compatibility scripts. See [installation and receipts](InstallationAndReceipts.md), [per-project synchronization](PerProjectSynchronization.md), and [global synchronization](GlobalSynchronization.md) for safety and conflict details.
