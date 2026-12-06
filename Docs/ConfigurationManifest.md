# Configuration package manifest

## Package layout

The configuration root may be any existing directory. Each package is an immediate child directory containing a `configuration.json` file and its source files:

```text
<configuration-root>/
└── Example/
    ├── configuration.json
    └── settings.json
```

The package directory name does not select the package; the manifest's `name` does. Names are matched case-insensitively and must be unique across the root. Package directories and source paths cannot traverse symlinks, junctions, or other reparse points. The configuration root itself does not need to be a Git repository.

## Manifest format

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

The JSON is strict: the root allows only `schemaVersion`, `name`, `description`, and `files`; each file entry allows only `source`, `destination`, `installMode`, and `excludeFromGit`. Duplicate or unknown properties are rejected. `schemaVersion` must be integer `1`; `name` and `description` must be nonblank strings; `files` must be a nonempty array.

| Field | Required | Behavior |
|---|---:|---|
| `source` | Yes | Relative path to an existing regular file inside the package. |
| `destination` | Yes | Relative path inside the target project Git worktree. It cannot overlap another manifest destination or a parent/child destination. |
| `installMode` | No | `Copy` (default) or `SymbolicLink`. Values are case-sensitive. |
| `excludeFromGit` | No | `true` by default; when enabled, the installed destination is added to the target worktree's local Git exclude file. |

Paths accept either slash style and are normalized for the current platform. Rooted paths, traversal, empty or dot components, reserved Windows names, Git metadata names, and invalid filename characters are rejected. Source paths are relative to the package directory; destination paths are relative to the target Git worktree.

Every immediate child directory containing `configuration.json` is treated as a package candidate. The installer validates discovered package manifests and reports malformed packages, duplicate names, or missing source files instead of silently ignoring those errors.

## Installation and ownership

Use the manifest `name` as `-Configuration` and pass the external package root as `-ConfigurationRoot` to `Scripts/Install-Configuration.ps1`. Use `-WhatIf` to review the plan before execution.

The installer refuses tracked Git destinations and unsafe destination parents. It does not claim an identical pre-existing file. A different unowned regular file requires `-Force`; an existing symlink or other reparse point is never replaced. A version 2 receipt is stored in the target worktree's Git metadata and verifies the state and filesystem identity of managed objects before an update. A modified managed file remains protected even with `-Force`. Changes to installed files, Git excludes, and receipts are journaled and rolled back together when a handled transaction step fails.
