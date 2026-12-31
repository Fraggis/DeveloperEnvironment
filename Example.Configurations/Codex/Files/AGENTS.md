## VS Code instruction-file compatibility

When working in a project:

1. Identify the project root (normally the Git repository root).
2. Check whether the project root contains `.github/instructions/`.
3. If that directory does not exist, do nothing further for this section.
4. If it exists, discover and read its `*.instructions.md` files.
5. Read each file's YAML front matter and instruction body.
6. Interpret its `applyTo` property using VS Code-style glob semantics, with paths relative to the project root.
7. Apply the instruction body to files matching its `applyTo` pattern.
8. Apply all matching instruction files together when patterns overlap. A general instruction and a more specific instruction may both apply.
9. Re-evaluate applicable instructions when working on different files.
10. Treat these files as additional project guidance. Do not replace, ignore, or modify existing `AGENTS.md` instructions.
11. Do not create, modify, or remove `AGENTS.md` or `AGENTS.override.md` files as part of this discovery process.
12. If an instruction file has missing or invalid front matter, or its matching behaviour is ambiguous, report that rather than silently assuming it was applied.
13. Do not claim an instruction was applied unless you actually read and followed it.
