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

Different content, incompatible methods, stale ownership data, or mismatched provider provenance cause a conflict rather than selecting a winner. Shared-source synchronization updates the affected baselines transactionally. Uninstall releases only the selected configuration's claim; a shared destination remains until its final claim is removed.

During reinstall, dependency claims no longer selected by the consumer are released in the same transaction. Their destination is removed only if no other receipt claims it. Ordinary managed files removed from a package manifest retain their existing receipt claim until uninstall.

Version 2 receipts can represent single-owner installations but lack provider provenance. Before a v2 claim can be shared, the installer must verify the mapping, source bytes, installed state, and filesystem identity. If it cannot prove the mapping, sharing is refused. See [receipt compatibility](ReceiptCompatibility.md).

For manifest field definitions and path selection rules, see the [configuration manifest reference](ConfigurationManifest.md). For install and uninstall safety, see [installation and receipts](InstallationAndReceipts.md).
