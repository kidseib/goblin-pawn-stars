#!/usr/bin/env bash
# TEMPORARY: commit the applied change in two logical commits and push the branch.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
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
