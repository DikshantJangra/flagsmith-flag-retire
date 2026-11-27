#!/usr/bin/env bash
# state.sh — prints a canonical snapshot of what every environment serves in the demo project
# (enabled, value, override counts) plus the archived set. Used to prove "nothing changed".
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
. "$here/.secrets/seed.env"
export FLAGSMITH_PROJECT=$PROJECT FLAGSMITH_NO_INPUT=1
for k in "$DEV" "$STAGING" "$PRODUCTION"; do
  flagsmith flag list -e "$k" --jq '[.[] | [.feature, .enabled, .value, .segment_overrides, .identity_overrides]] | sort' 2>/dev/null
done
