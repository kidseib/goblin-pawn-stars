#!/usr/bin/env bash
# TEMPORARY: applies the curator patch, runs the gate and the simulations, commits,
# publishes tag v1.9.0 with the built ZIP, then removes this scaffolding.
# A failure publishes this report to the branch, because Actions logs need auth.
set -u

cd "$(git rev-parse --show-toplevel)"
report=".github/scripts/iter9/report.txt"

if [ -f "$report" ]; then
    echo "report already published; nothing to do"
    exit 0
fi

: > "$report"
say() { printf '%s\n' "$@" >> "$report"; }

phase() {
    local name="$1"
    shift
    say ""
    say "===== $name"
    "$@" >> "$report" 2>&1
    local code=$?
    say "----- $name exit=$code"
    return $code
}

assemble() {
    set -euo pipefail
    # Every part but the last must be about 1400 base64 characters; a short part is a
    # truncated upload and names itself in the report.
    local bad=0 part size
    for part in .github/scripts/iter9/b-*; do
        size=$(wc -c < "$part")
        case "$part" in
            *b-19) [ "$size" -ge 620 ] && [ "$size" -le 630 ] || { echo "PART SIZE $part=$size want ~624"; bad=1; } ;;
            *) [ "$size" -ge 1395 ] && [ "$size" -le 1405 ] || { echo "PART SIZE $part=$size want ~1400"; bad=1; } ;;
        esac
    done
    [ "$bad" -eq 0 ] || return 1
    cat .github/scripts/iter9/b-* | tr -d '\n' | base64 -d > /tmp/iter9.patch.xz
    ls -l /tmp/iter9.patch.xz
    echo "5cb5b8f046ab3af6ddd978dc4b061edad0299d5f75fca556aee1d4b518819000  /tmp/iter9.patch.xz" | sha256sum -c -
    xz -dc /tmp/iter9.patch.xz > /tmp/iter9.patch
    ls -l /tmp/iter9.patch
    git apply --unidiff-zero --check /tmp/iter9.patch
    git apply --unidiff-zero /tmp/iter9.patch
    git status --short
}

gate() {
    set -euo pipefail
    npm ci --no-audit --no-fund
    npm run verify
}

sims() {
    set -euo pipefail
    node tools/sim_30min.js > /tmp/sim-short.txt 2>&1
    grep -q "FINAL" /tmp/sim-short.txt
    tail -3 /tmp/sim-short.txt
    node tools/sim_campaign.js --hours 4 --seeds 4 > /tmp/sim-long.txt 2>&1
    grep -q "Marta done" /tmp/sim-long.txt
    tail -6 /tmp/sim-long.txt
}

deliver() {
    set -euo pipefail
    git config user.name "kidseib"
    git config user.email "kidseib@users.noreply.github.com"

    git add addon tools
    git commit -q -F - <<'MSG'
feat: the curator asks for a themed trio every week

The museum's curator posts one commission a week: three pieces from three categories
that belong together (the tinkerer's shelf wants ore, a gem and a recipe; the field
surgeon's table an herb, a flask and cloth). The Deed tab shows it as a strip under the
collection - the theme, 1 of 3, the days left and one clickable category icon per piece -
and clicking hands over the cheapest eligible piece of that category out of the shop's
own stock (quality 2 or better, never a counterfeit, the collection's own rule). Three
of three hangs a plaque in the collection and starts a small permanent offer bonus of
+1% per finished commission, capped at three so it can never be farmed. Every piece also
pays standing, so a week the player cannot finish still leaves something behind.

The week is the real calendar week derived from U.today() with pure date arithmetic and
the theme is a straight rotation over it, so every theme is seen before any repeats,
two players in the same week are asked for the same trio, and expiry is one integer
compare - no timer, no polling, no per-frame work. The perk rides Campaign.OfferBonus()
beside the museum and Marta bonuses; donations consume stock through Inventory.Remove and
create no credits. New Data/Curator.lua and Modules/Curator.lua, an additive sanitized
db.museum.curator (week, at most three slots, a count and the last plaque), the Deed tab
strip with its tooltip, six new headless tests (107 total) and a UI-smoke attempt that
clicks the strip and completes the trio. Version bumped to 1.9.0 for the release.
MSG

    git add CHANGELOG.md TODO.md PROGRESS.md README.md TESTING.md HANDOFF.md package.json package-lock.json
    git commit -q -F - <<'MSG'
release: v1.9.0 notes, handoff and version bump

Adds the 1.9.0 changelog section the release workflow publishes from, marks roadmap
item 5 shipped in TODO.md with items 6-10 still open, records the design reasoning,
measurements (unchanged sims, export +49 characters) and known gaps in PROGRESS.md,
updates the README badges, download links and file counts, and adds HANDOFF.md so
another agent can be pointed at the repository and pick the work up cold.
MSG

    git push origin HEAD:refinement-polish
}

publish() {
    set -euo pipefail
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

    gh release create v1.9.0 "$ZIP" "dist/GoblinPawnStars-${VERSION}.zip.sha256" \
        --title "Goblin Pawn Stars ${VERSION}" \
        --notes-file /tmp/RELEASE_NOTES.md \
        --verify-tag
}

cleanup() {
    set -euo pipefail
    rm -rf dist /tmp/RELEASE_NOTES.md
    git rm -r -q .github/scripts
    git rm -q .github/workflows/apply-iter9.yml
    git commit -q -m "chore: remove the 1.9.0 delivery scaffolding"
    git push origin HEAD:refinement-polish
}

say "node=$(node -v 2>&1) bash=$BASH_VERSION head=$(git rev-parse --short HEAD)"

fail=0
phase assemble assemble || fail=1
if [ "$fail" -eq 0 ]; then phase gate gate || fail=1; fi
if [ "$fail" -eq 0 ]; then phase sims sims || fail=1; fi
if [ "$fail" -eq 0 ]; then phase deliver deliver || fail=1; fi
if [ "$fail" -eq 0 ]; then phase publish publish || fail=1; fi
if [ "$fail" -eq 0 ]; then phase cleanup cleanup || fail=1; fi

if [ "$fail" -ne 0 ]; then
    git checkout -- . >/dev/null 2>&1 || true
    git clean -fdq -e ".github/scripts" >/dev/null 2>&1 || true
    git add -f "$report"
    git -c user.name="kidseib" -c user.email="kidseib@users.noreply.github.com" \
        commit -q -m "chore: iteration 9 delivery report (failure)"
    git push origin HEAD:refinement-polish
fi

exit "$fail"
