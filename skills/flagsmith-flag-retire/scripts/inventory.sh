#!/usr/bin/env bash
# inventory.sh — READ-ONLY. Prints one JSON document describing every non-archived feature
# in the bound project and what each environment serves for it. Used by scan.sh and apply.sh.
#
# Output (stdout):
# { project:{id,name,stale_days}, api_url, server_version,
#   envs:[{id,name,key,governed,versioning_v2}], pending:[{env,count}],
#   features:[{id,name,type,variants,tags:[label],permanent,experiment,required_by,created,last_changed,
#              lifecycle,flagsmith_code_refs,
#              envs:{<env name>:{enabled,value,segment_overrides,identity_overrides}}}] }
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

need flagsmith "Install the Flagsmith CLI v2: brew install Flagsmith/tap/flagsmith, or see https://github.com/Flagsmith/flagsmith-cli for other installers."
need jq "Install jq: https://jqlang.org/download/"
[ -n "${PROJECT:-}" ] && [ -n "${API_URL:-}" ] || load_context

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fs project get "$PROJECT" --jq '{id,name,stale_days:(.stale_flags_limit_days // 30)}' >"$tmp/project.json"

# Admin API pages: features (with tags/variants/archive state) and tags (to know which are permanent).
fs_paged "api/v1/projects/$PROJECT/features/?page_size=100" \
  '[.results[] | select(.is_archived|not) | {id,name,type,variants:(.multivariate_options|length),tags,created:.created_date}]' \
  >"$tmp/features.json"
fs_paged "api/v1/projects/$PROJECT/tags/?page_size=100" \
  '[.results[] | {id,label,permanent:(.is_permanent==true)}]' >"$tmp/tags.json"

fs environment list --jq '[.[] | {id,name,key:.api_key,governed:(.minimum_change_request_approvals!=null),versioning_v2:(.use_v2_feature_versioning==true)}]' \
  >"$tmp/envs.json"
[ "$(jq length "$tmp/envs.json")" -gt 0 ] || die "Project $PROJECT has no environments." "Create one with 'flagsmith environment create <name>'."

