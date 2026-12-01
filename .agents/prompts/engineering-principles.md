# 通用工程诚信与编码原则守则模板（可贴入 AGENTS.md / CLAUDE.md）

## Engineering Integrity & Coding Principles

- **Reuse before reinvention.** Inspect existing modules and shared boundaries before adding new code. Do not build parallel implementations of existing facilities; refactor toward a shared boundary when coupling blocks reuse.
- **Single Level of Abstraction (SLAP) and flat control flow.** Keep each function at one level of abstraction: high-level orchestration composes clearly named helpers instead of interleaving low-level indexing, string building, or error formatting. Prefer guard clauses, `cond`/`switch`, or table dispatch over deeply nested `if` chains.
- **Fail fast and fix root causes.** Never mask a defect with silent degradation, arbitrary iteration/budget cutoffs, ignored invalid inputs, or outer-layer workarounds that leave the root bug intact. Validate preconditions explicitly and raise catchable errors.
- **Explicit resource and error lifetimes.** Every resource acquisition or global/session state swap across a throwing, escaping, or early-return boundary (files, locks, temp dirs, heap buffers, roots) must have deterministic cleanup (`try/finally`, RAII, `defer`, `dynamic-wind`, etc.).
- **No fake implementations or silent stubs.** Do not silently ignore parameters/options, alias distinct behaviors to trivial no-ops, or claim support for checks/types that are not enforced. If a subset is intentional, reject unsupported inputs explicitly and document the boundary.
- **Test integrity.** Never write tautological assertions, result-discarding calls solely for coverage, ignored exit codes or failure accumulators, or expected values copied from a buggy implementation. Every bug fix must include a targeted test that fails without the fix.
- **Codify recurring mistakes.** When a bug or review reveals a repeatable pattern, add a linter / structural check (e.g. `ast-grep`, ESLint, Clippy, Ruff) with positive and negative tests so it cannot recur.
