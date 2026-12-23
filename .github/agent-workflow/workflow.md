# Multi-agent engineering workflow

The intended engineering roles are Architect (planning and design),
Implementer (implementation and corrections), Tester (verification execution)
and Reviewer (independent review). At this stage the primary agent owns
implementation, verification planning, acceptance of evidence and fixes; only
the [Tester](roles/tester.md) is a separate role. Independent review can be
added later without changing this workflow's delegation contract.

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
  available prior results. Do not send unrelated conversation history. The Tester handles necessary execution
  prerequisites; the primary does not run separate prerequisite checks.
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
