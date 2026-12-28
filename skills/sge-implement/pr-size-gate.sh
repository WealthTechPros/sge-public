#!/usr/bin/env bash
# PR limits gate (sge#3706, SPEC-124): size, missing tests, test-to-code ratio.
#
#   bash pr-size-gate.sh [base] [head]   # defaults: origin/main HEAD
#
# Limits, exclusions and mode are in pr-limits.conf beside this script. It reads
# the diff as data and never runs the PR's code. For an exception, CI sets
# PR_LIMIT_APPROVERS (space-separated logins) and PR_EVENTS_FILE (the PR's issue
# events, one JSON object per line).
# Exit: 0 pass, or over a limit in report mode; 1 over a limit; 2 not measurable.
set -uo pipefail

BASE="${1:-origin/main}"
HEAD_REF="${2:-HEAD}"
CONF="$(dirname "${BASH_SOURCE[0]}")/pr-limits.conf"
die() { echo "pr-size: $*" >&2; exit 2; }

mode="" max="" ratio="" floor="" label=""
exclude=() code=() tests=() not_tests=() protect=()
while read -r key val _; do
  case "$key" in
    ''|'#'*) ;;
    mode) mode="$val" ;;
    max_changed_lines) max="$val" ;;
    max_test_ratio) ratio="$val" ;;
    test_ratio_floor) floor="$val" ;;
    exception_label) label="$val" ;;
    exclude) exclude+=(":(top,exclude,glob)$val") ;;
    code) code+=(":(top,glob)$val") ;;
    tests) tests+=(":(top,glob)$val"); not_tests+=(":(top,exclude,glob)$val") ;;
    protect) protect+=(":(top,glob)$val") ;;
    *) die "unknown setting '$key' in $CONF" ;;
  esac
done < <(tr -d '\r' < "$CONF")
[[ "$mode" =~ ^(report|blocking)$ ]] || die "mode must be report or blocking, got '$mode'"
for v in "$max" "$ratio" "$floor"; do
  [[ "$v" =~ ^[0-9]+$ ]] || die "limits must be whole numbers, got '$v'"
done

count() { # <awk sum> <pathspec...>
  local sum="$1"; shift
  git diff --numstat "$BASE...$HEAD_REF" -- "$@" "${exclude[@]}" | awk "{ s += $sum } END { print s + 0 }"
}
{ total="$(count '$1 + $2' ':(top)')" \
  && code_added="$(count '$1' "${code[@]}" "${not_tests[@]}")" \
  && test_added="$(count '$1' "${tests[@]}")" \
  && uncounted="$(git diff --numstat "$BASE...$HEAD_REF" -- ':(top)' "${exclude[@]}" | sed -n 's/^-\t-\t//p')" \
  && guarded="$(git diff --no-renames --name-only "$BASE...$HEAD_REF" -- "${protect[@]}")"
} || die "cannot compare '$BASE' with '$HEAD_REF'"

problems=()
[ "$total" -le "$max" ] || problems+=("size: $total changed lines, limit $max: split it")
[ "$code_added" -eq 0 ] || [ "$test_added" -gt 0 ] || problems+=("no-test: $code_added code lines added and no test lines")
[ "$test_added" -le "$floor" ] || [ "$test_added" -le $((ratio * code_added)) ] \
  || problems+=("test-ratio: $test_added test lines for $code_added code lines, limit ${ratio}x: cut repeated tests")
# A stray NUL byte or a .gitattributes line makes git report no line count.
[ -z "$uncounted" ] || problems+=("uncounted: git cannot count lines in: ${uncounted//$'\n'/ }")
[ -z "$guarded" ] || problems+=("protected: changes this check: ${guarded//$'\n'/ }")

echo "pr-size: $total changed lines, $code_added code and $test_added test lines added"
[ "${#problems[@]}" -gt 0 ] || { echo "pr-size: ok"; exit 0; }

# The latest event for the label decides: who applied it, not that it exists.
approver=""
if [ -n "${PR_EVENTS_FILE:-}" ]; then
  approver="$(jq -rs --arg label "$label" --arg people "${PR_LIMIT_APPROVERS:-}" '
    map(select((.event == "labeled" or .event == "unlabeled") and .label.name == $label)) | last
    | select(.event == "labeled" and .actor.type == "User" and .performed_via_github_app == null)
    | .actor.login | select(ascii_downcase as $l | $people | ascii_downcase | split(" ") | index($l))
  ' "$PR_EVENTS_FILE")" || die "cannot read the label events"
fi
if [ -n "$approver" ]; then
  printf 'pr-size: exception by %s: %s\n' "$approver" "${problems[@]}"
  exit 0
fi
if [ "$mode" = report ]; then
  printf '::warning::pr-size: would fail: %s\n' "${problems[@]}"
  exit 0
fi
printf '::error::pr-size: %s\n' "${problems[@]}"
exit 1
