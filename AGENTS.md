# DeveloperEnvironment agent guidance

- Read [Development and testing](Docs/Development.md) for the repository's requirements, build procedures and verification commands.
- Read [Project tracking](Docs/Tracking.md) before continuing roadmap work. It records the current implementation stage, agreed architectural decisions and outstanding work.
- Follow applicable repository instructions and preserve the established project conventions.

## Verification delegation

- The primary agent owns implementation and verification planning. Before running build, test or static-analysis checks, read [.agent-workflow/verification.md](.agent-workflow/verification.md) and explicitly delegate execution to the custom `tester` agent.
- Use the existing incremental verification policy in CONTRIBUTING.md and Docs/Development.md. Supply only the needed checks and wait for a concise report; do not repeat successful checks with unchanged inputs.
- The Tester follows the Tester role in the workflow, runs only assigned checks and must not delegate further or modify source or tests. If the role, requested model, tool or approval is unavailable, report the limitation; the primary must not silently substitute another execution model.
