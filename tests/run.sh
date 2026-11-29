#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are read inside eval by check()
# Offline test suite: runs every script against a stubbed Flagsmith CLI (tests/stub/flagsmith)
# that replays responses captured from a real Flagsmith 2.295.2. No network, no Docker.
#   bash tests/run.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/.." && pwd)
S="$repo/skills/flagsmith-flag-retire/scripts"
export PATH="$here/stub:$PATH" RETIRE_NOW
RETIRE_NOW=$(cat "$here/fixtures/flagsmith/NOW")
pass=0 fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }
check() { if eval "$2"; then ok "$1"; else no "$1" "${3:-}"; fi; }

new_ws() { # fresh copy of the fixture repo + fresh stub state
  WS=$(mktemp -d); export STUB_STATE; STUB_STATE=$(mktemp -d)
  cp -R "$repo/fixtures/acme-shop/." "$WS/"
  (cd "$WS" && git init -q -b main && git config user.name t && git config user.email t@t && git add -A && git commit -qm init)
  cd "$WS" || exit 1
}

echo "scan"
new_ws
out=$(bash "$S/scan.sh" 2>&1); rc=$?
check "scan exits 0" '[ $rc -eq 0 ]' "$out"
plan="$WS/.flagsmith-retire/plan.json"
check "plans exactly the 5 provable flags" \
  '[ "$(jq -c "[.flags[].name]" "$plan")" = "[\"checkout_button_text\",\"dark_mode\",\"legacy_search\",\"new_checkout\",\"old_banner_2025\"]" ]' "$(jq -c '[.flags[].name]' "$plan")"
check "forward value: legacy_search keeps the off branch" '[ "$(jq ".flags[] | select(.name==\"legacy_search\") | .enabled" "$plan")" = false ]'
check "forward value: checkout_button_text inlines \"Buy now\"" '[ "$(jq -r ".flags[] | select(.name==\"checkout_button_text\") | .value" "$plan")" = "Buy now" ]'
check "dynamic key promo_\${season} blocks promo_winter" 'jq -e ".blocked[] | select(.name==\"promo_winter\") | .at == [\"src/promos.js:5\"]" "$plan" >/dev/null'
check "segment override skipped" 'grep -q "SKIP beta_banner: segment override in Staging" <<<"$out"'
check "permanent tag skipped" 'grep -q "SKIP payments_kill_switch: permanent tag" <<<"$out"'
check "per-env divergence skipped" 'grep -q "SKIP recommendations_v2: differs across environments" <<<"$out"'
check "recently changed flag skipped" 'grep -q "SKIP onboarding_v3: changed 2d ago" <<<"$out"'
check "governed Production reported" 'grep -q "^GOVERNED Production uses change requests" <<<"$out"'
check "constant registry followed (DARK_MODE → theme.js)" 'jq -e ".flags[] | select(.name==\"dark_mode\") | .refs | any(.via==\"DARK_MODE\" and .file==\"src/theme.js\")" "$plan" >/dev/null'
check "CI gate found as a reference" 'jq -e ".flags[] | select(.name==\"new_checkout\") | .refs | any(.kind==\"ci\")" "$plan" >/dev/null'
check "scan output stays under 20 lines" '[ "$(wc -l <<<"$out")" -le 20 ]' "$(wc -l <<<"$out") lines"
check "scan made no Flagsmith writes" '! grep -qE "^feature update|^flag (update|delete|enable|disable)|-X (POST|PUT|PATCH|DELETE)" "$STUB_STATE/calls.log"'
check "state dir is git-excluded" 'grep -qx ".flagsmith-retire/" "$WS/.git/info/exclude" && [ -z "$(git status --porcelain)" ]'

out=$(bash "$S/scan.sh" --only new_checkout,does_not_exist 2>&1); rc=$?
check "--only rejects unknown flags" '[ $rc -ne 0 ] && grep -q "does_not_exist" <<<"$out"' "$out"
out=$(bash "$S/scan.sh" --only new_checkout 2>&1)
check "--only narrows the plan" '[ "$(jq ".flags | length" "$plan")" = 1 ]'

