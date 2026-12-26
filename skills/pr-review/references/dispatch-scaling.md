# Phase 1–2 dispatch sizing

Risk tiers, budgets, the time cap, test scoping and investigation depth for `../SKILL.md` Phases 1–3.
Every classifier here **fails closed**: an unreadable input means the deeper review, never the cheaper one.

## Diff risk classification & dispatch tier table (issue #688)

`DIFF_RISK=$(rl_diff_risk "$PR" <bot_hot>)` (`bot_hot=1` when `BOT_FINDINGS` has a major/blocker).
`prose`, `trivial` and `generated` are checked in that order before `low`. Record `diff_risk` in the
verdict. Phase 5 pass-through takes precedence over the whole table.

| Tier | Criteria | Dispatch | `specialist_dispatch:` |
|---|---|---|---|
| **prose** | `rl_diff_prose`=1: docs only | **nothing**: Phase 2 skipped | `skipped` |
| **trivial** | `rl_diff_trivial`=1 | Layer 1 `low` only, **no specialists ever**, whatever the bot signal | `skipped` |
| **generated** | `rl_diff_generated`=1 | regenerate and byte-diff replaces the correctness lane; content-safety for published artefacts | `reduced` |
| **low** + clean bot review | ≤ ~150 **raw** lines, no security path, no bot `major`/`blocker` | **skip fresh specialist dispatch**; Layer 1 `low`/`medium`, cite the bot review | `skipped` |
| **low**, no bot review | as above | Layer 1 `low`/`medium` + **one** specialist (`@code-reviewer`) | `reduced` |
| **medium** | anything not `low` or `high` | Layer 1 `high` + both bundled specialists | `full` |
| **high risk** (auth/payments/migrations/data-isolation) | a security-sensitive path, OR > ~400 **weighted** lines, OR a bot `major`/`blocker` | Layer 1 `max`/`ultra` + both bundled + matching Layer 3, **always full regardless of bot signal** | `full` |

- **Phases 3, 4 and 5.5 run in full at every `DIFF_RISK` tier** (governance tier `T0` and review tier `light` still cap Phase 4). `prose`, `trivial` and `generated` cut review depth,
  not the merge gate: the lane still claims, posts an `sge-verdict` and moves labels.
- **Security-sensitive paths:** the one `rl_security_glob_regex` list in `review-lib.sh`
  (`rl_security_files "$PR"` prints matches) drives the risk tier, the `/security-review` trigger and
  `@security-auditor` dispatch. A match rules out `prose` and `generated`. Never downgrade a `high`
  diff on a bot review alone.
- **Weighted lines** (`rl_diff_weighted_lines "$PR"` prints `<weighted> <raw>`; `rl_diff_risk` calls it)
  leave out files matching `rl_test_doc_glob_regex`: `**/*.test.ts`, `**/*.spec.ts`, `**/__tests__/**`,
  `**/*.feature`, `**/steps/**`, `docs/**`. Only the > ~400 leg uses them. A failed read gives
  `weighted == raw`.

## Bot-signal detection (issues #688, #884)

Run it only after the Stage 0 short-circuits, delta and pass-through checks: it only sizes Phase 2.
`rl_bot_signal` needs a bot login match AND `.user.type == "Bot"`, and drops quota or refusal stubs
("unable to review", "rate limit"): those are zero opinions, not a clean pass. Normalise each hit to the
findings shape, `minor` by default and `major`/`blocker` only for a concrete bug or vulnerability claim.
`BOT_FINDINGS: []` is normal and blocks nothing.

## `prose` tier (issue #2215)

`rl_diff_prose "$PR"` returns `1` only when **every** changed file is `.md` or `.mdx` (case-sensitive;
**not `.txt`**, which is used for CI control lists and dependency pins) **and none** matches the
denylist, case-insensitively and at any path segment:

- `**/skills/**`, `**/agents/**`, `**/.claude/**`: prose that is behaviour
- `**/.github/**`: anything CI consumes
- `**/docs/specs/**`, `**/docs/decisions/**`: governance artefacts
- `**/CLAUDE.md`, `**/AGENTS.md`: agent instructions
- anything matching `rl_security_glob_regex`

One non-allowlisted or denylisted file returns the whole PR to normal tiering. A rename counts as a
change to both paths (`previous_filename`). Any error returns `0`.

## `trivial` tier (issue #973)

`rl_diff_trivial "$PR"` returns `1` only for one of:

1. **Whitespace-only:** `git diff -w -b` between base and head, over the PR's files, is empty.
2. **One lockfile:** exactly one changed file, matching `rl_lockfile_glob_regex` (`package-lock.json`,
   `yarn.lock`, `pnpm-lock.yaml`, `Gemfile.lock`, `poetry.lock`, `Cargo.lock`, `go.sum`,
   `composer.lock`), and at least one check on the head has reported `SUCCESS`.

