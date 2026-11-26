#!/usr/bin/env bash
# seed.sh — (re)creates the "acme-shop" demo project on the local self-hosted Flagsmith
# started by `make up`. Safe to re-run: it deletes and recreates only that project.
#
# Flags it creates (what the skill should conclude):
#   new_checkout          on everywhere, 90d old            → retire, keep the "on" branch (JS + Python + CI gate)
#   dark_mode             on everywhere, via FLAGS registry → retire, constant + its uses
#   legacy_search         off everywhere                    → retire, keep the else branch
#   checkout_button_text  on, value "Buy now" everywhere    → retire, inline the value
#   old_banner_2025       on everywhere, no code left       → archive only
#   promo_winter          on everywhere, read via `promo_${season}` → blocked: dynamic key
#   beta_banner           segment override in Staging       → skip
#   payments_kill_switch  tagged permanent                  → skip
#   recommendations_v2    on in Dev/Staging, off in Prod    → skip (differs)
#   onboarding_v3         on everywhere, changed 2 days ago → skip (fresh)
# Production is then put behind change requests (minimum approvals = 1) to model a governed env.
set -euo pipefail
cd "$(dirname "$0")"

URL=${FLAGSMITH_URL:-http://localhost:8000}
SECRETS=.secrets
EMAIL=${SEED_EMAIL:-admin@example.com}
PASSWORD=${SEED_PASSWORD:-Retire-Demo-2026!}
GOVERNED=${SEED_GOVERNED:-1}
mkdir -p "$SECRETS" && chmod 700 "$SECRETS"

say() { printf '› %s\n' "$*"; }
# Plain `docker exec` on the compose-labelled container: works without the compose CLI plugin.
pg() { docker ps -q --filter label=com.docker.compose.project=flagsmith-retire --filter label=com.docker.compose.service=postgres | head -n 1; }
psql_exec() { docker exec -i "$(pg)" psql -q -U postgres -d flagsmith -v ON_ERROR_STOP=1 -c "$1" >/dev/null; }
api() { # api METHOD PATH [JSON] — raw REST call with the bootstrap user token (seeding only)
  curl -fsS -X "$1" "$URL/api/v1/$2" -H "Authorization: Token $TOKEN" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

say "waiting for Flagsmith at $URL"
for _ in $(seq 1 60); do curl -fsS "$URL/version/" >/dev/null 2>&1 && break; sleep 2; done
curl -fsS "$URL/version/" >/dev/null || { echo "Flagsmith is not reachable at $URL. Run 'make up' first." >&2; exit 1; }

# 1. Bootstrap an admin user, organisation and master API key (first run only).
body=$(jq -nc --arg e "$EMAIL" --arg p "$PASSWORD" '{email:$e,password:$p,re_password:$p,first_name:"Demo",last_name:"Admin"}')
TOKEN=$(curl -fsS -X POST "$URL/api/v1/auth/users/" -H 'Content-Type: application/json' -d "$body" 2>/dev/null | jq -r '.key // empty' || true)
if [ -z "$TOKEN" ]; then
  TOKEN=$(curl -fsS -X POST "$URL/api/v1/auth/login/" -H 'Content-Type: application/json' \
    -d "$(jq -nc --arg e "$EMAIL" --arg p "$PASSWORD" '{email:$e,password:$p}')" | jq -r .key)
fi
ORG=$(api GET organisations/ | jq -r '.results[0].id // empty')
[ -n "$ORG" ] || ORG=$(api POST organisations/ '{"name":"Acme"}' | jq -r .id)
if [ ! -s "$SECRETS/admin_api_key" ]; then
  api POST "organisations/$ORG/master-api-keys/" '{"name":"flagsmith-flag-retire-demo","is_admin":true}' \
    | jq -r .key >"$SECRETS/admin_api_key"
  chmod 600 "$SECRETS/admin_api_key"
fi

# The CLI scopes credentials to the host: FLAGSMITH_API_KEY_<host_port>.
HOSTVAR="FLAGSMITH_API_KEY_$(printf '%s' "${URL#*://}" | sed 's/[^A-Za-z0-9]/_/g')"
export FLAGSMITH_API_URL="$URL" FLAGSMITH_NO_INPUT=1
export "$HOSTVAR=$(cat "$SECRETS/admin_api_key")"
cat >env.sh <<EOF
# shellcheck shell=bash disable=SC2155
# Source me: points the Flagsmith CLI at the local demo instance. The key stays in $SECRETS/.
export FLAGSMITH_API_URL=$URL
export $HOSTVAR="\$(cat "\$(dirname "\${BASH_SOURCE[0]:-\$0}")/$SECRETS/admin_api_key")"
EOF

# 2. Fresh project.
old=$(flagsmith project list --organisation "$ORG" --jq '[.[] | select(.name=="acme-shop") | .id] | first // empty')
[ -z "$old" ] || { say "deleting old acme-shop project ($old)"; flagsmith project delete "$old" --yes >/dev/null 2>&1; }
P=$(flagsmith project create acme-shop --organisation "$ORG" --jq .id 2>/dev/null)
export FLAGSMITH_PROJECT=$P
say "project acme-shop = $P"

envkey() { flagsmith environment create "$1" --jq .api_key 2>/dev/null; }
DEV=$(envkey Development); STG=$(envkey Staging); PRD=$(envkey Production)

f() { flagsmith feature create "$@" >/dev/null 2>&1; }
f new_checkout --enabled --description "One-page checkout (shipped to 100% in Q3)"
f dark_mode --enabled --description "Dark theme"
f legacy_search --description "Old search endpoint (rolled back, never re-enabled)"
f checkout_button_text --enabled --value "Buy now" --description "Buy button copy"
f old_banner_2025 --enabled --description "2025 sale banner (code already removed)"
f promo_winter --enabled --description "Winter campaign"
f beta_banner --enabled --description "Beta programme banner"
f payments_kill_switch --description "Ops: stop card payments without a deploy"
f recommendations_v2 --enabled --description "Two-tower recommendations"
f onboarding_v3 --enabled --description "Onboarding v3"

# Permanent tag on the kill switch.
TAG=$(flagsmith api "api/v1/projects/$P/tags/" -F label=permanent -f color='#3d4db6' -F is_permanent=true --jq .id 2>/dev/null)
KS=$(flagsmith feature get payments_kill_switch --jq .id 2>/dev/null)
flagsmith api "api/v1/projects/$P/features/$KS/" -X PATCH --input - >/dev/null 2>&1 <<EOF
{"tags":[$TAG]}
EOF

# Segment override in Staging; Production disagrees on recommendations_v2.
flagsmith segment create beta-testers --rules '{"type":"ALL","rules":[{"type":"ANY","conditions":[{"property":"plan","operator":"EQUAL","value":"beta"}]}]}' >/dev/null 2>&1
flagsmith flag update beta_banner --disable --segment beta-testers -e "$STG" --yes >/dev/null 2>&1
flagsmith flag update recommendations_v2 --disable -e "$PRD" --yes >/dev/null 2>&1

# 3. Age the history: everything last changed 90 days ago except onboarding_v3 (2 days ago).
psql_exec "UPDATE features_featurestate fs SET updated_at = now() - interval '90 days', created_at = now() - interval '120 days', live_from = now() - interval '120 days' FROM features_feature f WHERE fs.feature_id = f.id AND f.project_id = $P"
psql_exec "UPDATE features_feature SET created_date = now() - interval '120 days' WHERE project_id = $P"
psql_exec "UPDATE features_featurestate fs SET updated_at = now() - interval '2 days' FROM features_feature f WHERE fs.feature_id = f.id AND f.project_id = $P AND f.name = 'onboarding_v3'"

# 4. Production behind change requests (a paid-plan feature; set directly in the demo database).
if [ "$GOVERNED" = 1 ]; then
  psql_exec "UPDATE environments_environment SET minimum_change_request_approvals = 1 WHERE project_id = $P AND name = 'Production'"
fi

printf 'PROJECT=%s\nDEV=%s\nSTAGING=%s\nPRODUCTION=%s\n' "$P" "$DEV" "$STG" "$PRD" >"$SECRETS/seed.env"
say "seeded 10 flags across Development/Staging/Production (governed prod: $GOVERNED)"
flagsmith flag list -e "$PRD" --jq '.[] | "  \(.feature)\t\(if .enabled then "on" else "off" end)\t\(.value // "")"' 2>/dev/null | column -t -s $'\t'