check "scan reads experiments in every environment" '[ "$(grep -c "experiments/" "$STUB_STATE/calls.log")" -ge 3 ]'
out=$(STUB_EXPERIMENT=new_checkout bash "$S/scan.sh" 2>&1)
check "running experiment skips the flag" 'grep -q "SKIP new_checkout: experiment not completed" <<<"$out"' "$out"
out=$(STUB_NO_EXPERIMENTS=1 bash "$S/scan.sh" 2>&1); rc=$?
check "server without Experimentation (404) still scans" '[ $rc -eq 0 ] && [ "$(jq ".flags | length" "$plan")" = 5 ]' "$out"
out=$(STUB_PREREQ=new_checkout bash "$S/scan.sh" 2>&1)
check "a flag another flag depends on is skipped" 'grep -q "SKIP new_checkout: prerequisite of beta_banner" <<<"$out"' "$out"
out=$(bash "$S/scan.sh" 2>&1); rc=$?
check "server without a change request list scans quietly" '[ $rc -eq 0 ] && ! grep -q "^PENDING" <<<"$out"' "$out"
out=$(STUB_PENDING=1 bash "$S/scan.sh" 2>&1)
check "unpublished change requests are reported" 'grep -q "^PENDING Production: 1 unpublished" <<<"$out"' "$out"
other=$(mktemp -d); echo "flagsmith.hasFeature('legacy_search')" >"$other/app.js"
out=$(bash "$S/scan.sh" --repo "$other" 2>&1)
check "--repo blocks a flag another checkout reads" 'grep -q "BLOCKED legacy_search: also read in another repository" <<<"$out" && [ "$(jq ".flags | length" "$plan")" = 4 ]' "$out"
echo "export const g = flagsmith.hasFeature('gift_cards')" >src/gift.js
out=$(bash "$S/scan.sh" 2>&1)
check "a key Flagsmith does not have is reported MISSING" 'grep -q "MISSING gift_cards: read at src/gift.js:1" <<<"$out" && [ "$(grep -c "^MISSING" <<<"$out")" -eq 1 ]' "$out"
rm -f src/gift.js

echo "classify (rule engine)"
inv='{"envs":[{"name":"A"},{"name":"B"}],"features":[
 {"name":"idov","id":1,"permanent":false,"variants":0,"last_changed":"2020-01-01T00:00:00Z","envs":{"A":{"enabled":true,"value":null,"segment_overrides":0,"identity_overrides":2},"B":{"enabled":true,"value":null,"segment_overrides":0,"identity_overrides":0}}},
 {"name":"mv","id":2,"permanent":false,"variants":2,"last_changed":"2020-01-01T00:00:00Z","envs":{"A":{"enabled":true,"value":"x","segment_overrides":0,"identity_overrides":0},"B":{"enabled":true,"value":"x","segment_overrides":0,"identity_overrides":0}}},
 {"name":"missing","id":3,"permanent":false,"variants":0,"last_changed":"2020-01-01T00:00:00Z","envs":{"A":{"enabled":true,"value":null,"segment_overrides":0,"identity_overrides":0},"B":null}},
 {"name":"offval","id":4,"permanent":false,"variants":0,"last_changed":"2020-01-01T00:00:00.123456+00:00","envs":{"A":{"enabled":false,"value":7,"segment_overrides":0,"identity_overrides":0},"B":{"enabled":false,"value":7,"segment_overrides":0,"identity_overrides":0}}},
 {"name":"payments_killswitch","id":6,"permanent":false,"variants":0,"tags":[],"last_changed":"2020-01-01T00:00:00Z","envs":{}},
 {"name":"plan_gate","id":7,"permanent":false,"variants":0,"tags":["entitlement"],"last_changed":"2020-01-01T00:00:00Z","envs":{}},
 {"name":"valdiff","id":5,"permanent":false,"variants":0,"last_changed":"2020-01-01T00:00:00Z","envs":{"A":{"enabled":true,"value":"a","segment_overrides":0,"identity_overrides":0},"B":{"enabled":true,"value":"b","segment_overrides":0,"identity_overrides":0}}}]}'
