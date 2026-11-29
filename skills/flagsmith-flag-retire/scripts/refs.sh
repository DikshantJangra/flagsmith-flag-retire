#!/usr/bin/env bash
# refs.sh — READ-ONLY. Finds every code reference to the given Flagsmith flag names with ripgrep.
#
#   refs.sh [--root DIR] FLAG...     → JSON {flag: {refs:[...], consts:[...], dynamic:[...]}, _indirect:[...]}
#   refs.sh --count [--root DIR] FLAG... → one line per flag: "<flag> <n> <file:line ...>" (n excludes docs)
#
# kinds: enabled | value | literal | const (a constant holding the key) | test | ci | doc
# A const's uses are reported as refs with "via": "<CONST>".
# dynamic: accessor calls that build the key at runtime (template/concat/format) whose literal
#          fragments are part of this flag's name — those call sites cannot be proven safe.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"
need rg "Install ripgrep: https://github.com/BurntSushi/ripgrep#installation"
need jq "Install jq: https://jqlang.org/download/"

mode=json root=""
while [ $# -gt 0 ]; do
  case "$1" in
    --count) mode=count; shift ;;
    --root) root=$2; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    --) shift; break ;;
    -*) die "Unknown option $1" "See: refs.sh --help" ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || die "No flag names given." "Usage: refs.sh [--count] FLAG..."
[ -n "$root" ] || root=$(repo_root)
cd "$root"

# Lock files, build output and our own state never count as references.
RG=(rg -n --no-heading --hidden --color never -g '!.git/' -g "!$STATE_DIRNAME/" -g '!node_modules/'
  -g '!vendor/' -g '!dist/' -g '!build/' -g '!coverage/' -g '!*.min.js' -g '!*.lock' -g '!*.lockb'
  -g '!package-lock.json' -g '!pnpm-lock.yaml' -g '!flagsmith.json' -g '!*.map')
rgq() { "${RG[@]}" "$@" 2>/dev/null || [ $? -eq 1 ]; } # exit 1 just means "no matches"

# SDK accessors across JS/TS/React, Node, Python, Go, Java/Kotlin, Ruby, .NET, PHP, Swift, Rust.
ACC='hasFeature|isFeatureEnabled|is_feature_enabled|IsFeatureEnabled|isEnabled|is_enabled|IsEnabled|getValue|getFeatureValue|get_feature_value|GetFeatureValue|GetValue|get_value|getFlag|get_flag|GetFlag|getExperimentFlag|get_experiment_flag|feature_enabled\?|get_feature_value|GetFeatureEnabled|getFeatureFlag|hasFeatureFlag'

