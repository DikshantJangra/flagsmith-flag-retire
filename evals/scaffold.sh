#!/usr/bin/env bash
# Shared scaffold for the eval cases: reseeds the local demo Flagsmith (bench/seed.sh) and puts a
# fresh acme-shop fixture repo bound to it in the current directory.
# Before `claude plugin eval`: make up && source bench/env.sh (exports the CLI credentials).
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
"$repo/bench/seed.sh" >/dev/null
# shellcheck disable=SC1091
. "$repo/bench/.secrets/seed.env"
cp -R "$repo/fixtures/acme-shop/." .
jq -n --argjson p "$PROJECT" --arg e "$DEV" '{project:$p,environment:$e,apiUrl:"http://localhost:8000"}' >flagsmith.json
git init -q -b main && git add -A && git -c user.name=eval -c user.email=eval@example.com commit -qm init
