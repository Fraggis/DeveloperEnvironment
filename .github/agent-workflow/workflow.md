# Multi-agent engineering workflow

The primary agent coordinates the checkpoint, plans verification and acts as
the Implementor (implementation and corrections). The [Tester](roles/tester.md)
executes verification; the [Reviewer](roles/reviewer.md) independently assesses
the actual changes and evidence. Neither edits implementation or delegates
further. The Architect (planning and design) is a future separate role;
until then the primary works within the accepted design.

Apply existing project and environment instructions, including test scope,
toolchain versions, required checkpoints, sandbox and approval rules. This
workflow supplements those instructions; it does not lower verification quality.

## Coordination and verification delegation

- Read applicable project guidance and the current checkpoint before planning
  verification; do not start verification concurrently with instruction discovery.
  Reading source, documentation and repository state to plan or implement a
  change is permitted in the primary. Executing a check to establish evidence
  is verification, even if it is only a single shell command.
- Select focused tests, relevant builds, parsing, static analysis and diff checks
  according to the project's incremental policy. Include broader checks when
  shared infrastructure changes or a review/release checkpoint requires them.
- For focused Pester verification, assign explicit test files to
  [Invoke-PesterVerification.ps1](../../Build/Invoke-PesterVerification.ps1).
- For PowerShell static verification, assign explicit files and select parsing,
  analysis, or both with the
  [canonical static launcher](../../Docs/Development.md#static-validation).
  Keep the existing CI and release procedures for those checkpoints.
- Delegate the entire selected verification set to one Tester before running
  any verification command. Include prerequisite discovery, tool/OS version
  checks, launch probes, sandbox and exit-code diagnostics, and diff checks as
  well as builds, tests and static analysis. Do not run these in the primary,
  even for a quick preflight, a retry, or while waiting for the Tester.
- Read the [Tester role and report contract](roles/tester.md) when planning
  delegated verification. Provide project root, exact commands (or
  project-documented procedures), required scope, current revision and
  available prior results. Do not send unrelated conversation history. The
  Tester handles necessary execution prerequisites; the primary does not run
  separate prerequisite checks.
- Freeze relevant inputs while the Tester executes. Do not run competing
  verification processes on the same worktree/build directory.
- Reuse evidence only when the command, options, environment and relevant
  inputs remain unchanged. After edits, invalidate affected checks and plan
  the minimum sufficient rerun. If validity is uncertain, explicitly assign
  a new check; the Tester never reruns a check automatically.
- Wait for the report. Resolve implementation defects yourself; update the
  plan and delegate affected reruns. Never substitute unverified or blocked
  checks for required verification. Stop and report unavailable delegation
  rather than silently switching to a more expensive execution agent. The
  primary may execute verification only with explicit user authorization if
  delegation is blocked.

## Independent review and correction

1. The Implementor completes the approved task and identifies the checkpoint
   baseline and working snapshot, including staged, unstaged and relevant new
   files. Freeze those inputs during verification and review.
2. The Tester runs the selected deterministic checks and returns its evidence.
3. The primary selects the client-specific Reviewer role (in Codex, the
   custom `reviewer` agent). Supply the approved requirements, scope,
   worktree, baseline, snapshot identity, and compact verification evidence
   with references for any necessary detail. The Reviewer reads the actual
   changes in that worktree rather than receiving a pasted diff or relying on
   the Implementor's summary. If the role is unavailable, report the gap;
   do not substitute a generic agent or label self-review independent.
4. The primary sends confirmed actionable findings back to the Implementor
   for focused fixes. A material evidence gap goes through the primary to the
   Tester for a specific check, not to the Reviewer for execution. Optional
   improvements do not trigger corrections.
5. After a fix, the Tester reruns only checks whose relevant inputs or
   assumptions changed. Pass the new snapshot, affected evidence and open
   findings to the Reviewer for a focused re-review. Reuse the same Reviewer
   context when available; do not resend unrelated history, reread unaffected
   files, re-review unchanged behavior or repeat valid verification.
6. The Reviewer returns an acceptable, changes required or blocked outcome.
   The primary tracks attempts per unresolved issue: allow at most two
   automatic correction attempts, then escalate if it remains unresolved.
   Do not treat unavailable review or required evidence as acceptance.

## User checkpoints

Continue routine fixes and focused verification without another approval
within the accepted scope and existing permissions. Escalate significant
architectural changes or disagreements, breaking compatibility or public
interface changes, destructive operations, new permission requirements,
persistent unresolved defects and conflicting requirements. Report completion
of each approved major milestone to the user.

Make local commits only when explicitly authorized by the task or milestone
and follow Conventional Commits. Do not automatically push, publish releases
or broaden permissions.
