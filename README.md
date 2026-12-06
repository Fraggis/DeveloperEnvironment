

# DeveloperEnvironment

A personal, version-controlled collection of development configurations and instructions for AI coding agents.

## Purpose

This repository holds reusable instructions that guide AI coding agents when working in projects with different conventions, workflows, and requirements.

The instructions are maintained independently of the projects that consume them.

This is particularly useful when contributing to repositories that are not owned by us. It allows personal agent policies to be maintained without modifying the target project's tracked files or committing personal configuration.

## Repository structure

```text
DeveloperEnvironment/
├── Configurations/
│   └── LLVM/
│       ├── .github/instructions/llvm-test-verification.instructions.md
│       ├── .vscode/
│       └── llvm/CMakeUserPresets.json
├── Modules/
├── Scripts/
├── Tests/
└── README.md
```

- `Configurations/LLVM/`: LLVM development files and instructions.
- `Modules/` and `Scripts/`: Configuration and instruction installers.
- `Tests/`: Installer regression tests and helpers.

## How activation works

The installer activates an instruction file in a target Git repository using two mechanisms:

1. Creates a regular copy (the default) or an optional symbolic link in the target project's instruction directory.
2. Adds its repository-relative path to Git's local `info/exclude` file.

The copy is a snapshot of the canonical instruction file in this repository. A symbolic link points to the canonical file instead.

This provides several benefits:

- Instructions are maintained in one location.
- Changes are immediately visible to projects using a symbolic link; copies must be updated explicitly.
- The target repository's tracked files remain unchanged.
- The exclusion is local to the Git checkout and is not committed.
- Installation can be repeated without creating duplicate files or exclusions.

The target project must support the instruction file's format and location. For GitHub Copilot, this normally means placing the file under `.github/instructions/`.

## Installing a configuration

The configuration installer currently requires Windows, PowerShell 7, Git, and a filesystem that provides usable file identifiers. The single-instruction installer remains available separately.

Place packages in a directory of your choice. Each package is a directory containing `configuration.json` and its source files. The existing `Configurations/LLVM` files do not currently include a manifest and are not discoverable as a configuration package until one is supplied.

For example:

```json
{
  "schemaVersion": 1,
  "name": "Example",
  "description": "Local development settings",
  "files": [
    { "source": "settings.json", "destination": ".vscode/settings.json", "installMode": "Copy" }
  ]
}
```

Paths are relative to the package and target Git worktree respectively. Modes are `Copy` and `SymbolicLink`; `installMode` defaults to `Copy`. `excludeFromGit` defaults to `true` and may be set to `false` per file.

```powershell
.\Scripts\Install-Configuration.ps1 `
    -ProjectPath "<project-directory>" `
    -RepositoryRoot "<configuration-repository-directory>" `
    -Configuration "Example" `
    -WhatIf
```

Remove `-WhatIf` to install. Repeat the command to update managed copies after changing package files. An unchanged installation is left untouched. If a previously managed file is missing, modified, or replaced with another filesystem object, installation stops even with `-Force`; inspect the file and receipt before resolving the conflict manually.

Existing identical files or links are not claimed. A different unowned regular file is replaced only with explicit `-Force` authorization; the resulting new object is then managed. Existing symlinks are never replaced. Configuration ownership conflicts are rejected, including when using the single-instruction installer.

### Installation receipts

Receipts live in the per-worktree Git directory under `developer-environment\receipts\`, named by the SHA-256 hash of the uppercase configuration name. Use `git rev-parse --absolute-git-dir` in the worktree to locate that directory. Linked worktrees have separate receipts.

Receipt schema version 2 records `schemaVersion`, `configuration`, `installationId`, `updatedUtc`, `files`, and `directories`. Each owned file records its relative `destination`, `type`, `state` (SHA-256 for copies or the literal target for links), and `identity`. Each installer-created directory records its relative `destination` and `identity`. The Windows identity combines volume serial number, file index, and creation time; a filesystem that does not supply usable values is refused. The identity and state are verified together, not just the file contents. A version 1 receipt can be inspected but cannot authorize an update because it lacks identity.

Filesystem identifiers can be reused and timestamps can be manipulated. Receipts are not a security boundary against another process deliberately changing the worktree or receipt data.

Planning validates the receipt catalog and checks for overlapping ownership using case-insensitive Windows path semantics. Two configurations cannot claim the same created directory. Distinct nested directories may be owned by different configurations, and a configuration may install files or create subdirectories beneath a directory owned by another configuration; it does not acquire ownership of that parent. Pre-existing directories are not claimed and may be shared. A file cannot overlap another configuration's file or occupy an owned directory path. Missing receipts do not grant ownership. Invalid, misplaced, or unsupported receipts stop installation and must be inspected manually; they are not silently recreated. A file removed from the manifest remains recorded and is not deleted.

Receipt changes are staged and journaled with file changes. A handled failure rolls them back together; backups are cleaned only after commit. If cleanup fails, the warning identifies the backup and provides a verified retry token for the current PowerShell session. After restarting, inspect the backup manually. Process interruption is not recovered automatically, and concurrent filesystem changes are not safe.

## Installing an instruction

The installer requires PowerShell 7 or later and Git. Run it from this repository's root directory.

### Destination as a directory

When the destination is an existing directory, or a path ending in a directory separator, the installer places the copy inside it using the source file's name.

Example:

```powershell
.\Scripts\Install-DeveloperEnvironment.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\Configurations\LLVM\.github\instructions\llvm-test-verification.instructions.md" `
    -Destination ".github\instructions\"
