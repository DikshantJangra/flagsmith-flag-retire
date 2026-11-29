# Changelog

## 1.1.0 — 2026-11-29

- `apply.sh` searches the default branch before archiving; a remaining reference refuses, even with `--merged`.
- Skip flags with an experiment that has not completed, and kill switch, ops or entitlement flags by name or tag.
- `scan.sh --repo <path>` blocks flags another checkout reads.
- Skip a flag that another flag depends on (Flagsmith itself allows archiving it).
- `PENDING` note for unpublished change requests in governed environments.
- Fix: `pr.sh` no longer commits work that was already uncommitted before the scan.
- `MISSING` report for keys the code reads that Flagsmith does not have.
- `make try`: offline look at the scan.

## 1.0.0 — 2026-11-28

First release.

- `scan.sh`: read-only preflight, inventory of every environment, rule-based classification,
  ripgrep reference search (literals, constant registries, tests, CI gates, runtime-built keys)
  and a plan frozen with a sha256 id.
- `verify.sh`: zero-reference proof, blast-radius check and test run.
- `pr.sh`: commit, push and `gh pr create` with a generated body (forward values, proof, rollback).
- `apply.sh`: archive-only writes behind four gates (plan hash, merged PR, governed-environment
  consent, live drift check), 409 change-request stop, per-flag rollback log and a post-archive
  serving check.
- Offline test suite against a stubbed CLI replaying real Flagsmith 2.295.2 responses.
- Self-hosted demo (pinned docker-compose, seed script with 10 representative flags) and a
  3-turn token benchmark harness for `claude -p`.
