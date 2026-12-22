# Mutation gate — diff-scoped surviving-mutant check (SPEC-120)

Coverage proves a line ran, not that a test asserts anything about it. The Phase 3 gate corrupts each changed line and checks that a test fails.

## When the gate runs

- `DIFF_RISK` `low` / `medium` / `high` → runs. `prose` / `trivial` / `generated` → **skipped**, recorded `mutation_gate: not-run`.
- Any diff touching a `.sge/test-map.yml` `driver_boundary_paths` file → always runs, whatever the tier.

## Running it

```bash
node scripts/mutation-diff-gate.mjs --base origin/main --head HEAD \
  --mode "$TEST_MAP_MODE" [--override-trailer "$OVERRIDE_TRAILER"] --out mutation-gate-result.json
```

It prints `{status, score, counted, findings[], overrideApplied, changedFiles, mutatableFiles}`. Copy `status`/`score`/`findings` into the verdict block and Phase 5; `packages/mutation-collector`'s `parseMutationReport` has already parsed the engine report, so never hand-parse it.

- It mutates only the diff's changed files, in the dirs the repo lists under `.sge/test-map.yml` `mutatable_dirs`. Each dir needs `@stryker-mutator/core`, `@stryker-mutator/vitest-runner` and its own `vitest.config.ts` (TS/JS only).
- No mutatable file in the diff, or no valid in-diff mutant → `mutation_gate: not-applicable`.
- No `mutatable_dirs`, or no engine report → `mutation_gate: not-run`. Never fabricate a result.
- A malformed declaration (glob, scalar, parent-relative path) is an error, not a silent skip.

## Finding shape and severity

A **surviving mutant on a changed line** folds into Phase 5 as `major` (advisory under `.sge/test-map.yml` `mode: advisory`):

```json
{"severity": "major", "category": "test-fidelity", "finding": "surviving mutant on changed line <file>:<line> — test executes but does not assert"}
```

**Escape hatch:** a commit carrying `SGE-Override: MUTATION; <≥10-char reason>` passes with an audit log, for a provably equivalent mutant.

## When no engine is reachable — the manual fallback (issue #2511)

**`mutation_gate: not-run` is not a pass.** It records that nothing was checked, and it is the default outside the sge repo, whose plugin does not ship the script. The verdict must say whether the engine or the manual check produced the score.

**Required when** the diff touches a guard, gate, error path or security control and the gate recorded `not-run` or `not-applicable`. Apply these moves to exactly what the test claims to protect:

| Move | What it corrupts |
|---|---|
| **Gut** | replace a message/payload the consumer reads with a placeholder |
| **Invert** | flip the condition the guard turns on |
| **Drop the discriminator** | remove the field/code that distinguishes one case from another |
| **Neutralise** | make the guard a no-op for the duration of the check |

1. **Assert the anchor was found** (`assert old in s`): a mutation that silently no-ops is indistinguishable from a killed mutant.
2. **Confirm the suite fails, and that the failure names the right thing.** Read the assertion message, not just the exit code.
3. **A green run is inconclusive until the mutation is confirmed present** (issue #2507). Check `git diff` for the hunk, or that the mutated path is reached, before concluding the tests are weak.
4. **Restore via `git checkout -- <path>` and verify `git status` is clean**, then confirm green. Never commit a mutation.

**Corollary — assert on the published surface.** A field a serialiser, classifier or DTO boundary discards is not what the consumer reads; assert on what the auditor, caller or log line actually receives.

A surviving mutant found manually has the same finding shape and severity.
