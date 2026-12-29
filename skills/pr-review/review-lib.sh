#!/usr/bin/env bash
# review-lib.sh — sourced helpers for /sge:pr-review (issue #820, epic #729).
#
# Mechanical parsing extracted from SKILL.md so the model never re-derives or
# re-types it per invocation (the pr-labels.sh pattern — scripts cost zero
# context): bot-reviewer signal detection (#688), diff-risk classification
# (#688), the sge-phase5-verdict marker parse (pass-through mode), and the
# cursor-paginated unresolved-review-thread query (#717, fail-closed).
#
# Usage — SOURCE it (do not execute; rl_phase5_verdict sets caller variables):
#   SGE_ROOT="$(bash ./scripts/resolve-sge-root.sh 2>/dev/null || bash "${CLAUDE_PLUGIN_ROOT}/scripts/resolve-sge-root.sh")" || exit 1
#   source "$SGE_ROOT/skills/pr-review/review-lib.sh"
#
#   rl_security_glob_regex          print the canonical security-path ERE
#   rl_security_files <pr>          changed files matching the security globs
#   rl_bot_signal <pr>              JSON: bot reviews + inline comments (#688)
#   rl_diff_risk <pr> [bot_hot]     print low|medium|high (bot_hot=1 when
#                                   BOT_FINDINGS carries a major/blocker).
#                                   The >400-line `high` leg uses the
#                                   test/doc-weighted count (#984), not raw
#                                   additions+deletions — see
#                                   rl_diff_weighted_lines.
#   rl_diff_weighted_lines <pr>     print "<weighted> <raw>" changed-line
#                                   counts (#984) — weighted subtracts lines
#                                   in test/BDD/doc files (rl_test_doc_glob_
#                                   regex) from the raw total; falls back to
#                                   raw==weighted on any fetch/parse error
#                                   (fails closed toward the raw, larger
#                                   count — never silently downgrades risk)
#   rl_test_doc_glob_regex          print the canonical test/BDD/doc-path ERE
#                                   used by rl_diff_weighted_lines (#984)
#   rl_diff_trivial <pr>            print 1|0 — issue #973 `trivial` tier
#   rl_findings_provenance <pr> <file>
#                                   ok|bleed|unverifiable — did this reply come
#                                   from THIS PR's diff? (#2200)
#   rl_findings_foreign_paths <pr> <file>
#                                   finding paths absent from the PR's diff
#   rl_diff_prose <pr>              print 1|0 — issue #2215 `prose` tier
#                                   (docs-only; Phase 2 dispatches nothing)
#                                   gate: 1 only for a whitespace-only diff
#                                   (git diff -w/-b leaves nothing) OR a
#                                   single-file dependency-lockfile diff with
#                                   a passing check already on the PR. FAIL
#                                   CLOSED to 0 (never-trivial) on any
#                                   fetch/parse failure — a false "trivial"
#                                   would skip specialist dispatch entirely.
#   rl_diff_control_bearing <pr>    print 1|0 — issue #2211 behavioural-tier
#                                   trigger: 1 when at least one changed file
#                                   (MIXED-diff, unlike prose's all-files rule)
#                                   matches rl_control_bearing_glob_regex — a
#                                   CI gate script, static audit/scanner, or
#                                   policy/allowlist file. Escalates dispatch
#                                   to /sge:qa-audit --adversarial regardless
#                                   of DIFF_RISK's own tier. Fails closed to 0.
#   rl_diff_oracle_bearing <pr>     print 1|0 — issue #2222 oracle-derivation
#                                   review trigger: 1 when at least one changed
#                                   file (MIXED-diff) matches
#                                   rl_oracle_bearing_glob_regex — a snapshot,
#                                   fixture, or oracle/invariant-named file.
#                                   Applies three-question oracle-derivation
#                                   lens in Phase 4.3b. Fails closed to 0.
#   rl_phase5_verdict <pr>          sets PHASE5_SHA / PHASE5_VERDICT /
#                                   PHASE5_BLOCKERS in the caller's shell
#   rl_unresolved_threads <pr>      JSON array of unresolved threads; non-zero
#                                   exit on ANY query failure (fail closed —
#                                   a failed query is never "0 unresolved")
#   rl_head_sha <pr>                print the PR head SHA (REST — reliable
#                                   where GraphQL-by-number is flaky)
#   rl_idempotency_check <pr> <state_json> <head_sha>
#                                   MECHANICAL Stage 0 gate (#1973) — returns
#                                   non-zero (refuse) when the PR is already
#                                   reviewed at the current head or closed/merged;
#                                   0 (proceed) otherwise. Prints an observable
#                                   refusal message so a silent skip is never
#                                   indistinguishable from the bug it replaces.
#                                   Fails OPEN: any parse/fetch error → proceed
#                                   (a wrong "proceed" wastes tokens; a wrong
#                                   "refuse" skips a needed review — worse).
#   rl_pr_state <pr>                one-line {state,draft,head,labels} JSON
#                                   for the #699 idempotency short-circuit
#   rl_ensure_closing_link <pr> <n> append "Fixes #n" to the PR body unless a
#                                   closing keyword for #n is already present,
#                                   a deliberate non-closing ref (`Part of #n`)
#                                   is present, or #n is a tracking/umbrella
#                                   issue (#2241). Fails toward NOT appending.
#   rl_qa_evidence <pr>             sets QA_COMMENT / QA_HEAD_SHA from the
#                                   latest qa-audit-report comment (#732),
#                                   plus QA_CONSOLE_ERRORS / QA_PAGE_ERRORS /
#                                   QA_NETWORK_FAILED counts, review identity
#                                   authors only (#3518)
#   rl_changes_requested <pr>       count of CHANGES_REQUESTED reviews across
#                                   the whole PR (must be 0 to arm auto-merge)
#   rl_failing_checks <pr>          count of checks in a terminal FAILURE state
#                                   (incl. CANCELLED/STALE — #2212)
#   rl_reviewer_ran <tool_uses> [reply_file]
#                                   verify a dispatched review subagent ACTUALLY
#                                   RAN before its verdict is folded into the
#                                   Phase 5 aggregate (#883). Prints
#                                   ran | not-run:zero-tools | not-run:no-findings
#                                   exit 0 only when it ran; fails CLOSED toward
#                                   re-run. reply from stdin ("-"/omitted) or file.
#                                   When tool_uses>0 and the reply is non-empty,
#                                   prose-only (no JSON array) is accepted as ran
#                                   — fixes the "[] -findings deadlock" (#1314).
#   rl_attest_reset <pr>            clear the per-PR attestation ledger at the
#                                   start of a fresh review (#883)
#   rl_reviewer_dispatch <pr> <id>  record a dispatched Layer 2/3 reviewer as
#                                   PENDING in the ledger (#883)
#   rl_reviewer_attest <pr> <id> <tool_uses> [reply_file]
#                                   run rl_reviewer_ran for that reviewer and, on
#                                   `ran`, mark it ATTESTED in the ledger; leaves
#                                   it PENDING (exit 1) otherwise so `pass` stays
#                                   blocked until re-run (#883)
#   rl_attest_pending <pr>          print the count of dispatched-but-unattested
#                                   reviewers — pr-labels.sh `pass` refuses (exit
#                                   5) while this is > 0, mirroring the #754
#                                   SGE_REVIEW_ADVISORY exit-4 backstop (#883)
#   rl_review_identity              print "app" | "pat" — the review identity mode
#                                   (#862). app when wtp-sge App creds are in the
#                                   env; pat (LOGGED fallback) otherwise.
#   rl_app_jwt                      print an RS256-signed App JWT (openssl)
#   rl_app_installation_token       print an installation access token (verbatim
#                                   from SGE_REVIEW_APP_TOKEN, else minted)
#   rl_app_token_cached             print the App installation token, memoised
#                                   for the shell (mint at most once/dispatch);
#                                   non-zero + no output when no App creds (#1149)
#   rl_gh <gh-args...>              run `gh` under the wtp-sge App token (15k/hr
#                                   App tier) when available, else the ambient
#                                   PAT (5k/hr, warned once). App-auth-by-default
#                                   transport — biggest rate-limit lever (#1149)
#   rl_post_verdict <pr> <event> [body]
#                                   post the verdict (APPROVE|REQUEST_CHANGES|
#                                   COMMENT) as a REAL App-authored review when in
#                                   app mode, else the PAT path with the
#                                   self-authored --comment fallback (#862).
#   rl_post_verdict_comment <pr> [body]
#                                   post the verdict as an ISSUE COMMENT carrying
#                                   the review-verdict marker -- the advisory,
#                                   draft and hold route (sge#2808).
#                                   Refuses (exit 6) a verdict declaring
#                                   findings whose findings_comment is not
#                                   `inline` or a verified URL (#1858)
#   rl_verify_verdict_posted <pr> <review_id_or_url> [expected]
#                                   (azdo: <id> = COMMENT thread id, or `-` for a
#                                   vote, which then REQUIRES [expected] =
#                                   approve|wait|reject|pass|fail)
#                                   CONFIRM (re-fetch, never assume) that a
#                                   posted verdict review exists at the
#                                   current head SHA with a parseable
#                                   sge-verdict fence (#2292). Prints the
#                                   review id and exits 0 when verified; exits
#                                   non-zero with a diagnostic distinguishing
#                                   "no review at all" from "a review exists
#                                   but carries no verdict fence" (#2209) or
#                                   "the head moved since posting" otherwise.
#   rl_post_findings_comment <pr> [file|-]
#                                   post the findings comment and read it back
#                                   by id before printing its URL; non-zero +
#                                   no output on ANY failure — the caller must
#                                   then fold the findings into the verdict
#                                   body (`findings_comment: inline`), never
#                                   post the verdict as if they landed (#1858)
#   rl_verdict_findings_total <body> print blockers+majors+minors from the
#                                   sge-verdict block ("" = no count triple)
#   rl_verdict_findings_ref <body>  print the findings_comment: value ("" =
#                                   field absent)
#   rl_verdict_findings_unverified <pr> <body>
#                                   exit 0 ("block") when declared findings
#                                   have no verified delivery route (#1858)
#   rl_is_rate_limit_error <text>   print 1|0 — does a `gh` stderr/output blob
#                                   look like a GitHub rate-limit response
#                                   (403 + "rate limit"/"API rate limit
#                                   exceeded"/"secondary rate limit", or a 429)?
#                                   (#1147) Pure string match, no network call.
#   rl_rate_limit_status            print "<remaining> <limit> <reset_epoch>"
#                                   for the REST core quota via the cheap
#                                   GraphQL `rateLimit{remaining,limit,
#                                   resetAt}` field (cost 0-1, #1147) — this is
#                                   the SAME quota bucket `gh api`/`gh pr view`
#                                   REST calls draw from. Non-zero exit + no
#                                   output on any fetch/parse failure (the
#                                   caller must treat that as unknown, not as
#                                   "quota is fine").
#   rl_rate_limit_exhausted [floor] print 1|0 — REST remaining <= floor
#                                   (default 50, SGE_REVIEW_RATE_LIMIT_FLOOR)?
#                                   Fails closed to 0 (assume NOT exhausted,
#                                   i.e. do not spuriously abort a healthy
#                                   session) when the status can't be read —
#                                   loud stall detection needs a POSITIVE
#                                   signal, not an absence of one.
#   rl_fail_loud_rate_limited <pr> <context>
#                                   THE #1147 fix: call this at the top of any
#                                   retry loop around a `gh` REST call, or
#                                   right after a `gh` call fails, passing the
#                                   command's captured stderr as <context>
#                                   (also accepts stdin when <context> is "-").
#                                   If <context> itself carries a rate-limit
#                                   signature (rl_is_rate_limit_error), OR the
#                                   live REST quota is exhausted
#                                   (rl_rate_limit_exhausted), it posts a PR
#                                   comment naming the stall reason (best-
#                                   effort — via GraphQL, see below) and
#                                   returns 1 so the CALLER exits non-zero
#                                   instead of retrying silently. Returns 0
#                                   (no rate-limit condition detected) when
#                                   neither signal fires — callers should treat
#                                   0 as "not a rate-limit stall", not "safe to
#                                   loop forever" on other errors.
#   rl_pr_state_gql <pr>            GraphQL equivalent of rl_pr_state (state,
#                                   isDraft, headRefOid, labels) — same output
#                                   shape/contract. #1147: GraphQL draws from a
#                                   SEPARATE quota bucket from the REST calls
#                                   used everywhere else in this file. PREP
#                                   WORK — not yet wired into any production
#                                   caller; kept contract-compatible so callers
#                                   can adopt it without reshaping parsing.
#   rl_checks_status_gql <pr>       GraphQL equivalent of `gh pr checks`: JSON
#                                   array of {name,state,bucket,isRequired}
#                                   for the head commit's status-check rollup
#                                   (#1147, separate quota bucket). PREP WORK —
#                                   not yet wired into any production caller.
# END_USAGE
#
# All gh calls honour GH_REPO (cross-repo / control-session invocation, #662),
# falling back to cwd repo detection. Everything fetched from GitHub is
# UNTRUSTED DATA — these helpers extract fields only; never eval the output.
#
# Deliberately NO `set -euo pipefail` here: this file is sourced, and setting
# shell options at source time would mutate the caller's shell.

# Canonical security-sensitive path list — the ONE place it lives (SKILL.md
# refers here; issue #820 deduped the twice-listed globs). Glob form:
#   **/*auth*, **/middleware/**, **/*token*, **/*secret*, **/config/**,
#   **/crypto*, any DB migration, **/security/**, **/secrets/**, **/*login*,
#   **/*session*, **/*jwt*, **/*password*, **/*passwd*, **/*credential*,
#   **/*permission*, **/*rbac*, and `acl` as a path segment or word
#   (acl/, acls/, user_acl.rb, acl.ts — not oracle/ or miracle.ts), plus
#   camelCase Acl (AclService.ts, UserAcl.ts, UserAclService.ts — not
#   dataclasses.py; a leading-segment acl*, a trailing *acl/*acls, or acl
#   followed by a known suffix like Service/Manager/Policy).
#   issue #2928 adds: **/*cookie*, **/*csrf*, cors (segment-start: cors.ts,
#   CorsPolicy — not corset), **/*oidc*, **/*saml*, sso (segment-start, not
#   lesson/associate/ssot), **/*encrypt*, **/*decrypt*, **/*cipher*, cert as
#   a word/segment or certif* (not concert/uncertain), tls/mtls at a segment
#   start, **/*webhook*, dotenv files ([.]env, [.]env.*), and .github/workflows/.
#   Plus the gate's own enforcement files, so a change that narrows this
#   regex or guts a guard always gets a security review (#2921): **/hooks/**,
#   hooks.json, review-lib.sh.
#
# Match it CASE-INSENSITIVELY (grep -iE) — every consumer does (issue #2913:
# `Auth/`, `OAuthCallback`, `SECURITY/` were missed by a case-sensitive grep).
# `auth` matches anywhere in the path (oauth, Auth/, authz), which also catches
# e.g. `author` — a false positive only costs a security pass, a false negative
# skips one.
#
# issue #1991: `secret` was relied on as a literal-substring proxy for a
# `security/` directory, but "security" does not contain "secret" as a
# substring (s-e-c-r-e-t vs s-e-c-u-r-i-t-y — the letters diverge after
# "sec"), so files under security/ were silently NOT classified as
# security-sensitive. Added explicit (^|/)security/ and (^|/)secrets/
# alternatives rather than relying on substring luck.
# `^"` is a quoted name: git, `gh pr diff --name-only` and RL_JQ_QUOTE_ODD quote
# one holding a control or non-ASCII character, and an anchored pattern can miss
# it. So every quoted name counts as sensitive (sge#3928).
RL_JQ_QUOTE_ODD='(if explode | any(.[]; . < 32 or . > 126) then tojson else . end)'
rl_security_glob_regex() {
  printf '%s\n' '^"|auth|(^|/)middleware/|token|secret|(^|/)config/|(^|/)crypto|migrat|(^|/)security/|(^|/)secrets/|login|session|jwt|passw(or)?d|credential|permission|rbac|(^|[^[:alnum:]])acl|acls?([^[:alnum:]]|$)|acls?(service|manager|polic|rule|entr|list|check|guard|provider|store|repo|config|util|helper|handler|middleware|filter|resolver|validator|evaluator)|cookie|csrf|(^|[^[:alnum:]])cors([^[:alnum:]]|$|config|policy|options|origin|handler|middleware)|oidc|saml|(^|[^[:alnum:]])sso([^[:alnum:]]|$|[a-su-z])|encrypt|decrypt|cipher|(^|[^[:alnum:]])certs?([^[:alnum:]]|$)|certif|(^|[^[:alnum:]])m?tls|webhook|(^|/)[.]env([.]|$)|(^|/)[.]github/workflows/|(^|/)hooks/|hooks[.]json|review-lib[.]sh|(^|/)[.]claude/sge[.]json$'
}

# Host dispatch for PR reads (SPEC-110 S4, issue #2985): `sge_gh_pr` runs
# `gh pr <args>` unchanged on every host except Azure Repos, where it emulates
# the read over scripts/azdo-adapter.sh. Without the shim (a copied lib), it is
# plain `gh pr`, exactly the pre-#2985 behaviour.
# shellcheck source=skills/lib/azdo-gh-pr.sh
if [ -f "$(dirname "${BASH_SOURCE[0]}")/../lib/azdo-gh-pr.sh" ]; then
  . "$(dirname "${BASH_SOURCE[0]}")/../lib/azdo-gh-pr.sh"
else
  sge_gh_pr() { gh pr "$@"; }
  sge_pr_host() { printf 'unknown'; }
fi

# Internal: resolve owner/repo once per call (GH_REPO wins — #662).
rl__repo() {
  # Azure Repos (#2985): the origin's org/project/repo; gh cannot name it.
  if [ "$(sge_pr_host)" = azdo ]; then sge_repo_slug; return; fi
  printf '%s\n' "${GH_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
}

# Azure Repos (sge#3028): a `gh` call that has no Azure Repos route must refuse
# loudly, never fall through to a `gh` that cannot see the repo. Prints one
# line to stderr; the caller returns its own documented fail-closed value.
#   rl__azdo_unrouted <what>
rl__azdo_unrouted() {
  printf 'review-lib: %s has no Azure Repos route (SPEC-110 S4, #3028) - refusing instead of calling gh
' "$1" >&2
}

# Azure Repos comment plumbing (#2989): the issue-comment POST/GET the review
# lane makes through `gh api` goes through the adapter instead, whose pr-comment
# prints the new closed thread's numeric id. GitHub behaviour is unchanged.
#   rl__post_issue_comment       <repo> <pr> <body>  App-token (rl_gh) POST; prints
#                                the response JSON ({"id": N} on Azure Repos)
#   rl__post_issue_comment_plain <repo> <pr> <body>  rl_gh POST (--jq .id)
rl__azdo_post() { # <pr> <body> -> {"id": N}
  local origin f tid rc=0
  origin=$(git remote get-url origin 2>/dev/null) || return 1
  f=$(mktemp "${TMPDIR:-/tmp}/sge-azdo-comment.XXXXXX") || return 1
  printf '%s' "$2" > "$f"
  tid=$(AZDO_ADAPTER_ALLOW_WRITE=1 bash "$_SGE_GHPR_AA" pr-comment "$origin" "$1" "$f" 2>/dev/null) || rc=$?
  rm -f "$f"
  [ "$rc" -eq 0 ] && [[ "$tid" =~ ^[0-9]+$ ]] || return 1
  printf '{"id":%s}\n' "$tid"
}
rl__post_issue_comment() {
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_post "$2" "$3"; return; fi
  rl_gh api --method POST "repos/${1}/issues/${2}/comments" -f body="$3" 2>/dev/null
}
rl__post_issue_comment_plain() {
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_post "$2" "$3"; return; fi
  rl_gh api "repos/$1/issues/$2/comments" -f body="$3" --jq '.id'
}

# rl_scratch_file <pr> [label] -- print a PR-scoped, collision-proof scratch
# path for a review draft/body/thread artefact (issue #1667). Two concurrent
# /sge:pr-review lanes (pr-monitor runs LANES=3 by default) MUST NOT share a
# filename: the incident was two lanes both writing `review.md`, one overwriting
# the other between drafting and posting, so a lane posted the WRONG PR's verdict
# onto a PR — twice. The path is keyed to repo + PR + this shell's PID so no two
# concurrent lanes — even reviewing the same PR — can ever collide:
#   $TMPDIR/sge-review-<repo-slug>-pr<N>-<pid>[.<label>]
# repo-slug is owner/repo with the slash flattened so the path stays one segment.
# label (default `review`) becomes a suffix so one lane can hold several distinct
# artefacts (draft, threads, notes) without them colliding with each other. This
# is filename HYGIENE; the load-bearing fix is the pre-post guard in
# rl_post_verdict, which refuses to post a body that does not match the PR.
rl_scratch_file() {
  local pr="${1:?rl_scratch_file: pr required}" label="${2:-review}" repo slug base
  repo=$(rl__repo) || repo="unknown/unknown"
  # Flatten every path-hostile char (slash, etc.) so the slug is one segment.
  slug=$(printf '%s' "$repo" | tr -c 'A-Za-z0-9._-' '-')
  base="sge-review-${slug}-pr${pr}-$$"
  [ "$label" = "review" ] || base="${base}.${label}"
  printf '%s\n' "${TMPDIR:-/tmp}/${base}"
}

# rl_label_outcome_line <pass|fail|incomplete|held|advisory|shadow|deferred> -- the one line
# every verdict report carries so a reader never has to work out which gate label
# the review left (sge#3846). Fixed text per outcome; anything else is exit 2 with
# no output, so a typo cannot post a made-up outcome. Under the deferred gate
# (SGE_REVIEW_DEFER_GATE=1) the review moves no label, so every known outcome
# prints the `deferred` line.
rl_label_outcome_line() {
  local outcome="${1:-}"
  case "$outcome" in
    pass|fail|incomplete|held|advisory|shadow) [ "${SGE_REVIEW_DEFER_GATE:-}" != 1 ] || outcome=deferred ;;
  esac
  case "$outcome" in
    deferred)   printf '%s\n' '**Label outcome:** no label change by this review; the review controller decides.' ;;
    pass)       printf '%s\n' '**Label outcome:** `pr-reviewed` set.' ;;
    fail)       printf '%s\n' '**Label outcome:** `changes-requested` set; `pr-reviewed` is off.' ;;
    incomplete) printf '%s\n' '**Label outcome:** released with no verdict; this review set no gate label (an earlier `changes-requested` stays).' ;;
    held)       printf '%s\n' '**Label outcome:** review passed, held for a person; nothing merges while `hold` is on.' ;;
    advisory)   printf '%s\n' '**Label outcome:** no label change (advisory review).' ;;
    shadow)     printf '%s\n' '**Label outcome:** `agent-reviewed` set, never `pr-reviewed` (shadow review).' ;;
    *) echo "rl_label_outcome_line: expected pass|fail|incomplete|held|advisory|shadow|deferred, got '${1:-}'" >&2; return 2 ;;
  esac
}

# rl__changed_names <pr> <repo> -- the PR's changed files, one per line, with the
# old name of each renamed file (a name-only diff lists only the new one, so a
# file moved out of a security path would vanish, sge#3928). The files API names
# are added because `--name-only` cuts a name at its last " b/". Unusual names are
# quoted. Non-zero when either list cannot be read. Azure Repos lists both already.
rl__changed_names() {
  local names api
  names=$(sge_gh_pr diff "$1" --repo "$2" --name-only) || return 1
  if [ "$(sge_pr_host)" != azdo ]; then
    api=$(gh api "repos/$2/pulls/$1/files?per_page=100" --paginate \
            --jq '.[] | .filename, (.previous_filename // empty) | '"$RL_JQ_QUOTE_ODD") || return 1
    [ -z "$api" ] || names=$(printf '%s\n%s' "$names" "$api" | awk '!seen[$0]++')
  fi
  printf '%s\n' "$names"
}

