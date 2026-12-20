# Incremental verification workflow

The primary agent owns implementation, verification planning, acceptance of
evidence and fixes. The Tester executes the planned checks and returns evidence.
Apply existing project and environment instructions, including test scope,
toolchain versions, required checkpoints, sandbox and approval rules. This
workflow supplements those instructions; it does not lower verification quality.

## Primary agent

- Read applicable project guidance and the current checkpoint before planning
  verification; do not start verification concurrently with instruction discovery.
  Reading source, documentation and repository state to plan or implement a
  change is permitted in the primary. Executing a check to establish evidence
  is verification, even if it is only a single shell command.
- Select focused tests, relevant builds, parsing, static analysis and diff checks
  according to the project's incremental policy. Include broader checks when
  shared infrastructure changes or a review/release checkpoint requires them.
- Delegate the entire selected verification set to one Tester before running
  any verification command. Include prerequisite discovery, tool/OS version
  checks, launch probes, sandbox and exit-code diagnostics, and diff checks as
  well as builds, tests and static analysis. Do not run these in the primary,
  even for a quick preflight, a retry, or while waiting for the Tester.
- Provide project root, exact commands (or project-documented procedures),
  required scope, current revision and available prior results. Do not send
  unrelated conversation history. The Tester handles necessary execution
  prerequisites; the primary does not run separate prerequisite checks.
- Freeze relevant inputs while the Tester executes. Do not run competing
  verification processes on the same worktree/build directory.
- Reuse evidence only when the command, options, environment and relevant
  inputs remain unchanged. After edits, invalidate affected checks and plan
  the minimum sufficient rerun. If validity is uncertain, rerun.
- Wait for the report. Resolve implementation defects yourself; update the
  plan and delegate affected reruns. Never substitute unverified or blocked
  checks for required verification. Stop and report unavailable delegation
  rather than silently switching to a more expensive execution agent. The
  primary may execute verification only with explicit user authorization if
  delegation is blocked.

## Tester

- Execute only the delegated checks, in the designated worktree, in the
  prescribed order. Read applicable project and environment instructions.
- Resolve and actually launch the required tool/version. Respect sandbox and
  approval requirements; do not install tools, change permissions, or bypass
  denied approvals. When applicable, request the narrow approval for the
  required command from the Tester thread. If the client cannot surface that
  approval, stop and report blocked; do not ask the primary to execute it
  silently. Report missing or inaccessible prerequisites as blocked.
- Do not edit production code, tests, configuration or trackers. Normal
  prescribed build/test outputs and isolated diagnostic logs are permitted.
- Prefer deterministic tooling: use structured test results, exit codes and
  explicit completion status. Capture verbose output in a temporary log
  outside tracked source. Do not feed successful full logs to a model.
  Read only bounded failure excerpts when needed to identify the failing
  check; preserve full logs for inspection. Do not suppress failures.
- Do not invent additional tests, rerun successful checks, parallelize tests
  whose project guidance requires serialization, or make corrective edits.
  Report failures, skipped checks and environmental limitations to the parent.
- If a test command cannot expose counts, mark counts unavailable; a successful
  test invocation with no trustworthy completion evidence is incomplete.
  For non-test commands, counts are not applicable.
- Return control to the primary agent after the requested checks; no further
  work unless explicitly requested.

## Report contract

One compact record per check, plus an overall status. Include:

- Worktree/revision and input identity or parent-supplied snapshot identifier.
  Record whether inputs changed during execution; flag uncertain evidence.
- Check name, exact command/arguments, working directory, actual tool/version
  when material, elapsed time, exit code (or not started).
- Status: passed, failed, blocked, incomplete, or not-run. For tests include
  discovered, passed, failed, skipped and not-run counts when available.
  Identify skip reasons and distinguish tool failure from a failed assertion.
- Log or machine-readable result path, and concise relevant failure diagnostics
  (test name, location and error); record analyzer findings as required by
  project policy, including rule/severity/path/line/message.
- Overall status, limitations, and whether a further decision is needed.
  Required failures/blocks/incomplete checks prevent an overall pass.

Use project-owned validation scripts before introducing another runner. For
Pester, for example, configure a sequential run with PassThru enabled and
extract counts and result from the returned object before reporting; direct
detailed output to a log. The invoking script must propagate failure and not
claim a pass for discovery errors, zero tests when tests were expected, or
an incomplete run. A project-defined exit policy remains authoritative.
