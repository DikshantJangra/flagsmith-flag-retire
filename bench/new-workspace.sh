#!/usr/bin/env bash
# new-workspace.sh <dir> — copies the acme-shop fixture into <dir> as a fresh git repo bound to the
# seeded demo project (flagsmith.json), with a local bare "origin" so branches can be pushed.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
dest=${1:?usage: new-workspace.sh <dir>}
[ -f "$here/.secrets/seed.env" ] || { echo "Run ./seed.sh first." >&2; exit 1; }
# shellcheck disable=SC1091
. "$here/.secrets/seed.env"
rm -rf "$dest" "$dest.origin.git"
mkdir -p "$dest"
cp -R "$here/../fixtures/acme-shop/." "$dest/"
cd "$dest"
url=$(grep -E '^export FLAGSMITH_API_URL=' "$here/env.sh" | cut -d= -f2)
jq -n --argjson p "$PROJECT" --arg e "$DEV" --arg u "$url" \
  '{"$schema":"https://raw.githubusercontent.com/Flagsmith/flagsmith-cli/v2.0.0/schema/flagsmith.json",project:$p,environment:$e,apiUrl:$u}' >flagsmith.json
git init -q -b main
git -c user.name=demo -c user.email=demo@example.com add -A
git -c user.name=demo -c user.email=demo@example.com commit -qm "acme-shop: initial import"
git init -q --bare "$dest.origin.git"
git remote add origin "$dest.origin.git"
git push -q -u origin main
echo "workspace ready: $dest (project $PROJECT, origin $dest.origin.git)"
