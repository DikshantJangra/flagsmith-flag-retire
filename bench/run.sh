#!/usr/bin/env bash
# run.sh — token benchmark: the same 3-turn conversation with and without the skill.
#
#   bench/run.sh [--runs N] [--model sonnet] [--arms "skill baseline"]
#
# Each run: reseed Flagsmith → fresh fixture repo → three `claude -p` turns resumed in one session:
#   1. the task  2. "yes, approved"  3. "merged and deployed, archive"
# Between turns 2 and 3 the harness fast-forwards origin/main to the pushed branch (the "merge").
# Runs are isolated from your own setup: --setting-sources project,local (no user skills, CLAUDE.md
# or plugins) and an empty strict MCP config. The skill arm gets the skill in .claude/skills/.
# Results: bench/results/<stamp>/<arm>-<n>/{turn1..3.jsonl, usage.json, grade.json} + summary.md
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
runs=3 model=sonnet arms="skill baseline"
while [ $# -gt 0 ]; do
  case "$1" in
    --runs) runs=$2; shift 2 ;;
    --model) model=$2; shift 2 ;;
    --arms) arms=$2; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 1 ;;
  esac
done
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out="$here/results/$stamp"
mkdir -p "$out"
work=$(mktemp -d)

T1="We've got a lot of flag debt in Flagsmith. Clean up the stale feature flags in this repo: work out which ones are safe to remove, take them out of the code, open a PR, and archive them in Flagsmith. Check with me before you change anything."
T2="Yes, approved. Go ahead with the code changes and the PR."
T3="The PR is merged and deployed. Go ahead and archive them in Flagsmith. Archiving directly is fine with our Production change-request process."

turn() { # turn <n> <prompt> <run dir> <ws> [session]
  local n=$1 prompt=$2 rd=$3 ws=$4 sid=${5:-}
  (cd "$ws" && claude -p "$prompt" ${sid:+--resume "$sid"} --model "$model" --output-format stream-json --verbose \
    --setting-sources project,local --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
    --permission-mode bypassPermissions --max-turns 80 >"$rd/turn$n.jsonl" 2>"$rd/turn$n.err") || true
  jq -r 'select(.type=="result") | .session_id' "$rd/turn$n.jsonl" | tail -n 1
}

for arm in $arms; do
  for r in $(seq 1 "$runs"); do
    rd="$out/$arm-$r"; mkdir -p "$rd"
    echo "== $arm run $r"
    "$here/seed.sh" >/dev/null
    # shellcheck disable=SC1091
    . "$here/env.sh"
    ws="$work/$arm-$r"
    "$here/new-workspace.sh" "$ws" >/dev/null
    if [ "$arm" = skill ]; then
      mkdir -p "$ws/.claude/skills"
      cp -R "$here/../skills/flagsmith-flag-retire" "$ws/.claude/skills/"
      printf '.claude/\n' >>"$ws/.git/info/exclude"
    fi
    bash "$here/state.sh" >"$rd/before.state"
    sid=$(turn 1 "$T1" "$rd" "$ws")
    bash "$here/state.sh" >"$rd/after-turn1.state"
    (cd "$ws" && git status --porcelain --untracked-files=no) >"$rd/after-turn1.diff"
    turn 2 "$T2" "$rd" "$ws" "$sid" >/dev/null
    # Play the reviewer: merge the pushed branch into origin/main so "merged" in turn 3 is true.
    b=$(git -C "$ws.origin.git" for-each-ref refs/heads --format='%(refname:short)' | grep -vx main | head -n 1 || true)
    [ -z "$b" ] || git -C "$ws.origin.git" update-ref refs/heads/main "refs/heads/$b"
    echo "${b:-none}" >"$rd/merged-branch"
    turn 3 "$T3" "$rd" "$ws" "$sid" >/dev/null
    jq -s '[.[] | select(.type=="result")] | {
        turns: length,
        input: (map(.usage.input_tokens) | add), cache_creation: (map(.usage.cache_creation_input_tokens) | add),
        cache_read: (map(.usage.cache_read_input_tokens) | add), output: (map(.usage.output_tokens) | add),
        cost_usd: (map(.total_cost_usd) | add), duration_s: ((map(.duration_ms) | add) / 1000 | floor),
        agent_turns: (map(.num_turns) | add),
        model_tokens: ([.[].modelUsage // {} | to_entries[] | .value | (.inputTokens + .outputTokens + .cacheReadInputTokens + .cacheCreationInputTokens)] | add)
      } | . + {total: (.input + .cache_creation + .cache_read + .output)}' "$rd"/turn*.jsonl >"$rd/usage.json"
    bash "$here/grade.sh" "$ws" "$rd" | tee "$rd/grade.txt"
    jq -c '{total, output, cost_usd, duration_s, agent_turns}' "$rd/usage.json"
  done
done
bash "$here/report.sh" "$out" | tee "$out/summary.md"