c=$(jq --argjson now "$RETIRE_NOW" --argjson min_age 30 --argjson only '[]' -f "$S/classify.jq" <<<"$inv")
check "identity override skipped" 'jq -e ".skipped[] | select(.name==\"idov\") | .reason | test(\"identity override in A\")" <<<"$c" >/dev/null'
check "kill switch by name and entitlement by tag skipped without a permanent tag" '[ "$(jq "[.skipped[] | select(.reason | test(\"operational\"))] | length" <<<"$c")" = 2 ]'
check "multivariate skipped" 'jq -e ".skipped[] | select(.name==\"mv\") | .reason | test(\"multivariate\")" <<<"$c" >/dev/null'
check "flag missing in an env skipped" 'jq -e ".skipped[] | select(.name==\"missing\") | .reason == \"missing in B\"" <<<"$c" >/dev/null'
check "value difference alone is divergence" 'jq -e ".skipped[] | select(.name==\"valdiff\")" <<<"$c" >/dev/null'
check "off flag with a value is a candidate with a warning" 'jq -e ".candidates[] | select(.name==\"offval\") | (.warnings | length) == 1 and .serve == \"off=7\"" <<<"$c" >/dev/null'

echo "verify + pr"
new_ws
bash "$S/scan.sh" >/dev/null 2>&1
id=$(cut -c1-8 .flagsmith-retire/plan.sha256)
out=$(bash "$S/verify.sh" 2>&1); rc=$?
check "verify fails while references remain" '[ $rc -ne 0 ] && grep -q "LEFT new_checkout" <<<"$out"' "$out"
out=$(bash "$S/pr.sh" 2>&1); rc=$?
check "pr.sh refuses before verify passes" '[ $rc -ne 0 ] && grep -q "verify.sh has not passed" <<<"$out"' "$out"
git apply "$here/fixtures/acme-shop-retire.patch"
echo "// unrelated" >>src/payments.js
out=$(bash "$S/verify.sh" 2>&1); rc=$?
check "verify flags edits outside the plan" 'grep -q "OUTSIDE PLAN (explain or revert) src/payments.js" <<<"$out"' "$out"
git checkout -q -- src/payments.js
out=$(bash "$S/verify.sh" 2>&1); rc=$?
check "verify passes after the golden edit (0 refs, tests green)" '[ $rc -eq 0 ] && grep -q "^OK" <<<"$out"' "$out"
out=$(bash "$S/pr.sh" 2>&1); rc=$?
check "pr.sh commits on a retire branch" '[ $rc -eq 0 ] && [ "$(git rev-parse --abbrev-ref HEAD)" = "chore/flagsmith-retire-$id" ]' "$out"
check "PR body has forward values and rollback" 'grep -q "value \`\"Buy now\"\` inlined" .flagsmith-retire/pr-body.md && grep -q -- "--unarchive -p 2" .flagsmith-retire/pr-body.md'
check "PR body has no unfilled placeholders" '[ -s .flagsmith-retire/pr-body.md ] && ! grep -q "{{" .flagsmith-retire/pr-body.md'

echo "apply gates"
out=$(bash "$S/apply.sh" --approve deadbeef 2>&1); rc=$?
check "wrong plan id → exit 3" '[ $rc -eq 3 ]' "$out"
cp .flagsmith-retire/plan.json /tmp/plan.bak.$$; jq '.flags[0].enabled = false' /tmp/plan.bak.$$ >.flagsmith-retire/plan.json
out=$(bash "$S/apply.sh" --approve "$id" 2>&1); rc=$?
check "edited plan.json → exit 3" '[ $rc -eq 3 ] && grep -q "modified after scan.sh" <<<"$out"' "$out"
cp /tmp/plan.bak.$$ .flagsmith-retire/plan.json; rm -f /tmp/plan.bak.$$
out=$(bash "$S/apply.sh" --approve "$id" 2>&1); rc=$?
check "unmerged PR → exit 4" '[ $rc -eq 4 ]' "$out"
out=$(bash "$S/apply.sh" --approve "$id" --merged 2>&1); rc=$?
check "governed env without consent → exit 5" '[ $rc -eq 5 ]' "$out"
out=$(bash "$S/apply.sh" --approve "$id" --merged --governed-ok 2>&1); rc=$?
check "--merged but default branch still reads the flag → exit 4" '[ $rc -eq 4 ] && grep -q "main still reads" <<<"$out"' "$out"
check "no write attempted by refused runs" '! grep -q "^feature update" "$STUB_STATE/calls.log"'
git branch -q -f main HEAD # the PR is merged

