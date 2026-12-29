# Multi-agent engineering workflow

The primary agent normally assumes the [Coordinator](roles/coordinator.md)
role: manage execution, ownership, dependencies and checkpoints. The
[Architect](roles/architect.md) owns requirements and solution design; the
Implementor produces and corrects the actual deliverables within the accepted
design. The primary may combine Architect, Coordinator and Implementor
responsibilities for straightforward work, or delegate design/implementation
when supported and appropriate. Identify actual assignments; neither an extra
Coordinator agent nor a separate Architect invocation is mandatory. The
[Tester](roles/tester.md) executes verification; the [Reviewer](roles/reviewer.md)
independently assesses the actual changes and evidence; the [Auditor](roles/auditor.md)
independently audits execution. Their independence and prohibition on further
delegation are unchanged. In this workflow, "primary" denotes the agent
responsible for coordinating the assigned checkpoint; the root primary retains
shared ownership when multiple checkpoints run concurrently.

Apply existing project and environment instructions, including test scope,
toolchain versions, required checkpoints, sandbox and approval rules. This
workflow supplements those instructions; it does not lower verification quality.

## Responsibility transitions and escalation

The shared general coding principles' **Minimum viable outcome and resource
limits** policy governs scope, milestone exit and resource stop conditions.
Use management responsibilities when the decision warrants them, not as a
mandatory extra agent or checkpoint. The primary may assume sequential or
combined responsibilities; explicitly identify the actual role and preserve
required independence.

- **Project Manager (planning responsibility):** recommend the minimum useful
  milestone, priorities, non-goals, exit criteria, cost/time envelope and
  deferred alternatives. Obtain the user's decision where required. Hand
  accepted objectives to the Architect when technical design is unresolved,
  otherwise directly to the Coordinator.
- **Architect (technical design):** establish a sufficient solution within
  those constraints; return the proposed or accepted design, interfaces,
  risks and acceptance criteria to the Coordinator. An assigned Architect
  hands off to the primary, not a nested Coordinator or worker; the primary
  assumes execution ownership. A materially unresolved design or changed
  requirement requires the applicable decision before dependent work.
- **Coordinator (execution):** translate the accepted design into assignments,
  sequencing, ownership, model routing and verification. Retain the single
  existing checkpoint ledger and apply the milestone's resource envelope
  alongside the checkpoint budgets. Route routine implementation defects
  to the Implementor and evidence gaps to the assigned verification executor.
  Consult the Architect for material design incompatibilities; return
  scope, value, priority or resource trade-offs to the planning
  responsibility and the user for any required authorization. Do not
  independently relax a requirement or extend a limit.
- At milestone exit or material scope/resource conflict, return the actual
  delivery, evidence and residual risks to the planning responsibility and
  user as appropriate. Do not restart architecture, general review or
  implementation merely because a role changes. Deferred ideas are not
  correction rounds. Release decisions remain governed by the existing
  verification, independent review/audit and promotion rules.

No additional orchestration layer, approval stage, role mapping or agent
invocation is required by these handovers.

## Coordination and verification delegation

- Complete the configuration synchronization preflight in the shared deterministic-verification
  instructions before specialist assignment. Read applicable project guidance and the current
  checkpoint before planning verification; do not start verification concurrently with instruction discovery.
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
- Prefer delegating meaningful verification sets to one Tester, including
  prerequisite discovery, launch probes, diagnostics, diff checks, builds,
  tests and static analysis. The primary may execute deterministic checks when
  delegation is unavailable, impractical or uneconomical under the shared
  acceptance significance policy. Record actual executor and reason; retain
  the same candidate-bound wrapper evidence. Do not duplicate in-flight work.
- Read the [Tester role and report contract](roles/tester.md) when planning
  delegated verification. Provide project root, exact commands (or
  project-documented procedures), required scope, current revision and
  available prior results. Do not send unrelated conversation history. The
  assigned executor handles the shared policy's execution-capability preflight
  before candidate checks and reports its evidence; do not duplicate probes.
