# HANDOFF — Goblin Pawn Stars

Everything another agent needs to pick this repository up cold. Read this first, then
`AGENTS.md` (invariants and conventions), `PROGRESS.md` (design reasoning and test
results per iteration), `TODO.md` (the persistent roadmap) and `TESTING.md` (the unrun
in-game checklist).

---

## 1. What this is

A self-contained **World of Warcraft: Forever** addon (Interface **16001**, Retail-derived
client), written in plain **Lua 5.1**, with **no libraries and no build step for the
client**. It turns the player's loot into a virtual pawnshop: virtual copies of items on
your shelves, procedurally generated customers with personalities, probabilistic haggling,
a fictional currency, market events, wholesale lots, employees, random encounters,
achievements, a three-payment debt campaign, a museum collection, a named regular, a
double-or-nothing wager, a sidewalk A-board and a weekly curator's request.

Nothing in the addon ever touches real inventory, gold, items, mail, trades or auctions.
Every credit is paid by a completed sale (or an event reward / auction result) that
removed a virtual unit; simulated transactions never modify the player's game state.

Created by **ErrorSeib & Buffy (Codebuff)**. Keep the TOC `Author` / `Credit` fields, the
welcome-window credit line and the README credits in sync when shipping a release.

---

## 2. Where the project stands

| | |
| --- | --- |
| Repository | https://github.com/kidseib/goblin-pawn-stars |
| Stable branch | `main` — **v1.8.0**, tagged `v1.8.0` (`41a4da7`). Do not modify without the owner's explicit approval. |
| Development branch | `refinement-polish` — active work, published as **v1.9.0** |
| Release | https://github.com/kidseib/goblin-pawn-stars/releases/tag/v1.9.0 |
| Download | `GoblinPawnStars-1.9.0.zip` + `GoblinPawnStars-1.9.0.zip.sha256` on that release |
| Tests | `npm run check` → **73 files, 23,113 lines**, TOC OK; `npm test` → **107/107** plus the UI smoke |
| Client verification | **None.** No part of this addon has ever run inside a real WoW client. |

The released ZIP is built by `.github/workflows/release.yml` from a tag (`v*`) or a manual
dispatch: it runs `npm run verify`, `npm run package`, writes the `.sha256`, takes the
release notes from the matching `## [x.y.z]` section of `CHANGELOG.md`, and attaches both
assets. A tag pushed by a workflow's `GITHUB_TOKEN` does **not** trigger other workflows,
so publish the release in the same job that creates the tag, or push the tag by hand.

### What v1.9.0 adds over v1.8.0

