# classify.jq — pure rule engine: inventory JSON in, {candidates, skipped} out. No I/O, no network.
# Args: --argjson now <epoch seconds> --argjson min_age <days> --argjson only <[names] or []>
#
# A flag is a retirement candidate only when Flagsmith itself proves the forward value:
#   every environment serves the same enabled/value pair, nothing overrides it, it is not
#   permanent, operational by name or tag, under experiment, a prerequisite of another flag or multivariate, and it has not
#   changed for at least min_age days.
# Anything else is skipped with a human-readable reason; the rules are checked in order.

def ts: sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601;
def days_since($t): if $t == null then null else ((($now - ($t | ts)) / 86400) | floor) end;
def show: if .enabled then "on" else "off" end
          + (if .value == null then "" else "=" + (.value | tojson) end);

. as $inv
| ($inv.envs | map(.name)) as $envnames
| [ $inv.features[]
    | select(($only | length) == 0 or (.name as $n | $only | index($n)))
    | . as $f
    | ($envnames | map({env: ., s: $f.envs[.]})) as $per
    | days_since($f.last_changed) as $age
    | {name, id, lifecycle, flagsmith_code_refs, age_days: $age} as $base
    | if $f.permanent then
        $base + {skip: "permanent tag"}
      elif (($f.tags // []) | any(test("kill.?switch|permanent|entitlement|^ops$"; "i")))
           or ($f.name | test("(^|[_-])kill([_-]|$)|killswitch|^ops_"; "i")) then
        $base + {skip: "operational by name or tag: retire by hand"}
      elif (($f.required_by // []) | length) > 0 then
        $base + {skip: "prerequisite of \($f.required_by | join(","))"}
      elif $f.experiment then
        $base + {skip: "experiment not completed"}
      elif $f.variants > 0 then
        $base + {skip: "multivariate, \($f.variants) variants: no single forward value"}
      elif ($per | any(.s == null)) then
        $base + {skip: "missing in \($per | map(select(.s == null) | .env) | join(","))"}
      elif ($per | any(.s.segment_overrides > 0)) then
        $base + {skip: "segment override in \($per | map(select(.s.segment_overrides > 0) | .env) | join(","))"}
      elif ($per | any(.s.identity_overrides > 0)) then
        $base + {skip: "identity override in \($per | map(select(.s.identity_overrides > 0) | .env) | join(","))"}
      elif ($per | map([.s.enabled, .s.value]) | unique | length) > 1 then
        $base + {skip: "differs across environments: \($per | map("\(.env)=\(.s | show)") | join(" "))"}
      elif $age != null and $age < $min_age then
        $base + {skip: "changed \($age)d ago, stale after \($min_age)d"}
      else
        $per[0].s as $s
        | $base + {
            enabled: $s.enabled,
            value: $s.value,
            serve: ($s | show),
            warnings: (if ($s.enabled | not) and $s.value != null
                       then ["off but has a value: inline the value only where code reads it without an enabled check"]
                       else [] end)
          }
      end
  ]
| {
    candidates: map(select(has("skip") | not)),
    skipped: map(select(has("skip")) | {name, reason: .skip}),
    unknown: ($only - ($inv.features | map(.name)))
  }
