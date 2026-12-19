#!/usr/bin/env bash
# Called only after pass has validated its existing attestation/thread/head guards.
# The controller, not this worker, owns independent authority and merge admission.
sge_defer_gate() {
  local pr="$1" head="$2" base="${SGE_REVIEW_BASE_COMMIT:-}" pair live_head live_base held
  [[ "$head" =~ ^[0-9a-f]{40}$ && "$base" =~ ^[0-9a-f]{40}$ ]] || {
    echo 'refusing deferred gate: full head/base pins required' >&2; return 1;
  }
  pair=$(gh pr view "$pr" --json headRefOid,baseRefOid --jq '[.headRefOid,.baseRefOid]|@tsv') || return 1
  IFS=$'\t' read -r live_head live_base <<< "$pair"
  [[ "$live_head" == "$head" && "$live_base" == "$base" ]] || {
    echo 'refusing deferred gate: reviewed head/base moved' >&2; return 1;
  }
  held=$(hold_status) || return 1
  [[ "$held" != *'hold=true'* ]] || return 1
  assert_required_checks_green || return 1
  gh pr comment "$pr" --body "<!-- sge-independent-gate-validation head=$head base=$base -->" >/dev/null || return 1
  echo "PR #$pr: pass guards validated; gate promotion deferred to controller"
}
