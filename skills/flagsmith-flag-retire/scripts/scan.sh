#!/usr/bin/env bash
# scan.sh — READ-ONLY. Preflight → inventory every environment → classify → find code refs →
# freeze a plan. Writes .flagsmith-retire/{inventory,plan}.json + plan.sha256; prints a short table.
#
#   scan.sh [--only a,b] [--min-age-days N] [--repo PATH]...
#
# --only           restrict the plan to these flags (use after the user picks a subset)
# --min-age-days   days without any change before a flag counts as stale
#                  (default: the project's own "stale_flags_limit_days", 30 unless changed)
# --repo           another checkout that reads the same project (repeatable); a flag it reads is BLOCKED
# Nothing here writes to Flagsmith or to the working tree.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

only="" min_age="" repos=""
while [ $# -gt 0 ]; do
  case "$1" in
    --only) only=$2; shift 2 ;;
    --repo) [ -d "${2:-}" ] || die "--repo ${2:-} is not a directory."
            repos="$repos$(cd "$2" && pwd)"$'\n'; shift 2 ;;
    --min-age-days) min_age=$2; shift 2 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) die "Unknown argument '$1'." "See: scan.sh --help" ;;
  esac
done
case "$min_age" in ''|*[!0-9]*) [ -z "$min_age" ] || die "--min-age-days needs a whole number of days." ;; esac

# ---- preflight -------------------------------------------------------------------------------
need flagsmith "Install the Flagsmith CLI v2: brew install Flagsmith/tap/flagsmith, or see https://github.com/Flagsmith/flagsmith-cli for other installers."
need jq "Install jq: https://jqlang.org/download/"
need rg "Install ripgrep: https://github.com/BurntSushi/ripgrep#installation"
need git "Install git."
cli=$(flagsmith --version 2>/dev/null | sed -E 's/.*v?([0-9]+\.[0-9]+\.[0-9]+).*/\1/')
[ "${cli%%.*}" -ge 2 ] 2>/dev/null || die "Flagsmith CLI $cli found; v2 or newer is required." "brew upgrade flagsmith (or reinstall from https://get.flagsmith.com)."
root=$(repo_root)
dir=$(state_dir)
cd "$root"

auth_err=$(mktemp)
if ! fs_try "$auth_err" auth status --json >/dev/null; then
  redact <"$auth_err" | head -n 3 >&2; rm -f "$auth_err" "$auth_err.out"
  die "The Flagsmith CLI is not authenticated for this instance." \
    "Run 'flagsmith login' (or export FLAGSMITH_API_KEY / the host-scoped FLAGSMITH_API_KEY_<host> for self-hosted) and re-run."
fi
rm -f "$auth_err" "$auth_err.out"
load_context

# Work that was already uncommitted, so pr.sh never commits it. Once the cleanup has edited a planned
# file at this HEAD, a re-scan keeps the first list.
head=$(git rev-parse HEAD 2>/dev/null || echo none)
dirty_now=$(git diff --name-only HEAD 2>/dev/null || true)
edited=""
if [ "$(head -n 1 "$dir/baseline" 2>/dev/null || true)" = "$head" ] && [ -s "$dir/planned" ]; then
  edited=$(printf '%s\n' "$dirty_now" | grep -vxF -f <(tail -n +2 "$dir/baseline") | grep -xF -f "$dir/planned" || true)
fi
if [ -z "$edited" ]; then
  printf '%s\n%s\n' "$head" "$dirty_now" >"$dir/baseline"
  : >"$dir/planned"
fi

# ---- inventory + classify ----------------------------------------------------------------------
bash "$here/inventory.sh" >"$dir/inventory.json"
[ -n "$min_age" ] || min_age=$(jq -r '.project.stale_days' "$dir/inventory.json")
only_json=$(jq -n -c --arg s "$only" '$s | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))')
jq --argjson now "${RETIRE_NOW:-$(date +%s)}" --argjson min_age "$min_age" --argjson only "$only_json" \
  -f "$here/classify.jq" "$dir/inventory.json" >"$dir/classified.json"
unknown=$(jq -r '.unknown | join(", ")' "$dir/classified.json")
[ -z "$unknown" ] || die "Not found (or already archived) in this project: $unknown" "Check the names with: flagsmith feature list --jq '.[].name'"

# ---- code references for every candidate ---------------------------------------------------------
names=$(jq -r '.candidates[].name' "$dir/classified.json")
if [ -n "$names" ]; then
  # shellcheck disable=SC2086 # names are Flagsmith feature names: no whitespace
  RETIRE_ALL_FLAGS=$(jq -r '.features[].name' "$dir/inventory.json") bash "$here/refs.sh" --root "$root" $names >"$dir/refs.json"
else
  echo '{"_indirect":[]}' >"$dir/refs.json"
fi

while IFS= read -r other; do # flags another checkout reads cannot be retired from this one
  [ -n "$other" ] && [ -n "$names" ] || continue
  # shellcheck disable=SC2086
  hits=$(bash "$here/refs.sh" --count --root "$other" $names)
  while read -r flag n locs; do
    [ "$n" -gt 0 ] || continue
    jq --arg f "$flag" --arg at "$(basename "$other"):${locs%% *}" '.[$f].external += [$at]' "$dir/refs.json" >"$dir/refs.tmp"
    mv "$dir/refs.tmp" "$dir/refs.json"
  done <<<"$hits"