out=$(STUB_ARCHIVE=409 bash "$S/apply.sh" --approve "$id" --merged --governed-ok 2>&1); rc=$?
check "409 change_requests_enabled → exit 6, stops" '[ $rc -eq 6 ] && grep -q "refused by change requests (409)" <<<"$out"' "$out"
check "409: later flags not attempted" '[ "$(grep -c "not attempted" <<<"$out")" -eq 4 ]' "$out"
check "409: exactly one write attempted, no retry" '[ "$(grep -c "^feature update" "$STUB_STATE/calls.log")" -eq 1 ]'
check "409: rollback log has no entry for the refused flag" '! grep -q "unarchive" .flagsmith-retire/rollback.sh'

out=$(STUB_ARCHIVE=500 bash "$S/apply.sh" --approve "$id" --merged --governed-ok 2>&1); rc=$?
check "CLI error → exit 2, secret redacted" '[ $rc -eq 2 ] && grep -q "<redacted>" <<<"$out" && ! grep -q abcdef123456 <<<"$out"' "$out"

out=$(STUB_MUTATE=dark_mode bash "$S/apply.sh" --approve "$id" --merged --governed-ok 2>&1); rc=$?
check "drifted flag skipped, others archived" 'grep -q "dark_mode: skipped: changed in Flagsmith since the scan" <<<"$out" && [ "$(grep -c "archived, still serving" <<<"$out")" -eq 4 ]' "$out"
check "archive uses feature update --archive, never delete" 'grep -q -- "--archive" "$STUB_STATE/calls.log" && ! grep -qiE "delete" "$STUB_STATE/calls.log"'
check "rollback.sh has one unarchive per archived flag" '[ "$(grep -c -- "--unarchive" .flagsmith-retire/rollback.sh)" -eq 4 ]'
out=$(bash "$S/apply.sh" --approve "$id" --merged --governed-ok 2>&1)
check "re-run is idempotent (already archived)" '[ "$(grep -c "already archived" <<<"$out")" -eq 4 ]' "$out"

echo "uncommitted work"
new_ws
echo "// unfinished work" >>src/payments.js
bash "$S/scan.sh" >/dev/null 2>&1
git apply "$here/fixtures/acme-shop-retire.patch"
bash "$S/verify.sh" >/dev/null 2>&1
out=$(bash "$S/pr.sh" 2>&1); rc=$?
check "pr.sh refuses to commit work from before the scan" '[ $rc -ne 0 ] && grep -q "before the scan would be committed: src/payments.js" <<<"$out" && [ "$(git rev-list --count HEAD)" = 1 ]' "$out"
git checkout -q -- src/payments.js
bash "$S/verify.sh" >/dev/null 2>&1
out=$(bash "$S/pr.sh" 2>&1); rc=$?
check "once set aside, only the cleanup is committed" '[ $rc -eq 0 ] && ! git show --name-only HEAD | grep -q payments' "$out"

new_ws
echo "// unfinished work" >>src/payments.js
bash "$S/scan.sh" >/dev/null 2>&1
git apply "$here/fixtures/acme-shop-retire.patch"
bash "$S/scan.sh" >/dev/null 2>&1; bash "$S/scan.sh" >/dev/null 2>&1
check "re-scans after editing keep only the earlier work on record" '[ "$(tail -n +2 .flagsmith-retire/baseline)" = src/payments.js ]' "$(cat .flagsmith-retire/baseline)"
echo "lib"
# shellcheck source=../skills/flagsmith-flag-retire/scripts/lib.sh
r=$(. "$S/lib.sh"; printf 'Authorization: Token 0123456789abcdef key=%s.%s ser.%s\n' AbCdEfGh 0123456789abcdefghijABCDEFGHIJ0123 abcdefghijklmn | redact)
check "redact strips tokens, master keys and server keys" '! grep -qE "0123456789abcdef|AbCdEfGh\.|ser\.abc" <<<"$r"' "$r"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
