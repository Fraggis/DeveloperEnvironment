---
applyTo: "**"
---

# Opt-in Codex engineering workflow

In a project that opted into CodexAgents, read the
[shared workflow](../../.agent-workflow/verification.md) before planning
verification or independent review. This adapter does not change global
Codex behavior or select checks on behalf of the project.

- As primary, prefer assigning meaningful verification to the project-local
  custom `tester` (GPT-6 Luna, low reasoning), including prerequisites and diagnostics.
  Wait for its report; use recorded direct execution where permitted by the shared
  acceptance significance policy, with the same deterministic evidence and permissions.
- For independent review, explicitly assign the actual worktree snapshot and
  verification evidence to the project-local custom `reviewer` (GPT-6.2 Sol, medium
  reasoning). Follow the shared correction and re-review limits. If genuine
  resume unavailability is established (including an expected new session
  with session-local workers), use the shared single continuation/replacement
  authorization for a fresh approved independent Reviewer with the same
  mapping (or an already approved equivalent independent handoff) and focused
  outstanding-finding scope. Keep the existing ledger and record the actual
  identity and continuity break. Report unexpected absence of an expected
  Reviewer as a warning, not a stop for otherwise authorized implementation or
  verification. Do not substitute an unapproved generic agent or describe
  self-review as independent; required independent review still gates acceptance.
- After verification and review, assign the final process checkpoint to the
  project-local custom `auditor` (GPT-6 Luna, low reasoning). Supply the exact
  candidate, policy revision, authorized branches and observed Git actions,
  compact verification and review receipts, and sanitized AgentAudit evidence.
  Require matching terminal evidence before claiming independent audit Pass.
  If named dispatch or AgentAudit evidence is unavailable, record the actual
  limitation and apply the shared acceptance significance policy. Do not block
  candidate acceptance solely for missing audit-only telemetry.
  Do not substitute self-review or a generic role.
- Apply the [shared single automatic higher-effort escalation](../../.agent-workflow/verification.md#single-automatic-higher-effort-escalation)
  from the actual assigned Implementor's model and effort, not the Coordinator's
  defaults. For GPT-6.2 Sol, select the installed project-local
  `implementor-medium` from Low or `implementor-high` from Medium. These
  definitions change effort, not model. Require effective named-role
  availability and explicit clean handoff before attempting either mapping.
  On another model, use only an approved supported same-model next-tier
  selection; these definitions are not cross-model fallbacks. If the named
  mapping is unavailable, an already authorized target-effort primary (including
  a user-selected Sol High session for an approved Medium-to-High escalation)
  or supported exact approved effort selection may implement directly within the
  same single escalation slot. Check the effective selected model/effort and
  exclusive editing ownership; distinguish selection from independently observed
  backend execution. If a dispatch already failed, confirm the worker never
  started or is terminal before using the same reserved slot; no second dispatch,
  denied-approval retry or ambiguous ownership. At ordinary High without an
  eligible authorized escalation, unknown/unsupported target tier, or inability
  to establish an approved execution path, stop for guidance. Report direct
  execution and context reuse honestly, not a clean child or model override.
  Record requested and observed routing separately; a configured role is not
  evidence of deployment, discovery or execution.
- On each new Tester, Reviewer or Auditor or approved recovery Implementor spawn,
  explicitly set `fork_turns: "none"`.
  For named dispatch select the project-local role via `agent_type`; leave model and effort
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
  another model. When acting as a specialist, follow its role contract
  without further delegation.

If the client does not automatically load VS Code-style instruction files,
explicitly ask the primary to read this adapter and follow its linked workflow.
