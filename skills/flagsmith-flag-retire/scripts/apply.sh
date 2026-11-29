#!/usr/bin/env bash
# apply.sh — the ONLY script that writes to Flagsmith. Archives (never deletes) the planned flags.
#
#   apply.sh --approve <plan-id> [--merged] [--governed-ok] [--dry-run]
#
# Gates, in order (each refusal says what to do next):
#   1. <plan-id> must match the sha256 of .flagsmith-retire/plan.json: the user approved exactly this plan.
#   2. The code PR must be merged (checked with gh), or the user said so (--merged). Flags with
#      no code left need no PR.
#   3. If any environment uses change requests, --governed-ok must be passed (explicit user consent:
#      archiving is project-wide and Flagsmith does not route it through change requests).
#   4. The default branch is re-searched: any remaining reference refuses, --merged or not.
#   5. Each flag's live state is re-read; a flag that changed since the scan is skipped (drift).
# Then, per flag: write its rollback command first, archive, read back is_archived, and confirm
# every environment still serves the planned state. Stops at the first Flagsmith error; an HTTP 409
# (change_requests_enabled) is never retried or worked around.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

approve="" merged=false governed_ok=false dry=false
while [ $# -gt 0 ]; do
  case "$1" in
    --approve) approve=$2; shift 2 ;;
    --merged) merged=true; shift ;;
    --governed-ok) governed_ok=true; shift ;;
    --dry-run) dry=true; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) die "Unknown argument '$1'." "See: apply.sh --help" ;;
  esac
done

root=$(repo_root)
dir=$(state_dir)
cd "$root"
plan="$dir/plan.json"
[ -s "$plan" ] || die "No plan found." "Run scan.sh and get the user's approval first."

# Gate 1: approval is bound to the exact plan content.
[ -n "$approve" ] || die "Missing --approve <plan-id>." "Show the plan to the user; pass the id they approved."
actual=$(sha256 "$plan")
[ "$actual" = "$(cat "$dir/plan.sha256")" ] || die "plan.json was modified after scan.sh froze it." "Re-run scan.sh and ask for approval again." 3
case "$actual" in "$approve"*) ;; *) die "Plan id '$approve' does not match the current plan (${actual:0:8})." "Show the current plan to the user and get approval for it." 3 ;; esac
[ "${#approve}" -ge 8 ] || die "Use the full 8-character plan id." "" 3

# Gate 2: code first, flag second.
needs_pr=$(jq '[.flags[] | select((.refs | length) > 0)] | length' "$plan")
if [ "$needs_pr" -gt 0 ] && [ "$merged" != true ]; then
  url=$(jq -r '.url // empty' "$dir/pr.json" 2>/dev/null || true)
  state=""
  if [ -n "$url" ] && command -v gh >/dev/null 2>&1; then state=$(gh pr view "$url" --json state --jq .state 2>/dev/null || true); fi
  [ "$state" = MERGED ] || die "The code change is not merged${url:+ ($url is ${state:-unknown})}." \
    "Archive only after the PR is merged and deployed. Re-run with --merged once the user confirms it is." 4
fi

# Gate 3: governed environments.
governed=$(jq -r '.governed | join(", ")' "$plan")
if [ -n "$governed" ] && [ "$governed_ok" != true ]; then
  die "$governed use(s) change requests. Archiving is a project-wide change that Flagsmith does not route through change requests." \
    "Ask the user: archive directly (re-run with --governed-ok), or archive from the dashboard following your change process." 5
fi

# Gate 4: trust the code, not the claim. The default branch itself must no longer read any planned flag.
planned=$(jq -r '.flags[].name' "$plan")
if [ -n "$planned" ]; then
  base=$(jq -r '.base // empty' "$dir/pr.json" 2>/dev/null || true)
  [ -n "$base" ] || base=$(default_branch)
  ref=$base
  if git remote get-url origin >/dev/null 2>&1; then
    git fetch -q origin "$base" 2>/dev/null || warn "git fetch failed; checking the last fetched origin/$base"
    ref="origin/$base"
  fi
  git rev-parse -q --verify "$ref^{commit}" >/dev/null 2>&1 \
    || die "Cannot read the default branch to confirm the code is gone." "Fetch it and re-run." 4
  snap=$(mktemp -d)
  git archive "$ref" | tar -x -C "$snap"
  # shellcheck disable=SC2086
  still=$(bash "$here/refs.sh" --count --root "$snap" $planned | awk '$2 > 0')
  rm -rf "$snap"
  [ -z "$still" ] || die "$ref still reads: $(printf '%s' "$still" | awk '{print $1" ("$3")"}' | tr '\n' ' ')" \
    "Merge (and deploy) the cleanup first, or re-run scan.sh if new code started reading the flag." 4
fi

