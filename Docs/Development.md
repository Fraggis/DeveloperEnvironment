# Development and testing

The module manifest and root module are at the repository root. Public commands are defined separately under `Public`; implementation modules remain under `Modules`, and `Scripts\InstallerSafety.ps1` is an internal runtime dependency. The root module imports the implementation modules, dot-sources the public command files, registers argument completers, and exports the public API. Tests and documentation are in `Tests` and `Docs`. The public module name is `DeveloperEnvironment`; there are no forwarding command scripts.

## Requirements

- PowerShell 7.7.1 or later. PowerShell 7.7.1 is the declared and verified minimum; earlier versions are not supported.
- Pester 6.2 or later in the 6.x series.
- PSScriptAnalyzer 1.25.0, matching CI.
- Git available on `PATH`.
- Windows for installer integration tests that require filesystem identities. Symbolic-link tests may be skipped when link creation is not permitted.

## Run tests

From the repository root, run the full suite sequentially:

```powershell
Import-Module Pester -MinimumVersion 6.2.0 -MaximumVersion 6.99.99
Invoke-Pester -Path .\Tests -Output Detailed
```

The module packaging tests validate the manifest, import a staged module copy while the caller is in another directory, check the exact exports and command help, and exercise the public operations. Existing tests cover installation planning and transaction safety, receipts, dependencies, project/global synchronization, uninstall, and symbolic-link behavior.

Do not enable Pester's experimental file-level parallel mode: tests modify process-wide Git environment settings, and Pester 6.2 temporary-directory allocation can collide between concurrent test containers.

## Stage a curated package

The repeatable local staging script creates a fresh `DeveloperEnvironment` module directory and refuses to overwrite an existing destination:

```powershell
.\Build\Build-ModulePackage.ps1 -OutputDirectory '<output-directory>'
Test-ModuleManifest '<output-directory>\DeveloperEnvironment\DeveloperEnvironment.psd1'
Import-Module '<output-directory>\DeveloperEnvironment\DeveloperEnvironment.psd1' -Force
```

The stage includes the manifest, root module, public command files, required implementation modules, the internal safety helper, README, and user-facing documentation. It excludes forwarding scripts, tests, fixtures, Git metadata, the build script, and development-only documentation. The illustrative `Example.Configurations` collection is available in the repository but excluded from the installed package: it is not required for module operation and is intended to be copied and adapted separately. The module packaging tests assert the complete staged file list and exercise the exported module commands from the staged path. Do not publish the package as part of this workflow.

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
Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -ErrorAction Stop
Invoke-ScriptAnalyzer -Path . -Recurse
git diff --check
```

### Analyzer warning policy

Run the unfiltered recursive scan above when reviewing hygiene; CI's separate
`-Severity Error -EnableExit` check is not a warning baseline. Use PowerShell
7.7.1 and PSScriptAnalyzer 1.25.0 for reproducible comparisons. Capture rule,
severity, relative file path, line, and message, rather than just totals.

The release-hygiene audit started with 54 warnings and 110 informational findings.
The remaining nine warnings are `PSReviewUnusedParameter` in the three public
argument completers: `commandName`, `parameterName`, and `commandAst` are not
needed, but their positions must remain in PowerShell's five-argument callback
signature. Removing parameters would misbind the completion word and bound
context. These warnings remain visible; do not add dummy reads or broad
suppressions to hide them.

Other intentional patterns have function-local analyzer suppressions with
justifications:

- Install and Sync delegate `ShouldProcess` to their transaction executors and
  forward explicitly bound `WhatIf` and `Confirm`. Adding wrapper checks would
  double-prompt or alter validation and no-op behavior.
- `New-ConfigurationPlan` constructs an in-memory plan without writing files.
- `Remove-ManagedGitExcludePattern` transforms text without writing files;
  the executor owns confirmation and transaction safety.
- `Invoke-TransactionCheckpoint` is an intentionally empty failure-injection seam.
- `Set-TestManifest` always prepares an isolated Pester fixture, independently
  of caller confirmation preferences.

Installation reporting uses `Write-Information`, with a local default of
`Continue` when no explicit `InformationAction` is supplied. Messages remain
visible by default; `-InformationAction SilentlyContinue` suppresses display.
Stream 6 redirection still captures messages, including with `SilentlyContinue`,
and messages never become structured success-pipeline output. Unlike
`Write-Host`, the records contain message strings rather than host-specific
message data and tags; consumers should rely on message text, not host metadata.

Review the 110 informational findings separately, without blanket fixes:

- 88 `PSAvoidUsingPositionalParameters`: consider named arguments for complex
  production helper calls (53); concise test DSL calls (35) are mostly stylistic.
  Explicit public positional parameters are intentional and must remain supported.
- 18 `PSProvideCommentHelp`: implementation-module functions lack comment help;
  the three public commands already have help. Add internal contract documentation
  where it helps maintainers, rather than duplicating public documentation.
- 4 `PSUseOutputTypeCorrectly`: consider missing output metadata for catalog/name
  collections and the ordered-dictionary configuration-root result. Improve metadata only after
  checking actual pipeline shapes; do not reshape returns just to satisfy inference.

Check development imports and exports:

```powershell
Test-ModuleManifest .\DeveloperEnvironment.psd1
Import-Module .\DeveloperEnvironment.psd1 -Force
Get-Command -Module DeveloperEnvironment
```

No publish, account registration, or release operation is part of development validation. See [command help](CommandReference.md) and [receipt format](ReceiptCompatibility.md) when changing public behavior or receipt handling.
