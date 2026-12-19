# DeveloperEnvironment tracking and session handoff

Use this file to resume development. Keep the current checkpoint short and replace stale details as work progresses. Product documentation and tests describe shipped behaviour. Planned work below is not yet a supported interface.

## Start here

1. Read [repository guidance](../AGENTS.md), applicable project instructions and [Development and testing](Development.md).
2. Check the branch, HEAD, working tree and staged and unstaged diffs. Check the companion checkout if available and relevant. Preserve existing work. Do not commit or push without explicit authorization.
3. Compare the actual code and tests with this checkpoint. If they differ, reconcile the discrepancy before relying on the recorded status. A clean checkout alone does not establish that local fixes landed.
4. Resume the next action below. At the end of each work session, update this file using the checklist at the bottom.

## Current checkpoint

- **Active feature** — User-scoped configurations and per-file managed sections
- **Branch** — `feature/user-scoped-configurations`
- **Status** — Stage 1 fixes committed in DeveloperEnvironment. Companion manifest correction verified locally by the previous session and pending on the remote branch. Stage 2 has not started.

| Checkout | Checkpoint commit | State at handoff |
| --- | --- | --- |
| DeveloperEnvironment | `c788a56` | Committed follow-up covering ownership, v2 safeguards, marker validation, tests and docs |
| Companion configuration collection | `c7e345c` | Remote source still reads `AGENTS.md`. Local fix reported as `Files/AGENTS.md` |

**Next action** — Check the companion checkout for the pending Codex source correction and verify that Codex and OpenSource resolve. Keep that fix separate. Then proceed with Stage 2 only. Do not enable v2 execution or migrate live receipts yet.

**Last reported verification** — PowerShell 7.7.1 and Pester 6.2.0 on Windows. Six affected suites, 183 passed, 0 failed, 4 skipped. Skip reasons were not recorded in the final report. Six modified PowerShell files passed AST parsing. JSON and both diff checks passed. PSScriptAnalyzer reported 0 errors, 7 warnings and 46 informational findings. No full-suite run. The companion catalog resolved Codex and OpenSource in the local checkout.

## What works today

- Schema v1 supports project and user packages. The Codex example uses a user-scoped managed section. SampleProject depends on Codex. The companion collection uses OpenSource as the dependent.
- Schema v2 parsing supports stable IDs, previous names, explicit file strategies and versioned format defaults. Installation and sync reject v2 anywhere in the selected dependency graph. Unrelated valid v2 packages may coexist with v1.
- Project receipts are v4 in Git metadata. User receipts are v1 in the user-local receipt directory. Current project and user transactions are separate. Global sync still has a single failure boundary.
- The Stage 1 follow-up requires whole-file ownership of each existing copy destination, protects managed sections from silent conversion to whole-file ownership and checks execution eligibility in the direct user installer.

## Implementation plan

| Stage | Status | Deliverable |
| --- | --- | --- |
| 1 | Verified in DeveloperEnvironment | Manifest v2, packaged defaults and execution safeguards |
| 2 | Next | Receipt readers, validation, stable identity and discovery |
| 3 | Planned | Temporary destination-local journals and interruption recovery |
| 4 | Planned | Project merge planning, installation, update and uninstall |
| 5 | Planned | User receipt migration and stable dependency holders |
| 6 | Planned | Coordinated project and user transactions |
| 7 | Planned | Independent project outcomes during global sync |
| 8 | Planned | Migrate Codex packages, update documentation and verify end to end |

### Stage 2 checklist

Start with `Modules/ConfigurationReceipt.psm1`, `Modules/ConfigurationUserScope.psm1` and `Modules/ConfigurationManifest.psm1`. Trace catalog consumers in planning, sync and uninstall before accepting new receipt types.

