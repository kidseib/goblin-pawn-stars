#!/usr/bin/env bash
# TEMPORARY: replace the failed attempt's tag with one on the real release commit,
# build the ZIP and publish it as a GitHub release.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

gh release delete v1.9.0 --yes --cleanup-tag >/dev/null 2>&1 || true
git push origin :refs/tags/v1.9.0 >/dev/null 2>&1 || true
git tag -d v1.9.0 >/dev/null 2>&1 || true

git tag -a v1.9.0 -m "Goblin Pawn Stars 1.9.0" HEAD
git push origin v1.9.0

npm run package
VERSION="$(sed -n 's/^## Version: //p' addon/GoblinPawnStars/GoblinPawnStars.toc | tr -d '\r')"
test "$VERSION" = "1.9.0"
ZIP="dist/GoblinPawnStars-${VERSION}.zip"
test -f "$ZIP"
( cd dist && sha256sum "GoblinPawnStars-${VERSION}.zip" > "GoblinPawnStars-${VERSION}.zip.sha256" )

awk -v version="$VERSION" '
    $0 ~ "^## \\[" version "\\]" { print; capture = 1; next }
    capture && /^## \[/ { exit }
    capture { print }
' CHANGELOG.md > /tmp/RELEASE_NOTES.md
test -s /tmp/RELEASE_NOTES.md
{
    echo
    echo "---"
    echo
    echo "**Download:** `GoblinPawnStars-${VERSION}.zip` (attached below)."
    echo
    echo "**SHA-256:** `$(cut -d' ' -f1 "dist/GoblinPawnStars-${VERSION}.zip.sha256")`"
    echo
    echo "Extract so the TOC sits at `Interface/AddOns/GoblinPawnStars/GoblinPawnStars.toc`, then `/reload` and `/gps`."
} >> /tmp/RELEASE_NOTES.md

if ! gh release view v1.9.0 >/dev/null 2>&1; then
    gh release create v1.9.0 "$ZIP" "dist/GoblinPawnStars-${VERSION}.zip.sha256" \
        --title "Goblin Pawn Stars ${VERSION}" \
        --notes-file /tmp/RELEASE_NOTES.md \
        --verify-tag
fi

want="Goblin Pawn Stars ${VERSION}"
for _ in $(seq 1 30); do
    name="$(gh release view v1.9.0 --json name -q .name 2>/dev/null || true)"
    assets="$(gh release view v1.9.0 --json assets -q '.assets[].name' 2>/dev/null || true)"
    if [ "$name" = "$want" ] && printf '%s' "$assets" | grep -q "GoblinPawnStars-${VERSION}.zip"; then
        echo "release ok: $name"
        printf '%s\n' "$assets"
        exit 0
    fi
    sleep 10
done
echo "release never settled on $want"; exit 1
