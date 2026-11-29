#!/usr/bin/env bash
# try.sh — runs the read-only scan on the fixture app against the stubbed CLI. No Docker, no account.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
ws=$(mktemp -d)
export STUB_STATE; STUB_STATE=$(mktemp -d)
export PATH="$here/stub:$PATH" RETIRE_NOW; RETIRE_NOW=$(cat "$here/fixtures/flagsmith/NOW")
cp -R "$here/../fixtures/acme-shop/." "$ws/"
cd "$ws"
git init -q -b main
git -c user.name=t -c user.email=t@t add -A
git -c user.name=t -c user.email=t@t commit -qm init
bash "$here/../skills/flagsmith-flag-retire/scripts/scan.sh"
