# Changelog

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
