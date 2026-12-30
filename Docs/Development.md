# Development and testing

The module manifest and root module are at the repository root. Public commands are defined separately under `Public`; implementation modules remain under `Modules`, and `Scripts` contains internal safety and presentation helpers. The root module imports the implementation modules, dot-sources the public command files, registers argument completers, and exports the public API. Tests and documentation are in `Tests` and `Docs`. The public module name is `DeveloperEnvironment`; there are no forwarding command scripts.

## Requirements

- PowerShell 7.7.1 or later. PowerShell 7.7.1 is the declared and verified minimum; earlier versions are not supported.
- Pester 6.2 or later in the 6.x series.
- PSScriptAnalyzer 1.25.0, matching CI.
- Git available on `PATH`.
- Windows for installer integration tests that require filesystem identities. Symbolic-link tests may be skipped when link creation is not permitted.

## Select checks for this repository

Use the [shared engineering workflow](../.agent-workflow/verification.md)
and [Tester contract](../.agent-workflow/roles/tester.md) for delegated
verification. Apply the incremental policy in [Contributing](../CONTRIBUTING.md).
Select only affected checks and reuse successful evidence when its inputs and
environment are unchanged. Keep CI and release procedures for those checkpoints.

For focused Pester checks assign explicit test files to ProjectVerification.
For PowerShell static verification assign explicit paths and select parsing,
analysis, or both. Preserve the launcher exit codes, structured outcomes,
and finding severities; an unstarted launcher, missing result, incomplete
file coverage, or exit/result mismatch is not passing evidence.

## Run tests

