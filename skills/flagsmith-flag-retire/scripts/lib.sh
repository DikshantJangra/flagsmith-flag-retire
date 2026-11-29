# shellcheck shell=bash
# Shared helpers for flagsmith-flag-retire scripts. Sourced, never executed.
# Bash 3.2 compatible (stock macOS). Needs: flagsmith (CLI v2), jq, git; rg for code scans.

set -euo pipefail

# Never let the CLI prompt or open a browser from inside a script: fail loudly instead.
export FLAGSMITH_NO_INPUT=1

export RETIRE_VERSION="1.1.0"
STATE_DIRNAME=".flagsmith-retire"

die() { # die <what went wrong> [<next step>] [<exit code>]
  printf 'ERROR: %s\n' "$1" >&2
  if [ -n "${2:-}" ]; then printf 'NEXT: %s\n' "$2" >&2; fi
  exit "${3:-1}"
}
warn() { printf 'WARN: %s\n' "$1" >&2; }

need() { # need <cmd> <install hint>
  command -v "$1" >/dev/null 2>&1 || die "'$1' is not installed." "$2"
}

# Strip anything that looks like a credential before it can reach a transcript.
redact() {
  sed -E \
    -e 's/(Token|Api-Key|Bearer|X-Environment-Key:)[[:space:]]+[A-Za-z0-9._$+=\/-]+/\1 <redacted>/g' \
    -e 's/ser\.[A-Za-z0-9]{10,}/ser.<redacted>/g' \
    -e 's/[A-Za-z0-9]{8}\.[A-Za-z0-9]{32,}/<redacted-key>/g'
}

# fs <args...>: run the Flagsmith CLI; on failure print its (redacted) error and exit 2.
# Callers that need to inspect the failure use fs_try instead.
fs() {
  local err rc=0 out
  err=$(mktemp)
  out=$(flagsmith "$@" 2>"$err") || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'ERROR: flagsmith %s failed (exit %s)\n' "$1 ${2:-}" "$rc" >&2
    { printf '%s\n' "$out"; cat "$err"; } | redact | head -n 6 >&2
    rm -f "$err"
    exit 2
  fi
  rm -f "$err"
  printf '%s\n' "$out"
}

# fs_try <errfile> <args...>: like fs but returns the exit code and keeps stdout+stderr in <errfile>.
fs_try() {
  local errfile=$1; shift
  flagsmith "$@" >"$errfile.out" 2>"$errfile" && { cat "$errfile.out"; return 0; }
  local rc=$?
  cat "$errfile.out" >>"$errfile"
  return "$rc"
}

# fs_paged <path> <jq expr mapping one page to an array>: follows DRF `next` links.
fs_paged() {
  local path=$1 filt=$2 acc='[]' page next
  while [ -n "$path" ]; do
    page=$(fs api "$path")
    acc=$(jq -c --argjson acc "$acc" "\$acc + ($filt)" <<<"$page")
    next=$(jq -r '.next // empty' <<<"$page")
    if [ -n "$next" ]; then
      # `next` is absolute; the CLI wants a path relative to its API base URL.
      path=${next#"$API_URL"/}
      [ "$path" = "$next" ] && path=$(sed -E 's#^https?://[^/]+/##' <<<"$next")
    else
      path=""
    fi
  done
  printf '%s\n' "$acc"
}

sha256() { # sha256 <file> → hex digest
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

repo_root() {
  git rev-parse --show-toplevel 2>/dev/null || die "Not inside a git repository." "cd into the repository that uses these flags and re-run."
}

state_dir() { # creates the state dir and keeps it out of git without touching .gitignore
  local root dir
  root=$(repo_root)
  dir="$root/$STATE_DIRNAME"
  mkdir -p "$dir"
  local excl
  excl="$(git -C "$root" rev-parse --git-path info/exclude)"
  case "$excl" in /*) ;; *) excl="$root/$excl" ;; esac
  mkdir -p "$(dirname "$excl")"
  grep -qxF "$STATE_DIRNAME/" "$excl" 2>/dev/null || printf '%s/\n' "$STATE_DIRNAME" >>"$excl"
  printf '%s\n' "$dir"
}

# Resolve the bound project and API URL the same way the CLI does (flags > env > flagsmith.json).
load_context() {
  local cfg
  cfg=$(fs config --json)
  API_URL=$(jq -r '.apiUrl.value // "https://api.flagsmith.com"' <<<"$cfg")
  API_URL=${API_URL%/}
  PROJECT=$(jq -r '.project.value // empty' <<<"$cfg")
  [ -n "$PROJECT" ] || die "No Flagsmith project is bound to this directory." \
    "Run 'flagsmith init' (or set FLAGSMITH_PROJECT) and re-run."
  export API_URL PROJECT
}

default_branch() { # the branch PRs target: origin's HEAD, else the first common local name
  local base b
  base=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)
  for b in main master trunk develop; do
    [ -n "$base" ] && break
    if git show-ref --verify --quiet "refs/heads/$b"; then base=$b; fi
  done
  printf '%s\n' "$base"
}
