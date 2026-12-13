# Contributing

Thank you for considering a contribution to DeveloperEnvironment.

Bug reports, focused improvements, documentation corrections, and thoughtful feature proposals are welcome. For substantial changes, open an issue first to discuss the intended behavior and scope before investing in an implementation.

## Before you start

- Check existing issues and pull requests for related work.
- Keep changes focused on one problem or feature.
- Preserve existing public command behavior and compatibility unless a change is explicitly intended and discussed.
- Avoid unrelated refactoring and formatting churn.
- Do not commit credentials, personal configuration, private project files, or generated release artifacts.

## Development requirements

- Windows
- PowerShell 7.7.1 or later
- Git available on `PATH`
- Pester 6.2.x
- PSScriptAnalyzer 1.25.0

See [Development and testing](Docs/Development.md) for the repository layout, package staging, validation details, and release process.

## Making changes

1. Fork the repository and create a topic branch from `main`.
2. Make the smallest change that addresses the issue.
3. Add or update tests for changed behavior.
4. Update user-facing documentation when commands, parameters, behavior, requirements, or workflows change.
5. Review the complete diff before submitting. Avoid unrelated whitespace, line-ending, encoding, or formatting changes.

Follow the existing PowerShell conventions and preserve the formatting of surrounding code. Do not reformat entire files to make a localized change.

## Testing and verification

Run focused Pester tests for the behavior you changed. For example:

```powershell
Invoke-Pester -Path .\Tests\ConfigurationGlobalSync.Tests.ps1 -Output Detailed
```

Replace the path with the relevant test file or files. If the change spans multiple areas, run the relevant test files together.

Also perform the applicable checks:

- Parse modified PowerShell files and resolve syntax errors.
- Run PSScriptAnalyzer on modified files; review findings rather than applying broad suppressions.
- Run `git diff --check`.
- Verify the actual diff and confirm no unrelated working-tree changes remain.

The full Pester suite is not required after every incremental edit. Run broader verification when the change affects shared infrastructure, multiple subsystems, or is approaching a substantial completion or review checkpoint. CI runs the repository's shared verification process, including the full test suite.

Do not claim a check passed unless it was actually run. Report skipped tests and environmental limitations.

## Pull requests

- Explain the problem and the intended behavior.
- Summarize the implementation and any relevant design trade-offs.
- List the focused tests and other checks you ran, including pass, failure, and skip counts where available.
- Mention tests or checks that could not be run and why.
- Include documentation updates and examples when they help reviewers understand user-visible changes.
- Keep the pull request focused and do not bundle unrelated cleanup.

A maintainer may ask for changes or additional verification before merging.

## Releases

Do not create release tags, publish packages, or create GitHub Releases as part of an ordinary contribution. Releases are maintainer-managed and follow the process documented in [Development and testing](Docs/Development.md#prepare-and-publish-a-release).
