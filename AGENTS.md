# DeveloperEnvironment agent guidance

- Read [Development and testing](Docs/Development.md) for the repository's requirements, build procedures and verification commands.
- Read [Project tracking](Docs/Tracking.md) before continuing roadmap work. It records the current implementation stage, agreed architectural decisions and outstanding work.
- Follow applicable repository instructions and preserve the established project conventions.

## Verification delegation

- The primary agent owns implementation and verification planning, not verification execution. Read [.github/agent-workflow/workflow.md](.github/agent-workflow/workflow.md) before executing any requested check.
- Delegate the complete set of requested verification checks to one custom `tester` agent before any such command is executed. This includes prerequisite/tool discovery, version and executable-launch checks, sandbox/exit-code diagnostics, build/test/static-analysis checks and `git diff --check`. Do not perform preliminary checks or retries in the primary agent, even while reading guidance or waiting for the Tester. Reading files and repository state to plan or implement changes is still the primary's responsibility.
- Use the existing incremental verification policy in CONTRIBUTING.md and Docs/Development.md. Supply only the needed checks, wait for the concise report and do not repeat successful checks with unchanged inputs.
- The Tester follows its [role and report contract](.github/agent-workflow/roles/tester.md), runs only assigned checks (including required tool discovery and approval requests) and must not delegate further or modify source or tests. If the role, requested model, tool or approval is unavailable, report the limitation; the primary must not take over execution without explicit user authorization.
