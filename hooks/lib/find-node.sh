#!/usr/bin/env bash
# Node.js discovery for the Cortex hooks (SPEC-108 §2.1e). Sourceable:
#   . find-node.sh; sge_find_node && "$SGE_NODE_BIN" script.mjs
# A client often starts hooks with a PATH that lacks Node.js even though it is
# installed (a GUI launch, a service, a remote desktop session). Trusting PATH
# alone then disables recall without anyone noticing, so look further:
#   1. SGE_NODE          explicit override, an absolute path to a node executable
#   2. node on PATH      no fork: the hot path costs one `command -v` (a relative answer is skipped)
#   3. standard install locations (installer, nvm, Volta, fnm, Homebrew, scoop)
# Sets SGE_NODE_BIN and SGE_NODE_VIA (override|path|fallback); returns 1 with
# both empty when none works. Read-only: never edits PATH or any setting.
# Only absolute candidates are probed. The hook's working directory is the
# repo, which is untrusted, so a relative path could run a planted file.
# Seam: SGE_NODE_SEARCH (newline-separated paths) replaces the standard list (tests).

# Absolute: /... anywhere; a drive-letter path only on Windows (elsewhere "C:" is a directory name).
sge_node_abs() {
  case "$1" in
    /*) return 0 ;;
    [A-Za-z]:[/\\]*) case "${OSTYPE:-}" in msys*|cygwin*|win32*) return 0 ;; esac ;;
  esac
  return 1
}

# A candidate counts only if it runs and answers like node (a stale shim does not).
sge_node_works() {
  sge_node_abs "$1" && [ -f "$1" ] && [ -x "$1" ] || return 1
  case "$("$1" --version 2>/dev/null)" in v[0-9]*) return 0 ;; *) return 1 ;; esac
}

# Newest WORKING install matching a version-manager glob (<root>/v<semver>/<tail>).
# A version-manager "current"/newest entry can be a stale or half-removed
# install (nvm left pointing at an uninstalled version); trying only the
# newest and giving up disables recall even though an older install under the
# same root is fine. Rank every match by version, newest first, and return the
# first one that actually runs -- preserving today's pick when the newest
# install works.
sge_node_newest() { # <root> <tail>
  local root="$1" tail="$2" d v n
  [ -n "$root" ] && [ -d "$root" ] || return 0
  local -a cand=()
  for d in "$root"/v[0-9]*; do
    [ -f "$d/$tail" ] || continue
    v="${d##*/v}"
    case "$v" in *[!0-9.]*|'') continue ;; esac
    local IFS=.
    # shellcheck disable=SC2086
    set -- $v
    n=$(( 10#${1:-0} * 1000000 + 10#${2:-0} * 1000 + 10#${3:-0} ))   # 10#: "08" is not octal
    cand+=("$n $d/$tail")
  done
  [ "${#cand[@]}" -gt 0 ] || return 0
  # Insertion sort descending by the numeric key -- a handful of installs at most.
  local i j tmp
  for ((i = 1; i < ${#cand[@]}; i++)); do
    tmp="${cand[i]}"; j=$((i - 1))
    while [ "$j" -ge 0 ] && [ "${cand[j]%% *}" -lt "${tmp%% *}" ]; do
      cand[j + 1]="${cand[j]}"; j=$((j - 1))
    done
    cand[j + 1]="$tmp"
  done
  local entry path
  for entry in "${cand[@]}"; do
    path="${entry#* }"
    sge_node_works "$path" && { printf '%s\n' "$path"; return 0; }
  done
  return 0
}

# One candidate path per line, most specific first. No forks.
sge_node_candidates() {
  if [ -n "${SGE_NODE_SEARCH+x}" ]; then printf '%s\n' "$SGE_NODE_SEARCH"; return 0; fi
  local h="${HOME:-}" d
  case "${OSTYPE:-}" in
    msys*|cygwin*|win32*)
      local sd="${SYSTEMDRIVE:-C:}" la="${LOCALAPPDATA:-}" ad="${APPDATA:-}"
      [ -n "${NVM_SYMLINK:-}" ] && printf '%s\n' "$NVM_SYMLINK/node.exe"
      [ -n "${FNM_MULTISHELL_PATH:-}" ] && printf '%s\n' "$FNM_MULTISHELL_PATH/node.exe"
      [ -n "${VOLTA_HOME:-}" ] && printf '%s\n' "$VOLTA_HOME/bin/node.exe"
      for d in "${PROGRAMFILES:-}" "${ProgramW6432:-}" "$sd/Program Files" "$sd/Program Files (x86)"; do
        [ -n "$d" ] && printf '%s\n' "$d/nodejs/node.exe"
      done
      [ -n "$la" ] && printf '%s\n' "$la/Programs/nodejs/node.exe" "$la/Volta/bin/node.exe"
      [ -n "$ad" ] && printf '%s\n' "$ad/fnm/aliases/default/node.exe"
      [ -n "$h" ] && printf '%s\n' "$h/scoop/apps/nodejs-lts/current/node.exe" "$h/scoop/apps/nodejs/current/node.exe"
      sge_node_newest "${NVM_HOME:-${ad:+$ad/nvm}}" node.exe
      ;;
    *)
      [ -n "${NVM_BIN:-}" ] && printf '%s\n' "$NVM_BIN/node"
      [ -n "${FNM_MULTISHELL_PATH:-}" ] && printf '%s\n' "$FNM_MULTISHELL_PATH/bin/node"
      [ -n "${VOLTA_HOME:-}" ] && printf '%s\n' "$VOLTA_HOME/bin/node"
      printf '%s\n' /opt/homebrew/bin/node /usr/local/bin/node /usr/bin/node
      if [ -n "$h" ]; then
        printf '%s\n' "$h/.volta/bin/node" \
          "$h/.local/share/fnm/aliases/default/bin/node" "$h/.fnm/aliases/default/bin/node" \
          "$h/Library/Application Support/fnm/aliases/default/bin/node" \
          "$h/.asdf/shims/node" "$h/.local/share/mise/shims/node" "$h/.local/bin/node"
        sge_node_newest "${NVM_DIR:-$h/.nvm}/versions/node" bin/node
      fi
      ;;
  esac
  return 0
}

sge_find_node() {
  SGE_NODE_BIN=""; SGE_NODE_VIA=""
  local c
  if [ -n "${SGE_NODE:-}" ] && sge_node_works "$SGE_NODE"; then
    SGE_NODE_BIN="$SGE_NODE"; SGE_NODE_VIA=override; return 0
  fi
  # A PATH holding "." or an empty element answers with a relative path into the repo: skip it.
  if c="$(command -v node 2>/dev/null)" && sge_node_abs "$c"; then
    SGE_NODE_BIN="$c"; SGE_NODE_VIA=path; return 0
  fi
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    if sge_node_works "$c"; then SGE_NODE_BIN="$c"; SGE_NODE_VIA=fallback; return 0; fi
  done < <(sge_node_candidates)
  return 1
}
