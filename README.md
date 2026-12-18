# DeveloperEnvironment

## Bring your own development environment

When you contribute to open-source projects or work across several repositories, you often want to bring some of your own development environment with you: VS Code settings and snippets, coding conventions, or instructions for AI coding agents.

The problem is that these are your preferences, not necessarily part of the project itself. You don't want to clutter someone else's repository with your personal setup, or accidentally include those files in a contribution.

**DeveloperEnvironment lets you inject your own configurations into Git working directories without adding them to the project's tracked files.**

You maintain your configurations separately and install the ones you need into each project. You can then synchronize changes between your configurations and installed copies, and safely uninstall configurations when you no longer need them.

DeveloperEnvironment manages the files declared by your configurations. It does not clone repositories, edit Git history, or automatically merge conflicting edits.

## Requirements

- Windows, PowerShell 7.7.1 or later, and Git available on `PATH`.
- A Git working directory for project-scoped installation, synchronization, and uninstallation. User-scoped configurations can be installed without one.
- **Symbolic links (optional):** DeveloperEnvironment uses copies by default. If you choose to use symbolic links instead, Windows Developer Mode or elevated privileges may be required to create them.

## Install and import

Make the `DeveloperEnvironment` module directory available beneath a directory listed in `$env:PSModulePath`. For a repository checkout, the checkout itself is the module directory. For a curated local package, see [Development and packaging](Docs/Development.md).