## `generated` tier (issue #1757)

`rl_diff_generated "$PR"` returns `1` only when **every** changed file is declared in
`.sge/generated-artefacts.tsv` (`<artefact-path>\t<generator-command>\t<published 0|1>`), read from the
PR's **base sha, never the head**, and the PR targets the default branch. A PR cannot declare its own
files. It returns `0` on any error, a missing manifest, an empty diff, an undeclared file, a security
path, or a CWD that is not a clone with the base sha reachable.

1. **Reproduce, don't line-read.** For each artefact get the command and flag with
   `rl_generated_manifest_lookup "$PR" <path>` (never hand-parse the TSV), run it and byte-compare,
   allowing only documented line-ending normalisation. A match replaces the `@code-reviewer` lane. A
   **mismatch is a blocker** and the diff falls back to the full normal-tier review.
2. **Content safety is never skipped for `published=1`:** run `/security-review` + `@security-auditor`
   on the artefact content (redaction, PII, secrets, exfiltration).
3. **A diff that also touches the generator** is not `generated`; it is reviewed at its normal tier.

## Per-tier budget (issues #688, #888)

Wall-clock / tokens / ~tool-calls: **trivial** 2min/15k/5 · **generated** 4min/25k/12 · **low**
5min/50k/15 · **medium** 10min/150k/40 · **high** 20min/400k/80.

**On exhaustion:** stop waiting on outstanding lanes (never extend silently), report partial results,
explain the gate decision, and record `budget_exceeded: true`, `partial: true`. A budget-exhausted
high-risk review is **never** promoted on missing lanes: `pr-labels.sh fail`, unless the lanes that
returned clear every Phase 4 requirement on their own.

## Hard time cap (sge#2980, SPEC-090 §2.1)

A PR Warden review is killed at **600 s for `light`/`standard`, 900 s for `full`**. Its system prompt
names the deadline (UTC) and a soft deadline 150 s earlier.

