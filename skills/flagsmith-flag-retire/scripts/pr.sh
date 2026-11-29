#!/usr/bin/env bash
# pr.sh — commits the verified change on a branch, pushes it and opens a pull request with gh.
# Refuses unless verify.sh passed for the current plan and the tree has not changed since.
#
#   pr.sh [--base <branch>] [--draft]
#
# Without gh or a GitHub remote it still commits (and pushes when an "origin" exists), writes the
# PR body to .flagsmith-retire/pr-body.md and says so. Records the result in .flagsmith-retire/pr.json.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$here/lib.sh"

base="" draft=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base=$2; shift 2 ;;
    --draft) draft="--draft"; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) die "Unknown argument '$1'." "See: pr.sh --help" ;;
  esac
done

root=$(repo_root)
dir=$(state_dir)
cd "$root"
plan_id=$(cut -c1-8 "$dir/plan.sha256" 2>/dev/null) || die "No plan found." "Run scan.sh first."
[ -s "$dir/verify.json" ] && jq -e --arg id "$plan_id" '.plan == $id and .ok' "$dir/verify.json" >/dev/null \
  || die "verify.sh has not passed for plan $plan_id." "Run verify.sh and fix what it reports."
[ "$(jq -r .head "$dir/verify.json")" = "$(git rev-parse HEAD)" ] \
  || die "HEAD moved since verify.sh ran." "Re-run verify.sh."

held=$(comm -12 <(tail -n +2 "$dir/baseline" 2>/dev/null | sed '/^$/d' | sort) <(git diff --name-only HEAD | sort))
[ -z "$held" ] || die "Uncommitted work from before the scan would be committed: $(printf '%s' "$held" | tr '\n' ' ')" \
  "Ask the user to commit or stash it, then re-run verify.sh and pr.sh."

[ -n "$base" ] || base=$(default_branch)
[ -n "$base" ] || die "Cannot tell which branch the PR should target." "Re-run with --base <branch>."
branch=$(git rev-parse --abbrev-ref HEAD)
if [ "$branch" = "$base" ]; then
  branch="chore/flagsmith-retire-$plan_id"
  git switch -q -c "$branch"
fi

git config user.email >/dev/null 2>&1 || die "git has no author identity, so it cannot commit." \
  "Ask the user to set one: git config user.name '<name>' && git config user.email '<email>'."
names=$(jq -r '[.flags[] | select((.refs | length) > 0) | .name] | join(", ")' "$dir/plan.json")
[ -n "$names" ] || die "Every planned flag is archive-only; there is no code change to review." "Go straight to apply.sh."
untracked=$(git ls-files --others --exclude-standard | grep -v "^$STATE_DIRNAME/" || true)
[ -z "$untracked" ] || warn "Untracked files are not committed: $(printf '%s' "$untracked" | tr '\n' ' ')"
git add -u
git diff --cached --quiet && die "Nothing staged to commit." "Edit the call sites first, then run verify.sh."
git commit -q -m "chore(flags): retire $names" -m "Flagsmith serves the same state in every environment with no overrides; this keeps that behaviour and removes the checks. flagsmith-flag-retire plan $plan_id."
commit=$(git rev-parse --short HEAD)

body="$dir/pr-body.md"
jq -r -n --slurpfile p "$dir/plan.json" --slurpfile v "$dir/verify.json" --rawfile t "$here/../assets/pr-template.md" \
  --arg id "$plan_id" --arg commit "$commit" --arg version "$RETIRE_VERSION" '
  $p[0] as $plan
  | def kept: if (.refs | length) == 0 then "nothing (no code left; archive only)"
              elif .value != null and .enabled then "value `\(.value | tojson)` inlined"
              elif .enabled then "the enabled branch" else "the disabled (else) branch" end;
  def rows: $plan.flags | map("| `\(.name)` | \(.serve) | \(kept) | \(.refs | length) |") | join("\n");
  def skipped: ($plan.skipped + $plan.blocked | map("`\(.name)` (\(.reason))"))
               | if length > 0 then "- Left alone: " + join(", ") + "." else "" end;
  def unarchive: $plan.flags | map("`flagsmith feature update \(.name) --unarchive -p \($plan.project.id)`") | join(", ");
  def r($k; $val): gsub("\\{\\{" + $k + "\\}\\}"; $val);
  $t | r("COUNT"; $plan.flags | length | tostring) | r("ENVS"; $plan.environments | join(", "))
     | r("MIN_AGE"; $plan.min_age_days | tostring) | r("ROWS"; rows)
     | r("PLAN_ID"; $id) | r("PROJECT"; $plan.project.name) | r("API_URL"; $plan.api_url)
     | r("CREATED"; $plan.created_at) | r("TEST_CMD"; $v[0].test_cmd) | r("SKIPPED"; skipped)
     | r("COMMIT"; $commit) | r("UNARCHIVE"; unarchive) | r("VERSION"; $version)' >"$body"

title="chore(flags): retire $names"
url=""
pushed=false
if git remote get-url origin >/dev/null 2>&1; then
  git push -q -u origin "$branch" 2>"$dir/push.log" && pushed=true || warn "git push failed: $(redact <"$dir/push.log" | head -n 2)"
fi
if [ "$pushed" = true ] && command -v gh >/dev/null 2>&1 && git remote get-url origin | grep -q 'github'; then
  # shellcheck disable=SC2086
  url=$(gh pr create --base "$base" --head "$branch" --title "$title" --body-file "$body" $draft 2>"$dir/gh.log" | tail -n 1) \
    || { warn "gh pr create failed: $(redact <"$dir/gh.log" | head -n 2)"; url=""; }
fi

jq -n --arg url "$url" --arg branch "$branch" --arg base "$base" --arg commit "$commit" --arg id "$plan_id" \
  --argjson pushed "$pushed" '{plan: $id, url: (if $url == "" then null else $url end), branch: $branch, base: $base, commit: $commit, pushed: $pushed}' >"$dir/pr.json"
echo "COMMIT $commit on $branch ($(git diff --shortstat HEAD~1 HEAD | sed 's/^ *//'))"
if [ -n "$url" ]; then echo "PR $url"
else echo "PR not opened automatically ($( [ "$pushed" = true ] && echo "pushed to origin/$branch" || echo "not pushed")); body is in $STATE_DIRNAME/pr-body.md"; fi
echo "NEXT Wait for review, merge and deploy. Then: apply.sh --approve $plan_id (add --merged if the user confirms the merge and gh cannot see it)."
