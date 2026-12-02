---
applyTo: llvm/test/**/*, llvm/unittests/**/*
---

# LLVM Test Verification Policy

When implementing or modifying LLVM code, tests are part of the implementation, not merely a final sanity check. A test must demonstrate the intended behavior, and test results must be based on actual execution of the relevant, current binaries.

## 1. Test execution must be verified

- Do not claim that a test passes unless you have actually executed it.
- Do not treat the existence of a test binary or a previous successful test run as evidence that the current changes pass.
- Determine whether the relevant binaries and libraries were rebuilt after the latest source changes.
- If a test depends on a tool or library that may be stale, rebuild the relevant target before running the test.
- If rebuilding or executing a test is not possible, state that explicitly. Never imply that unexecuted tests passed.

## 2. Verify that tests exercise the intended condition

Before considering a test sufficient:

- Inspect the test fixture and understand what input it constructs.
- Verify that the constructed input actually reaches the condition described by the test.
- Check relevant binary properties when necessary, such as section sizes, RVAs, file offsets, alignment, and payload lengths.
- Do not rely solely on test names, comments, expected output, or assumptions about how a fixture generator constructs its output.
- Where practical, inspect generated artifacts with the relevant LLVM tools to confirm the fixture's properties.

A test that passes without exercising the intended condition does not provide valid regression coverage.

## 3. Report test results precisely

For each validation run, report:

- The exact test command or test suite executed.
- Whether the relevant targets were rebuilt first.
- Which binaries or libraries were rebuilt.
- The number of tests passed, failed, and skipped, when available.
- Any tests that could not be executed and why.

Distinguish clearly between:
- Executed and passed.
- Executed and failed.
- Not executed.
- Unable to execute.

## 4. Prefer focused validation

- Start with the narrowest relevant unit tests or lit tests.
- Run additional affected test suites when changes cross component boundaries.
- Do not run the entire LLVM test suite by default when focused tests provide adequate coverage.
- Identify any remaining validation that should be performed by CI or a developer before merging.

## 5. No unsupported success claims

Do not report that an implementation is fully tested, validated, or ready to merge when relevant tests remain unexecuted or when their binaries may be stale.

Be transparent about the limits of the validation performed.
