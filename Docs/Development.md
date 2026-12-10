# Development and testing

The module manifest and root module are at the repository root. Implementation modules remain under `Modules`; compatibility scripts are under `Scripts`; tests and documentation are in `Tests` and `Docs`. The public module name is `DeveloperEnvironment`.

## Requirements

- PowerShell 7.1 or later. The implementation uses .NET 5 APIs, including `SHA256.HashData` and `Convert.ToHexString`, available in the PowerShell 7.1 runtime.
- Pester 6.2 or later in the 6.x series.
- PSScriptAnalyzer for static analysis.
- Git available on `PATH`.
- Windows for installer integration tests that require filesystem identities. Symbolic-link tests may be skipped when link creation is not permitted.

## Run tests

From the repository root, run the full suite sequentially:

```powershell
Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion 6.99.99
Invoke-Pester -Path .\Tests -Output Detailed
```

The module packaging tests validate the manifest, import a staged module copy while the caller is in another directory, check the exact exports and command help, and exercise all public operations. Existing tests cover installation planning and transaction safety, receipts, dependencies, per-project/global synchronization, uninstall, and symbolic-link behavior.

Do not enable Pester's experimental file-level parallel mode: tests modify process-wide Git environment settings, and Pester 6.2 temporary-directory allocation can collide between concurrent test containers.

## Stage a curated package

The repeatable local staging script creates a fresh `DeveloperEnvironment` module directory and refuses to overwrite an existing destination:

```powershell
.\Build\Build-ModulePackage.ps1 -OutputDirectory '<output-directory>'
Test-ModuleManifest '<output-directory>\DeveloperEnvironment\DeveloperEnvironment.psd1'
Import-Module '<output-directory>\DeveloperEnvironment\DeveloperEnvironment.psd1' -Force
```

The stage includes the manifest, root module, all required implementation modules, runtime scripts and safety helper, README, and user-facing documentation. It excludes tests, fixtures, Git metadata, the build script, and development-only documentation. The module packaging tests assert the complete staged file list and exercise module import and compatibility wrappers from the staged path. This directory is suitable for a later `Publish-Module -Path` workflow, but this project does not publish it.

## Static validation

Parse all PowerShell files, run PSScriptAnalyzer, and check whitespace/errors before submitting changes:

```powershell
$files = Get-ChildItem -Path . -Recurse -File -Include *.ps1,*.psm1,*.psd1
foreach ($file in $files) {
    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $file.FullName, [ref]$tokens, [ref]$parseErrors
    ) | Out-Null
    if ($parseErrors) { throw "$($file.FullName): $($parseErrors -join '; ')" }
}
Invoke-ScriptAnalyzer -Path . -Recurse
git diff --check
```

Check packaging without publishing:

```powershell
Test-ModuleManifest .\DeveloperEnvironment.psd1
Import-Module .\DeveloperEnvironment.psd1 -Force
Get-Command -Module DeveloperEnvironment
```

No Gallery publish, account registration, or release operation is part of development validation. See [command help](CommandReference.md) and [receipt compatibility](ReceiptCompatibility.md) when changing public behavior or receipt handling.
