<!-- TrackingOwnerId: d7d0672e-f7d1-46a3-be09-59b0b950c86f -->

# DeveloperEnvironment tracking and session handoff

This public handover records project development and shareable design
context. Keep personal information, private repository details and
machine-specific paths out of it.

## What are we trying to solve?

Imagine you work on three projects that each have their own VS Code instruction files. You want Codex to read the right instructions for whichever file you're editing. You shouldn't have to remember a second installation step every time you set up a project.

That's why a project package can depend on the user-scoped Codex package. The project keeps its own rules. The Codex package adds the instructions for discovering those rules to a shared `~/.codex/AGENTS.md`. If you've already written personal guidance there, it needs to survive installation, updates and removal.

**Where we are now** — User-scoped packages work with legacy receipts. Stage 4
connects project managed-section installation, update and removal to the
durable journal. Stage 4D (managed repository configurations) passed
milestone verification and independent review and is committed on the
feature branch. DeveloperEnvironment has adopted all six canonical workflow
files as tracked, managed publications.

If you're picking up the work, start with the [current checkpoint](#current-checkpoint) and the [session instructions](#resuming-work). If you're looking for ideas we've set aside, see [future improvements](#future-improvements).

## Current checkpoint

- **Active feature** — User-scoped configurations and per-file managed sections
- **Branch** — `feature/user-scoped-configurations`.
- **Baseline** — Stage 4B is committed as `32cefcc` and Stage 4A as `9d84943`. Stage 3A (`5ba57b1`)
  and Stage 3B (`447170a`) established the existing journal and production
  project install/update recovery. The related configuration collection was
  not modified.

