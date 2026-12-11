# DeveloperEnvironment

DeveloperEnvironment is a PowerShell module for installing configuration packages into Git worktrees, synchronizing installed copies with their sources, and safely uninstalling receipt-owned files.

The module manages files declared by configuration packages; it does not clone repositories, edit Git history, or automatically merge conflicting edits. The repository includes an illustrative collection; users maintain their own configurations separately.

## Requirements

- Windows, PowerShell 7.7.1 or later, and Git available on `PATH`.
- A Git worktree for installation, project synchronization, and uninstallation.
- Windows Developer Mode or elevated privileges may be needed to create symbolic links.

## Install and import

Make the `DeveloperEnvironment` module directory available beneath a directory listed in `$env:PSModulePath`. For a repository checkout, the checkout itself is the module directory. For a curated local package, see [Development and packaging](Docs/Development.md).

Import by module name, independent of the current working directory:

```powershell
Import-Module DeveloperEnvironment -ErrorAction Stop
```

The module is the only supported public interface. It exports `Install-DEConfiguration`,
`Sync-DEConfiguration`, and `Uninstall-DEConfiguration`. The `DEConfiguration` noun uses a
concise prefix derived from DeveloperEnvironment; each command uses an approved PowerShell verb.
See the [command reference](Docs/CommandReference.md) for the naming rationale.

## Configuration collections and projects

A configuration collection is a directory of independent package definitions, not a registry of Git repositories. The collection need not itself be a Git repository. A project does not need an entry in the collection to consume a shared configuration, and unrelated projects can use the same one. A collection can also contain project-specific configurations. Multiple configurations can be installed into a project when their destinations are compatible.

For example, one C++ project can consume `OpenSource` and `Cpp`, while an unrelated CMake project consumes `OpenSource` and `CMake`. Neither project needs a corresponding collection entry. Separately, a hypothetical calculator CLI can use the project-specific `SampleProject` alongside shared configurations.

## Example collection

The repository's [Example.Configurations](https://github.com/Fraggis/DeveloperEnvironment/tree/main/Example.Configurations) is a portable starting point to copy and adapt, not a universal recommended environment. It contains five immediate-child packages:

| Package | Purpose |
|---|---|
| `OpenSource` | Shared collaboration and testing instructions. |
| `PowerShell` | PowerShell instructions and a VS Code snippet. |
| `Cpp` | General C++ instructions and a VS Code snippet. |
| `CMake` | CMake instructions and a VS Code snippet. |
| `SampleProject` | Calculator CLI-specific instructions; selectively depends on the shared testing instructions. |

Each package has a `manifest.json` and source files under `Files`; `-Configuration` selects its manifest `name`. Files below `Files` map to paths relative to the target worktree root. The examples use copies, with distinct `.github\instructions` and `.vscode` paths; the instructions and snippets are illustrative and can be adapted or removed. VS Code recognizes the snippets; instruction files are for tools that support the `.instructions.md` format. No extension is installed by the module.

The `SampleProject` dependency demonstrates shared ownership: installing it also claims the selected `OpenSource` testing file, even without installing `OpenSource` separately. If both are installed, the file remains until its final owner is uninstalled. There is no implicit precedence for conflicting destinations. See the [manifest reference](Docs/ConfigurationManifest.md) and [dependencies and shared ownership](Docs/DependenciesAndSharedOwnership.md).

## Try the examples

The examples are available in a repository clone or download, **not** in the curated installed module package. Import the module as above. In any PowerShell working directory, set the following paths to existing local directories: a checkout containing `Example.Configurations`, a parent containing disposable Git worktrees, and two different worktrees below that parent. Start with empty worktrees so example destinations do not collide with existing files. Copy the collection first if you intend to edit or synchronize its sources.

```powershell
$checkout = '<path-to-DeveloperEnvironment-checkout>'
$configurationRoot = Join-Path $checkout 'Example.Configurations'
$projects = '<path-to-parent-of-disposable-worktrees>'
$cppProject = Join-Path $projects 'cpp-project'
$cmakeProject = Join-Path $projects 'cmake-project'
```

If you copied the collection elsewhere, set `$configurationRoot` to that copy before installing. Keep using the same collection for synchronization: receipts record its filesystem identity.

Create the two worktrees with `git init` beforehand. Preview, then install individual configurations in each; the loop makes separate installations, not an atomic multi-configuration operation:

```powershell
Install-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration OpenSource -WhatIf
Install-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration OpenSource
Install-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration Cpp -WhatIf
Install-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration Cpp

foreach ($name in 'OpenSource', 'CMake') {
    Install-DEConfiguration -ProjectPath $cmakeProject -ConfigurationRoot $configurationRoot -Configuration $name -WhatIf
    Install-DEConfiguration -ProjectPath $cmakeProject -ConfigurationRoot $configurationRoot -Configuration $name
}
```

For a calculator worktree, install `SampleProject` in the same way, optionally alongside `OpenSource` and `Cpp`. Do not install its project-specific conventions into unrelated projects.

Project synchronization is bidirectional and may update **either** the collection or the project. Global synchronization discovers installations across worktrees under the search path and coordinates them against the same collection; it does not install user-wide files or require a project entry in the collection. `ToDestinations` distributes source changes to eligible project copies; `ToSource` collects edits, and `All` does both. Preview before removing `-WhatIf`:

```powershell
Sync-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration Cpp -WhatIf
Sync-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration Cpp

Sync-DEConfiguration -ConfigurationRoot $configurationRoot -ProjectSearchPath $projects -Direction ToDestinations -WhatIf -PassThru
Sync-DEConfiguration -ConfigurationRoot $configurationRoot -ProjectSearchPath $projects -Direction ToDestinations -PassThru
```

Uninstall one configuration at a time, or omit `-Configuration` to remove all installed configurations in that worktree:

```powershell
Uninstall-DEConfiguration -ProjectPath $cppProject -Configuration Cpp -WhatIf
Uninstall-DEConfiguration -ProjectPath $cppProject -Configuration Cpp
```

All commands support `-WhatIf` and `-Confirm`. Review previews and conflicts before applying changes. Existing tracked files and unsafe paths are not overwritten; modified managed files can block uninstall. Receipts protect ownership, and handled transaction failures are rolled back; synchronization does not merge divergent edits. See [installation and uninstall](Docs/InstallationAndReceipts.md), [project synchronization](Docs/PerProjectSynchronization.md), and [global synchronization](Docs/GlobalSynchronization.md).

## Receipts and safety

Installation receipts use schema version 4 only. Unsupported or malformed receipts are rejected without reinterpretation. Receipts record object identity, provider provenance, and configuration-root identity; shared ownership, dependency claims, conflict checks, and transaction rollback are validated before changes. Git exclude entries created by current installations are receipt-backed and removed only after their final owner—including owners in linked worktrees—is uninstalled. See [installation and receipts](Docs/InstallationAndReceipts.md) and [shared ownership](Docs/DependenciesAndSharedOwnership.md).

## Documentation

- [Command reference](Docs/CommandReference.md)
- [Configuration manifest](Docs/ConfigurationManifest.md)
- [Dependencies and shared ownership](Docs/DependenciesAndSharedOwnership.md)
- [Installation, receipts, and uninstall](Docs/InstallationAndReceipts.md)
- [Per-project synchronization](Docs/PerProjectSynchronization.md)
- [Global synchronization](Docs/GlobalSynchronization.md)
- [Receipt format](Docs/ReceiptCompatibility.md)
- [Development and packaging](https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/Development.md)

Use `Get-Help <command> -Full` for installed command help and examples.

## License

Licensed under the [MIT License](LICENSE).
