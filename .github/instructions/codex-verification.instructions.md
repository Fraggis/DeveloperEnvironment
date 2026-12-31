---
applyTo: "**"
---

# Opt-in Codex engineering workflow

In a project that opted into CodexAgents, read the
[shared workflow](../../.agent-workflow/verification.md) before planning
verification or independent review. This adapter does not change global
Codex behavior or select checks on behalf of the project.

- As primary, explicitly assign all planned verification to the project-local
  custom `tester` (GPT-6 Luna, low reasoning), including prerequisites,
  diagnostics and approval-sensitive execution. Wait for its report; do not
  run those checks in the primary unless the user explicitly authorizes a
  fallback after delegation is blocked.
- For independent review, explicitly assign the actual worktree snapshot and
  Tester evidence to the project-local custom `reviewer` (GPT-6.2 Sol, medium
  reasoning). Follow the shared correction and re-review limits. Do not
  substitute a generic agent or describe self-review as independent.
- On each new Tester or Reviewer spawn, explicitly set `fork_turns: "none"`.
  Select the project-local role via `agent_type`; leave model and effort
  overrides unset so the installed role definition supplies both settings.
  Do not omit the history argument or use a client that cannot express it.
- Write a concise, self-contained assignment. For Tester include worktree,
  snapshot, prerequisite guidance, exact check scope and the deterministic
  entry point. For Reviewer include requirements, worktree, baseline, snapshot
  and compact Tester evidence (or name the evidence gap). Keep the existing
  role contracts and use focused follow-ups for valid reuse. Carry the
  shared checkpoint ledger and any retry basis into those assignments;
  a new thread does not create a new budget.
- Use the client's blocking agent wait with the longest appropriate
  supported duration. If it times out repeatedly, check the worker and any
  pending approval before deciding how to continue. Do not launch a duplicate
  worker, rerun its commands or edit the frozen snapshot while waiting.
- Report unavailable roles or model selection rather than silently substituting
  another model. When acting as either specialist, follow its role contract
  without further delegation.

If the client does not automatically load VS Code-style instruction files,
explicitly ask the primary to read this adapter and follow its linked workflow.
