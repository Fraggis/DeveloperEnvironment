# User-scoped configurations

Manifests without `scope` remain project-scoped. Their destinations and schema-v4 receipts retain
the existing Git-worktree behavior. A package can opt into user scope with `"scope": "user"`;
its relative destinations are rooted at `%USERPROFILE%`, so installation does not require the
current directory to be a Git repository.

User receipts are separate from Git metadata and are stored under:

```text
%LOCALAPPDATA%\DeveloperEnvironment\Receipts\
```

They identify the configuration package and root, installation, destination files and their
filesystem identities, managed payload hashes, whether files existed before installation, whether
the installer created them, explicit installation state, dependency holders, and update time. User
receipt schema version 1 is independent of project receipt schema version 4; project receipts are
not migrated or rewritten to add scope data.

## Cross-scope dependencies

Project packages may depend on user-scoped packages, and user-scoped packages may depend on other
user-scoped packages. A user-scoped package may not depend on a project-scoped package: a global
installation cannot safely own a project-bound prerequisite. Project dependencies share one
user installation; the user receipt records a holder keyed by the dependent project installation
identity. Uninstalling a project releases only its own holder. Dependency-held user packages are
eligible for removal only when no holders remain; explicit user installation keeps a package
installed independently of dependency holders. Removing the explicit installation while holders
remain clears the explicit flag but leaves the package available to those dependents.

User synchronization is not implemented. User packages are installed or updated by selecting the
package again; they are uninstalled without `ProjectPath`:

```powershell
Install-DEConfiguration -ConfigurationRoot '<configuration-root>' -Configuration Codex
Uninstall-DEConfiguration -Configuration Codex
```

## Managed sections

A package can declare `managedSection` with distinct single-line `beginMarker` and `endMarker`
values. DeveloperEnvironment validates marker uniqueness and ordering and stores the managed block
hash in the user receipt. On update/uninstall, the receipt, section hash, and filesystem identity
must match. Markers without a matching receipt, missing/ambiguous markers, and externally changed
managed content are conflicts; the installer does not guess or repair them. User content outside
the section is retained. The receipt records whether the destination pre-existed; uninstall never
deletes a pre-existing file, and removes an installer-created file only if no content remains.

The Codex package manages only the section delimited by:

```text
<!-- BEGIN DeveloperEnvironment: Codex -->
<!-- END DeveloperEnvironment: Codex -->
```

The `Codex` package does not install or detect the Codex application. Its plain-text instructions
may be installed before Codex is present and remain unchanged if Codex is later removed. Packages
that need its VS Code instruction-file compatibility workflow can declare a dependency on `Codex`;
installing the project package then ensures one shared user-scoped installation is available.

Handled user installation failures restore the prior file and receipt bytes. Filesystem identity or
managed-section conflicts stop updates and uninstall without discarding user content. User receipts
are safety records, not an automatic recovery or synchronization database; preserve and inspect
invalid receipts and reported conflicts before retrying.
