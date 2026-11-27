# Keeping flag debt from coming back

Read this only if the user asks to automate the sweep or to stop new flag debt.

## Weekly read-only report in CI

`scan.sh` is read-only, so it is safe to run on a schedule. Copy `assets/flag-debt.yml` to
`.github/workflows/flag-debt.yml`. It authenticates the CLI with OIDC through
`Flagsmith/setup-cli@v1` (no stored secret), runs the scan, writes the table to the job summary and
fails when any flag is ready to retire, so the debt shows up as a red check rather than a surprise.
Retiring still happens with a human, through this skill.

## Gate deploys on a flag, the safe way

`flagsmith eval <flag> --test` exits non-zero when the flag is off, which makes it a deploy gate:

```yaml
- run: flagsmith eval new-pipeline --test && ./deploy.sh
```

When such a flag is retired the scan reports the CI line as a `ci` reference. Keep the command
after `&&` if the flag served `on`; delete the step if it served `off`.

## Flagsmith Code References

If the repository runs Flagsmith's Code References workflow
(`Flagsmith/ci/.github/workflows/collect-code-references.yml`), the dashboard shows where each flag is
used and `flag list` reports a `code_references` count. The scan compares that count with what
ripgrep found and warns when Flagsmith sees references this repository does not have, which usually
means another service still reads the flag. Archiving is still safe then (archived flags keep
serving), but tell the user which flag it is.
