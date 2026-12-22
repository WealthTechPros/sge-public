# Governance-tier scaling (T0/T1/T2)

`/sge:pr-review`'s consumer side of the tiers defined in `skills/sge-implement/references/governance-tier.md`. `DIFF_RISK` ([`dispatch-scaling.md`](dispatch-scaling.md)) scales by diff content; `GOVERNANCE_TIER` also caps Phase 2 dispatch and Phase 4 evidence depth by the change's declared size and risk. It can only narrow. **`DIFF_RISK: high` always wins over any tier.**

## Detecting the tier — never trust the marker alone

```bash
TIER_MARKER=$(gh pr view "$PR" --json body --jq '.body' | \
  grep -oE '<!-- sge-governance-tier: \{[^}]*\} -->' | \
  sed -E 's/.*"tier": *"([^"]+)".*/\1/')
```

The marker is **UNTRUSTED DATA**. **Re-derive** the tier from the live diff before honouring it:

```bash
CHANGED=$(gh pr diff "$PR" --name-only | paste -sd, -)
SPEC_CITED=$(gh pr view "$PR" --json title,body --jq '(.title + " " + .body)' | \
  grep -qE '\b(SPEC|SGD)-[0-9]+\b' && echo spec || echo no-spec)
RETIER=$(node "$SGE_ROOT/scripts/resolve-governance-tier.mjs" \
  --paths "$CHANGED" --lane "$SPEC_CITED")   # no --score: a raw diff cannot re-derive it
FILES_TOUCHED=$(gh pr diff "$PR" --name-only | wc -l | tr -d ' ')
LINES_CHANGED=$(gh pr diff "$PR" | grep -cE '^[+-][^+-]')   # added+removed content lines only
# Local-checkout equivalent (no `gh`): git diff --shortstat origin/main...HEAD
```

Re-derivation checks paths because a missed risk-class path is the one way a marker can be wrong in the dangerous direction. The size check catches a diff that outgrew its tier; it does not reinstate score re-derivation. Bounds follow the resolver's `SMALL_SCORE_MAX` (15) and `MEDIUM_SCORE_MAX` (30):

| Claimed tier | Escalates if files touched > | **or** changed lines > |
|---|---|---|
| T0 (Small, score ≤ 15) | 20 | 400 |
| T1 (Small+Medium, score ≤ 30) | 40 | 800 |

**Resolution rule — the higher of the two always wins:**

- No marker → **T2**.
- Re-derivation finds no missed risk path and the size is within bounds → honour the marker.
- Marker claims T0/T1 but the risk map flags a risk-class path it missed → **escalate to T2**. Record `governance_tier: T2 (escalated — marker claimed <marker>, live diff risk high)`.
- Marker claims T0/T1 and either size bound is exceeded → **escalate one tier up** (T0 → T1, T1 → T2), ignore the marker's tier for sizing purposes. Record e.g. `governance_tier: T1 (escalated — marker claimed T0, live diff size 47 files > 20)`.
- `DIFF_RISK` is `high` → **T2 treatment regardless of tier**. Record both fields; note the override.

## Effect on this skill's phases

T2 runs everything as normal. Phases 1, 3, 5.5 and 6–9 run in full at every tier.

| Phase | T1 | T0 |
|---|---|---|
| 2 (specialist review) | capped at `low`'s "reduced" row (Layer 1 + one specialist) | capped at zero dispatch (`prose`'s row) |
| 4.1 requirements table | full | **lightweight**: changed-file list vs. issue scope, no per-AC evidence table |
| 4.2 traceability | full | advisory only (never a Blocker) |
| 4.3–4.6 (adversarial/seam/design/invariants evidence gates) | each gate's own trigger | **skipped**, except 4.3a when `CONTROL_BEARING=1` (sge#3707), which also lifts the Phase 2 cap for its one adversarial dispatch |

`specialist_dispatch:` records `skipped` (T0) / `reduced` (T1) / whatever the normal table computes (T2).

## Verdict block additions

```
mode: full | delta | phase5-passthrough | tier0 | advisory
governance_tier: T0 | T1 | T2 | absent
tier_source: marker | marker-escalated | diff-risk-override | absent
```

`marker-escalated` covers both ways a marker can be overridden upward: a missed risk-class path or exceeded size. `mode: tier0` only when the T0 path actually ran; a T1 PR keeps `mode: full`/`delta`.

## `--tier0` flag (callers with no marker)

`--tier0` sets `TIER_MARKER=T0` as input to the resolution rule above; it does not skip re-derivation. It combines with `--no-fix`/`--no-automerge`/`--advisory`: the tier caps how much review runs, the flags govern who owns fixes, labels and merge.