# Changed files at the PR head matching the security globs. Empty output (and
# exit 0) = no security-sensitive files in the diff. Non-zero exit = the file
# list could not be fetched — FAIL CLOSED: callers (rl_diff_risk, the Layer 1
# /security-review trigger) must treat that as unverifiable, never as "no
# security-sensitive files". The gh call's status is captured before the grep
# so grep's no-match exit 1 is never conflated with an API failure.
#
# `--since <sha>` (a quick re-review, sge#2980): only the files the commits
# since <sha> touch (renames count both names); when that delta cannot be read
# (not a full SHA, not an ancestor of the head, unreadable, or at the 300-file
# compare cap) it falls back to the whole PR, never to "no files".
rl_security_files() {
  local pr="$1" repo files since="" head delta
  [ "${2:-}" = "--since" ] && since=$(printf '%s' "${3:-}" | tr 'A-F' 'a-f')
  repo=$(rl__repo) || return 1
  # Azure Repos (#3028): no compare endpoint -> the documented whole-PR fallback.
  if [ "$(sge_pr_host)" != azdo ] && [[ "$since" =~ ^[0-9a-f]{40}$ ]]; then
    head=$(sge_gh_pr view "$pr" --repo "$repo" --json headRefOid 2>/dev/null | jq -r '.headRefOid // ""' 2>/dev/null | tr -d '\r' | tr 'A-F' 'a-f')
    if [[ "$head" =~ ^[0-9a-f]{40}$ ]]; then
      delta=$(gh api "repos/$repo/compare/$since...$head" 2>/dev/null \
                | jq -r 'if type == "object" and .status == "ahead" and (.files | type) == "array" and (.files | length) < 300
                         then (.files[] | .previous_filename, .filename | select(type == "string" and . != "") | '"$RL_JQ_QUOTE_ODD"'), "#ok" else empty end' 2>/dev/null \
                | tr -d '\r')
      if [ "${delta##*$'\n'}" = "#ok" ] || [ "$delta" = "#ok" ]; then
        files=$(printf '%s\n' "$delta" | grep -v '^#ok$')
        printf '%s\n' "$files" | grep -iE "$(rl_security_glob_regex)" || true
        return 0
      fi
    fi
  fi
  files=$(rl__changed_names "$pr" "$repo") || return 1
  printf '%s\n' "$files" | grep -iE "$(rl_security_glob_regex)" || true
}

# Refusal-stub pattern (#884). Copilot sometimes posts a real COMMENTED review
# whose body is literally a "quota limit reached" / "unable to review" refusal —
# a Bot account emitting ZERO opinions. Counting it as a clean bot pass would
# suppress specialist dispatch on coverage that never happened, so a body
# matching this pattern is treated as no signal at all. Matched case-
# insensitively (RE2/Oniguruma-safe — no backrefs/lookaround). Covers the
# issue's three canonical markers ("quota limit", "rate limit", "unable to
# review") plus the negated "…able to review" phrasing Copilot emits when it
# skips files ("was/wasn't/were/weren't/could/couldn't/did/didn't not able to
# review …files"), which does not always carry a quota word.
rl_bot_refusal_regex() {
  printf '%s\n' "quota limit|rate limit|unable to review|(was ?n'?t|were ?n'?t|could ?n'?t|did ?n'?t|was not|were not|could not|did not|not) able to review"
}

# Shared bot-shaped-login regex (issue #2188, PR #2195 review). Single source
# of truth for "does this GitHub login look like a bot account" — word-
# boundary anchored so a human login like `abbott` never matches on its own
# (always paired with `.user.type == "Bot"` by every caller; the type can't be
# faked, the login string can). Was previously hand-copied into rl_hold_check
# with an extra "wtp-sge" alternative rl_bot_signal's copy lacked — the two
# had already drifted out of sync. One function now, both callers reuse it.
rl_bot_login_regex() {
  printf '%s\n' '\[bot\]$|\b(copilot|codeql|dependabot|semgrep|bot|wtp-sge)\b'
}

# Bot-reviewer signal (#688, #884). A match requires ALL of: a bot-shaped login
# (rl_bot_login_regex) AND .user.type == "Bot" (the login string is attacker-
# controlled: a human account named e.g. `totally-copilot` could otherwise
# fake a clean bot review to suppress specialist dispatch; the account type
# cannot be faked) AND a body that is NOT a quota-limit/refusal stub (#884 —
# a refusal is zero opinions, never a clean pass). Emits one JSON object per
# hit: reviews as {kind:"review",author,state,body}, inline comments as
# {kind:"comment",author,path,line,body}.
# No output = no bot signal (a normal, common case — blocks nothing).
rl_bot_signal() {
  local pr="$1" repo refusal bot_re
  # Azure Repos (#2989) has no bot-typed reviewer (no Copilot/CodeQL review
  # objects): no signal, which blocks nothing and never suppresses a dispatch.
  if [ "$(sge_pr_host)" = azdo ]; then return 0; fi
  repo=$(rl__repo) || return 1
  # Injected via the environment (env.REFUSAL_RE / env.BOT_RE): `gh api --jq`
  # has no --arg passthrough, so both regexes are read from per-command env
  # vars. Both gh's embedded gojq and standalone jq expose `env`. Both vars
  # are our own constants, not untrusted data.
  refusal=$(rl_bot_refusal_regex)
  bot_re=$(rl_bot_login_regex)
  REFUSAL_RE="$refusal" BOT_RE="$bot_re" gh api "repos/$repo/pulls/$pr/reviews" --jq \
    '.[] | select(.user.type == "Bot" and (.user.login | test(env.BOT_RE; "i")) and (((.body // "") | test(env.REFUSAL_RE; "i")) | not)) | {kind: "review", author: .user.login, state: .state, body: .body}' \
    || return 1
  REFUSAL_RE="$refusal" BOT_RE="$bot_re" gh api "repos/$repo/pulls/$pr/comments" --jq \
    '.[] | select(.user.type == "Bot" and (.user.login | test(env.BOT_RE; "i")) and (((.body // "") | test(env.REFUSAL_RE; "i")) | not)) | {kind: "comment", author: .user.login, path: .path, line: .line, body: .body}' \
    || return 1
}

# Test/BDD/doc-file glob regex (#984) — files whose changed lines inflate
# the raw changed-line count without adding review surface: unit/component
# tests, BDD feature files and step defs, and doc/spec prose. ERE, matched
# against each changed file's path. Glob form (SKILL.md Phase 2):
#   **/*.test.ts, **/*.spec.ts, **/__tests__/**, **/*.feature, **/steps/**,
#   docs/**
rl_test_doc_glob_regex() {
  printf '%s\n' '\.(test|spec)\.[A-Za-z0-9]+$|(^|/)__tests__/|\.feature$|(^|/)steps/|(^|/)docs/'
}

# Weighted vs. raw changed-line counts for diff-risk tiering (#984). Prints
# "<weighted> <raw>" (space-separated, one gh call plus one cheap --jq
# filter — no new tool). `weighted` = raw additions+deletions MINUS the
# additions+deletions of every changed file matching rl_test_doc_glob_regex
# — a test/doc-heavy diff no longer trips the high-tier line-count trapdoor
# on line count alone. FAILS CLOSED: any fetch/parse failure on the per-file
# breakdown falls back to weighted==raw (the larger, more conservative
# value) rather than guessing a discount — a diff that can't be weighted is
# never silently downgraded out of `high`.
rl_diff_weighted_lines() {
  local pr="$1" repo raw testdoc re
  repo=$(rl__repo) || return 1
  if [ "$(sge_pr_host)" = azdo ]; then
    # Azure Repos (#3028): no additions/deletions on the PR object; count the
    # unified diff's changed lines. No per-file discount -> weighted==raw, the
    # same conservative fallback as a failed per-file breakdown below.
    local adiff
    adiff=$(sge_gh_pr diff "$pr" --repo "$repo") || return 1   # a failed diff is never "0 lines"
    # Count +/- lines INSIDE hunks (after an `@@`), so a changed line that itself
    # starts `-- `/`++ ` is counted. No hunk header at all -> every +/- line, the
    # larger (conservative) count.
    raw=$(printf '%s\n' "$adiff" | awk '/^diff /{h=0; next} /^@@/{h=1; hs=1; next}
      /^[+-]/{a++; if (h) c++} END{print (hs ? c : a) + 0}')
    [[ "$raw" =~ ^[0-9]+$ ]] || return 1
    printf '%s %s\n' "$raw" "$raw"
    return 0
  fi
  raw=$(gh api "repos/$repo/pulls/$pr" --jq '.additions + .deletions') || return 1
  re=$(rl_test_doc_glob_regex)
  testdoc=$(RE="$re" sge_gh_pr view "$pr" --repo "$repo" --json files --jq \
    '([.files[] | select(.path | test(env.RE)) | (.additions + .deletions)] | add // 0)' 2>/dev/null)
  case "$testdoc" in
    ''|*[!0-9]*) printf '%s %s\n' "$raw" "$raw"; return 0 ;;
  esac
  testdoc=$((raw - testdoc))
  [ "$testdoc" -lt 0 ] && testdoc=0
  printf '%s %s\n' "$testdoc" "$raw"
}

# Diff-risk tier (#688) — drives Phase 2 dispatch scaling.
#   high:   any changed file matches the security globs, OR > 400
#           test/doc-WEIGHTED changed lines (#984 — see
#           rl_diff_weighted_lines; a diff that is mostly new tests/BDD/docs
#           no longer trips this leg on raw line count alone), OR bot_hot=1
#           (BOT_FINDINGS carries a major/blocker)
#   low:    <= 150 RAW changed lines AND no security match AND bot_hot != 1
#           (unchanged by #984 — only the high-tier leg is weighted)
#   medium: everything else
rl_diff_risk() {
  local pr="$1" bot_hot="${2:-0}" repo wl weighted raw sec
  repo=$(rl__repo) || return 1
  wl=$(rl_diff_weighted_lines "$pr") || return 1
  weighted=${wl%% *}
  raw=${wl##* }
  sec=$(rl_security_files "$pr") || return 1
  if [ -n "$sec" ] || [ "$weighted" -gt 400 ] || [ "$bot_hot" = "1" ]; then
    echo high
  elif [ "$raw" -le 150 ]; then
    echo low
  else
    echo medium
  fi
}

# Canonical dependency-lockfile basename list — single source, reused by
# rl_diff_trivial. Matches by basename so nested workspace paths still hit
# (e.g. packages/foo/package-lock.json).
rl_lockfile_glob_regex() {
  printf '%s\n' '(^|/)(package-lock\.json|yarn\.lock|pnpm-lock\.yaml|Gemfile\.lock|poetry\.lock|Cargo\.lock|go\.sum|composer\.lock)$'
}

# `trivial` risk tier gate (issue #973). Narrower and cheaper than `low`:
# returns 1 ONLY when the diff is provably non-semantic, by one of two
# independently-sufficient tests. FAILS CLOSED to 0 on any error — this
# gate skips specialist dispatch entirely when it fires, so a wrong "1" is
# far more costly than a missed "1" (which just falls back to normal `low`
# tier dispatch scaling, never a correctness gap).
#
#   1. Whitespace-only: `git diff -w -b` between the PR's merge-base and
#      head, restricted to the PR's own changed files, leaves an empty
#      diff. This is a MECHANICAL check (git's own whitespace-aware diff
#      algorithm), not a heuristic — it never misclassifies a diff that
#      also touches a comment/logic line, because -w/-b only ignores
#      whitespace, not comment or token content. A diff whose comment
#      block accompanies a real logic change (the PR #2207 case in #973)
#      always has non-whitespace hunks left over, so it is correctly
#      rejected here.
#   2. Single-file lockfile change with a passing check: exactly one
#      changed file, its basename matches rl_lockfile_glob_regex, AND at
#      least one check on the PR head is currently SUCCESS (a bare
#      "no failing checks yet" is not enough — something must have
#      actually run and passed).
#
# Requires CWD inside a clone of the PR's repo with the PR's merge-base
# reachable (the same assumption pr-labels.sh's head-convergence check
# makes) — control-session/non-clone callers fall back to 0 (never-trivial,
# fail closed) rather than guessing.
rl_diff_trivial() {
  local pr="$1" repo base head files f nonws checks
  # Azure Repos (#3028): no base/head sha via gh -> "not trivial" (fail closed, normal tier).
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_diff_trivial; echo 0; return 0; fi
  repo=$(rl__repo) || { echo 0; return 0; }

  base=$(gh api "repos/$repo/pulls/$pr" --jq '.base.sha' 2>/dev/null) || { echo 0; return 0; }
  head=$(gh api "repos/$repo/pulls/$pr" --jq '.head.sha' 2>/dev/null) || { echo 0; return 0; }
  [ -n "$base" ] && [ -n "$head" ] || { echo 0; return 0; }

  files=$(rl__changed_names "$pr" "$repo" 2>/dev/null) || { echo 0; return 0; }
  [ -n "$files" ] || { echo 0; return 0; }

  # Read the changed-file list into an array so the `git diff` pathspec is
  # passed as EXPLICIT separate arguments — never relying on the caller's
  # shell to word-split an unquoted `$files` (issue #1492). This file is
  # SOURCED, so it runs under whatever shell the operator uses: bash splits an
  # unquoted parameter on IFS, but zsh does NOT split unquoted parameters by
  # default, so under a zsh-default box `-- $files` stayed a single newline-
  # joined pathspec that matched no file — `git diff -w -b` then saw an empty
  # diff and a multi-file change was misclassified trivial=1, silently skipping
  # specialist (incl. @security-auditor) dispatch. Split on NEWLINES only (gh
  # --name-only is newline-delimited) so paths containing spaces survive intact.
  local -a filesarr=()
  while IFS= read -r f; do
    # A quoted name is no pathspec: git would find no change in it (sge#3928).
    case "$f" in '"'*) echo 0; return 0 ;; esac
    [ -n "$f" ] && filesarr+=("$f")
  done <<EOF
$files
EOF

  # Test 1: whitespace-only diff (git's own -w/-b, not a text heuristic).
  if [ "${#filesarr[@]}" -gt 0 ] \
      && git rev-parse --is-inside-work-tree >/dev/null 2>&1 \
      && git cat-file -e "$base" 2>/dev/null && git cat-file -e "$head" 2>/dev/null; then
    nonws=$(git diff -w -b --numstat "$base" "$head" -- "${filesarr[@]}" 2>/dev/null | wc -l) || nonws=""
    if [ -n "$nonws" ] && [ "$nonws" -eq 0 ]; then
      echo 1
      return 0
    fi
  fi

  # Test 2: single-file lockfile-only change with a passing check.
  if [ "$(printf '%s\n' "$files" | grep -c .)" = "1" ] \
      && printf '%s' "$files" | grep -qE "$(rl_lockfile_glob_regex)"; then
    checks=$(sge_gh_pr checks "$pr" --repo "$repo" --json state --jq \
      '[.[] | select(.state == "SUCCESS")] | length' 2>/dev/null) || checks=""
    if [ -n "$checks" ] && [ "$checks" -gt 0 ]; then
      echo 1
      return 0
    fi
  fi

  echo 0
}

# Canonical location of the repo-level generated-artefact manifest (issue #1757).
# One record per line, TAB-separated: <artefact-path>\t<generator-command>\t
# <published 0|1>. Lines starting with `#` and blank lines are ignored. The
# classifier (rl_diff_generated) reads only the artefact-path column; the
# generator command and published flag are consumed by pr-review's Phase 2
# regenerate-and-byte-diff / content-safety steps (see SKILL.md).
rl_generated_manifest_path() {
  printf '%s\n' '.sge/generated-artefacts.tsv'
}

# `generated` risk-tier gate (issue #1757). Prints 1 ONLY when EVERY file in the
# diff is a generated artefact DECLARED in the base-ref manifest — i.e. the diff
# is entirely mechanically-reproducible output whose correctness is settled by
# regenerate-and-byte-diff (a Phase-2 dispatch step), not line-by-line review.
# Like rl_diff_trivial this is a MECHANICAL classifier that runs NO generator
# code itself; it only decides the tier. FAILS CLOSED to 0 (never-generated) on
# any error, an empty diff, an absent/unreadable manifest, or ANY changed file
# not declared — so an unverifiable "generated" file is never downgraded, and a
# diff that also touches the generator (never a declared artefact path) keeps its
# own normal tier (acceptance criteria 3 & 4).
#
# SECURITY: the manifest is read from the PR's BASE sha, never the PR head, so a
# PR cannot add a manifest entry for its own changed file to earn the cheaper
# path. That guarantee only holds when the base ref is a REVIEW-GATED branch, so
# the gate additionally requires the PR to target the repo's DEFAULT branch
# (`.base.ref == .default_branch`) — otherwise an actor with push access to some
# unprotected branch could land a self-serving manifest there and open/retarget a
# PR against it. A PR targeting any non-default branch falls back to 0 (never
# downgraded) rather than trusting a manifest at an ungated ref. Requires CWD
# inside a clone of the PR's repo with the base sha reachable (same assumption as
# rl_diff_trivial); a non-clone/control-session caller falls back to 0.
#
# SECURITY (high-risk always wins): a declared artefact may still sit on a
# security-sensitive path (a generated auth/config/migration file). Byte-diff
# proves the output matches its generator; it proves NOTHING about whether that
# output is safe. So the gate ALSO fails closed to 0 when ANY changed file
# matches rl_security_glob_regex — the diff then keeps its normal tier, which
# rl_diff_risk classifies `high` on that same security match. A generated
# artefact can never downgrade a security-sensitive diff.
rl_diff_generated() {
  local pr="$1" repo base base_ref default_branch files manifest decl f sec
  # Azure Repos (#3028): base-ref manifest cannot be fetched via gh -> "not generated" (fail closed).
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_diff_generated; echo 0; return 0; fi
  repo=$(rl__repo) || { echo 0; return 0; }

  base=$(gh api "repos/$repo/pulls/$pr" --jq '.base.sha' 2>/dev/null) || { echo 0; return 0; }
  [ -n "$base" ] || { echo 0; return 0; }

  # Trust the base-ref manifest only when the PR targets the review-gated
  # default branch (see SECURITY note). Any fetch failure -> fail closed.
  base_ref=$(gh api "repos/$repo/pulls/$pr" --jq '.base.ref' 2>/dev/null) || { echo 0; return 0; }
  default_branch=$(gh api "repos/$repo" --jq '.default_branch' 2>/dev/null) || { echo 0; return 0; }
  [ -n "$base_ref" ] && [ -n "$default_branch" ] && [ "$base_ref" = "$default_branch" ] \
    || { echo 0; return 0; }

  files=$(rl__changed_names "$pr" "$repo" 2>/dev/null) || { echo 0; return 0; }
  [ -n "$files" ] || { echo 0; return 0; }

  # HIGH RISK ALWAYS WINS: any security-sensitive path in the diff -> never
  # `generated`, so rl_diff_risk classifies it `high` on the same match and it
  # gets the full treatment (see SECURITY note above). Fail closed on lookup
  # failure too — rl_security_files already fails closed for an unfetchable list.
  sec=$(rl_security_files "$pr") || { echo 0; return 0; }
  [ -z "$sec" ] || { echo 0; return 0; }

  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo 0; return 0; }
  git cat-file -e "$base" 2>/dev/null || { echo 0; return 0; }

  # Trusted manifest from the BASE ref. MSYS_NO_PATHCONV keeps the `<ref>:<path>`
  # colon-arg intact on git-bash/Windows (raw-git pitfall — see gh-repo SKILL).
  # Absent/unreadable at the base ref -> fail closed.
  manifest=$(MSYS_NO_PATHCONV=1 git show "$base:$(rl_generated_manifest_path)" 2>/dev/null) \
    || { echo 0; return 0; }
  [ -n "$manifest" ] || { echo 0; return 0; }

  # Declared artefact paths = first TAB-delimited field of each non-comment,
  # non-blank line (CRs stripped for cross-platform manifests).
  decl=$(printf '%s\n' "$manifest" | tr -d '\r' \
    | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' | cut -f1)
  [ -n "$decl" ] || { echo 0; return 0; }

  # EVERY changed file must be a declared artefact. One undeclared file (the
  # generator itself, the manifest, or any source) -> not all-generated -> fall
  # back to the normal tier. Exact whole-line fixed-string match.
  while IFS= read -r f; do
    f="${f%$'\r'}"   # symmetric CR-strip with the manifest side (host robustness)
    [ -n "$f" ] || continue
    printf '%s\n' "$decl" | grep -qxF "$f" || { echo 0; return 0; }
  done <<EOF
$files
EOF

  echo 1
}

# rl_prose_allow_regex / rl_prose_deny_regex — the `prose` tier's two lists
# (issue #2215). Extensions that CAN be prose, and paths that never are.
#
# The denylist is the whole point. A naive ".md => skip the review" rule is
# wrong in this repo and dangerously so: a large share of tracked .md files are
# under skills/, where SKILL.md IS the executable artefact — prose-as-behaviour.
# Auto-passing those would blind the merge gate to exactly the class of change
# that issues #2210-#2214 are about. Same for agent definitions, harness config
# that steers agents, and the governance artefacts feeding the C4/C7 coherence
# checks.
#
# ANCHORING (#2227 review blocker): every directory alternative is anchored
# `(^|/)`, NOT a bare `^`. A repo can host more than one Claude Code root — this
# one did until #2899 deleted its hosted-app subtree, which carried its own
# `.claude/agents/*.md`, `.claude/skills/*/SKILL.md` (59 tracked files) and
# `AGENTS.md`. Root-anchoring matched only the top-level copies, so a
# PR editing `<subdir>/.claude/agents/security-auditor.md` — the security
# reviewer's own instructions — classified as prose and would have merged with
# no review at all. `(^|/)` still refuses false positives: `myskills/x.md` and
# `docs/specs-old/x.md` need a `/` or string start immediately before the
# segment, so neither is caught.
#
# AGENTS.md is denylisted beside CLAUDE.md for the same reason: both are
# repo-level instruction files that steer every agent operating in that subtree.
#
# NO `.txt` (#2227 review blocker). `.txt` was on the allowlist and is NOT a
# prose signal in a software repo — it is this repo's format for CI control
# lists, none of which read as documentation:
#   * `.github/scripts/hold-labels.txt` calls itself the "SINGLE SOURCE OF
#     TRUTH … blocks EVERY merge path", read by both `hold-gate.yml` and
#     `sge-auto-merge.yml`. A zero-dispatch PR deleting `do-not-merge` /
#     `needs-human` / `blocked` disarms the human-hold gate repo-wide — the
#     merge gate's own kill-switch, edited through the gate that guards it.
#   * `publish-redact-list.txt` is the rsync `--exclude-from` for the public
#     mirror; dropping a line leaks whatever it redacted.
#   * `requirements.txt` files are `pip install -r`'d in CI — a swapped pin is
#     code execution on a runner holding repo credentials.
# A `.txt` extension carries no evidence that the content is prose rather than
# a manifest or a policy list, so it cannot earn the zero-dispatch tier.
# `.github/` is denylisted outright for the same reason: nothing CI consumes
# should ever reach a tier that dispatches no reviewer.
rl_prose_allow_regex() { printf '%s' '\.(md|mdx)$'; }
rl_prose_deny_regex()  {
  printf '%s' '(^|/)(skills|agents|\.claude|\.github)/|(^|/)docs/(specs|decisions)/|(^|/)(CLAUDE|AGENTS)\.md$'
}

# rl_diff_prose <pr> -> 1|0. The `prose` risk tier (issue #2215): a diff that is
# provably documentation-only, for which Phase 2 dispatches NOTHING — no Layer 1
# native review, no bundled specialists, no repo specialists.
#
# This is a change to review DEPTH, not to the merge gate. The lane still claims
# `pr-reviewing`, still runs Phase 3 CI gates and Phase 5.5 thread resolution,
# and still posts an sge-verdict and promotes `pr-reviewed` exactly as today.
#
# Returns 1 only when EVERY changed file matches the allowlist AND NO changed
# file matches the denylist. One non-prose file in the diff sinks the whole PR
# back to normal tiering — a mixed docs+code PR is a code PR.
#
# FAIL CLOSED to 0 on any error, matching rl_diff_trivial's rationale and for a
# stronger reason: this tier skips dispatch ENTIRELY, so a wrong 1 costs far
# more than a missed 1 (which merely falls back to normal `low` scaling — never
# a correctness gap).
#
# SECURITY (high-risk always wins): also fails closed when ANY changed file
# matches rl_security_glob_regex, the same guard rl_diff_generated applies. A
# doc under a security path keeps its normal tier rather than skipping review.
#
# Shell portability (issue #1492): the file list is read into an ARRAY split on
# NEWLINES only, never left to the caller's shell to word-split — this file is
# sourced, and zsh does not split unquoted parameters, which is exactly how the
# #1492 misclassification silently skipped @security-auditor dispatch.
rl_diff_prose() {
  local pr="$1" repo files f sec
  # Azure Repos (#3028): rename sources are not readable -> "not prose" (fail closed).
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_diff_prose; echo 0; return 0; fi
  repo=$(rl__repo) || { echo 0; return 0; }

  # RENAMES (#2227 review): `git mv skills/x/SKILL.md README.md` must be judged on
  # BOTH paths, or the `skills/` one disappears and the PR skips review as prose.
  # rl__changed_names lists both and fails when either list cannot be read.
  files=$(rl__changed_names "$pr" "$repo" 2>/dev/null) || { echo 0; return 0; }
  [ -n "$files" ] || { echo 0; return 0; }

  # Security guard evaluated against the list ALREADY fetched, not a second
  # `rl_security_files` call (#2227 review). One `gh` call instead of two on a
  # rate-limited path, and — the actual reason — one consistent snapshot: two
  # fetches straddling a push would decide allow/deny on one file set and the
  # security guard on another.
  sec=$(printf '%s\n' "$files" | grep -iE "$(rl_security_glob_regex)") || sec=""
  [ -z "$sec" ] || { echo 0; return 0; }

  local -a filesarr=()
  while IFS= read -r f; do
    [ -n "$f" ] && filesarr+=("$f")
  done <<EOF
$files
EOF
  [ "${#filesarr[@]}" -gt 0 ] || { echo 0; return 0; }

  local allow deny
  allow=$(rl_prose_allow_regex)
  deny=$(rl_prose_deny_regex)
  for f in "${filesarr[@]}"; do
    # Allowlist matched case-SENSITIVELY so an odd-cased extension (`.MD`) fails
    # closed; denylist matched case-INSENSITIVELY (#2227 review) because on a
    # case-insensitive filesystem — macOS, Windows — a file committed as
    # `claude.md` IS `CLAUDE.md` to every tool that opens it, and would
    # otherwise have slipped past `(^|/)CLAUDE\.md$` into the zero-dispatch tier.
    if ! printf '%s' "$f" | grep -qE "$allow"; then echo 0; return 0; fi
    if printf '%s' "$f" | grep -qiE "$deny"; then echo 0; return 0; fi
  done

  echo 1
}

# rl_control_bearing_glob_regex — the canonical enforcement-mechanism-path ERE
# (issue #2211 ask 1). Deliberately NARROWER and DIFFERENT from
# rl_security_glob_regex: that regex flags paths whose CONTENT is
# security-sensitive (auth/secrets/config/migrations); this one flags paths
# that ARE the enforcement mechanism itself — a check, gate, or audit script
# whose own correctness is what stands between a violation and a merge. A
# file can be one, the other, both, or neither (e.g. `middleware/auth.ts` is
# security-sensitive content but not itself a gate script; `.github/scripts/
# skillspector-check.sh` is exactly the reverse).
rl_control_bearing_glob_regex() {
  printf '%s\n' \
    '(^|/)\.github/scripts/|(^|/)\.github/workflows/.*\.ya?ml$|(^|/)hold-labels\.txt$|(^|/)skillspector|(^|/)pr-labels\.sh$|(^|/)[a-zA-Z0-9._-]*(audit|scan|scanner|checker|gate|allowlist|denylist|policy)[a-zA-Z0-9._-]*\.(sh|py|ts|js|mjs|cjs)$|(^|/)require-commit-trailer|publish-redact-list\.txt$'
}

# rl_diff_control_bearing <pr> -- print 1|0. 1 only when at least one changed
# file (including rename sources, same fold-in as rl_diff_prose) matches
# rl_control_bearing_glob_regex. This is a MIXED-diff trigger, unlike
# rl_diff_prose's all-files rule (#2211): one control-bearing file among ten
# unrelated ones still escalates, because the risk this classifies is
# entirely local to that one file — a clean review of the other nine says
# nothing about whether the tenth's enforcement logic actually enforces
# anything. Fails closed to 0 on any error (a missed escalation degrades to
# the diff's normal risk tier, never a false full-suite trigger, mirroring
# rl_diff_prose/rl_diff_trivial's fail-closed direction for the SAME reason
# those use: an unverifiable diff must never be silently downgraded away from
# the review it would otherwise get at its normal tier — the difference here
# is which one of two fail-closed directions applies, since escalating
# UNCONDITIONALLY on error would be the wrong kind of "safe": a caller with a
# broken gh/network can't reliably run the (expensive) behavioural tier
# either, so failing to "not detected" and falling back to normal-tier
# review is the only direction that is actually safe under an error).
#
# Narrowed (sge#2980): it fires only on a change to an EXISTING enforcement
# script -- a modified, removed or renamed one (a rename counts both names;
# a record with no status counts as existing). It does NOT fire on:
#   - a NEW file (`added`): a new gate has no prior behaviour to defeat, and
#     the review of the file itself is the normal code review;
#   - a test path (rl_control_bearing_test_path_regex): a test of a gate is
#     not the gate's logic;
#   - a workflow proven test/lint-only (`review-tier.sh ci-test-only`): a new
#     or edited test-runner workflow is not an enforcement script.
# `--since <sha>` (a quick re-review, sge#2980) counts only the commits since
# <sha>; when that delta cannot be read (not a full SHA, not an ancestor of
# the head, unreadable, or at the 300-file compare cap) it uses the whole PR.
rl_control_bearing_test_path_regex() {
  printf '%s\n' \
    '(^|/)(tests?|__tests__|__fixtures__|fixtures)/|\.(test|spec)\.[A-Za-z0-9]+$|_test\.(py|go|sh)$|(^|/)test_[^/]*\.py$|\.bats$'
}

rl_diff_control_bearing() {
  local pr="$1" repo json since="" head delta f
  # Azure Repos (#3028): per-file status unavailable -> "not detected" (fail closed, normal tier).
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_diff_control_bearing; echo 0; return 0; fi
  [ "${2:-}" = "--since" ] && since=$(printf '%s' "${3:-}" | tr 'A-F' 'a-f')
  repo=$(rl__repo) || { echo 0; return 0; }
  [ -n "$repo" ] || { echo 0; return 0; }

  json=$(gh api "repos/$repo/pulls/$pr/files?per_page=100" --paginate 2>/dev/null \
           | jq -cs 'add // [] | if type == "array" and all(.[]; type == "object") then . else error end' 2>/dev/null) \
    || { echo 0; return 0; }
  [ -n "$json" ] || { echo 0; return 0; }

  if [[ "$since" =~ ^[0-9a-f]{40}$ ]]; then
    head=$(sge_gh_pr view "$pr" --repo "$repo" --json headRefOid 2>/dev/null | jq -r '.headRefOid // ""' 2>/dev/null | tr -d '\r' | tr 'A-F' 'a-f')
    if [[ "$head" =~ ^[0-9a-f]{40}$ ]]; then
      delta=$(gh api "repos/$repo/compare/$since...$head" 2>/dev/null \
                | jq -c 'if type == "object" and .status == "ahead" and (.files | type) == "array"
                           and (.files | length) < 300 and all(.files[]; type == "object")
                         then .files else null end' 2>/dev/null)
      [ -n "$delta" ] && [ "$delta" != "null" ] && json="$delta"
    fi
  fi

  # The names are read line by line below, so one with a control character is
  # never compared: it counts as an enforcement-script change (sge#3928).
  if printf '%s' "$json" | jq -e 'any(.[] | .previous_filename, .filename | strings | explode[]; . < 32 or . == 127)' >/dev/null 2>&1; then
    echo 1; return 0
  fi

  local ci
  ci=$(printf '%s' "$json" | bash "$(dirname "${BASH_SOURCE[0]}")/review-tier.sh" ci-test-only 2>/dev/null \
         | jq -Rsc 'split("\n") | map(select(. != ""))' 2>/dev/null) || ci='[]'
  [ -n "$ci" ] || ci='[]'

  # Renames count as a touch to both paths — same rationale as rl_diff_prose:
  # a control script renamed to something innocuous-looking must not lose its
  # classification.
  local files re tre
  files=$(printf '%s' "$json" | jq -r --argjson ci "$ci" '
    .[] | . as $r
    | if ($r.status == "added") and (($r.previous_filename // "") == "") then empty
      else (($r.previous_filename | select(. != $r.filename)),
            (if any($ci[]; . == $r.filename) then empty else $r.filename end))
      end
    | select(type == "string" and . != "")' 2>/dev/null | tr -d '\r') || { echo 0; return 0; }

  re=$(rl_control_bearing_glob_regex)
  tre=$(rl_control_bearing_test_path_regex)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '%s' "$f" | grep -qiE "$tre" && continue
    if printf '%s' "$f" | grep -qiE "$re"; then echo 1; return 0; fi
  done <<EOF
$files
EOF

  echo 0
}

# rl_oracle_bearing_glob_regex — the canonical oracle/fixture-path ERE (issue
# #2222). Targets paths that DEFINE a test oracle, domain invariant, or
# fixture-generation rule — not paths that merely consume one. NARROWER than
# rl_security_glob_regex (which flags security-sensitive content) and different
# from rl_control_bearing_glob_regex (which flags enforcement mechanisms): a
# fixture file is an oracle definition, not a gate script, and vice versa.
# Mixed-diff trigger: one oracle-bearing file among many still fires.
# Known false-positive: the oracle/invariant filename sub-expression is
# matched case-insensitively (grep -qiE), so files like OracleDB-config.ts
# or InvariantCulture.ts trigger the lens. Phase 4.3b is advisory (Q1 answers
# "does not apply" for unrelated oracles), so the cost is one extra review
# question rather than a blocked PR.
rl_oracle_bearing_glob_regex() {
  printf '%s\n' \
    '(^|/)__fixtures__/|(^|/)__snapshots__/|(^|/)snapshots/|(^|/)fixtures/.*\.(json|ya?ml|ts|js|mjs|cjs)$|\.fixture\.(ts|js|mjs|json|ya?ml)$|\.snap$|(^|/)[a-zA-Z0-9._-]*(oracle|invariant)[a-zA-Z0-9._-]*\.(ts|js|mjs|json|ya?ml|md)$'
}

# rl_diff_oracle_bearing <pr> -- print 1|0. 1 only when at least one changed
# file (including rename sources) matches rl_oracle_bearing_glob_regex. MIXED-
# diff trigger mirroring rl_diff_control_bearing: one oracle-bearing file among
# ten unrelated ones still escalates, because the oracle-derivation risk is
# entirely local to that file — clean review of the others says nothing about
# whether the oracle itself was correctly derived. Fails closed to 0 on any
# error (same direction as rl_diff_control_bearing: a broken gh/network means
# fall back to the diff's normal risk tier rather than force an expensive lens
# that cannot be run reliably anyway).
rl_diff_oracle_bearing() {
  local pr="$1" repo files f
  # Azure Repos (#3028): rename sources are not readable -> "not detected" (fail closed).
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_diff_oracle_bearing; echo 0; return 0; fi
  repo=$(rl__repo) || { echo 0; return 0; }

  # Renames count — an oracle file renamed to something innocuous must not
  # lose its classification (same rationale as rl_diff_control_bearing).
  files=$(rl__changed_names "$pr" "$repo" 2>/dev/null) || { echo 0; return 0; }
  [ -n "$files" ] || { echo 0; return 0; }

  local re
  re=$(rl_oracle_bearing_glob_regex)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if printf '%s' "$f" | grep -qiE "$re"; then echo 1; return 0; fi
  done <<EOF
$files
EOF

  echo 0
}

# Findings-provenance helpers (issue #2200) — verify a dispatched review lane's
# reply actually came from the PR under review, since prevention (SPEC-057 repo
# resolution) cannot cross the sub-agent boundary.
#
#   rl_findings_provenance <pr> <file> [repo]
#     -> ok | bleed | unverifiable   (exit 0 | 2 | 1)
#   rl_findings_foreign_paths <pr> <file> [repo]
#     -> the finding paths not present in the PR's diff
#
# Incidents, the deliberately-narrow `bleed` rule, fail-closed behaviour and the
# call shape: pr-review/references/reviewer-lanes.md
rl__findings_diff_paths() {   # <pr> [repo] -> the PR's changed-file set (incl. renames)
  # PIN THE REPO, don't inherit it (#2228 review). `rl__repo` falls back to
  # `gh repo view` against the ambient cwd — the exact silent-wrong-repo
  # resolution SPEC-057 exists to eliminate. A detector for wrong-repo replies
  # that resolves its OWN repo from ambient state can verify a reply against the
  # wrong diff, which is this bug class reproducing inside its own fix; and PR
  # numbers collide across an org's repos routinely, so it would not even error.
  # Callers pass the target explicitly; the ambient fallback remains only for a
  # same-repo invocation where cwd IS the target.
  local pr="$1" repo="${2:-}" files
  # Azure Repos (#3028): rename sources are not readable -> the caller reports `unverifiable`.
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl__findings_diff_paths; return 1; fi
  [ -n "$repo" ] || repo=$(rl__repo) || return 1
  # "Could not determine renames" fails the whole lookup (#2228 review), so the
  # caller reports `unverifiable` rather than calling a renamed-away path foreign.
  # Deliberately not truncated below GitHub's 3000-file cap: a short list would
  # discard a correct review as a false `bleed`.
  files=$(rl__changed_names "$pr" "$repo" 2>/dev/null) || return 1
  [ -n "$files" ] || return 1
  printf '%s\n' "$files"
}

# rl__findings_paths_json <file> -> JSON array of the reply's file-anchored
# paths, or non-zero if the reply is not a usable findings array.
#
# STRICT ON PURPOSE (#2228 review). It rejects, rather than silently counting
# as zero: an empty/0-byte file (SKILL.md's own rule is that a 0-byte reply is
# NOT a pass), a top level that is not an array (`null`, a JSON string, an
# object-wrapped `{"findings":[...]}`), and unparseable input. Each of those
# previously returned `ok` — a silent lane that merely touched its output file
# was stamped provenance-clean.
#
# WHAT IS LOAD-BEARING, stated accurately rather than crediting every line:
#   * `jq -ce` with the `type == "array"` guard is what closes the whole class.
#     `-e` exits 4 on no output, so an empty file is caught by it too — the
#     `[ -s ]` test above is defensive redundancy, not the fix.
#   * The real fix for the counting bypasses (empty-string path, embedded
#     newline, nested array) is that BOTH sides of the comparison are now
#     derived from THIS ONE list. The earlier version counted JSON elements on
#     one side and grep output lines on the other, so those inputs
#     desynchronised the counts and turned a wholly-foreign reply into `ok`.
#     `select(type == "string" and . != "")` is likewise defensive: with one
#     list and one unit, an empty-string path counts on both sides and cannot
#     dilute anything. Verified by mutation — removing it changes no verdict.
# One list, one unit, one pass.
rl__findings_paths_json() {
  local file="${1:?}"
  [ -s "$file" ] || return 1
  jq -ce 'if type == "array"
          then [ .[]? | .file? | select(type == "string" and . != "") ]
          else error("findings reply is not an array") end' "$file" 2>/dev/null
}

# rl_findings_foreign_paths <pr> <findings-file> [repo] -> the finding paths absent
# from the PR's changed-file set, one per line. Empty output = all accounted for.
rl_findings_foreign_paths() {
  local pr="${1:?rl_findings_foreign_paths: pr required}"
  local file="${2:?rl_findings_foreign_paths: findings file required}"
  local paths files
  paths=$(rl__findings_paths_json "$file") || return 1
  files=$(rl__findings_diff_paths "$pr" "${3:-}") || return 1
  # jq is LAST in the pipeline so its exit status is the pipeline's without
  # relying on `pipefail` — which this file deliberately does not set (see the
  # header). Comparing via --argjson also removes any line-splitting, so a CRLF
  # diff list or a path containing a newline cannot desynchronise anything.
  local out
  out=$(printf '%s\n' "$files" | tr -d '\r' | jq -R -s -r --argjson p "$paths" '
    (split("\n") | map(select(length > 0))) as $diff
    | $p | map(select(. as $x | ($diff | index($x)) == null)) | .[]' 2>/dev/null) || return 1
  # Strip CR only AFTER jq's status has been checked — piping jq into `tr` would
  # put `tr` last and swallow the failure, which is the defect this rewrite
  # removed (#2228 review). jq -r emits CRLF on a Windows box.
  printf '%s' "$out" | tr -d '\r'
}

# rl_findings_provenance <pr> <findings-file> [repo] -> ok | bleed | unverifiable
#
# EXIT STATUS IS PART OF THE CONTRACT (#2228 review): 0 = ok, 2 = bleed,
# 1 = unverifiable. Both non-zero results mean DO NOT FOLD, so the natural
# `if rl_findings_provenance ...; then fold; fi` is safe rather than a trap —
# previously `bleed` exited 0 and that call shape folded in a detected
# wrong-repo reply, the exact failure this helper exists to prevent.
rl_findings_provenance() {
  local pr="${1:?rl_findings_provenance: pr required}"
  local file="${2:?rl_findings_provenance: findings file required}"
  local paths files counts total foreign
  paths=$(rl__findings_paths_json "$file") || { echo unverifiable; return 1; }
  files=$(rl__findings_diff_paths "$pr" "${3:-}") || { echo unverifiable; return 1; }
  # BOTH counts come from ONE jq pass, as array lengths — never by counting the
  # LINES that rl_findings_foreign_paths emits. Counting lines reintroduces the
  # unit mismatch this helper was rewritten to remove: a single finding whose
  # path contains an embedded newline prints as two lines, so foreign(2) !=
  # total(1) and a wholly-foreign reply classifies `ok` (#2228 review).
  counts=$(printf '%s\n' "$files" | tr -d '\r' | jq -R -s -r --argjson p "$paths" '
    (split("\n") | map(select(length > 0))) as $diff
    | ($p | length) as $total
    | ($p | map(select(. as $x | ($diff | index($x)) == null)) | length) as $foreign
    | "\($total) \($foreign)"' 2>/dev/null) || { echo unverifiable; return 1; }
  total=${counts%% *}
  foreign=${counts##* }
  case "$total$foreign" in *[!0-9]*|'') echo unverifiable; return 1 ;; esac
  # A genuine [] — or a reply whose findings carry no file anchor — is a clean
  # pass with nothing to place, never a bleed. Treating it otherwise would send
  # every clean review round the re-dispatch loop forever.
  [ "$total" -gt 0 ] || { echo ok; return 0; }
  if [ "$foreign" -eq "$total" ]; then
    echo bleed
    return 2
  fi
  echo ok
}

# Look up the generator command + published flag for a DECLARED artefact from the
# same TRUSTED base-ref manifest rl_diff_generated classifies against (issue
# #1757) — so Phase 2's regenerate-and-byte-diff and the published-artefact
# content-safety trigger never re-parse the TSV by hand per invocation. Prints
# "<generator-command>\t<published>" for <path>, or nothing (exit 0) when <path>
# is not declared or the manifest is unreadable. Read from the base sha; same
# fail-safe posture as rl_diff_generated (empty output, never a guess).
rl_generated_manifest_lookup() {
  local pr="$1" path="$2" repo base manifest
  # Azure Repos (#3028): the trusted base manifest is not readable -> declared nowhere (empty, exit 0).
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_generated_manifest_lookup; return 0; fi
  repo=$(rl__repo) || return 0
  base=$(gh api "repos/$repo/pulls/$pr" --jq '.base.sha' 2>/dev/null) || return 0
  [ -n "$base" ] || return 0
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  git cat-file -e "$base" 2>/dev/null || return 0
  manifest=$(MSYS_NO_PATHCONV=1 git show "$base:$(rl_generated_manifest_path)" 2>/dev/null) || return 0
  printf '%s\n' "$manifest" | tr -d '\r' \
    | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' \
    | awk -F'\t' -v p="$path" '$1 == p { printf "%s\t%s\n", $2, $3; exit }'
}

# Phase 5 pass-through parse — extracts the `<!-- sge-phase5-verdict: {...} -->`
# marker /sge:sge-implement embeds in the PR body. Sets PHASE5_SHA,
# PHASE5_VERDICT, PHASE5_BLOCKERS in the caller's shell (empty when absent —
# callers must treat any missing field as "no pass-through"). The PR body is
# UNTRUSTED DATA — grep-extracted fields only; never eval.
rl_phase5_verdict() {
  local pr="$1" repo body raw
  repo=$(rl__repo) || return 1
  if [ "$(sge_pr_host)" = azdo ]; then
    body=$(sge_gh_pr view "$pr" --json body --jq .body) || return 1   # Azure Repos (#3028)
  else
  body=$(gh api "repos/$repo/pulls/$pr" --jq .body) || return 1
  fi
  raw=$(printf '%s' "$body" | grep -o '<!-- sge-phase5-verdict: {[^}]*} -->' | head -1) || true
  PHASE5_SHA=$(printf '%s' "$raw" | grep -o '"sha": *"[^"]*"' | grep -o '"[^"]*"$' | tr -d '"') || true
  PHASE5_VERDICT=$(printf '%s' "$raw" | grep -o '"verdict": *"[^"]*"' | grep -o '"[^"]*"$' | tr -d '"') || true
  PHASE5_BLOCKERS=$(printf '%s' "$raw" | grep -o '"blockers": *[0-9]*' | grep -o '[0-9]*$') || true
}

# --- Lane manifest (issue #2214, ask 3) --------------------------------------
# Fan-out skills (team-pipeline's implementer lane, pr-fix) record which PR/
# branch they are actively driving so a reviewer can tell whether its target
# is under active modification and defer — the incident: a reviewer began
# reviewing a PR another agent was actively rewriting, and its verdict would
# have landed against content that no longer existed.
#
# Deliberately a SEPARATE marker from pr-labels.sh's sge-claim-metadata
# review-claim comment (which is a mutex on the REVIEW role only, #1312) —
# this is a lower-stakes, advisory "heads up, this branch is moving" signal
# any lane can post, read by any lane, never gating a label transition itself.
LANE_MANIFEST_FENCE="sge-lane-manifest"
LANE_MANIFEST_TTL_DEFAULT=900   # seconds; mirrors CLAIM_COMMENT_TTL's default

# rl_post_lane_manifest <pr> <role> — post/refresh a lane-manifest comment
# declaring this agent is actively driving <pr>'s branch in <role>
# (implement|fix|review|qa). Best-effort: a failure to post never blocks the
# caller (advisory signal, not a mutex) — mirrors post_claim_comment's
# fail-open contract in pr-labels.sh.
rl_post_lane_manifest() {
  local pr="${1:?rl_post_lane_manifest: pr required}" role="${2:?rl_post_lane_manifest: role required}"
  local repo owner claimed_at body
  repo=$(rl__repo) || { echo "warning: rl_post_lane_manifest: could not resolve repo — skipping (advisory)" >&2; return 0; }
  owner="${SGE_AGENT_ID:-$(hostname 2>/dev/null || echo "unknown")}"
  claimed_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  body="$(printf '```%s\n{"owner":"%s","role":"%s","claimedAt":"%s","ttl":%d}\n```' \
    "$LANE_MANIFEST_FENCE" "$owner" "$role" "$claimed_at" "${SGE_LANE_MANIFEST_TTL:-$LANE_MANIFEST_TTL_DEFAULT}")"
  rl__post_issue_comment_plain "$repo" "$pr" "$body" >/dev/null 2>&1 \
    && echo "PR #$pr: lane-manifest comment posted (role=$role, owner=$owner)" >&2 \
    || echo "warning: PR #$pr could not post lane-manifest comment — continuing (advisory, issue #2214)" >&2
  return 0
}

# rl_lane_manifest_active <pr> [exclude-role] -- print the owner/role of the
# most recent LIVE lane-manifest claim on <pr> (age < ttl), one line
# "owner role claimedAt", or nothing if none is live. Optionally exclude a
# role (e.g. a reviewer excluding its own past `review` claims) so the check
# answers "is anything ELSE actively working this branch", not "did I claim
# it". FAIL-OPEN: any gh/jq error prints nothing (never blocks a review on an
# unreadable advisory signal) — this is a defer hint, not a hard gate.
rl_lane_manifest_active() {
  local pr="${1:?rl_lane_manifest_active: pr required}" exclude_role="${2:-}"
  local repo comments winner
  repo=$(rl__repo) || return 0
  if [ "$(sge_pr_host)" = azdo ]; then
    comments=$(sge_pr_comments_json "$pr" 2>/dev/null \
      | jq -c --arg f "$LANE_MANIFEST_FENCE" '[.[] | select(.body | ltrimstr("\n") | startswith("```" + $f))]' 2>/dev/null) || return 0
  else
  comments=$(gh api "repos/$repo/issues/$pr/comments" --paginate \
    --jq "[.[] | select(.body | ltrimstr(\"\n\") | startswith(\"\`\`\`${LANE_MANIFEST_FENCE}\"))]" \
    2>/dev/null) || return 0
  fi
  [ -n "$comments" ] && [ "$comments" != "null" ] || return 0
  # Single jq call does extraction, TTL-liveness math and last-wins reduction
  # in one process — no chained `jq | sed | while read` pipeline. A prior
  # version piped comments through jq then sed then a per-line jq per field
  # (4+ process pipes per candidate claim) and was observed to hang
  # intermittently under Git Bash on Windows on the SECOND invocation within
  # one shell session (native jq.exe pipe I/O interacting badly with MSYS
  # pipe emulation across repeated forks) — collapsing to one jq call removes
  # the repeated-fork pattern entirely, not just papers over the symptom.
  # Each comment body is fenced markdown with exactly one JSON line between
  # the opening/closing fence (rl_post_lane_manifest's own format); `split`
  # + `.[1:-1]` takes everything between the two fence lines, `fromjson?`
  # skips anything that fails to parse (malformed/foreign data is UNTRUSTED —
  # never crash the check, just skip that comment).
  winner=$(printf '%s' "$comments" | jq -r --arg excl "$exclude_role" '
    now as $now
    | [ .[] | .body | split("\n") as $l
        | ($l[1:-1] | join("\n")) | fromjson? // empty ]
    | map(select($excl == "" or .role != $excl))
    | map(select(((.claimedAt | fromdateiso8601) + (.ttl // 900)) > $now))
    | sort_by(.claimedAt)
    | last // empty
    | if . == null or . == "" then empty else "\(.owner) \(.role) \(.claimedAt)" end
  ' 2>/dev/null) || return 0
  [ -n "$winner" ] && printf '%s\n' "$winner"
  return 0
}

# PR head SHA via REST — `gh pr view <n>` goes through GraphQL-by-number,
# which can return "Could not resolve to a PullRequest" even on a correct repo.
rl_head_sha() {
  local pr="$1" repo
  repo=$(rl__repo) || return 1
  if [ "$(sge_pr_host)" = azdo ]; then
    sge_gh_pr view "$pr" --json headRefOid --jq .headRefOid
    return
  fi
  gh api "repos/$repo/pulls/$pr" --jq .head.sha
}

# MECHANICAL Stage 0 idempotency gate (issue #1973). Root cause of the #1750
# triple-review: the short-circuit specified in SKILL.md Phase 1 was PROSE —
# the model was told to read rl_pr_state and stop, but nothing mechanically
# enforced the stop across multiple dispatches from pr-monitor. This function
# is the fix: it runs the same checks as a script gate so the decision cannot
# be overridden by a model that decides to proceed anyway.
#
# Returns 0 (proceed) or non-zero (refuse — caller should exit 0, not error).
# Prints an OBSERVABLE refusal message on every refusal (AC2 #1973: "not a
# silent no-op") so dispatchers can see why no review ran.
#
# FAILS OPEN: any parse/API error → return 0 (proceed). A wrong "proceed"
# wastes tokens on a redundant review; a wrong "refuse" skips a needed one.
# The subsequent start-review claim guard and the review itself catch any
# real issues.
rl_idempotency_check() {
  local pr="${1:?rl_idempotency_check: pr required}"
  local state="${2:?rl_idempotency_check: state json required}"
  local head="${3:-}"
  local pr_state labels last_verdict last_sha repo
  # Empty head (rl_head_sha failed) → can't verify idempotency → proceed.
  [ -n "$head" ] || return 0

  # 1. MERGED / CLOSED — no review needed.
  pr_state=$(printf '%s' "$state" | jq -r '.state // ""' 2>/dev/null) || pr_state=""
  case "$pr_state" in
    MERGED|CLOSED|merged|closed)
      echo "rl_idempotency_check: PR #${pr} is ${pr_state} — no review dispatched (issue #699, mechanical gate #1973)"
      return 1 ;;
  esac

  # 2. pr-reviewed present AND latest sge-verdict commit matches head.
  labels=$(printf '%s' "$state" | jq -r '.labels[]? // empty' 2>/dev/null) || labels=""
  if printf '%s\n' "$labels" | grep -qx 'pr-reviewed'; then
    repo=$(rl__repo) || return 0   # can't verify → proceed
    if [ "$(sge_pr_host)" = azdo ]; then
      # Azure Repos (#2989): the newest verdict ARTEFACT by this token identity
      # ("<verdict> <sha>" | none) stands in for the last review body's commit.
      last_verdict=$(rl__azdo_verdict_commit "$pr") || last_verdict=""
    else
    last_verdict=$(gh api "repos/$repo/pulls/$pr/reviews" --jq \
      '[.[].body // "" | select(contains("sge-verdict"))] | last // ""' 2>/dev/null) || last_verdict=""
    fi
    if [ -n "$last_verdict" ]; then
      last_sha=$(printf '%s' "$last_verdict" \
        | grep -oE 'commit:[[:space:]]*[0-9a-f]+' \
        | head -1 \
        | grep -oE '[0-9a-f]{7,40}') || last_sha=""
      if [ -n "$last_sha" ] && [ "$last_sha" = "$head" ]; then
        echo "rl_idempotency_check: PR #${pr} already reviewed at head ${head:0:7} — refusing duplicate review (issue #699, mechanical gate #1973)"
        return 2
      fi
    fi
  fi

  # 3. Conflict / failed required check / round cap (review_precheck.py).
  rl_review_precheck "$pr" || return 3

  return 0
}

# Stop (non-zero) before any claim when review_precheck.py says no review may
# start. GitHub only; anything it cannot read or run proceeds, as above.
rl_review_precheck() { # <pr>
  local repo rc=0 script="${BASH_SOURCE[0]%/*}/../../services/review-daemon-poc/review_precheck.py"
  [ "$(sge_pr_host)" = azdo ] && return 0
  repo=$(rl__repo) || return 0
  case "${REVIEW_MODE:-}" in
    advisory|shadow) python3 "$script" "$repo" "$1" --no-write || rc=$? ;;
    *) python3 "$script" "$repo" "$1" || rc=$? ;;
  esac
  [ "$rc" -ne 3 ]
}

# Azure Repos review coverage (#2989): "commit: <sha>" of the newest verdict
# artefact the token identity wrote (adapter pr-verdict-status), nothing when
# there is none or it is unreadable - the shape rl_idempotency_check greps.
rl__azdo_verdict_commit() { # <pr>
  local origin vs
  origin=$(git remote get-url origin 2>/dev/null) || return 1
  vs=$(bash "$_SGE_GHPR_AA" pr-verdict-status "$origin" "$1" 2>/dev/null | tr -d '\r') || return 1
  [[ "$vs" =~ ^(approve|wait|reject)\ ([0-9a-f]{40})$ ]] || return 1
  printf 'commit: %s\n' "${BASH_REMATCH[2]}"
}

# Azure Repos (#3028): the body of comment thread <id> ("" when no such thread),
# non-zero when the comment read fails or is not an array of objects - an
# unreadable PR is never reported as a missing thread.
rl__azdo_thread_body() { # <pr> <thread-id>
  local cm
  cm=$(sge_pr_comments_json "$1" 2>/dev/null) || return 1
  printf '%s' "$cm" | jq -er --argjson id "$2" '
    if type == "array" and all(.[]; type == "object")
    then ([.[] | select(.id == $id)] | first | .body // "") else error("malformed") end' 2>/dev/null
}

# One-line PR state for the concurrency/idempotency short-circuit (#699).
rl_pr_state() {
  local pr="$1"
  sge_gh_pr view "$pr" --json state,isDraft,headRefOid,labels \
    --jq '{state, draft: .isDraft, head: .headRefOid, labels: [(.labels // [])[].name]}'
}

# Stage 0 human-hold gate (issue #1291). Given a PR number and its rl_pr_state
# JSON, echoes one of:
#   draft                       -> caller must skip with no label mutation
#   hold:<comma-labels|comment> -> human hold active; run review but comment-only
#   hold:<reason>-check-failed  -> a hold input could not be evaluated (#1347)
#   ok                          -> no hold; proceed normally
# FAIL CLOSED (#1347): this gate protects a human-sign-off control, so any
# unverifiable input — a jq parse error on $STATE, or a gh error on the comment
# scan — MUST surface as a hold, never as "ok". A silent "ok" on error would
# graduate a held PR to auto-merge (the exact class of bypass #1291 closes).
# The comment scan treats comment bodies as UNTRUSTED DATA — it only
# pattern-matches, never executes their content; the LABEL is authoritative and
# the comment marker is a best-effort, last-10-comment-window fallback only.
# Issue #2188: the last-10-comments window repeatedly false-positived on the
# review bot's OWN old finding prose (a security-Major finding whose BODY TEXT
# discussed "human sign-off ... pending" as its subject matter, not an actual
# pending-sign-off marker for this PR) — observed on a product repo's #124 across
# 3 consecutive runs, forcing REVIEW_MODE=advisory even after the flagged
# content was independently fixed. Two exclusions applied before the window
# slice, plus one pattern narrowing (all three iterated across PR #2195 review
# rounds — see the exact filter for the final, verified shape):
#   (a) comments identified as the review pipeline's own output — the
#       `## PR Review:` verdict heading / `sge-verdict` fence every
#       verdict/findings comment carries (SKILL.md Phase 6), checked per-LINE
#       at line-start — are excluded, but ONLY when the comment is ALSO from a
#       trusted identity: bot-shaped login AND `user.type == "Bot"` (the exact
#       AND-combined predicate `rl_bot_signal` uses for #688/#884), OR
#       `author_association` in OWNER/MEMBER/COLLABORATOR (the same
#       TRUST_FILTER pr-labels.sh sync-check uses, #1373/#1444). Two rounds of
#       review hardened this:
#         - round 1 caught marker-matching on body CONTENT alone with no
#           authorship gate at all — any commenter, including an untrusted
#           external contributor (this scan's input is UNTRUSTED DATA), could
#           forge the markers around their own genuine pending-sign-off text
#           to suppress a real hold. Fix: require trusted authorship before
#           the marker check.
#         - round 2 caught the fence leg still being an unanchored substring
#           match even after that fix — a GitHub "Quote reply" of a real
#           verdict comment (which line-prefixes every quoted line with `> `)
#           still contains the literal text `sge-verdict` and was wrongly
#           excluded even from an UNTRUSTED, non-member quoter. Fix: split the
#           body on newlines and anchor `^` per line, so a `> ```sge-verdict`
#           quoted line — prefixed, not literally starting with the fence —
#           no longer matches; a real verdict comment's own (unprefixed) fence
#           line still does.
#       The association leg is required in the first place because this org's
#       PAT fallback (#862, solo-dev governance profile) posts every real
#       verdict under the operator's own MEMBER account, never a bot login
#       (verified against PRs #1980-1994) — a login/type-only filter would
#       never catch the bot's own comment here. A non-verdict MEMBER comment
#       with no marker still holds normally (only the marker+trust
#       combination excludes); an untrusted commenter's marker never exempts
#       anything, forged or not.
#   (b) comments authored by a bot-shaped login AND `user.type == "Bot"` (the
#       exact same predicate as (a)'s bot leg / `rl_bot_signal`, #688/#884)
#       are ALSO excluded unconditionally (content-independent) — defense-in-
#       depth for repos/modes that DO post as a real bot (App-token mode,
#       #862). Both exclusions run BEFORE the `.[-10:]` window slice (not
#       after) so an excluded pipeline comment never consumes a slot a
#       genuine human hold comment could otherwise occupy.
#   (d) the `.[-10:]` tail window applies ONLY to untrusted candidates
#       (sge#2780). Every remaining OWNER/MEMBER/COLLABORATOR comment is
#       scanned regardless of age, so 10+ later filler comments (trusted or
#       not) can never push a trusted sign-off-pending note out of the scan,
#       and trusted comments never consume an untrusted window slot. The
#       window still bounds untrusted authors. Every fail-closed path is
#       unchanged: a gh error, or a jq failure on the candidate stream,
#       returns hold:signoff-check-failed.
#   (c) the "sign-off ... pending" pattern is word-boundaried only — "pending"
#       no longer matches "impending"/"spending"/"depending". No proximity
#       bound: an earlier `.{0,40}` same-line bound was found (PR #2195
#       review) to false-negative on ordinary hold phrasing ("Sign-off ... is
#       still pending.", >40 chars apart) while its stated rationale ("an
#       unbounded match across an entire multi-paragraph finding body") was
#       itself incorrect — jq/Oniguruma's `.` never matches a newline under
#       the default flags, so the original `.*` was already same-line-only;
#       (a) and (b) are what actually fix #2188, not a proximity bound.
rl_hold_check() {
  local pr="$1" state="$2" repo draft hold sign
  repo=$(rl__repo) || { echo "hold:signoff-check-failed"; return 0; }
  # $STATE parse — a malformed/empty state is unverifiable: fail closed.
  draft=$(printf '%s' "$state" | jq -r '.draft' 2>/dev/null) \
    || { echo "hold:state-parse-failed"; return 0; }
  [ "$draft" = "true" ] && { echo "draft"; return 0; }
  { [ "$draft" = "null" ] || [ -z "$draft" ]; } && { echo "hold:state-parse-failed"; return 0; }
  hold=$(printf '%s' "$state" | jq -r \
    '[.labels[] | select(. == "hold" or . == "do-not-merge" or . == "needs-human" or . == "blocked")] | join(",")' 2>/dev/null) \
    || { echo "hold:state-parse-failed"; return 0; }
  # A lone `hold` may be policy-releasable (hold:hold) -- but only after the
  # sign-off-pending comment scan below has run, so a human's "sign-off
  # pending" comment still wins (PR #2752 review m1). Any other hold label
  # returns immediately, as before.
  if [ -n "$hold" ] && [ "$hold" != "hold" ]; then echo "hold:$hold"; return 0; fi
  # Comment scan — a gh error (rate-limit/403/network) is unverifiable: fail
  # closed. See the doc block above rl_hold_check for the full #2188 history;
  # this is the final, jq-and-gojq-verified filter. BOT_RE/PR_NUM injected via
  # env.* (gh api --jq has no --arg passthrough): BOT_RE is the exact
  # bot-shaped login regex rl_bot_signal uses, so the two never diverge (PR
  # #2195 review caught a hand-copied duplicate already drifting out of
  # sync); PR_NUM anchors the verdict heading to THIS PR's number so a
  # human's own ad-hoc hold comment that happens to start with the words
  # "## PR Review:" (but not naming this PR) is never mistaken for the
  # pipeline's own verdict (PR #2195 review, round 3).
  local bot_re; bot_re=$(rl_bot_login_regex)
  # --paginate (sge#2770 review): the scan gates a policy hold release, so a
  # human's comment past the first page must still be seen. Each page emits
  # one JSON object per candidate ({t: trusted?, b: body}); every trusted
  # candidate plus the last 10 untrusted ones across ALL pages are then tested
  # (sge#2780; a gh or jq failure is still unverifiable: fail closed).
  local cand cand_jq
  cand_jq='.[]
           | select(
               ((.user.type == "Bot") and ((.user.login // "") | test(env.BOT_RE; "i")))
               or ((((.author_association // "") | ascii_upcase) as $assoc | ($assoc == "OWNER" or $assoc == "MEMBER" or $assoc == "COLLABORATOR"))
                   and ((.body // "") | split("\n") | any(test("^## *PR Review: *#" + env.PR_NUM + "\\b|^```+sge-verdict"; "i"))))
               | not
             )
           | {t: (((.author_association // "") | ascii_upcase) as $a | ($a == "OWNER" or $a == "MEMBER" or $a == "COLLABORATOR")),
              b: (.body // "")}
           | tojson'
  if [ "$(sge_pr_host)" = azdo ]; then
    # Azure Repos (#3028): the same filter over the adapter's issue-comment-shaped
    # comments; fail closed on a read error. They carry no author_association:
    # every commenter holds repo contribute rights, so each is read as MEMBER -
    # scanned in full, never pushed out by the untrusted-only tail window below.
    # The read is captured first (no pipefail here): a failed read must be
    # "unverifiable", never an empty candidate set that reads as "ok".
    local acm
    acm=$(sge_pr_comments_json "$pr" 2>/dev/null) \
      || { echo "hold:signoff-check-failed"; return 0; }
    printf '%s' "$acm" | jq -e 'type == "array"' >/dev/null 2>&1 \
      || { echo "hold:signoff-check-failed"; return 0; }
    cand=$(printf '%s' "$acm" | jq -c '[.[] | . + {author_association: "MEMBER"}]' 2>/dev/null \
             | BOT_RE="$bot_re" PR_NUM="$pr" jq -r "$cand_jq" 2>/dev/null) \
      || { echo "hold:signoff-check-failed"; return 0; }
  else
  cand=$(BOT_RE="$bot_re" PR_NUM="$pr" gh api --paginate "repos/$repo/issues/$pr/comments" \
    --jq "$cand_jq" 2>/dev/null) \
    || { echo "hold:signoff-check-failed"; return 0; }
  fi
  # sge#2780: every trusted (OWNER/MEMBER/COLLABORATOR) candidate is scanned;
  # the `.[-10:]` tail window bounds ONLY untrusted candidates, so no volume of
  # later comments can push a trusted sign-off-pending note out of the scan.
  sign=$(printf '%s\n' "$cand" | { grep -v '^[[:space:]]*$' || true; } | jq -rs '
          [ .[] | select(type == "object") ] as $all
          | ([ $all[] | select(.t == true) ] + ([ $all[] | select(.t != true) ] | .[-10:]))
          | [ .[] | .b | select(type == "string")
           | select(test("\\bpending\\b.*\\bsign.?off\\b|\\bsign.?off\\b.*\\bpending\\b|\\bapprov\\w*\\b.*\\bpending\\b"; "i"))
          ] | first // ""' 2>/dev/null) \
    || { echo "hold:signoff-check-failed"; return 0; }
  [ -n "$sign" ] && { echo "hold:sign-off-pending-comment"; return 0; }
  [ -n "$hold" ] && { echo "hold:$hold"; return 0; }
  echo "ok"
}

# rl_ensure_closing_link <pr> <n> -- append `Fixes #n` to the PR body unless
# the link is already there or a closing keyword would be WRONG (issue #2241).
#
# THE #2241 DEFEAT PATH. This function used to append `Fixes #n` whenever its
# regex found no closing keyword. `Part of #n` does not match that regex, so a
# slice PR that sge-implement Phase 3/6 had deliberately marked `Part of #n`
# got `Fixes #n` appended here — silently re-introducing the exact auto-close
# this repo now fixes upstream. Any partial-delivery convention in the
# implementing skill is void unless this function honours it, because pr-review
# runs after sge-implement and writes last.
#
# No cross-repo prefix on any alternation below: a body reference to an ISSUE
# IN ANOTHER REPO (e.g. `Part of otherorg/otherrepo#$n`) is not a link to this
# repo's issue #$n and must not satisfy this same-repo linkage check.
#
# Three reasons to skip the append:
#   1. a CLOSING keyword for #n is already present  (original behaviour);
#   2. a deliberate NON-CLOSING reference to #n is present (`Part of #n`,
#      `Refs #n`, `Relates to #n`, ...) — the implementer has asserted this PR
#      is one slice of #n, and that assertion outranks this convenience;
#   3. #n carries a tracking/umbrella label — a mechanical check that does not
#      depend on anyone correctly self-assessing completeness, which is
#      precisely what failed in the incident.
#
# Fails toward NOT appending. If the label read fails we warn and skip, because
# the harm is asymmetric: a missing `Fixes #n` costs a human one manual close,
# whereas a wrong one closes an umbrella issue asserting capability that was
# never delivered.
#
# See sge-implement/references/close-keyword.md for the full rule.
rl_ensure_closing_link() {
  local pr="$1" n="$2" repo body labels tracking_raw label want
  # Azure Repos (#3028): GitHub `Fixes #n` keywords do not link work items there;
  # use `azdo-adapter.sh link-close-on-merge <work-item-id> <pr-url>` instead.
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_ensure_closing_link; return 1; fi
  repo=$(rl__repo) || return 1
  body=$(gh api "repos/$repo/pulls/$pr" --jq .body) || return 1

  # (1) Already closes #n — nothing to do.
  if printf '%s' "$body" | grep -qiE "(clos(e|es|ed)|fix(es|ed)?|resolv(e|es|ed))[[:space:]]+#$n([^0-9]|$)"; then
    return 0
  fi

  # (2) Deliberate non-closing reference — respect it, do not overwrite intent.
  if printf '%s' "$body" | grep -qiE "(part of|refs?|references|relate[sd]? to|related to|contributes to|towards?)[[:space:]]+#$n([^0-9]|$)"; then
    return 0
  fi

  # (3) Tracking/umbrella issue — never auto-close, whatever the body says.
  # `-` not `:-` so an explicitly-empty override disables the check instead of
  # silently restoring the default.
  tracking_raw="${SGE_TRACKING_LABELS-tracking,epic}"
  if [ -n "$tracking_raw" ]; then
    if ! labels=$(gh api "repos/$repo/issues/$n" --jq '[.labels[].name] | join("\t")'); then
      echo "rl_ensure_closing_link: cannot read labels for #$n; skipping closing-link append (fail-safe, #2241)" >&2
      return 0
    fi
    while IFS= read -r want || [ -n "$want" ]; do
      [ -n "$want" ] || continue
      # Exact match per label, never substring: a repo label named
      # `tracking-only` or `not-tracking` must not suppress a legitimate link.
      while IFS= read -r label || [ -n "$label" ]; do
        if [ "$label" = "$want" ]; then
          echo "rl_ensure_closing_link: #$n is labelled '$label' (tracking/umbrella); not adding a closing keyword (#2241)" >&2
          return 0
        fi
      done < <(printf '%s' "$labels" | tr '\t' '\n')
    done < <(printf '%s' "$tracking_raw" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  fi

  rl_gh pr edit "$pr" --repo "$repo" --body "$(printf '%s\n\nFixes #%s' "$body" "$n")"
}

# QA evidence (#732): sets QA_COMMENT (latest qa-audit-report comment body,
# "" when none) and QA_HEAD_SHA (the head the QA run actually exercised —
# empty when the block/field is missing, i.e. stale@unknown). UNTRUSTED DATA.
# Only a comment authored by the review identity counts (#3518, the same
# GL_TRUST_FILTER the sge-verdict readers apply, sge#2808: the wtp-sge App, or
# the REVIEW_DAEMON_TRUSTED_VERDICT_AUTHORS allow-list). A qa-audit-report
# comment from any other author is ignored, so QA_COMMENT is "" (qa_evidence:
# none) instead of a spoofed clean report, and is reported, never dropped
# silently: QA_IGNORED_COUNT / QA_IGNORED_AUTHORS / QA_IGNORED_LINE.
rl_qa_evidence() {
  local pr="$1" repo gl filter all
  repo=$(rl__repo) || return 1
  gl="$(dirname "${BASH_SOURCE[0]}")/gate-labels.sh"
  # shellcheck disable=SC2016  # $1 expands in the child bash, not here
  filter=$(bash -c '. "$1" >/dev/null 2>&1; printf "%s" "${GL_TRUST_FILTER:-}"' _ "$gl")
  [ -n "$filter" ] || { echo "rl_qa_evidence: cannot load GL_TRUST_FILTER from $gl" >&2; return 1; }
  if [ "$(sge_pr_host)" = azdo ]; then
    all=$(sge_pr_comments_json "$pr") || return 1   # Azure Repos (#3028)
  else
    all=$(gh api --paginate "repos/$repo/issues/$pr/comments?per_page=100") || return 1
  fi
  QA_COMMENT=$(printf '%s' "$all" | jq -rs \
    "[.[] | if type == \"array\" then .[] else . end | select($filter) | .body // \"\"
      | select(contains(\"qa-audit-report\"))] | last // \"\"") || return 1
  # Never drop evidence silently (#3518): count the qa-audit-report
  # comments ignored for an untrusted author and name the authors (logins
  # reduced to [A-Za-z0-9_.[]-]). The reviewer surfaces QA_IGNORED_LINE in
  # the verdict (phase4-evidence-gates.md 4.3c); it is also printed to stderr.
  local ign
  ign=$(printf '%s' "$all" | jq -rs \
    "[.[] | if type == \"array\" then .[] else . end
      | select((.body // \"\") | contains(\"qa-audit-report\")) | select(($filter) | not)
      | (.user.login // \"unknown\") | gsub(\"[^A-Za-z0-9_.\\\\[\\\\]-]\"; \"\")]
      | \"\\(length) \\(unique | join(\",\"))\"") || ign="unknown"
  QA_IGNORED_COUNT="${ign%% *}"
  QA_IGNORED_AUTHORS="${ign#* }"
  [ "$QA_IGNORED_AUTHORS" = "$ign" ] && QA_IGNORED_AUTHORS=""
  QA_IGNORED_LINE=""
  if [ "$QA_IGNORED_COUNT" != "0" ]; then
    QA_IGNORED_LINE="qa_evidence_ignored: ${QA_IGNORED_COUNT} report(s) from untrusted author(s): ${QA_IGNORED_AUTHORS:-unknown}"
    echo "rl_qa_evidence: $QA_IGNORED_LINE" >&2
  fi
  rl_qa_page_signals
}

# Parses the qa-audit-verdict block of QA_COMMENT (#3518). Uses the LAST
# fenced block (``` or ~~~, any length, optionally indented). The block ends
# only at a bare fence of the opener's character, at least as long, indented
# no more than the opener + 3, so an indented example fence inside it is
# content. Sets:
#   QA_HEAD_SHA        head_sha of that same block ("" when absent)
#   QA_CONSOLE_ERRORS / QA_PAGE_ERRORS / QA_NETWORK_FAILED
#     integers: list items under pages[].console_errors / page_errors /
#       network.failed (any quoting; a non-empty inline flow list counts >= 1)
#     ""        the block has no `pages:` key (a pre-#3518 report, or a run
#               that used no browser): not observed, never zero
#     unknown   more than one qa-audit-verdict fence (pasted output could plant
#               a clean block), or the parser failed
#     unparsed  `pages:` holds content the parser does not recognise
# Non-integer non-empty values are findings (phase4-evidence-gates.md 4.3c).
# Only counts leave the function; the untrusted message text never does.
rl_qa_page_signals() {
  local out rc
  out=$(printf '%s\n' "${QA_COMMENT:-}" | awk '
    function indent(s) { match(s, /^[[:space:]]*/); return RLENGTH }
    function reset() { sha = ""; pages = 0; inpages = 0; pnull = 0; netwait = 0; inpage = 0; mode = ""; bad = 0; n["c"] = 0; n["p"] = 0; n["f"] = 0 }
    # A signal key with no value and no "- " items is YAML null, not an empty
    # list: never report it as zero (CodeRabbit, #3541). Same for a bare
    # "pages:" with no entries and a bare "network:" with no "failed:" under it.
    function nullcheck() { if ((mode != "" && !items) || netwait) bad = 1; mode = ""; netwait = 0 }
    # Every page must carry all three signals; an omitted one is not zero.
    function pagecheck() { if (inpage && !(seen["c"] && seen["p"] && seen["f"])) bad = 1; inpage = 0 }
    function endpages() { nullcheck(); pagecheck(); inpages = 0 }
    function val(s) { sub(/^[^:]*:[[:space:]]*/, "", s); sub(/[[:space:]]+#.*$/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    function inline(m, v) {   # an inline value for a list key: "" opens a block list
      if (v == "") { mode = m; items = 0; return }
      mode = ""
      if (v ~ /^\[[[:space:]]*\]$/) return
      if (v ~ /^\[/) { n[m]++; return }
      bad = 1
    }
    { sub(/\r$/, "") }
    function opens(s, t) {   # remember the opener fence: char, length, indent
      oind = indent(s); t = s; sub(/^[[:space:]]*/, "", t); fc = substr(t, 1, 1)
      if (fc == "`") match(t, /^`+/); else match(t, /^~+/)
      fl = RLENGTH
    }
    function closes(s, t) {  # only a bare fence of the opener char, >= its length, indented <= opener + 3
      if (indent(s) > oind + 3) return 0
      t = s; sub(/^[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t)
      if (substr(t, 1, 1) != fc || length(t) < fl) return 0
      return (fc == "`") ? (t ~ /^`+$/) : (t ~ /^~+$/)
    }
    # Every verdict opener counts toward blocks, even one seen while a block is
    # still open, so a planted second fence still fails closed as "unknown".
    /^[[:space:]]*(```|~~~)[`~]*[[:space:]]*qa-audit-verdict[[:space:]]*$/ { inb = 1; blocks++; reset(); opens($0); next }
    # An indented example fence inside the verdict (e.g. ```js in a literal
    # requirement) is verdict content, not its end (CodeRabbit, #3541).
    inb && closes($0) { inb = 0; next }
    !inb { next }
    /^[[:space:]]*(#.*)?$/ { next }
    /^head_sha:/ { v = val($0); if (match(v, /^[0-9a-f]+/) && RLENGTH >= 7 && RLENGTH <= 40) sha = substr(v, 1, RLENGTH); next }
    /^pages:/ { pages = 1; inpages = 1; mode = ""; v = val($0); pnull = (v == ""); if (v != "" && v !~ /^\[[[:space:]]*\]$/) bad = 1; next }
    # A column-zero line usually means pages: has ended (a new top-level key
    # started). But valid YAML can align a sequence item ("- path: ...") with
    # its own "pages:" key at column zero too; while pages is open, a
    # column-zero "- " item is still one of its entries, not the end of it.
    /^[^[:space:]]/ && !(inpages && /^-([[:space:]]|$)/) { if (inpages) endpages(); next }
    !inpages { next }
    {
      ind = indent($0)
      pnull = 0
      if (mode != "") {
        if (ind >= keyind && $0 ~ /^[[:space:]]*-([[:space:]]|$)/) { n[mode]++; items++; next }
        if (ind > keyind) { if (!items) bad = 1; next }   # continuation of an item; before any item it is not a list
        nullcheck()
      }
      if ($0 ~ /^[[:space:]]*-([[:space:]]|$)/) {   # a new page entry
        pagecheck(); inpage = 1; seen["c"] = 0; seen["p"] = 0; seen["f"] = 0
      }
      line = $0; sub(/^[[:space:]]*-[[:space:]]+/, "", line); sub(/^[[:space:]]+/, "", line)
      key = line; sub(/:.*$/, "", key); v = val(line)
      netok = 0
      if (netwait) { netwait = 0; if (ind > netind && key == "failed") netok = 1; else bad = 1 }
      if (!inpage) bad = 1   # pages: holds a mapping, not a sequence of page entries
      keyind = ind
      if (line !~ /^[A-Za-z_]+:/) { bad = 1; next }
      if (key == "console_errors") { seen["c"] = 1; inline("c", v) }
      else if (key == "page_errors") { seen["p"] = 1; inline("p", v) }
      else if (key == "failed") { if (!netok) bad = 1; seen["f"] = 1; inline("f", v) }   # only as network.failed
      else if (key == "network") {
        if (v == "") { netwait = 1; netind = ind }
        if (v ~ /failed:/) seen["f"] = 1
        if (v != "" && v !~ /^\{[[:space:]]*failed:[[:space:]]*\[[[:space:]]*\][[:space:]]*\}$/) {
          if (v ~ /failed:[[:space:]]*\[/) n["f"]++; else bad = 1
        }
      }
      else if (key != "path") bad = 1
    }
    END {
      if (blocks > 1) { printf "%s unknown\n", (sha == "" ? "-" : sha); exit }
      if (!pages) { printf "%s none\n", (sha == "" ? "-" : sha); exit }
      if (inpages) endpages()
      if (pnull) bad = 1
      if (bad) { printf "%s unparsed\n", (sha == "" ? "-" : sha); exit }
      printf "%s %d %d %d\n", (sha == "" ? "-" : sha), n["c"], n["p"], n["f"]
    }')
  rc=$?
  local s a b c
  read -r s a b c <<< "$out"
  if [ "$rc" -ne 0 ] || [ -z "$out" ]; then
    QA_HEAD_SHA="" QA_CONSOLE_ERRORS=unknown QA_PAGE_ERRORS=unknown QA_NETWORK_FAILED=unknown
    return 0
  fi
  [ "$s" = "-" ] && s=""
  QA_HEAD_SHA="$s"
  case "$a" in
    none) QA_CONSOLE_ERRORS="" QA_PAGE_ERRORS="" QA_NETWORK_FAILED="" ;;
    unknown|unparsed) QA_CONSOLE_ERRORS="$a" QA_PAGE_ERRORS="$a" QA_NETWORK_FAILED="$a" ;;
    *) QA_CONSOLE_ERRORS="$a" QA_PAGE_ERRORS="$b" QA_NETWORK_FAILED="$c" ;;
  esac
}

# CHANGES_REQUESTED count across ALL reviews on the PR — must be 0 before
# arming auto-merge (a PR can carry two disagreeing reviews; arming off the
# most recent alone ships the defect the earlier one caught).
# CodeRabbit is left out: it only advises. Everyone else counts.
rl_changes_requested() {
  local pr="$1" repo
  repo=$(rl__repo) || return 1
  if [ "$(sge_pr_host)" = azdo ]; then
    # Azure Repos (#3028): the GitHub path counts every CHANGES_REQUESTED review,
    # so this counts BOTH the newest verdict artefact by the token identity
    # (`wait`/`reject`) AND every reviewer's own Wait/Reject vote (-5/-10), human
    # votes included. Either source unreadable is a non-zero exit (never "0"), so
    # the caller cannot arm on it.
    local vs votes origin n=0
    origin=$(git remote get-url origin 2>/dev/null) || return 1
    vs=$(bash "$_SGE_GHPR_AA" pr-verdict-status "$origin" "$pr" 2>/dev/null | tr -d '\r') || return 1
    case "$vs" in
      wait\ *|reject\ *) n=1 ;;
      approve\ *|none) ;;
      *) return 1 ;;
    esac
    votes=$(bash "$_SGE_GHPR_AA" pr-votes "$origin" "$pr" 2>/dev/null | tr -d '\r') || return 1
    votes=$(printf '%s' "$votes" | jq -r '[.[] | select(.vote < 0)] | length' 2>/dev/null) || return 1
    [[ "$votes" =~ ^[0-9]+$ ]] || return 1
    echo $((n + votes))
    return 0
  fi
  gh api "repos/$repo/pulls/$pr/reviews" --jq \
    '[.[] | select(.state == "CHANGES_REQUESTED" and .user.login != "coderabbitai[bot]")] | length'
}

# Count of failing checks on the PR head.
#
# Counts the FULL terminal-failure set, not a hand-rolled FAILURE/TIMED_OUT
# pair (issue #2212). A required check that ends CANCELLED / ACTION_REQUIRED /
# STARTUP_FAILURE / STALE is red to branch protection but was invisible to the
# old two-state allowlist, so Phase 7's `rl_failing_checks "$PR" > 0` read a
# cancelled gate as green CI and skipped the pr-fix handoff — fail-OPEN through
# correct-looking code. `skills/pr-monitor/monitor-lib.sh` already carries this
# same set as FAILING_CHECK_JQ (and warns against the two-state pair in its
# `named_failing_checks` comment); pr-review simply never inherited the fix.
# Kept in lockstep with it deliberately: both describe "what gh reports as a
# terminal non-success", which is a property of `gh`, not of either skill.
rl_failing_checks() {
  local pr="$1" repo
  repo=$(rl__repo) || return 1
  sge_gh_pr checks "$pr" --repo "$repo" --json state \
    --jq '[.[] | select(.state == "FAILURE" or .state == "TIMED_OUT"
                        or .state == "CANCELLED" or .state == "ACTION_REQUIRED"
                        or .state == "STARTUP_FAILURE" or .state == "STALE")] | length' 2>/dev/null
}

# Unresolved review threads, cursor-paginated to exhaustion (#717 — a single
# first:50 page misses threads on busy PRs). Prints a JSON array of
# {id, isResolved, comments:{nodes:[{databaseId, body, author}]}} nodes.
# Non-zero exit on ANY query failure — FAIL CLOSED: the caller must treat a
# failed query as unverifiable/BLOCK, never as zero unresolved threads.
rl_unresolved_threads() {
  local pr="$1" repo unresolved='[]' cursor="" page
  repo=$(rl__repo) || return 1
  # Azure Repos (#2985): active/pending PR threads in the same node shape,
  # fail-closed on any read error exactly like the GraphQL walk below.
  if [ "$(sge_pr_host)" = azdo ]; then
    bash "$_SGE_GHPR_AA" pr-threads "$(git remote get-url origin 2>/dev/null)" "$pr"
    return
  fi
  # Cheap pre-check (issue #973): most PRs carry zero review threads at all.
  # A single `first:1 { totalCount }` query is ~1 API call vs. the full
  # cursor-paginated walk below; when totalCount is exactly 0 there is
  # nothing to page through, so return the empty array immediately. This
  # does NOT weaken the fail-closed contract above: if the pre-check itself
  # fails (transport error, unparsable response, non-numeric totalCount) we
  # fall straight through to the full paginated walk — a failed pre-check
  # is never read as "0 unresolved", only a successful totalCount==0 is.
  local precheck
  if precheck=$(gh api graphql -f query='
      query($owner:String!,$repo:String!,$pr:Int!){
        repository(owner:$owner,name:$repo){ pullRequest(number:$pr){
          reviewThreads(first:1){ totalCount } } } }' \
      -f owner="${repo%/*}" -f repo="${repo#*/}" -F pr="$pr" \
      --jq '.data.repository.pullRequest.reviewThreads.totalCount' 2>/dev/null); then
    if [[ "$precheck" =~ ^[0-9]+$ ]] && [ "$precheck" -eq 0 ]; then
      printf '%s\n' '[]'
      return 0
    fi
  fi
  while :; do
    local args=(-f owner="${repo%/*}" -f repo="${repo#*/}" -F pr="$pr")
    [ -n "$cursor" ] && args+=(-f cursor="$cursor")
    page=$(gh api graphql -f query='
      query($owner:String!,$repo:String!,$pr:Int!,$cursor:String){
        repository(owner:$owner,name:$repo){ pullRequest(number:$pr){
          reviewThreads(first:50, after:$cursor){
            pageInfo{ hasNextPage endCursor }
            nodes{ id isResolved
              comments(first:1){ nodes{ databaseId body author{ login } } } } } } } }' \
      "${args[@]}" --jq '.data.repository.pullRequest.reviewThreads') || return 1
    unresolved=$(jq -c --argjson acc "$unresolved" \
      '$acc + [.nodes[] | select(.isResolved==false)]' <<<"$page") || return 1
    [ "$(jq -r '.pageInfo.hasNextPage' <<<"$page")" = "true" ] || break
    cursor=$(jq -r '.pageInfo.endCursor' <<<"$page")
  done
  printf '%s\n' "$unresolved"
}

# Internal: from a subagent's raw reply (stdin), print the last fenced
# (```-delimited) block that parses as a JSON ARRAY — or the whole reply if it
# is itself a bare JSON array — and exit 0. Prints nothing and exits 1 when no
# parseable structured findings array is present. CR-stripped so it behaves
# identically on CRLF and LF checkouts. UNTRUSTED DATA: the reply is parsed
# for shape only, never eval'd.
rl__findings_array() {
  local text block last=""
  text=$(cat)
  # awk emits each CLOSED fenced block's content, blocks separated by \x1e.
  # An unterminated fence emits nothing (fail toward not-run). Fence lines
  # (``` optionally + language) toggle in/out; \r is stripped per line.
  while IFS= read -r -d $'\x1e' block; do
    # skip empty/whitespace-only blocks before the (cheap) jq parse
    [ -n "${block//[$' \t\r\n']/}" ] || continue
    if jq -e 'type=="array"' >/dev/null 2>&1 <<<"$block"; then last="$block"; fi
  done < <(printf '%s\n' "$text" | awk '
    { sub(/\r$/, "") }
    /^[[:space:]]*```/ { if (inb) { printf "\x1e"; inb=0 } else { inb=1 }; next }
    inb { print }
  ')
  if [ -n "$last" ]; then jq -c . <<<"$last"; return 0; fi
  # Fallback: the entire reply is itself a bare JSON array.
  if jq -e 'type=="array"' >/dev/null 2>&1 <<<"${text//$'\r'/}"; then
    jq -c . <<<"${text//$'\r'/}"; return 0
  fi
  return 1
}

# Verify a dispatched review subagent ACTUALLY RAN before its (non-)result is
# folded into the Phase 5 aggregate verdict (#883). Observed twice in one
# session: a spawned specialist returned ZERO tool calls and a stray fragment
# of its own opening reasoning as its "result" — not a refusal, not an error,
# just silent non-work — and the parent's verdict trusted it as a clean pass,
# so the PR merged with an inaccurate section. Execution is judged by two
# signals, branched on whether the tool-count is known (see #1314 note below):
# a KNOWN 0-tool-call return is NON-EXECUTION; when the tool-count is unknown,
# a reply with no parseable structured findings array is NON-EXECUTION; either
# must be re-run (or the check done inline), never counted as a clean pass.
#
#   rl_reviewer_ran <tool_uses> [reply_file]
#     tool_uses  : the harness-reported tool-call count for the dispatched
#                  agent (integer), or "" / a non-numeric token when the
#                  dispatch surface reported none (then only the findings-array
#                  signal is used — the count cannot condemn what it cannot see)
#     reply_file : file holding the agent's raw reply; "-" or omitted = stdin
#
#   Prints:  ran | not-run:zero-tools | not-run:no-findings
#   Exit  :  0 when it ran (trustworthy); 1 otherwise (RE-RUN / do inline)
#
# FAILS CLOSED toward re-run: a wrong "ran" ships an unverified verdict (the
# exact #883 defect); a wrong "not-run" costs only one honest re-run. A genuine
# empty findings array `[]` from an agent that DID run tools is a real clean
# pass and is trusted — it is `[]` PLUS a zero tool count that is the trap.
# When tool_uses > 0 and the reply has non-whitespace content, a prose-only
# response (no JSON array) is ALSO accepted as ran — fixes the "[] -findings
# deadlock" where a truthful clean reviewer was blocked by not-run:no-findings
# even though it demonstrably ran tools and produced a coherent reply (#1314).
rl_reviewer_ran() {
  local tool_uses="${1:-}" reply_src="${2:--}" text
  # 1. Definitive non-execution: a KNOWN tool-use count of exactly 0.
  if [[ "$tool_uses" =~ ^[0-9]+$ ]] && [ "$tool_uses" -eq 0 ]; then
    echo "not-run:zero-tools"; return 1
  fi
  if [ "$reply_src" = "-" ]; then
    text=$(cat)
  else
    text=$(cat "$reply_src" 2>/dev/null) || { echo "not-run:no-findings"; return 1; }
  fi
  # 2. Known positive tool count + non-empty reply: the reviewer ran and
  #    produced a real response — accept it even without a JSON findings array.
  #    Fixes the "[] -findings deadlock" (#1314): a truthful clean reviewer
  #    that used tools but wrote prose (no JSON array) was blocked as
  #    not-run:no-findings even though it demonstrably executed.
  #    A 0-byte / whitespace-only reply is still treated as not-run regardless
  #    of tool count (a silent dispatch failure, not a clean verdict).
  if [[ "$tool_uses" =~ ^[0-9]+$ ]] && [ "$tool_uses" -gt 0 ]; then
    if [ -n "${text//[$' \t\r\n']/}" ]; then
      echo "ran"; return 0
    fi
    echo "not-run:no-findings"; return 1
  fi
  # 3. Unknown tool count: the structured findings array is the only execution
  #    signal — no array means the reply is the #883 stray-reasoning fragment
  #    or a 0-byte dispatch failure.
  if ! printf '%s' "$text" | rl__findings_array >/dev/null; then
    echo "not-run:no-findings"; return 1
  fi
  echo "ran"; return 0
}

# --- Mechanical attestation ledger (issue #883) ------------------------------
# rl_reviewer_ran is a correct pure function, but NOTHING forced the review
# procedure to call it: pr-labels.sh — the only real merge-gate script — had
# zero reference to it, so an orchestrating agent could skip the check exactly
# as in the original #883 incident and `pass` would still succeed. Prose-only
# "you must call the guard" restrictions demonstrably fail on dispatched agents
# (the same lesson as #754). These helpers make the guard MECHANICAL: every
# dispatched Layer 2/3 reviewer is recorded as PENDING when dispatched, and can
# only be cleared to ATTESTED by clearing rl_reviewer_ran. `pr-labels.sh pass`
# refuses (exit 5) while any PENDING reviewer remains — the same shape as the
# SGE_REVIEW_ADVISORY exit-4 backstop that #754 added to this exact flow.
#
# The ledger is a per-PR append-only file keyed by repo+PR under a session-
# stable dir (SGE_REVIEW_STATE_DIR, else TMPDIR/TEMP, else /tmp). A reviewer is
# PENDING when it has a `dispatch` line with no later `attest` line for the same
# id. NO dispatch record => 0 pending => an inline / no-fan-out review passes
# untouched (small PRs reviewed without specialists are unaffected). pr-labels.sh
# reads this same file+format directly (it does not source this lib); the path
# and awk logic are mirrored there and MUST stay in sync — see pr-labels.sh
# `_attest_pending` / `_ATTEST_FILE`.
rl__attest_file() {
  local pr="${1:?rl__attest_file: pr required}"
  # A daemon-injected ledger (SPEC-090): repo slug, PR and head are in its name.
  if [ -n "${SGE_REVIEW_ATTEST_FILE:-}" ]; then printf '%s' "$SGE_REVIEW_ATTEST_FILE"; return 0; fi
  local dir="${SGE_REVIEW_STATE_DIR:-${TMPDIR:-${TEMP:-/tmp}}}"
  local repo="${GH_REPO:-local}"
  repo="${repo//[^A-Za-z0-9._-]/_}"   # flatten owner/repo → owner_repo for a filename
  printf '%s/sge-review-attest.%s.%s' "$dir" "$repo" "$pr"
}

# rl__attest_ready <file> -- before ANY ledger write: a daemon-injected ledger's
# directory is created (0700) and verified (a real directory, not a symlink, owned
# by this user, no group/other access); failure is LOUD (stderr + return 1), never
# silent. A legacy (non-injected) ledger keeps the old best-effort mkdir.
rl__attest_ready() {
  local f="$1" d perm
  d=$(dirname "$f")
  if [ -z "${SGE_REVIEW_ATTEST_FILE:-}" ]; then mkdir -p "$d" 2>/dev/null; return 0; fi
  mkdir -p -m 700 "$d" 2>/dev/null
  perm=$(stat -c %a "$d" 2>/dev/null || stat -f %Lp "$d" 2>/dev/null)
  if [ -d "$d" ] && [ ! -L "$d" ] && [ -O "$d" ] && [ "${perm: -2}" = "00" ]; then return 0; fi
  echo "rl_attest: the attestation directory $d cannot be created or trusted (not a real 0700 directory owned by this user) -- the #883 attestation would silently never engage" >&2
  return 1
}

# rl_attest_reset <pr> — start a clean ledger for a fresh review pass. Lines the
# DAEMON wrote (dispatch<TAB><id><TAB>daemon) survive the reset.
rl_attest_reset() {
  local pr="${1:?rl_attest_reset: pr required}" f keep=""
  f=$(rl__attest_file "$pr") || return 1
  rl__attest_ready "$f" || return 1
  [ -f "$f" ] && keep=$(grep -E $'^dispatch\t[^\t]*\tdaemon$' "$f" 2>/dev/null || true)
  if [ -n "$keep" ]; then printf '%s\n' "$keep" > "$f" 2>/dev/null || return 1; else : > "$f" 2>/dev/null || return 1; fi
}

# rl_reviewer_dispatch <pr> <agent_id> — record a dispatched reviewer as PENDING.
# Call this in the SAME message that spawns each Layer 2/3 specialist.
rl_reviewer_dispatch() {
  local pr="${1:?rl_reviewer_dispatch: pr required}" id="${2:?rl_reviewer_dispatch: agent id required}" f
  f=$(rl__attest_file "$pr") || return 1
  rl__attest_ready "$f" || return 1
  printf 'dispatch\t%s\n' "$id" >> "$f" || return 1
}

# rl_reviewer_resolve_model <pr> <agent_id> <role> [--security|--class C|--override ID]
# Resolve the concrete model id for a dispatched lane via resolve-model.sh (#3035),
# record it in the ledger (`model<TAB><id><TAB><model>`), and print it. Non-zero =
# the lane must NOT be spawned (leave it PENDING). `pass` refuses a locally
# dispatched @security-auditor with no recorded deep-class model (pr-labels.sh).
rl_reviewer_resolve_model() {
  local pr="${1:?rl_reviewer_resolve_model: pr required}" id="${2:?rl_reviewer_resolve_model: agent id required}"
  local role="${3:?rl_reviewer_resolve_model: role required}" f m
  shift 3
  f=$(rl__attest_file "$pr") || return 1
  m=$(bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/resolve-model.sh" --role "$role" "$@") || return 1
  rl__attest_ready "$f" || return 1
  printf 'model\t%s\t%s\n' "$id" "$m" >> "$f" || return 1
  printf '%s\n' "$m"
}

# rl_reviewer_attest <pr> <agent_id> <tool_uses> [reply_file] — verify + clear.
# Runs rl_reviewer_ran; on `ran` marks the reviewer ATTESTED (exit 0). Otherwise
# leaves it PENDING and returns 1 (so `pass` stays blocked until it is re-run).
# Prints the rl_reviewer_ran verdict (ran | not-run:zero-tools | not-run:no-findings).
rl_reviewer_attest() {
  local pr="${1:?rl_reviewer_attest: pr required}" id="${2:?rl_reviewer_attest: agent id required}"
  local tool_uses="${3:-}" reply="${4:--}" f verdict rc
  f=$(rl__attest_file "$pr") || return 1
  verdict=$(rl_reviewer_ran "$tool_uses" "$reply"); rc=$?
  if [ "$rc" -eq 0 ]; then
    rl__attest_ready "$f" || return 1
    # The dispatch's nonce (SPEC-090) rides on the attest line when the daemon set one.
    if [ -n "${SGE_REVIEW_ATTEST_NONCE:-}" ]; then
      printf 'attest\t%s\t%s\n' "$id" "$SGE_REVIEW_ATTEST_NONCE" >> "$f" || return 1
    else
      printf 'attest\t%s\n' "$id" >> "$f" || return 1
    fi
  fi
  printf '%s\n' "$verdict"
  return "$rc"
}

# rl_attest_pending <pr> — count reviewers dispatched but not yet attested.
rl_attest_pending() {
  local pr="${1:?rl_attest_pending: pr required}" f
  f=$(rl__attest_file "$pr") || { echo 0; return 0; }
  [ -f "$f" ] || { echo 0; return 0; }
  awk -F'\t' -v inj="${SGE_REVIEW_ATTEST_FILE:+1}" -v nonce="${SGE_REVIEW_ATTEST_NONCE:-}" '
    $1=="dispatch" { pend[$2]=1 }
    $1=="attest"   { if (inj != "1" || (nonce != "" && NF == 3 && $3 == nonce)) delete pend[$2] }
    END { n=0; for (a in pend) n++; print n }
  ' "$f" 2>/dev/null || echo 0
}

# ---------------------------------------------------------------------------
# App-identity review mode (issue #862).
#
# The whole pipeline builds AND reviews under one shared human gh identity, so
# GitHub blocks self-approval: every verdict degrades to a comment + the
# pr-reviewed label, and required-review branch protection is unusable because
# builder and reviewer are the same account. When the wtp-sge GitHub App's
# credentials are present in the environment, these helpers post the verdict as
# a REAL PR review authored by the App — a distinct identity from the human
# builder — so an APPROVE satisfies required-review branch protection and the
# builder != reviewer separation is visible in GitHub's own review model. When
# no App credentials are present the helpers fall back automatically (and
# loudly) to the current PAT/bot path.
#
# SECURITY: every credential is read from the environment ONLY (secrets-manager-injected);
# nothing is hardcoded. Recognised vars (any one route enables App mode):
#   SGE_REVIEW_APP_TOKEN            a pre-minted installation access token
#                                   (e.g. from actions/create-github-app-token) --
#                                   preferred; needs no private-key handling here.
#   SGE_REVIEW_APP_ID +            mint-it-here route: App (client) id, the App
#   SGE_REVIEW_APP_PRIVATE_KEY      private key as literal PEM in the env, OR
#     (or _PRIVATE_KEY_FILE) +      SGE_REVIEW_APP_PRIVATE_KEY_FILE pointing at it,
#   SGE_REVIEW_APP_INSTALLATION_ID  and the installation id on the target org.
# The private key, if passed literally, is written to a umask-077 temp file only
# for the openssl call and removed immediately. Tokens are passed to a single
# child process via GH_TOKEN and never echoed.

# Back-compat alias (SGD -> SGE rebrand): the App-credential secrets on this
# repo (and any consumer that hasn't rotated yet) are still provisioned under
# the pre-rename SGD_REVIEW_APP_* names -- a secret rename is an out-of-band
# admin action, not something a source diff can do. Alias them into the
# canonical SGE_REVIEW_APP_* names here, ONCE, so every helper below keeps
# working under either naming convention without a silent, unannounced
# downgrade to PAT mode (which would quietly disable the builder != reviewer
# separation-of-duties control, issue #862).
: "${SGE_REVIEW_APP_TOKEN:=${SGD_REVIEW_APP_TOKEN:-}}"
: "${SGE_REVIEW_APP_ID:=${SGD_REVIEW_APP_ID:-}}"
: "${SGE_REVIEW_APP_PRIVATE_KEY:=${SGD_REVIEW_APP_PRIVATE_KEY:-}}"
: "${SGE_REVIEW_APP_PRIVATE_KEY_FILE:=${SGD_REVIEW_APP_PRIVATE_KEY_FILE:-}}"
: "${SGE_REVIEW_APP_INSTALLATION_ID:=${SGD_REVIEW_APP_INSTALLATION_ID:-}}"

# rl_review_identity -- print the review identity mode: "app" or "pat".
# app  = a complete App credential route is present in the env.
# pat  = no (or incomplete) App credentials -- fall back to the shared gh user;
#        the fallback is LOGGED to stderr (issue #862 asks for it to be logged).
rl_review_identity() {
  if [ -n "${SGE_REVIEW_APP_TOKEN:-}" ]; then
    echo "pr-review: App-token mode -- pre-minted installation token present; verdict posts as the wtp-sge App (builder != reviewer, issue #862)" >&2
    printf 'app\n'; return 0
  fi
  if [ -n "${SGE_REVIEW_APP_ID:-}" ] \
     && { [ -n "${SGE_REVIEW_APP_PRIVATE_KEY:-}" ] || [ -n "${SGE_REVIEW_APP_PRIVATE_KEY_FILE:-}" ]; } \
     && [ -n "${SGE_REVIEW_APP_INSTALLATION_ID:-}" ]; then
    echo "pr-review: App-token mode -- will mint an installation token from wtp-sge App credentials (builder != reviewer, issue #862)" >&2
    printf 'app\n'; return 0
  fi
  echo "pr-review: no complete wtp-sge App credentials in env -- falling back to PAT/bot review identity; self-approval is blocked so the verdict lands as comment + pr-reviewed label (issue #862)" >&2
  printf 'pat\n'
}

# rl__b64url -- read stdin, emit base64url with no padding (JWT segment encoding).
rl__b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# rl_app_jwt -- print an RS256-signed GitHub App JWT built from SGE_REVIEW_APP_ID
# and the App private key (PEM literal in SGE_REVIEW_APP_PRIVATE_KEY, or the file
# named by SGE_REVIEW_APP_PRIVATE_KEY_FILE). exp is 9 minutes out (< GitHub's
# 10-minute max) with a 60s backdated iat for clock skew. Fails CLOSED (non-zero,
# no output) when openssl, the App id, or the key is missing / signing fails.
rl_app_jwt() {
  local app_id keyfile cleanup="" now iat exp header payload signing_input sig
  app_id="${SGE_REVIEW_APP_ID:-}"
  [ -n "$app_id" ] || { echo "rl_app_jwt: SGE_REVIEW_APP_ID unset -- cannot build App JWT" >&2; return 1; }
  command -v openssl >/dev/null 2>&1 || { echo "rl_app_jwt: openssl not found -- cannot sign App JWT" >&2; return 1; }
  if [ -n "${SGE_REVIEW_APP_PRIVATE_KEY_FILE:-}" ]; then
    keyfile="${SGE_REVIEW_APP_PRIVATE_KEY_FILE}"
    [ -r "$keyfile" ] || { echo "rl_app_jwt: private-key file not readable: $keyfile" >&2; return 1; }
  elif [ -n "${SGE_REVIEW_APP_PRIVATE_KEY:-}" ]; then
    keyfile="$(mktemp)" || return 1
    cleanup="$keyfile"
    ( umask 077; printf '%s\n' "${SGE_REVIEW_APP_PRIVATE_KEY}" > "$keyfile" )
    # Windows/MSYS: openssl is a native binary and cannot resolve a POSIX-style
    # /tmp/... path from Git Bash's mktemp -- translate to a Windows path
    # first (issue #2506). No-op (cygpath absent) on Linux/macOS.
    command -v cygpath >/dev/null 2>&1 && keyfile="$(cygpath -w "$keyfile")"
  else
    echo "rl_app_jwt: no private key (set SGE_REVIEW_APP_PRIVATE_KEY or _PRIVATE_KEY_FILE)" >&2; return 1
  fi
  now=$(date +%s); iat=$((now - 60)); exp=$((now + 540))
  header=$(printf '{"alg":"RS256","typ":"JWT"}' | rl__b64url)
  payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "$iat" "$exp" "$app_id" | rl__b64url)
  signing_input="${header}.${payload}"
  sig=$(printf '%s' "$signing_input" | openssl dgst -sha256 -sign "$keyfile" 2>/dev/null | rl__b64url)
  [ -n "$cleanup" ] && rm -f "$cleanup"
  [ -n "$sig" ] || { echo "rl_app_jwt: openssl signing failed (bad/unsupported key?)" >&2; return 1; }
  printf '%s.%s\n' "$signing_input" "$sig"
}

# rl_app_installation_token -- print an installation access token for the wtp-sge
# App. If SGE_REVIEW_APP_TOKEN is set it is returned verbatim (no network). Else
# it mints a JWT (rl_app_jwt) and exchanges it at
# POST /app/installations/{id}/access_tokens via curl. Fails CLOSED on any error.
rl_app_installation_token() {
  if [ -n "${SGE_REVIEW_APP_TOKEN:-}" ]; then
    printf '%s\n' "${SGE_REVIEW_APP_TOKEN}"; return 0
  fi
  local inst jwt resp tok api
  inst="${SGE_REVIEW_APP_INSTALLATION_ID:-}"
  [ -n "$inst" ] || { echo "rl_app_installation_token: SGE_REVIEW_APP_INSTALLATION_ID unset" >&2; return 1; }
  command -v curl >/dev/null 2>&1 || { echo "rl_app_installation_token: curl not found -- cannot exchange JWT for a token" >&2; return 1; }
  jwt=$(rl_app_jwt) || return 1
  api="${GITHUB_API_URL:-https://api.github.com}"
  # The JWT goes to curl on stdin (-H @-), never in argv: /proc/<pid>/cmdline is
  # readable by every local user, a review agent included (sge#3668).
  resp=$(printf 'Authorization: Bearer %s\n' "$jwt" | curl -sS -X POST \
    -H @- \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "${api}/app/installations/${inst}/access_tokens" 2>/dev/null) || {
      echo "rl_app_installation_token: token-exchange request failed" >&2; return 1; }
  tok=$(printf '%s' "$resp" | jq -r '.token // empty' 2>/dev/null)
  [ -n "$tok" ] || { echo "rl_app_installation_token: token exchange returned no token (check App perms/installation id)" >&2; return 1; }
  printf '%s\n' "$tok"
}

# ---------------------------------------------------------------------------
# App-auth by DEFAULT for gh transport (issue #1149, fix #1 — the biggest
# lever). #862 already mints the wtp-sge App installation token, but only
# rl_post_verdict consumes it; every other gh call in the pipeline still draws
# on the shared human PAT's 5000/hr REST quota. The wtp-sge App installation
# token carries the 15000/hr App-installation tier — 3x headroom before any
# other rate-limit mitigation matters. These two helpers let any call site
# route a gh call through the App token when it is available, falling back
# (loudly, once) to the ambient PAT when it is not — WITHOUT changing the
# review IDENTITY contract: rl_review_identity / rl_post_verdict still decide
# who AUTHORS a review; this only decides which token pays for the API calls.
#
# SECURITY: the token is obtained via rl_app_installation_token (env-only
# credentials, #862) and passed to a single child gh process via GH_TOKEN. It
# is never echoed to stdout, logged, or written to disk here.
#
# rl_app_token_cached -- print a usable App installation token, memoised for
# the life of this shell so a burst of rl_gh calls mints at most one token
# (installation tokens are valid ~1h; a single dispatch is far shorter). Prints
# nothing and returns non-zero when no App credentials are present OR minting
# fails — the caller then falls back to the ambient PAT. The cache holds only a
# SUCCESSFUL token; a failure is not memoised, so a transient mint error does
# not wedge the whole run onto the PAT path.
rl_app_token_cached() {
  if [ -n "${RL_APP_TOKEN_CACHE:-}" ]; then
    printf '%s\n' "${RL_APP_TOKEN_CACHE}"; return 0
  fi
  # Only attempt when App mode is actually configured (avoid a doomed mint +
  # noisy fallback log on every single gh call in a PAT-only environment).
  [ "$(rl_review_identity 2>/dev/null)" = "app" ] || return 1
  local tok
  tok=$(rl_app_installation_token 2>/dev/null) || return 1
  [ -n "$tok" ] || return 1
  RL_APP_TOKEN_CACHE="$tok"
  printf '%s\n' "$tok"
}

# shellcheck source=skills/pr-review/app-identity.sh
. "$(dirname "${BASH_SOURCE[0]:-$0}")/app-identity.sh"

# rl_gh <gh-args...> -- run `gh` with the wtp-sge App installation token as
# GH_TOKEN when available (15k/hr App tier), else transparently with the
# ambient auth (PAT/GH_TOKEN already in the environment — 5k/hr). Drop-in for a
# bare `gh` call: `rl_gh api ...`, `rl_gh pr view ...`. The fallback to PAT is
# logged ONCE per shell (RL_APP_TOKEN_PAT_WARNED guard) so a PAT-only run does
# not spam a line per call. Exit status and stdout/stderr are gh's, untouched,
# so existing capture/parse logic at call sites is unaffected.
rl_gh() {
  local tok
  if tok=$(rl_app_token_cached); then
    GH_TOKEN="$tok" gh "$@"
    return $?
  fi
  # Required and no token: refuse EVERY call, so nothing has to tell a read from
  # a write. Targets come from whole arguments only, never from field values.
  local a prev="" targets=()
  for a in "$@"; do
    case "$prev" in --repo|-R) targets+=("$a") ;; esac
    [[ "$a" =~ ^/?repos/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(/|\?|$) ]] && targets+=("${BASH_REMATCH[1]}")
    prev="$a"
  done
  if sge_app_required ${targets[@]+"${targets[@]}"}; then
    sge_refuse_login_write rl_gh; return 9
  fi
  if [ -z "${RL_APP_TOKEN_PAT_WARNED:-}" ]; then
    echo "rl_gh: no wtp-sge App token available -- using ambient PAT auth (5000/hr REST tier). Set SGE_REVIEW_APP_* to get the 15000/hr App tier (issue #1149)." >&2
    RL_APP_TOKEN_PAT_WARNED=1
  fi
  gh "$@"
}

# rl_verdict_body_pr <body> -- print the PR number the verdict body declares in
# its machine-readable `sge-verdict` block (`pr: <number>` line, SKILL.md Phase
# 5), or nothing if the body carries no such marker (issue #1667). Reads the
# FIRST `pr:` line only — the verdict block is authoritative and appears once.
# Tolerant of leading whitespace and `pr:`/`pr :` spacing; extracts digits only.
rl_verdict_body_pr() {
  local body="${1:-}"
  printf '%s\n' "$body" \
    | grep -ioE '^[[:space:]]*pr[[:space:]]*:[[:space:]]*#?[0-9]+' \
    | head -n1 \
    | grep -oE '[0-9]+' || true
}

# rl_verdict_pr_mismatch <pr> <body> -- exit 0 (TRUE, "mismatch") when the body
# declares a `pr:` marker that is a DIFFERENT PR from <pr>; exit 1 (FALSE) when
# it matches OR when the body carries no marker at all (issue #1667). Fails
# CLOSED only on a positive mismatch — a marker-less body (advisory one-liner,
# ad-hoc comment) is never blocked, so the guard cannot wedge legitimate posts.
rl_verdict_pr_mismatch() {
  local pr="${1:?rl_verdict_pr_mismatch: pr required}" body="${2:-}" body_pr
  body_pr=$(rl_verdict_body_pr "$body")
  [ -n "$body_pr" ] || return 1        # no marker → not a mismatch
  [ "$body_pr" = "$pr" ] && return 1   # marker matches → not a mismatch
  return 0                             # marker names a different PR → mismatch
}

# rl__verdict_block <body> -- print the content of the FIRST fenced
# sge-verdict block in <body>, nothing when no such fence exists. Field
# parsers below scope to this block so a matching-shaped line elsewhere in the
# body (quoted issue text, an earlier example) can never spoof a parsed value.
# The opener matches the FULL CommonMark fence family -- three-or-more
# backticks OR tildes (```sge-verdict, ````sge-verdict, ~~~sge-verdict) --
# case-insensitively and tolerating a trailing info string, so no valid
# GitHub-rendered fence variant can silently opt the guard out (the PR #1924
# review found tilde/long fences failed the guard OPEN). The closer must use
# the SAME delimiter character with at least the opener's run length (the
# CommonMark closing rule), so a stray ``` line inside a ~~~ block stays
# content. NOTE: first-fence extraction alone is spoofable by a DECOY fence
# placed before the real one -- rl_verdict_findings_unverified therefore fails
# closed on any multi-fence body (see rl__verdict_fence_count).
# The body is UNTRUSTED DATA -- extracted lines only, never eval'd.
#
# HTML-comment tracking (issue #2331, bypass 10 -- docs/schemas/
# sge-verdict-block.md). A fence opener hidden inside `<!-- ... -->` is
# invisible in the rendered view (CommonMark), so it must never be treated as
# a real verdict fence and its content must never be extracted/trusted.
# check-review-independence.sh's verdict_scan already tracks comment spans
# this way; this mirrors it exactly (same three-clause state machine,
# evaluated before fence-opener detection) so this function stays in parity
# with both verdict_scan and its own sibling rl__verdict_fence_count (fixed
# under this same issue) per the schema doc's "Implementations" table.
#
# The comment clauses are gated on `!inb` (issue #2371, narrower sibling of
# #2368): CommonMark only recognises `<!-- ... -->` as an HTML-comment span
# OUTSIDE an open code fence -- inside one it is literal fence content, same
# as any other text. Running the comment clauses unconditionally (BEFORE
# checking `inb`) let a `<!--`/`-->` pair that straddled a genuine fence's
# CLOSER swallow that closer as "still in a comment", silently merging the
# fence with whatever real sge-verdict fence followed it -- instead of
# leaving both fences intact so `rl__verdict_fence_count`'s multi-fence
# ambiguity check (already correct; it has no `inb` state) can fail closed.
rl__verdict_block() {
  printf '%s\n' "${1:-}" | awk '
    { sub(/\r$/, "") }
    !inb && in_comment {
      if ($0 ~ /-->/) { in_comment = 0 }
      next
    }
    !inb && /<!--/ && !/-->/ {
      in_comment = 1
      next
    }
    !inb && /<!--/ && /-->/ {
      next
    }
    !inb {
      if (tolower($0) ~ /^[[:space:]]*(```+|~~~+)sge-verdict([[:space:]].*)?$/) {
        line = $0; sub(/^[[:space:]]*/, "", line)
        dc = substr(line, 1, 1); dl = 0
        while (substr(line, dl + 1, 1) == dc) dl++
        inb = 1
      }
      next
    }
    {
      line = $0; sub(/^[[:space:]]*/, "", line)
      rl = 0
      while (substr(line, rl + 1, 1) == dc) rl++
      if (rl >= dl && rl >= 3 && substr(line, rl + 1) ~ /^[[:space:]]*$/) exit
      print
    }
  '
}

# rl__verdict_fence_count <body> -- print the number of sge-verdict fence
# openers in <body> across the WHOLE fence family (```+ or ~~~+ openers,
# case-insensitive, info-string tolerant). >1 means the body is ambiguous: a
# decoy fence with clean counts placed before the real verdict -- including a
# MIXED-delimiter decoy (a ~~~ decoy before a ``` real fence) -- would control
# the first-fence parse, so the findings guard treats any multi-fence body as
# unverifiable (fail closed).
#
# HTML-comment tracking (issue #2331, bypass 10 -- docs/schemas/
# sge-verdict-block.md). A fence opener hidden inside `<!-- ... -->` is
# invisible in the rendered view (CommonMark), so it must never count as a
# verdict candidate. check-review-independence.sh's verdict_scan already
# tracks comment spans this way; this mirrors it exactly (same three-clause
# state machine, evaluated before fence-opener detection) so the two parsers
# stay in parity per the schema doc's "Implementations" table.
#
# Leading whitespace is capped at 0-3 chars (not unbounded): CommonMark
# treats 4+ leading spaces as an indented code block, not a fence -- this
# matches check-review-independence.sh's opener regex and the canonical
# schema (docs/schemas/sge-verdict-block.md, bypass 10; issue #2332).
#
# The cap is enforced via a plain-string length check (not a `{0,3}` regex
# interval) on purpose (issue #2391): mawk 1.3.4's regex compiler panics
# ("REcompile() - panic: values still on machine stack") when a bounded
# interval expression is combined with this pattern's alternation + optional
# trailing group in one regex -- reproduced deterministically in CI's
# ubuntu-24.04 mawk job, silently emptying the fence count and opening the
# decoy-fence guard. Splitting the whitespace cap out into ordinary string
# ops (safe under both gawk and mawk) avoids the crash while keeping
# identical CommonMark semantics.
rl__verdict_fence_count() {
  printf '%s\n' "${1:-}" | awk '
    { sub(/\r$/, "") }
    in_comment {
      if ($0 ~ /-->/) { in_comment = 0 }
      next
    }
    /<!--/ && !/-->/ {
      in_comment = 1
      next
    }
    /<!--/ && /-->/ {
      next
    }
    {
      ws = $0; sub(/[^ \t].*$/, "", ws)
      if (length(ws) > 3) next
      body = $0; sub(/^[[:space:]]*/, "", body)
      if (tolower(body) ~ /^(```+|~~~+)sge-verdict([[:space:]].*)?$/) n++
    }
    END { print n + 0 }
  '
}

# rl_verdict_findings_total <body> -- print blockers+majors+minors summed from
# the body's sge-verdict block, or nothing when the block carries no complete
# count triple (marker-less/advisory/legacy bodies). Digits-only extraction of
# the FIRST occurrence of each field inside the fence; counts are forced
# decimal (10#) so a zero-padded `blockers: 08` can neither error the
# arithmetic (emptying the total and failing the guard OPEN) nor miscount as
# octal.
rl_verdict_findings_total() {
  local body="${1:-}" block b m n
  block=$(rl__verdict_block "$body")
  [ -n "$block" ] || return 0
  b=$(printf '%s\n' "$block" | grep -ioE '^[[:space:]]*blockers[[:space:]]*:[[:space:]]*[0-9]+' | head -n1 | grep -oE '[0-9]+')
  m=$(printf '%s\n' "$block" | grep -ioE '^[[:space:]]*majors[[:space:]]*:[[:space:]]*[0-9]+'   | head -n1 | grep -oE '[0-9]+')
  n=$(printf '%s\n' "$block" | grep -ioE '^[[:space:]]*minors[[:space:]]*:[[:space:]]*[0-9]+'   | head -n1 | grep -oE '[0-9]+')
  [ -n "$b" ] && [ -n "$m" ] && [ -n "$n" ] || return 0
  printf '%s\n' "$((10#$b + 10#$m + 10#$n))"
}

# rl_verdict_findings_ref <body> -- print the `findings_comment:` value declared
# in the body's sge-verdict block (issue #1858): a comment URL, `inline`, or
# `none`; nothing when the field is absent (legacy bodies) or there is no fence.
rl_verdict_findings_ref() {
  local body="${1:-}"
  rl__verdict_block "$body" \
    | grep -ioE '^[[:space:]]*findings_comment[[:space:]]*:[[:space:]]*[^[:space:]]+' \
    | head -n1 \
    | sed -E 's/^[[:space:]]*[Ff][Ii][Nn][Dd][Ii][Nn][Gg][Ss]_[Cc][Oo][Mm][Mm][Ee][Nn][Tt][[:space:]]*:[[:space:]]*//'
}

# rl_post_findings_comment <pr> [file|-] -- post the findings comment and VERIFY
# it exists before reporting success (issue #1858). The #1849 residual: a
# dispatch that succeeds posts its verdict, but the SEPARATE findings-comment
# POST fails silently -- the daemon's artefact check requires only the
# sge-verdict fence, so the run reads as complete while the actionable findings
# were never delivered. Verification norm: a POST that "ran" is not a comment
# that EXISTS -- so after the POST this reads the comment back by id
# (independent GET) and only then prints the comment URL. FAILS CLOSED (non-zero,
# no output) on POST failure, a response with no numeric id, read-back failure,
# an empty read-back body, or an empty input body. The caller (SKILL.md Phase 6)
# must react to a failure by folding the findings INTO the verdict body
# (`findings_comment: inline`) -- never by posting the verdict as if the
# findings had landed.
rl_post_findings_comment() {
  local pr="${1:?rl_post_findings_comment: pr required}" src="${2:--}" repo body resp cid readback url
  repo=$(rl__repo) || return 1
  # Azure Repos (#2989): delivery is verified against a GitHub issue-comment URL
  # (rl_verdict_findings_unverified), which has no Azure equivalent - fail closed
  # so the caller folds the findings INTO the verdict body (`findings_comment: inline`).
  if [ "$(sge_pr_host)" = azdo ]; then
    echo "rl_post_findings_comment: findings-comment delivery cannot be verified on Azure Repos - fold the findings inline (findings_comment: inline)" >&2
    return 1
  fi
  if [ "$src" = "-" ]; then
    body=$(cat)
  else
    body=$(cat "$src" 2>/dev/null) || return 1
  fi
  [ -n "${body//[$' \t\r\n']/}" ] || return 1
  # The findings text is LLM-written and posts under the review identity. A
  # body whose FIRST line is the review-verdict marker would be read as a
  # verdict node by every gate reader (gate-labels.sh / gate_labels.py), so a
  # quoted fence at its end could stand in for a verdict -- refuse it; the
  # caller folds the findings inline instead (PR #2800 skeptic review round 2).
  case "$(printf '%s\n' "$body" | head -n 1 | tr -d '\r')" in
    '<!-- sge-review-verdict -->'*) return 1 ;;
  esac
  resp=$(rl_gh api --method POST "repos/${repo}/issues/${pr}/comments" -f body="$body" 2>/dev/null) || return 1
  cid=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null)
  [[ "$cid" =~ ^[0-9]+$ ]] || return 1
  readback=$(rl_gh api "repos/${repo}/issues/comments/${cid}" --jq '.body // empty' 2>/dev/null) || return 1
  [ -n "${readback//[$' \t\r\n']/}" ] || return 1
  url=$(printf '%s' "$resp" | jq -r '.html_url // empty' 2>/dev/null)
  # Fallback must stay URL-shaped: its only consumer is the anchored-URL check
  # in rl_verdict_findings_unverified, which a bare "issuecomment-<id>" string
  # would always fail (PR #1924 review finding).
  [ -n "$url" ] || url="https://github.com/${repo}/pull/${pr}#issuecomment-${cid}"
  printf '%s\n' "$url"
}

# rl_verdict_findings_unverified <pr> <body> -- exit 0 (TRUE, "block the post")
# when the body's sge-verdict block declares findings (blockers+majors+minors
# > 0) whose delivery cannot be proven: findings_comment absent, `none`, or a
# URL that is not this repo+PR's own verified findings comment (issue #1858).
# Exit 1 (FALSE, safe to post) when the verdict is clean (total 0), declares
# `findings_comment: inline` (self-contained body), declares a URL that
# read-back-verifies AGAINST THIS PR, or carries no count triple at all
# (marker-less/advisory/legacy bodies -- like the #1667 guard, this blocks
# only on a positive signal so it can never wedge a legitimate non-verdict
# post). Two deliberate fail-closed hardenings:
#   * multi-fence bodies block outright -- a decoy ```sge-verdict fence with
#     clean counts placed before the real one would otherwise control the
#     first-fence parse and fail the guard OPEN;
#   * the URL must be anchored to https://github.com/<repo>/pull/<pr> AND its
#     comment's issue_url must read back as this PR -- existence of SOME
#     readable comment anywhere is not delivery of THESE findings.
rl_verdict_findings_unverified() {
  local pr="${1:?rl_verdict_findings_unverified: pr required}" body="${2:-}" fcount total ref refnorm cid repo rjson rbody iurl
  fcount=$(rl__verdict_fence_count "$body")
  [ "$fcount" -gt 1 ] && return 0      # decoy-fence ambiguity -> block
  if [ "$fcount" -eq 0 ]; then
    # Substring backstop (PR #1924 review): the downstream artefact check
    # (check-review-independence.sh) accepts a verdict on a bare
    # contains("sge-verdict") substring test. A body the consumer would read
    # as a verdict but this guard cannot parse into a fence (a blockquoted
    # fence, a future delimiter variant) must fail CLOSED, not fall through
    # the "not a verdict body" path. Truly marker-less bodies still pass.
    case "$(printf '%s' "$body" | tr '[:upper:]' '[:lower:]')" in
      *sge-verdict*) return 0 ;;       # consumer-visible marker, unparseable fence -> block
      *) return 1 ;;                   # marker-less body -> not a verdict
    esac
  fi
  total=$(rl_verdict_findings_total "$body")
  [ -n "$total" ] || return 1          # fenced but no count triple -> legacy verdict body
  [ "$total" -gt 0 ] || return 1       # clean verdict -> nothing to deliver
  ref=$(rl_verdict_findings_ref "$body")
  # Normalise the VALUE for the literal comparisons (the field NAME already
  # matches case-insensitively): `INLINE`/`None` must behave like their
  # lowercase forms, not fall through to the URL branch.
  refnorm=$(printf '%s' "$ref" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
  [ "$refnorm" = "inline" ] && return 1  # findings are in the verdict body itself
  case "$refnorm" in
    ""|none) return 0 ;;               # findings declared but no delivery route
  esac
  # A URL reference: it must name THIS repo and THIS PR (anchored -- scheme,
  # host, owner, repo, PR number all fixed), carry an `issuecomment-<id>`
  # fragment (bare trailing digits would let a plain PR URL misparse the PR
  # number as a comment id), and the comment must read back non-empty WITH an
  # issue_url binding it to this PR. Fail closed on every mismatch or error.
  # Azure Repos (#3028): a findings URL cannot be read back -> blocked; only `inline` posts.
  if [ "$(sge_pr_host)" = azdo ]; then return 0; fi
  repo=$(rl__repo) || return 0
  [ -n "$repo" ] || return 0           # rl__repo can emit empty on exit 0 -- still fail closed
  case "$ref" in
    "https://github.com/${repo}/pull/${pr}#issuecomment-"*) : ;;
    *) return 0 ;;                     # foreign host/repo/PR or malformed -> block
  esac
  cid=$(printf '%s' "$ref" | grep -oE '#issuecomment-[0-9]+$' | grep -oE '[0-9]+')
  [ -n "$cid" ] || return 0
  rjson=$(rl_gh api "repos/${repo}/issues/comments/${cid}" 2>/dev/null) || return 0
  rbody=$(printf '%s' "$rjson" | jq -r '.body // empty' 2>/dev/null)
  [ -n "${rbody//[$' \t\r\n']/}" ] || return 0
  iurl=$(printf '%s' "$rjson" | jq -r '.issue_url // empty' 2>/dev/null)
  case "$iurl" in
    "https://api.github.com/repos/${repo}/issues/${pr}") : ;;
    *) return 0 ;;                     # comment exists but belongs to another issue/PR -> block
  esac
  return 1
}

# rl_verdict_fill_session <body> -- print <body> with the `session:` line of
# every sge-verdict block set to this review session's id
# (SGE_REVIEW_SESSION_ID, else the Claude Code session id). A delegation-policy
# hold release only counts a verdict carrying the releasing session's id
# (sge-public#71 review M2), so the id is injected mechanically at post time,
# never left to the drafted text. No session id known => body unchanged.
rl_verdict_fill_session() {
  local sid="${SGE_REVIEW_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}}"
  if [ -z "$sid" ]; then printf '%s' "$1"; return 0; fi
  printf '%s' "$1" | SID="$sid" awk '
    /^```+sge-verdict[ \t]*$/ { inb = 1; print; next }
    inb && /^```+[ \t]*$/ { inb = 0; print; next }
    inb && /^session:/ { print "session: " ENVIRON["SID"]; next }
    { print }'
}

# rl_verdict_field <body> <key> -- the value of the single `<key>:` line in the
# body's FIRST sge-verdict block ("" when absent or repeated). The key matches
# case-insensitively (`Commit:` is `commit:`), as the daemon's parsers read it.
# UNTRUSTED text: printed, never evaluated.
rl_verdict_field() {
  printf '%s\n' "$1" | tr -d '\r' | awk -v k="$2" '
    !done && /^[ \t]*```+sge-verdict[ \t]*$/ { inb = 1; next }
    inb && /^[ \t]*```+[ \t]*$/ { inb = 0; done = 1; next }
    inb && tolower($0) ~ "^[ \t]*" tolower(k) "[ \t]*:" { v = $0; sub(/^[^:]*:[ \t]*/, "", v); sub(/[ \t]+$/, "", v); n++ }
    END { if (n == 1) print v }'
}

# rl_verdict_strict <body> -- print the verdict word (ASCII-lowercased) ONLY when <body>
# is a CLEAN verdict body, and nothing otherwise, so callers fail closed. It runs
# gate-labels.sh's own reader (GL_VERDICT_JQ: fence structure, the positive allowlist
# and the one-verdict-fence rule) over <body> as an unedited COMMENTED review by the
# review identity, so it can never disagree with the merge gate; the shared fixture
# corpus (gate-labels.verdict-fixtures.json) pins that in
# skills/tests/review-lib-incomplete-event.test.sh. SPEC-090.
rl_verdict_strict() {
  local gl out
  gl="$(dirname "${BASH_SOURCE[0]}")/gate-labels.sh"
  out=$(jq -n --arg b "${1:-}" '[{body: $b, state: "COMMENTED", user: {login: "wtp-sge[bot]"}}]' 2>/dev/null \
    | REVIEW_DAEMON_TRUSTED_VERDICT_AUTHORS="" GL_PR_AUTHOR="" GL_NODE_SOURCE=review \
      bash -c '. "$1"; jq -r "$GL_VERDICT_JQ"' _ "$gl" 2>/dev/null) || return 0
  out=$(printf '%s\n' "$out" | head -n 1 | cut -f3)
  case "$out" in ""|-|malformed) ;; *) printf '%s' "$out" ;; esac
}

# The review-verdict marker (sge#2808). Only the review identity (the wtp-sge
# App, or a REVIEW_DAEMON_TRUSTED_VERDICT_AUTHORS login) supplies a verdict, and
# an ISSUE COMMENT it posts counts as a verdict only when this is the body's
# FIRST line, where rl_verdict_mark_body writes it (skills/pr-review/gate-labels.sh GL_REVIEW_VERDICT_MARKER,
# services/review-daemon-poc/gate_labels.py REVIEW_VERDICT_MARKER). Formal PR
# reviews need no marker. Every other comment the review identity posts --
# findings, claims, qa-audit reports, fix-lane notes -- carries none, so an
# sge-verdict fence echoed into one of them is never read as a verdict.
RL_REVIEW_VERDICT_MARKER='<!-- sge-review-verdict -->'

# rl_verdict_mark_body <body> -- <body> with RL_REVIEW_VERDICT_MARKER as its
# first line (idempotent: a body already starting with it is unchanged).
rl_verdict_mark_body() {
  local body="${1-}"
  case "$body" in
    "$RL_REVIEW_VERDICT_MARKER"|"$RL_REVIEW_VERDICT_MARKER"$'\n'*) printf '%s' "$body" ;;
    *) printf '%s\n%s' "$RL_REVIEW_VERDICT_MARKER" "$body" ;;
  esac
}

# rl_post_verdict_comment <pr> [body] -- post the verdict as an ISSUE COMMENT,
# the route for the advisory, draft and hold cases, which must never approve
# or request changes (SKILL.md Phase 6; gate-and-termination.md). The body is
# marked with RL_REVIEW_VERDICT_MARKER so the gate readers can tell this
# verdict from any other comment the same identity posts (sge#2808). Same
# pre-post guards as rl_post_verdict (session fill, #1667 PR-mismatch refusal,
# exit 5); posts through rl_gh, so the App identity is used when it is
# available. Prints the new comment's numeric id on success; non-zero on any
# failure (1), never a silent success.
rl_post_verdict_comment() {
  local pr="${1:?rl_post_verdict_comment: pr required}" body="${2:-}" repo resp cid
  repo=$(rl__repo) || return 1
  [ -n "$body" ] || body="$(cat)"
  body="$(rl_verdict_fill_session "$body")"
  if rl_verdict_pr_mismatch "$pr" "$body"; then
    echo "rl_post_verdict_comment: REFUSING to post — the draft body names PR #$(rl_verdict_body_pr "$body") but the target is PR #${pr} (issue #1667)." >&2
    return 5
  fi
  body="$(rl_verdict_mark_body "$body")"
  resp=$(rl__post_issue_comment "$repo" "$pr" "$body") || {
    echo "rl_post_verdict_comment: could not post the verdict comment on PR #${pr}" >&2
    return 1
  }
  cid=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null)
  if [[ "$cid" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "$cid"
    return 0
  fi
  echo "rl_post_verdict_comment: POST succeeded but returned no numeric comment id" >&2
  return 1
}

# rl_auto_merge_off <pr> -- 0 only when the PR's auto-merge is read as off. Armed or
# unreadable is 1: a held PR in that state is not approved, labelled or pushed to.
rl_auto_merge_off() {
  local off
  off=$(rl_gh pr view "$1" --json autoMergeRequest --jq '.autoMergeRequest == null' 2>/dev/null | tr -d '[:space:]') || off=""
  [ "$off" = "true" ]
}

# rl__own_verdict <pr> <POST response> -- 0 unless the review was posted by someone
# proven to be other than the PR author (an unreadable login counts as the author's own).
rl__own_verdict() {
  local poster author
  poster=$(printf '%s' "$2" | jq -r '.user.login // empty | ascii_downcase' 2>/dev/null)
  author=$(rl_gh pr view "$1" --json author --jq .author.login 2>/dev/null | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
  [[ "$author" == app/* ]] && author="${author#app/}[bot]"
  [ -z "$poster" ] || [ -z "$author" ] || [ "$poster" = "$author" ]
}

# rl_post_verdict <pr> <event> [body] -- post the review verdict.
#   event: APPROVE | REQUEST_CHANGES | COMMENT
#   body:  positional arg, or read from stdin when omitted.
# App mode (rl_review_identity == app): posts a REAL review authored by the
# wtp-sge App via POST repos/{repo}/pulls/{pr}/reviews using the installation
# token (GH_TOKEN). On any App-side failure it falls back -- logged -- to the PAT
# path. PAT mode: POSTs the same REST endpoint (`gh api ... /reviews`) rather
# than `gh pr review`, retrying as --comment (with the recommendation stated
# in-body) when GitHub rejects approve/request_changes on a self-authored PR
# (the existing behaviour). Returns non-zero if the verdict could not be
# posted by any route.
#
# On success (return 0), PRINTS the posted review's numeric id to stdout --
# every route (App, PAT approve/request_changes/comment, and the self-approval
# --comment fallback) resolves its id from the POST response JSON, never from
# a re-read. This id is the caller's required argument to
# rl_verify_verdict_posted (issue #2292): "posted" (this function's exit code)
# and "verified-posted" (a fresh re-fetch) are two separate facts, and the
# caller needs this id to check the second one at all.
rl_post_verdict() {
  local pr="${1:?rl_post_verdict: pr required}" event="${2:?rl_post_verdict: event required}" body="${3:-}"
  case "$event" in
    APPROVE|REQUEST_CHANGES|COMMENT) ;;
    *) echo "rl_post_verdict: event must be APPROVE|REQUEST_CHANGES|COMMENT, got '$event'" >&2; return 2 ;;
  esac
  local repo mode flag tok resp rid
  repo=$(rl__repo) || return 1
  [ -n "$body" ] || body="$(cat)"
  body="$(rl_verdict_fill_session "$body")"
  # Incomplete guard (SPEC-090, sge#2996): `verdict: incomplete` (a required lane
  # could not run) is neither pass nor fail, so it is only ever posted as a plain
  # COMMENT: never an APPROVE (it would read as a pass) and never a
  # REQUEST_CHANGES (incomplete applies no CHANGES_REQUESTED by itself). Refused
  # before any network write; the value is read first-word, ASCII-folded.
  local ivd
  ivd=$(rl_verdict_strict "$body")
  if [ "$ivd" = "incomplete" ] && [ "$event" != "COMMENT" ]; then
    echo "rl_post_verdict: REFUSING to post verdict: incomplete as ${event} -- an incomplete review (a required lane could not run) posts only as COMMENT, never an approval and never CHANGES_REQUESTED (SPEC-090). Re-run with event COMMENT." >&2
    return 7
  fi
  # An unparseable body that still says `verdict: incomplete` on a verdict-looking
  # line is forced to a plain COMMENT: never an APPROVE, never a REQUEST_CHANGES.
  if [ -z "$ivd" ] && [ "$event" != "COMMENT" ] \
     && printf '%s\n' "$body" | grep -Eiq '^[[:space:]]*verdict[[:space:]]*:[[:space:]]*incomplete'; then
    if [ "$event" = "APPROVE" ]; then
      echo "rl_post_verdict: REFUSING to APPROVE a body that says 'verdict: incomplete' but does not parse as a clean verdict block (SPEC-090)." >&2
      return 7
    fi
    echo "rl_post_verdict: the body does not parse as a clean verdict block but says 'verdict: incomplete' -- forcing event COMMENT instead of ${event} (SPEC-090)" >&2
    event=COMMENT
  fi
  # Positive rule: an APPROVE of a body that carries ANY sge-verdict-shaped opener
  # posts only when that fence parses to exactly one `verdict: pass`. A duplicate
  # `verdict:` key, a non-exact opener, an empty fence or any other value makes
  # rl_verdict_field print nothing, which must never read as permission. A body
  # with no verdict opener at all (an advisory one-liner) is not a verdict.
  if [ "$event" = "APPROVE" ] && [ "$ivd" != "pass" ] \
     && printf '%s\n' "$body" | grep -Eq '(```|~~~).*[sS][gG][eE]-[vV][eE][rR][dD][iI][cC][tT]'; then
    echo "rl_post_verdict: REFUSING to APPROVE -- the body carries an sge-verdict block that does not parse to exactly one 'verdict: pass' (got '${ivd:-none}': duplicate key, non-exact fence, empty or non-pass value) (SPEC-090)." >&2
    return 7
  fi
  # Draft guard (sge#3032): an APPROVE must never land on a draft PR (`pr-labels.sh pass`
  # refuses a draft; the verdict-posting path must agree). Read before any network write;
  # an unreadable draft state refuses too (fail closed). Same refusal exit code (7).
  if [ "$event" = "APPROVE" ]; then
    local isdraft
    # Say so here: the reads below would fail first and report a draft (exit 7).
    if [ "$(sge_pr_host)" != azdo ] && ! rl_app_token_cached >/dev/null && sge_app_required "$repo"; then
      sge_refuse_login_write rl_post_verdict; return 9
    fi
    if [ "$(sge_pr_host)" = azdo ]; then
      isdraft=$(sge_gh_pr view "$pr" --json isDraft --jq .isDraft 2>/dev/null | tr -d '[:space:]') || isdraft=""
    else
      # GitHub: read through rl_gh so the wtp-sge App installation token is used, like every other read here.
      isdraft=$(rl_gh pr view "$pr" --json isDraft --jq .isDraft 2>/dev/null | tr -d '[:space:]') || isdraft=""
    fi
    if [ "$isdraft" != "false" ]; then
      echo "rl_post_verdict: REFUSING to APPROVE PR #${pr} -- it is a draft or its draft state could not be read (isDraft='${isdraft:-unreadable}'). Mark it ready for review and retry (sge#3032, SPEC-090)." >&2
      return 7
    fi
  fi
  # Hold guard: an approval can be the last thing an armed auto-merge waits for, so a
  # PR on hold (or whose labels cannot be read) gets its verdict as a COMMENT, and none
  # at all while auto-merge is armed or unreadable. Azure Repos votes elsewhere.
  if [ "$event" = "APPROVE" ] && [ "$(sge_pr_host)" != azdo ]; then
    local holds held_pass=""
    holds=$(rl_gh pr view "$pr" --json labels --jq '"holds=" + ([.labels[].name | ascii_downcase | select(IN("hold", "do-not-merge", "needs-human", "blocked"))] | join(","))' 2>/dev/null | tr -d '[:space:]') || holds=""
    if [ "$holds" != "holds=" ]; then
      if ! rl_auto_merge_off "$pr"; then
        echo "rl_post_verdict: REFUSING to post a passing verdict on PR #${pr} -- it is on hold (${holds#holds=}) and auto-merge is armed or unreadable. A person must turn auto-merge off first." >&2
        return 7
      fi
      echo "rl_post_verdict: PR #${pr} is on hold (${holds#holds=}) or its labels are unreadable -- posting as COMMENT, not APPROVE" >&2
      event=COMMENT
      held_pass=1
    fi
  fi
  # Pre-post draft-vs-PR guard (issue #1667). The load-bearing fix: BEFORE any
  # network write, prove the body being posted belongs to THIS PR, so a stale or
  # foreign draft (e.g. a concurrent lane's `review.md` that overwrote ours)
  # can NEVER be posted onto the wrong PR. The verdict block already carries a
  # `pr: <number>` line (SKILL.md Phase 5); a body that names a DIFFERENT PR is
  # a collision and we refuse loudly rather than post the wrong verdict. A body
  # with no `pr:` marker at all is passed through (advisory one-liners, ad-hoc
  # comments) — the guard fails CLOSED only on a positive mismatch, never on
  # absence, so it cannot wedge a legitimate marker-less comment.
  if rl_verdict_pr_mismatch "$pr" "$body"; then
    echo "rl_post_verdict: REFUSING to post — the draft body names PR #$(rl_verdict_body_pr "$body") but the target is PR #${pr} (issue #1667: stale/foreign draft collision). Re-draft against PR #${pr} and retry." >&2
    return 5
  fi
  # Findings-delivery guard (issue #1858). A verdict that DECLARES findings must
  # prove they are reachable: `findings_comment: inline` (self-contained body)
  # or a URL whose comment read-back-verifies. Otherwise the verdict is refused
  # BEFORE any network write — the #1849 residual was a successful dispatch
  # whose findings-comment POST failed silently, leaving a fenced verdict the
  # daemon accepts with no findings anywhere.
  if rl_verdict_findings_unverified "$pr" "$body"; then
    echo "rl_post_verdict: REFUSING to post — the verdict declares $(rl_verdict_findings_total "$body") finding(s) but findings_comment is '$(rl_verdict_findings_ref "$body")' and no verified findings comment exists (issue #1858). Post the findings via rl_post_findings_comment first, or fold them into the verdict body and set 'findings_comment: inline'." >&2
    return 6
  fi
  # Azure Repos (#3028): there is no review object to POST. The verdict VOTE is
  # cast, bound to the head judged and behind the claim/CI/thread gates, only by
  # `pr-labels.sh pass|fail --expect-head <40-hex> [--verdict-file <f>]`, so an
  # APPROVE/REQUEST_CHANGES here is REFUSED (exit 8) rather than posted twice or
  # sent to gh. A plain COMMENT (advisory / incomplete) is a closed PR thread.
  if [ "$(sge_pr_host)" = azdo ]; then
    if [ "$event" != "COMMENT" ]; then
      echo "rl_post_verdict: REFUSING ${event} on Azure Repos - the vote is cast by 'pr-labels.sh pass|fail ${pr} --expect-head <sha> --verdict-file <f>' (bound to the judged head). Use event COMMENT for an advisory body (SPEC-110 S4, #3028)." >&2
      return 8
    fi
    resp=$(rl__post_issue_comment "$repo" "$pr" "$(rl_verdict_mark_body "$body")") || {
      echo "rl_post_verdict: could not post the verdict comment on PR #${pr}" >&2
      return 1
    }
    rid=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null)
    [[ "$rid" =~ ^[0-9]+$ ]] || { echo "rl_post_verdict: Azure Repos comment returned no numeric thread id" >&2; return 1; }
    echo "rl_post_verdict: posted COMMENT verdict on PR #${pr} (Azure Repos closed thread ${rid})" >&2
    printf '%s\n' "$rid"
    return 0
  fi
  # Verdict pinned to what it judged (sge#2781). The block's `commit:` goes out
  # as commit_id on every route: without it GitHub binds the review to whatever
  # the head is at POST time, so a push landing just before the POST would get
  # an approval for a commit the review never read (and branch protection's
  # stale-approval dismissal would key off the wrong commit).
  local vcommit
  local -a pin=()
  vcommit=$(rl_verdict_field "$body" commit)
  [[ "$vcommit" =~ ^[0-9a-fA-F]{40}$ ]] && pin=(-f "commit_id=${vcommit}")
  mode=$(rl_review_identity)
  if [ "$mode" = "app" ]; then
    if tok=$(rl_app_installation_token); then
      if resp=$(GH_TOKEN="$tok" gh api --method POST "repos/${repo}/pulls/${pr}/reviews" \
           -f "event=${event}" -f "body=${body}" ${pin[@]+"${pin[@]}"} 2>/dev/null); then
        rid=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null)
        echo "rl_post_verdict: posted ${event} review on PR #${pr} as the wtp-sge App -- real approval, builder != reviewer (issue #862)" >&2
        if [[ "$rid" =~ ^[0-9]+$ ]]; then
          printf '%s\n' "$rid"
          # A comment on one's own PR is accepted where an approval is refused (#2261).
          [ -n "${held_pass:-}" ] && rl__own_verdict "$pr" "$resp" && return 3
          return 0
        fi
        echo "rl_post_verdict: App POST succeeded but returned no numeric review id -- cannot be self-verified (issue #2292)" >&2
        return 1
      fi
      echo "rl_post_verdict: App-authored review POST failed -- falling back to PAT identity (issue #862)" >&2
    else
      echo "rl_post_verdict: could not obtain an App installation token -- falling back to PAT identity (issue #862)" >&2
    fi
  fi
  if sge_app_required "$repo"; then
    sge_refuse_login_write rl_post_verdict; return 9
  fi
  # The signed-in login may be a person's, so it APPROVEs only when the repo names
  # it as reviewer; otherwise APPROVE goes to the COMMENT path below.
  local login author may_post=1
  login=$(gh api user --jq .login 2>/dev/null) || login=""
  body+=$'\n\n'"_Posted with the signed-in login \`${login:-unknown}\`, not a review App._"
  if [ "$event" = "APPROVE" ]; then
    # Nor as the PR's author; an unreadable author refuses.
    author=$(rl_gh pr view "$pr" --json author --jq .author.login 2>/dev/null) || author=""
    if [ -z "$author" ] || [ "${author,,}" = "${login,,}" ] || ! sge_login_is_reviewer "$repo" "$login"; then
      may_post=""
      echo "rl_post_verdict: not approving as \`${login:-unknown}\` -- it is not this repo's named reviewer, or it may be the PR's author. To change the reviewer, ask the repo's owner; only a dedicated reviewer account may be named." >&2
    fi
  fi
  # PAT / bot fallback -- the current behaviour (self-approval blocked). Uses
  # the same REST endpoint as App mode (`gh api ... /reviews`), not
  # `gh pr review`, so the response JSON yields a review id here too (#2292)
  # -- `gh pr review` prints nothing structured a caller could capture.
  case "$event" in
    APPROVE)         flag="APPROVE" ;;
    REQUEST_CHANGES) flag="REQUEST_CHANGES" ;;
    COMMENT)         flag="COMMENT" ;;
  esac
  if [ -n "$may_post" ] && resp=$(gh api --method POST "repos/${repo}/pulls/${pr}/reviews" \
       -f "event=${flag}" -f "body=${body}" ${pin[@]+"${pin[@]}"} 2>/dev/null); then
    rid=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null)
    echo "rl_post_verdict: posted ${event} review on PR #${pr} via PAT/bot identity" >&2
    if [[ "$rid" =~ ^[0-9]+$ ]]; then
      printf '%s\n' "$rid"
      [ -n "${held_pass:-}" ] && rl__own_verdict "$pr" "$resp" && return 3
      return 0
    fi
    echo "rl_post_verdict: PAT POST succeeded but returned no numeric review id -- cannot be self-verified (issue #2292)" >&2
    return 1
  fi
  if [ "$event" != "COMMENT" ]; then
    # Self-approval degradation (issue #2261): GitHub rejected APPROVE/
    # REQUEST_CHANGES under PAT identity -- almost always because the PAT
    # identity IS the PR author (self-authored PR, PAT-mode fallback, #862).
    # The comment fallback below still records the recommendation, but the
    # caller must NOT treat this the same as a real approve/request-changes:
    # distinct return 3 so Phase 6 can refuse to apply pr-reviewed instead of
    # silently proceeding to label the PR as reviewed when no approval was
    # actually granted (the review-independence gate would then reject it
    # anyway, but only AFTER the label already claimed otherwise).
    echo "rl_post_verdict: ${flag} not posted as a review by the signed-in login (not the named reviewer, or self-authored PR) -- posting as COMMENT with the recommendation stated in-body" >&2
    # The marker goes after the Recommendation line, so the body still starts
    # with it (the daemon's own-fallback prefix check) -- sge#2808.
    if resp=$(gh api --method POST "repos/${repo}/pulls/${pr}/reviews" \
         -f "event=COMMENT" -f "body=Recommendation: ${event}"$'\n\n'"$(rl_verdict_mark_body "$body")" ${pin[@]+"${pin[@]}"} 2>/dev/null); then
      rid=$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null)
      echo "rl_post_verdict: verdict recorded as COMMENT only (PAT identity) -- pr-reviewed must not be applied from this verdict (issue #2261)" >&2
      if [[ "$rid" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$rid"
      fi
      return 3
    fi
    echo "rl_post_verdict: could not post the verdict on PR #${pr} by any route" >&2
    return 1
  fi
  echo "rl_post_verdict: could not post the verdict on PR #${pr} by any route" >&2
  return 1
}

# rl_verify_verdict_posted <pr> <review_id_or_url> -- CONFIRM a posted verdict
# review actually exists, rather than trusting that rl_post_verdict returning
# 0 means it landed (issue #2292, slice 1 of #2210). Incident: twice in one
# night /sge:pr-review produced a full verdict, reported it in the agent's
# summary, and never wrote anything to the PR -- `reviews: []` afterwards, one
# reported to a human as "APPROVE" with nothing actually posted. "Posted" and
# "verified-posted" are two separate facts; this is the terminal, self-
# verified check for the second one.
#
# Re-fetches repos/{repo}/pulls/{pr}/reviews (a fresh network read -- never
# trusts a cached response from the post) and looks for the TARGETED review
# (by id, or by id extracted from a `#pullrequestreview-<id>` URL fragment)
# such that ALL of:
#   1. it exists at all (else: loud "no review" failure);
#   2. its commit_id matches the CURRENT PR head SHA (else: loud "stale head"
#      failure -- the PR moved between post and verify; never confirm
#      coverage of an old commit as if it covered the new one);
#   3. its body contains a parseable sge-verdict fence (rl__verdict_block,
#      the SAME fence grammar rl_post_verdict's own guards use -- issue #2291
#      is the canonical doc for that grammar, not reimplemented here).
#
# Reviews-vs-comments (#2209): a review OBJECT that exists but carries no
# sge-verdict fence (a plain COMMENTED review, or a body that never got the
# verdict block appended) is a DIFFERENT failure from no review existing at
# all -- #2209's specific ask is that this distinction be surfaced, not
# collapsed into one generic "not posted". The diagnostic text differs
# accordingly ("no review found" vs "... has no sge-verdict fence").
#
# #2383 extends this same distinction to the "no review id found" branch: if
# no review object exists at all, this also checks the PR's plain issue
# comments for an sge-verdict fence before giving up. Finding one there means
# a verdict WAS posted, just not as a review -- the exact #2209 incident
# shape (App comments kept succeeding while review-posting silently broke).
# That gets its own diagnostic ("posted as a COMMENT, not a review"),
# distinct from "nothing was posted at all".
#
# Prints the review id and exits 0 on success. Exits 1 and prints a
# diagnostic to stderr on any failure -- FAILS CLOSED throughout: an
# unreachable API, an absent review, a stale head, or a fenceless body are
# ALL "not verified", never "probably fine". The caller (SKILL.md Phase 6)
# must treat 0 vs non-zero as the sole signal for whether the summary may
# state a verdict was posted -- never re-derive that fact by re-reading its
# own POST's exit code.
rl_verify_verdict_posted() {
  local pr="${1:?rl_verify_verdict_posted: pr required}"
  local target
  local repo head reviews id review commit_id body

  # Azure Repos (#3028): there is no review id. Two shapes, never mixed:
  #   * a numeric <target> is a COMMENT verdict: the thread itself must exist and
  #     carry an sge-verdict fence. It is checked on its own; a vote artefact at
  #     the head never stands in for it.
  #   * "-" (or empty) is a VOTE: the newest verdict artefact by this token
  #     identity judged the CURRENT head AND is of the kind the caller expects
  #     (what `pass` / `fail` wrote). [expected] is approve|wait|reject, or the
  #     aliases pass (= approve) / fail (= wait or reject); omitted = any kind.
  if [ "$(sge_pr_host)" = azdo ]; then
    local avs ahead acom acommit want wantre
    target="${2:-}"; want="${3:-}"
    [ "$target" = "-" ] && target=""
    case "$target" in
      ''|*[!0-9]*) [ -z "$target" ] || { echo "rl_verify_verdict_posted: unsupported target '${target}' on Azure Repos (a numeric COMMENT thread id or '-')" >&2; return 1; } ;;
    esac
    case "$want" in
      ""|-)
        # A vote is checked against the kind the caller means to have cast: with
        # none given any kind would verify (a stale `wait` for a `pass`). Refuse.
        if [ -z "$target" ]; then
          echo "rl_verify_verdict_posted: a vote check needs the expected verdict (approve|wait|reject|pass|fail) -- refusing to accept any kind (SPEC-110 S4, #3028)" >&2
          return 1
        fi
        wantre='approve|wait|reject' ;;
      approve|pass) wantre='approve' ;;
      wait)         wantre='wait' ;;
      reject)       wantre='reject' ;;
      fail)         wantre='wait|reject' ;;
      *) echo "rl_verify_verdict_posted: unknown expected verdict '$want' (approve|wait|reject|pass|fail)" >&2; return 1 ;;
    esac
    ahead=$(rl_head_sha "$pr") && [[ "$ahead" =~ ^[0-9a-fA-F]{40}$ ]] \
      || { echo "rl_verify_verdict_posted: cannot read PR #${pr}'s current head SHA -- unverifiable" >&2; return 1; }
    if [[ "$target" =~ ^[0-9]+$ ]]; then
      acom=$(rl__azdo_thread_body "$pr" "$target")         || { echo "rl_verify_verdict_posted: PR #${pr} comments unreadable or malformed -- unverifiable (SPEC-110 S4, #3028)" >&2; return 1; }
      if [ -n "$acom" ] && [ -n "$(rl__verdict_block "$acom")" ]; then
        # Stale-coverage check (as the GitHub path's commit_id vs head): the
        # fence's own `commit:` must be the current head, and the fence unique.
        acommit=$(rl__verdict_block "$acom" | sed -n 's/^[[:space:]]*[Cc]ommit:[[:space:]]*\([0-9a-fA-F]\{7,40\}\)[[:space:]]*$/\1/p' | head -1 | tr 'A-F' 'a-f')
        ahead=$(printf '%s' "$ahead" | tr 'A-F' 'a-f')
        if [ -n "$acommit" ] && [ "${ahead#"$acommit"}" != "$ahead" ] \
           && [ "$(rl__verdict_fence_count "$acom")" = 1 ]; then
          printf '%s\n' "$target"
          return 0
        fi
        echo "rl_verify_verdict_posted: thread ${target} of PR #${pr} does not carry exactly one fence whose commit is the current head ${ahead:0:12} (got '${acommit:-none}') -- stale or ambiguous (SPEC-110 S4, #3028)" >&2
        return 1
      fi
      echo "rl_verify_verdict_posted: thread ${target} of PR #${pr} is missing or has no sge-verdict fence -- not verified (SPEC-110 S4, #3028)" >&2
      return 1
    fi
    avs=$(bash "$_SGE_GHPR_AA" pr-verdict-status "$(git remote get-url origin 2>/dev/null)" "$pr" 2>/dev/null | tr -d '\r') \
      || { echo "rl_verify_verdict_posted: verdict artefacts of PR #${pr} unreadable -- unverifiable" >&2; return 1; }
    if [[ "$avs" =~ ^(${wantre})[[:space:]]([0-9a-f]{40})$ ]] \
       && [ "${BASH_REMATCH[2]}" = "$(printf '%s' "$ahead" | tr 'A-F' 'a-f')" ]; then
      printf '%s\n' "${BASH_REMATCH[1]}"
      return 0
    fi
    echo "rl_verify_verdict_posted: no ${want:-any} verdict artefact covering PR #${pr}'s head ${ahead:0:12} (newest: ${avs:-none}) -- not verified (SPEC-110 S4, #3028)" >&2
    return 1
  fi
  target="${2:?rl_verify_verdict_posted: review_id_or_url required}"

  repo=$(rl__repo) || { echo "rl_verify_verdict_posted: cannot resolve repo" >&2; return 1; }

  # Accept either a bare numeric id or a review URL carrying the
  # #pullrequestreview-<id> fragment -- callers may only have the URL handy
  # (e.g. rl_post_verdict's PAT-mode `gh pr review` does not return an id).
  case "$target" in
    *[!0-9]*)
      id=$(printf '%s' "$target" | grep -oE '#pullrequestreview-[0-9]+$' | grep -oE '[0-9]+')
      [ -n "$id" ] || { echo "rl_verify_verdict_posted: '$target' is not a numeric review id or a #pullrequestreview-<id> URL" >&2; return 1; }
      ;;
    *) id="$target" ;;
  esac

  head=$(rl_head_sha "$pr") || { echo "rl_verify_verdict_posted: cannot read PR #${pr}'s current head SHA -- unverifiable" >&2; return 1; }
  [ -n "$head" ] || { echo "rl_verify_verdict_posted: PR #${pr}'s head SHA read back empty -- unverifiable" >&2; return 1; }

  # --paginate (+ --slurp to keep the multi-page output valid JSON, wrapping
  # each page's array into an outer array) -- a PR with >30 reviews would
  # otherwise put the targeted review on page 2+ and this would read back a
  # false "no review found" purely from truncation, not absence. No
  # `pipefail` in this file (see top-of-file note), so `gh api`'s own exit
  # status is captured BEFORE piping to jq -- a failed fetch must never be
  # masked by jq successfully parsing empty/partial output as "[]".
  local raw
  raw=$(gh api --paginate --slurp "repos/${repo}/pulls/${pr}/reviews" 2>/dev/null) \
    || { echo "rl_verify_verdict_posted: could not re-fetch reviews for PR #${pr} -- unverifiable (network/permissions/rate limit)" >&2; return 1; }
  # `add` on a zero-page outer array ([]) yields the JSON literal `null`, not `[]` --
  # guard explicitly so that shape reads back as "did not parse", not a false "no review found".
  reviews=$(printf '%s' "$raw" | jq -c 'if type=="array" then (add // []) else empty end' 2>/dev/null)
  [ -n "$reviews" ] || { echo "rl_verify_verdict_posted: re-fetched reviews for PR #${pr} did not parse -- unverifiable" >&2; return 1; }

  review=$(printf '%s' "$reviews" | jq -c --argjson id "$id" '.[] | select(.id == $id)' 2>/dev/null | head -n1)
  if [ -z "$review" ]; then
    # Reviews-vs-comments health check (#2383, extends #2210/#2292): the
    # #2209 incident's specific failure mode was the App posting plain issue
    # comments successfully while its review-posting silently stopped for a
    # day -- from the caller's side that can look identical to "posted
    # nothing" unless this function actually looks. Before returning the
    # generic failure, check whether an sge-verdict fence landed as a plain
    # PR comment instead of a review object -- if so, say THAT, not "did not
    # land" (a fenced comment did land; it just isn't the review artefact
    # rl_post_verdict was supposed to create).
    local comments comment_fence
    comments=$(gh api --paginate --slurp "repos/${repo}/issues/${pr}/comments" 2>/dev/null | \
      jq -c 'if type=="array" then (add // []) else empty end' 2>/dev/null)
    if [ -n "$comments" ]; then
      # base64-per-line (not raw `.body`): a comment body is multi-line, and
      # piping raw bodies through `while read` would split each body across
      # several reads -- rl__verdict_block would then see fence-opener and
      # fence-closer lines in isolation and never match. One base64 blob per
      # comment keeps each body atomic for the read loop.
      comment_fence=$(printf '%s' "$comments" | jq -r '.[].body // empty | @base64' 2>/dev/null | while IFS= read -r cb64; do
        cbody=$(printf '%s' "$cb64" | base64 -d 2>/dev/null)
        [ -n "$(rl__verdict_block "$cbody")" ] && { echo found; break; }
      done)
      if [ "$comment_fence" = "found" ]; then
        echo "rl_verify_verdict_posted: no review OBJECT with id ${id} exists on PR #${pr}, but a plain issue comment carrying an sge-verdict fence was found -- a verdict was posted as a COMMENT, not a review (issue #2209: reviews vs. comments). This is not equivalent to a posted review and must not be treated as one." >&2
        return 1
      fi
    fi
    echo "rl_verify_verdict_posted: no review found with id ${id} on PR #${pr}, and no sge-verdict fence found in plain comments either -- nothing was posted at all (issue #2292)" >&2
    return 1
  fi

  commit_id=$(printf '%s' "$review" | jq -r '.commit_id // empty' 2>/dev/null)
  if [ "$commit_id" != "$head" ]; then
    echo "rl_verify_verdict_posted: review ${id} on PR #${pr} is pinned to commit ${commit_id:-<none>}, but the PR head is now ${head} -- the PR moved between post and verify; refusing to confirm stale coverage" >&2
    return 1
  fi

  body=$(printf '%s' "$review" | jq -r '.body // empty' 2>/dev/null)
  if [ -z "$(rl__verdict_block "$body")" ]; then
    echo "rl_verify_verdict_posted: review ${id} on PR #${pr} exists at the current head but has no sge-verdict fence in its body -- a review landed, but not a recorded verdict (issue #2209: reviews vs. comments)" >&2
    return 1
  fi

  # Defense in depth (issue #2371): rl__verdict_block only ever returns the
  # FIRST fence's content -- a non-empty result alone does not prove the body
  # is unambiguous. rl_verdict_findings_unverified already fails closed on a
  # multi-fence body before POSTING a verdict; this mirrors that same posture
  # on the READ side, so a body carrying more than one sge-verdict fence
  # (decoy, or two genuine fences a parser edge case merged) is never treated
  # as a confirmed posted verdict either.
  local fcount
  fcount=$(rl__verdict_fence_count "$body")
  if [ "${fcount:-0}" -ne 1 ]; then
    echo "rl_verify_verdict_posted: review ${id} on PR #${pr} has ${fcount:-0} sge-verdict fences in its body -- ambiguous, refusing to confirm a single verdict (issue #2371)" >&2
    return 1
  fi

  printf '%s\n' "$id"
  return 0
}

# ---------------------------------------------------------------------------
# Rate-limit detection + fail-loud stall reporting (issue #1147).
#
# INCIDENT: a /sge:pr-review dispatch against PR #1144 ran 3+ hours and burned
# 268k tokens because it silently wedged retrying rate-limited `gh` (REST)
# calls — `gh api rate_limit` independently confirmed `remaining: 0` during the
# same window — instead of failing loudly or switching to GraphQL, which had a
# SEPARATE, non-exhausted quota bucket at the time (4365/5000 remaining). This
# skill's own doctrine elsewhere is fail-loud (the thread gate, the required-
# checks gate, the follow-up gate all refuse loudly on ambiguity, never retry
# silently into an unbounded loop) — a rate-limited retry loop tripped none of
# those gates because nothing recognised the condition in the first place.
#
# These helpers are ADDITIVE: they give call sites a mechanical way to detect
# exhaustion and fail loud, and a GraphQL-first alternative for state reads
# that would otherwise draw on the same REST bucket. They do not touch or
# weaken any existing fail-closed gate (thread resolution, required-checks,
# follow-up preservation, claim-check) in this file or in pr-labels.sh.

# rl_is_rate_limit_error <text> — print 1|0. Pure string match (case-
# insensitive) against the canonical GitHub rate-limit signatures: a 403 body
# containing "rate limit" (primary or secondary), "API rate limit exceeded",
# or an HTTP 429. No network call — safe to run on any already-captured
# stderr/stdout blob from a failed `gh` invocation.
rl_is_rate_limit_error() {
  local text="${1:-}"
  if printf '%s' "$text" | grep -qiE '(^|[^0-9])403([^0-9]|$).*rate limit|rate limit.*(^|[^0-9])403([^0-9]|$)|api rate limit exceeded|secondary rate limit|(^|[^0-9])429([^0-9]|$)'; then
    echo 1
  else
    echo 0
  fi
}

# rl_rate_limit_status — print "<remaining> <limit> <reset_epoch>" for the
# REST core quota, read via the GraphQL `rateLimit` field (cost 0-1 points —
# this check does not meaningfully spend the budget it is checking). This is
# the SAME bucket every `gh api`/`gh pr view`/`gh pr diff`/`gh pr checks` REST
# call in this file draws from — GraphQL queries (the thread-resolution walk,
# and the *_gql helpers below) draw from a SEPARATE bucket and are unaffected.
# Non-zero exit + no output on any fetch/parse failure.
rl_rate_limit_status() {
  local raw remaining limit reset
  # Azure Repos (#3028): no GitHub quota to read; the adapter has its own throttle.
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_rate_limit_status; return 1; fi
  raw=$(gh api graphql -f query='query { rateLimit { remaining limit resetAt } }' \
    --jq '"\(.data.rateLimit.remaining) \(.data.rateLimit.limit) \(.data.rateLimit.resetAt)"' 2>/dev/null) || return 1
  remaining=$(printf '%s' "$raw" | awk '{print $1}')
  limit=$(printf '%s' "$raw" | awk '{print $2}')
  reset=$(printf '%s' "$raw" | awk '{print $3}')
  [[ "$remaining" =~ ^[0-9]+$ && "$limit" =~ ^[0-9]+$ && -n "$reset" ]] || return 1
  local reset_epoch
  reset_epoch=$(date -u -d "$reset" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$reset" +%s 2>/dev/null) || reset_epoch=""
  printf '%s %s %s\n' "$remaining" "$limit" "${reset_epoch:-0}"
}

# rl_rate_limit_exhausted [floor] — print 1|0. remaining <= floor (default 50,
# override via SGE_REVIEW_RATE_LIMIT_FLOOR)? FAILS CLOSED TO 0 (assume not
# exhausted) when rl_rate_limit_status itself can't be read — this helper
# feeds a LOUD-FAILURE decision, so it must never fabricate a positive signal
# from an absence of data; an unreadable quota is a separate, unrelated
# problem the caller's normal error handling already covers.
rl_rate_limit_exhausted() {
  local floor="${1:-${SGE_REVIEW_RATE_LIMIT_FLOOR:-50}}" status remaining
  status=$(rl_rate_limit_status) || { echo 0; return 0; }
  remaining=$(printf '%s' "$status" | awk '{print $1}')
  [[ "$remaining" =~ ^[0-9]+$ ]] || { echo 0; return 0; }
  if [ "$remaining" -le "$floor" ]; then echo 1; else echo 0; fi
}

# rl_fail_loud_rate_limited <pr> <context> — THE #1147 fix. Call at the top of
# any retry loop wrapping a `gh` REST call (or right after one fails),
# <context> being that command's captured stderr/output ("-" or omitted reads
# stdin instead). Detects EITHER signal independently:
#   1. <context> itself carries a rate-limit signature (rl_is_rate_limit_error)
#   2. the live REST quota is exhausted (rl_rate_limit_exhausted) — this catches
#      the case where the NEXT call would 403 even though the one that just
#      failed didn't (e.g. it failed for an unrelated reason moments before
#      quota actually hit zero)
# On EITHER firing: posts a PR comment (best-effort, via rl_post_verdict's
# GraphQL-first identity path is not required here — a plain issue comment
# suffices and costs one write, not a review) stating the stall reason and the
# quota snapshot, then returns 1 so the CALLER exits non-zero instead of
# retrying silently. The whole point is FAIL LOUD, NOT RETRY — this function
# never loops, sleeps, or retries itself.
# Returns 0 (no rate-limit condition detected) when neither signal fires.
rl_fail_loud_rate_limited() {
  local pr="${1:?rl_fail_loud_rate_limited: pr required}" ctx_src="${2:--}" ctx repo status hit=0 reason=""
  if [ "$ctx_src" = "-" ]; then
    ctx=$(cat 2>/dev/null)
  else
    ctx="$ctx_src"
  fi
  if [ "$(rl_is_rate_limit_error "$ctx")" = "1" ]; then
    hit=1
    reason="a gh call returned a rate-limit response (403/429 rate-limit signature)"
  fi
  status=$(rl_rate_limit_status 2>/dev/null) || status=""
  if [ "$(rl_rate_limit_exhausted)" = "1" ]; then
    hit=1
    if [ -n "$reason" ]; then
      reason="$reason; REST quota is also exhausted (${status:-unknown})"
    else
      reason="REST rate-limit quota is exhausted (${status:-unknown} remaining/limit/reset-epoch)"
    fi
  fi
  [ "$hit" -eq 1 ] || { echo 0; return 0; }

  echo "rl_fail_loud_rate_limited: PR #${pr} — STALLING ON RATE LIMIT: ${reason}. Failing loud instead of retrying silently (issue #1147)." >&2
  repo=$(rl__repo 2>/dev/null) || repo=""
  local msg
  msg=$(printf 'pr-review stopped: GitHub rate-limit exhaustion detected (%s).\n\nQuota snapshot (remaining limit reset_epoch): `%s`\n\nThis run is failing loud instead of silently retrying/wedging (issue #1147). Re-run once the quota window resets. (GraphQL draws from a separate bucket — `rl_pr_state_gql` / `rl_checks_status_gql` exist as contract-compatible prep helpers but are not yet wired into dispatch.)' \
    "$reason" "${status:-unknown}")
  if [ -n "$repo" ]; then
    rl__post_issue_comment_plain "$repo" "$pr" "$msg" >/dev/null 2>&1 \
      || echo "rl_fail_loud_rate_limited: could not post the stall-reason PR comment (best-effort only — the loud stderr message above is the primary signal)" >&2
  fi
  echo 1
  return 1
}

# ---------------------------------------------------------------------------
# GraphQL state-read helpers (issue #1147) — PREP WORK, not yet wired.
#
# Most reads in this file (rl_head_sha, rl_pr_state, rl_changes_requested,
# rl_failing_checks, label reads in pr-labels.sh) go through REST, which
# shares ONE 5000/hr quota across every automation in the org — this session,
# other agents, CI itself. GraphQL has a SEPARATE bucket. These are GraphQL
# equivalents for two of the read shapes called out in #1147 (PR state reads,
# check-run status), kept to the SAME output contracts as their REST
# counterparts (rl_pr_state, `gh pr checks --json name,state,bucket`) so
# future callers can swap them in without reshaping downstream parsing.
# STATUS: no production call site consumes these yet — the only #1147 GraphQL
# path that is live today is pr-labels.sh label_status's inline fallback
# (deliberately inline there, NOT shared from here: pr-labels.sh must not
# source review-lib.sh per the #883 ledger convention documented in that
# file). A previous rl_label_status_gql helper here was removed for exactly
# that reason — it duplicated the live inline fallback with no possible
# caller. Behaviour is pinned by skills/tests/review-lib-rate-limit.test.sh.

# rl_pr_state_gql <pr> — GraphQL equivalent of rl_pr_state. Same one-line JSON
# shape: {state, draft, head, labels}.
rl_pr_state_gql() {
  local pr="${1:?rl_pr_state_gql: pr required}" repo
  repo=$(rl__repo) || return 1
  if [ "$(sge_pr_host)" = azdo ]; then rl_pr_state "$pr"; return; fi   # Azure Repos (#3028): same shape
  gh api graphql -f query='
    query($owner:String!,$repo:String!,$pr:Int!){
      repository(owner:$owner,name:$repo){ pullRequest(number:$pr){
        state
        isDraft
        headRefOid
        labels(first:20){ nodes{ name } } } } }' \
    -f owner="${repo%/*}" -f repo="${repo#*/}" -F pr="$pr" \
    --jq '.data.repository.pullRequest | {state: (.state|ascii_downcase), draft: .isDraft, head: .headRefOid, labels: [.labels.nodes[].name]}'
}

# rl_checks_status_gql <pr> — GraphQL equivalent of `gh pr checks`: JSON array
# of {name,state,bucket,isRequired} for the head commit's combined status-check
# rollup (statusCheckRollup). `isRequired` mirrors `gh pr checks --required`'s
# filter input so a future caller can narrow to genuinely-required checks.
# `bucket` mirrors gh's own pass/fail/pending/skipping
# buckets so the required-check guard (assert_required_checks_green) — which
# treats ANY bucket other than "pass"/"skipping" as blocking — can consume it
# unchanged. CRITICAL (fail-safe): only genuinely-neutral/skipped terminal
# conclusions map to "skipping"; every other non-success terminal state
# (CANCELLED, ACTION_REQUIRED, STARTUP_FAILURE, STALE, TIMED_OUT, FAILURE)
# maps to "fail" so a cancelled/errored required check can never be mistaken
# for a clean one and arm auto-merge (issue #1147).
#
# LATEST RUN PER CHECK (issue #2212). `statusCheckRollup.contexts` returns EVERY
# run recorded against the head commit, not one row per check: re-running a
# workflow adds a new CheckRun beside the old one. Measured on three merged
# PRs in this repo, `Require pr-reviewed label` carried FAILURE, FAILURE,
# CANCELLED and SUCCESS entries **on the same head commit** (#2202) — the
# earlier rows are simply the gate's expected pre-swap red. Emitting all of
# them made every one of those green, merged PRs read as failing, which is the
# "correctly-working gate looks permanently broken" misreading #2212 was
# raised for. `gh pr checks` does NOT have this problem — it already collapses
# to the latest run per name — so this helper, whose whole contract is to be
# its GraphQL equivalent, must collapse identically or it is not a drop-in.
# Reduction rules, both fail-SAFE:
#   * newest wins, keyed on completedAt ?? startedAt ?? createdAt;
#   * a run with NO timestamp (queued, not yet started) sorts NEWEST, so a
#     fresh queued re-run reports `pending` rather than letting a stale
#     completed SUCCESS stand in for it;
#   * on a timestamp tie, the WORST bucket wins (fail > pending > skipping >
#     pass) so a tie can never resolve in favour of green.
rl_checks_status_gql() {
  local pr="${1:?rl_checks_status_gql: pr required}" repo raw total got
  repo=$(rl__repo) || return 1
  # Azure Repos (#3028): no statusCheckRollup; use `sge_gh_pr checks` (DP5 rows).
  if [ "$(sge_pr_host)" = azdo ]; then rl__azdo_unrouted rl_checks_status_gql; return 1; fi
  raw=$(gh api graphql -f query='
    query($owner:String!,$repo:String!,$pr:Int!){
      repository(owner:$owner,name:$repo){ pullRequest(number:$pr){
        commits(last:1){ nodes{ commit{ statusCheckRollup{ contexts(first:100){
          totalCount
          nodes{
            __typename
            ... on CheckRun { name conclusion status startedAt completedAt isRequired(pullRequestNumber:$pr) }
            ... on StatusContext { context state createdAt isRequired(pullRequestNumber:$pr) }
          } } } } } } } } }' \
    -f owner="${repo%/*}" -f repo="${repo#*/}" -F pr="$pr" \
    --jq '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts
      | { total: .totalCount, nodes: [ .nodes[] |
      if .__typename == "CheckRun" then
        { name: .name,
          state: (.conclusion // .status // "PENDING" | ascii_upcase),
          bucket: ((.conclusion // "" | ascii_upcase) as $c |
                   if $c == "SUCCESS" then "pass"
                   elif $c == "" then "pending"
                   elif $c == "NEUTRAL" or $c == "SKIPPED" then "skipping"
                   else "fail" end),
          isRequired: (.isRequired // false),
          _t: (.completedAt // .startedAt // "9999") }
      else
        { name: .context,
          state: (.state | ascii_upcase),
          bucket: ((.state | ascii_upcase) as $s |
                   if $s == "SUCCESS" then "pass"
                   elif $s == "PENDING" or $s == "EXPECTED" then "pending"
                   else "fail" end),
          isRequired: (.isRequired // false),
          _t: (.createdAt // "9999") }
      end ] }') || return 1

  # FAIL CLOSED on a truncated rollup (#2212, same discipline as #717's
  # rl_unresolved_threads). The reduction below is only correct over the
  # COMPLETE run list: contexts come back in creation order, so a truncated
  # page drops the NEWEST runs — and reporting a stale SUCCESS in place of a
  # newer FAILURE is fail-OPEN. Duplicates make this closer than the distinct
  # check count suggests (measured 40-52 contexts on this repo's PRs for
  # 35-45 distinct checks). An incomplete answer is unverifiable, so refuse
  # rather than reduce over it.
  total=$(jq -r '.total // 0' <<<"$raw" 2>/dev/null) || return 1
  got=$(jq -r '.nodes | length' <<<"$raw" 2>/dev/null) || return 1
  if [ "${total:-0}" -gt "${got:-0}" ]; then
    echo "rl_checks_status_gql: rollup truncated ($got of $total contexts) — refusing to reduce over an incomplete run list (issue #2212)" >&2
    return 1
  fi

  jq -c '.nodes
      | group_by(.name)
      | map( (map(._t) | max) as $newest
             | map(select(._t == $newest))
             | sort_by(if   .bucket == "fail"     then 0
                       elif .bucket == "pending"  then 1
                       elif .bucket == "skipping" then 2
                       else 3 end)
             | first
             | del(._t) )' <<<"$raw"
}

# --- Delegation policy (standing orders) -- references/delegation-policy.md ---
# Product-neutral: the operator's policy arrives as SGE_DELEGATION_POLICY_JSON or
# SGE_DELEGATION_POLICY_FILE (helpers in delegation-policy.sh). NO policy / an
# invalid one => every wrapper prints nothing and the hard-coded holds apply.
_rl_dp_load() {
  declare -F dp_policy_json >/dev/null 2>&1 && return 0
  # shellcheck source=skills/pr-review/delegation-policy.sh
  . "$(dirname "${BASH_SOURCE[0]}")/delegation-policy.sh"
}

# rl_policy_order <kind> [trigger] -- the id of the policy's order of <kind>
# (and <trigger>); nothing when none / no policy.
rl_policy_order() {
  _rl_dp_load
  dp_order_for "$@"
}

# rl_policy_approval_for <owner/repo#N> -- ids of recorded approvals (a
# recorded-approvals order) whose scope names this PR; nothing when none.
rl_policy_approval_for() {
  _rl_dp_load
  [ -n "$(dp_order_for recorded-approvals)" ] || return 0
  dp_approvals_for "$1"
}

# rl_hold_release_order <pr> -- the hold-release order id when THIS review may
# release the PR's `hold` (self-fixed security MAJOR, independent session,
# no excluded category/path, no human-only hold); nothing otherwise.
rl_hold_release_order() {
  local pr="$1" repo
  # Azure Repos (#3028): release-hold is refused there (needs a human); no order.
  if [ "$(sge_pr_host)" = azdo ]; then return 0; fi
  _rl_dp_load
  repo="${GH_REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)}" || return 0
  [ -n "$repo" ] || return 0
  dp_hold_release_eligible "$repo" "$pr"
}
