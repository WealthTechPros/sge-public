# PR size, shape and pre-PR QA (sge#3706)

On 2026-11-23 three PRs took most of a day to land, each through 4–5 review rounds (#3684): they were too large, adversarial QA ran last, a stacked draft hid the diff from CodeRabbit, builders could not run the integration tests locally, and nothing was pushed until the end. These rules remove those causes. The thresholds and the stacked-draft ban were decided on 2026-11-24.

## What to measure

The measure of flow is **issues resolved**, then PRs merged.

- An issue is resolved when every acceptance criterion is met and checked where it runs (in production, if it is deployed), with the evidence on the issue. A merged PR alone does not count.
- Count folded, duplicate and not-planned issues separately. Never close or split issues to improve the number.
- Finish before starting: with more than 8 PRs waiting in a repo (or the limit its CLAUDE.md sets), finish those before new work. Top-priority issues are the exception.
- Fix review findings in the same PR. The [follow-up cap](../../lib/follow-up-cap.md) says when a finding may become an issue.
- Every PR names the issue it helps finish. Every hold names its reason and who can clear it.
- Merge PRs that edit the same files one at a time.
- Never weaken a review, security, financial or independent check to improve the measure.

## Size gate

Run it before the PR leaves draft (Phase 6), and before you push a commit that would grow the PR's scope:

```bash
bash "$SGE_ROOT/skills/sge-implement/pr-size-gate.sh" origin/main
```

It reports a PR that has:

- more than **500 changed lines** (added + deleted). Split it into PRs that can each be reviewed alone;
- code added and no test lines added;
- more than 300 test lines added, and more than two for each code line. Remove tests that repeat a behaviour;
- a change to the check itself.

The limits, what is not counted (lock files, generated files, data) and the reasons are in [`pr-limits.conf`](../pr-limits.conf). `.github/workflows/pr-limits.yml` runs the same script in CI from the base branch, so a PR cannot weaken its own check. `mode report` only warns; `mode blocking` fails the check. A base the script cannot resolve exits 2, never `ok`.

**Exception:** a person named in the workflow's `PR_LIMIT_APPROVERS` adds the `pr-limits-approved` label. The check reads who applied it, so a label from a bot, an app or anyone else does nothing. Agents never apply it: ask.

These limits are heuristics. They catch bloat; they cannot show that code is the simplest that works.

**One issue per PR once it is open.** Open a new PR rather than adding a second issue to an open one. Theme bundling (the lean flow) still applies, but only within the cap, and the bundle is chosen before the PR opens.

## Ready for review against main

Every PR targets `--base main`. **Long-lived stacked drafts are banned**: never base a PR on another PR's branch and leave it as a draft waiting for that one to merge. CodeRabbit does not review drafts, so a stacked draft's findings arrive all at once, late (one PR surfaced 14 at once when it was marked ready). If the work depends on an unmerged PR, wait for it to merge, or fold the dependency into this PR and stay under the cap.

The Phase 3 draft with `hold` (hold-first, #2509) is unchanged: it is transient, lives only for this run, and is marked ready at Phase 6.5 or 7.1.

## Push each tested fix

Push each tested fix as it lands, not one batch at the end: every green TDD cycle, and every review-finding fix, is committed and pushed straight away. Reviewers and the human can then see progress, and an interrupted run loses nothing.

## Adversarial QA before the PR

If the diff touches an **auth**, **tenant**, **approval**, **retention** or **deletion** control, run `/sge:qa-audit <pr-number> --adversarial` before marking the PR ready. Fix what it finds, then link the report comment in the PR body (`Adversarial QA: <comment URL>`). The review (`/sge:pr-review` Phase 4.3a, run by PR Warden) records a BLOCKER for a control-bearing PR without a current adversarial report, so running it first saves a full review round. This is in addition to the one pre-PR adversarial review pass in Phase 5.

## Builder environment: WSL with Docker

The default builder environment is **WSL with Docker**, so integration and Postgres tests run before push, not only in CI. On a Windows host there is no Docker and App Control blocks uv/venv, so each CI-only test loop costs 10–15 minutes. Run the repo's full suite, including its Docker-backed integration tests, in WSL before every push. If WSL or Docker is not available, say so in the PR body and name which suites ran only in CI.
