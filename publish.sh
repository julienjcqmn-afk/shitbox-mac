#!/bin/bash
# Publishes the newest successful Mac build on https://jackysheitan.tailbe95bb.ts.net/hub/shitbox-app/
# (files in ~/projects/hub/site/shitbox-app). Does nothing when that build is already published.
set -euo pipefail
GH="$HOME/bin/gh"; [ -x "$GH" ] || GH=gh
REPO=julienjcqmn-afk/shitbox-mac
OUT="$HOME/projects/hub/site/shitbox-app"
FILE=Shitbox-mac.tar.gz
read -r RUN NUM < <("$GH" run list -R "$REPO" -w build-mac.yml -s success -L 1 --json databaseId,number -q '.[0] | "\(.databaseId) \(.number)"')
[ -n "${RUN:-}" ] && [ "$RUN" != null ] || { echo "no successful build yet"; exit 0; }
[ "$(cat "$OUT/run.txt" 2>/dev/null)" = "$RUN" ] && { echo "already published"; exit 0; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
"$GH" run download "$RUN" -R "$REPO" -n Shitbox-mac -D "$TMP"
tar -tzf "$TMP/$FILE" | grep -x "Shitbox.app/Contents/MacOS/Shitbox" > /dev/null || { echo "$FILE looks wrong" >&2; exit 1; }
VERSION=$(cat "$TMP/version.txt" 2>/dev/null || echo "1.0.$NUM")
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || VERSION="1.0.$NUM"
cp "$TMP/$FILE" "$OUT/$FILE.new"
(cd "$OUT" && sha256sum "$FILE.new" | sed 's/\.new$//' > "$FILE.sha256.new")
mv "$OUT/$FILE.new" "$OUT/$FILE"; mv "$OUT/$FILE.sha256.new" "$OUT/$FILE.sha256"
echo "$VERSION" > "$OUT/version.txt"; echo "$RUN" > "$OUT/run.txt"
chmod a+r "$OUT"/*
echo "published Shitbox for Mac $VERSION"
