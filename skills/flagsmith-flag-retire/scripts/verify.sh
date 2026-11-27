#!/usr/bin/env bash
# verify.sh — READ-ONLY validator for the code change. Run it after editing, fix what it reports,
# run it again. It proves three things and records them in .flagsmith-retire/verify.json:
#   1. no reference to any planned flag is left (code, constants, tests, CI; docs are ignored)
#   2. the diff stays inside the files scan.sh reported (anything else is listed for review)
#   3. the project's tests pass
#
#   verify.sh [--test-cmd "<command>"]     (or set RETIRE_TEST_CMD)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

test_cmd=${RETIRE_TEST_CMD:-}
while [ $# -gt 0 ]; do
  case "$1" in
    --test-cmd) test_cmd=$2; shift 2 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) die "Unknown argument '$1'." "See: verify.sh --help" ;;
  esac
done

root=$(repo_root)
dir=$(state_dir)
cd "$root"
[ -s "$dir/plan.json" ] || die "No plan found." "Run scan.sh first."
plan_id=$(cut -c1-8 "$dir/plan.sha256")
names=$(jq -r '.flags[] | select((.refs | length) > 0) | .name' "$dir/plan.json")

# 1. Remaining references.
remaining=""
if [ -n "$names" ]; then
  # shellcheck disable=SC2086
  remaining=$(bash "$here/refs.sh" --count --root "$root" $names | awk '$2 > 0')
fi

# 2. Blast radius: changed files that scan.sh did not report.
allowed=$(jq -r '[.flags[] | (.refs[].file), (.consts[].file)] | unique[]' "$dir/plan.json")
changed=$( { git diff --name-only HEAD 2>/dev/null; git ls-files --others --exclude-standard; } | { grep -v "^$STATE_DIRNAME/" || true; } | sort -u)
extra=$(comm -13 <(printf '%s\n' "$allowed" | sort -u) <(printf '%s\n' "$changed" | sed '/^$/d') || true)

# 3. Tests.
detect_tests() {
  if [ -f package.json ] && jq -e '.scripts.test // "" | test("no test specified") | not' package.json >/dev/null 2>&1 \
     && jq -e '.scripts.test' package.json >/dev/null 2>&1; then echo "npm test --silent"
  elif [ -f pytest.ini ] || [ -f conftest.py ] || grep -qs '\[tool.pytest' pyproject.toml; then echo "python3 -m pytest -q"
  elif ls tests/test_*.py test_*.py >/dev/null 2>&1; then echo "python3 -m unittest discover -q"
  elif [ -f go.mod ]; then echo "go test ./..."
  elif [ -f Cargo.toml ]; then echo "cargo test -q"
  elif [ -f Makefile ] && grep -qE '^test:' Makefile; then echo "make test"
  elif [ -x gradlew ]; then echo "./gradlew test -q"
  elif [ -f pom.xml ]; then echo "mvn -q test"
  elif [ -f Gemfile ] && [ -d spec ]; then echo "bundle exec rspec"
  fi
}
[ -n "$test_cmd" ] || test_cmd=$(detect_tests)
tests_ok=null
if [ -n "$test_cmd" ]; then
  if bash -c "$test_cmd" >"$dir/test.log" 2>&1; then tests_ok=true; else tests_ok=false; fi
fi

ok=false
[ -z "$remaining" ] && [ "$tests_ok" = true ] && ok=true
jq -n --arg id "$plan_id" --argjson ok "$ok" --arg rem "$remaining" --arg extra "$extra" \
  --arg cmd "$test_cmd" --argjson tests "$tests_ok" --arg head "$(git rev-parse HEAD)" '
  {plan: $id, ok: $ok, head: $head, test_cmd: $cmd, tests_passed: $tests,
   remaining: ($rem | split("\n") | map(select(length > 0))),
   outside_plan: ($extra | split("\n") | map(select(length > 0)))}' >"$dir/verify.json"

echo "VERIFY plan $plan_id"
if [ -z "$remaining" ]; then echo "  refs: 0 left for $(printf '%s' "$names" | grep -c . || true) flag(s)"
else printf '%s\n' "$remaining" | sed 's/^/  LEFT /'; fi
[ -z "$extra" ] || printf '%s\n' "$extra" | sed 's/^/  OUTSIDE PLAN (explain or revert) /'
case "$tests_ok" in
  true) echo "  tests: PASS ($test_cmd)" ;;
  false) echo "  tests: FAIL ($test_cmd), last lines of $STATE_DIRNAME/test.log:"; tail -n 20 "$dir/test.log" | redact | sed 's/^/    /' ;;
  null) echo "  tests: no test command detected; ask the user for one and re-run with --test-cmd" ;;
esac
git diff --shortstat HEAD | sed 's/^ */  diff: /'
if [ "$ok" = true ]; then echo "OK ready for pr.sh"; else echo "NOT OK fix the items above and re-run verify.sh"; exit 1; fi