# Gate 5: drift check against live state.
API_URL=$(jq -r .api_url "$plan"); PROJECT=$(jq -r .project.id "$plan"); export API_URL PROJECT
live=$(bash "$here/inventory.sh")
checked=$(jq -c --argjson live "$live" '
  ($live.features | map({key: .name, value: {envs, last_changed, permanent, experiment, required_by, variants, tags}}) | from_entries) as $now
  | [.flags[] | {name, id, enabled, value,
      status: (if $now[.name] == null then "gone" elif $now[.name] == .snapshot then "ok" else "drift" end)}]' "$plan")

if [ "$dry" = true ]; then
  jq -r '.[] | "DRY-RUN \(.name): \(if .status == "ok" then "would archive" elif .status == "gone" then "already archived or deleted; nothing to do" else "changed since the scan; would skip" end)"' <<<"$checked"
  exit 0
fi

rollback="$dir/rollback.sh"
[ -s "$rollback" ] || {
  printf '#!/usr/bin/env bash\n# Undo flagsmith-flag-retire archives (newest last). Safe to re-run.\nset -euo pipefail\nexport FLAGSMITH_API_URL=%q\n' "$API_URL"
} >"$rollback"
chmod +x "$rollback"

results='[]'
stop=""
for row in $(jq -r '.[] | @base64' <<<"$checked"); do
  r=$(base64 --decode <<<"$row" 2>/dev/null || base64 -D <<<"$row")
  name=$(jq -r .name <<<"$r"); id=$(jq -r .id <<<"$r"); status=$(jq -r .status <<<"$r")
  if [ -n "$stop" ]; then results=$(jq -c --arg n "$name" '. + [{name: $n, result: "not attempted"}]' <<<"$results"); continue; fi
  case "$status" in
    gone) results=$(jq -c --arg n "$name" '. + [{name: $n, result: "already archived"}]' <<<"$results"); continue ;;
    drift) results=$(jq -c --arg n "$name" '. + [{name: $n, result: "skipped: changed in Flagsmith since the scan (run scan.sh --only \($n) and ask again)"}]' <<<"$results"); continue ;;
  esac
  printf 'flagsmith feature update %q --unarchive --project %q  # %s plan %s\n' "$name" "$PROJECT" "$(date -u +%FT%TZ)" "${approve:0:8}" >>"$rollback"
  err=$(mktemp)
  if fs_try "$err" feature update "$id" --archive --project "$PROJECT" >/dev/null; then
    archived=$(fs api "api/v1/projects/$PROJECT/features/$id/" --jq '.is_archived')
    serving=$(jq -r '.envs[].key' <<<"$live")
    bad=""
    for key in $serving; do
      got=$(flagsmith eval "$name" -e "$key" --jq '.enabled' 2>/dev/null || echo "?")
      [ "$got" = "$(jq -r .enabled <<<"$r")" ] || bad="$bad $key"
    done
    if [ "$archived" = true ]; then
      results=$(jq -c --arg n "$name" --arg b "$bad" '. + [{name: $n, result: ("archived" + (if $b == "" then ", still serving the planned state" else ", WARNING: unexpected state in env(s)" + $b end))}]' <<<"$results")
    else
      results=$(jq -c --arg n "$name" '. + [{name: $n, result: "write accepted but is_archived is not true; check the dashboard"}]' <<<"$results")
    fi
  else
    msg=$(redact <"$err" | { grep -v '^Think this' || true; } | head -n 3 | tr '\n' ' ')
    sed -i.bak '$d' "$rollback" && rm -f "$rollback.bak" # nothing to roll back for this flag
    if grep -qiE '409|change_requests_enabled|change-request' "$err"; then
      stop="change_requests"
      results=$(jq -c --arg n "$name" --arg m "$msg" '. + [{name: $n, result: ("refused by change requests (409): " + $m)}]' <<<"$results")
    else
      stop="error"
      results=$(jq -c --arg n "$name" --arg m "$msg" '. + [{name: $n, result: ("failed: " + $m)}]' <<<"$results")
    fi
  fi
  rm -f "$err" "$err.out"
done

jq -n --arg id "${approve:0:8}" --argjson r "$results" --arg stop "$stop" '{plan: $id, results: $r, stopped: (if $stop == "" then null else $stop end)}' >"$dir/apply.json"
echo "APPLY plan ${approve:0:8} (archive only; nothing deleted)"
jq -r '.[] | "  \(.name): \(.result)"' <<<"$results"
echo "ROLLBACK bash $STATE_DIRNAME/rollback.sh   (or the single line for one flag)"
case "$stop" in
  change_requests) echo "STOPPED Flagsmith requires a change request here. Do not retry or work around it; ask the user to raise one in the dashboard."; exit 6 ;;
  error) echo "STOPPED on the first error above; nothing after it was attempted."; exit 2 ;;
esac
