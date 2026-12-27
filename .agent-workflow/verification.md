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
- Have the consuming project define verification selection, prerequisites
  and entry points. For every agent-triggered test run, select a reviewed
  ProjectVerification wrapper or a compatible project entry point as
  described in the Tester contract. Do not prescribe consumer launchers here.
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
3. For each independent review checkpoint, the primary starts a fresh
   independent Reviewer through the active client adapter, explicitly without
   inherited parent conversation. Supply the approved requirements, scope,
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
   findings to the same Reviewer for a focused re-review, identifying the
   corrections since its last reviewed snapshot. Reuse that Reviewer for all
   correction and re-review cycles within this checkpoint. Do not start a new
   Reviewer merely because the candidate changed. If that Reviewer cannot be
   resumed, report the blocker and obtain user guidance before replacing it.
   Limit re-review to resolution of outstanding findings from the initial review
   or earlier corrections and any defects or regressions introduced by the
   latest corrections, with affected evidence.
   Do not resend unrelated history, reread unaffected files, re-review unchanged
   behavior, repeat valid verification or open a new general review. Separately
   triage incidentally discovered unrelated defects; do not automatically add
   them to the correction cycle. If a material unrelated concern prevents
   acceptance, stop and request user guidance. A broader independent review
   requires a separate user-approved checkpoint.
6. The Reviewer returns an acceptable, changes required or blocked outcome.
   Do not treat unavailable review or required evidence as acceptance.

## Checkpoint budgets and stop conditions

The primary keeps a single ledger for the approved checkpoint, starting at
zero. Check the ledger before assigning any correction, rerun or re-review:

- **Two automatic corrections per unresolved issue.** Charge one attempt to
  each issue deliberately addressed by a focused correction round, when that
  round begins. Multiple edits or checks in the round are not extra attempts.
  The second attempt may receive the verification and review needed to
  assess it, subject to the checkpoint limits below. If evidence shows the
  issue still unresolved after that attempt, stop; do not start a third.
- **Three unsuccessful verification cycles per checkpoint.** Count the
  initial verification and focused reruns alike. A cycle is one planned set
  of required checks for a snapshot, including its prerequisites. Charge
  once when the cycle ends without trustworthy passing evidence for all its
  required checks (failed, blocked or incomplete), not once per command,
  failure, diagnostic, or log retrieval. A newly assigned rerun is a new
  cycle; finishing the currently running set is not.
- **Two unsuccessful re-reviews per checkpoint.** The initial independent
  review is required but does not count against this limit. Charge one for
  each completed follow-up review of a correction or newly supplied evidence
  that returns changes required or blocked, regardless of finding count.
  Acceptable reviews and passing verification cycles do not consume their
  respective failure budgets or refund earlier failures.

New defects start at zero only in their own per-issue ledger. Failures that
reveal them still count against the same checkpoint limits. Recurrences of
the same unresolved defect retain its count; renaming or splitting findings,
artificially splitting the checkpoint, or changing specialist threads does
not reset any count. A genuinely separate, user-approved checkpoint has its
own ledger.

Stop automatic correction, verification reruns and re-review as soon as the
third unsuccessful verification cycle, second unsuccessful re-review, or
second unsuccessful correction for any unresolved issue is established. Keep
the work and evidence intact. Send the user a structured handover with the
checkpoint and snapshot, unmet requirements and open findings, all ledger
counts and limits reached, observed failures or blockers and evidence
references, attempted corrections, and the smallest proposed recovery.
Request guidance before resuming; there is no automatic recovery role or
fallback. Exhaustion is not acceptance and never waives a required gate.

## Retry and waiting discipline

- Diagnose a failing command before repeating it. The primary authorizes a
  specific retry only when new evidence supports another attempt, a relevant
  prerequisite or input changed, or a documented transient failure has
  cleared or has a documented retry procedure. Record the reason and prior
  outcome. Repeating an unchanged failure without such a basis is not a
  correction. Never retry a denied approval or weaken permissions. Different
  required checks and valid focused reruns are not duplicates merely because
  they use the same wrapper.
- Use the longest appropriate supported blocking wait for the active
  specialist. Do not duplicate its work or edit the frozen inputs while
  waiting. A timeout is not a failure, a completed cycle or a reason to
  respawn. If timeouts repeat, reassess worker status, pending approvals and
  the assignment before waiting again; do not loop through short polls.
  Continue necessary tool completion polling and normal approval procedures.
- Include the current ledger and relevant retry basis in specialist
  assignments and focused follow-ups. Specialists report evidence against
  that assignment; the primary updates the ledger and decides whether any
  further attempt is allowed.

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