**Immediate maintenance blocker (2026-12-25): orphaned user dependency
registration.** A real configuration rollout reproduced the failure described
in [automatic dependency reconciliation](#automatic-dependency-reconciliation-stages-57).
Destination-only sync updated two files and verified their bytes, but the shared user
configuration update and all five affected project reinstall previews were
blocked by one stale holder. The old checkout and referenced receipt were
reported absent; two other holders' paths and receipts were reported present.
These are reported Windows-session observations, not a local rerun here.

**Committed repair (`6de8d8c`).**
Uninstall has an [explicit retirement and recovery mode](UserScopedConfigurations.md#retire-a-deleted-project-registration).
It retires one legacy registration from one named user receipt,
using the existing single-receipt journal and leaving the installed content
and other owners intact. Retirement requires independent confirmation of
deletion; linked worktrees and final dependency-only ownership remain out of
scope. This is the underlying repair mechanism, not the intended everyday
workflow. Automatic reconciliation remains planned for Stages 5–7.

The deterministic focused run passed 22 tests with no failures or skips
on PowerShell 7.7.1 and Pester 6.2.0. It covers authorization, preservation
of other ownership and bytes, ambiguous and pending states, rollback and
committed journal recovery. The initial focused run failed two fault-mock
tests; the corrected run supersedes it. The dependency, uninstall,
transaction journal and packaging batch discovered 95 tests: 90 passed,
4 symbolic-link cases were skipped because Windows required administrator
privileges, and one packaging assertion expected obsolete install-help
wording. After updating the help assertions, the packaging suite passed
all 13 cases on its own; its counts replace the packaging portion of the
batch. No full repository suite ran.

The static wrapper parsed and analyzed the edited PowerShell files on
PowerShell 7.7.1 with PSScriptAnalyzer 1.25.0, with no parse or analyzer
errors. The user-scope module retained two existing ShouldProcess warnings;
the user-scope test reported one existing automatic-variable warning and
five unused-variable findings for values passed between Pester lifecycle
blocks. The packaging test had no findings. The independent Reviewer
accepted the corrected implementation and test evidence.

No live receipt has changed. Next, preview and apply the specific repair
on the affected machine with user authorization. Then update the shared user
configuration once and reinstall the five existing consumers. Verify actual
deployed bytes and receipts, not
only success status. Do not edit the live receipt manually. Broader global
synchronization and tool provisioning remain separate; this is not Stage 5
or coordinated cross-scope recovery.

**Committed checkpoint** — Stage 1 (`c788a56`) added manifest v2 validation
and kept v2 execution disabled. The sync follow-ups (`921ece6`, `deaf2a7`)
keep global sync project-only, separate preserved edits from conflicts,
and report configured worktrees, proposals and outcomes without repeating
the same files. No synchronization failure boundary changed.

**Stage 2 checkpoint (`d771a50`)** — The receipt infrastructure reads project v4/v5 and user v1/v2
receipts and distinguishes package IDs, installation UUIDs and filesystem
identities. Stable addresses use the configuration-root identity and package
ID. Discovery accepts the same configuration root after a move without
rewriting receipts, but destination roots, dependency locators and link
targets must still validate. Aliases are discovery hints, not ownership
proof. Stage 5 must retain conservative source mapping and payload checks
for user v1 receipts because they lack recorded source provenance.

Legacy manifests still write project v4 and user v1. Legacy user operations
reject relevant v2 claims, stable dependency references and duplicate
v1/v2 installation UUIDs before mutation. Unrelated valid v1 installations
remain usable. See [receipt compatibility](ReceiptCompatibility.md).

**Stage 3A checkpoint** — The internal journal handles regular file creation,
replacement and removal, including receipt writes. Project journals use
individual worktree Git metadata; user journals use local app data. Verified
sibling stages and backups allow same-parent renames. The checksummed log
persists the plan before mutation, makes the commit decision explicit, and
remains until verified rollback or committed cleanup is complete. See the
[journal format and recovery contract](TransactionJournal.md).

Preflight rejects destinations that share an original file identity before
creating transaction state. The journal reader independently rejects the
same conflict during recovery.

Stage 3A is limited to serialized, local NTFS activity with existing
destination parents. It preserves ambiguous bootstrap, partial writes and
externally changed objects. Tests exercise process termination, not arbitrary
power loss. Directory, link, exclusion and coordinated operations are not
implemented by this prototype.

**Stage 3B project installation** — Eligible project-only install/update
transactions now journal directories, copies, file links, dependency
releases, Git excludes and all updated v4 receipts. The authoritative
journal stays in individual worktree metadata. Shared Git exclude edits
and receipt-only claim changes publish a temporary pending record in the
common Git directory. Siblings discover it before using shared state.
The journal must record finalization before removing the pending record
that releases shared ownership. Late cleanup does not undo later sibling
changes.

Install and uninstall can recover before replanning with ShouldProcess
approval. Synchronization still blocks overlapping pending recovery.
Cross-scope dependency
registration/release and otherwise supported layouts outside the
verified recovery envelope explicitly use the complete legacy path.
Missing or corrupt evidence never permits fallback.

**Verification checkpoints** — Stage 2's broad compatibility run recorded
362 passes, 16 native-link skips and three stale-module example failures.
All three passed in a fresh example/dependency/packaging run (37 passed).
The later receipt/user-scope review passed 77 with 2 skips and the separate
installation/uninstall/examples run passed 110 with 12 skips.

On Windows with PowerShell 7.7.1 and Pester 6.2.0, the retained Stage 3A
journal suite passed 32 with no failures or skips. The packaged Stage 3B
suite passed 19 with one native-link skip. Actual process interruption
tests cover rollback, committed cleanup, exact file and v4 receipt identity
restoration, recovery from a sibling, owner removal, and cleanup after
the release of shared state. They also cover read-only WhatIf, declined
recovery, corrupt and inconsistent evidence, and a simulated unsupported
filesystem capability result.

Planning, receipts and stable receipts, dependencies, packaging, examples,
uninstall, and both synchronization suites passed 323 with 10 skips and
no failures. The execution suite first passed 69 with 8 failures and 8
skips. Six cases were explicitly routed to the legacy path to retain their
handled-failure expectations; two were corrected for durable recovery.
All eight passed the focused rerun. Final spot checks passed for exact
v4 receipt identity restoration after interrupted update and rejection of
an inconsistent pending record. AST parsing covered all 37 PowerShell
files; PSScriptAnalyzer 1.25.0 reported no errors, 18 existing warnings
and 176 informational findings. Git whitespace checks passed. No full
repository suite was run.

The complete corrected ConfigurationExecution.Tests.ps1 suite was subsequently
reported as run once, sequentially in a fresh PowerShell 7.7.1 process with
Pester 6.2.0: 77 passed, 0 failed, 8 skipped in 4 min 49.1 s. All skips
were symbolic-link tests for which Windows reported that creating symbolic
links required administrator privileges. Detailed log basename:
ConfigurationExecution-Stage3B.log (local log, not independently inspected).
No other suites or source/test/configuration changes were reported. These
counts replace the earlier execution-suite result for the corrected code;
do not add overlapping focused rerun counts.

**Stage 3B integration review** — Production now
validates overlapping journal paths and duplicate original identities
before creating the transaction store. It binds the receipt directory
parent after bootstrap when necessary, taking its rollback inventory
after the intentional infrastructure change.

Replacing a claiming receipt moves the original out of the catalog before
publishing its replacement. Unchanged claims must remain protected across
that gap, including claims on related receipts rewritten by the plan.
The existing common pending record now covers these cases; the journal
format, worktree authority and finalization order are unchanged.

The legacy fault tests retain their existing contract. Durable regressions
cover preflight rejection without infrastructure, an unrecorded directory
stage preserved for inspection, execution plus rollback errors, an
externally changed exclude preserved without partial rollback, committed
payload and receipt backup cleanup on retry, and sibling discovery plus
exact receipt/file restoration around receipt replacement.

**Local Stage 3B verification before the final review correction** — The configured Tester ran the two suites
sequentially through the deterministic launcher on PowerShell 7.7.1 with
Pester 6.2.0. These results apply to the uncommitted changes above; the earlier
execution-suite result is historical.

| Suite | Discovered | Passed | Failed | Skipped | Duration |
| --- | ---: | ---: | ---: | ---: | ---: |
| `ProjectTransactionJournal.Tests.ps1` | 24 | 23 | 0 | 1 | 243.372 s |
| `ConfigurationExecution.Tests.ps1` | 88 | 80 | 0 | 8 | 293.737 s |

All nine skipped tests required symbolic-link creation, which Windows denied
because administrator privileges were required. AST parsing passed on
`Modules/ConfigurationExecution.psm1`, `Scripts/ProjectTransactionJournal.ps1`,
`Tests/ConfigurationExecution.Tests.ps1`, and
`Tests/ProjectTransactionJournal.Tests.ps1`. A separate `git diff --check` exited 0 with
no whitespace errors and an LF-to-CRLF warning for
`Scripts/ProjectTransactionJournal.ps1`.

The authorized analyzer-only follow-up used PowerShell 7.7.1 and
PSScriptAnalyzer 1.25.0, passing one path per invocation for both the working
tree and the `d7b3b46` baseline. It exited 0 with no analyzer execution errors.
Both scans found 10 informational `PSProvideCommentHelp` findings in
`Modules/ConfigurationExecution.psm1` and no findings in the other three
files. No errors or warnings were reported, and no findings were new, changed
or resolved. Two existing findings moved five lines with the edits:
`Invoke-ConfigurationTransaction` to line 658 and `Assert-UninstallObject` to
line 1006. Pester, AST parsing and `git diff --check` were not repeated.

**Final review correction** — Version 2 rollback now validates each
transaction-created directory before the first rollback mutation. It permits
only immediate children that passed journal validation as targets, stages or
backups. It checks nested transaction directories separately and permits
entries already removed by a prior rollback attempt to remain absent. An
unexpected entry prevents all rollback mutations and leaves recovery evidence
intact. Non-recursive deletion and the serialized-writer boundary are unchanged.
Approved install recovery now forwards the existing transaction checkpoint so
the packaged tests can interrupt rollback itself and verify a successful retry.

The configured Tester used PowerShell 7.7.1 and Pester 6.2.0. The final packaged
v2 run verified refusal without partial changes, preservation of an incomplete
header, cleanup of a verified empty stage, and resumption of interrupted
rollback. The v1 journal suite was run because it shares the changed recovery
function. Both launcher runs exited 0 with no execution errors.

| Suite | Discovered | Passed | Failed | Skipped | Duration |
| --- | ---: | ---: | ---: | ---: | ---: |
| `ProjectTransactionJournal.Tests.ps1` | 29 | 27 | 0 | 2 | 275.083 s |
| `ConfigurationTransactionJournal.Tests.ps1` | 32 | 32 | 0 | 0 | 122.879 s |

Both packaged link tests were skipped because Windows required administrator
privileges for symbolic-link creation. The new dependency-release test checks
restoration of the original link object and target and the original receipt.
Before the final runs, two packaged assertions failed: the diagnostic match
was sensitive to line wrapping, and the public recovery path did not forward
the interruption hook. Both were corrected. The same earlier launcher run
also selected the execution suite instead of the intended v1 journal suite;
its 80 passes and 8 link skips preceded the final corrections and are not
included in the table.

All four PowerShell files changed for this correction parsed successfully.
Unfiltered PSScriptAnalyzer 1.25.0 reported no findings in the journal script,
public install script or v2 tests. The execution module reported 11
informational `PSProvideCommentHelp` findings: 10 existing and one for the
new internal `Repair-ProjectInstallation` entry point. There were no warnings
or error-severity findings. The first analyzer attempt on that module emitted
a null-reference error and stalled; a fresh per-file process completed with
exit 0 and no execution errors. `git diff --check` exited 0 with no whitespace
errors; Git warned about future LF-to-CRLF conversion for the two journal scripts.

**Targeted native-link verification** — The two cases skipped in the packaged
v2 run were manually verified on a link-capable Windows host with Pester 6.2.0.
Interrupted symbolic-link recovery passed in 8.19 s; restoration of the original
symbolic link and receipt passed in 13.39 s. The targeted run took 22.3 s:
2 passed, 0 failed, 0 skipped, and 27 intentionally not run. This closes the
native-link gap; it was not a repeat of the complete packaged v2 or repository suite.

**Post-3B installation reporting (local)** — Project and user installations
share a proposed file tree and a file-count summary. Mixed installs show
Project and User branches. User file actions come from the same validated
plan used for execution; receipt and holder writes do not affect counts.
Routine legacy rollback details are verbose; recovery warnings and failures
remain visible. This does not change receipt formats or transaction ownership.

The configured Tester used PowerShell 7.7.1 and Pester 6.2.0. The execution
suite passed 80 (8 link skips), the packaged project journal suite passed 28
(2 link skips), and the user-scope suite passed 12 with no skips or failures.
The link skips were due to Windows symbolic-link creation privileges; the
earlier Stage 3B native-link evidence remains recorded above. After naming and
test-encoding adjustments, all 12 user-scope tests passed again and the focused
project confirmation test passed (29 intentionally not run). No full
repository suite was run.
All five changed PowerShell files parsed successfully. PSScriptAnalyzer
1.25.0 reported no errors. Remaining warnings concern existing user-scope
helpers, the test fixture's `$profile` variable, and Unicode encoding in
the existing presentation script. An isolated mixed installation showed one
new project copy and one unchanged user merge: Installed 1, Unchanged 1,
Managed 2, Unmanaged 0.

The reporting review restored planned project-dependency file deletions to
the proposed tree as `Remove`, with a nonzero `Removed` count separate from
remaining managed files. Ownership-only releases remain verbose.
The focused dependency suite passed 18/18 with no skips on PowerShell 7.7.1
and Pester 6.2.0. It verified the non-mutating removal preview, completed
counts and preservation of shared files. Both edited PowerShell files parsed;
PSScriptAnalyzer 1.25.0 reported only existing informational positioning
findings in the dependency tests. No unrelated suites were rerun.

**Stage 4A (`9d84943`)** — The internal planner proposes managed-section
creation, insertion, update and removal. Project planning and legacy user
operations share the [managed-section processor](TransactionJournal.md#project-managed-section-plans).

On PowerShell 7.7.1 with Pester 6.2.0, the corrected managed-section,
user-scope and project-planning cases had 44 passes, no failures and one
Windows symbolic-link privilege skip. The stable-receipt and manifest v2
cases passed in the initial run and were not repeated. The focused review
correction covered case-insensitive tracked paths, shared copy/link source
mappings, and legacy user payload BOM and newline behavior. Independent
re-review accepted all three corrections. Static
verification found no parse or analyzer errors. Three warnings remained on
unchanged user-scope code and test setup. Git whitespace checks passed.
No full suite was run.

**Stage 4B** — A selected project v2 manifest can install and update project
copy, link and merge entries in the same journal. The executor verifies the
planned original and source separately, stages complete destination bytes,
and validates installed state before the decision. Stable v5 receipts record
installed identities, resolved merge metadata and provenance. Relevant v4
migration preserves the installation UUID and retires the legacy address
within that decision. A receipt-only change does not rewrite a managed file.

The independent review found gaps involving legacy holders after a worktree
move, shared claims from another configuration root, stale secondary
providers and paths that become tracked during a dependency release.
The corrections use project-root identity and installation UUID to refuse
cross-scope migration, require a common collection identity for stable
sharing, recheck every contributing source, and recheck tracked releases
before the commit decision.

The configured Tester used PowerShell 7.7.1 and Pester 6.2.0. The final
focused run had 40 passes and one skip. The three affected compatibility
suites passed all 61 cases after the corrections. The earlier six-suite
compatibility run had 185 passes and 11 skips, including those three suites;
the counts are not additive. Manifest v2 validation and execution guards had
20 passes. The packaged journal run had 36 passes and two skips among the
retained cases, covering exact rollback and committed recovery across file
publication, legacy receipt retirement, v5 staging and publication, and the
commit decision. The separate filesystem-envelope assertion was moved to
the public-command suite after console wrapping made its original assertion
unreliable; the replacement passed. All skips were due to Windows
symbolic-link creation privileges, so native mixed-link execution was not
verified on this host. No full repository suite was run.

Static verification found no parse or analyzer errors. The last scoped
analysis reported two existing `PSUseShouldProcessForStateChangingFunctions`
warnings in the unchanged user removal functions and 30 informational
findings. Diff whitespace checks passed. The independent Reviewer accepted
the corrected snapshot and its evidence.

**Stage 4C** — Project uninstall uses receipt markers and the shared planner
to remove owned bytes without consulting the manifest. Mixed v4/v5
selections use one project journal; v4-only selections retain legacy
behavior. Verified payload and receipt backups are cleared after the decision,
then restartable directory cleanup removes only recorded empty directories.
V5 has no fallback outside the durable envelope. Legacy user dependency
release is supported for v4-only selections, not mixed durable selections.
Synchronization of mixed catalogs remains deferred to Stage 7: it needs to
protect both shared v5 destinations and collection sources.

The delegated Tester used PowerShell 7.7.1 and Pester 6.2.0. The final packaged
journal run passed 51 tests with three skips, including the review corrections
for post-commit verification during directory cleanup and retrying a named
uninstall without touching other installations. The uninstall, v1 journal,
managed-section planning and stable receipt suites passed 28, 32, 40 and 31
tests respectively, with five further skips. All eight skips were due to
Windows symbolic-link privileges; no tests failed in the retained runs.
The static launcher checked the changed PowerShell files without errors or
warnings, and Git whitespace validation passed. No full repository suite ran.

**Previous priority: AgentAudit (resume after the immediate configuration blocker).** Its usage diagnostic and credit-estimation
baseline is committed. Incremental credit monitoring comes first, followed by
timestamp-based consumption reporting. Shared verification adoption is useful
but does not gate either task or replace the longer-term normalized audit
engine roadmap. This work is separate from the
[DeveloperEnvironment publication preparation checkpoint](#developer-environment-publication-preparation).

For the longer-term AgentAudit handoff, centralize reusable agent workflow
definitions and adapters in DeveloperEnvironment.Configurations and configure
AgentAudit through existing installation capabilities. Deterministic auditing and delegation-efficiency measurement remain separate follow-ups; neither blocks Stage 4D.

### Test-performance checkpoint (31 December 2026)

The test-performance branch starts from merged main `3b6d8af`. The
[Windows baseline](https://github.com/Fraggis/DeveloperEnvironment/actions/runs/52872413014)
tested the same tree and reported 751 passed, no skips or failures, in
47m29s of Pester time. GlobalSync (118 cases) and packaged project journal
(54 cases) accounted for about 14m29s and 11m55s respectively by CI log
timestamps. Even removing both files' entire runtimes would leave about
21 minutes; the under-ten-minute target needs broader work.

GlobalSync no longer initializes an unused repository for each scenario;
the cases that exercise Git still create real repositories. The aligned
report-formatting case now calls the renderer with a result fixture instead
of installing a package. Destination-local journal cases keep real child
process interruption and first recovery, byte/identity and cleanup checks;
the nine repeated post-cleanup no-journal probes call the recovery routine
in the test process. No production code or CI settings changed.

The local Windows named Tester ran the fixture-only GlobalSync snapshot:
118 discovered, 117 passed, and one skipped for missing symlink privilege
(872.409s). After the report relocation, the destination-local journal and
reporting files passed all 33 cases (117.397s). Do not add these counts: the
formatting case was run at both boundaries. Parsing and analyzer completed
for all three final test files, with no errors or warnings and 20 existing
informational diagnostics; the diff check passed. The local and CI
environments differ, and these elapsed times do not establish an overall
speedup. No full-suite rerun was done; the comparable under-ten-minute
acceptance run remains open.

The pinned ProjectVerification wrapper accepts explicit test files, not
individual Pester cases. A follow-up should expose Pester full-name or exact
file-and-line filters through that wrapper, with reported selected and
executed counts and a failing no-match result. Use line selection only
against the exact file revision. Do not enable Pester's in-process parallel
mode: suites alter Git and profile environment variables and share temporary
allocation behavior. A later bounded trial can shard explicit non-overlapping
file lists across separate PowerShell processes with independent temp roots,
separate module/fixture state, and per-shard result reconciliation. Start
with read-only unit suites; measure equivalent Windows runs before changing
CI policy, and keep real crash/restore and linked-worktree cases intact.

#### Packaged project-journal setup checkpoint

The packaged journal suite now reuses the staged installer in a private
PowerShell runspace for 30 ordinary successful fixture installs represented
by its current cases. Setup still creates real files and receipts through the
public installer; both fixture environment variables are restored after each
call. The tests still use fresh child processes for injected interruption,
first recovery, rollback, handled failures, prompts and link/worktree cases.
The production module, child scenario and CI configuration are unchanged.

The named Tester ran only the packaged journal file using PowerShell 7.7.1
on Windows, Pester 6.2.0 and the pinned ProjectVerification wrapper. It discovered
54 cases: 51 passed, none failed or were not run, and three were skipped
because the host lacked symbolic-link creation privilege. Native Pester
reported 552.91 seconds; the wrapper reported 555.999 seconds (556.027
seconds outer wall). Parse, analyzer and whitespace checks passed.
No matched baseline run fit the checkpoint, so the 30 avoided setup
launches are a source-level reduction, not a measured runtime speedup.

The separate destination-local journal comparison was not repeated for this
work: its previously measured 32/32 ordered pair was 138.790 to 128.606
seconds (7.34% lower in that pair). The packaged-journal setup change is a
different slice. The next GlobalSync fixture work is recorded below.

#### GlobalSync reporting fixture checkpoint

Two cases now exercise the real formatter directly: labels for same-named
projects and the verbose visibility of unchanged collection destinations.
The three colour cases still invoke the public command and check its
information, verbose, debug and success streams and PassThru behavior.
They substitute only the no-change planner result and verify all three
calls reach the planner with the requested direction and roots.

This removes seven Git project/install fixtures and twelve real plan
calls from the five cases. Retained public-command integration tests still
cover cross-project multi-file planning, receipt-only baseline updates,
discovery, non-mutation,
confirmation and rollback, including Git and filesystem behavior. No
production, CI, or shared configuration changes were needed.

Using the installed unified ProjectVerification 0.1.0, Pester 6.2.0 and
PowerShell 7.7.1 on Windows, the retained GlobalSync integration file
discovered 112 cases: 111 passed, no failures or not-run cases, and one
symlink privilege skip. The wrapper took 897.854 seconds (Pester 895.070).
The final reporting file passed all six cases in 4.060 seconds through the
wrapper (Pester 1.53). Final static checks found no errors or warnings and
16 existing informational findings in the integration file; whitespace
checks passed. The five relocated cases accounted for 25.83 seconds of case
time in the historical Windows CI log, on a different run and environment.

This is a structural fixture reduction and candidate timing, not a measured
same-host speedup: no matched baseline or full-suite run was performed.
The comparable under-ten-minute full-suite target remains open.

#### ConfigurationExecution discarded-plan checkpoint

The retained Windows CI baseline ranks GlobalSync (869.59 s), packaged
project journal (715.51 s) and ConfigurationExecution (299.63 s) first.
ConfigurationSync, Publication, Uninstall, destination-local journal and
Dependency bring these eight files to about 90% of the original 751-case,
47m29s suite. These CI times identify hotspots, not a local comparison.

In the focused ConfigurationExecution baseline, Git Trace2 attributed
180.281 s across 2,774 rev-parse calls, versus 7.313 s across 88 git init
calls. The planner makes repeated repository and Git metadata lookups.
The test now calls the same public installer directly at 52 call sites
that previously built an inline plan solely to extract call arguments.
The public install's own plan and replan, explicit planner assertions,
mocks, real rollback and transaction checks, and linked worktrees remain.

One matched Windows serial pair used the same file selection, one worker,
PowerShell 7.7.1, Pester 6.2.0, ProjectVerification 0.1.0, and Git Trace2.
Wrapper time fell from 517.928 s to 410.814 s (107.114 s, 20.68%); outer
wall was 517.942 s to 410.832 s. Each run discovered 88 cases: 80 passed,
eight symbolic-link cases skipped for missing host privilege, none failed
or not run, and wrapper/native exits were zero. Parse and PSScriptAnalyzer
1.25.0 reported no findings for the changed file; whitespace check passed.

Rev-parse calls dropped from 2,774 to 2,486 (180.281 to 125.514 cumulative
Git seconds), ls-files from 454 to 392, and check-ignore from 428 to 385.
Git init stayed at 88 calls. Git durations are summed, not wall time, and
per-call times also varied; the wall delta is the observed pair, not a
claim that all 107.114 s were planner time. No full-suite rerun or suite-wide
speedup claim. Next, measure shared operation costs in the remaining
GlobalSync and packaged journal hotspots before changing those fixtures.

#### Packaged journal profiling follow-up

The clean single-worker packaged journal run at a2a278d used the pinned
ProjectVerification 0.1.0, Pester 6.2.0, PowerShell 7.7.1 and Git Trace2.
It hit its 750 s timeout (751.018 s wrapper; exit 2). The retained console
contains 47 pass lines and three symlink privilege skip lines, but Pester
did not emit final counts or a native exit. The earlier completed run
(555.999 s wrapper; 51 passed, three skipped) used unchanged journal and
product inputs but did not collect the same trace, and the later run was
already substantially slower. It is not a matched baseline.

Ranked opportunities from the retained data (case wall time and cumulative
Git-internal time measure different things and are not additive):

1. GlobalSync reporting: 26 cases accounted for 146.776 s in the retained
   completed run. Separate presentation assertions from repeated install and
   discovery setup where the formatter alone can protect the contract. Keep
   actual prompt/decline and scoped mutation tests. The larger safety and
   transactions group (246.24 s in 17 cases) is not redundant.
2. Packaged journal: the partial trace records 2,389 completed rev-parse
   calls (140.436 cumulative Git seconds), including 830 in the worker's
   PowerShell ancestry (49.729 s) and 1,558 one PowerShell level deeper
   (90.660 s). Worker-side time includes assertions, not just fixture setup.
   Replanning an ordinary fresh fixture is a better candidate than cutting
   crash cases. Historical receipt-migration, fresh-process rollback and
   uninstall-interruption cases accounted for 108.33, 88.40 and 61.31 s
   respectively; those phase differences protect distinct guarantees.
3. ConfigurationExecution: the retained post-change trace has 2,486
   rev-parse calls (125.514 Git seconds); 1,042 calls for the absolute Git
   directory accounted for 52.843 s. Consider eliminating repeated lookups
   within one planning phase, not caching metadata across mutations or
   linked worktrees. Real Git init is a lower priority: the partial journal
   trace spent 5.063 Git seconds on 51 init calls.

The pinned verifier selects complete files, and another whole-file pair
did not fit the remaining window after the timeout. No fixture, test
coverage or product change was made; no new speedup is claimed. Next, bind
a supported bounded journal-fixture selection and measure fresh setup
before and after removing only fixture replanning, with separate affected
integration verification. Keep the under-ten-minute suite target open.

#### Exact-selection journal fixture checkpoint

The examined ProjectVerification candidate was `6fa554f`, whose runtime
matches independently checked `9f444125`. Its 16 package files matched
the exact source blobs; package SHA-256 was
`75aae8d0596f1208c2253f270946ff8017c6f6341067241f73c110be37b11903`.
It was built and imported by absolute manifest path in private scratch
with PowerShell 7.7.1 and Pester 6.2.0. The installed verifier and this
repository's standard verifier pin were not changed.

Git metadata lookup, not repository creation, was the dominant measured
Git cost in the previous partial journal trace. Fresh test setup now makes
one real plan and applies it with the staged module's durable writer,
rather than using the public install's plan/replan just to arrange state.
The helper checks the journal capability, requires a fresh selected
installation without user dependencies, and permits unrelated receipts.
The public installer and separate interruption/recovery children are
unchanged.

Both sides used the same permanent tags, exact single-case selection,
one worker, the same private package, and Git Trace2. Each invocation
discovered 54 cases, selected and passed exactly one and filtered 53;
no selected case failed, skipped or went unrun.

| Selected case | Baseline wrapper | Candidate wrapper | Reduction |
| --- | ---: | ---: | ---: |
| `journal.uninstall-preserves-v4-owner` | 30.350 s | 26.369 s | 3.981 s (13.12%) |
| `journal.committed-backup-cleanup` | 25.393 s | 24.730 s | 0.663 s (2.61%) |
| Sum of the two | 55.743 s | 51.099 s | 4.644 s (8.33%) |

Wrapper and native exits were zero. The first baseline's outer shell exit
was not retained; its wrapper result and native history were complete.
The other outer exits were zero. Git calls fell from 218 to 179, including
143 to 119 rev-parse calls. Summed Git time fell from 11.565 to 9.740 s;
this is not wall time or a full-suite speedup estimate.

The changed journal file was then verified once, separately from the timing
pair: 54 discovered, 51 passed, three skipped for symbolic-link privilege,
zero failed or not run, and all exits zero (583.230 s wrapper). It retained
real v4/v5 migration, uninstall, crash recovery, rollback and linked-worktree
coverage. No unchanged whole-file baseline or full-suite run was repeated.

Static parsing and analysis found no issues, and whitespace checks passed.
For GlobalSync, the current-file verbose reporting case historically took
7.30 s and uses two installs and three real preview plans. A separate
measured slice can test whether a renderer result fixture carries the
repeated stream assertions while retaining one real preview and its
non-mutation check. Actual confirmation, discovery and transaction paths
remain integration coverage. The project-wide ten-minute target is open.


#### Exact-selection GlobalSync reporting checkpoint

The reporting case now uses a planned-result fixture to check quiet output,
explicit `-Verbose`, and ambient verbose preference through the real public
command. It still checks stream routing, configured-worktree counts and
planned output, now also checking the planner arguments and that rendering
leaves the result unchanged. No test repository or installation is needed.
The separate real WhatIf control verifies provenance and unchanged source,
destination, receipt and Git state. Confirmation and transaction tests
were not changed.

The exact serial case `globalsync.preview-verbose-current-files` used the
same private ProjectVerification `6fa554f` package, Pester 6.2.0, PowerShell
7.7.1, case ID and Trace2 settings on both sides. One ordered pair measured
18.268 s before and 5.412 s after (12.856 s, **70.37%**); native case user
time was 14.122 s and 0.639 s. Git Trace2 recorded 87 commands before and
none after, including 66 to zero rev-parse calls. Both runs discovered
112 cases, selected and passed exactly one, filtered 111 and had all
exits zero. The two alternatives that retained integration setup were
slower (21.553 s and 22.458 s) and were discarded. This is measured savings
for one case, not an estimate of GlobalSync or full-suite savings.

The exact real preview/non-mutation control
`globalsync.preview-provenance-nonmutation` passed (all exits zero). The
unchanged adjacent reporting file passed six cases during the checkpoint.
Static checks found no errors or warnings and only the 16 unchanged
positional-parameter infos; whitespace checks passed. No full GlobalSync
file or full suite was rerun and no shared verifier was changed.


#### Planning Git-directory reuse checkpoint

Retained post-optimization Execution Trace2 evidence recorded 1,042
standalone `rev-parse --absolute-git-dir` subprocesses totaling 52.843
Git seconds. That is an upper bound on this candidate's opportunity, not
an attribution: some calls belong to execution and recovery. Each
successful plan resolved the same worktree's Git directory two or three
times for receipt discovery, receipt addressing and the plan's receipt
root. Planning now resolves it once and passes the normalized,
worktree-specific result to both receipt helpers. No value is reused
across plans or replanning, across worktrees, or in live transaction or
recovery checks. Git common-directory and shared exclude handling,
receipt path safety, and the mutation boundary are unchanged.

Matched Windows serial runs used the isolated ProjectVerification
`6fa554f` package, PowerShell 7.7.1, Pester 6.2.0 and Git Trace2 on both
sides. Each row is one ordered pair with one worker and exactly one
selected case passed on each side, all exits zero.

| Exact case | Before | After | Saved | Absolute Git-directory lookups |
| --- | ---: | ---: | ---: | ---: |
| `execution.receipt-reapply` | 14.520 s | 14.298 s | 0.222 s (1.53%) | 28 to 16 |
| `execution.linked-shared-exclude` | 22.905 s | 21.294 s | 1.611 s (7.03%) | 54 to 34 |
| `journal.uninstall-preserves-v4-owner` | 23.781 s | 23.095 s | 0.686 s (2.88%) | 19 to 15 |
| Total wrapper time | 61.206 s | 58.687 s | **2.519 s (4.12%)** | **101 to 65** |

All 36 fewer Git commands (316 to 280) were standalone absolute-directory
lookups; summed subprocess time for those lookups fell from 3.986 s to
2.606 s. Subprocess time does not decompose the wall-clock delta. These
three cases exercise shared production planning from Execution and Journal,
not a file-wide, suite-wide or production-wide speedup estimate.

Separate exact linked-worktree rollback and stale-plan rejection checks
passed. Serial receipt and managed-section planning verification discovered
79 cases: 76 passed, none failed, and three symlink cases skipped because the
host requires administrator privilege. Static verification checked all three
changed PowerShell files: no parse or analyzer errors, no warnings, and 58
informational findings (findings exit 1). The Git whitespace check passed.
No full suite ran or shared verification installation changed.


#### GlobalSync reporting fixture group checkpoint

The retained completed GlobalSync log recorded 10.23 s for new-file
labels, 9.78 s for grouping collection and distribution previews, and
3.49 s for baseline-only output (23.50 s combined case time). The three
cases previously created five Git repositories, installed six
configurations and ran four real global plans to make presentation
assertions. The matched baseline confirms that they started 261 Git
commands. The tests now pass compact planner-result fixtures to the
same public command: the real formatter, stream routing, WhatIf and
PassThru calls, grouped paths and hints, and verbose-only baseline
messages remain under test.

No cases were removed. The three cases consolidate repeated integration
setup into a shared reporting-result fixture; they no longer assert a
fresh filesystem snapshot around each rendering. Real tests still cover
multi-worktree planning, preview/provenance and non-mutation, already
current receipt-baseline advancement, local-change preservation, actual
receipt commit and rollback. One repository in the existing real discovery
control now lives under an independent second search root with the same
leaf name as another repository, preserving multi-root aggregation and
nested discovery without adding a repository, install or case. Real
new-file ownership, confirmation and crash recovery cases remain.

The matched Windows measurements used the isolated ProjectVerification
`6fa554f` package, PowerShell 7.7.1, Pester 6.2.0, one serial worker,
the same test file and case IDs, and fresh Trace2 destinations. Each row
is one ordered pair, one selected pass per run, both wrapper and native
exits zero; the other 111 cases were filtered, not failures.

| Exact case | Before | After | Saved | Git starts observed |
| --- | ---: | ---: | ---: | ---: |
| `globalsync.report-grouped-preview` | 26.350 s | 4.746 s | 21.604 s (81.99%) | 118 to none observed |
| `globalsync.report-baseline-only` | 13.528 s | 4.318 s | 9.210 s (68.08%) | 38 to none observed |
| `globalsync.report-new-files` | 25.018 s | 4.160 s | 20.858 s (83.37%) | 105 to none observed |
| **Total wrapper time** | **64.896 s** | **13.224 s** | **51.672 s (79.62%)** | **261 to none observed** |

Native selected-case time (user plus framework) fell from 52.580 s to
1.779 s. The candidate produced no Trace2 files despite successfully
setting the per-run trace destination; this is an observation, not a
claim that instrumentation proves the absence of every possible launch.
An initial candidate failed the grouped PassThru assertion because a
fixture returned a hashtable instead of the planner's object. The fixture
shape was corrected without changing the assertion. That failed run is
retained separately and is not included in the comparison. No suite-wide
savings are inferred.

Five real exact controls passed: preview provenance/non-mutation,
preview-to-receipt commit, already-current receipt-baseline advancement,
local-change preservation, and rollback of distribution. The adjacent
reporting file passed all six cases. These checks do not call the fixture
helper, so they were not repeated after its name-only correction for an
analyzer warning. The separate real disjoint-root discovery control also
passed after independent review; this did not change the three measured
cases. Final parsing and analysis completed with no errors or
warnings and the same 16 informational findings as the tag-only baseline
(findings exit 1). The Git whitespace check passed. No full GlobalSync or
full suite run, production code change, or shared verifier change.


#### GlobalSync blocked-report fixture checkpoint

The retained complete GlobalSync run ranks the remaining opportunities
as follows. Historical case totals bound what could be saved; they do
not measure avoidable time by themselves.

| Priority | Related coverage | Historical case time | Engineering cost and avoidable work |
| --- | --- | ---: | --- |
| 1 | Blocked report and preview error routing (2) | 28.89 s | Low: replace eight repeated fixture installs and the repeated conflict plans; preserve the real conflict/provenance and state assertions in their dedicated test. |
| 2 | Mixed current-preview and local-change reporting (3) | 24.39 s | Medium: split formatting from independent planner outcomes before replacing fixtures. |
| 3 | Project/global confirmation matrix (10) | 51.21 s | Medium to high: real host prompts and write/decline effects are coverage, not demonstrated waste. Profile startup and setup separately. |
| 4 | Transaction fault, error payload and recovery-path cases (6) | 86.38 s | High: phase-specific fault injection and real restoration are required; only common setup is a candidate. |

The packaged Journal and ConfigurationExecution remain large files in
historical suite timings (715.51 s and 299.63 s respectively), but those
file totals do not establish another avoidable fixture group. Their
optimized planning paths and distinct recovery and rollback checks are
not reworked on that evidence alone.

No test was removed. The two blocked cases share a planner-result fixture
and still invoke the public command to verify one report, blocked status,
provenance and no completed-work message, and the terminating error and
attached result under WhatIf with and without PassThru. The real planner,
non-mutation and transaction checks stay in the integration context.

The matched Windows run used isolated ProjectVerification `6fa554f`,
PowerShell 7.7.1, Pester 6.2.0, one serial worker, identical case IDs and
a fresh Git Trace2 destination per run. Both sides of each pair passed
one selected case with no failures or skips and zero wrapper/native
exits. The other 111 cases were filtered, not failures.

| Exact case | Before | After | Saved | Git starts observed |
| --- | ---: | ---: | ---: | ---: |
| `globalsync.blocked-report-once` | 27.593 s | 4.052 s | 23.541 s (85.32%) | 138 to none observed |
| `globalsync.blocked-preview-error` | 27.818 s | 4.185 s | 23.633 s (84.96%) | 148 to none observed |
| **Total wrapper time** | **55.411 s** | **8.237 s** | **47.174 s (85.13%)** | **286 to none observed** |

Native selected-case time (user plus framework) fell from 47.952 s to
0.962 s. No candidate Trace2 files appeared with tracing configured; this is an
observation, not proof of the absence of every possible launch. The
comparison is limited to these two selected cases, not the full suite.

Real controls for blocked provenance and non-mutation, completed reporting,
and rollback passed, as did six adjacent reporting tests. The blocked
provenance receipt retained wrapper and native exits (both zero), but not
the outer process exit; it was not rerun. Static verification completed
with no errors or warnings and the same 16 informational findings as
baseline (findings exit 1). The Git whitespace check passed. No full-suite,
production code or shared verifier change.


#### GlobalSync mixed preview and local-change reporting checkpoint

The retained complete run attributed 11.00 s to configured-worktree
counts, 3.45 s to unchanged collection reporting, and 9.94 s to mixed
local-change/conflict reporting (24.39 s total). These three cases
repeated Git initialization, public installation and discovery to build
report inputs. The matched baseline below measures the cost before
changing those inputs.

No cases were removed. The count and unchanged-collection cases use
compact planner results but still exercise the public command,
WhatIf, PassThru, and information/verbose separation. Genuine
configured/unconfigured discovery and installation counts stay in the
real discovery tests. The real source-only update test now explicitly
asserts that collection reports AlreadyCurrent even though the
destinations do not match the modified source.

The mixed local-change/conflict case still uses a real installation,
planner, blocked command and filesystem/receipt non-mutation checks.
One installed package now supplies the same three distinct outcomes
(LocallyModified, Conflict, AlreadyCurrent) without needing a second
repository or two additional installs. Confirmation and transaction
and rollback cases remain unchanged.

The matched Windows runs used isolated ProjectVerification `6fa554f`,
PowerShell 7.7.1, Pester 6.2.0, one serial worker, the same exact case IDs
and separate Git Trace2 destinations. Each run selected and passed one
case with zero wrapper and native exits; the other 111 cases were
filtered. Two initial fixture attempts exposed missing strict renderer
properties; their failures are retained and excluded from the passing
comparison.

| Exact case | Before | After | Saved | Git starts observed |
| --- | ---: | ---: | ---: | ---: |
| `globalsync.current-preview-counts` | 26.951 s | 4.819 s | 22.132 s (82.12%) | 114 to none observed |
| `globalsync.current-collection-report` | 12.380 s | 4.311 s | 8.069 s (65.18%) | 32 to none observed |
| `globalsync.mixed-local-conflict-report` | 24.874 s | 14.955 s | 9.919 s (39.88%) | 102 to 48 |
| **Total wrapper time** | **64.205 s** | **24.085 s** | **40.120 s (62.49%)** | **248 to 48 observed** |

Native selected-case time (user plus framework) fell from 52.038 s to
12.654 s. The two presentation runs produced no candidate Trace2 files despite
configured trace destinations. That is not proof of the absence of
every possible launch. The mixed case still reads real Git, package and
receipt state. No suite-wide speedup is inferred.

All four focused real controls passed: source-only outcome, configured
and unconfigured discovery, disjoint-root discovery and completed
local-change preservation. Six adjacent reporting tests passed. Static
checking completed with no errors or warnings and 16 baseline-identical
informational findings (findings exit 1); Git whitespace checking passed.
No production or shared verifier change, and no whole-suite run.


#### GlobalSync shared fresh-install fixture checkpoint

The four ordinary ToSource, ToDestinations, All, and baseline-transition
contexts account for 21 cases and 58 fresh Example installs in shared
setup, counting the three direction rows separately. That is a source
count, not a count of the file's textual install-helper references or
a suite-wide timing estimate. Earlier Execution traces ranked repeated
Git metadata resolution above Git initialization, and the Journal
already avoids arranging a fresh fixture through the public plan/replan
sequence. Those measurements motivated this targeted comparison, not
an assumption about its savings.

Only these four controlled setup hooks opt in. Each still starts a fresh
repository and creates the installation with the real planner and durable
writer, including the normal installation ID and receipt. The shortcut
is for standalone v4 Example fixtures with no existing selected receipt,
user dependencies, publication or shared claims; unsupported journal
locations and non-Windows environments keep the public setup path.
Package/dependency, linked-worktree, confirmation and recovery setup
outside these hooks keep using the public installer. No tests were removed
and the sync operations under test are unchanged.

The matched Windows measurements used isolated ProjectVerification
`6fa554f`, PowerShell 7.7.1, Pester 6.2.0, one serial worker, the same
exact case IDs, fresh Git Trace2 files and identical temporary phase
probes on each side. Each exact launch selected and passed one case;
wrapper and native exits were zero. Other cases were filtered.

| Exact case | Before | After | Saved | Git starts |
| --- | ---: | ---: | ---: | ---: |
| `globalsync.source-only-real-outcome` | 27.026 s | 24.322 s | 2.704 s (10.01%) | 114 to 90 |
| `globalsync.baseline-current-integration` | 19.220 s | 16.636 s | 2.584 s (13.44%) | 65 to 49 |
| `globalsync.distribution-rollback` | 26.066 s | 24.037 s | 2.029 s (7.78%) | 114 to 90 |
| **Total wrapper time** | **72.312 s** | **64.995 s** | **7.317 s (10.12%)** | **293 to 229** |

Eight install phases accounted for 49.170 s before and 42.627 s after,
saving 6.543 s (13.31%). There were eight fresh-path rows and no candidate
public fallback. Four snapshot phases accounted for 3.760 s before
and 3.625 s after. This ranks repeated installation ahead of snapshot
work in the measured sample. Trace2 recorded 48 fewer rev-parse starts,
eight fewer ls-files and eight fewer check-ignore starts; Git init,
status and worktree command counts were unchanged. Native selected-case
time (user plus framework) fell from 59.677 s to 53.063 s. Neither the
phase times nor the wrapper delta are a suite-wide estimate.

The temporary timing probes were removed before final verification. The
four final exact serial controls passed: real provider dependency, local
change preservation, distribution rollback, and baseline transitions.
Static checking completed with no errors or warnings and 16
baseline-identical informational findings (findings exit 1), and the Git
whitespace check passed. The full suite was not run.


#### Comparable serial full-suite checkpoint — 2027-01-01

The reviewed optimization feature tree at `5f1fb8469459cfea03a221566b6f78efdfd07fc1`
passed [CI run 53166867897](https://github.com/Fraggis/DeveloperEnvironment/actions/runs/53166867897):
751 passed, zero failed, skipped, inconclusive or not run, across 20 files
(previously 19; presentation coverage was relocated, not removed). Pester
reported **1742.44 s (29m 02s)** and the workflow took 31m 47s. One manual
Windows CI dispatch, one serial Pester process, no retries. The workflow
and Test-Release.ps1 blobs are identical to the original baseline;
all three runs report Windows Server 2025, windows-2025-vs2026 image
20261213.340.1 and runner version 2.338.2, with PowerShell 7.7.1 and
Pester 6.2.0 pinned by the workflow. Different hosted runner instances
and load are not controlled.

| Full-suite run | Pester time | Cases passed | Observed reduction vs that baseline |
| --- | ---: | ---: | ---: |
| [PR #7 baseline](https://github.com/Fraggis/DeveloperEnvironment/actions/runs/52872413014) | 2848.97 s | 751 | 38.84% (1106.53 s) |
| [Same-tree mainline repeat](https://github.com/Fraggis/DeveloperEnvironment/actions/runs/52879508359) | 2439.10 s | 751 | 28.56% (696.66 s) |
| [Optimized feature](https://github.com/Fraggis/DeveloperEnvironment/actions/runs/53166867897) | 1742.44 s | 751 | — |

The reductions are observed workflow comparisons, not isolated causal
attribution to code or individual fixtures. The two unchanged-tree baseline
runs differed by 409.87 s. The 15 test files with identical file contents
between main and the optimized feature sum to 832.42, 728.50 and 569.67 s
respectively (intervals between file-start timestamps); they can also
exercise changed product code, so they are not a pure machine-speed control.
Use matched focused phase measurements for causal fixture comparisons.

Remaining hotspots from consecutive file-start log timestamps
(reporting-file intervals listed separately below; file intervals include
framework overhead and differ from summed per-case/native durations):

| File | Original (s) | Mainline repeat (s) | Optimized (s) |
| --- | ---: | ---: | ---: |
| ConfigurationGlobalSync.Tests.ps1 | 869.59 | 697.58 | 480.19 |
| ProjectTransactionJournal.Tests.ps1 | 715.51 | 646.24 | 425.97 |
| ConfigurationExecution.Tests.ps1 | 299.63 | 248.81 | 172.62 |
| ConfigurationSync.Tests.ps1 | 162.51 | 138.54 | 110.34 |
| ConfigurationPublication.Tests.ps1 | 144.46 | 130.52 | 100.83 |
| ConfigurationUninstall.Tests.ps1 | 139.51 | 116.79 | 95.72 |
| ConfigurationTransactionJournal.Tests.ps1 | 131.72 | 117.84 | 93.74 |
| ConfigurationDependency.Tests.ps1 | 103.36 | 86.60 | 64.21 |
| ConfigurationGlobalSyncReporting.Tests.ps1 | — | — | 0.17 |

GlobalSync and the packaged project journal still consume 906.16 s,
approximately 52% of the optimized suite. Continue with the largest
measurable repeated setup/operation costs in these groups; preserve actual
transaction, recovery, confirmation and non-mutation guarantees. Establish
the distinct eligible case population and avoidable cost, rather than
assuming all remaining execution time is waste. The under-10-minute
serial target remains open (another 1142.44 s would need to be removed
from this observation). Use this verified fresh baseline to guide selected
iterations; do not repeat full suite until a meaningful next milestone.

#### P0 GlobalSync safety setup checkpoint

The latest full-suite reference remains CI 53166867897 at the tested
`5f1fb84` tree: 751 passed in 1742.44 s (29m02s). GlobalSync and packaged
Journal consecutive file-start intervals were 480.19 s and 425.97 s
(52.0% together). This checkpoint did not run another full suite.

The retained CI log placed 16 GlobalSync safety and transaction cases at
139.18 s of case time, with two fresh Example and two LLVM setup installs
per case. The three packaged Journal linked exclude/receipt-only cases
with potentially separable setup totaled 42.27 s (12.47, 12.44 and
17.36 s). Those are gross costs, not estimates of avoidable time. The
15.43 s sibling-recovery case actually exercises fresh recovery, and
its child processes are not redundant arrangement. The four GlobalSync
fault cases also cover distinct failure points; their assertions and
fault injection remain real. The GlobalSync setup hook is the smaller
change with broader reach and already has a verified one-plan fixture.
Journal child startup/setup remains a candidate for targeted attribution,
not for removing crash or recovery calls.

Only the Safety and transactions setup's freshly initialized Example
install now opts into the existing single-plan durable fixture (32 installs
by source count). LLVM still goes through the public installer; all
transaction, preview, report and receipt assertions stay unchanged.
Git setup, real v4 receipts, test isolation and public fallback remain.

Matched Windows runs used the isolated ProjectVerification `6fa554f`
package, PowerShell 7.7.1, Pester 6.2.0, one serial worker, the same
exact selectors and fresh Trace2 paths and identical phase probes per
run. Each selected and passed one case with wrapper and native exits
zero. Other cases were filtered. The first candidate enclosing shell
status was not retained; the second enclosing command exited 1 in a
post-run guard after reporting passing wrapper/native results. Both
machine results were retained and neither case was repeated.

| Exact case | Before | After | Saved | Git starts |
| --- | ---: | ---: | ---: | ---: |
| `globalsync.preview-provenance-nonmutation` | 32.478 s | 27.964 s | 4.514 s (13.90%) | 154 to 138 |
| `globalsync.completed-real-report` | 27.734 s | 26.694 s | 1.040 s (3.75%) | 126 to 110 |
| **Total wrapper time** | **60.212 s** | **54.658 s** | **5.554 s (9.22%)** | **280 to 248** |

Four timed Example phases fell from 23.522 s to 20.472 s (3.050 s,
12.97%); all took the fresh path with no fallbacks. Four public LLVM
phases were nearly flat, 23.844 s to 23.768 s. Setup consumed 47.365 s
of the 60.212 s baseline (78.7%). Neither summed wrapper nor phase
times estimate full-suite savings.

Temporary probes were removed before final verification. The exact
rollback-result, backup-path and v5 receipt-boundary controls passed in
wrapper and native results. A separate rollback-result capture command
failed after the passing test while reading JSON text; the test was not
rerun. Static checking completed with no errors or warnings and 16
informational findings matching prior exact-code evidence; whitespace
checking passed. No product code or test bodies changed.


#### Packaged Journal shared setup checkpoint

The retained CI 53166867897 baseline remains 751 passes in 1742.44 s.
The packaged journal file's 425.97 s consecutive file-start interval
makes it the second largest remaining bottleneck. Prior partial Git
Trace2 showed 2389 rev-parse calls (140.436 cumulative Git seconds),
including 1558 one PowerShell level deeper (90.660 s). Those data
combine setup with work under test, not a removable cost.

The six managed-section damage cases accounted for 25.28 s in the
retained CI case log. They already use the staged one-plan setup and
their child exits test meaningful rejection and ownership retention.
The linked exclude and receipt-only group accounted for 42.27 s
across three cases and includes four separate successful setup-child
installs. Its interruption, preview and recovery children prove real
fresh-process behavior and are not redundant. The initial comparison
therefore separated fixture installation from rejection and recovery,
rather than treating case totals as potential savings.

One tracked-damage sample passed: 17.800 s wrapper, 8.585 s for
the already optimized setup, 2.450 s for the real rejection child,
and 44 Git starts. This did not justify replacing the negative
public child or changing the six-case set. The two linked samples
spent 26.489 s in three successful initial installs out of 70.100 s
combined wrapper time. The retained CI source inventory is four
such installs across the full three-case linked group.

The linked setup now calls the same public packaged installer in the
existing staged fixture runspace, with the original force and no-prompt
parameters. It verifies successful invocation and fails on error
records instead of inventing a process exit code. Per-case Git roots,
profile state and receipt checks remain real, environment and streams
are cleaned up, and no new case state is retained. The fault injection,
pending-recovery preview, recovery, confirmation and error processes
stay fresh and unchanged. Managed rejection remains unchanged.

Matched Windows runs used the isolated ProjectVerification `6fa554f`,
PowerShell 7.7.1, Pester 6.2.0, one serial worker, the same exact
selectors and identical temporary phase probes and Trace2 settings.
Both sides passed one selected case per run with zero wrapper/native
exits. The receipt-only baseline outer shell status was not retained;
its unified and native results were retained and it was not rerun.

| Exact case | Baseline wrapper | Candidate wrapper | Baseline setup | Candidate setup |
| --- | ---: | ---: | ---: | ---: |
| `journal.linked-claims-duringreceiptreplacement` | 29.530 s | 30.055 s | 9.039 s | 8.536 s |
| `journal.linked-receipt-only` | 40.570 s | 35.633 s | 17.450 s | 13.633 s |
| **Total** | **70.100 s** | **65.688 s** | **26.489 s** | **22.170 s** |

The wrapper sample saved 4.412 s (6.29%) and the three setup phases
saved 4.319 s (16.30%). The first case was 0.525 s slower overall
despite shorter setup. Native selected-case time fell from 60.395 s
to 56.203 s. Git starts were identical (89 and 135 per case), so this
does not claim fewer Git commands or plans. No suite-wide inference.

All timing instrumentation was removed. Focused final controls for
AfterReceiptReplace and sibling recovery passed as real child-process
scenarios, including receipt identity and exclude protection. Static
checking passed without findings and Git whitespace checking passed.
No production code, test cases or real failure assertions were removed
and no whole-suite run was made.

For the next Journal pass, separate fresh install arrangement from the
uninstall and migration operations in the remaining high-cost cases
before changing setup. The managed rejection children and fresh
rollback/recovery paths are not identified as avoidable. None of their
raw case totals constitutes a savings estimate.


#### Next planning checkpoint — architectural and test-value assessment

The owner approved pausing incremental optimization for one bounded,
read-only architectural assessment. The latest full-suite observation is
[CI 53166867897](https://github.com/Fraggis/DeveloperEnvironment/actions/runs/53166867897)
at tested feature revision `5f1fb846`: 751 passed, 1742.44 s (29m02s).
The under-10-minute serial target remains open. GlobalSync (480.19 s)
and packaged project journal (425.97 s) account for about 52% of that
observation, but the analysis must also identify shared costs across
other suites. Recent incremental paired Journal work saved 4.412 s
over two selected cases; reconcile the change in strategy with the
latest source at `c7ab015` and the retained evidence.

**Scope and envelope:** one fresh Coordinator checkpoint, 30 min
planned and 45 min hard ceiling from actual start, including handoff
and documentation. Prefer one delegated Architect at high reasoning
(GPT-6.2 Sol High where supported), while the Coordinator uses ordinary
effort and deterministic/low-cost retrieval. Verify actual role,
model, effort and clean-context delegation; if the named Architect
mapping is not available, use an explicitly disclosed primary
Coordinator/Architect on Sol High rather than mislabeling a role or
subagent. No Astra escalation, repeated premium calls or further
budget without separate authorization. Actual role/model evidence
and unknown cost attribution must be recorded. No product/test
implementation, new infrastructure, native tests, CI runs, shared
configuration changes or main promotion in this checkpoint.

**Required assessment:**

- Reuse existing CI case/file durations, local Trace2 and per-phase
  records, verification receipts, source and historical outcomes.
  Distinguish gross case time from demonstrable avoidable setup or
  production cost, and matched observations from bounded estimates.
  Identify missing attribution without inventing results.
- Inventory coherent test groups across the 751-case baseline; start
  with the expensive groups and common call paths. Map groups to
  requirements, distinct failure modes, assertions and existing
  overlapping controls. Classify retain as-is, simplify fixture,
  move to a cheaper unit boundary, consolidate, or candidate
  retirement (proposal only). Explicitly identify unassessed cases,
  confidence and missing historical defect-detection evidence. A
  never-failing test is not automatically low value; separate actual
  product defects from test reliability and runner failures.
- Challenge architectural bottlenecks in production and fixtures:
  repeated Git/planning/receipt/discovery work, process/module startup,
  snapshots and file operations. Preserve actual transaction,
  crash/recovery, rollback, root/worktree, confirmation and error
  semantics; check isolation and concurrency constraints.
- Rank proposals by attributable current cost, affected case count,
  likely aggregate serial saving (range/unknown and assumptions),
  coverage/risk, implementation and verification cost, dependencies
  and next smallest evidence-producing action. Compare feasible
  structural alternatives, not only individual fixture edits.
  Explain whether serial under-10m is credible with known evidence
  and identify gaps; keep concurrency a separate iteration lever.
- Recommend test group/selection policy for routine, affected and
  full acceptance runs without weakening current acceptance gates.
  Identify continuous concurrency-safety work and preserve project
  ownership of telemetry. No removals or rollout authorized.

**Required durable handover:** Coordinator records a ranked roadmap
in this tracking document or a directly linked project-owned
assessment under the existing documentation structure. Include
exact assessed revision, input evidence/links, method, test group
inventory (counts, case IDs or source ranges, requirement/invariant,
action, coverage gaps), cost attribution and observations/estimates,
proposed acceptance controls, explicit unassessed scope and limitations,
and a concrete first implementation slice. Keep raw/private traces
local; public docs contain shareable evidence only. Distinguish
architectural proposals from authorized changes. The Architect reads
and proposes; Coordinator owns tracking, publication and AgentAudit
handover. No extra full-suite run solely to produce evidence, no
implementation until PM consumes the assessment and consequential
design receives required independent review.

**Assessment completed (2027-01-01).** See
[architectural assessment and ranked optimization roadmap](TestOptimizationAssessment.md),
published at `52ffcd32` and based on exact source `4263d2a`.
The original local checkpoint stopped at managed preflight/model mapping;
a single clean-context Sol High Architect in ChatGPT recovered the
read-only assessment. Local AgentAudit acceptance, independent review
and attributable credits remain unverified; this is planning evidence,
not an implementation or audit pass.

- All 751 cases inventoried; 472 mapped to detailed requirement/control
  groups and 279 coarsely mapped. No retirement is justified by current
  evidence; defect-detection history and individual assertion overlap
  remain unassessed. Preserve real transaction, recovery and identity.
- Latest full run 1742.44 s vs PR baseline 2848.97 s (38.84% observed
  reduction; hosted variance, not causal). Two same-tree baselines
  differ by 409.87 s. Even removing both largest suites hypothetically
  leaves 836.28 s. Serial under-10m remains unproven.
- Ranked next: ordinary shared setup (44 ConfigurationSync / 32
  Uninstall initial public installs), same-read-phase Git metadata
  batching, catalog/manifest/path attribution, remaining legitimate
  Journal setup, and pure output boundaries only on evidence.
- PM priority: first matched serial ConfigurationSync setup/operation/
  cleanup attribution for one ordinary transfer and one conflict or
  injected rollback; use existing guarded durable fixture only if
  supported and independently reviewed. Affected 69-case file and
  distinct public installation control required. Scenario saving 11–33 s
  for 44 eligible setups is not a measurement. Re-rank on evidence;
  no blanket fixture rewrite, removal, or full rerun for discovery.
- Existing verification/resource gates, project-owned outcome telemetry,
  serial benchmarking, and separate concurrency reliability policy
  remain in force. Implementation is a separate checkpoint.

#### Priority 0 — compatibility retirement assessment before further optimization

Owner decision 2027-01-01: pause incremental fixture and production-path
optimization until legacy retirement is evaluated. See the [compatibility
retirement assessment](TestOptimizationAssessment.md#priority-0--legacy-compatibility-retirement-assessment-2027-01-01)
at `908d492`. Existing CI case evidence identifies 39 nonoverlapping
compatibility-related cases totaling 168.330 s gross (17 packaged Journal
cases alone total 150.750 s). Explicit non-durable install/uninstall
branches expose 522 physical source lines, with another 68 conditional
receipt-write lines. These are candidate gross exposures, not measured
savings, actual deletions or net LOC. No retirement is authorized yet.

V4 is currently required for project/global sync, user v1 remains the
active user execution format, and v5 durable uninstall cannot release
user dependencies. V2 parsing does not imply execution parity. Do not
drop active formats, fallback layouts or pending recovery support.
First reconcile actual project/user/worktree adoption, holder/pending
state, package versions, fallback consumers and supported contracts
using read-only existing discovery; then quantify exact affected cases,
distinct required controls, callers, replacement effort, net LOC and
expected comparable serial savings. Recommend smallest safe retirement
or explicitly defer if replacement cost outweighs savings. Preserve
independent design review, reserved support/deployment decisions and
all current acceptance gates. No additional full-suite run for discovery.
The previously selected 44-case Sync fixture slice is deferred pending
this assessment; existing baseline and later roadmap remain valid.

**2027-01-02 PM decision — defer broad retirement as a near-term performance milestone.** See the [decision checkpoint](TestOptimizationAssessment.md#decision-checkpoint--2027-01-02-defer-broad-legacy-retirement-as-a-performance-milestone)
at `f07ced7`. Active v1/v4 and user v1 execution contracts, required v5
sync parity and durable dependency release make this a product migration,
not a simple test deletion. Historical usage evidence exists; complete
current local receipt inventory, pending/fallback state and actual
migration cost remain unobserved, and no safe removal is justified.
The identified gross 168.330 s / 590 physical lines are not net savings;
even the hypothetical all-case removal leaves 26m14s. Broad retirement
is deferred, not approved for implementation. Keep the remaining
inventory gap as a prerequisite to any later retirement proposal.
Resume the ranked independent 44-case Sync fixture assessment under
the existing bounded process; no full suite for discovery, no migration,
new infrastructure or scope expansion. The local Coordinator has not
published a terminal handoff; PM planning disposition is not an audit
or local inventory completion claim.

**Owner direction — ordinary operations must migrate superseded formats.**
The owner rejected indefinite parallel-format execution. See [automatic
format migration design requirement](TestOptimizationAssessment.md#owner-direction--automatic-format-migration-not-indefinite-parallel-execution-2027-01-02).
Fresh install writes current state; ordinary install/sync upgrades a
supported older receipt atomically through existing transaction/recovery
semantics, without manual reinstall or special migration command.
Read-only/WhatIf stays nonmutating; repeated current-state operation
is a no-op. Retain safe legacy readers only as needed for migration and
pending recovery; retire old writers/execution after verified adoption.
Supersedes near-term deferral as a planning priority, not an immediate
implementation or rollout authorization. Establish smallest complete
stable identity and format-conversion design, current-version parity for
sync/global, user/holder and dependency operations, supported layouts,
actual scope and bounded cost before implementing. Continue existing
serial telemetry and meaningful coverage gates; avoid optimizing
compatibility paths intended for removal. No tests or state changed.

#### Next priority — telemetry-led optimization and test value

Use the existing Windows baseline, not a new full-suite run solely for
discovery. Its 751 case durations identify eight files accounting for
approximately 90% of the total. Profile common repeated Git initialization,
PowerShell startup/import, discovery, planning, installation/receipt,
filesystem setup, assertion and cleanup costs on representative selected
cases before changes. Rank by measured cumulative impact; use the cheapest
suitable comparable baseline and after-run for every bounded optimization.
Measure test/fixture/runtime optimizations serially (one test worker) on
equivalent workload, revision/toolchain/environment and selection, with
comparable machine load; do not run competing measurements concurrently.
Record actual execution mode and use repeated focused samples if variance
materially obscures the result. Optimize aggregate work and meaningful
coverage first; evaluate parallel worker scaling as a separate final
iteration-time lever, not as evidence of reduced per-test cost. Normal
eligible verification may use approved concurrency, but its timings are
not a serial optimization baseline. Retain existing meaningful crash-recovery, rollback and transaction invariants.
Review the distinct requirement or credible regression each test protects:
simplify fixtures, move pure presentation/logic to unit tests, consolidate
overlapping coverage and remove only genuinely redundant cases with evidence.
Do not infer low value from infrequent historical failures. Separate test
effectiveness (confirmed product defects detected, including genuine product
concurrency defects), reliability (test-side interference, flaky tests,
fixture faults), and execution cost including retries/diagnostics. Retain all
outcomes; confirmed test-side concurrency failures count against reliability,
not effectiveness. Attribute runner/infrastructure faults separately and
unknowns as unclassified; do not infer cause from serial success alone.
Use ProjectVerification's shared analysis and project-owned history; report
actual executed counts, classification coverage, distinct versus repeated
defect detections where known, and prioritize reliability remediation by
observed impact and risk. Never remove a critical test merely for low observed
defect detections or an unresolved reliability issue.

DeveloperEnvironment owns its test history and project-specific grouping,
selection, criticality, prerequisites and retention policies. Reuse
ProjectVerification's versioned native per-case telemetry and selection
capability (planned separately); retain project-specific historic timings,
actual outcomes and environment/revision evidence in persistent
project-owned ignored storage, shared safely across its branches/worktrees,
not in the verifier repository. CI should emit the same artifact contract;
no new central service, checked-in raw logs or separate collection layer.
AgentAudit references the verification runs for cost attribution only.
Use historical failures, measured execution cost, affected code, criticality
and last-run coverage to inform selection, never as the sole deletion or
exclusion rule. Separate unit, integration and integrity/acceptance groups
through existing selection mechanisms. P0: design new and modified tests
for independent, repeatable, order-independent, concurrency-safe execution;
profile shared mutable state and isolate fixtures, repositories, temp roots,
module/process environment and cleanup. Document legitimate exclusive
resources and serial groups; address legacy constraints in measured impact
order, not by blanket rewriting. Preserve genuine integration and recovery
invariants. P1: trial non-overlapping isolated PowerShell worker processes
via ProjectVerification, initially on safe unit groups; retain the prohibition
on unsafe in-process Pester parallelism. Benchmark against a representative
serial baseline, then 2, 4 and 8 workers where capacity and budget justify it;
record wall time, CPU/memory where measurable, counts/outcomes, isolation,
cleanup/failure behavior and attributable cost. Prioritize local iteration;
measure CI and other executors separately before changing defaults. Keep
existing acceptance gates until reviewed and authorized. Concurrent execution
is the intended default for eligible groups after representative safety and
performance checks; preserve explicit serial restrictions. For probable
concurrency interference retain the failed run, perform a bounded focused
serial diagnostic, and fix isolation or justify a narrow serial exception.
A serial pass cannot erase failure or discharge a required failed check.

Maintain an incremental concurrency-safety backlog here (or link existing
project test configuration), not a new tracking system. Inventory existing
file/groups and their mutable resources; classify eligible, unassessed,
process-isolated or necessarily exclusive/serial, with rationale. Prioritize
high-runtime/high-frequency groups using existing timings and observed
interference. Start with safe unit groups; turn repeated shared-state patterns
into reusable isolated fixtures, then migrate integration groups while
retaining actual transaction/recovery semantics. For each slice, compare
serial and concurrent outcomes and timings; exercise relevant collision,
failure and cleanup behavior, and widen eligibility only with evidence.
Keep unresolved constraints visible with owner/next action; every touched
fixture/test should remove avoidable dependencies where proportionate.
Track eligible/exclusive/unassessed counts and measured iteration time at
meaningful checkpoints; the goal is all practicable tests independent,
with only evidenced necessary serial exceptions. No mandatory all-at-once
retrofit, repeated full suite or artificial deadline. Record explicit workload/revision/environment and comparable
before/after time, counts, retained coverage and limitations for every
effort. No new optimization dispatch, implementation or test run is implied
by this planning update.

### Publish shared configurations to repositories

**Stage 4D — milestone approved and committed locally.** The milestone
commit is on `feature/user-scoped-configurations`, based on `27fc988`.
Per-file manifest eligibility and explicit worktree authorization
extend the existing install plan, receipt and durable project transaction.
Sync refreshes published files from the authoritative collection; uninstall
leaves them in the worktree. Global sync blocks on published installations.
See [the publication workflow](InstallationAndReceipts.md#publish-selected-files-as-repository-content).
No live installation, canonical collection or remote was changed.

**Confirmation diagnosis.** On the same temporary module path and with the
same PowerShell/Pester versions, redirected host, and unchanged assertions,
the baseline passed all 12 confirmation cases. The pre-stabilization code
failed project-sync approval and uninstall approval/decline inside
PowerShell ConsoleHost's `PromptForChoice`; launching through a script file
did not fix it. Disabling only the four new publication-enumeration pipelines
made the three failing rows pass. Direct iteration and in-memory array
filtering preserve their results without those pipelines. The final replay
passed all 12 original cases; no confirmation calls or expectations changed.
The exact individual pipeline and ConsoleHost input mechanism were not
isolated. Pester generated fresh fixture directories for each replay.

**Recovery correction.** A new refresh journal records validated attribution
to the selected configuration, collection and worktree. Sync cannot recover
another installation or a journal without that attribution. When a committed
refresh needs cleanup, sync reports recovery and stops without replanning the
now-unstaged update. Before-commit rollback still permits a fresh refresh
under normal checks; older journals retain their existing recovery paths.

**Full-suite milestone verification (before review corrections).** All 18 suites ran sequentially
through the deterministic launcher on PowerShell 7.7.1 and Pester 6.2.0:
741 discovered, 717 passed, 0 failed, 24 skipped and 0 not run. Every launcher
exited 0. All skips were Windows symbolic-link cases requiring administrator
privileges. Full global sync passed 117 with one skip; uninstall passed 28
with four skips; the previously failing confirmation cases all passed.
No failures in the milestone run required further baseline comparison.

The independent full-diff review found two gaps. Shared personal updates
could strip publication ownership from another installation's receipt or
attempt a legacy rewrite of a shared v5 receipt. Both v4 shared writers
now preserve publication metadata, and personal sync blocks shared v5
updates, including baseline-only updates. The install report now calls
byte-identical managed-section adoption an adoption without rewriting
the file. The receipt and global-sync references reflect these limits.

**Focused re-verification of the corrected tree.** All five runs exited 0:
130 discovered, 128 passed, 0 failed, 2 skipped and 0 not run. Publication passed 20/20,
dependencies 18/18, project sync 67/69 (two privilege-related symlink
skips), packaged module 13/13, and the original global-suite confirmation
selection 10/10. Unaffected full-suite evidence was retained. Parse and
PSScriptAnalyzer 1.25.0 coverage for all 13 changed PowerShell files had
no parse or analyzer errors. The last four-file scan reported eight test
warnings (seven Pester lifecycle-variable findings and one naming
finding) and 46 informational findings. Tracked and untracked whitespace
checks found no diagnostics. Temporary diagnostics were removed; logs
were retained.

The independent Reviewer accepted the corrections with no remaining
material findings or verification gaps. The milestone used zero of three
unsuccessful verification cycles. The approved milestone was committed
using that evidence; tests and review were not repeated. The commit was
not pushed or merged into `main`.

#### DeveloperEnvironment publication preparation

DeveloperEnvironment now uses the canonical layout: the workflow and roles
under `.agent-workflow/`, both Codex adapters under `.codex/agents/`, and
the Codex verification instruction under `.github/instructions/`. Repository
launcher selection stays in [Development and testing](Development.md).
The original shared packages declare explicit publication-eligible copy
mappings with their existing personal exclusions and dependency selection.
No separate source package is needed.

The reconciliation is committed as `47aef74`. On PowerShell 7.7.1, the
Stage 4D preview using the committed canonical packages proposed six
adoptions and no file writes. Live installation reported six adoptions and
zero installs or updates. Post-verification found six tracked,
unignored files matching their canonical sources and receipt baselines,
the expected provider provenance, and no pending worktree or shared
transaction record. The existing personal installation retained its
ownership and exclusions.

Five existing consumers were checked with targeted installation previews,
not global synchronization. Four needed four personal file updates each;
the fifth was already current. The post-check verified source and receipt
hashes, ownership, Git exclusions and shared dependency registrations for
all five. No consumer production suites were rerun. The earlier Stage 4D
publication suite passed 20/20 on the unchanged engine.

A fresh Codex chat launched both named roles with history disabled and
without routing overrides. The client did not expose per-role configuration
provenance, so that probe alone does not establish project-local discovery.
A separate read-only CLI session acknowledged both roles. Local telemetry
linked the two spawn requests, confirmed that both requested no inherited
history and no overrides, and observed GPT-6 Luna / low for Tester and
GPT-6.2 Sol / medium for Reviewer. It did not identify the loaded role
definitions or independently establish the child history boundary.

User receipt migration, cross-scope coordination and global sync redesign
remain out of scope.

### Reuse deterministic verification across projects (design)

Extract the original focused Pester launcher
and [static launcher](../Build/Invoke-PowerShellStaticVerification.ps1) into
the independently maintained ProjectVerification repository (the Pester
module retains its name, `PowerShellVerification`). DeveloperEnvironment and AgentAudit are intended
consumers. Install the module once per user using normal PowerShell module
installation and discovery. It is a development dependency, not a product
runtime dependency, and invoking it must not require DeveloperEnvironment.
This supersedes the project-scoped copy-package proposal. Automatic
provisioning is deferred until the
[external tool provisioning capability](#provision-external-development-tools)
exists; it does not gate module extraction or manual adoption.

Preserve the established literal file selection and static check modes,
isolated sequential Pester execution, compact structured counts and grouped
skips, actionable failure locations and messages, detailed logs on demand,
and outcome and exit-code handling. Keep one analyzer call per file. Define
the consuming project root separately from the module location and keep
temporary work outside the project. Reuse the isolated launcher fixtures and
accepted evidence below; this design update did not rerun checks.

The shared ProjectVerification repository now provides the extracted Pester
module and a cross-language launcher for Node native tests and Python
unittest.

**P1 consumer migration (feature-branch candidate).** The focused Pester
workflow on `feature/projectverification-migration` now calls the
[pinned ProjectVerification 0.1.0 candidate](https://github.com/Fraggis/ProjectVerification/commit/e741b3b8a20dedf30cf71868c902c25ef4312939)
from an isolated module install. The [development guide](Development.md#run-tests)
documents the unified result, normalized and native exits, retained skip
details and rollback. The repository-local launcher was retired after its
callers and regression fixtures moved. Static, package, release and CI
entry points are unchanged; no live ProjectVerification install changed.

The Tester built the exact pinned revision and verified the locally built ZIP
before extraction (SHA-256
`be2c94bf1d0a6aee43a7c5f927c084f1d7d31fe1ed1fecd29373fae9dfc33a86`).
On PowerShell 7.7.1 and Pester 6.2.0 the mapped fixture harness passed all
11 scenarios, including literal brackets, skip details, assertion and setup
failures, empty selection and missing worker results with native exits 0 and
17. The documented invocation selected only
`Tests/ConfigurationManifest.Tests.ps1`: 98 discovered, 96 passed, 2 skipped,
0 failed or not run, wrapper and native exit 0. The static launcher parsed
and analyzed the modified fixture script without findings (PSScriptAnalyzer
1.25.0). No full suite was rerun. The retained test evidence is documented against migration revision
[`d3f0475`](https://github.com/Fraggis/DeveloperEnvironment/commit/d3f04756b1d992a06ad4adaaef993197e9c73e9a);
the fixture script and production test inputs are unchanged in the focused
integration candidate. The development guide now specifies the exact Git
archive build recipe and required SHA-256 above, because a Windows checkout
can convert line endings and produce a different ZIP checksum. This is a
documentation-only correction; the selected verification commands, rollback,
runtime pin and underlying verification inputs remain unchanged. No new CI
package or release is claimed. The original branch also contains a separate
engineering-workflow refresh (`a1d43b8`), which introduces references to role
documents not present in the repository. Keep that commit and original
branch intact, but exclude the workflow refresh from this Pester migration.
[PR #6](https://github.com/Fraggis/DeveloperEnvironment/pull/6) records the
independent Reviewer acceptance of the four-file integration candidate
(`36e3345`) and merged it into `feature/user-scoped-configurations` at
`19d7cb9`. The isolated migration evidence was retained, not rerun;
main-only CI is not evidence for the integration PR. The upstream
[ProjectVerification CI artifact](https://github.com/Fraggis/ProjectVerification/actions/runs/52639420042/artifacts/18195151165)
was downloaded and its inner ZIP matched the approved checksum above.
No live install or stable release is claimed.

**Approved P1 sequencing exception (30 December 2026).** DeveloperEnvironment
may promote this migration from `feature/user-scoped-configurations` to
`main` as a P1 prerequisite, so adoption can be verified before legacy
retirement. Complete the applicable cloud-pair gates first. Verify the exact
combined candidate, obtain independent review and explicit merge approval,
then verify mainline adoption. This exception is not merge approval. Keep the
original migration branch and legacy rollback intact; all other promotion
and activation gates remain unchanged.

Static-analysis extraction and automatic provisioning remain
separate follow-ups. A reported Windows rollout found the Pester module
installed, but DeveloperEnvironment itself was not discoverable on
PSModulePath; a checkout import provided DeveloperEnvironment 1.0.0 under
PowerShell 7.7.1. Investigate normal module discovery/provisioning separately
rather than changing the supported import path opportunistically. [Release verification](../Build/Test-Release.ps1) remains
repository-specific: it selects the full suite, gates analyzer errors only,
and stages and checks the product package. Agent role routing and sandbox
approvals remain separate from executable verification.

### Deterministic PowerShell static verification

The [static launcher](../Build/Invoke-PowerShellStaticVerification.ps1) is
the counterpart to the focused Pester launcher. The primary assigns explicit
files and the configured Tester uses the
[canonical invocation](Development.md#static-validation). In PowerShell
7.7.1 or later:

```powershell
& .\Build\Invoke-PowerShellStaticVerification.ps1 -Check Both -Path $paths
$verificationExit = $LASTEXITCODE
```

Use `Parse` or `Analyze` to run a single check. Analysis uses
PSScriptAnalyzer 1.25.0 and invokes it once per file, avoiding the earlier
single-string path binding failure. The JSON preserves all severities and
contains the diagnostics inline. Exit codes distinguish clean results (0),
findings (1), incomplete execution (2), and blocked prerequisites or input (3).
CI and release checks are unchanged.

The configured Tester passed all 12 isolated scenarios and verified both
changed PowerShell files on PowerShell 7.7.1 with PSScriptAnalyzer 1.25.0.
Each file parsed and analyzed with zero findings or execution errors on its
final version. No production Pester suites or delegation acceptance tests ran.

### Delegated verification workflow checkpoint

The experimental `feature/multi-agent-verification` branch is based on
the committed `feature/user-scoped-configurations` checkpoint (`0079e1b`).
It tracks the project-local agent configuration directly for iteration,
without changing production code or existing verification requirements.

**Initial Windows smoke acceptance passed.** The first run confirmed automatic
custom agent selection and model routing but the primary executed
PowerShell prerequisites itself. The delegation boundary was corrected
in `29931d4`. In a fresh session with the same unassisted verification
prompt, the user inspected the local session records and confirmed:

- The primary used GPT-6.2 Sol with medium reasoning; the custom
  `tester` role used GPT-6 Luna with low reasoning.
- The Tester issued PowerShell discovery and launch probes, requested
  the required outside-sandbox approvals, launched PowerShell 7.7.1,
  ran the deliberate exit-7 command and executed git diff --check.
- The isolated command reported exit 7 as expected; git diff --check
  reported exit 0. The primary returned the concise Tester report.
- No production files were changed, Pester was not run and no full
  suite was executed. Auto-review guardian activity was separate from
  execution delegation.

Do not repeat the synthetic acceptance test unless the relevant agent
configuration or execution environment changes. The subsequent real
verification request automatically selected the custom Tester with GPT-6 Luna
and low reasoning. Initially it performed discovery but did not attempt the
known executable launch or outside-sandbox approval; no tests ran. After a
targeted continuation request, the complete corrected execution suite was
reported to have run once, with the results above. Inspection of the local
session records confirmed that the same custom Tester (GPT-6 Luna, low
reasoning) performed the actual PowerShell launch attempts, requested the
required outside-sandbox approvals, executed the single Pester suite and
extracted its compact report from the retained log. The primary performed
instruction and project-state reads, not Pester execution. Approval-review
agents were separate from the Tester.

The initial blocked report was not evidence that the approval interface
was unavailable: the Tester used it on continuation. The records establish
inconsistent execution behavior requiring intervention, but do not
establish whether the runtime's available capabilities changed between
turns. No additional run of the unchanged execution suite is needed.

The global PowerShell discovery guidance and the final Codex Tester
adapter (`2469949`) address the escalation issue. The adapter requires
an actual narrow escalation request when inherited policy permits one,
and concrete evidence before reporting that escalation is unavailable.
The user reported four consecutive successful smoke runs after that
change: PowerShell 7.7.1 launched, deliberate exit code 7 propagated,
and Git whitespace checks passed in each run. These four reports were
not independently inspected for this integration and were not rerun.

The original repository-local focused Pester launcher took explicit test
files, ran Pester sequentially in a fresh PowerShell process and returned
JSON built from the Pester result.
Detailed logs remain in the system temporary directory outside the checkout.
The JSON accounts for each selected file and groups identical skip reasons
with their counts. An empty selected file blocks a pass even when another
file passes. See the [current invocation](Development.md#run-tests) for the
unified result mapping.
Approvals remain with the client, and the incremental verification policy is
unchanged. No CI, release or production execution code changed.

The delegated Tester verified the launcher with
[reusable isolated fixtures](../Build/Tests/Test-PesterVerification.ps1).
All 11 scenarios matched expectations under PowerShell 7.7.1 using the
canonical argument-array invocation. The original fixture pass established
Pester 6.2.0 on this host.
Counts below are passed/failed/skipped/not run:

| Fixture | Outcome (exit) | Counts | Evidence |
| --- | --- | --- | --- |
| Single selected file | Passed (0) | 1/0/0/0 | Exact exit propagated |
| Two selected files with spaces and brackets | Passed (0) | 1/0/3/0 | The repeated runtime reason has count 2; the unspecified reason has count 1 |
| Passing file plus empty file | Blocked (3) | 1/0/0/0 | Both files reported; empty file identified |
| Assertion failure | Failed (1) | 0/1/0/0 | Test identity, fixture source location, assertion message and stack |
| Discovery throw | Execution error (2) | 0/0/0/0 | Discovery error and fixture source |
| BeforeAll throw | Execution error (2) | 0/1/0/0 | Setup error and fixture source |
| Empty selection | Blocked (3) | 0/0/0/0 | Rejected before launch; no log needed |
| Selected file without tests | Blocked (3) | 0/0/0/0 | Zero executed tests; external log retained |
| All tests statically skipped | Blocked (3) | 0/0/1/0 | Pester supplied no reason for the static skip |
| Worker exits 0 before reporting | Execution error (2) | Unavailable | No structured worker result; cannot pass |
| Worker exits 17 before reporting | Execution error (17) | Unavailable | No structured worker result; nonzero exit preserved |

Both scripts parsed without errors, and PSScriptAnalyzer 1.25.0 reported
no findings. The sandbox could not launch the user PowerShell alias, so
the Tester used the existing narrow outside-sandbox approval procedure.
No production tests ran during launcher acceptance.

The [engineering workflow](../.agent-workflow/verification.md) and
[Tester role](../.agent-workflow/roles/tester.md) are accepted for
production verification in this repository. The primary owns design,
implementation and verification planning; the GPT-6 Luna low-reasoning
Tester owns execution under the existing incremental verification policy.
At that checkpoint, the workflow remained repository-local. The later
canonical reconciliation replaces those repository-specific copies.

Review the [shared-exclude protocol](TransactionJournal.md#shared-git-exclude-recovery-boundary)
before converting uninstall, synchronization or user-local execution.
Do not begin later stages or change global synchronization's failure boundary.

### Independent Reviewer workflow checkpoint

The [engineering workflow](../.agent-workflow/verification.md) now
separates implementation, deterministic verification and independent review.
The primary coordinates and implements corrections, the Tester owns
verification execution, and the [shared Reviewer role](../.agent-workflow/roles/reviewer.md)
reads the actual changes and evaluates the evidence without editing or
running checks. The [Codex adapter](../.codex/agents/reviewer.toml) requests
GPT-6.2 Sol with medium reasoning; the shared role is client-independent.

The Reviewer reports confirmed defects separately from unverified concerns
and optional improvements. After corrections, rerun only affected checks and
re-review only affected behavior. Reuse valid evidence and review context.
The final manual Git refresh before Stage 4D added checkpoint-wide limits
of three unsuccessful verification cycles and two unsuccessful re-reviews,
retaining two automatic corrections per unresolved issue. Exhaustion stops
automatic work and requires a structured handover and user guidance.
Retry and waiting discipline and explicit clean-context spawns are in the
tracked workflow. The role definitions, project launchers and review gates
are unchanged. Existing verification evidence was reused; no suite was run. Routine corrections stay within approved scope; the user handles
material scope, compatibility, permission and milestone decisions.

**Acceptance passed.** The earlier session rejected the role as unknown.
In a fresh VS Code Codex session, the host accepted the custom `reviewer`
selection without a model or effort override. Independently of the adapter
settings, the local Reviewer session record identified the role as
`reviewer`; the turn context for both reviews recorded `gpt-6.2-sol` with
`medium` reasoning.

The Reviewer received the requirements and inspected the actual one-file
interval-overlap fixture against an empty baseline, without inherited
conversation or disclosure of the seeded defect. It returned **changes
required**, identifying that disjoint intervals returned a negative duration
instead of zero. The primary clamped the result at zero. The same Reviewer
inspected the corrected file in a focused re-review and returned
**acceptable**, confirming the finding was resolved without changing valid
overlaps. The Reviewer tool trace showed only reads and file discovery:
no file edits, further delegation or verification execution in either turn.
The temporary fixture was removed. Tester acceptance was not repeated, no
production tests ran, and Stage 4A was not started.

Stage 4A is the first real implementation pilot; the Architect remains the
subsequent workflow development item.

## How does it work today?

A **manifest** describes what a package wants to install. A **receipt** records what the installer actually put on a particular machine or in a particular project. A **managed section** is the part of a file between two markers that the installer can update.

Suppose projects A and B both depend on Codex. The user receipt records both projects against one installation. Removing A leaves the instructions in place for B. Removing B can release the managed section, provided you haven't also installed Codex explicitly and the section still matches the receipt. Any personal notes around it stay yours.

### Current implementation limits

- Schema v1 supports project and user packages. The Codex example uses a user-scoped managed section. SampleProject depends on Codex.
- A selected project v2 package with project-only dependencies can install or update within the verified durable boundary. V1 cannot install a v2 dependency. User v2 and personal v2 synchronization are not supported; Stage 4D adds single-project refresh of published v2 files.
- Project receipts are v4 or v5 in worktree Git metadata. User writes remain v1. Current project and user transactions are separate. Global sync still has a single failure boundary.
- The Stage 1 follow-up requires whole-file ownership of each existing copy destination, protects managed sections from silent conversion to whole-file ownership and checks execution eligibility in the direct user installer.

## Implementation plan

| Stage | Status | Deliverable |
| --- | --- | --- |
| 1 | Verified in DeveloperEnvironment | Manifest v2, packaged defaults and execution safeguards |
| 2 | Complete | Receipt readers, validation, stable identity and discovery |
| 3 | 3A and 3B complete | Destination-local transaction journals and interruption recovery |
| 4 | Stage 4C and 4D committed | Durable managed sections and opt-in repository publication |
| 5 | Planned | User receipt migration, stable dependency holders and read-only reconciliation discovery |
| 6 | Planned | Coordinated project and user transactions, including automatic dependency reconciliation |
| 7 | Planned | Independent project outcomes and grouped reconciliation reporting during global sync |
| 8 | Planned | Migrate Codex packages, complete example dependency coverage, update documentation and verify end to end |

**Next design checkpoint:** [Automatic format migration](AutomaticFormatMigration.md)
reconciles and completes Stages 5–8 for owner-directed ordinary-operation
migration and eventual retirement. It is a provisional design requiring
independent review, current local discovery and implementation gates.
No alternate migration infrastructure or automatic live deployment.

### Why receipts come next

Suppose we rename the Codex package and change how its markers look. The old receipt is filed under the original name, and the installed file still contains the original markers. If we search only for the new name and markers, we could miss the existing installation entirely.

A stable package ID lets us follow the package through a rename. A separate installation ID tells us which particular installation we're dealing with. The receipt also needs to remember the exact markers we wrote. That way, we can check the old section before changing anything, even if the defaults have changed since then.

Stage 2 reads both generations of receipts, identifies installations and reports conflicts **without changing anything on disk during discovery**. Rewriting existing receipts comes later, once Stage 3 provides recovery from an interrupted update.

### Stage 2 checklist

Start with `Modules/ConfigurationReceipt.psm1`, `Modules/ConfigurationUserScope.psm1` and `Modules/ConfigurationManifest.psm1`. Trace catalog consumers in planning, sync and uninstall before accepting new receipt types.

- [x] Read project v4/v5 and user v1/v2 receipts side by side. Keep legacy parsing strict. Never rewrite a receipt merely because it was read.
- [x] Define and test ID-derived receipt paths. Keep the package ID independent of display name and installation UUID. Preserve name-based manifest dependency resolution.
- [x] Discover legacy candidates by current name or declared previous names. Aliases alone cannot prove ownership. Validate scope, root identity, installation identity, destinations, provenance and file state as applicable. Preserve conflicting candidates and report ambiguity.
- [x] Validate mixed copy, link and merge records. Whole-file copies retain full content hashes. Merge records retain resolved markers, format, defaults version, exact managed-block hash, file identity, creation and separator metadata.
- [x] Represent dependency relationships with stable installation identities. Retain explicit user ownership and legacy holder readability. Defer live conversion.
- [x] Keep unsupported receipt types out of legacy mutation paths, especially whole-file uninstall. Test mixed catalogs, invalid records, ID/name conflicts, aliases, renamed packages and unchanged legacy bytes.
- [x] Document receipt formats and remaining execution restrictions. Review the diff and run focused receipt, discovery and compatibility tests.

### Compatibility and migration requirements (Stages 2 and 5)

Existing installations must remain usable when the module is upgraded. For
example, installing the newer module should not rewrite a project receipt just
because the reader now understands a newer schema. Continue reading project
v4 and user v1 receipts for migration and pending recovery. **Owner direction
supersedes the original retain-legacy-writers choice:** after the migration-
capable release completes supported operation parity, current identity and
receipt validation, ordinary authorized install/sync upgrades older supported
receipts, even when payload is unchanged; new installations always write the
current format. Reading/discovery/WhatIf never migrates state. See the
[automatic format migration completion design](AutomaticFormatMigration.md)
for the staged transition, activation and subsequent retirement gates. Receipt versions apply to the entire
receipt, which can describe a mixture of copy, link and merge file entries in
the new formats.

The new project v5 and user v2 receipts should persist the stable package ID
and use ID-derived addressing. A package rename must not change its installed
identity or lose its dependency relationships. On a relevant migration,
validate the legacy name-derived receipt, installation UUID, configuration-root
identity, destination claims, provenance and recorded file identity/content.
Use a declared previous name only to discover a candidate. It is not proof
that the current package owns it.

If legacy and ID-derived receipts both exist, preserve them and report a
conflict unless the validated identity and state establish that they describe
the same installation and the recovery protocol can resolve them safely. A
migration should preserve the installation UUID, explicit-install flag,
dependents and dependency ownership. Stable holder identifiers must survive
package renames and receipt path changes; paths remain useful for locating and
validating records. Convert legacy holder records only after validating their
referenced installations.

- [x] In Stage 2, test new and old readers together, including ambiguous
  candidates and conflicting root or installation identities. Keep legacy
  receipts unchanged during read-only discovery and keep new merge receipts
  out of legacy whole-file execution paths.
- [ ] In Stage 5, stage migration changes and preserve existing ownership
  until the transaction commits. Cover interruption, retry, rename, shared
  dependencies and conflicts. Never replace an unrelated receipt to make
  migration succeed.

## Design decisions for the remaining stages

These decisions guide the implementation. Some are still ahead of us. For example, today's global sync can roll back all projects when one fails. By Stage 7, a failure in project A should leave project B's successful work intact. If both projects propose different edits to the same source, we still need to detect that conflict before either edit is written.

### Manifest and ownership

- Scope and file strategy are independent. Project packages can depend on user packages. User packages may depend only on user packages.
- Merge requires a regular copy. Reject merge with symbolic links. Keep marker syntax in `Resources/Defaults.json`. Infer only unambiguous extensions. Custom formats need paired markers. JSON marker merging is unsupported.
- Locate installed sections using receipt markers. Validate the existing block before replacing it with newly resolved markers. Uninstall uses receipt metadata without consulting current defaults. Preserve surrounding bytes and pre-existing empty files.
- Keep one merge owner per destination initially. A shared user installation can have multiple dependent holders. Remove it only when no holders or explicit installation remain and ownership still validates.
- Generate Codex guidance without requiring Codex to be installed. Keep project-local instructions independent of the global managed section.
- Keep whole-file and managed-section claims distinct in receipts. Validate the installed file identity and exact owned content (whole-file hash or managed-block hash as appropriate). For a merge update, reject missing, duplicate, reversed or modified old markers/blocks before writing a newly resolved block. Retain the resolved format, defaults version, boundary metadata and exact markers so uninstall remains independent of the current manifest and defaults. Reject merge plus symbolic link before execution.

### Transactions and synchronization

- Keep permanent state at each destination. No global installation database or global lock. Assume one sync at a time and revalidate state before writes.
- Journal locally before mutation. A project coordinates its own project-to-user transaction, with a temporary user-side participant. User-only transactions coordinate locally. Include receipt and holder changes.
- Before a verified commit decision, recover by rolling back. After the decision, verify committed state and finish cleanup. Reconcile actual identities and bytes on every recovery attempt. Remove temporary state after verified success or rollback. Preserve ambiguous evidence and block only affected work.
- Resolve shared-source proposals before mutation. Reject divergent proposals. Assign an accepted source update to a deterministic contributing project's transaction. Retry with an equivalent contributor only after verified rollback. Re-plan remaining projects against committed source state.
- Continue unrelated projects after a failure. Never undo another project's successful transaction. Report per-project results while preserving the public command's aggregate error contract. User-scoped synchronization remains unsupported.

### Interruption recovery and transaction verification (Stages 3–6)

Consider a project installing a user dependency while also changing its own
files. If the process stops after the user receipt is written but before the
project receipt is completed, we need enough local evidence to recover both
parts. The existing in-memory rollback is useful for handled failures, but
cannot by itself recover after process interruption.

Keep the temporary project coordinator journal in that project's Git metadata
and the user participant journal under the user-local transaction area. For a
user-only operation, keep the coordinator in the user-local area. The journals
should refer to each other when necessary, record original and intended file
and receipt bytes or verifiable hashes/identities, stage outputs before
mutation, and keep recoverable backups until a durable decision exists. Write
the decision using staged, flushed journal data and safe replacement. Reconcile
actual filesystem state on every retry instead of relying only on a phase label.
If the coordinator or necessary backup is missing, or an unexpected file has
appeared, preserve the evidence and fail closed for affected operations.
Unrelated projects and user packages should still be able to proceed.

A failed cross-scope transaction must roll back only its own holder changes.
For example, if project B already holds a user package, an interrupted install
by A must never remove B's registration. A failed uninstall must restore A's
registration and project state. The final holder may release the user package
only when there is no explicit installation and the owned state validates.
Retain separate project failure boundaries throughout this work. Do not promise
power-loss durability beyond the guarantees of the underlying filesystem.

Use the existing failure-injection/checkpoint conventions where practical.
Test ordinary handled exceptions and simulated process interruption/recovery;
these are distinct guarantees.

- [x] Stage 3B — Integrate complete production transactions and test
  interruption during journal creation, partial staging,
  original-to-backup moves, replacement creation, receipt replacement,
  commit-decision writes and cleanup. Repeat recovery to establish idempotence.
  Verify original bytes and identities after rollback, intended state after
  commit, and retention of evidence when recovery is ambiguous.
- [x] After Stage 3B and before Stage 4 — Implement
  [deterministic PowerShell static verification](#deterministic-powershell-static-verification).
- [ ] Stage 4 — Test multi-file merges, missing and malformed sections,
  default/override marker changes and uninstall preserving surrounding
  content. Inject failures during install and uninstall and verify exact
  restoration of files and receipts.
  - Revisit observed managed-section editing conflict: after removing a
    duplicate unmanaged prefix from a user instruction file, reinstall
    reported a modified managed block. Normalizing line endings alone did not
    reproduce the recorded hash; the original collection payload with the
    original markers and CRLF did. The precise edit that changed the block
    remains unknown. Reproduce in-place edits outside the section, editor
    formatting/line-ending conversion, and actual edits inside the section.
    Ensure diagnostics distinguish boundary, content, and identity conflicts.
    Design an explicitly authorized recovery path that preserves unmanaged
    content and receipt ownership; do not make Force silently ignore hashes.
    See [future conflict-resolution workflow](#resolve-managed-configuration-conflicts-without-manual-receipt-repair).
- [ ] Stage 5 — Test legacy-to-ID receipt migration failures at each phase,
  preserving UUIDs, explicit ownership and holder registrations.
- [ ] Stage 6 — Test cross-scope failure before and after registration,
  release and final dependency removal. Verify recovery starting from either
  participant and that other committed holders survive. Test unavailable
  coordinator/participant handling and user-to-user dependency chains.
  Include validated user-dependency release effects in install previews and
  completed summaries. The legacy release currently resolves final holders,
  follows nested releases and decides whether to delete a file or retain it
  without its managed section after project execution; no install preflight
  plan exists for these effects. Reuse the coordinated release plan rather
  than predicting them independently in the report.

### Automatic dependency reconciliation (Stages 5–7)

Normal configuration operations should discover stale project registrations
and reconcile them automatically when the evidence is sufficient. Show the
user the affected projects and shared configurations, what was fixed, and
what needs attention. Users should not have to inspect receipts, find
installation UUIDs, or recover transaction journals to resolve ordinary issues.

- [ ] **Stage 5 — Discover and classify before writing.** Recognize a relocated
  checkout by its original installation and filesystem identity. Treat a
  recreated checkout, even at the same path, as a distinct installation.
  Distinguish reliable evidence of deletion from an inaccessible checkout,
  incomplete discovery, or pending recovery. A missing path alone is not
  evidence of deletion. Use existing ownership records rather than adding a
  permanent global inventory.
- [ ] **Stage 6 — Reconcile within the normal operation.** Rebind a verified
  relocation or retire a registration whose checkout is reliably known to be
  deleted, without prompting. If an otherwise safe retirement depends on
  whether the original checkout was deleted, request confirmation only for
  that unresolved decision. Defer inaccessible or conflicting cases rather
  than using confirmation to bypass validation. In unattended runs, apply
  only verified changes and report deferred decisions without prompting.
  `-WhatIf` reports both proposed changes and unresolved decisions without
  writing or prompting for retirement. Reuse the repair and transaction
  boundaries and revalidate before writing; `Force` must not bypass these
  checks. Preserve managed and unmanaged content while any other owner
  remains. A final release may remove an installation only if there is no
  explicit owner and its owned state still validates.
- [ ] **Stage 7 — Isolate failures and group results.** Process unrelated
  projects even if another project or shared configuration is blocked.
  Group reconciled, proposed, and deferred registrations by affected shared
  configuration, naming projects and explaining the next action without
  repeating diagnostics for every consumer. Verify deletion, relocation,
  recreation, missing receipts, unavailable locations, modified managed
  content, shared and final ownership, interruption and retry, preview, and
  unattended execution across mixed project outcomes. Use isolated Windows
  fixtures and the deterministic verification wrappers.

### Independent global synchronization (Stage 7)

Resolve shared-source proposal consensus before mutation. Suppose three
projects share one source and project A is selected to commit an agreed source
update. If A fails before its commit, an equivalent contributor can retry only
after A's verified rollback. Once a contributor commits, re-plan the remaining
projects from the updated source. A later project failure must preserve earlier
successful work. Divergent proposals leave the source unchanged and affect only
the contributors/dependents involved. Report separate successful, unchanged,
conflicted, rolled-back or unresolved outcomes and continue unrelated work.
Test these scenarios, including one project with no changes and another failing.

### Codex compatibility example and dependencies (Stage 8)

The Codex example should demonstrate a complete workflow rather than require
users to remember a separate installation command. Any example package that
provides VS Code instruction files and is intended to support this workflow
should depend on Codex directly or transitively. The Codex package should
continue to provide the global managed-section payload in `Files/AGENTS.md`;
project instruction files remain in their normal project-local locations.

As of the Stage 1 checkpoint, the SampleProject example declares a Codex
dependency, but OpenSource, CMake, Cpp and PowerShell provide instruction files
without declaring one. This remains an outstanding Stage 8 task.

- [ ] Migrate the Codex example to an explicit v2 merge declaration using the
  stable package identity and Markdown defaults. Preserve the verified VS Code
  instruction-discovery text in the payload.
- [ ] Complete the example dependency graph for all instruction-bearing
  packages. Resolve direct and transitive dependencies consistently and include
  a compatible example of a configuration collection consuming the same
  conventions.
- [ ] Test independent installs and a shared Codex installation held by multiple
  projects, including explicit user installation, removing one holder and
  removing the final holder. Verify operation in an isolated profile without
  requiring a Codex executable, and demonstrate preservation of local project
  AGENTS.md and unrelated user instructions.
- [ ] Update user documentation and run appropriate integrated and full-suite
  verification before closing the feature.

## Future improvements

Most ideas below are not prerequisites for finishing the current feature.
The examples illustrate possible designs; they are not supported
configuration syntax.

<a id="deterministic-engineering-preflight-deferred-not-an-application-package-dependency"></a>

### Deterministic engineering preflight (P0 minimum; broader checks follow)

Provide a reusable read-only preflight command for one explicitly selected
project/worktree. The shared engineering preflight policy defines when it is
required; DeveloperEnvironment owns the configuration inspection and result
contract. Reuse existing discovery, receipt, dependency and preview APIs rather
than inventing a second synchronization engine. Determine relevant installed
packages, approved source identity, managed-content drift and conflicts; inspect
project versus shared-user ownership. Report up-to-date as a cheap no-op, required
updates as a targeted plan, and unavailable or conflicting evidence as such.
Keep applying changes separate and subject to existing authorized installer
operations. Do not fetch, deploy, write receipts, install tooling, invoke a model
or modify other projects as a side effect of the read-only check.

- [ ] Design the command and versioned, compact structured result: scope and
  source revision, configuration/receipt identity, expected versus observed
  state, relevant dependency coverage, per-check status, necessary update plan,
  timings and evidence references. Distinguish configuration inspection from
  actual client instruction/role discovery; do not claim the latter from file
  presence or a successful install. Keep private paths and raw evidence local;
  expose an allowlisted portable projection for AgentAudit.
- [ ] Extend the preflight result with execution-capability probes defined by
  the consuming project's approved verification prerequisites, following the
  shared execution-capability preflight policy. Run them in the actual assigned
  execution context; a primary-shell probe cannot certify a specialist.
  Reuse existing verification adapters and launch paths; do not create a second
  runner or execute arbitrary unapproved commands. Report expected/observed
  executable and version, launch/exit status, dependency/wrapper and access
  checks, diagnostic category, scope/freshness and local evidence references.
  Distinguish blocked environment from candidate checks not yet run.
- [ ] Verify quiet no-op, changed/missing mapping, shared user dependency,
  divergent local content, inaccessible source, stale receipt and multiple-worktree
  cases. Add execution-capability fixtures for missing executable, incompatible
  version, denied access, child-process launch failure despite tool discovery,
  and a passing probe after authorized recovery. Include the observed AgentAudit
  PowerShell parser launch failure once its native diagnostic and reproducible
  cause are established; don't assume the root cause. Verify correct invalidation
  when launch context changes. Measure deterministic overhead and validate the
  structured output; no AI inference or global deployment for normal preflight.
  Regression for sequential cross-scope drift: a consumer's initial preview
  finds an outdated managed user bootstrap while the project role package
  appears current at the older source revision. The refreshed bootstrap
  resolves a newer approved rolling source with identical bootstrap bytes
  but changed project-scoped transitive role dependencies. Verify that one
  read-only preflight resolves the authoritative source and previews the
  full selected dependency graph across user/project scopes, reports both
  required updates together with ownership, source identities and reload
  requirements, and preserves unrelated packages and shared owners. If the
  effective source cannot be established before reload, report the unresolved
  scope explicitly rather than a false project-current result. Repeat the
  preview after authorized scoped application and reload; distinguish managed
  bytes from actual client discovery. No implied authorization to apply
  updates, no global synchronization and no change to the consumer's existing
  integration gates. This fixture is deferred improvement work, not a blocker
  for current consumer integration.
- [ ] Coordinate the versioned result contract with [AgentAudit](https://github.com/Fraggis/AgentAudit)
  for evidence ingestion; DeveloperEnvironment owns the producer, AgentAudit
  owns normalization, scope binding and compliance reporting. Do not duplicate
  installer inspection in AgentAudit.

Prioritize the minimum read-only producer for the acceptance-critical
[AgentAudit P0 evidence recovery](https://github.com/Fraggis/AgentAudit/blob/main/Docs/Tracking.md#p0-audit-evidence-recovery). The prospective
MVP is now released on `main` at [`ae473829`](https://github.com/Fraggis/AgentAudit/commit/ae473829b9574410c7046934944ff42782a84196) via PR #1. Comprehensive
operation provenance and retrospective evaluation are deferred; neither is an
adoption prerequisite.
Agree the versioned contract before implementation: approved source/ref or pin,
scope/worktree, receipt and managed-state identities, per-check status and
freshness/provenance. Supply the record for AgentAudit to bind to its actual
native invocation; do not create or infer client thread identities here.
Effective instruction/role discovery belongs to client integration, and actual
execution-probe results must come from the assigned context. Distinguish the
producer's observed configuration state from client discovery and role dispatch.
Use existing approved source selection and discovery; coordinate the bootstrap
source-location correction in the configuration collection. Broader probes and
timing depth follow after the minimal producer is accepted. Existing scoped
preview supports provisional work, not an accepted final audit. Keep the
separately tracked deterministic branch reconciliation utility independent;
no production package migration or unrelated Stage 5 work is required.

The independent checkpoint adds [Get-DEEngineeringPreflight](CommandReference.md#get-deengineeringpreflight)
with a v1 local record and a portable projection from the same observation.
It checks a caller-resolved source revision, discovers receipts for the selected
worktree, and previews project, dependent-user, and explicitly selected shared
user packages. It does not infer client discovery, native role dispatch,
invocation boundaries or execution capability from configuration state.
Focused verification passed seven producer tests and thirteen unchanged
packaging/interface tests. Static analysis found no errors or producer
findings; the test fixture has five lifecycle-variable warnings and the
root module retains its existing completer warnings. Independent re-review
accepted the producer corrections for stale ownership, combined dependency
conflicts, receipt conflict classification and targeted claim-release evidence.
The released AgentAudit prospective MVP permits independently supported
candidate acceptance without complete audit-only host telemetry. Reconcile the
existing v1 producer contract with the released AgentAudit consumer interface
and shared source selector handoff; check actual consumers/old pins or hard
process-audit gates and change only demonstrated integration gaps. Use the exact
released revision for isolated checks and shared rolling main discovery for
final invocation binding. No new resolver or producer redesign merely to add
optional operation assurance. Reuse the seven producer and thirteen packaging
results where inputs/assumptions remain valid. Isolated checks may overlap the
selector and other consumer work; serialize shared production installer,
receipt, user-scoped configuration, deployment and pin changes. No Stage 5,
branch reconciliation expansion or consumer rollout is implied.

### Authorized configuration provisioning for new Git worktrees (deferred; non-blocking)

A new isolated worktree created for parallel engineering work had the
correct tracked baseline but lacked the local, Git-excluded managed Reviewer
contract. The application-specific work could not begin until the existing
managed role package was explicitly provisioned. A clean Git checkout is not
evidence of a fully provisioned development environment.

- [ ] Design a deterministic worktree initialization/preflight plan that
  identifies the approved project package selection, dependencies and source
  revision from the authorized parent/project scope and the selected worktree.
  Use the existing [engineering preflight](#deterministic-engineering-preflight-p0-minimum-broader-checks-follow)
  result and installer preview/apply operations; do not copy installed files
  directly, infer new package authorization, or add a second installer.
  Link source resolution to the [shared bootstrap backlog](https://github.com/Fraggis/DeveloperEnvironment.Configurations/blob/feature/user-scoped-configurations/Docs/MultiAgentEngineeringWorkflow.md#shared-bootstrap-and-copilot-integration).
- [ ] Provision only authorized worktree-local packages and dependencies;
  preserve shared user-scope ownership, receipts, Git exclusions, sibling
  worktrees and existing unmanaged or divergent content. Coordinate any
  shared Git metadata or receipt mutation safely; only the necessary setup
  step may serialize, not independent downstream work. Keep planning read-only
  and require scoped authorization before applying new installations.
- [ ] Verify exact managed bytes, receipts, exclusions and dependency
  ownership; expose client reload/discovery prerequisites and actual effective
  role discovery separately. Test clean and already-provisioned worktrees,
  concurrent initialization, stale/changed sources, conflicting local files,
  interrupted setup and repeated no-op initialization in isolated fixtures.
  Keep this reusable with the planned Git reconciliation utility without
  requiring it for ordinary worktree setup.

Do not block current application delivery on this enhancement. Use the existing
explicitly authorized scoped installer workflow until it is implemented and
verified.

### Deterministic Git branch reconciliation (deferred; non-blocking)

Routine attended branch reconciliation should be a reusable deterministic
operation, not a bespoke AI-led merge and full verification cycle each time.
An observed reconciliation took about 15 minutes despite a successful merge
and retained artifact checks; some execution/audit evidence remained blocked.
The timing breakdown and root cause have not yet been established.

- [ ] Design a standalone, project-agnostic Git utility with a read-only
  plan and explicitly authorized apply/publish operations. Reuse the
  [engineering preflight](#deterministic-engineering-preflight-p0-minimum-broader-checks-follow)
  result where applicable, without coupling Git operations to configuration
  installation or introducing another verification runner. Keep consuming
  project policy authoritative for semantic decisions and required checks.
- [ ] Resolve the selected worktree, its configured remote default and active
  upstream automatically; fetch live refs without switching worktrees. A normal
  resume or integration request must not require manually supplied commit SHAs.
  Discover the common ancestor and record exact pre/post commit and tree
  identities; pin the actual integration candidate for verification and review,
  not a stale default-branch SHA from the request. Honor explicit artifact or
  reproducibility pins separately. Detect unchanged/behind/ahead/diverged refs,
  dirty worktrees, pending
  Git operations, sibling worktrees and concurrent ref changes. Provide a
  cheap no-op path, safe fast-forward or ordinary merge where authorized,
  and an actionable stop when ownership or semantic conflicts need judgment.
  Never implicitly reset, rebase, stash, force-push, switch another worktree
  or discard user work. Protect approved local and published commits.
- [ ] Classify the actual incoming changes against the consuming task's
  declared relevant inputs, not merely whether a remote ref advanced. Resolve
  direct and transitive source, policy, configuration, implementation, target
  identity and verification dependencies from the approved task contract.
  Support deterministic record-level comparison of shared structured data
  when the consumer defines a reliable identity and dependency contract;
  a change elsewhere in the same file need not invalidate the target, but
  an unknown schema, ambiguous dependency or unclassified change may be
  material. Do not rely on filename allowlists alone or infer irrelevance
  from an unchanged title.
- [ ] Distinguish a verified unchanged baseline, a verified unrelated remote
  delta, an affected task input, and unknown or conflicting scope. Under an
  explicitly approved consumer policy, let independent work start or continue
  on its clean pinned baseline when all relevant inputs are proven unchanged;
  record the observed newer remote tip, exact diff and evidence of irrelevance.
  Do not force an otherwise unnecessary merge, restart, redeployment or
  re-review solely to achieve latest-tip ancestry during draft preparation.
  Never claim the newer tip is an ancestor when it is not. Defer unrelated
  integration to the coordinator's normal serialized integration/release
  checkpoint; refresh refs and re-evaluate material changes before acceptance.
  If a relevant input changes, invalidate and reconcile only affected work;
  if classification is unknown or conflicts remain, stop the affected work
  for a focused decision. Preserve existing required gates and any stricter
  consumer policy until its change is separately approved and deployed.
  Verify ancestry and explicitly protected artifact hashes, and bind
  verification reuse to unchanged relevant inputs and execution context under
  the existing incremental verification policy. Produce an explicit per-check
  reuse/rerun/blocked decision from verified evidence identity, direct and
  transitive input changes, command/configuration and toolchain/environment
  compatibility. A documentation-only unrelated delta must not invalidate an
  independent check; missing, incompatible or incomplete evidence is not a pass.
  Re-fetch and compare both remote tips immediately before authorized publication;
  if moved, recompute affected decisions and review only the invalidated scope.
  Escalate unresolved conflicts and mandatory verification failures, not ordinary
  unrelated Git operations.
- [ ] Produce a compact machine-readable receipt with ref/ancestry,
  diff scope, artifact identity, reused/invalidated evidence, blockers and
  operation timings. Differentiate deterministic execution from observed
  model activity, waiting and troubleshooting using existing AgentAudit
  interfaces; do not infer missing audit boundaries or duplicate its collector.
- [ ] Test no-op, fast-forward, divergent merge, conflict, unavailable remote,
  dirty/index/pending operations, concurrent ref updates, isolated worktrees,
  preservation of approved commits/artifacts, verification invalidation and
  safe refusal of unauthorized publication in disposable repositories.
  Include a pinned parallel task whose default branch receives unrelated
  candidate/watchlist records (including unrelated rows in a shared file):
  establish no restart or re-verification is needed, then integrate normally.
  Contrast a change to the assigned target, source evidence, policy, renderer,
  dependency or verification input, plus unknown schema and concurrent ref
  movement. Include a plain resume/integration request without supplied SHAs,
  stale optional ref hints, changed remote default/upstream, exact candidate
  review binding, unrelated documentation-only changes, transitive dependency
  changes, incompatible command/toolchain evidence and a ref move after review.
  Confirm only affected work is invalidated and unknown scope cannot be treated
  as unrelated; never publish against an unreviewed candidate or stale lease.
  Benchmark the common paths and compare
  against an observed manual run.
  Require no model for ordinary deterministic cases; uncertain semantic
  decisions remain with the authorized project's coordinator.

- [ ] Extend the same deterministic Git safety primitives for consumers that
  coordinate disjoint package writes in one checkout: exclusive resource/path
  lease and scope validation, canonical paths including symlink/reparse-point
  escapes, scratch outside tracked paths, preservation of unrelated index and
  working-tree changes, serialized scoped commit and compare-and-publish
  with remote tree readback. Test overlapping owners, unexpected paths,
  interrupted publication, concurrent ref/index changes and independent
  successful publication despite sibling failure in disposable repositories.
  Keep package orchestration and domain validation with the consuming project;
  reuse Git and preflight primitives, not another reconciliation engine.
  The shared Architect/Coordinator contracts are configuration-source policy,
  not engine roles. Verify normal explicit manifest mapping, receipt ownership,
  Git exclusion, preview/no-op, tracked publication and selective upgrades for
  the expanded Agents package; avoid hard-coded role file counts. Do not add a
  second installer, orchestration service or automatic global deployment.
  This is deferred, not a reason to migrate or interrupt current work.

This is deferred improvement work, not a prerequisite for the current
year-end application packages or a change to any existing release gate.
Continue with the existing attended reconciliation workflow until the utility
is implemented and verified. Do not start implementation on the application
delivery path.

### Provision external development tools

A configuration package should eventually be able to declare external
development tool requirements for its projects, independently of both its
configuration-package dependencies and the consuming project's runtime
dependencies. A project requirement need not imply a project-local install:
several projects could use the same user-scoped PowerShell module.

Design this as orchestration of established installation mechanisms and
package managers, not as a general-purpose package manager. Before choosing
a manifest or command interface, resolve:

- Declarative sources, supported installation providers, version or Git
  revision pins, and how to reproduce the same resolved tooling.
- Destination scope and how to detect and distinguish compatible existing
  installs, incompatible versions, and unmanaged or manually installed tools.
- Shared ownership and lifecycle rules: how projects acquire and release a
  claim, who can update an install, and when removal is safe. Removing one
  configuration must not remove tools still in use or unmanaged installations.
- Provider and source trust boundaries: what must be trusted or authorized,
  how provenance is verified, and how conflicts and installation failures
  are surfaced without presenting a partial install as successful.

This capability is deferred. Do not treat development tool requirements as
ordinary configuration dependencies or declare them in current manifests.

### Resolve managed configuration conflicts without manual receipt repair

A user removed duplicate instructions outside a managed section and then
attempted to reinstall an updated configuration. The installer reported a
managed-section conflict. Reconstructing the original block to match its
receipt would have required Git history and knowledge of the marker and hash
format. The user instead removed the existing installation and reinstalled.
That is an unacceptable recovery experience, even when the ownership
protection is correctly detecting a conflict. The precise edit responsible
for the hash mismatch remains unknown.

The tool should explain what is in conflict and offer a supported way to
resolve it. For example, a user should be able to explicitly authorize
replacing locally modified managed content with the current configuration,
without losing unrelated personal content or other installations' ownership
claims. Users should not need to edit receipts, reconstruct hashes, or
remove and reinstall configurations to perform a routine repair.

- [ ] Design a documented, explicitly authorized repair or conflict-resolution
  operation, with a preview of the affected content and a clear outcome.
  Decide whether this belongs in install, synchronization or a separate
  repair command; do not silently weaken existing Force or ownership rules.
- [ ] Preserve unmanaged content, file ownership, explicit installation
  state, dependency holders and unrelated receipts. Revalidate identities
  and boundaries before replacing a uniquely identifiable managed section;
  refuse ambiguous or unsafe repairs with actionable guidance.
- [ ] Reuse the transaction and receipt infrastructure to update the managed
  content and its recorded baseline together, with safe rollback and recovery.
- [ ] Verify ordinary edits outside the managed section, editor-induced
  formatting changes, intentional edits inside it, missing or malformed
  markers, multiple holders and interrupted repairs. Verify that repeating
  a successful repair is a no-op.

Stage 4A distinguishes surrounding text edits, modifications to the owned
block or its recorded separators, unsupported encodings, and filesystem
identity changes. A surrounding edit alone does not invalidate a matching
block in the same file. The original conflict cannot be attributed to one
of these causes without the original bytes and filesystem evidence.
Interactive repair remains a future improvement.

### Revisit user-scoped receipt and transaction locations

Project receipts live in the project's Git metadata, close to the files
they manage. User packages currently install relative to the user profile,
but their receipts live under `%LOCALAPPDATA%/DeveloperEnvironment/Receipts/`.
When investigating a managed file such as `~/.codex/AGENTS.md`, it would
be easier to discover the corresponding ownership and recovery records
near that file rather than knowing a separate application-data location.
Consider whether we can apply the same destination-root principle more
consistently to user installations.

Compare three layouts (illustrative, not supported syntax):

- Current application-data location: a predictable, machine-local home
  for receipt discovery across all user packages, independent of the
  applications or directories they configure.
- User-profile-root location, such as `~/.developerenvironment/receipts/`:
  one metadata area rooted at the user installation destination, analogous
  to project metadata, while supporting packages spanning several folders.
- Destination-adjacent location, such as
  `~/.codex/.developerenvironment/receipts/`: the ownership record is
  easy to find alongside the managed file or application's configuration.

Destination-adjacent storage is particularly attractive for a package
that manages one directory. But a package may manage several unrelated
directories and file entries, with one installation identity and shared
dependency holders. Splitting its authoritative receipt by file or folder
would introduce additional coordination and discovery problems. Choosing
one destination arbitrarily would make renames or changed mappings
difficult and other destinations less discoverable. An application might
also remove, reset, synchronize or otherwise manage its configuration
directory, inadvertently affecting ownership or recovery records. Check
whether profile-root or adjacent storage is subject to roaming, backup,
version control, or filesystem redirection; machine-specific identities
must not be treated as valid on another machine just because metadata
was copied there.

Application-data storage avoids some of these issues, but is less
discoverable from the managed destination. It should not become a global
registry of project installations. Regardless of layout, provide supported
inspection and conflict diagnostics that identify the exact receipt and
transaction location, without requiring the user to know the internal
directory layout or edit state manually.

- [ ] Compare the layouts using single-directory and multi-directory user
  packages, multiple holders, renamed or removed mappings, and explicit
  user installations. Prefer discoverable, predictable placement while
  retaining one authoritative installation identity and receipt.
- [ ] Evaluate destination cleanup, directory moves, permissions,
  profile synchronization, and filesystem boundaries. Keep ownership and
  durable recovery evidence safe, and avoid requiring unrelated applications
  to tolerate DeveloperEnvironment metadata.
- [ ] If relocating existing metadata, integrate the change with the
  receipt migration and cross-scope transaction protocols. Preserve UUIDs,
  holder relationships and ownership; validate old and new locations,
  reject ambiguous duplicates, and cover interrupted relocation and
  recovery. Do not introduce a central project registry merely to find
  relocated user receipts.

Review this refinement alongside Stage 5 receipt migration and Stage 6
cross-scope recovery design. No location change has been approved, and
the evaluation need not block the current implementation.

### Reconcile installed configurations when their manifests change

Imagine adding a new instruction file to a shared configuration used by four
projects. Today, synchronization reports the new file as not installed in
each project. The user must run the installer separately for every affected
configuration, even though those configurations are already installed. This
makes maintaining a centralized configuration collection unnecessarily
cumbersome.

A concrete rollout case (2026-12-25) is the new shared deterministic
verification instruction. Updating a configuration collection does not
guarantee that existing projects receive a newly introduced instruction
file. Global `ToDestinations` sync can report **Configuration updates
required**, but cannot install the missing mapping; reinstall the existing
consuming package, not its dependency separately. The shared user-scoped
Codex instructions currently require an explicit install/update path and
are not refreshed by global sync.

For a future rollout, inventory all eligible discovered worktrees,
installed configurations and required-but-missing mappings; distinguish
projects without a selected configuration from already installed projects
requiring an update. Preview the intended package selection for uncovered
projects rather than automatically installing to every discovered Git
repository. Reconcile already installed packages in place and refresh a
shared user installation once, preserving its valid holders and unmanaged
content. Report complete coverage, preserved local edits, blocked or
unreachable projects and no-op updates. Resolve the
[automatic dependency reconciliation gap](#automatic-dependency-reconciliation-stages-57)
before relying on broad rollout results.

Our intended workflow is to install a configuration once, then synchronize it
as its definition evolves. Installation establishes which configurations a
project uses; synchronization keeps those installations consistent with their
current definitions; uninstallation releases their ownership claims.

This means synchronization should eventually reconcile changes to the set of
installed files and dependencies, not just changes to the contents of files
already recorded in receipts. For example, adding Codex as a dependency of an
already installed project package should eventually register that project's
hold on the shared user installation without requiring a manual reinstall.

The desired behaviour includes adding new mappings, releasing removed
mappings, reconciling destination changes, adding and releasing dependencies,
and safely transitioning supported installation strategies. Apply existing
ownership rules rather than treating a changed manifest as permission to
overwrite or delete arbitrary files. A new mapping that encounters an
unmanaged destination must be reported as a conflict. Removing a mapping
must preserve other owners' claims, unmanaged surrounding content and local
modifications unless a safe, explicitly authorized resolution applies.
A final dependency holder may release the user installation only when
explicit ownership and other holders no longer require it.

Reconciliation should use the existing installer, receipt validation and
transaction infrastructure rather than a separate ownership mechanism.
Keep state at the destinations, use project-local transaction boundaries
and continue unrelated projects after a conflict or failure. Preview must
describe proposed changes without mutating files or receipts. Report newly
deployed and removed files as actual or proposed changes instead of asking
the user to reinstall each configuration.

This is a future feature, not part of Stage 2 or the immediate report cleanup.
Implement it after stable receipt identities, durable local transactions,
cross-scope ownership and independent project synchronization are available.
Reconcile user dependency installation and removal through the supported
ownership workflow; do not implicitly enable general user-content
synchronization. The exact reconciliation policy for each synchronization
direction and any separate opt-in remain to be decided.

- [ ] Define how the planner compares current desired mappings and dependencies
  with recorded installation claims, including direction and preview semantics.
- [ ] Reuse validated install, update and removal operations in destination-local
  transactions. Cover new, removed and renamed mappings and safe strategy
  transitions without overwriting unmanaged files.
- [ ] Test shared dependencies, explicit user ownership, multiple project
  holders, local edits and managed-section preservation.
- [ ] Verify conflict isolation, rollback, recovery and repeat synchronization
  across several projects. Ensure the second successful run is a no-op.
- [ ] Update documentation and synchronization reporting to describe actual
  additions, removals and outstanding conflicts instead of routine manual
  reinstalls.

### Separate portable instructions from machine-specific guidance

**Why did this come up?** We spent time diagnosing the same PowerShell problem across several sessions. PowerShell 7 was installed and worked for the signed-in user, but the sandbox couldn't launch the same executable. Recording that discovery saved us from repeating the investigation. Copying the exact paths and account names to another machine, however, could send the next session looking in the wrong place.

The rule about reading VS Code instruction files makes sense everywhere. The details of how to launch PowerShell belong to the machine where we verified them. We'd like to maintain those two kinds of guidance separately while still giving each coding agent the relevant instructions.

The same portable guidance should be reusable with both Codex and GitHub Copilot. Project-wide or path-specific instruction files can use the appropriate shared conventions, but personal/global discovery locations differ between agents. We should compose common and machine-specific source material once and deploy it to each agent's supported location, instead of maintaining separate copies of the instructions. The layout below illustrates one Codex use case; it is not a decision to make machine profiles Codex-specific.

One possible layout in a private configuration collection is:

```text
Codex/
├── manifest.json
└── Files/
    └── AGENTS.md
Machines/
├── Desktop/
│   └── Codex/
│       └── AGENTS.md
└── Laptop/
    └── Codex/
        └── AGENTS.md
```

On the desktop, the installer could combine the portable text with the desktop notes and write one managed section. The Codex package would still own that section. This would fit our current single-owner design and leave any personal text outside the markers untouched. The public example could stay portable.

The interesting case is switching profiles. If we switch from Desktop to Laptop, we'd want the old desktop notes to disappear without duplicating the shared instructions. If the desktop folder is temporarily unavailable, removing those notes automatically might be a mistake.

- [ ] Decide whether to select a profile explicitly, detect it from the machine name, or allow an explicit override. Consider what happens when a computer is renamed.
- [ ] Define how to distinguish a machine with no profile from a missing profile that was previously installed.
- [ ] Prototype switching profiles and uninstalling in an isolated user directory. Check for stale notes, duplicated instructions and changes to surrounding personal text.
- [ ] Verify the supported instruction discovery and user-level destinations for Codex and Copilot. Decide how to reuse the same source content across agents while preserving existing project-owned instructions and unrelated user guidance.

### Update individual JSON settings safely

Imagine a package wants to set `editor.formatOnSave` in a settings file where you've already configured your preferred font and theme. Copying the entire file could discard those preferences. Inserting our usual comment markers would produce invalid strict JSON.

One option is to let a package manage specific keys. The hard part is deciding what to do when a key already exists. If you had set format-on-save to false, the installer would need permission to replace it and a record of the previous value. If you then changed it yourself, uninstalling the package shouldn't silently undo your decision.

- [ ] Start with a small experiment covering an absent key, an existing key and a value edited after installation. Define expected update and uninstall behaviour for each.
- [ ] Decide how to handle nested objects, arrays and two packages claiming the same key.
- [ ] Decide whether preserving formatting and comments in JSON with comments (JSONC) is a requirement. Until we have clear rules, keep JSON marker merging disabled.

### Decide what synchronizing user settings should mean

Today, global sync means synchronizing across projects. A user package can be installed as a dependency, but its settings aren't synchronized by that command. We need to decide whether there's a useful workflow beyond reinstalling the user package.

Suppose we improve the shared Codex instructions in the configuration collection. We'd like to apply the improvement once, even when ten projects depend on Codex. Now imagine editing the installed file instead. Personal notes outside the managed section should never be copied into the collection. If we combine portable and machine-specific guidance, even text inside the section could belong to two different sources.

The simplest option to explore is a one-way refresh from the collection to the user profile. We should first check whether the existing update path already meets that need. Collecting local edits back into the configuration collection would require additional rules.

- [ ] Compare an explicit user-package update with including user packages in global sync. Explain when each would run and how often a shared package would be processed.
- [ ] Define what happens when the managed section has local edits or one of its sources is unavailable.
- [ ] If we support collecting edits, demonstrate that each change goes back to the correct source and that personal or machine-specific text cannot leak into portable guidance.

### Synchronize a configuration collection with its Git remote

Today, synchronizing installed configurations works with the local configuration
collection. Keeping that collection up to date with its Git remote is a separate
manual step. For example, if an instruction is improved on another machine or
through a remote repository tool, we need to remember to retrieve that change
before applying it to local projects. Conversely, changes collected from local
projects may still need to be reviewed, committed and pushed separately.

It would be useful for DeveloperEnvironment to coordinate these steps so the
configuration collection can stay current across machines. The local
configuration repository would remain the authoritative source used by the
installer and synchronization planner. Git integration would be optional,
because a configuration root can also be an ordinary directory without a
repository or remote.

One possible workflow is to fetch and safely fast-forward the configured
branch before planning a synchronization, then apply the resulting configuration
content to the selected projects. If changes are collected in the other
direction, an explicitly enabled publication workflow could prepare and
possibly commit and push those changes to the configuration remote. The exact
interface, defaults and degree of automation still need to be agreed.

This introduces a separate failure boundary. An unavailable remote should be
reported clearly. A dirty working tree, divergent branch or unresolved merge
must not cause existing local changes to be overwritten. We should avoid
automatic rebases, destructive resets or force-pushes. Remote integration
should not implicitly pull or push the individual target project repositories.
A preview must not modify local configuration files, branch state or the
remote. Once a baseline has been selected, project synchronization should
continue to respect its own transaction and failure-isolation rules.

- [ ] Define how the configuration repository, remote and tracked branch are
  selected, including detached HEAD, multiple remotes and non-Git roots.
- [ ] Decide when to update from the remote, when offline operation may
  continue with the local collection, and how to report stale or divergent
  state before changing destinations.
- [ ] Decide whether collecting configuration changes should support optional
  automatic commit and push. Require an explicit policy for those operations
  and prevent accidental publication of personal or unmanaged changes.
- [ ] Verify clean fast-forward updates, dirty and divergent checkouts,
  network and authentication failures, and synchronization from a stable
  configuration baseline. Cover preview behaviour and ensure unrelated
  target project repositories are left untouched.

### Extend v2 glob-based file selection if needed

Schema v2 initially uses explicit file mappings so that the file's strategy,
install mode and merge format are unambiguous. Existing schema v1 glob-based
packages remain supported. If maintaining many explicit v2 entries becomes a
real problem, consider a glob-based strategy syntax as a later enhancement.
Do not require this for the current feature or introduce a speculative syntax
before we have a concrete use case.

## Resuming work

1. Read [repository guidance](../AGENTS.md), applicable project instructions and [Development and testing](Development.md).
2. Check the branch, HEAD, working tree and staged and unstaged diffs. Check relevant configuration fixtures if needed. Preserve existing work. Do not commit or push without explicit authorization.
3. Compare the actual code and tests with this checkpoint. If they differ, reconcile the discrepancy before relying on the recorded status. A clean checkout alone does not establish that local fixes landed.
4. Resume the next action in the current checkpoint. At the end of each work session, update this file using the checklist at the bottom.

A developer may also maintain a separate private handover with personal or
cross-project context. Follow applicable personal instructions for discovering
and maintaining such a document if authorized. This public project tracker
must remain independently useful to contributors and contain only shareable
project knowledge. Never transfer private context into it without explicit
authorization. Private tracking conventions can be supplied through local
configuration instructions without replacing a project's existing AGENTS.md.

## End-of-session checklist

- Update the checkpoint, actual branch and short commit references, pending files and next concrete action. Distinguish committed, local and proposed work.
- Mark only verified tasks complete. Record unresolved defects, decisions and relevant test names so the next session can reproduce them.
- Record checks run, pass/fail/skip counts, skip reasons, analyzer findings and environmental limitations. Use focused verification during iteration and broader coverage at meaningful checkpoints.
- Review the actual diff, remove temporary diagnostics and confirm no unintended changes remain. Keep this file free of personal paths, account names and private repository URLs.
