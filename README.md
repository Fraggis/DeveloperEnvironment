

# AgentInstructions

A personal, version-controlled collection of instructions for AI coding agents.

## Purpose

This repository holds reusable instructions that guide AI coding agents when working in projects with different conventions, workflows, and requirements.

The instructions are maintained independently of the projects that consume them.

This is particularly useful when contributing to repositories that are not owned by us. It allows personal agent policies to be maintained without modifying the target project's tracked files or committing personal configuration.

## Repository structure

```text
AgentInstructions/
├── llvm/
│   └── llvm-test-verification.instructions.md
├── Scripts/
│   └── Install-AgentInstruction.ps1
└── README.md
```

- `llvm/`: Instructions specific to LLVM development.
- `Scripts/`: Scripts for activating instructions in other repositories.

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

## Installing an instruction

The installer requires PowerShell 7 or later and Git. Run it from this repository's root directory.

### Destination as a directory

When the destination is an existing directory, or a path ending in a directory separator, the installer places the copy inside it using the source file's name.

Example:

```powershell
.\Scripts\Install-AgentInstruction.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\llvm\llvm-test-verification.instructions.md" `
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
.\Scripts\Install-AgentInstruction.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\llvm\llvm-test-verification.instructions.md" `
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
.\Scripts\Install-AgentInstruction.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\llvm\llvm-test-verification.instructions.md" `
    -Destination ".github\instructions\" `
    -WhatIf
```

## Updating instructions

Edit the canonical file in this repository.

Projects using its symbolic link see the updated contents automatically. The installer does not need to be run again unless the link is missing or needs to be recreated.

Copies do not synchronize automatically. To update a copy, rerun the installer with the same destination and `-InstallMode Copy -Force`:

```powershell
.\Scripts\Install-AgentInstruction.ps1 `
    -ProjectPath "<project-directory>" `
    -InstructionFile ".\llvm\llvm-test-verification.instructions.md" `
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

By default, the installer refuses to overwrite a different file. Copy mode replaces one only with `-Force`; it never replaces a link. SymbolicLink mode refuses ordinary files, broken links, and links pointing elsewhere, even with `-Force`. Resolve those conflicts manually before retrying.

Destination parent directories must not be symbolic links, junctions, or other reparse points, even when they point inside the repository. The installer checks the destination before making changes and attempts to remove only items it created if installation fails. If rollback cannot be completed, it reports the remaining errors. Run it only when other processes are not concurrently changing the destination or exclusion file; path checks and filesystem operations are not atomic.

When replacing a file, the installer keeps a sibling backup until installation commits. The installed copy is a new file: file identity, hard-link relationships, and file-specific permissions and metadata of the previous file are not preserved. If backup cleanup fails, the warning identifies the backup and provides a token for a verified retry while the module remains loaded in the same PowerShell session. After restarting PowerShell or reloading the module, inspect the backup manually; the installer does not automatically delete it. A terminated process is not automatically recovered.

## Running tests

The regression suite requires PowerShell 7 or later, Git, and Pester 6.2 or later in the 6.x series. From the repository root, run:

```powershell
Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion 6.99.99
Invoke-Pester -Path .\Tests -Output Detailed
```

Each `Install-AgentInstruction.*.Tests.ps1` file can also be run by passing its path to `Invoke-Pester`. The shared temporary repository, filesystem fixture, and snapshot helpers are under `Tests\TestHelpers\`.

The suite mocks only the installer-side symbolic-link creation failure; the remaining filesystem operations in that scenario are real. Successful symbolic-link installation and link/junction safety integration tests use real filesystem objects. On Windows, symbolic-link creation may require Developer Mode or elevated privileges; those integration tests are skipped with the specific creation error when unavailable. Junction integration cases are Windows-specific and are skipped on other platforms.
