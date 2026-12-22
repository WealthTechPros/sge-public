# Behavioural verification tier — control-bearing changes (issue #2211)

Reading a diff does not verify it when the diff IS a control: run it and try to defeat it.

```bash
CONTROL_BEARING=$(rl_diff_control_bearing "$PR")   # 1|0; --since "$LAST_SHA" on a quick re-review
```

**What fires it.** One modified, removed or renamed file on the control-path list (an **existing** gate, check or audit script), whatever else is in the diff. These never fire it alone: a **new** file, a **test** path (`tests/`, `__tests__/`, `fixtures/`, `*.test.*`, `*.spec.*`, `*_test.py|go|sh`, `test_*.py`, `*.bats`), markdown, or a workflow proven **test/lint-only** ([`review-tier.md`](review-tier.md)). A rename counts both names.

**What it does.** Regardless of `DIFF_RISK`, dispatch `/sge:qa-audit "$PR" --adversarial` **in addition to** the normal review, never instead of it.

### Dispatch once, in the background (sge#2980)

- **Use the `Agent` tool, never the Skill tool** (that runs in the foreground and loses the arguments): `Agent(subagent_type: "general-purpose", run_in_background: true, description: "Adversarial QA <owner/repo>#<PR>", prompt: ...)`, **in the same message** as the Phase 2 lanes. The prompt names `owner/repo`, PR number and head SHA literally and says: read `$SGE_ROOT/skills/qa-audit/SKILL.md` and its `references/adversarial-mode.md`, and run that procedure for this PR in `--adversarial` mode.
- **At most once per review.** The "silence = failure, re-dispatch" rule does **not** apply to this lane. If it fails, returns no report, or is still running at the soft deadline, record `not_completed: adversarial_qa` and do not re-run it.

### First-pass dispatch for application controls (sge#3707)

`rl_diff_control_bearing` returns 0 for an application diff that changes a control: **auth**, **tenant** isolation or scoping, an **approval** or other state-transition guard, **retention**, or **deletion**. When you judge that a diff changes one of these, set `CONTROL_BEARING=1` yourself, whether or not a report already exists.

A report is current adversarial evidence only when `rl_qa_evidence` returns it for the head SHA **and** it has a `Detection Surface` section and a `Negative Control` line; the marker and verdict block are shared with standard reports and do not prove the mode. With no such report, dispatch `/sge:qa-audit --adversarial` in the **first pass**, as above. Phase 4.3a re-reads the report itself (`rl_qa_evidence "$PR"` for the head SHA) after the run returns or is cut off; an earlier read never decides the gate.

Never request changes asking the author to produce the missing report: the reviewer runs it. The 4.3a BLOCKER still applies when the run fails, returns no report or times out (`not_completed: adversarial_qa`).

**Not skipped at T0.** `CONTROL_BEARING=1` overrides the `governance_tier: T0` caps for the dispatch and the 4.3a gate ([`tier-scaling.md`](tier-scaling.md)).

### Phase 4.3a — adversarial evidence is mandatory

For `CONTROL_BEARING=1`, `qa_evidence: none` or `stale@*`, or a current report that is not adversarial, is a **BLOCKER**: `{severity:"blocker", category:"security", finding:"control-bearing change with no current adversarial evidence — reading the diff does not verify the control still works"}`.

The report must show its **negative control**: at least one constructed bypass or violation that the change caught. If every attempted bypass succeeded, that is itself the finding: REQUEST_CHANGES, however clean the rest of the review is.

Record `control_bearing: true | false` in the verdict block.
