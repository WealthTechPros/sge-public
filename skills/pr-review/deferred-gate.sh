#!/usr/bin/env bash
# Called only after pass has validated its existing attestation/thread/head guards.
# The controller, not this worker, owns independent authority and merge admission.
sge_defer_claim() {
  local token="${SGE_REVIEW_DEFER_CLAIM_TOKEN:-}" claim meta id nonce owner status
  [[ "$token" =~ ^([0-9]+):([0-9a-f]+)$ ]] || return 1
  id="${BASH_REMATCH[1]}"; nonce="${BASH_REMATCH[2]}"
  owner="${SGE_REVIEW_CLAIM_HANDOFF_OWNER:-}"
  [[ -n "$owner" ]] || return 1
  claim=$(find_claim_comment review) || return 1
  [[ -n "$claim" ]] || return 1
  meta=$(parse_claim_metadata "$claim") || return 1
  [[ "$(jq -r '.id' <<<"$claim")" == "$id" ]] || return 1
  jq -e --arg owner "$owner" --arg nonce "$nonce" \
    '.owner == $owner and .dispatch == $nonce' <<<"$meta" >/dev/null || return 1
  claim_comment_live "$claim" || return 1
  status=$(label_status) || return 1
  [[ "$status" == *'reviewing=true'* ]] || return 1
}

sge_defer_gate() {
  local pr="$1" head="$2" base="${SGE_REVIEW_BASE_COMMIT:-}" from="${SGE_REVIEW_DELTA_FROM:-}" pair live_head base_ref live_base held
  [[ "$head" =~ ^[0-9a-f]{40}$ && "$base" =~ ^[0-9a-f]{40}$ ]] || {
    echo 'refusing deferred gate: full head/base pins required' >&2; return 1;
  }
  [[ -z "$from" || "$from" =~ ^[0-9a-f]{40}$ ]] || {
    echo 'refusing deferred gate: malformed quick re-review start' >&2; return 1;
  }
  sge_defer_claim || return 1
  # The base branch's live tip: a PR's stored baseRefOid lags it once the branch moves (#3847).
  pair=$(gh pr view "$pr" --json headRefOid,baseRefName --jq '[.headRefOid,.baseRefName]|@tsv') || return 1
  IFS=$'\t' read -r live_head base_ref <<< "$pair"
  [[ -n "$base_ref" ]] || return 1
  live_base=$(gh api "repos/$(_claim_repo_full)/git/ref/heads/$base_ref" --jq .object.sha) || return 1
  # A base that only moved forward keeps its receipt, which names the REVIEWED base:
  # the controller proves the PR's change is identical before the pass counts (#3852).
  [[ "$live_head" == "$head" ]] && { [[ "$live_base" == "$base" ]] ||
    [[ "$(gh api "repos/$(_claim_repo_full)/compare/$base...$live_base" --jq .status)" == ahead ]]; } || {
    echo 'refusing deferred gate: reviewed head moved or base rewritten' >&2; return 1;
  }
  held=$(all_holds_status) || return 1
  [[ "$held" == *' holds=' ]] || return 1
  assert_required_checks_green || return 1
  gh pr comment "$pr" --body "<!-- sge-independent-gate-validation head=$head base=$base${from:+ delta_from=$from} -->" >/dev/null || return 1
  echo "PR #$pr: pass guards validated; gate promotion deferred to controller"
}
