# Collapsing Flagsmith checks, per SDK

Read only the section for the language you are editing. In every case: keep the branch that matches
the `serve` column of the plan, delete the other branch, then delete imports, variables and helper
parameters that became unused. Do not touch unrelated code.

Contents: [JavaScript and React](#javascript-and-react) · [Node.js](#nodejs) · [Python](#python) ·
[Go](#go) · [Java and Kotlin](#java-and-kotlin) · [Ruby](#ruby) · [.NET](#net) · [PHP](#php) ·
[Mobile](#mobile) · [Defaults and bootstraps](#defaults-and-bootstraps) · [Wrappers and registries](#wrappers-and-registries)

## JavaScript and React

Reads: `flagsmith.hasFeature('k')`, `flagsmith.getValue('k')`, `useFlags(['k'])` → `flags.k.enabled` / `flags.k.value`, `useFlagsmith()`.

```js
// before (serve: on)                       // after
if (flagsmith.hasFeature('new_checkout')) {  return renderOnePage();
  return renderOnePage();
}
return renderSteps();

// before (serve: on="Buy now")             // after
const label = flagsmith.getValue('checkout_button_text') ?? 'Add to basket';   const label = 'Buy now';

// React (serve: off)
const { legacy_search } = useFlags(['legacy_search']);   // delete the hook entry
return legacy_search.enabled ? <Old /> : <New />;        // → return <New />;
```

Ternaries collapse to one side; `&&` guards collapse to the right side (`on`) or disappear (`off`).
If `useFlags` is left with an empty list, remove the call.

## Node.js

Reads (flagsmith-nodejs v2+): `const flags = await flagsmith.getEnvironmentFlags()` or
`getIdentityFlags(id, traits)`, then `flags.isFeatureEnabled('k')`, `flags.getFeatureValue('k')`, `flags.getFlag('k')`.
If the `flags` object is no longer used after the edit, delete the `await …Flags()` call too: it
is a network round trip that only existed for this flag.

## Python

Reads: `flags = flagsmith.get_environment_flags()` / `get_identity_flags(identifier, traits)`, then
`flags.is_feature_enabled("k")`, `flags.get_feature_value("k")`, `flags.get_flag("k").enabled`.
Older code: `flagsmith.has_feature("k")`, `flagsmith.feature_enabled("k")`, `flagsmith.get_value("k")`.

```python
# before (serve: on)                         # after
if flags.is_feature_enabled("new_checkout"):  return "compact"
    return "compact"
return "classic"
```

## Go

Reads: `flags, _ := client.GetEnvironmentFlags(ctx)`, then `enabled, err := flags.IsFeatureEnabled("k")`,
`value, err := flags.GetFeatureValue("k")`. The error path usually falls back to the old behaviour:
remove it together with the check, and remove the `err` variable if it is now unused (Go will not compile otherwise).

## Java and Kotlin

Reads: `Flags flags = flagsmith.getEnvironmentFlags();` then `flags.isFeatureEnabled("k")`,
`flags.getFeatureValue("k")`. These throw `FlagsmithClientError`: when the try block only guarded the
flag read, drop the try/catch; otherwise leave it. Kotlin/Android: `flagsmith.hasFeatureFlag("k")`,
`getValueForFeature("k")` (callback or coroutine forms): replace the callback body with the kept branch.

## Ruby

Reads: `flags = flagsmith.get_environment_flags`, then `flags.is_feature_enabled('k')`,
`flags.feature_enabled?('k')`, `flags.get_feature_value('k')`.

## .NET

Reads: `var flags = await flagsmith.GetEnvironmentFlags();` then `await flags.IsFeatureEnabled("k")`,
`await flags.GetFeatureValue("k")`. If the method no longer awaits anything, keep it `async` only if
callers rely on the `Task` signature; otherwise leave the signature alone (minimal diff wins).

## PHP

Reads: `$flags = $flagsmith->getEnvironmentFlags();` then `$flags->isFeatureEnabled('k')`, `$flags->getFeatureValue('k')`.

## Mobile

iOS (Swift): `Flagsmith.shared.hasFeatureFlag(withID: "k")`, `getValueForFeature(withID: "k")`
(async or completion handler). Android: see Java and Kotlin. Replace the completion body with the
kept branch and remove the call.

## Defaults and bootstraps

Remove the flag from any `defaultFlagHandler` / `default_flag_handler`, `defaultFlags`, offline
handler, SSR `state`/`serverState` bootstrap or local fixture JSON. These are references too; the scan
reports them as `literal` or `test`.

## Wrappers and registries

- A wrapper such as `isOn('new_checkout')` counts as a call site: replace the call, keep the wrapper
  if other flags still use it.
- A constant registry (`FLAGS.DARK_MODE = 'dark_mode'`): delete the entry and update every use the
  scan listed under `via`.
- Enum-style registries in typed languages: delete the member; the compiler or tests will point at
  anything missed.
- A key built at runtime (`promo_${season}`) is reported as BLOCKED: leave it for a human.
