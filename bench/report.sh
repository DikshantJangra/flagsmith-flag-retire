#!/usr/bin/env bash
# report.sh <results dir> — markdown table: mean ± sd per arm for tokens, cost, time, pass rate.
set -euo pipefail
d=${1:?usage: report.sh <results dir>}
for arm in skill baseline; do
  ls "$d"/"$arm"-*/usage.json >/dev/null 2>&1 || continue
  for f in "$d"/"$arm"-*; do
    jq -c --slurpfile g "$f/grade.json" '. + {pass: (($g[0] | map(select(.pass)) | length) / ($g[0] | length)), checks: ($g[0] | length)}' "$f/usage.json"
  done | jq -s -r --arg arm "$arm" '
    def mean(f): (map(f) | add / length);
    def sd(f): (mean(f) as $m | (map((f - $m) * (f - $m)) | add / length) | sqrt);
    def fmt(f): "\(mean(f) | round) ± \(sd(f) | round)";
    "| \($arm) | \(length) | \(fmt(.total)) | \(fmt(.input + .cache_creation)) | \(fmt(.cache_read)) | \(fmt(.output)) | $\(mean(.cost_usd) * 100 | round / 100) | \(fmt(.duration_s))s | \(fmt(.agent_turns)) | \(mean(.pass) * 100 | round)% |"'
done | { echo "| arm | runs | total tokens | uncached input | cache read | output | cost | time | tool turns | checks passed |"; echo "|---|---|---|---|---|---|---|---|---|---|"; cat; }