- Freeze relevant inputs while the Tester executes. Do not run competing
  verification processes on the same worktree/build directory.
- Reuse evidence only when the command, options, environment and relevant
  inputs remain unchanged. After edits, invalidate affected checks and plan
  the minimum sufficient rerun. If validity is uncertain, explicitly assign
  a new check; the Tester never reruns a check automatically.
- Wait for the report. Resolve implementation defects through the assigned Implementor; update the
  plan and delegate affected reruns. Never substitute unverified or blocked
  checks for required verification. Report unavailable delegation; do not
  silently switch to a more expensive agent. Direct primary execution is an
  allowed recorded fallback under the shared policy, without separate approval
  solely for executor selection; preserve explicit independent-test, tool,
  permission and cost restrictions.

## Early design review and recurring material failure

Apply the shared deterministic-verification policy's early independent design
review and mandatory design reassessment. For material design decisions,
the Coordinator has the independent Reviewer challenge the Architect's (or
primary's) proposed design, assumptions, alternatives, affected interfaces,
invariants and positive/adverse acceptance controls before assignment to the
Implementor. Resolve material concerns before implementing. Routine reversible
changes within an established design require no separate early review. Start
the same independent Reviewer without inherited parent history at the design
stage where applicable; retain it for the initial independent candidate review
and subsequent focused re-reviews.

A direct material design finding or recurrence of the same causal invariant
after one focused correction requires design reassessment before further
affected edits, even if ordinary allowances remain or the primary is at High.
Supply the Reviewer actual requirements/design rationale, baseline and exact
candidate/diff, affected code, prior findings and correction history, actual
verification evidence, revised invariants/controls and open assumptions.
Consolidate causal findings; independently challenge the design, not just
the most recent fix. A focused design-only challenge does not create a new
candidate-review budget or substitute for required independent candidate
review. Retain the existing ledger, one bounded causal reassessment, resource
limits, Reviewer continuity and fallback rules. Do not self-review or broaden
scope; stop affected work for unresolved material design concerns or exhausted
limits. Independently authorized work can continue.

## Independent review and correction

1. The Implementor completes the approved task and identifies the checkpoint
   baseline and working snapshot, including staged, unstaged and relevant new
   files. Freeze those inputs during verification and review.
2. The assigned executor runs the selected deterministic checks and returns its evidence.
3. For each independent review checkpoint, the primary starts a fresh
   independent Reviewer through the active client adapter, explicitly without
   inherited parent conversation, unless that checkpoint's Reviewer was already
   started for early design review. In that case reuse the same independent
   Reviewer for the initial candidate review. Supply the approved requirements, scope,
   worktree, baseline, snapshot identity, accepted design and invariants, and compact verification evidence
   with references for any necessary detail. The Reviewer reads the actual
   changes in that worktree rather than receiving a pasted diff or relying on
   the Implementor's summary. If the role is unavailable, report the gap;
   do not substitute a generic agent or label self-review independent.
4. The primary sends confirmed actionable findings back to the Implementor
   for focused fixes, after applying mandatory design reassessment when triggered. A material evidence gap goes through the primary to the
   assigned verification executor for a specific check, not to the Reviewer for execution. Optional
   improvements do not trigger corrections.