- **The sidewalk A-board** (plan item #4) — `Data/Board.lua`, `Modules/Board.lua`. Each
  shop day the dashboard's TODAY card offers two chalkable lines drawn from the stock
  actually on the shelves; chalking one pays its data-banded lift (8–16%) on every sale of
  that category for the rest of the day and multiplies `Shop.ArrivalInterval()` (≈14% more
  footfall). Lift and pair are hashed from the date, so a reload cannot reroll them; the
  save keeps `{ day, key }` only. `flat` settlements (the wager) ignore the lift.
- **The Curator's Request** (plan item #5) — `Data/Curator.lua`, `Modules/Curator.lua`. A
  weekly themed trio for the museum: four themes covering all twelve categories, a real
  calendar week (no timer, one integer compare expires it), donations paid in stock with
  standing (never credits), and a display plus a capped +1%/commission offer bonus (max
  +3%) that rides `Campaign.OfferBonus()`. State is `db.museum.curator` (`week`, ≤3 slots,
  `done`, `lastDone`), additive and sanitized in `Persist.normalize`.

---

## 3. How to build, test and package

Node 18+ is needed for tooling only.

```bash
npm ci                  # luaparse + fengari, dev only
npm run check           # Lua 5.1 parse of every file + TOC integrity
npm test                # fengari: 107 diagnostics + the UI smoke over every tab/overlay
npm run verify          # both of the above (what CI and the release run)
npm run package         # dist/GoblinPawnStars-<version>.zip

node tools/sim_30min.js                       # 30-minute progression + 10-minute idle probe
node tools/sim_campaign.js --hours 4 --seeds 4  # campaign milestone medians
```

Baselines recorded at v1.9.0 (any deliberate change must be stated, not hidden):

- `sim_30min`: **FINAL 1,222 gc / tier 2 / 40 sales / rep 166 / best 290**, 18,704 export
  characters, 2,808 compact characters.
- `sim_campaign --hours 4 --seeds 4` medians: first note **57:38**, second **114:04**,
  final **180:19**, tier 2 **37:34**, tier 3 **88:19**, museum **110:52**, Marta **57:44**.

The version lives in four places that must move together: the TOC `## Version:`,
`ns.VERSION` in `Core/Bootstrap.lua`, `package.json`, `package-lock.json`. Then add the
`## [x.y.z]` section to `CHANGELOG.md` (the release workflow extracts it verbatim).

---

## 4. Repository map

```
addon/GoblinPawnStars/
  GoblinPawnStars.toc       load order (73 files); Interface 16001, version, credits
  Core/    Bootstrap (namespace, U.* utilities, calendar day), Compat (all guarded WoW
           API), Persist (schema, defaults, normalize/migrations, codec, export/import),
           Journal (macro-chunk save fallback), Backups, Slash (/gps), Perf
  Data/    Items (categories, BaseValue hash), Names, Personalities, Dialogue, Regulars,
           Streak, Gamble, Board, Curator, Upgrades, Employees, Wholesale, MarketEvents,
           Encounters, Achievements, Deed (payments, museum, Marta)
  Modules/ Clock (the only 1-second driver), Market, Inventory, Loot (bag diff), Shop
           (tiers, reputation, bonuses, shop days, daily request), Wholesaler, Staff,
           Customers, Negotiation, Encounters, Achievements, History, Throughput, Goals,
           Museum, Regular, Campaign, Board, Curator, Sound, Diagnostics
  UI/      Theme, Widgets, Anim, MainFrame (tabs, toasts), Tabs/* (one per tab),
           NegotiationFrame, EventFrame, WholesalerFrame, Tour, WelcomeFrame,
           OptionsPanel, MinimapButton, CustomerModel/Arrival
tools/     check_syntax.js, check_toc.js, run_tests.js, mock_wow.lua, smoke_ui.lua,
           sim_30min.*, sim_campaign.*, build_zip.sh
```

---

## 5. Invariants (the short version — full list in `AGENTS.md`)

1. Never touch real inventory, gold or game state; no protected APIs; no combat-log
   parsing; no secret values; taint-free.
2. Plain Lua 5.1 only (no `goto`, `//`, `&`, `|`, `<<`, `\z`, integer division,
   `table.unpack`), no libraries, no `loadstring`/`load`.
3. Every risky WoW API goes through `Core/Compat.lua` or a local `pcall`. Unknown events
   throw on Forever and abort the whole file.
4. SavedVariables schema stays additive: new fields go into `defaults()` and are
   sanitized in `normalize`; old saves must load unchanged.
5. Every credit comes from a sale, an event reward or an auction result that consumed a
   virtual unit. Never from a timer, a button or a failure.
6. Only the 1-second clock drives simulation. No `OnUpdate` polling, no duplicate timers,
   no event storms, no unbounded tables. Bounded inventory passes are fine.
7. Deterministic item value (`Data.BaseValue` hashes the item ID). Board and curator
   content is likewise derived from the date, never rolled, so reloads cannot reroll.
8. Tuning numbers, labels and copy live in `Data/`; code branches on that data.

---

## 6. What is verified, and what is not

Verified under the harness (all of it in fengari against mocked WoW APIs):

- Lua 5.1 parse of all 73 files and TOC integrity.
- 107 headless diagnostics: economy, negotiation invariants, wholesaler, auto-sales,
  throughput, encounters, serialization round trip, achievements, expenses, macro-journal
  round trip/corruption/rebind/deferred commits, the three debt payments, museum, Marta,
  the wager, the A-board and the curator's request (rotation, donation, cap, expiry,
  reload/sanitize, unlock gate).
- UI smoke: every tab and overlay builds and refreshes; the negotiation, event and
  wholesaler frames; the tour; the A-board row; the curator strip.
- The two simulations above.

Not verified, and this file must keep saying so:

- Anything visual or client-specific: real fonts, textures, frame anchoring, UI scale
  (0.8–1.2), large-font layouts, tooltips, animation behaviour, frame time and memory in
  a live client, SavedVariables loading, macro permissions, real bag/item data.