done <<<"$repos"

# ---- freeze the plan -----------------------------------------------------------------------------
jq -n --slurpfile inv "$dir/inventory.json" --slurpfile cls "$dir/classified.json" --slurpfile refs "$dir/refs.json" \
  --arg version "$RETIRE_VERSION" --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg head "$(git rev-parse --short HEAD 2>/dev/null || echo none)" --arg cli "$cli" \
  --argjson min_age "$min_age" '
  $inv[0] as $i | $refs[0] as $r
  | ($i.features | map({key: .name, value: {envs, last_changed, permanent, experiment, required_by, variants, tags}}) | from_entries) as $snap
  | [ $cls[0].candidates[] | . as $c | $r[$c.name] as $x
      | $c + {
          refs: ($x.refs | map({file, line, kind} + (if .via then {via} else {} end))),
          consts: ($x.consts | map({name, file, line})),
          dynamic: $x.dynamic,
          external: ($x.external // []),
          snapshot: $snap[$c.name],
          warnings: ($c.warnings
            + (if ($c.flagsmith_code_refs // 0) > 0 and ($x.refs | length) == 0
               then ["Flagsmith Code References reports \($c.flagsmith_code_refs) reference(s) that are not in this repository"] else [] end))
        } ] as $all
  | {
      tool: "flagsmith-flag-retire", version: $version, created_at: $created, git_head: $head, cli_version: $cli,
      api_url: $i.api_url, server_version: $i.server_version,
      project: {id: $i.project.id, name: $i.project.name}, min_age_days: $min_age,
      environments: ($i.envs | map(.name)),
      governed: ($i.envs | map(select(.governed) | .name)),
      flags: ($all | map(select((.dynamic + .external) | length == 0))
              | map(del(.dynamic, .external, .flagsmith_code_refs, .lifecycle))),
      blocked: ($all | map(select((.dynamic + .external) | length > 0))
                | map(if (.dynamic | length) > 0
                      then {name, reason: "key is built at runtime", at: (.dynamic | map("\(.file):\(.line)"))}
                      else {name, reason: "also read in another repository", at: .external} end)),
      missing: ($r._missing // []), pending: ($i.pending // []),
      skipped: $cls[0].skipped,
      indirect: ($r._indirect | map("\(.file):\(.line)"))
    }' >"$dir/plan.json"
sha256 "$dir/plan.json" >"$dir/plan.sha256"
jq -r '.flags[] | (.refs[].file), (.consts[].file)' "$dir/plan.json" >>"$dir/planned"
plan_id=$(cut -c1-8 "$dir/plan.sha256")

# ---- report (this is all the agent needs to read) --------------------------------------------------
jq -r --arg id "$plan_id" --arg dir "$STATE_DIRNAME" '
  def locs: group_by(.file) | map("\(.[0].file):\(map(.line | tostring) | join(","))");
  "Flagsmith \(.project.name) (#\(.project.id)) @ \(.api_url) v\(.server_version) · envs: \(.environments | join(", ")) · stale after \(.min_age_days)d",
  (if (.flags | length) == 0 then "PLAN none: no flag is provably safe to retire."
   else "PLAN \($id) · \(.flags | length) flag(s) to retire · frozen in \($dir)/plan.json" end),
  (.flags[] | "  \(.name)  serve \(.serve)  idle \(.age_days)d  refs \(.refs | length)  "
     + (if (.refs | length) == 0 then "(no code left: archive only)" else (.refs | locs | join(" ")) end)
     + (if (.consts | length) > 0 then "  const \(.consts | map(.name) | join(","))" else "" end)
     + (.warnings | map("\n    WARN " + .) | join(""))),
  (.blocked[] | "BLOCKED \(.name): \(.reason) at \(.at | join(" ")); leave it for a human"),
  (.skipped[] | "SKIP \(.name): \(.reason)"),
  (.missing[] | "MISSING \(.name): read at \(.file):\(.line) but no active flag has that name, so code gets the SDK default"),
  (if (.governed | length) > 0 then
    "GOVERNED \(.governed | join(", ")) \(if (.governed | length) == 1 then "uses" else "use" end) change requests. Archiving is project-wide and Flagsmith does not route it through change requests, so apply needs --governed-ok, given only after the user explicitly agrees."
   else empty end),
  (.pending[] | "PENDING \(.env): \(.count) unpublished change request(s); confirm none touches a planned flag before approving"),
  (if (.indirect | length) > 0 then "NOTE accessor call(s) with a non-literal key, not tied to a planned flag: \(.indirect | join(" "))" else empty end),
  (if (.flags | length) > 0 then
    "NEXT Show this to the user and wait for an explicit yes to plan \($id) (or a subset: scan.sh --only a,b)."
   else empty end)' "$dir/plan.json"
dirty=$(git status --porcelain --untracked-files=no | wc -l | tr -d ' ')
[ "$dirty" = 0 ] || warn "$dirty tracked file(s) have uncommitted changes; commit or stash them before editing."
