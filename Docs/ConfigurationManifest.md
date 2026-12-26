# Configuration manifest schema and paths

Configuration packages are maintained separately from the installer. `ConfigurationRoot` is any existing directory containing immediate-child package directories; it need not be a Git repository. The manifest `name` selects a package, case-insensitively, and names must be unique. A package directory must not contain both `manifest.json` and `configuration.json`.

## Package layouts

A glob-based package uses `manifest.json` (or `configuration.json`) and stores source files below `Files`:

```text
<configuration-root>\
└── LLVM\
    ├── manifest.json
    └── Files\
        ├── .github\instructions\coding.md
        └── .vscode\settings.json
```

Example:

```json
{
  "name": "LLVM",
  "description": "LLVM development environment configuration",
  "include": ["**/*"],
  "exclude": ["**/*.bak", "**/*.tmp"],
  "links": [".vscode/*.json", ".github/instructions/**/*.md"]
}
```

`name` and `description` are required nonblank strings. `schemaVersion`, when present, must be integer `1`; it is required in `configuration.json` and optional in `manifest.json`. JSON properties are strict: duplicate and unknown properties are rejected.

| Property | Behavior |
|---|---|
| `include` | Patterns for copies. Defaults to `["**/*"]`; an empty array selects no copies. |
| `exclude` | Patterns excluded from all installation; defaults to empty. |
| `links` | Patterns for symbolic links; defaults to empty. Link patterns can select files outside `include`. |
| `dependencies` | Optional package references; see [dependencies and shared ownership](DependenciesAndSharedOwnership.md). |
| `scope` | `project` (default for existing manifests) or `user`; user destinations are relative to `%USERPROFILE%`. |
| `managedSection` | Optional `beginMarker`/`endMarker` pair for receipt-verified managed sections in user files. |

Only regular files below `Files` are eligible. Their path relative to `Files` becomes the destination. Project destinations are relative to the Git worktree root; user destinations are relative to `%USERPROFILE%`. Hidden files are enumerated. The `Files` tree cannot contain reparse points, even when excluded by patterns.

Patterns match the entire relative path, case-insensitively, with `/` separators. `*` and `?` match within one path component; `**` as a whole component matches zero or more complete components. Thus `**/*` matches both `root.txt` and `nested/root.txt`, and `a/**/b.txt` also matches `a/b.txt`. Wildcards match leading dots. Exclusion wins over link selection, which wins over copy selection. Empty components, absolute paths, `.` and `..`, backslashes, embedded `**`, character classes, and backtick escapes are invalid. Other invalid or reserved Windows path components are rejected. There is no negation or brace expansion.

Links point to files in the package source. Moving or removing the package files breaks the links. A `-WhatIf` install displays the resolved copy and link actions.

## Legacy explicit mappings

Existing packages may use explicit mappings:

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

`files` must be a nonempty array and cannot be combined with `include`, `exclude`, or `links`. Each v1 entry permits only `source`, `destination`, `installMode`, `excludeFromGit`, and `publishable`.

| Property | Required | Behavior |
|---|---:|---|
| `source` | Yes | Relative path to an existing regular file inside the package directory. |
| `destination` | Yes | Relative path inside the scope root (worktree or user profile); cannot overlap another destination in the same scope. |
| `installMode` | No | `Copy` (default) or `SymbolicLink`; values are case-sensitive. |
| `excludeFromGit` | No | True by default. When enabled, reports whether the destination is ignored or adds it to the worktree's local exclude file. |
| `publishable` | No | False by default. In either schema, marks a project copy or managed section as eligible for explicit `Install-DEConfiguration -Publish` authorization. This flag alone never publishes anything. |

Legacy paths may use either slash style and are normalized for the platform. Rooted paths, traversal, empty or dot components, reserved Windows names, Git metadata names, and invalid filename characters are rejected. Legacy sources are relative to the package directory; glob sources are below `Files`.

Every immediate child with a recognized manifest name is treated as a package candidate. Malformed candidates, duplicate names, missing sources, or unsafe source trees are reported instead of silently ignored.

## Path and destination rules

All package sources and destinations are validated before execution. Destinations are relative to the Git worktree root, not to the supplied `ProjectPath` if it is a subdirectory. Existing tracked Git destinations, unsafe parent directories, reparse-point paths, and overlapping mappings are not overwritten. `-Force` does not bypass those checks.

See [dependencies and shared ownership](DependenciesAndSharedOwnership.md) for dependency file selection and claim conflicts, and [installation and receipts](InstallationAndReceipts.md) for the transaction and ownership rules.

## Manifest schema version 2

New packages can use schema version 2 with an immutable, lowercase reverse-domain-style `id`, a changeable display `name`, optional `previousNames` aliases, and explicit file mappings. Aliases can locate legacy project receipts but do not by themselves prove ownership. Dependencies continue to refer to package names, preserving the existing dependency contract.

```json
{
  "schemaVersion": 2,
  "id": "fraggis.codex",
  "name": "Codex",
  "previousNames": [],
  "description": "Codex user instructions",
  "scope": "user",
  "files": [
    {
      "source": "Files/AGENTS.md",
      "destination": ".codex/AGENTS.md",
      "strategy": "merge",
      "installMode": "Copy",
      "format": "markdown"
    }
  ]
}
```

Every v2 file mapping must declare `strategy` as `copy` or `merge`. Strategy is independent of `installMode`: copy supports `Copy` and `SymbolicLink`; merge requires `Copy`. `format` and paired `markers` overrides are allowed only for merge entries. Without `format`, the destination extension must identify exactly one known format. Markers support the `{PackageId}` token, resolved from the stable package ID. A custom format requires both explicit markers.

V2 installation requires a selected project-scoped v2 package, exclusively
project-scoped dependencies, and a [supported durable project transaction](TransactionJournal.md#invoking-recovery-and-filesystem-compatibility).
A v1 package cannot use a v2 dependency. V2 user installation and personal
synchronization are not supported. Published project files and managed
sections support single-project, source-to-project synchronization. Use
uninstall to release a published claim without removing repository content.

Format defaults are defined in the packaged `Resources/Defaults.json` resource. Its schema and defaults versions, format IDs, extension assignments, merge support, and marker templates are validated while v2 manifests are read. Markdown and PowerShell provide marker defaults. JSON is recognized but does not support marker-based merging; structural JSON merging is not implemented. Unknown extensions require an explicit known format, and duplicate/ambiguous extension assignments in the defaults resource are rejected.

Schema version 1 behavior remains unchanged: `manifest.json` without `schemaVersion` remains v1, `configuration.json` requires an explicit schema version, and v1 glob patterns, explicit mappings, symbolic links, scope, and user-only `managedSection` remain supported. V2 does not support glob selectors or package-level `managedSection`.