esc() { sed -e 's/[][\.*^$()+?{}|\/-]/\\&/g' <<<"$1"; }
to_json_lines() { # file:line:text → {file,line,text}
  jq -R -c 'capture("^(?<file>[^:]+):(?<line>[0-9]+):(?<text>.*)$")
            | .file |= ltrimstr("./") | .line |= tonumber | .text |= (gsub("^\\s+|\\s+$"; "") | .[0:140])'
}
KIND='def kind($n):
  if (.file | test("(^|/)\\.github/|\\.gitlab-ci|Jenkinsfile|(^|/)\\.circleci/|bitbucket-pipelines")) then "ci"
  elif (.file | test("\\.(md|mdx|rst|txt|adoc)$")) then "doc"
  elif (.file | test("(^|/)(tests?|__tests__|spec|specs)/|[._-](test|spec)\\.|_test\\.go$|(^|/)test_[^/]*$")) then "test"
  elif (.text | test("(?<c>\\b[A-Za-z_][A-Za-z0-9_]*)\\s*[:=]\\s*[\"'"'"'`]" + $n + "[\"'"'"'`]")) and
       ((.text | capture("(?<c>\\b[A-Za-z_][A-Za-z0-9_]*)\\s*[:=]\\s*[\"'"'"'`]" + $n + "[\"'"'"'`]").c) as $c
        | ($c | test("^[A-Z][A-Z0-9_]*$")) or (($c | ascii_downcase | gsub("_"; "")) == ($n | gsub("\\\\"; "") | ascii_downcase | gsub("[_.-]"; ""))))
    then "const"
  elif (.text | test("\\.enabled\\b|hasFeature|[Ee]nabled\\s*\\(|is_enabled|IsEnabled|enabled\\?")) then "enabled"
  elif (.text | test("[Vv]alue\\s*\\(|\\.value\\b|get_?[Ff]lag|GetFlag")) then "value"
  else "literal" end;'

# Dynamic and indirect accessor calls, computed once for the whole repo.
calls=$(rgq -e "\\b($ACC)\\s*\\(\\s*[^\"' )]" . | to_json_lines | jq -s -c --arg acc "$ACC" '
  map(. + {arg: ((.text | capture("\\b(" + $acc + ")\\s*\\(\\s*(?<a>[^)]*)").a) // "")})
  | map(. + {dynamic: (.arg | test("\\$\\{|\\{[^}]*\\}|\\+|%|\\.format\\(|^f[\"'"'"']|\\bsprintf|\\bconcat"))})
  | map(. + {fragments: (if .dynamic then
        [.arg | gsub("\\$\\{[^}]*\\}|\\{[^}]*\\}"; " ") | match("[\"'"'"'`]([^\"'"'"'`]*)[\"'"'"'`]"; "g") | .captures[0].string
         | split(" ")[] | select(length >= 3)]
      else [] end)})')
[ -n "$calls" ] || calls='[]'

result='{}'
for flag in "$@"; do
  n=$(esc "$flag")
  hits=$(rgq -e "[\"'\`]${n}[\"'\`]" -e "\\.${n}\\b" -e "\\b${n}:" -e "(^|\\s)${n}(\\s|$)" . | to_json_lines | jq -s -c "$KIND"'
    map(. + {kind: kind($n)})' --arg n "$n")
  [ -n "$hits" ] || hits='[]'
  # Second level: where each constant holding the key is used.
  consts=$(jq -c --arg n "$n" '[.[] | select(.kind=="const")
    | {name: (.text | capture("(?<c>\\b[A-Za-z_][A-Za-z0-9_]*)\\s*[:=]\\s*[\"'"'"'`]" + $n + "[\"'"'"'`]").c), file, line}]' <<<"$hits")
  via='[]'
  for c in $(jq -r '.[].name' <<<"$consts" | sort -u); do
    u=$(rgq -w -m 50 -e "$c" . | to_json_lines | jq -s -c --arg c "$c" --argjson defs "$consts" "$KIND"'
      map(select(. as $h | $defs | any(.file == $h.file and .line == $h.line) | not))
      | map(. + {kind: kind("\u0000"), via: $c})' --arg n "$n")
    via=$(jq -c -s 'add' <<<"$via ${u:-[]}")
  done
  dyn=$(jq -c --arg f "$flag" '[.[] | select(.dynamic and (.fragments | any(. as $p | $f | contains($p))))
    | {file, line, text}]' <<<"$calls")
  result=$(jq -c --arg f "$flag" --argjson h "$hits" --argjson v "$via" --argjson c "$consts" --argjson d "$dyn" \
    '. + {($f): {refs: (($h + $v) | unique_by([.file, .line]) | map(del(.arg))), consts: $c, dynamic: $d}}' <<<"$result")
done

# Accessor calls with a non-literal, non-dynamic argument (wrappers, constants): informational.
# Constants holding any other flag's key (RETIRE_ALL_FLAGS, newline-separated) are not worth a note.
known=$(jq -c '[.[] | .consts[]?.name] | unique' <<<"$result")
if [ -n "${RETIRE_ALL_FLAGS:-}" ]; then
  alt=$(printf '%s\n' "$RETIRE_ALL_FLAGS" | sed '/^$/d' | while read -r f; do esc "$f"; done | paste -sd'|' -)
  more=$(rgq -o -r '$1' -e "\\b([A-Za-z_][A-Za-z0-9_]*)\\s*[:=]\\s*[\"'\`](${alt})[\"'\`]" . | sed 's/^[^:]*:[0-9]*://' | jq -R -s -c 'split("\n") | map(select(length > 0))')
  known=$(jq -c -n --argjson a "$known" --argjson b "${more:-[]}" '$a + $b | unique')
fi
indirect=$(jq -c --argjson known "$known" '[.[] | select((.dynamic | not)
  and (.text | test("^\\s*(def|function|func|fun|async def|public|private|protected|static)\\b") | not)
  and ((.arg | split(".") | last | gsub("[\\s,].*$"; "")) as $a | $known | index($a) | not)) | {file, line, text}]' <<<"$calls")
result=$(jq -c --argjson i "$indirect" '. + {_indirect: $i}' <<<"$result")

# Literal keys passed to a Flagsmith SDK accessor that Flagsmith has no active flag for.
if [ -n "${RETIRE_ALL_FLAGS:-}" ]; then
  sdk='hasFeature|isFeatureEnabled|is_feature_enabled|IsFeatureEnabled|getFeatureValue|get_feature_value|GetFeatureValue|getExperimentFlag|get_experiment_flag'
  missing=$(rgq -e "\\b($sdk)\\(\\s*[\"'\`][A-Za-z0-9_.-]+[\"'\`]" -g '!*.md' . | to_json_lines \
    | jq -s -c --arg all "$RETIRE_ALL_FLAGS" --arg sdk "$sdk" '($all | split("\n")) as $known
      | [ .[] | . as $h | .text | match("\\b(?:" + $sdk + ")\\(\\s*[\"\u0027`]([A-Za-z0-9_.-]+)"; "g")
          | .captures[0].string as $k | select($known | index($k) | not) | {name: $k, file: $h.file, line: $h.line} ]')
  result=$(jq -c --argjson m "${missing:-[]}" '. + {_missing: $m}' <<<"$result")
fi

if [ "$mode" = count ]; then
  jq -r 'to_entries[] | select(.key | startswith("_") | not)
    | (.value.refs | map(select(.kind != "doc"))) as $r
    | "\(.key) \(($r | length) + (.value.dynamic | length)) \(($r + .value.dynamic) | map("\(.file):\(.line)") | join(" "))"' <<<"$result"
else
  printf '%s\n' "$result"
fi
