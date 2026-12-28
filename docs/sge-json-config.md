# `.claude/sge.json` — per-repo SGE configuration

SGE ships with neutral defaults. Anything that names a specific organisation's
people, bots, hosts or tooling is a **config value**, not plugin text: set it in
the repo's own `.claude/sge.json` (committed on the default branch), or override
it per host or session with the matching environment variable. The environment
variable always wins over the file. (SPEC-130.)

```json
{
  "gateOwner": "pod",
  "agentBotLogin": "acme-agent[bot]",
  "decisionOwner": "Jane Doe",
  "secretsStore": "Vault",
  "podsRegistry": "~/.acme/pods/pods.json",
  "specIdPrefixes": ["MCP"]
}
```

## Keys

| Key | Env override | Default (neutral) | What it does |
|-----|--------------|-------------------|--------------|
| `gateOwner` | `SGE_GATE_OWNER` | unset (self-drive) | `pod` hands the `pr-reviewed` gate to a review pod or daemon. See `/sge:sge-implement`'s pod-gate mode. |
| `agentBotLogin` | `SGE_AGENT_BOT_LOGIN` | none | The GitHub App login your agents author PRs and comments as (for example `acme-agent[bot]`). An App has repo association `NONE`, so the shared PR claim protocol trusts its claims only when it is named here. With no value, no extra App is trusted. Only a comment whose author account type is `Bot` matches. Read by `skills/pr-review/pr-labels.sh` from the base repository's default branch only, fetched through the GitHub API each time it is needed: never from the working tree, a fork remote or a local ref that may be stale, so a PR cannot trust its own author and a removed login stops being trusted at once. |
| `decisionOwner` | — | "the repo owner" | The person skills name when a decision needs an owner (for example in a `needs-decision` rationale). Prose only; not a build-approval role. |
| `secretsStore` | — | "your secrets manager" | The name of the secrets manager that injects tokens into the environment. SGE never reads secrets from a file or a store directly; skills only name the store when they tell you a token is missing. |
| `podsRegistry` | `SGE_PODS_REGISTRY` | `~/.sge/pods/pods.json` | The fleet pod registry: `pods[]` entries with `type: "review-daemon"` mark repos a review daemon covers, so `hooks/pr-created.sh` does not race it with a session-local review. A leading `~/` means `$HOME`. |
| `reviewerStatus` | `SGE_REVIEWER_STATUS` | none (always defer) | The issue where PR Warden posts its rolling status, as `owner/repo#N`. When a PR is made ready and that status says paused, or is over 15 minutes old, `hooks/pr-created.sh` tells the session to review the PR itself, on the standard model. An unreadable status defers to PR Warden. |
| `specIdPrefixes` | `SGE_SPEC_ID_PREFIXES` (comma or space separated) | none (`SPEC`, `SGD` and `SGE` only) | Extra spec-id prefixes the governance record accepts as `matchedSpec`, for a repo whose specs are numbered under its own prefix (for example `MCP` for `MCP-001`). `SPEC`, `SGD` and `SGE` are always accepted; each entry is 1-16 uppercase letters or digits starting with a letter, and any other entry is ignored. Read by `scripts/governance-record.sh` and the SPEC-128 governance-record gate (`.github/scripts/check-enforcement-profile.sh`, including its spec-first match, where a file such as `docs/specs/mcp-007-x.md` then counts as a spec; a named spec is matched by number, as for the built-in prefixes) from the default branch: the writer reads `origin/HEAD` (this checkout's copy only when there is no `origin/HEAD`), and the gate reads the pull request's base branch, never the PR's own copy, so a PR cannot widen what its own gate accepts. The `Spec:` commit-trailer check reads it the same way (sge#3466): `require-commit-trailer.yml` (and its squash fallback) at the PR's base sha, and the agent push guard (`hooks/git-policy-guard.sh` R7) and the `commit-msg` hooks at `origin/HEAD`, never the branch's own copy, so `Spec: MCP-001` is accepted once the default branch configures `MCP`. The env override is trusted host configuration, like the gate's other `SGE_*` inputs. (sge#3458) |

## Where the values come from

- **The file.** Scripts read `.claude/sge.json` from the root of the git repo
  they run in (`git rev-parse --show-toplevel`, else the current directory).
  `agentBotLogin` is the exception: it is read from the base
  repository's default branch through the GitHub API at read time, so a branch
  cannot make its own author a trusted claimant.
  `specIdPrefixes` is read from the default branch too (the base branch in
  CI), through git.
- **The environment.** Every key with an env override can be set per host, for
  example in the service unit of a review daemon that covers many repos. Set
  the variable to an empty string to force the neutral default.

## Publisher values never ship

There is no mandatory build-intake gate or approver configuration. Legacy
`intakeApprovers` / `intakeApproverTeam` keys have no effect and may be removed.
`/sge:issue-intake` is optional readiness analysis, not authorisation. PR review,
governance classification and separate operational approvals remain in place.

The public distribution is linted at publish time
(`.github/scripts/public-hooks.sh brand-lint` against
`.github/scripts/publish-brand-denylist.txt`). A publisher's own values for
these keys belong in its own repos' `.claude/sge.json`, never in skill text.
