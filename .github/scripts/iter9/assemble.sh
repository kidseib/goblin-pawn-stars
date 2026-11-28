#!/usr/bin/env bash
# TEMPORARY: rebuild the prepared patch from its base64 chunks and apply it.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

for part in .github/scripts/iter9/b-*; do
    size=$(wc -c < "$part")
    case "$part" in
        *b-19) [ "$size" -ge 620 ] && [ "$size" -le 630 ] || { echo "short part $part=$size"; exit 1; } ;;
        *)     [ "$size" -ge 1395 ] && [ "$size" -le 1405 ] || { echo "short part $part=$size"; exit 1; } ;;
    esac
done

cat .github/scripts/iter9/b-* | tr -d '\n' | base64 -d > /tmp/iter9.patch.xz
echo "5cb5b8f046ab3af6ddd978dc4b061edad0299d5f75fca556aee1d4b518819000  /tmp/iter9.patch.xz" | sha256sum -c -
xz -dc /tmp/iter9.patch.xz > /tmp/iter9.patch
git apply --unidiff-zero --check /tmp/iter9.patch
git apply --unidiff-zero /tmp/iter9.patch
git status --short