# Per environment: what the SDK default serves (CLI projection) + when each state last changed.
echo '{}' >"$tmp/states.json"
echo '[]' >"$tmp/updated.json"
echo '[]' >"$tmp/experiments.json"
echo '[]' >"$tmp/requires.json"
echo '[]' >"$tmp/pending.json"
n=$(jq length "$tmp/envs.json")
i=0
while [ "$i" -lt "$n" ]; do
  name=$(jq -r ".[$i].name" "$tmp/envs.json")
  key=$(jq -r ".[$i].key" "$tmp/envs.json")
  fs flag list -e "$key" --jq '[.[] | {feature,enabled,value,segment_overrides,identity_overrides,code_references,lifecycle_stage}]' >"$tmp/flags.json"
  jq --arg env "$name" --slurpfile f "$tmp/flags.json" '. + {($env): $f[0]}' "$tmp/states.json" >"$tmp/s.json" && mv "$tmp/s.json" "$tmp/states.json"
  fs_paged "api/v1/environments/$key/featurestates/?page_size=500" \
    '[.results[] | {fid:.feature, u:(.updated_at // .created_at)}]' >"$tmp/u.json"
  jq -s 'add' "$tmp/updated.json" "$tmp/u.json" >"$tmp/u2.json" && mv "$tmp/u2.json" "$tmp/updated.json"
  # Feature ids with an experiment that has not completed. 403/404: no Experimentation here.
  if fs_try "$tmp/x.err" api "api/v1/environments/$key/experiments/?page_size=999" \
       --jq '[.results[] | select(.status != "completed") | .feature | .id? // .]' >"$tmp/x.json"; then
    jq -s 'add' "$tmp/experiments.json" "$tmp/x.json" >"$tmp/x2.json" && mv "$tmp/x2.json" "$tmp/experiments.json"
  elif ! grep -qE ' 40[34] ' "$tmp/x.err"; then
    redact <"$tmp/x.err" | head -n 3 >&2
    die "Cannot read experiments in $name, so no flag can be proven idle." "Check the CLI credential's permissions and re-run." 2
  fi
  # Prerequisite flags. A dependency is a segment override on the dependent, so only those are asked.
  # Flagsmith lets you archive a prerequisite, so this skill has to refuse it. 404: no dependencies here.
  for dep in $(jq -r --slurpfile f "$tmp/flags.json" '($f[0] | map(select((.segment_overrides // 0) > 0) | .feature)) as $n
        | .[] | select(.name as $x | $n | index($x)) | .id' "$tmp/features.json"); do
    if fs_try "$tmp/d.err" api "api/v1/environments/$key/features/$dep/dependencies/" \
         --jq '[.results[] | {pre: .prerequisite.id, by: .feature.name}]' >"$tmp/d.json"; then
      jq -s 'add' "$tmp/requires.json" "$tmp/d.json" >"$tmp/d2.json" && mv "$tmp/d2.json" "$tmp/requires.json"
    elif ! grep -qE ' 404 ' "$tmp/d.err"; then
      redact <"$tmp/d.err" | head -n 3 >&2
      die "Cannot read flag dependencies in $name, so no flag can be proven free of dependents." "Check the CLI credential's permissions and re-run." 2
    fi
  done
  # Advisory: unpublished change requests. Not every server has this endpoint, so failure is silent.
  if [ "$(jq -r ".[$i].governed" "$tmp/envs.json")" = true ] \
     && fs_try "$tmp/c.err" api "api/v1/environments/$key/list-change-requests/?committed=false" >"$tmp/c.json" \
     && count=$(jq -e '[.results[] | select(.committed_at == null and .deleted_at == null)] | length' "$tmp/c.json" 2>/dev/null) \
     && [ "$count" -gt 0 ]; then
    jq --arg env "$name" --argjson c "$count" '. + [{env: $env, count: $c}]' "$tmp/pending.json" >"$tmp/p2.json" && mv "$tmp/p2.json" "$tmp/pending.json"
  fi
  i=$((i + 1))
done

server_version=$(flagsmith api version/ --jq '.image_tag // .package_versions["."] // "unknown"' 2>/dev/null || echo unknown)

jq -n \
  --slurpfile project "$tmp/project.json" \
  --slurpfile features "$tmp/features.json" \
  --slurpfile tags "$tmp/tags.json" \
  --slurpfile envs "$tmp/envs.json" \
  --slurpfile states "$tmp/states.json" \
  --slurpfile updated "$tmp/updated.json" \
  --slurpfile experiments "$tmp/experiments.json" \
  --slurpfile requires "$tmp/requires.json" \
  --slurpfile pending "$tmp/pending.json" \
  --arg api_url "$API_URL" --arg sv "$server_version" '
  ($tags[0] | map({key:(.id|tostring), value:.}) | from_entries) as $tagmap
  | ($updated[0] | group_by(.fid) | map({key:(.[0].fid|tostring), value:(map(.u)|max)}) | from_entries) as $last
  | $states[0] as $st
  | {
      project: $project[0], api_url: $api_url, server_version: $sv,
      envs: $envs[0], pending: $pending[0],
      features: [ $features[0][] as $f
        | ($f.tags | map($tagmap[tostring] // {label:("tag:"+tostring), permanent:false})) as $ftags
        | {
            id: $f.id, name: $f.name, type: $f.type, variants: $f.variants,
            tags: ($ftags | map(.label)),
            permanent: ($ftags | any(.permanent)),
            experiment: ($experiments[0] | index($f.id) != null),
            required_by: ([$requires[0][] | select(.pre == $f.id) | .by] | unique),
            created: $f.created,
            last_changed: ($last[$f.id|tostring] // $f.created),
            lifecycle: ([$st[] | .[] | select(.feature==$f.name) | .lifecycle_stage] | first // null),
            flagsmith_code_refs: ([$st[] | .[] | select(.feature==$f.name) | .code_references // 0] | max // 0),
            envs: ($st | with_entries(.value |= (map(select(.feature==$f.name)) | first
                     | if . == null then null else
                         {enabled, value:(if .value=="" then null else .value end),
                          segment_overrides:(.segment_overrides // 0), identity_overrides:(.identity_overrides // 0)} end)))
          } ]
    }'
