#!/usr/bin/env bash
# triggers.sh — does the description make the agent load the skill when it should, and only then?
# Runs every query in evals/triggers.json through `claude -p` in an
# empty project that has only this skill (isolated from user skills/plugins/MCP), with tools
# limited to read-only ones, and records whether the Skill tool was called for it.
#
#   bench/triggers.sh [--runs N] [--model sonnet]     (real, billed runs: ~20 small calls per run)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
runs=1 model=sonnet
while [ $# -gt 0 ]; do
  case "$1" in --runs) runs=$2; shift 2 ;; --model) model=$2; shift 2 ;; *) echo "unknown arg $1" >&2; exit 1 ;; esac
done
set_file="$here/../evals/triggers.json"
proj=$(mktemp -d)
mkdir -p "$proj/.claude/skills" && cp -R "$here/../skills/flagsmith-flag-retire" "$proj/.claude/skills/"
(cd "$proj" && git init -q)
out="$here/results/triggers-$(date -u +%Y%m%dT%H%M%SZ).json"
n=$(jq length "$set_file")
results='[]'
for i in $(seq 0 $((n - 1))); do
  q=$(jq -r ".[$i].query" "$set_file"); want=$(jq -r ".[$i].should_trigger" "$set_file")
  hits=0
  for _ in $(seq 1 "$runs"); do
    got=$(cd "$proj" && claude -p "$q" --model "$model" --output-format stream-json --verbose --max-turns 2 \
      --setting-sources project,local --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
      --allowedTools Skill Read Glob Grep --disallowedTools Bash Edit Write 2>/dev/null \
      | jq -r 'select(.type=="assistant") | .message.content[]? | select(.type=="tool_use" and .name=="Skill") | .input.skill' \
      | grep -c 'flagsmith-flag-retire' || true)
    [ "${got:-0}" -gt 0 ] && hits=$((hits + 1))
  done
  rate=$(jq -n --argjson h "$hits" --argjson r "$runs" '$h / $r')
  results=$(jq -c --arg q "$q" --argjson w "$want" --argjson rate "$rate" '. + [{query: $q, should_trigger: $w, trigger_rate: $rate, correct: (($rate >= 0.5) == $w)}]' <<<"$results")
  printf '%s %-5s rate=%s  %s\n' "$(jq -r '.[-1] | if .correct then "ok  " else "MISS" end' <<<"$results")" "$want" "$rate" "${q:0:80}"
done
mkdir -p "$(dirname "$out")"
printf '%s\n' "$results" >"$out"
jq -r '"\n\(map(select(.correct)) | length)/\(length) correct · should-trigger recall \(map(select(.should_trigger)) | (map(select(.correct)) | length) / length * 100 | round)% · should-not rejected \(map(select(.should_trigger | not)) | (map(select(.correct)) | length) / length * 100 | round)%"' <<<"$results"
echo "saved $out"