5. After a fix, the assigned verification executor reruns only checks whose relevant inputs or
   assumptions changed. Pass the new snapshot, affected evidence and open
   findings to the same Reviewer for a focused re-review, identifying the
   corrections since its last reviewed snapshot. Reuse that Reviewer for all
   correction and re-review cycles within this checkpoint. Do not start a new
   Reviewer merely because the candidate changed. If a bounded capability check
   or supported resume attempt establishes that the original Reviewer genuinely
   cannot be resumed, apply the shared policy's one automatic fresh independent
   Reviewer continuation per checkpoint. Compare the client-native root/session
   identity and available current Reviewer dispatch/status to the retained
   checkpoint review/ledger record. A new session resuming the same
   checkpoint may not have the original worker; where the client only supports
   session-local workers, record this expected boundary and rehydrate directly,
   without a known unsupported resume probe. A distinct new approved checkpoint
   starts with its normal initial Reviewer, not a continuation replacement.
   When native dispatch coverage is absent, mark unknown rather than infer no
   Reviewer exists. Use supported worker state and retained evidence to avoid
   duplicating active work. An unexpected absent Reviewer is an Auditor warning,
   not a work stop; expected new-session rehydration is informational and unknown
   coverage is not a verified absence. A user-reported new-session boundary is attributed,
   not native telemetry. Reserve the continuation/replacement slot before dispatch;
   do not retry an unavailable resume or treat a timeout alone as proof. Use the
   approved independent Reviewer mapping or an already approved equivalent
   handoff, with explicit clean-context request and the same permissions.
   Provide the exact review baseline/last reviewed snapshot, corrected candidate,
   original findings/dispositions, correction diff references and affected
   evidence. The replacement reads the actual changes, independently establishes
   closure of the findings and correction-induced regressions, and reports what
   it checked. Carry the original ledger; a re-review counts against the remaining
   ordinary or escalation allowance according to its existing counting rule.
   No fresh general review budget, second replacement, generic unapproved agent,
   or self-review. If essential previous review evidence is inaccessible, the
   approved independent replacement cannot be obtained, or the review allowance
   is exhausted, record the gap and continue only authorized work independent of
   review closure, subject to all applicable correction/verification budgets.
   Do not stop implementation solely because a Reviewer thread is absent; block
   dependent review or final acceptance only if required independent assurance is
   not established. Seek guidance when the dependent gate cannot be completed.
   Record expected new-session rehydration as informational and unexpected
   continuity loss as a warning for the Auditor.
   Limit re-review to resolution of outstanding findings from the initial review
   or earlier corrections, their causally affected design guarantees, and
   defects or regressions introduced by corrections, with affected evidence.
   A pre-existing design weakness directly explaining open findings is in scope.
   Do not resend unrelated history, reread unaffected files, re-review unchanged
   behavior, repeat valid verification or open a new general review. Separately
   triage incidentally discovered unrelated defects; do not automatically add
   them to the correction cycle. If a material unrelated concern prevents
   acceptance, stop and request user guidance. A broader independent review
   requires a separate user-approved checkpoint.
6. The Reviewer returns an acceptable, changes required or blocked outcome.
   Preserve the actual findings, affected evidence, specific corrections and focused
   re-review disposition for the shared execution summary and final Auditor. A clean
   review still identifies the evidence and scope checked; do not manufacture findings.
   Do not treat unavailable review or required evidence as acceptance.

## Final process audit

After required work and reviews reach a terminal state, record the authorized
feature-branch publication outcome, then attempt the independent
[Auditor](roles/auditor.md) on the exact candidate where supported. Apply the canonical
shared verification policy's acceptance significance and reporting rules even for
blocked work. Semantic review does not establish process audit execution. A changed
candidate needs matching evidence. Apply the shared candidate-acceptance versus
operation-level assurance contract: independently establish material candidate
quality, applicable authorization and resulting state; report unavailable
operation correlation as a warning/unknown where material requirements are
otherwise met. Preserve unresolved material risks, actual adverse evidence
and stricter project gates. Never infer no operation occurred, an operation
was verified, or an independent audit Pass from unavailable telemetry.
Do not expand the MVP to solve optional assurance gaps; track them separately.

## Checkpoint budgets and stop conditions

The primary keeps a single ledger for the approved checkpoint, starting at
zero. Check the ledger before assigning any correction, rerun or re-review:

- **Two automatic implementation corrections per unresolved issue.** Charge
  one attempt to each implementation issue deliberately addressed by a focused
  correction round, when that round begins. Multiple edits or checks in the round
  are not extra attempts. Confirmed recovery-only issues use the separate
  recovery allowance below, not this implementation allowance. The second
  attempt may receive the verification and review needed to assess it, subject
  to the checkpoint limits below. If evidence shows the issue still unresolved
  after that attempt, stop; do not start a third.
- **Three unsuccessful implementation verification cycles per checkpoint.**
  Count the initial verification and focused reruns alike. A cycle is one
  planned set of required checks for a snapshot. Charge once when it ends
  with failed or incomplete candidate evidence, not once per command,
  failure, diagnostic or log retrieval. Exclude only a demonstrably
  environment-only or verification-only failure as classified under the shared
  deterministic-verification policy. Mixed candidate/recovery failures and
  unexplained incomplete evidence still count. Resuming a solely recovery-
  interrupted set to finish its affected checks is not a new implementation
  cycle unless it establishes a candidate failure or remains unexplained.
- **Bounded recovery allowance (environment and verification).** Track
  environment-only and verification-only recoveries separately, with at most
  two automatic recovery rounds per unresolved causal issue/prerequisite and
  three combined automatic recovery rounds per checkpoint. This is the existing
  environment cap shared with the new category, not an additional allowance of
  three. Charge once at the start of each focused recovery round, including its
  justified retry or launch probe; group related failures (e.g. five assertions
  sharing one stale expectation). Initial evidence inspection is not a corrective
  round. Each focused correction has one planned affected rerun; an unchanged
  failure is not grounds for another retry. Preserve all prior recovery charges
  across specialties, classifications and follow-ups. A verified recovery-only
  issue does not consume implementation corrections or unsuccessful implementation
  cycles solely for that issue. Required failed/incomplete checks remain a gate
  until valid passing evidence exists. Stop before a round would exceed either
  cap; unresolved recovery at the limit requires user guidance.
- **Two unsuccessful re-reviews per checkpoint.** The initial independent
  review is required but does not count against this limit. Charge one for
  each completed follow-up review of a correction or newly supplied evidence
  that returns changes required or blocked, regardless of finding count,
  except a documented block solely due to a confirmed environment-only or
  verification-only failure under the shared classification policy, with no
  material candidate/review concern. Do not assign dependent review while
  required evidence is unavailable.
  Acceptable reviews and passing verification cycles do not consume their
  respective failure budgets or refund earlier failures.

New defects start at zero only in their own per-issue ledger. Failures that
reveal them still count against the same checkpoint limits. Recurrences of
the same unresolved defect retain its count; renaming or splitting findings,
switching recovery category, artificially splitting the checkpoint, or changing
specialist threads does not reset any count. A genuinely separate, user-approved
checkpoint has its own ledger. Preserve the original events and charged category;
if subsequent inspectable evidence establishes that a previously charged event
was solely a recovery-only issue, record a linked, justified reclassification
under the applicable policy revision. Correct only eligible implementation
charges; retain all original accounting and count prior actual corrective
rounds addressing confirmed recovery-only issues toward the combined cap
(a failed initial check is not itself a recovery round). Do not double charge
the same round or create a new allowance. Do not retrospectively change an
original failed verification result or stop decision, waive independent review,
or reclassify mixed/unknown failures. Reconcile all counters before resuming;
do not open a new checkpoint just because the policy changed.

For the affected checkpoint, stop ordinary automatic correction, verification
reruns and re-review as soon as the third unsuccessful implementation
verification cycle, second unsuccessful re-review, second unsuccessful
implementation correction for any unresolved implementation issue, or an
unresolved recovery issue at either recovery limit is established.

### Single automatic higher-effort escalation

