#!/usr/bin/env bash
# app-identity.sh -- the "requireAppIdentity" setting, sourced by review-lib.sh
# and pr-labels.sh. `"requireAppIdentity": true` in any of these turns it on, and
# none of them can turn another off:
#   $HOME/.claude/sge.json                       this machine
#   <worktree>/.claude/sge.json                  this checkout
#   .claude/sge.json on the repo's default branch
# When on, rl_gh and every writing pr-labels.sh command need a review App token
# (SGE_REVIEW_APP_*) and never fall back to the signed-in gh login.

# 0 only when this settings JSON (stdin) is readable and does not turn it on.
_sge_cfg_off() { # exactly one JSON object; empty input is "unreadable"
  jq -es 'length == 1 and (.[0] | type == "object" and (.requireAppIdentity // false) == false)' >/dev/null 2>&1
}

# 0 = required. Fails closed: an unreadable setting or unconfirmed repo is "required".
sge_app_required() { # [owner/repo being written to...]
  local top f repo out
  top=$(git rev-parse --show-toplevel 2>/dev/null) || top=""
  for f in "${HOME:-.}/.claude/sge.json" ${top:+"$top/.claude/sge.json"}; do
    # -L: a dangling symlink is unreadable, not absent.
    { [ -e "$f" ] || [ -L "$f" ]; } && ! { _sge_cfg_off < "$f"; } 2>/dev/null && return 0
  done
  repo="${GH_REPO:-$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)}"
  [ -n "$repo$*" ] || return 0
  for repo in $repo "$@"; do
    # No ?ref= means the default branch, so a PR branch cannot switch this off.
    if out=$(gh api -H 'Accept: application/vnd.github.raw+json' "repos/$repo/contents/.claude/sge.json" 2>&1); then
      printf '%s' "$out" | _sge_cfg_off || return 0
    else
      # Only a 404 on a repo we can see means "no settings file".
      [[ "$out" == *"HTTP 404"* ]] && gh api "repos/$repo" >/dev/null 2>&1 || return 0
    fi
  done
  return 1
}

# May this signed-in login APPROVE? Only when "reviewerLogin" in .claude/sge.json
# on the default branch names it: never the checkout or the PR head, so a PR
# cannot name its own approver.
sge_login_is_reviewer() { # <owner/repo> <login>
  [ -n "${2:-}" ] || return 1
  # gh's exit and output are checked first: jq 1.6 exits 0 on empty input.
  local out
  out=$(gh api -H 'Accept: application/vnd.github.raw+json' "repos/$1/contents/.claude/sge.json" 2>/dev/null) || return 1
  [ -n "$out" ] || return 1
  printf '%s' "$out" | jq -e --arg l "$2" '(.reviewerLogin | strings | ascii_downcase) == ($l | ascii_downcase)' >/dev/null 2>&1
}

sge_refuse_login_write() { # <what>
  echo "$1: REFUSING to use the signed-in gh login -- requireAppIdentity is set in .claude/sge.json and no review App token is available. Set SGE_REVIEW_APP_TOKEN (or SGE_REVIEW_APP_ID, _PRIVATE_KEY, _INSTALLATION_ID) and re-run." >&2
}
