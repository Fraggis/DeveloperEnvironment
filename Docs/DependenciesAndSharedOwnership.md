# Dependencies and shared ownership

Both manifest formats may declare an optional `dependencies` array. The package references are resolved from the same `ConfigurationRoot` as the selected package. A dependency's `package` value refers to another manifest's `name`, not its directory name, and matching is case-insensitive.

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

Dependencies resolve recursively and are planned before their consumers. Each package is resolved once. Missing or malformed packages, duplicate declarations, undeclared selected files, unsafe paths, and dependency cycles fail during planning, before project mutation.

When `files` is omitted from a dependency entry, all files declared by that package are consumed. When present, it is an exact list of declared source paths relative to the dependency package directory; it is not a glob and cannot add arbitrary files. Legacy mapping paths use the mapping's `source`. For glob packages, select a source with its package-relative prefix, for example `Files/.github/instructions/testing.md`. An empty list selects no files. Rooted, traversing, invalid, missing, and undeclared selections are rejected.

The selected package and all transitive dependencies form one installation plan. The consumer does not copy dependency definitions into its own package. Each receipt records the consuming configuration and the provider package/source provenance for its claims.

## Shared destinations

Different destinations install normally. Claims on one destination can be shared when all providers agree on deployed content and deployment method. The physical file is installed or synchronized once, while each owning configuration retains its own receipt claim. There is no package precedence or implicit override.

Different content, incompatible methods, stale ownership data, or mismatched provider provenance cause a conflict rather than selecting a winner. Shared claims involving stable project receipts must refer to the same configuration-root identity. Uninstall releases only the selected receipts' claims, including in mixed v4/v5 worktrees; a shared destination remains until its final claim is removed. Shared-source synchronization updates the affected baselines transactionally and still requires a v4-only worktree catalog.

During reinstall, dependency claims no longer selected by the consumer are released in the same transaction. Their destination is removed only if no other receipt claims it. Ordinary managed files removed from a package manifest retain their existing receipt claim until uninstall.

Supported project v2 installation writes version 5 receipts; legacy installs still write version 4. Every file claim records provider and source provenance. A managed section cannot share its destination with another receipt. See [receipt format](ReceiptCompatibility.md).

## Cross-scope dependencies

Manifests may set `"scope": "user"`; omitted scope remains `project`. Project packages may depend on user packages, and user packages may depend on other user packages. A user package cannot depend on a project package because it would make a global installation depend on one worktree. User-scoped packages are omitted from project filesystem plans and project synchronization.

Each user installation has a separate receipt under `%LOCALAPPDATA%\DeveloperEnvironment\Receipts`. It records the user-profile root identity, configuration-root identity, installed file identity and content state, explicit-install ownership, dependency registrations, and user-package dependencies. Each project installation that consumes a user package registers a relationship keyed by its project root identity and installation ID. Multiple projects therefore share one user installation. Project uninstall releases only its own registration; an unneeded dependency is removed only when it has no holders and was not explicitly installed.

User receipts use schema version 1 and do not migrate or rewrite project receipt schema version 4. Missing, stale, inconsistent, or orphaned registrations are conflicts; configuration is preserved for safe recovery. User-scoped synchronization is not supported. User installations and their dependency operations validate ownership and managed content before changing the filesystem.

For manifest field definitions and path selection rules, see the [configuration manifest reference](ConfigurationManifest.md). For install and uninstall safety, see [installation and receipts](InstallationAndReceipts.md).
