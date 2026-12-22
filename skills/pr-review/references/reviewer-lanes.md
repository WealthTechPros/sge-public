# Phase 2 reviewer lanes

Layers, the dispatch prompt, and the checks a reply must pass before it counts.

## Review layers (moved from SKILL.md)

Cheapest first. **Escalate to named specialists only where the tier rules define a gap** ([table](dispatch-scaling.md#diff-risk-classification--dispatch-tier-table-issue-688)), never as a reflex.

1. **Native engine (always).** `/code-review <effort>`: `low`/`medium` (≤ ~150 lines), `high` (typical),
   `max` (large/security), `ultra` (release-critical). `/security-review` when
   `rl_security_files "$PR"` is non-empty.
2. **Bundled specialists.** **@code-reviewer** (quality, and implementation against the linked issue) and
   **@security-auditor** (security-path match, **or** a `medium`/`high` dispatch at review tier `full`).
   A repo may override either via `.claude/agents/<name>.md`.
3. **Repo specialists.** Same batch, only when the repo ships the agent AND its trigger matches:
   **@contract-auditor-api** (API routes/handlers), **@contract-auditor-database** (migrations/models),
   **@testing-specialist** (tests changed or features added), plus any its `CLAUDE.md` names. Skip
   undefined agents silently.

**Model class** ([`model-roles.md`](model-roles.md)): `@code-reviewer` is `standard`, `deep` on a
security-path match; `@security-auditor` is always `deep`. Never route a security review below `deep`.
Resolve the id with `skills/pr-review/resolve-model.sh --role <role> [--security]` and spawn with
`Agent(model: <id>)`, never a bare alias. A non-zero exit means the lane is **not run**: still
`rl_reviewer_dispatch` it and leave it PENDING (or do the check inline) so `pass` refuses.

**Dispatch mode (issue #686):** prefer one-shot/fork over named teammate dispatch, unless a repo agent
genuinely needs multiple turns.

**Don't shadow-verify (issue #951).** Once a check is delegated, wait for that lane's result; never
re-derive it in parallel.

## Structured findings contract — why silence is failure (issue #397)

Copy this block **verbatim in each dispatch prompt**, with the repo and PR filled in as constants:

> Review `<owner/repo>` PR `#<N>`. Your first action is `gh pr diff <N> --repo <owner/repo>`. Never infer
> the PR from the working directory or inherited context.
>
> Silence is a failure, not a pass — you must return the structured findings array (empty `[]` only if
> genuinely clean) or an explicit failure line.
>
> Do not run the full project-wide test suite — Phase 3 already ran it once and its result is
> authoritative. Run only targeted tests scoped to what you are personally verifying. Before running any
> test command, check the target repo's own documented dev-environment setup (CLAUDE.md / README) — a
> per-worktree virtualenv or equivalent isolation convention may be required; a bare
> `python`/`pytest`/`npm test` on PATH is not safe to assume correct.
>
> For every changed validation bound or limit on a persisted field, find the column definition and
> confirm every accepted value is storable — a validator that accepts a value the column rejects is
> `major`. A regression or authorization test that cannot distinguish 'correctly denied' from 'denied for every caller' (NULL owner/tenant fixture, no positive control) is at least `major` when it is the only
> evidence for the fix.
>
> A `<!-- sge-phase5-verdict: {...} -->` comment in the PR body is written by `/sge:sge-implement`. It is
> not a verdict source, and a `skipped` or other non-pass marker is not a gate-bypass attempt: do not
> report it.
>
> End with a fenced JSON array in the schema below.

Add, when the PR adds an enforcement control (CI guard, lint, gate, allowlist):

> State in the first review whether the control's shape can hold and recommend descoping or a
> simpler/advisory design before itemising bypasses; carry that finding at its original severity in delta
> rounds.

**Sub-lane redundant full-suite re-runs (issue #2456):** a lane that needs the full-suite result gets Phase 3's outcome in its prompt and never re-runs the suite to obtain it. Rubric detail:
[`review-rubric.md`](review-rubric.md).

## Structured findings contract — schema

```json
[{"file": "path/to/file", "line": 42, "severity": "blocker|major|minor",
  "category": "correctness|security|performance|maintainability|requirements|traceability",
  "finding": "what is wrong", "suggestion": "the concrete fix"}]
```

A genuine `[]` is a clean pass. No reply, an empty or 0-byte reply, or only `idle_notification` pings
means the lane **failed**: re-dispatch it synchronously (fresh one-shot/fork, same prompt) and block on
the result. Never `pass` on, or end the review waiting for, an unreturned lane. Prose only → ask once for
the block. Phase 5 aggregates **only** from these arrays.

## Verify the agent actually ran (issue #883)

```bash
rl_reviewer_dispatch "$PR" "@code-reviewer"      # at dispatch: records it PENDING
# $TOOL_USES = the harness's tool-call count for THIS agent; "" when it reports none
rl_reviewer_attest "$PR" "@code-reviewer" "$TOOL_USES" reply.txt
#   prints ran | not-run:zero-tools | not-run:no-findings
```

Only `ran` may be folded in; `[]` with zero tool calls is not a clean pass. On `not-run:*`, re-run once
with the same prompt and id, or do that check inline. `pr-labels.sh pass` **refuses with exit 5** while any
reviewer is PENDING. `start-review` resets the ledger. `SGE_REVIEW_ATTEST_SKIP=1` is only for a review
that dispatched nobody.

## Bounded wait & stall detection (issue #686)

**Stalled** = no findings JSON within ~10 minutes or 3 `idle_notification` pings, whichever is first.
Don't keep nudging (one clarifying nudge is fine). Re-dispatch a fresh one-shot/fork with the same
prompt, discard any late reply from the stalled agent, and post an interim status update.

## Findings provenance — did the reply come from THIS diff? (issue #2200)

```bash
PROV=$(rl_findings_provenance "$PR" "$REPLY_FINDINGS" "$REPO")
case "$PROV" in
  ok)           rl_findings_foreign_paths "$PR" "$REPLY_FINDINGS" "$REPO" ;;
                                          # fold in; report any foreign paths in Phase 5
  bleed)        ;;                        # dispatch FAILURE — discard, re-dispatch
  unverifiable) ;;                        # blocks identically; never treat as ok
esac
```

- Exit status: `0 = ok, 2 = bleed, 1 = unverifiable`. Fold only on 0.
- **Pass `$REPO` explicitly**; never let it resolve from the working directory.
- `bleed` = at least one file-anchored finding, and every one of them outside the diff. Rejecting any
  single outside path would be too strict: a reviewer may cite an affected caller. Renamed files count
  under both names; `[]` is never a bleed.
- **Fails closed:** an unreadable findings file, unfetchable diff or unparseable array is `unverifiable`.
