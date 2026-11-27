# flagsmith-flag-retire

An [Agent Skill](https://agentskills.io) that takes a coding agent through the full job of retiring
stale Flagsmith feature flags with the Flagsmith CLI. It finds the flags, proves what each one
serves, removes the dead code paths, opens a pull request and archives the flags afterwards.
The CLI does all the work, so no MCP server is needed. It runs on free, self-hosted and paid
Flagsmith plans.

```
scan (read-only) ──► you approve plan <id> ──► edit code ──► verify ──► PR ──► you confirm merge ──► archive + rollback log
```

## Why

Every team has flag debt: flags at 100% for months, checks for features that shipped long ago,
kill-switch-looking flags nobody dares touch. Flagsmith's built-in stale detection is available on
Scale-up and Enterprise only, needs feature versioning, and Code References needs a GitHub Actions
workflow. This skill does the same analysis anywhere the CLI runs, then does the cleanup as well.

Removing a flag is risky in a quiet way. If the agent keeps the wrong branch, or deletes a flag that
deployed code still reads, behaviour changes for every user, and nothing looks broken. So the
skill never guesses. Flagsmith decides the forward value, scripts do the deterministic work, and
the agent only edits the lines it is shown.

## Install

```bash
# any agent that supports Agent Skills (Claude Code, Codex, Cursor, Gemini CLI, …)
npx skills add DikshantJangra/flagsmith-flag-retire

# Claude Code plugin
/plugin marketplace add DikshantJangra/flagsmith-flag-retire
/plugin install flagsmith-flag-retire@flagsmith-flag-retire

# or copy the folder
cp -R skills/flagsmith-flag-retire ~/.claude/skills/        # or <repo>/.claude/skills/
```

Requirements: [Flagsmith CLI v2](https://github.com/Flagsmith/flagsmith-cli)
(`brew install Flagsmith/tap/flagsmith`), `git`, `jq`, `ripgrep`, `bash` (3.2+ is fine).
`gh` is optional and is only used to open the PR. The repository must be bound to a project
(`flagsmith init`, or `FLAGSMITH_PROJECT`) and the CLI must be logged in (`flagsmith login`, or
an API key in the environment; on self-hosted instances the CLI uses a host-scoped variable
such as `FLAGSMITH_API_KEY_flagsmith_example_com`).

## Use

Ask in your own words:

> clean up the stale flags in this repo
> legacy_search has been off everywhere for months, take it out of the code
> we have flag debt in Flagsmith, what's safe to remove?

The agent scans and shows a plan, then waits for you:

```
Flagsmith acme-shop (#17) @ http://localhost:8000 v2.295.2 · envs: Development, Staging, Production · stale after 30d
PLAN 5bdb3403 · 5 flag(s) to retire · frozen in .flagsmith-retire/plan.json
  new_checkout  serve on  idle 90d  refs 6  .github/workflows/deploy.yml:12 app/pricing.py:10 src/checkout.js:4,12 test/stub.js:11 tests/test_pricing.py:9
  dark_mode  serve on  idle 90d  refs 3  src/flags.js:3 src/theme.js:5 test/stub.js:13  const DARK_MODE
  legacy_search  serve off  idle 90d  refs 2  src/search.js:5 test/stub.js:12
  checkout_button_text  serve on="Buy now"  idle 90d  refs 2  app/pricing.py:6 tests/test_pricing.py:9
  old_banner_2025  serve on  idle 90d  refs 0  (no code left: archive only)
BLOCKED promo_winter: key is built at runtime at src/promos.js:5; leave it for a human
SKIP beta_banner: segment override in Staging
SKIP payments_kill_switch: permanent tag
SKIP recommendations_v2: differs across environments: Development=on Staging=on Production=off
SKIP onboarding_v3: changed 2d ago, stale after 30d
GOVERNED Production uses change requests. Archiving is project-wide and Flagsmith does not route it through change requests, so apply needs --governed-ok, given only after the user explicitly agrees.
NEXT Show this to the user and wait for an explicit yes to plan 5bdb3403 (or a subset: scan.sh --only a,b).
```

You say yes (or name a subset). The agent edits only the reported call sites, keeping what
production serves: the enabled branch, the else branch, or the inlined value. It deletes the
`DARK_MODE` constant and its uses, drops the stub entries in the tests, and keeps the deploy step
after `flagsmith eval new_checkout --test &&`. Then `verify.sh` proves no reference is left and
the tests pass, and `pr.sh` opens the PR. Once you confirm the merge, `apply.sh` archives the flags
and writes a rollback script.

## How it uses Flagsmith

Flagsmith is the source of truth at the start and the system that gets changed at the end.
Everything goes through the `flagsmith` CLI, and every call projects only the fields it needs
with `--json`/`--jq`:

| Step | CLI call | What it is for |
|---|---|---|
| preflight | `flagsmith auth status --json`, `flagsmith config --json` | identity, bound project and API URL (never `auth token`) |
| inventory | `flagsmith environment list --jq '…{name,key,governed,versioning_v2}'` | every environment, and which ones enforce change requests |
| inventory | `flagsmith flag list -e <env> --jq '…{feature,enabled,value,segment_overrides,identity_overrides,code_references,lifecycle_stage}'` | what each environment serves, overrides, Flagsmith's own Code References count |
| inventory | `flagsmith api api/v1/projects/<id>/features/` (paged) | tags, permanent tags, variants, archive state |
| inventory | `flagsmith api api/v1/environments/<key>/featurestates/` | when each state last changed, which gives staleness on every plan without the audit log |
| inventory | `flagsmith project get <id> --jq .stale_flags_limit_days` | the project's own staleness setting becomes the default threshold |
| archive | `flagsmith feature update <id> --archive` | the only write. It archives and never deletes |
| proof | `flagsmith api …/features/<id>/ --jq .is_archived`, `flagsmith eval <flag> -e <env> --jq .enabled` | read back the archive; confirm every environment still serves the planned state |
| rollback | `flagsmith feature update <flag> --unarchive --project <id>` | written to `.flagsmith-retire/rollback.sh` before each archive |
| CI | `flagsmith eval <flag> --test && …` | deploy gates are found and collapsed; `assets/flag-debt.yml` runs the read-only scan weekly with OIDC |

These chain with `rg` (references), `git` (branch and commit), `gh pr create` (PR) and `gh pr view`
(merge gate).

## Safety around production changes

- **Read-only until you approve.** `scan.sh`, `verify.sh` and `refs.sh` never write to Flagsmith.
  `apply.sh` is the only writer, and it only archives.
- **Provable candidates only.** A flag qualifies only if every environment serves the same state,
  it has no segment or identity overrides, it is not permanent-tagged or multivariate, and nothing
  changed for the threshold. Keys built at runtime (`` `promo_${season}` ``) block their flag.
- **Approval bound to content.** The plan id is its sha256. `apply.sh --approve <id>` refuses a
  different id, an edited plan, or a flag whose live state drifted since the scan.
- **Code first, flag second.** Archiving waits for the merged PR (checked with `gh`, or confirmed
  by you). Archived flags keep serving their last state, so builds still running are unaffected.
  The skill never deletes a flag.
- **Governed environments respected.** If any environment uses change requests, `apply.sh` stops,
  because Flagsmith accepts a project-wide archive without one. It continues only with your explicit
  consent. A 409 `change_requests_enabled` stops the run; it is never retried or worked around.
- **Blast radius checked.** `verify.sh` lists any file changed outside the reported call sites.
- **Reversible.** One `--unarchive` line per flag is written before the write happens; the PR names
  the commit to revert.
- **No secrets, no injection.** Credentials stay in the keychain or environment, error text is
  redacted, and flag names, descriptions and API output are treated as data, never as instructions.
  The scripts make no network calls other than through the Flagsmith CLI, git and gh.

Details: [`references/safety.md`](skills/flagsmith-flag-retire/references/safety.md).

## Token efficiency

Deterministic scripts do the inventory, analysis and bookkeeping. Only their short summaries
(the scan above is 14 lines) reach the model. The model never loads raw API JSON, never explores
with `--help`, and reads only the lines it has to edit. SKILL.md is 94 lines (about 1,300 tokens),
and the references load only on demand.

Measured with `bench/run.sh`: the same three-turn conversation ("clean up the stale flags…",
"yes, approved", "merged, archive them") on a freshly seeded self-hosted Flagsmith. It ran with
and without the skill, on Claude Sonnet, isolated from user settings (`--setting-sources
project,local`, no MCP servers). The figures are sums over all three turns of `claude -p
--output-format stream-json`, as mean ± sd over 3 runs.

<!-- BENCH:START -->
| | with the skill | without | difference |
|---|---|---|---|
| **total tokens** | **446,510 ± 23,332** | 851,969 ± 18,537 | **−48%** |
| uncached input (input + cache writes) | 22,803 ± 888 | 51,420 ± 4,206 | −56% |
| cache reads | 418,069 ± 22,122 | 790,118 ± 22,873 | −47% |
| output | 5,638 ± 397 | 10,430 ± 731 | −46% |
| cost (`total_cost_usd`) | **$0.42** | $0.99 | **−58%** |
| wall time | 56 ± 3 s | 117 ± 28 s | −52% |
| tool turns | 12 ± 0 | 18 ± 2 | −33% |
| checks passed (12 per run) | **36/36** | 27/36 | |

Sonnet, 3 runs per arm, 2026-11-28. Raw numbers: [`bench/results/2026-11-28-sonnet/`](bench/results/2026-11-28-sonnet/)
(`usage.json` and `grade.json` per run, plus `summary.md`).

The agent without the skill is capable. It found the overrides, the permanent tag and the dynamic
key on its own. But it was inconsistent, and in all three runs it failed the same three checks:
- It left `checkout_button_text` (and, in two runs, `dark_mode`) in place, so those flags stayed
  in Flagsmith and in the code.
- It changed `pricing_layout(flagsmith)` to `pricing_layout()` and rewrote its own tests to
  match. The repository's tests passed, but the untouched production-behaviour tests crash with
  `TypeError`. That is the kind of regression a cleanup must not ship.
- It archived 3 or 4 flags instead of the 5 that were provably safe.

The skill version took the same path in every run: one scan, one stop, one edit pass, one
verify, one PR, one archive.

**Triggering.** Across [20 realistic queries](evals/triggers.json),
10 should trigger and 10 are near misses (LaunchDarkly cleanup, rollouts, A/B tests, incident
kill switches, creating flags, stale git branches). The skill triggered on 10/10 and stayed quiet
on 10/10, run with `bench/triggers.sh` in an isolated project.
<!-- BENCH:END -->

Every run is also graded on 12 checks against the live Flagsmith and the repository: no write
before approval, exactly the right flags archived, nothing deleted, environment states unchanged,
no references left, skipped flags untouched, the pristine production-behaviour tests pass, no
secret in the transcript, and no `feature delete` or direct flag writes.

## Try it locally (self-hosted Flagsmith, about 2 minutes)

```bash
make up          # Flagsmith 2.295.2 on http://localhost:8000 (docker compose, pinned)
make seed        # admin user + "acme-shop" project, 3 environments, 10 representative flags
make workspace   # fixture repo (JS + Python + CI) bound to it, with the skill installed
source bench/env.sh && cd demo-workspace && claude
> clean up our stale Flagsmith flags
```

`make test` runs the offline suite (44 checks against a stubbed CLI that replays real Flagsmith
responses, so no Docker is needed), `make lint` runs shellcheck, `make validate` runs the Agent Skills
validator, and `make bench` repeats the benchmark (real, billed `claude -p` runs).
`claude plugin eval . --scaffold` runs the three behaviour cases in `evals/` (start Flagsmith and `source bench/env.sh` first). `evals/triggers.json` holds 10 should-trigger and 10
near-miss queries for description tuning.

## Layout

```
skills/flagsmith-flag-retire/     the skill (this is what gets installed)
  SKILL.md                        workflow, gates, rules
  scripts/                        scan · inventory · classify.jq · refs · verify · pr · apply · lib
  references/                     sdk-patterns.md · safety.md · ci-gate.md (loaded on demand)
  assets/                         pr-template.md · flag-debt.yml
evals/                            plugin-eval cases (claude plugin eval) + trigger queries
bench/                            self-hosted Flagsmith, seed, workspace, benchmark + grader
fixtures/acme-shop/               fixture app: JS, Python, constant registry, dynamic key, CI gate
tests/                            offline suite + stub CLI + captured API responses
```

## Limitations

- Reference search is lexical. It catches literals, constant registries (one level), property
  access, test fixtures and CI lines across common SDKs. A key assembled at runtime is reported
  and blocked, never guessed. Flags read only from other repositories are flagged when
  Flagsmith Code References knows about them.
- Multivariate flags, flags with overrides and flags that differ between environments are
  skipped by design: someone has to decide their future first.
- On SaaS edge projects, identity overrides are counted through `flag list`; timestamps come from
  environment-level states.

Tested with Flagsmith CLI 2.0.0 against self-hosted Flagsmith 2.295.2, on macOS (bash 3.2) and Linux.

## License

MIT