Follow the shared deterministic-verification policy's bounded automatic
implementation escalation rule. Before another same-tier attempt, determine
whether a demonstrated technical implementation defect and eligible budget
trigger justify the one standing authorized next-tier handoff. This may occur
at a normal implementation/re-review limit or earlier for repeated material
regressions with a documented design-level recovery basis. Do not escalate
recovery-only failures, missing observability, actual unauthorized operations,
denied approvals, incompatible requirements, or out-of-scope problems. If
already at High for ordinary work with no eligible authorized escalation,
no approved target-tier execution path exists, or user scope/cost limits
prohibit it, stop for guidance.

- Charge the single escalation slot when the escalation attempt starts. Freeze
  the current candidate and ledger; hand off exclusive editing responsibility
  to the configured next-tier Implementor or execute directly in the primary
  when it is already at the explicitly authorized tier for this escalation
  or can select that exact approved model/tier through supported controls.
  A direct High primary for a previously approved Medium-to-High escalation
  is not a High-to-higher escalation. If the named role is unavailable,
  select the eligible direct primary path without sending a known unsupported
  dispatch. If a dispatch already failed, use the same reserved slot only if
  the previous worker is confirmed never started or terminal, editing ownership
  is reconciled, and the exact approved target tier is established. Do not
  retry a denied operation or a possibly active worker; no second specialist
  dispatch/slot. Prefer a concise clean-context handoff on delegation; report
  observed capability rather than assume isolation or role/model selection.
  Direct primary execution retains coordination, uses the Implementor's
  design/acceptance-invariant and focused controls, and is attributed as direct
  implementation with reused context, not independent review or clean delegation.
  The primary retains ledger ownership and does not compete for edits.
- Retain all ordinary implementation correction, unsuccessful verification,
  re-review and shared recovery counts. The separate escalation ledger permits
  at most two additional focused implementation correction rounds **total**
  for the checkpoint's scoped issue, one planned affected verification cycle
  per round, and at most two assigned focused independent re-reviews total.
  Charge each correction at its start and each verification/re-review when
  assigned; preserve the outcome, failures, interruption, scope and evidence.
  This allowance is not per issue or per thread, and passing checks or reviews
  do not refund slots. Retain the same independent Reviewer where valid,
  or use the one authorized focused independent replacement as specified above;
  do not ask the Implementor to independently review itself. Reuse unchanged
  results. The existing recovery-only budget is not increased or reset.
- Stop early if a correction has no credible new basis, repeated unchanged
  failure, significant unresolved scope/architecture conflict or material
  safety/authorization risk. Stop at escalation exhaustion with unresolved
  work; no second handoff, respawn, recursive escalation or additional effort
  tier under this allowance. If resolved, restore ordinary effort and finish
  authorized acceptance; no fresh ordinary allowance is created for the
  checkpoint. Remaining ordinary work may use only remaining ordinary budgets;
any issue requiring another escalation or an exhausted allowance requires guidance.

Keep the work and evidence intact on terminal stop. Send the user a structured
handover with the checkpoint and snapshot, unmet requirements and open
findings, all normal/recovery/escalation ledger counts and limits reached,
observed failures or blockers and evidence references, attempted corrections,
actual or unavailable escalation routing and the smallest proposed recovery.
Request explicit guidance before resuming an exhausted or ineligible
checkpoint. For genuinely independent authorized work follow Graceful degradation
in the shared deterministic-verification instructions. Exhaustion is not
acceptance and never waives a material required gate.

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
persistent unresolved defects after the eligible bounded escalation and conflicting
requirements. Report completion
of each approved major milestone to the user.

Follow the shared general coding principles' Git Branch and Promotion Safety
policy. Approved implementation on the designated writable feature/task branch
includes standing checkpoint commit-and-push authority. The primary publishes
safe scoped work at meaningful checkpoints and before handover, including at a
blocked terminal state or exhausted budget, with actual verification/review/audit
status and verified remote revision. This is not a new correction round or a
claim of acceptance; preserve independent review and all promotion gates. Honor
explicit restrictions and private evidence boundaries. Use Conventional Commits.
Do not publish releases, merge or broaden permissions without authorization.
