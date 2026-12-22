# Review tier — risk-tiered review depth (sge#2776)

A script picks review **depth** from the diff, never the LLM. Depth only: a `light` PASS still claims the gate, posts a real `sge-verdict` and promotes through `pr-labels.sh pass`, and every human gate still applies. No PR skips review. The recorded tier is always the **whole PR's**; a delta re-review takes its depth from `review-tier.sh delta` ([`mode-selection.md`](mode-selection.md#quick-re-review-after-a-fix-sge2980)).

## Computing it

**Required**, once `DIFF_RISK` is known and before Phase 2:

```bash
ARG_TIER=$(printf '%s\n' " $ARGUMENTS " | sed -nE 's/.* --review-tier (light|standard|full) .*/\1/p')
RT=$("$SGE_ROOT/skills/pr-review/review-tier.sh" pr "$PR" --floor "${ARG_TIER:-light}" --risk "$DIFF_RISK")
REVIEW_TIER=${RT%%$'\t'*}; REVIEW_TIER_REASON=${RT#*$'\t'}
```

- `--review-tier` (the daemon's classification) is a **floor**: the higher of it and the re-derived tier wins. A `high` `DIFF_RISK` floors the tier at `standard`.
- Tiers **escalate, never de-escalate, on uncertainty**. `full`: an unreadable or truncated file list (3000-file cap), a non-object file record, unreadable PR metadata, an unreadable, malformed or over-256 KiB repo config, or a changed path with a control or non-ASCII character. An unknown path is `standard`. An unreadable or truncated head tree, or a head that moved during the read, means nothing is `light`.

## Rules (all changed paths; renames count both names, deletions count too)

| Tier | When |
|---|---|
| **full** | any path on the full list (except a workflow proven test/lint-only, below): `.github/**`, `.githooks/**`, `hooks/**`, `.sge/**`, `CODEOWNERS`, `.gitattributes`, infra/IaC (`infra/`, `iac/`, `*.tf`, `*.bicep`, `Pulumi*.yaml`), Docker, `migrations/`, `middleware/`, anything named `*auth*`/`*security*`/`*secret*`/`*credential*`/`*crypto*`/`*password*`, key material, `.env*` — or any input unreadable |
| **light** | every path is on the light **allowlist**: a regular file (mode `100644`/`100755`, never a symlink) that is a doc (`*.md`, `*.markdown`, `*.rst`, `*.adoc`; **not** `*.mdx`) at the **top level** or under **`docs/`**, or a **`README.md`** anywhere, and not on the standard list; or a **version-only** edit to `.claude-plugin/*.json` / `marketplace.json` (changed lines pair one for one, identical but for the version value, each with exactly one `"version"` key at the manifest's own level). **Who authored the PR never matters**: a dependency-bot bump is `standard` |
| **standard** | everything else, including skill/agent prompts at any depth (`**/skills/**`, `**/prompts/**`, `**/.cursor/**`, `agents/**`, `commands/**`, `.claude/**`, `CLAUDE*.md`, `AGENTS*.md`, `AGENT.md`, `GEMINI*.md`, `CONVENTIONS.md`, `WARP.md`, `.agents/**`, `.windsurf/**`, `.clinerules`, `.kiro/**`, `.roo/**`, `.junie/**`, `.openhands/**`, `.amazonq/**`, `.continue/**`), governance docs (`docs/specs/**`, `docs/decisions/**`) and session context (`docs/sge-digest*.md`, `docs/sge/**`, `docs/schemas/**`), which are never light |

`author`/`authors`/`authored`/`authoring`/`authorship` do not match `*auth*`; `authority`, `authorization` and `authorise` do. Comment- or whitespace-only diffs are `standard`.

**Per-repo extension** — `.sge/review-tier.yml`, read from the repo's **default branch** (never the PR's base ref) and itself on the full list. Only an HTTP 404 means "no config"; any other read failure is `full`. Malformed (`full`) means any byte other than printable ASCII and tab, a near-miss key (indented, quoted, other case or separator), an inline `[...]` list, an empty item or an unbalanced quote. `#` starts a comment only after whitespace.

```yaml
full_paths:        # escalate (e.g. trust-boundary input handling)
  - 'src/api/**'
standard_paths:    # never light
  - 'docs/runbooks/**'
light_paths:       # widen light (full and standard still win)
  - 'data/*.csv'
```

**Test/lint-only workflows are standard (sge#2980).** `review-tier.sh` (`RT_JQ_CI`; twin `review_tier.ci_test_only`) must prove it; anything unproven stays `full`. A `.github/workflows/*` record is exempt from the built-in full globs only when:

- it is `.github/workflows/<name>.yml|.yaml`, `added` or `modified` (never renamed or removed);
- `<name>` includes a test/lint word and no gate word (`gate`, `guard`, `deploy`, `release`, `merge`, `review`, `security`, `policy`, `token`, `audit`, `verify`...);
- it has a patch whose changed lines name no secret or credential, privileged trigger, write or deploy capability, self-hosted runner, network or cloud tool, `${{ }}` beyond `matrix.*`/`runner.*`, YAML anchor, or unlisted `uses:` (allowed: `actions/checkout`, `setup-*`, `cache`, `upload-`/`download-artifact`); do not loosen `permissions`; and add no `exit 0`, `|| true` or `set +e`;
- in an **edit**, no removed line names a gate or check, and no changed line touches `if:`, `on:`, `types:`, path/branch filters or `timeout-minutes`;
- an added workflow declares a top-level read-only `permissions:`.

Every other record naming the same path must pass too, and the repo's `full_paths` still apply. The same proof keeps the workflow out of `rl_diff_control_bearing`.

**Delta binding.** `review-tier.sh delta <pr> <reviewed-sha>` uses GitHub's compare of `<reviewed-sha>...<head>` (`ahead` proves ancestry). Only paths also in the PR's own diff can escalate, so a full-tier file merged in from base does not. An unreadable or truncated (300-file) compare is `full`.

## Lean depth plan (sge#2829)

Full depth runs **only on control or security paths**; every other change gets **one light pass**; a re-review covers **only the delta**. The script decides, once `REVIEW_TIER`, `CONTROL_BEARING` and the mode are known:

```bash
SEC=0; [ -n "$(rl_security_files "$PR")" ] && SEC=1
PLAN=$("$SGE_ROOT/skills/pr-review/review-tier.sh" depth "$REVIEW_TIER" \
  --control-bearing "$CONTROL_BEARING" --security "$SEC" --mode "$MODE")
# -> review=single|fanout security_auditor=0|1 adversarial_qa=0|1 scope=whole|delta
```

| Plan field | Meaning |
|---|---|
| `review=single` | ONE pass: the native `/code-review` at the dispatch-scaling effort (at `light`, the reviewer's own inline read). No Layer 2/3 fan-out. |
| `review=fanout` | the full three-layer review (`full` tier). |
| `security_auditor=1` | `@security-auditor` + `/security-review` run (always at `full`; at `light`/`standard` only on a security-path match). |
| `adversarial_qa=1` | `CONTROL_BEARING=1`: dispatch `/sge:qa-audit --adversarial` ONCE, in the background ([how](behavioral-verification-tier.md#dispatch-once-in-the-background-sge2980)); Phase 4.3a blocks without current evidence. |
| `scope=delta` | review only `LAST_SHA..HEAD_SHA` and re-check every earlier finding; tier is `DELTA_TIER`, triggers count only the new commits. |

An unknown tier is `full`; a trigger that is not exactly `0` counts as set.

## Depth per tier

| Tier | Phase 2 | Phase 4 | Model |
|---|---|---|---|
| **light** | ONE inline pass by the reviewer itself — **no subagents, no `/code-review`/`/security-review`**. Check: the change is correct, it adds no secret or credential, and no unexpected path is in the diff. Target under 2 minutes. Only when no reviewer was dispatched at all, run `pr-labels.sh pass` with `SGE_REVIEW_ATTEST_SKIP=1`; never set it after any dispatch. | 4.1–4.2 only (as `T0`) | **sonnet**, never haiku; a higher route is kept |
| **standard** | **one light pass**: the native `/code-review` at the [`dispatch-scaling.md`](dispatch-scaling.md) effort, no fan-out; `@security-auditor` and `/security-review` only when `rl_security_files "$PR"` is non-empty, adversarial QA only when `CONTROL_BEARING=1` | full | normal routing |
| **full** | full review; `@security-auditor` on a security-path match **or** any `medium`/`high` dispatch tier | full | normal routing |

Phases 3, 5.5, 6 and 8 run unchanged at every tier.

## Recording it

In the verdict block, after `specialist_dispatch`:

```
review_tier: light | standard | full
review_tier_reason: <the one-line reason review-tier.sh printed>
```

`services/review-daemon-poc/review_tier.py` is the daemon's twin; `skills/tests/review-tier.test.sh` holds the two equal. Change both together.
