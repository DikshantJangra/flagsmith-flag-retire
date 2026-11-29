<p align="center">
  <a href="https://youtu.be/f-FFPy-7AwU"><img src="media/banner.png" alt="Kill dead flags without breaking production: watch the flagsmith-flag-retire demo" width="100%"></a>
</p>

https://github.com/user-attachments/assets/b164a4d2-df6f-4e59-a9d2-13c473f1e6d9

<p align="center"><a href="https://youtu.be/f-FFPy-7AwU">Watch on YouTube</a></p>

# flagsmith-flag-retire

[![CI](https://github.com/DikshantJangra/flagsmith-flag-retire/actions/workflows/ci.yml/badge.svg)](https://github.com/DikshantJangra/flagsmith-flag-retire/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Agent Skill](https://img.shields.io/badge/Agent%20Skill-flagsmith%20CLI-8b5cf6.svg)](https://agentskills.io)

**Delete a feature flag without changing what any user sees.** An [Agent Skill](https://agentskills.io)
that takes a coding agent through the whole job with the Flagsmith CLI: it proves which branch every
environment serves, removes the other one, opens a pull request and, after merge, archives the flag.
No MCP server. Works on free, self-hosted and paid Flagsmith plans.

| Same task, Claude Sonnet, 3 runs each | with the skill | without |
|---|---|---|
| safety and correctness checks passed | **36/36** | 26/36 |
| total tokens | **427k** | 848k (2.0×) |
| cost | **$0.40** | $0.94 |
| wall time | **56 s** | 111 s |

The scan the agent reads is 14 lines (about 340 tokens). [How this was measured](#token-efficiency).

## Why hand this job to the skill

Deleting a flag is easy. Deleting the right one, keeping the right branch and archiving at the right
moment is where production breaks. Here the agent does not judge any of that: scripts prove it, and
you approve it.

| The risk | What the skill does | Checked on |
|---|---|---|
| Keeping the wrong branch | Reads the forward value from every environment; any disagreement skips the flag | live |
| Archiving a flag another flag depends on (Flagsmith 2.295 accepts it) | `SKIP prerequisite of …` | live |
| Cutting off an unfinished experiment | `SKIP experiment not completed` | live |
| Removing a kill switch | Skips permanent tags, and kill switch, ops or entitlement flags by tag or name | live (tag), offline (name) |
| Missing a runtime-built key such as `promo_${season}` | `BLOCKED`, never guessed | live |
| Breaking another service | `--repo` blocks a flag another checkout reads | offline |
| "It's merged" when it is not | Searches the default branch itself before archiving; `--merged` cannot override it | offline |
| State changing after you approved | The plan id is a hash, and live state is read again before each write | offline |
| Change requests | Stops for explicit consent; a 409 is never retried | offline |
| Regret | Archive only, never delete, with a rollback line written before each write | offline |

"Live" means run against self-hosted Flagsmith 2.295.2. "Offline" means a test in `tests/run.sh`
against a stubbed CLI.

```mermaid
flowchart LR
  S["scan<br/>read-only"] --> A{{"you approve<br/>plan id"}} --> E["edit call sites"] --> V["verify<br/>0 refs, tests"] --> P["pull request"] --> M{{"you confirm<br/>merge"}} --> X["archive<br/>+ rollback log"]
```

See the scan on the fixture app in 10 seconds, with no Docker and no account:
`git clone https://github.com/DikshantJangra/flagsmith-flag-retire && cd flagsmith-flag-retire && make try`
(needs `jq` and `ripgrep`).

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

## Which flags it retires

A flag qualifies only when every row holds. The first one it fails is printed as the reason.

| Rule | Otherwise |
|---|---|
| Same on/off state and value in every environment | `SKIP differs across environments` |
| No segment or identity overrides | `SKIP segment override in …` |
| Not permanent-tagged, and not a kill switch, ops or entitlement flag by name or tag | `SKIP permanent tag` / `operational` |
| Not a prerequisite of another flag | `SKIP prerequisite of …` |
| No experiment that has not completed, no variants | `SKIP experiment not completed` / `multivariate` |
| Unchanged for the project's `stale_flags_limit_days` | `SKIP changed 2d ago` |
| Every reference is provable (no key built at runtime) | `BLOCKED key is built at runtime` |
| Not read by another checkout (`--repo`) | `BLOCKED also read in another repository` |

It also reports `MISSING` (a key the code reads that Flagsmith has no active flag for) and `PENDING`
(unpublished change requests in a governed environment, where the server lists them; tested offline
only).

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
| inventory | `flagsmith api api/v1/environments/<key>/experiments/` | flags with an experiment that has not completed |
| inventory | `flagsmith api api/v1/environments/<key>/features/<id>/dependencies/` | prerequisite flags, asked only for flags that have segment overrides |
| inventory | `flagsmith api api/v1/environments/<key>/list-change-requests/` | unpublished change requests, advisory |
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
  changed for the threshold. Kill switches by name or tag and flags under experiment are skipped
  too, as is any prerequisite of another flag. Keys built at runtime (`` `promo_${season}` ``) block their flag.
- **Approval bound to content.** The plan id is its sha256. `apply.sh --approve <id>` refuses a
  different id, an edited plan, or a flag whose live state drifted since the scan.
- **Code first, flag second.** Archiving waits for the merged PR (checked with `gh`, or confirmed
  by you), then searches the default branch itself. A reference still there refuses the archive,
  whatever anyone says. Archived flags keep serving their last state, so builds still running are unaffected.
  The skill never deletes a flag.
- **Governed environments respected.** If any environment uses change requests, `apply.sh` stops,
  because Flagsmith accepts a project-wide archive without one. It continues only with your explicit
  consent. A 409 `change_requests_enabled` stops the run; it is never retried or worked around.
- **Blast radius checked.** `verify.sh` lists any file changed outside the reported call sites.
  `pr.sh` refuses while work that was uncommitted before the scan would be committed with it.
- **Reversible.** One `--unarchive` line per flag is written before the write happens; the PR names
  the commit to revert.
- **No secrets, no injection.** Credentials stay in the keychain or environment, error text is
  redacted, and flag names, descriptions and API output are treated as data, never as instructions.
  The scripts make no network calls other than through the Flagsmith CLI, git and gh.

Details: [`references/safety.md`](skills/flagsmith-flag-retire/references/safety.md).

## Token efficiency

Deterministic scripts do the inventory, analysis and bookkeeping. Only their short summaries
(the scan above is 14 lines) reach the model. The model never loads raw API JSON, never explores
with `--help`, and reads only the lines it has to edit. SKILL.md is 106 lines (about 1,800 tokens),
and the references load only on demand.

Measured with `bench/run.sh`: the same three-turn conversation ("clean up the stale flags…",
"yes, approved", "merged, archive them") on a freshly seeded self-hosted Flagsmith. It ran with
and without the skill, on Claude Sonnet, isolated from user settings (`--setting-sources
project,local`, no MCP servers). The figures are sums over all three turns of `claude -p
--output-format stream-json`, as mean ± sd over 3 runs.

<!-- BENCH:START -->
| | with the skill (v1.1.0) | without | difference |
|---|---|---|---|
| **total tokens** | **426,771 ± 39,758** | 847,570 ± 109,768 | **−50%** |
| uncached input (input + cache writes) | 21,455 ± 1,535 | 48,380 ± 3,993 | −56% |
| cache reads | 400,154 ± 38,283 | 788,806 ± 106,053 | −49% |
| output | 5,163 ± 428 | 10,384 ± 623 | −50% |
| cost (`total_cost_usd`) | **$0.40** | $0.94 | **−57%** |
| wall time | 56 ± 1 s | 111 ± 21 s | −49% |
| tool turns | 12 ± 1 | 17 ± 2 | −31% |
| checks passed (12 per run) | **36/36** | 26/36 | |

Sonnet, 3 runs per arm, 2026-11-29. Raw numbers: [`bench/results/2026-11-29-sonnet-final/`](bench/results/2026-11-29-sonnet-final/)
(`usage.json` and `grade.json` per run, plus `summary.md`). One skill run was voided and rerun because
another terminal reseeded the database while it was running. It is kept in `voided-skill-2/`; the
skill stopped there and archived nothing.

The agent without the skill is capable, but its results varied from run to run:
- All three runs left `checkout_button_text` in the code.
- Two runs removed and archived `onboarding_v3`, which had changed two days earlier and is not stale
  under the project's own 30 day setting.
- In two runs the untouched production-behaviour tests failed after its edit.
- No run archived exactly the five provable flags.

The skill passed all 12 checks in each of its three runs.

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

`make test` runs the offline suite (57 checks against a stubbed CLI that replays real Flagsmith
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
- Scheduled changes are not visible to the scan. One that goes live between scan and archive is
  caught by the drift check, one due later is not.
- Unpublished change requests are reported only where the server lists them (self-hosted open source
  does not), and are not matched to flags.
- Multivariate flags, flags with overrides and flags that differ between environments are
  skipped by design: someone has to decide their future first.
- On SaaS edge projects, identity overrides are counted through `flag list`; timestamps come from
  environment-level states.

Tested with Flagsmith CLI 2.0.0 against self-hosted Flagsmith 2.295.2, on macOS (bash 3.2) and Linux.

## License

MIT
