# Authoring-time pre-check (shift the gate left)

The full audit runs during a triage sweep — long after an issue is written. To
score an issue's four build-ready gates **the moment it is authored** (not only
during a sweep), run the dependency-free pre-check over its body. `$SGE_ROOT`
below is resolved via the bootstrap `_sge_root()` function — the copy-verbatim
source of truth is `scripts/resolve-sge-root.sh`'s header comment; never a bare
`${CLAUDE_PLUGIN_ROOT}`, which is empty whenever unset:

```bash
gh issue view 256 --json body --jq .body | node "$SGE_ROOT/skills/lib/build-ready-prescorer.mjs"
node "$SGE_ROOT/skills/lib/build-ready-prescorer.mjs" --body "<draft body>" --json   # structured
```

It names **which** gate failed and why — `criteria` (2A), `scope` (2B, the
out-of-scope section that keeps a PR diff tight), `dependencies` (2D), `decisions`
(2C) — mapped to the `Task` issue form (SGE source repo: `.github/ISSUE_TEMPLATE/task.yml`)'s
structured sections. It is a fast heuristic that reads only the body: it does
**not** run the governance pass (Step 2G) or the sizing heuristic
([`issue-prescorer.mjs`](../../lib/issue-prescorer.mjs)), and it **advises — it never
blocks issue creation** (exit 0 on either verdict; blank issues stay enabled). A
`NOT_READY` here means the same author who has the context can fix the gap before
the sweep ever sees it; a clean issue produces one quiet `READY` line. The
authoritative gate is still the skill's full Step 2 run at dispatch time.

## Shortlist a backlog

Run the batch helper from the root of the SGE source checkout.

```bash
gh api --method GET search/issues -f 'q=org:ORG is:issue is:open' -F per_page=100 --paginate --slurp \
  | node scripts/build-ready-batch.mjs --limit 16
```

Reconcile each repo's shortlist with `scripts/reconcile-worklist.mjs`, then
run the full audit on the remaining work. Check `partialUnchecked` and open PR
overlap before claiming a lane. Issues without decision advisories rank first,
then the smallest issues within each group. Decision prose is an advisory for
the auditor. An existing routing or dispatch label, an assignment, a body gap,
or a large size excludes an issue from the shortlist.

The JSON report includes counts for the whole search. Use `--details` to list
excluded issues and their reasons. The report omits issue bodies and makes no
changes. Use a repo query and `--dispatch-label NAME` for a repo with a custom
label. If Search reports incomplete results or more than 1,000 matches, split
the query by repository or date range and rerun it.