```

Result:

```text
llvm-project/
└── .github/
    └── instructions/
        └── llvm-test-verification.instructions.md  (regular copy)
```

A directory does not need to exist beforehand. The installer creates it.

### Destination as a file

When the destination is a file path, the installer uses that exact path. This also allows the destination filename to differ from the source filename.

Example:

```powershell
.\Scripts\Install-DeveloperEnvironment.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\Configurations\LLVM\.github\instructions\llvm-test-verification.instructions.md" `
    -Destination ".github\instructions\custom-test-policy.instructions.md"
```

## Parameters

| Parameter | Description |
|---|---|
| `ProjectPath` | Path to the target Git repository. |
| `InstructionFile` | Source instruction file in this repository, or an absolute path to one. |
| `Destination` | Repository-relative directory or file path for the installation. |
| `InstallMode` | `Copy` (default) or `SymbolicLink`. Use `-InstallMode Copy` to select copying explicitly, or `-InstallMode SymbolicLink` for a link. |
| `Force` | In Copy mode, authorize replacing an existing different regular file. It does not replace links or other reparse points and does not bypass validation or confirmation. |

A trailing slash or backslash explicitly identifies a directory destination when that directory does not yet exist.

## Preview changes

Use `-WhatIf` to preview operations without applying them:

```powershell
.\Scripts\Install-DeveloperEnvironment.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\Configurations\LLVM\.github\instructions\llvm-test-verification.instructions.md" `
    -Destination ".github\instructions\" `
    -WhatIf
```

## Updating instructions

Edit the canonical file in this repository.

Projects using its symbolic link see the updated contents automatically. The installer does not need to be run again unless the link is missing or needs to be recreated.

Copies do not synchronize automatically. To update a copy, rerun the installer with the same destination and `-InstallMode Copy -Force`:

```powershell
.\Scripts\Install-DeveloperEnvironment.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\Configurations\LLVM\.github\instructions\llvm-test-verification.instructions.md" `
    -Destination ".github\instructions\" `
    -InstallMode Copy -Force
```

`-Force` authorizes replacement only when the destination is a different regular file in Copy mode; inspect it first. An identical copy needs no authorization. It never replaces symbolic links or other reparse points, and has no override effect in SymbolicLink mode. Replacement still honors `-WhatIf` and `-Confirm`.

## Removing an instruction

To deactivate an instruction:

1. Remove the installed copy or symbolic link from the target project's instruction directory.
2. Remove its corresponding exclusion entry from `.git/info/exclude`.

Do not delete the canonical instruction file unless it is no longer needed by any project.

## Git and portability considerations

Git's local `info/exclude` file is not committed. Linked worktrees normally share this file, so an exclusion added for one worktree also applies to the others. The installer requires the existing exclude file to be UTF-8 encoded.

Symbolic links on Windows may require Developer Mode or elevated privileges.

Moving this repository does not update previously installed symbolic links: inspect and resolve links that still point to the old location. Configuration-managed links are also recorded in receipts; inspect the receipt and resolve any ownership conflict manually before reinstalling.

By default, the installer refuses to overwrite a different file. Copy mode replaces one only with `-Force`; it never replaces a link. SymbolicLink mode refuses ordinary files, broken links, and links pointing elsewhere, even with `-Force`. Resolve those conflicts manually before retrying.

Destination parent directories must not be symbolic links, junctions, or other reparse points, even when they point inside the repository. The installer checks the destination before making changes and attempts to remove only items it created if installation fails. If rollback cannot be completed, it reports the remaining errors. Run it only when other processes are not concurrently changing the destination or exclusion file; path checks and filesystem operations are not atomic.

When replacing a file, the installer keeps a sibling backup until installation commits. The installed copy is a new file: file identity, hard-link relationships, and file-specific permissions and metadata of the previous file are not preserved. If backup cleanup fails, the warning identifies the backup and provides a token for a verified retry while the module remains loaded in the same PowerShell session. After restarting PowerShell or reloading the module, inspect the backup manually; the installer does not automatically delete it. A terminated process is not automatically recovered.

## Running tests

The regression suite requires PowerShell 7 or later, Git, and Pester 6.2 or later in the 6.x series. From the repository root, run:

```powershell
Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion 6.99.99
Invoke-Pester -Path .\Tests -Output Detailed
```

After updating installer modules on disk, start a new PowerShell session before running the installer or tests. PowerShell can retain older module definitions in a long-lived session; an incompatible plan is rejected rather than executed.

Each `Install-DeveloperEnvironment.*.Tests.ps1` file can also be run by passing its path to `Invoke-Pester`. The shared temporary repository, filesystem fixture, and snapshot helpers are under `Tests\TestHelpers\`.

The suite mocks only the installer-side symbolic-link creation failure; the remaining filesystem operations in that scenario are real. Successful symbolic-link installation and link/junction safety integration tests use real filesystem objects. On Windows, symbolic-link creation may require Developer Mode or elevated privileges; those integration tests are skipped with the specific creation error when unavailable. Junction integration cases are Windows-specific and are skipped on other platforms.