- **Start every required lane at once (sge#2987)**, in the background and in parallel:
  `security_auditor` on a security path, `adversarial_qa` on a control-bearing diff, the Phase 3
  quality gates, and the specialists on `full`. Never skip or defer a lane because the cap might be
  reached.
- **Read the clock before claiming a timeout** (`date -u +%FT%TZ`). Only at or past the soft deadline,
  stop waiting and post the verdict from the lanes that finished. A lane never dispatched has not timed
  out: dispatch it. The daemon rejects an early time-cap claim and re-dispatches once.
- **List every unfinished lane** as `not_completed: <lane>, <lane>` (`code_review`, `security_auditor`,
  `adversarial_qa`, `quality_gates`, or a specialist's name) and in the summary as **not completed
  (timed out)**; `not_completed: none` when all finished. It never counts as a pass or a `[]`.
- **A required lane that could not finish or run makes the verdict `incomplete`** (never `fail` or
  `pass`), with the reason, e.g. `timed out: <lane> did not finish within the <cap> s review cap`, or
  the check the sandbox cannot execute and why. Post it as a plain COMMENT (`rl_post_verdict` refuses
  it as APPROVE or REQUEST_CHANGES), do not run `pr-labels.sh pass` or `fail`, and end with
  `pr-labels.sh release-review`. The daemon never retries a time-out: it quarantines the PR until a
  new commit. Other reasons get one retry where it can succeed, then a person.
- A genuine finding in a lane that did run still makes the verdict `fail`.
- An unfinished **optional** lane is listed and sets `budget_exceeded: true`, `partial: true`; it does
  not fail the review.
- A run killed at the hard cap posts nothing; the daemon releases the claim and counts the timeout
  toward quarantine, except during a GitHub outage
  ([`outage-aware-dispatch.md`](../../review-daemon/references/outage-aware-dispatch.md)).

## Test-scoping convention for CLAUDE.md (issue #2267)

A repo MAY declare which tests cover which paths, one marker per line in its `CLAUDE.md`:

```markdown
<!-- test-scope: skills/pr-review/ -> skills/tests/pr-review-*.test.sh -->
```

**CI is the full suite (sge#3882).** Where CI runs the tests, never run the whole suite in a review:
run the tests of the area the diff touches (the `test-scope:` globs that match, else the tests beside or
named for the changed files), and read the CI run for the rest. CI counts only if it is green on the
exact head, every shard ran (none skipped) and its log shows the tests ran. Red is `fail`; missing,
skipped, still running or unclear is `quality_gates: not-run` and an `incomplete` verdict. A PR that
changes a workflow or test selection: read that change and check CI still runs the tests; a narrowed,
skipped or weakened run is a finding. Record `quality_gates_scope: scoped # full suite from CI: <link>`.

**Markdown-only exception.** A suite skipped by its own rules does not count as missing, and is not a
finding, when **all** of these hold. Otherwise the paragraph above applies unchanged.

- Every file in the whole PR, not only the delta, is a regular `.md` file (no symlink or submodule),
  both names of a rename included.
- The suite's own workflow ran on the exact head, and its scope step or path rules chose to skip because
  of which files changed. Read the workflow and the run to confirm it. A skip decided by a title, label,
  draft state or commit message, or because a job it needs failed or was cancelled, does not count.
- Every job of the suite concluded success, skipped or neutral. Cancelled, failed, still running, no run
  at all or an unclear reason: no exception. A red suite is still `fail`.
- The PR changes no workflow and nothing that decides which tests run.
- No test reads a changed file, or that test ran and passed in CI on this head; and nothing runs one as
  code. Skills, prompts and fixtures are often tested: search before relying on this.

Only the test suite is excused. Read the whole change; every other gate still applies, and the
client-data and security checks must be green. Record `quality_gates: pass` with
`quality_gates_scope: scoped # suite skipped by its own rules, Markdown-only PR: <run link>`, and say in
the Quality Gates section that the suite was skipped, never that it passed.

**Only where no CI workflow runs the tests**, follow these steps:

1. Grep `CLAUDE.md` for `test-scope:` lines. **No markers at all** → step 3 (full-suite path).
2. Match each changed file to the prefixes, union the covering globs and expand them against the tree.
   Run the scoped set only if **all** hold: (a) every changed file matched a declared prefix; (b) the
   unioned glob expansion is **non-empty** — an empty expansion is treated identically to "unmatched";
   (c) no changed file under a matched prefix is outside every one of that prefix's declared globs (a
   matched-but-incomplete row is treated as unmatched, not scoped). Record
   `quality_gates_scope: scoped`. Otherwise go to step 3.
3. **Full-suite path.** If `CLAUDE.md` documents a full-suite command, run it exactly as written and
   record `quality_gates_scope: full`. If it does not, do **not** brute-force every test file: discover
   the suite's own convention (one test glob, a `run-tests.sh`), bound the run to that, and record
   `quality_gates: not-run`, `quality_gates_scope: undeclared` and the reason. Never silently
   substitute a full-repo loop for a documented command that doesn't exist.

Without a CI suite, any ambiguity resolves to running more, never less. Scoping changes how much of the
suite Phase 3 covers, never whether tests run, at every tier.

## Investigation depth & pragmatism guardrails (issue #888)

`DIFF_RISK` sets the **investigation-depth (effort) tier up front**, before any Phase 2 spend. Default
(`low`/`medium`): **fewer, high-confidence findings scoped to the diff**. Reserve **deep multi-source
verification only** for `high`-risk PRs: security-sensitive paths, a live or regulated data store, a
"production-sensitive" marker, or a PR-body claim with no accompanying test. `high` always gets the full
deep pass.

- **Trust the PR's own tests first.** Read them once and judge them sound: a claim they mechanically
  prove needs no re-derivation. Go to vendor or upstream source **only** when no test in the PR covers
  the claim.
- **Never re-run the repo-wide test suite yourself (issue #2456).** CI runs it and that result is
  authoritative (a repo with no CI suite: Phase 3 runs it once). This holds at **every** tier, including `high`. To confirm one behaviour, run only the *targeted* test for it (`pytest path/to/test_x.py::test_y`).
- **Check the repo's documented dev-environment setup before any test command** and follow it exactly;
  a shared interpreter can import another worktree's code. If none is documented, say so. See
  [`troubleshooting.md`](troubleshooting.md#dispatched-lanes-redundantly-re-running-the-full-project-test-suite-issue-2456).
- **Put the guard wording in every dispatch prompt:**
  [copy-ready block](reviewer-lanes.md#structured-findings-contract--why-silence-is-failure-issue-397).
- **Scope every grep/search to the diff's surface by default**: the files touched by the diff plus directly linked docs and issues.
  Always exclude vendored dependency trees (`node_modules`, `venv`/`site-packages`, `vendor`).
- **Read targeted excerpts, not files end-to-end** (Read offset/limit, `git diff` hunks).
- **Windows/git-bash:** raw `git` args containing `:` (`git show <ref>:<path>`) need the
  `MSYS_NO_PATHCONV=1` prefix ([`gh-repo`](../../gh-repo/SKILL.md)).