Published packages are available as versioned `DeveloperEnvironment-<version>.zip`
assets on [GitHub Releases](https://github.com/Fraggis/DeveloperEnvironment/releases).
Extract the ZIP and place its top-level `DeveloperEnvironment` directory beneath
a directory in `$env:PSModulePath`. Use the release asset, not the source archive.
See [release preparation and package verification](Docs/Development.md#prepare-and-publish-a-release)
for maintainer commands, prerequisites, and verification examples.

Import the module by name, independently of your current working directory:

```powershell
Import-Module DeveloperEnvironment -ErrorAction Stop
```

The module exports three commands:

- `Install-DEConfiguration` — install configurations into a project.
- `Sync-DEConfiguration` — synchronize installed configurations with their sources.
- `Uninstall-DEConfiguration` — uninstall configurations and their managed files.

See the [command reference](Docs/CommandReference.md) for details.

## Your configurations

You can keep your configurations in a directory containing multiple independent configurations. This directory does not need to be a Git repository, and it does not need to contain an entry for every project that uses a configuration.

For example, you might have shared configurations for open-source collaboration and testing, alongside language-specific configurations for C++ and PowerShell. Individual projects can use whichever combinations they need. You can also keep configurations that apply to only one particular project.

Configurations don't automatically override one another when they target the same destination. If a file is shared between configurations, that relationship must be declared through dependencies and shared ownership. See the [manifest reference](Docs/ConfigurationManifest.md) and [Dependencies and shared ownership](Docs/DependenciesAndSharedOwnership.md) for details.

## Example configurations

The repository includes [Example.Configurations](https://github.com/Fraggis/DeveloperEnvironment/tree/main/Example.Configurations), a starting point you can copy and adapt. It contains five example configurations:

| Configuration | Purpose |
|---|---|
| `OpenSource` | Shared collaboration and testing instructions. |
| `PowerShell` | PowerShell instructions and a VS Code snippet. |
| `Cpp` | General C++ instructions and a VS Code snippet. |
| `CMake` | CMake instructions and a VS Code snippet. |
| `SampleProject` | Calculator CLI-specific instructions, with a dependency on shared testing instructions. |

Each configuration has a `manifest.json` and source files under `Files`. The manifest identifies the configuration, its files, and any dependencies. Files under `Files` map to paths relative to the target project's root directory.

The examples use copies, with files placed in `.github\\instructions` and `.vscode`. VS Code recognizes the snippets, while the instruction files are intended for tools that support the `.instructions.md` format. The examples are illustrative: adapt or remove them to suit your own environment. DeveloperEnvironment does not install any VS Code extensions.

The `SampleProject` configuration demonstrates shared ownership. Installing it also claims the selected testing instruction file from `OpenSource`, even if `OpenSource` is not installed separately, and ensures the global `Codex` configuration is available through a user-scoped dependency. If multiple project configurations use Codex, they share one user installation; removing one project leaves it available to the others.

## Try the examples

The examples below are available in a repository clone or download; they are not included in the curated installed module package.

The commands use `-WhatIf` to preview changes without applying them. Review the proposed changes before proceeding. When you're ready to execute a command, simply remove `-WhatIf`.

First, import the module as described above. Then set up the paths to the example configurations and two disposable Git repositories:

```powershell
$checkout = '<path-to-DeveloperEnvironment-checkout>'
$configurationRoot = Join-Path $checkout 'Example.Configurations'

$projects = Join-Path $env:TEMP ("DeveloperEnvironment-Examples-" + [guid]::NewGuid().ToString('N'))

New-Item -ItemType Directory -Path $projects | Out-Null

foreach ($name in 'Cpp', 'CMake') {
    $path = Join-Path $projects $name
    New-Item -ItemType Directory -Path $path | Out-Null
    git -C $path init
}

$cppProject = Join-Path $projects 'Cpp'
$cmakeProject = Join-Path $projects 'CMake'
```

This creates two disposable Git repositories under your temporary directory. They provide clean project directories for the examples.

If you want to experiment with the example configurations themselves, copy them first:

```powershell
$configurationCopy = Join-Path $env:TEMP 'DeveloperEnvironment-Example.Configurations'

Copy-Item -Path $configurationRoot -Destination $configurationCopy -Recurse -WhatIf
```

If you use the copy, update `$configurationRoot` to point to it before installing configurations. Keep using the same configuration directory when synchronizing: installation receipts record its filesystem identity.

### Install configurations

Install `OpenSource` and `Cpp` into the C++ project, and `OpenSource` and `CMake` into the CMake project:

```powershell
Install-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration OpenSource -WhatIf
Install-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration Cpp -WhatIf

Install-DEConfiguration -ProjectPath $cmakeProject -ConfigurationRoot $configurationRoot -Configuration OpenSource -WhatIf
Install-DEConfiguration -ProjectPath $cmakeProject -ConfigurationRoot $configurationRoot -Configuration CMake -WhatIf
```

Each command installs one configuration. These are separate operations, not a single atomic installation of multiple configurations.

For a calculator project, you could install `SampleProject` in the same way, optionally alongside shared configurations. Its project-specific conventions are intended for that project, not unrelated repositories.

### Synchronize configurations

Synchronization is bidirectional: changes can move from your configuration sources to installed project files, or from installed files back to the sources.

- `ToDestinations` distributes source changes to eligible project copies.
- `ToSource` collects edits from project copies.
- `All` performs both directions.

You can synchronize a particular configuration in one project:

```powershell
Sync-DEConfiguration -ProjectPath $cppProject -ConfigurationRoot $configurationRoot -Configuration Cpp -WhatIf
```

Or discover installations across the projects beneath a parent directory and synchronize them against the same configuration directory:

```powershell
Sync-DEConfiguration -ProjectSearchPath $projects -Direction ToDestinations -WhatIf
```

Global synchronization does not install user-wide files, and projects do not need corresponding entries in the configuration directory.

### Uninstall configurations

Uninstall a particular configuration:

```powershell
Uninstall-DEConfiguration -ProjectPath $cppProject -Configuration Cpp -WhatIf
```

You can also omit `-Configuration` to uninstall all configurations installed in that project.

## Safety and further documentation

All three commands support `-WhatIf` and `-Confirm`. Review previews and conflicts before applying changes.

DeveloperEnvironment protects existing tracked files and unsafe paths from being overwritten. Modified managed files can prevent uninstallation. Installation receipts track file ownership and dependencies, allowing shared files to remain in place until their final owner is uninstalled. Handled transaction failures are rolled back.

Synchronization does not automatically merge divergent edits. Review conflicts and decide which version should be retained.

For more detail, see:

- [Command reference](Docs/CommandReference.md)
- [Configuration manifest](Docs/ConfigurationManifest.md)
- [User-scoped configurations](Docs/UserScopedConfigurations.md)
- [Dependencies and shared ownership](Docs/DependenciesAndSharedOwnership.md)
- [Installation, receipts, and uninstall](Docs/InstallationAndReceipts.md)
- [Per-project synchronization](Docs/PerProjectSynchronization.md)
- [Global synchronization](Docs/GlobalSynchronization.md)
- [Receipt format](Docs/ReceiptCompatibility.md)
- [Development and packaging](Docs/Development.md)

Use `Get-Help <command> -Full` for installed command help and examples.

## License

Licensed under the [MIT License](LICENSE).