- The A-board's two-line row, the curator strip's 20 px category icons and the 42 px
  collection rows are harness-only claims. See `TESTING.md` for the in-game checklist.

---

## 7. Roadmap

The ordered ten-feature plan lives in `TODO.md` (§ "The ten-feature plan"). Items **#1
(streak meter)**, **#2 (deed/tier ceremony)**, **#3 (double-or-nothing wager)**, **#4
(A-board)** and **#5 (curator's request)** are shipped. Remaining, in order:

6. **Named rival pawnbroker** — a recurring competitor who outbids at the wholesaler,
   snipes the occasional patron order and keeps a running tally.
7. **Market Week run mode** — an optional seven-day run with three drafted shop quirks and
   a scored tally in a local best list. Structure and modifiers over the existing economy.
8. **Apprentice with a personality** — a hireable goblin who levels from watching deals,
   comments on them and eventually runs one category of auto-sales.
9. **Appraisal skill round** — replace the passive appraise click with a short
   "what's it worth?" gauge; accuracy reveals a fact or nudges the opening offer.
10. **"Beat my shop" async duel** — export a shop code, a guildmate imports it as a
    ten-minute scored scenario, both compare takings. Uses the existing backup codec and
    a scratch database only.

Also open, in priority order after those: a typography/spacing pass across every tab
(TODO calls it the weakest area), order/regulars history counters, a patron's standing
request, regular-specific encounters, item provenance in valuation, first-run pacing, and
read-path salvage for the macro journal. `TODO.md` has the full "Next up" and technical
debt lists.

---

## 8. Delivery: how changes got onto GitHub (no local credentials)

The agent environments for this repository have **no git push credentials**. Pushes were
made by committing a temporary workflow plus the prepared patch on the branch; the GitHub
Actions runner then applied it, ran the gate, committed with descriptive messages and
pushed with the Actions token, removing the scaffolding in its final commit. The released
tag was created the same way.

If you have credentials, ignore all of that: commit normally, push to
`refinement-polish`, and create the tag (`git tag vX.Y.Z && git push origin vX.Y.Z`) —
`release.yml` then builds and publishes the ZIP with notes from `CHANGELOG.md`.

Rules that came from that process and still apply:

- No scaffolding, helper scripts or extra workflows in the final tree. `.github` holds
  only `ci.yml`, `release.yml`, `virustotal.yml` and `patches/README.md`.
- No extra remote branches. Only `main` and `refinement-polish` exist.
- `main` is never modified or merged into without the owner's explicit approval.
- Action logs are not readable without auth: a failing delivery writes its report to the
  branch instead of relying on the log.

---

## 9. Known limits and sharp edges

- **Persistence is state restoration only.** The macro journal is a compact fallback: it
  omits history and the live queue, sheds stock/museum/cosmetics in a fixed order when it
  must fit, and never overwrites a newer SavedVariables snapshot. Do not add offline
  catch-up earnings without a separate exploit review and a stock-consumption proof.
- **Calendar-derived features** (daily request, A-board day, curator week) trust the
  client's local date. Moving the system clock can advance them early; nothing pays
  credits for it, and the curator perk is capped.
- **Stacking**: stacks above 20 units create a second record instead of splitting.
- **History** is capped at 250 entries.
- **Mock coverage** cannot see real frame anchoring; a screenshot pass is still owed.
- `docs/curseforge/` (banner PNGs and the description pages) is untracked local material
  for the store listing; it is not part of the addon or the ZIP.

---

## 10. First moves for a new agent

1. `git clone` the repo, `git checkout refinement-polish`, `npm ci`.
2. `npm run verify` and confirm 73 files / 107 passing.
3. Read `TODO.md` § "The ten-feature plan" and pick item **#6 (named rival pawnbroker)**.
4. Read the two most recent iteration sections in `PROGRESS.md` to match the design
   vocabulary (data-gated tuning, deterministic content, stock-backed rewards, additive
   saves, no timers) before writing code.
5. Implement inside the existing flow, add headless tests plus a UI-smoke attempt, run
   `npm run verify` and both simulations, then update `TODO.md`, `CHANGELOG.md` and
   `PROGRESS.md` in the same pass.