For focused verification, use **ProjectVerification 0.1.0 at
[`e741b3b`](https://github.com/Fraggis/ProjectVerification/commit/e741b3b8a20dedf30cf71868c902c25ef4312939)**
with Pester **6.2.0**. Follow the
[pinned consumer installation guide](https://github.com/Fraggis/ProjectVerification/blob/e741b3b8a20dedf30cf71868c902c25ef4312939/Docs/ConsumerMigration.md#common-installation-and-invocation):
use the reviewed ZIP, or materialize the exact commit from the ProjectVerification
repository with `git -c core.autocrlf=false archive --format=zip --output=<scratch-source.zip> e741b3b8a20dedf30cf71868c902c25ef4312939`.
Extract that source archive into scratch and follow the
[pinned package build instructions](https://github.com/Fraggis/ProjectVerification/blob/e741b3b8a20dedf30cf71868c902c25ef4312939/Development.md#build-and-install-a-candidate)
from the extracted source. The command-scoped Git configuration override
preserves the source Git blob bytes even when the existing Git setting enables
line-ending conversion; it makes no persistent configuration change. Before extracting the module ZIP
into a fresh scratch module directory, require the expected checksum:

```powershell
$zip = (Resolve-Path -LiteralPath '<scratch>/ProjectVerification-0.1.0.zip').Path
$expected = 'BE2C94BF1D0A6AEE43A7C5F927C084F1D7D31FE1ED1FECD29373FAE9DFC33A86'
if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $expected) {
    throw 'ProjectVerification package checksum mismatch.'
}
```

Do not install over a live module.

The following example uses the verified PowerShell 7 executable and the
absolute path to the manifest in that isolated installation (`$manifest`).
Pass test paths as literal arguments, including paths with spaces or brackets:

```powershell
$projectRoot = (Get-Location).Path
$testPaths = @(
    '.\Tests\ExampleConfigurations.Tests.ps1'
    '.\Tests\ConfigurationManifest.Tests.ps1'
)
& $verifiedPwsh -NoLogo -NoProfile -NonInteractive -CommandWithArgs '
    $ErrorActionPreference = ''Stop''
    $module = Import-Module $args[0] -RequiredVersion 0.1.0 -PassThru
    & $module.ExportedCommands[''Invoke-ProjectVerification''] -ProjectRoot $args[1] `
        -Framework Pester -TestPath @($args | Select-Object -Skip 2) -TimeoutSeconds 3600
    exit $LASTEXITCODE
' $manifest $projectRoot @testPaths
$verificationExit = $LASTEXITCODE
```

The one-hour deadline accommodates the existing longer integration suites.
Capture exactly one schema-v1 JSON result and the subprocess exit. A pass
requires framework `Pester`, the exact selected paths in `details.files`,
positive discovery for each file, reconciled counts (including zero failures
and not-run tests), and `outcome: passed` with both exit codes zero. A missing
or partial result is not passing evidence.

Use `counts.skipped` for the skip count and consult `logPath` for skip details
when Pester emits them; the unified result does not group skip reasons.
Use `diagnostics` for failure locations and messages and the retained logs for
full output. Normalized exits are 0 (passed), 1 (failed), 2 (execution error)
and 3 (blocked). A worker that emits no result is an execution error even if
its `nativeExitCode` is zero. Keep the native code as evidence, not the shell exit.
The [isolated launcher regressions](../Build/Tests/Test-PesterVerification.ps1)
can be run with `.\Build\Tests\Test-PesterVerification.ps1 -ModuleManifest $manifest`;
they do not run production tests. To roll back the candidate, use the
repository-local launcher from pre-migration revision `a148ded` in a separate
checkout, without changing CI, release verification or live module installs.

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

The stage includes the manifest, root module, public command files, required implementation modules, the internal safety helper, README, and user-facing documentation. It excludes forwarding scripts, tests, fixtures, Git metadata, the build script, and development-only documentation. The illustrative `Example.Configurations` collection is available in the repository but excluded from the installed package: it is not required for module operation and is intended to be copied and adapted separately. The module packaging tests assert the complete staged file list and exercise the exported module commands from the staged path. Staging does not publish anything; release orchestration is a separate operation described below.

## Static validation

Use the [static verification launcher](../Build/Invoke-PowerShellStaticVerification.ps1)
for an explicit set of modified PowerShell files. Select `Parse`, `Analyze`
or `Both` (default). Use a broader explicit file set at the established
checkpoints. Run `git diff --check` separately.

```powershell
$launcher = Join-Path (Get-Location).Path 'Build/Invoke-PowerShellStaticVerification.ps1'
$paths = @('.\Build\Tests\Test-PesterVerification.ps1', '.\DeveloperEnvironment.psd1')
& $verifiedPwsh -NoLogo -NoProfile -NonInteractive -CommandWithArgs '
    & $args[0] -Check $args[1] -Path @($args | Select-Object -Skip 2)
    exit $LASTEXITCODE
' $launcher Both @paths
$verificationExit = $LASTEXITCODE
```

In an existing PowerShell 7.7.1+ session, use
`& $launcher -Check Both -Path $paths` and capture `$LASTEXITCODE` immediately.
Analysis requires PSScriptAnalyzer 1.25.0; parsing alone does not load it.
Paths are literal. The analyzer runs once per file with no severity filter.
The JSON includes versions, selected and completed file counts, per-check
counts, and finding locations and messages. Detailed diagnostics are inline
(`logPath` is null). A file counts as checked only when every requested check
completed, even if it reported findings.

| Exit | Outcome | Meaning |
| --- | --- | --- |
| 0 | `passed` | All selected checks completed with no findings. |
| 1 | `findings` | All selected checks completed, with syntax or analyzer findings. |
| 2 | `execution-error` | At least one selected check could not complete. |
| 3 | `blocked` | Input or tool prerequisites prevented execution. |

Run the [isolated fixtures](../Build/Tests/Test-PowerShellStaticVerification.ps1)
with `.\Build\Tests\Test-PowerShellStaticVerification.ps1`. They do not run
production tests.

### Analyzer warning policy

Run the launcher on the full PowerShell file selection when reviewing hygiene; CI's separate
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

## Prepare and publish a release

Release orchestration lives in `Build\Publish-Release.ps1`, not the curated package
builder. The manifest's `ModuleVersion` is authoritative. Releases use canonical
three-component versions (`MAJOR.MINOR.PATCH`); prerelease/build suffixes, leading
zeros, and components outside the module version's integer range are rejected.

Use the requirements above and a clean `main` checkout, including no staged,
unstaged, or untracked changes. Commit reviewed implementation changes before
releasing. Configure Git author identity and a remote (default `origin`) with a
single identical fetch/push URL. Remote `main` must exist and exactly match local
HEAD. If `main` has an upstream, it must be that remote's `main`. Read access is
required even for local preparation; publishing also requires write access and
atomic-push support. The script queries live remote refs but does not fetch,
merge, reset, or resolve divergence for you.

Synchronize and inspect the checkout first:

```powershell
git switch main
git fetch origin
git merge --ff-only origin/main
git status --short
```

Prepare locally **without publishing**:

```powershell
.\Build\Publish-Release.ps1 -Version 1.1.0
```

The script validates branch, cleanliness, remote synchronization, version ordering
against the manifest and the highest existing canonical `vMAJOR.MINOR.PATCH` tag,
and absence of the requested tag locally and remotely. Unrelated tag names do not
affect version ordering. It updates only `ModuleVersion`, validates
the manifest, then runs `Build\Test-Release.ps1`: PowerShell parsing,
PSScriptAnalyzer 1.25.0 (errors fail, matching CI), sequential Pester 6.2.0 tests,
curated packaging, manifest/import/export and license verification. The temporary
package is removed afterwards. It creates `chore(release): 1.1.0` and annotated
tag `v1.1.0` at that commit. It never replaces an existing tag.

For the **initial `v1.0.0` release**, if the manifest already declares `1.0.0` and
there are no existing canonical version tags locally or remotely:

```powershell
.\Build\Publish-Release.ps1 -Version 1.0.0
```

This validates and tags the existing `main` commit without changing the manifest
or creating a commit. All other releases must increase the manifest version;
equal versions are not a retry mechanism.

Prepare and publish to the remote in one invocation:

```powershell
.\Build\Publish-Release.ps1 -Version 1.1.0 -Push
# Optional: select another configured remote
.\Build\Publish-Release.ps1 -Version 1.1.0 -Remote upstream -Push
```

`-Push` uses one non-forced atomic push of main and the annotated tag. For an
initial release, main is already up to date. A rejected push does not publish
either ref. A successful push starts release automation; it does **not** mean the
GitHub Release has already been published. `-WhatIf` performs preflight checks
without preparing or publishing anything; `-Confirm` prompts before preparation.

After local-only preparation, inspect before explicitly publishing:

```powershell
git show --stat v1.1.0
git cat-file -t v1.1.0                     # Must print: tag
git rev-parse 'v1.1.0^{commit}'
git rev-parse main                       # Must match the tag's commit
git ls-remote origin refs/heads/main refs/tags/v1.1.0
git push --atomic origin main refs/tags/v1.1.0
```

If preparation fails before commit creation, the script restores its original
manifest bytes and unstages its manifest change when it can confirm they have
not been modified externally. External edits are preserved and unsafe cleanup
is reported. If a commit or tag already exists when a later operation fails,
it is retained for manual inspection, never deleted or rewritten. Do not rerun
preparation blindly: inspect HEAD, the manifest, local/remote refs, and reported
cleanup warnings. After a transport failure, check remote refs explicitly before
retrying the atomic push; publication is not confirmed merely by local success.

### GitHub Release and downloadable package

Ordinary push/PR CI remains separate from `.github\workflows\release.yml`. A pushed
`v*` tag starts release verification on Windows with the same tools and shared
checks as CI. The workflow checks out the tagged source, requires an annotated
canonical version tag matching the manifest, and fails before publishing on any
validation/test/package error. It ZIPs **only** the curated module directory and
checks the extracted file list and hashes against the staged package.

The resulting `DeveloperEnvironment-1.1.0.zip` contains a top-level
`DeveloperEnvironment` directory, not a repository checkout. A separate publishing
job uses GitHub's provided token and `contents: write` permission to create a
GitHub Release for the existing tag, attach the ZIP, and generate GitHub release
notes. Verification has only read permission. Existing releases are not
overwritten; a failed publishing job requires inspection before retrying.

Download the versioned ZIP asset from the
[GitHub Releases page](https://github.com/Fraggis/DeveloperEnvironment/releases),
not GitHub's automatically generated source ZIP. Verify/extract it outside the
checkout:

```powershell
$version = '1.1.0'
$zip = Join-Path '<download-directory>' "DeveloperEnvironment-$version.zip"
$destination = Join-Path '<fresh-extraction-directory>' $version
Expand-Archive -LiteralPath $zip -DestinationPath $destination
$manifest = Join-Path $destination 'DeveloperEnvironment\DeveloperEnvironment.psd1'
$module = Test-ModuleManifest -Path $manifest -ErrorAction Stop
if ($module.Version -ne [version]$version) { throw 'Unexpected package version.' }
Import-Module $manifest -Force -ErrorAction Stop
$expected = 'Get-DEEngineeringPreflight', 'Install-DEConfiguration', 'Sync-DEConfiguration', 'Uninstall-DEConfiguration'
if (Compare-Object ($expected | Sort-Object) (
    Get-Command -Module DeveloperEnvironment | Select-Object -ExpandProperty Name | Sort-Object
)) { throw 'Unexpected package exports.' }
```

Move the extracted `DeveloperEnvironment` directory beneath a directory listed in
`$env:PSModulePath` to import by module name. In a repository checkout, verify
`git cat-file -t "v$version"` returns `tag`, inspect `git show "v$version"`, and
compare the tagged manifest with the extracted version. Annotated tags provide
release metadata, not cryptographic signatures.