- [ ] Read project v4/v5 and user v1/v2 receipts side by side. Keep legacy parsing strict. Never rewrite a receipt merely because it was read.
- [ ] Define and test ID-derived receipt paths. Keep the package ID independent of display name and installation UUID. Preserve name-based manifest dependency resolution.
- [ ] Discover legacy candidates by current name or declared previous names. Aliases alone cannot prove ownership. Validate scope, root identity, installation identity, destinations, provenance and file state as applicable. Preserve conflicting candidates and report ambiguity.
- [ ] Validate mixed copy, link and merge records. Whole-file copies retain full content hashes. Merge records retain resolved markers, format, defaults version, exact managed-block hash, file identity, creation and separator metadata.
- [ ] Represent dependency relationships with stable installation identities. Retain explicit user ownership and legacy holder readability. Defer live conversion.
- [ ] Keep unsupported receipt types out of legacy mutation paths, especially whole-file uninstall. Test mixed catalogs, invalid records, ID/name conflicts, aliases, renamed packages and unchanged legacy bytes.
- [ ] Document receipt formats and remaining execution restrictions. Review the diff and run focused receipt, discovery and compatibility tests.

## Decisions to preserve

### Manifest and ownership

- Scope and file strategy are independent. Project packages can depend on user packages. User packages may depend only on user packages.
- Merge requires a regular copy. Reject merge with symbolic links. Keep marker syntax in `Resources/Defaults.json`. Infer only unambiguous extensions. Custom formats need paired markers. JSON marker merging is unsupported.
- Locate installed sections using receipt markers. Validate the existing block before replacing it with newly resolved markers. Uninstall uses receipt metadata without consulting current defaults. Preserve surrounding bytes and pre-existing empty files.
- Keep one merge owner per destination initially. A shared user installation can have multiple dependent holders. Remove it only when no holders or explicit installation remain and ownership still validates.
- Generate Codex guidance without requiring Codex to be installed. Keep project-local instructions independent of the global managed section.

### Transactions and synchronization

- Keep permanent state at each destination. No global installation database or global lock. Assume one sync at a time and revalidate state before writes.
- Journal locally before mutation. A project coordinates its own project-to-user transaction, with a temporary user-side participant. User-only transactions coordinate locally. Include receipt and holder changes.
- Before a verified commit decision, recover by rolling back. After the decision, verify committed state and finish cleanup. Reconcile actual identities and bytes on every recovery attempt. Remove temporary state after verified success or rollback. Preserve ambiguous evidence and block only affected work.
- Resolve shared-source proposals before mutation. Reject divergent proposals. Assign an accepted source update to a deterministic contributing project's transaction. Retry with an equivalent contributor only after verified rollback. Re-plan remaining projects against committed source state.
- Continue unrelated projects after a failure. Never undo another project's successful transaction. Report per-project results while preserving the public command's aggregate error contract. User-scoped synchronization remains unsupported.

## Future improvements

These ideas are outside the current implementation plan. Revisit them separately.

- [ ] **Machine-specific guidance.** Explore a machine-specific folder in the configuration collection. Keep portable VS Code discovery rules separate from host paths, identities and sandbox guidance. Decide how to select a host, handle missing profiles and compose multiple contributions to one AGENTS.md without violating single-owner rules. Keep personal details out of public examples.
- [ ] Evaluate structural JSON merging separately from comment-based sections.
- [ ] Decide whether user-scoped synchronization is needed and define its ownership and conflict rules before enabling it.

## End-of-session checklist

- Update the checkpoint, actual branch and short commit references, pending files and next concrete action. Distinguish committed, local and proposed work.
- Mark only verified tasks complete. Record unresolved defects, decisions and relevant test names so the next session can reproduce them.
- Record checks run, pass/fail/skip counts, skip reasons, analyzer findings and environmental limitations. Use focused verification during iteration and broader coverage at meaningful checkpoints.
- Review the actual diff, remove temporary diagnostics and confirm no unintended changes remain. Keep this file free of personal paths, account names and private repository URLs.
