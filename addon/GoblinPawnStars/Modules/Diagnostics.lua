--[[ Goblin PawnStars --------------------------------------------------------
    Modules/Diagnostics.lua
    Self-tests for the pure simulation layer. Run with /gps test in game, or via
    the Node harness in /tools. Each test swaps in a scratch database so real
    progression is never touched.
--------------------------------------------------------------------------- ]]

local ADDON, ns = ...
local U = ns.Util
local D = {}
ns.Diagnostics = D

local function newResults()
    local list = {}
    return list
end

local function runWith(scratchSetup, fn)
    local real = ns.db
    local realGlobal = _G.GoblinPawnStarsDB
    ns.db = ns.DB.Scratch()
    if scratchSetup then scratchSetup(ns.db) end
    local ok, err = pcall(fn, ns.db)
    ns.db = real
    _G.GoblinPawnStarsDB = realGlobal
    return ok, err
end

function D.Run()
    local results = newResults()

    local function test(name, fn)
        local ok, err = pcall(fn)
        results[#results + 1] = { name = name, ok = ok, error = (not ok) and tostring(err) or nil }
    end

    local function withScratch(setup, fn)
        local ok, err = runWith(setup, fn)
        if not ok then error(err, 0) end
    end

    local function expect(condition, message)
        if not condition then error(message or "expectation failed", 2) end
    end

    local function expectEqual(actual, expected, message)
        if actual ~= expected then
            error((message or "values differ") .. ": got " .. tostring(actual) .. ", wanted " .. tostring(expected), 2)
        end
    end

    -----------------------------------------------------------------------
    test("data tables are coherent", function()
        expectEqual(#ns.Data.Tiers, 5, "expected five shop tiers")
        expectEqual(#ns.Data.Personalities, 9, "expected nine personalities")
        expect(#ns.Data.Achievements >= 20, "expected at least twenty achievements")
        for index = 2, #ns.Data.Tiers do
            local previous, current = ns.Data.Tiers[index - 1], ns.Data.Tiers[index]
            expect(current.cost > previous.cost, "tier costs must increase")
            expect(current.storage > previous.storage, "tier storage must increase")
        end
        local seen = {}
        for _, def in ipairs(ns.Data.Achievements) do
            expect(not seen[def.key], "duplicate achievement key " .. tostring(def.key))
            seen[def.key] = true
        end
        for _, personality in ipairs(ns.Data.Personalities) do
            expect(#personality.prefer > 0, "personality needs preferred categories")
            expect(personality.opening[1] > 0 and personality.opening[2] > personality.opening[1],
                "bad opening range for " .. personality.key)
        end
    end)

    -----------------------------------------------------------------------
    test("serializer round-trips the database", function()
        local encoded
        withScratch(nil, function(scratch)
            scratch.credits = 12345
            scratch.tier = 3
            scratch.inventory[1] = {
                uid = 1, id = 6948, name = "Hearthstone \"Test\" \\ line\nbreak",
                icon = "Interface\\Icons\\INV_Misc_Rune_01", quality = 3,
                ilvl = 40, category = "misc", value = 300, count = 2, counterfeit = false,
            }
            encoded = ns.DB.Export()
        end)
        local payload, err = ns.Serialize.Decode(encoded)
        expect(payload, "decode failed: " .. tostring(err))
        expectEqual(payload.data.credits, 12345, "credits lost in round trip")
        expectEqual(payload.data.inventory[1].name, "Hearthstone \"Test\" \\ line\nbreak", "string escaping broke")
        expectEqual(payload.data.inventory[1].count, 2, "stack count lost")
    end)

    -----------------------------------------------------------------------
    test("inventory stacks and respects capacity", function()
        withScratch(nil, function(scratch)
            local info = {
                id = 2589, name = "Linen Cloth", quality = 1, ilvl = 5,
                classID = 7, subclassID = 5, icon = "Interface\\Icons\\INV_Fabric_Linen_01",
            }
            info.category = ns.Data.CategoryOf(info)
            info.value = ns.Data.BaseValue(info)
            local first = ns.Inventory.Add(info, { count = 2 })
            expect(first, "first add failed")
            expectEqual(first.count, 2, "stack count wrong")
            ns.Inventory.Add(info, { count = 1 })
            expectEqual(ns.Inventory.Count(), 1, "same item should stack into one record")

            local capacity = ns.Inventory.Capacity()
            for index = 1, capacity + 5 do
                ns.Inventory.Add({
                    id = 1000 + index, name = "Widget " .. index, quality = 2, ilvl = 10,
                    classID = 15, subclassID = 0, category = "misc", value = 20,
                })
            end
            expect(ns.Inventory.Count() <= capacity, "inventory exceeded capacity")
            local record, reason = ns.Inventory.Add({
                id = 9999, name = "Overflow", quality = 1, ilvl = 1,
                classID = 15, subclassID = 0, category = "misc", value = 5,
            })
            expect(record == nil and reason == "storage full", "overflow was not rejected")
        end)
    end)

    -----------------------------------------------------------------------
    test("inventory value sort resolves each stack once and keeps the old order", function()
        withScratch(nil, function(scratch)
            local realValue = ns.Market.Value
            local calls = 0
            local expectedValues = {}
            local count, uniqueCount = 240, 200

            ns.Market.Value = function(record)
                calls = calls + 1
                return expectedValues[record] or 0
            end

            local ok, err = pcall(function()
                -- A stockroom this size makes the old comparator resolve market
                -- values thousands of times; one call per stack is the contract.
                for index = 1, uniqueCount do
                    local record = {
                        uid = index, id = 9000 + index,
                        name = string.format("Unique %03d", index),
                        category = "misc", count = 1,
                    }
                    expectedValues[record] = 1000 + index
                    scratch.inventory[index] = record
                end
                for offset = 1, count - uniqueCount do
                    local key = uniqueCount + offset
                    local record = {
                        uid = key, id = 9000 + key,
                        name = string.format("Tie %03d", offset),
                        category = "misc", count = 1,
                    }
                    expectedValues[record] = 900
                    scratch.inventory[key] = record
                end

                -- The reference comparator is the old rule: high value first,
                -- ties by name. It reads the stub values so calls stay measurable.
                local expected = {}
                for _, record in pairs(scratch.inventory) do expected[#expected + 1] = record end
                table.sort(expected, function(a, b)
                    if expectedValues[a] == expectedValues[b] then
                        return (a.name or "") < (b.name or "")
                    end
                    return expectedValues[a] > expectedValues[b]
                end)

                local function assertOrder(label, filter)
                    calls = 0
                    local listed, values = ns.Inventory.List(filter)
                    expectEqual(#listed, count, label .. " lost stacks")
                    expectEqual(calls, count, label .. " should call Market.Value once per stack")
                    expect(values ~= nil, label .. " did not return the resolved values")
                    expectEqual(values and values[listed[1]], expectedValues[listed[1]],
                        label .. " returned the wrong resolved value")
                    for position = 1, count do
                        expectEqual(listed[position].name, expected[position].name,
                            label .. " changed the order at position " .. position)
                    end
                    return listed
                end

                local listed = assertOrder("value", { sort = "value" })
                expectEqual(listed[1].name, "Unique 200", "highest value was not first")
                expectEqual(listed[uniqueCount].name, "Unique 001", "lowest unique value was not last")
                expectEqual(listed[uniqueCount + 1].name, "Tie 001", "first tied name is wrong")
                expectEqual(listed[count].name, "Tie 040", "last tied name is wrong")

                listed = assertOrder("default", nil)
                expectEqual(listed[1].name, "Unique 200", "the default sort did not use value order")
                expectEqual(listed[count].name, "Tie 040", "the default sort lost the name tie-break")

                listed = assertOrder("unknown", { sort = "bogus" })
                expectEqual(listed[1].name, "Unique 200", "an unknown sort did not fall back to value")
                expectEqual(listed[count].name, "Tie 040", "an unknown sort lost the name tie-break")
            end)

            ns.Market.Value = realValue
            if not ok then error(err, 0) end
        end)
    end)

    -----------------------------------------------------------------------
    test("performance telemetry keeps last and maximum timings", function()
        local P = ns.Perf
        P.Reset()
        P.RecordValue("probe", 12)
        P.RecordValue("probe", 7)
        local metric = P.Get("probe")
        expectEqual(metric.count, 2, "telemetry sample count")
        expectEqual(math.floor(metric.last + 0.5), 7, "telemetry last sample")
        expectEqual(math.floor(metric.max + 0.5), 12, "telemetry maximum")

        P.RecordValue("probe", 20)
        metric = P.Get("probe")
        expectEqual(metric.count, 3, "telemetry did not count the new sample")
        expectEqual(math.floor(metric.last + 0.5), 20, "telemetry last sample did not update")
        expectEqual(math.floor(metric.max + 0.5), 20, "telemetry maximum did not grow")

        P.RecordValue("probe", nil)
        expectEqual(P.Get("probe").count, 3, "an invalid sample changed the count")
        P.Reset()
        expect(P.Get("probe") == nil, "telemetry reset kept a metric")
    end)

    -----------------------------------------------------------------------
    test("market multipliers stay in bounds", function()
        withScratch(nil, function(scratch)
            ns.Market.StartEvent("war_effort")
            ns.Market.StartEvent("goblin_market_crash")
            for _, category in ipairs(ns.Data.Categories) do
                local multiplier = ns.Market.Multiplier(category.key)
                expect(multiplier >= 0.45 and multiplier <= 2.4,
                    "multiplier out of bounds for " .. category.key .. ": " .. tostring(multiplier))
            end
            local item = { category = "weapon", value = 1000, count = 1, quality = 4 }
            expect(ns.Market.Value(item) > 0, "market value must be positive")
        end)
    end)

    -----------------------------------------------------------------------
    test("arrival pace adjusts the interval and active countdown", function()
        withScratch(nil, function(scratch)
            scratch.settings.arrivalPace = nil
            local normal = ns.Shop.ArrivalInterval()
            local oldNormal = U.clamp((ns.Shop.TierInfo().arrival or 110) - (ns.Shop.Bonuses().arrival or 0), 8, 300)
            expectEqual(normal, oldNormal * 2, "Normal wait was not doubled")
            scratch.shop.nextArrival = 40
            ns.Shop.SetArrivalPace("Fast")
            expectEqual(ns.Shop.ArrivalInterval(), normal / 2, "Fast interval")
            expectEqual(scratch.shop.nextArrival, 20, "Fast countdown")
            ns.Shop.SetArrivalPace("Relaxed")
            expectEqual(ns.Shop.ArrivalInterval(), normal * 2, "Relaxed interval")
            expectEqual(scratch.shop.nextArrival, 80, "Relaxed countdown")
            ns.Shop.SetArrivalPace("Normal")
            expectEqual(scratch.shop.nextArrival, 40, "Normal countdown")
        end)
    end)

    -----------------------------------------------------------------------
    test("legacy arrival countdown is doubled only once", function()
        withScratch(nil, function(scratch)
            scratch.shop.nextArrival = 17
            scratch.shop.arrivalTimingVersion = nil
            expect(ns.DB.Import(ns.DB.Export(), true), "legacy backup failed to import")
            expectEqual(ns.DB.Get().shop.nextArrival, 34, "legacy countdown")
            expect(ns.DB.Import(ns.DB.Export(), true), "current backup failed to import")
            expectEqual(ns.DB.Get().shop.nextArrival, 34, "countdown doubled twice")
        end)
    end)

    -----------------------------------------------------------------------
    test("customers need stock and stay within budget", function()
        withScratch(nil, function(scratch)
            local customer = ns.Customers.TrySpawn()
            expect(customer == nil, "customer spawned with an empty shop")

            ns.Inventory.Add({
                id = 2589, name = "Linen Cloth", quality = 1, ilvl = 5,
                classID = 7, subclassID = 5, category = "cloth", value = 120,
            })
            local spawned, record = ns.Customers.TrySpawn()
            expect(spawned ~= nil, "customer failed to spawn with stock")
            expect(record ~= nil, "customer has no item")
            expect(spawned.maxPay <= spawned.budget, "customer's ceiling exceeds their budget")
            expect(spawned.offer > 0 and spawned.offer <= spawned.maxPay, "opening offer out of range")
            expectEqual(#ns.Customers.Waiting(), 1, "customer was not queued")
        end)
    end)

    -----------------------------------------------------------------------
    test("accepting an offer pays out exactly once", function()
        withScratch(nil, function(scratch)
            local info = {
                id = 2592, name = "Wool Cloth", quality = 1, ilvl = 15,
                classID = 7, subclassID = 5, category = "cloth", value = 300,
            }
            ns.Inventory.Add(info)
            ns.Customers.TrySpawn({ personality = "gullible" })
            expect(ns.Customers.StartNegotiation(1), "negotiation did not start")

            local startCredits = scratch.credits
            local offer = ns.Negotiation.Offer()
            -- completeSale also pays the daily request bonus when the item matches
            -- today's request, so the expected payout must include it.
            local request = ns.Shop.DailyRequest()
            local requestBonus = 0
            if request and not request.fulfilled and request.category == info.category then
                requestBonus = request.bonus or 0
            end
            local expected = math.max(1, math.floor(offer * (1 + requestBonus)))
            local ok = ns.Negotiation.Accept()
            expect(ok, "accept failed")
            expectEqual(scratch.credits, startCredits + expected, "credits did not match the accepted offer")
            expectEqual(ns.Inventory.Count(), 0, "sold item was not removed")
            expectEqual(scratch.stats.sales, 1, "sale was not counted")

            local second = ns.Customers.TrySpawn()
            expect(second == nil, "a customer spawned for an empty shop")
            expectEqual(scratch.stats.sales, 1, "a phantom sale was recorded")
        end)
    end)

    -----------------------------------------------------------------------
    test("counteroffers cannot mint money or duplicate stock", function()
        withScratch(nil, function(scratch)
            local totalEver = 0
            for round = 1, 40 do
                ns.Inventory.Add({
                    id = 3000 + round, name = "Test Blade " .. round, quality = 3, ilvl = 60,
                    classID = 2, subclassID = 7, category = "weapon", value = 900,
                })
                ns.Customers.TrySpawn({ personality = "trader" })
                if ns.Customers.StartNegotiation(1) then
                    local item = ns.Negotiation.Item()
                    local ceiling = item and ns.Market.Value(item) or 0
                    for _ = 1, 3 do
                        if not ns.Negotiation.Active() then break end
                        local counter = math.max(1, math.floor(ceiling * (0.7 + math.random() * 0.8)))
                        ns.Negotiation.Counter(counter)
                    end
                    if ns.Negotiation.Active() then ns.Negotiation.Reject() end
                end
                totalEver = totalEver + 1
            end
            expect(scratch.credits >= 0, "credits went negative")
            local stocked = 0
            for _ in pairs(scratch.inventory) do stocked = stocked + 1 end
            expect(stocked <= totalEver, "stock multiplied out of nowhere")
            expect(scratch.stats.sales <= totalEver, "more sales than items offered")
        end)
    end)

    -----------------------------------------------------------------------
    test("shop days charge expenses without going negative", function()
        withScratch(nil, function(scratch)
            scratch.credits = 10
            scratch.tier = 2
            ns.Shop.EndShopDay()
            expect(scratch.credits >= 0, "credits went negative after expenses")
            expect(scratch.stats.expenses > 0, "no expenses were recorded")
        end)
    end)

    -----------------------------------------------------------------------
    test("upgrades and employees apply their effects", function()
        withScratch(nil, function(scratch)
            scratch.credits = 100000
            scratch.tier = 3
            local before = ns.Inventory.Capacity()
            local ok = ns.Shop.BuyUpgrade("shelves")
            expect(ok, "could not buy an upgrade")
            expect(ns.Inventory.Capacity() == before + 6, "storage upgrade had no effect")

            local hired = ns.Staff.Hire("appraiser")
            expect(hired, "could not hire the appraiser")
            expect(ns.Staff.Level("appraiser") == 1, "employee level not set")
            expect(ns.Shop.Appraisal() > ns.Data.Tier(3).appraisal, "appraiser did not improve appraisal")
        end)
    end)

    -----------------------------------------------------------------------
    test("achievements unlock from lifetime stats", function()
        withScratch(nil, function(scratch)
            scratch.stats.sales = 100
            scratch.stats.counterSuccess = 50
            scratch.stats.bestMultiple = 2.4
            local unlocked = ns.Achievements.Check()
            expect(#unlocked >= 3, "expected several achievements to unlock")
            expect(scratch.achievements.best_i_can_do, "Best I Can Do did not unlock")
            expect(scratch.achievements.highway_robbery, "Highway Robbery did not unlock")
            local again = ns.Achievements.Check()
            expectEqual(#again, 0, "achievements unlocked twice")
        end)
    end)

    -----------------------------------------------------------------------
    test("encounters resolve and clear their pending state", function()
        withScratch(nil, function(scratch)
            ns.Inventory.Add({
                id = 4000, name = "Brass Compass", quality = 2, ilvl = 30,
                classID = 15, subclassID = 0, category = "misc", value = 200,
            })
            scratch.credits = 5000
            local event = ns.Encounters.Trigger("mystery_delivery")
            expect(event, "mystery delivery did not trigger")
            expect(ns.Encounters.Resolve("open"), "could not resolve the event")
            expect(scratch.shop.encounter == nil, "pending encounter was not cleared")
            expect(scratch.shop.encounterResult ~= nil, "no result was stored")
        end)
    end)

    -----------------------------------------------------------------------
    test("every encounter option resolves safely", function()
        local function fresh(fn)
            local real = ns.db
            ns.db = ns.DB.Scratch()
            ns.db.credits = 20000
            ns.db.tier = 4
            ns.Inventory.Add({
                id = 5000, name = "Test Relic", quality = 4, ilvl = 70,
                classID = 15, subclassID = 0, category = "misc", value = 1500,
            })
            local ok, err = pcall(fn, ns.db)
            ns.db = real
            if not ok then error(err, 0) end
        end

        for _, def in ipairs(ns.Data.Encounters) do
            local optionIds = {}
            fresh(function(scratch)
                local event = ns.Encounters.Trigger(def.key)
                if event then
                    for _, option in ipairs(event.options or {}) do
                        optionIds[#optionIds + 1] = option.id
                    end
                end
            end)
            for _, optionId in ipairs(optionIds) do
                fresh(function(scratch)
                    ns.Encounters.Trigger(def.key)
                    local ok, message = ns.Encounters.Resolve(optionId)
                    expect(ok, def.key .. "/" .. optionId .. ": " .. tostring(message))
                    expect(scratch.shop.encounter == nil, def.key .. " left a pending encounter")
                    expect(scratch.credits >= 0, def.key .. " drove credits negative")
                end)
            end
        end
    end)

    -----------------------------------------------------------------------
    test("every personality negotiates without errors", function()
        local real = ns.db
        for _, personality in ipairs(ns.Data.Personalities) do
            ns.db = ns.DB.Scratch()
            ns.db.tier = 5
            ns.Inventory.Add({
                id = 6000, name = "Trader's Test Piece", quality = 3, ilvl = 55,
                classID = 2, subclassID = 7, category = "weapon", value = 1200,
            })
            local ok, err = pcall(function()
                ns.Customers.TrySpawn({ personality = personality.key })
                expect(ns.Customers.StartNegotiation(1), "could not start with " .. personality.key)
                local customer = ns.Negotiation.Active()
                expect(customer ~= nil, "no active customer for " .. personality.key)
                ns.Negotiation.Appraise()
                ns.Negotiation.Counter(math.max(1, ns.Negotiation.Suggested("fair")))
                if ns.Negotiation.Active() then ns.Negotiation.Accept() end
            end)
            ns.db = real
            if not ok then error(personality.key .. ": " .. tostring(err), 0) end
        end
        expect(ns.db.credits >= 0, "personality loop left a negative balance")
    end)

    -----------------------------------------------------------------------
    test("backup import restores progress", function()
        local encoded
        withScratch(function(scratch)
            scratch.credits = 4321
            scratch.tier = 2
            scratch.stats.sales = 12
        end, function(scratch)
            encoded = ns.DB.Export()
        end)
        _G.__encodedBackup = encoded
        withScratch(nil, function(scratch)
            local ok, err = ns.DB.Import(encoded)
            expect(ok, "import failed: " .. tostring(err))
            expectEqual(ns.DB.Get().credits, 4321, "credits not restored")
            expectEqual(ns.DB.Get().stats.sales, 12, "stats not restored")
            expectEqual(ns.DB.Get().tier, 2, "tier not restored")
        end)
    end)

    -----------------------------------------------------------------------
    test("rolling backups keep three exact snapshots without granting credits or stock", function()
        withScratch(nil, function(scratch)
            local store = ns.Backups.NewStore()
            ns.Inventory.Add({
                id = 8101, name = "Backup Test A", quality = 2, ilvl = 10,
                classID = 15, subclassID = 0, category = "misc", value = 50,
            })
            local items = ns.Inventory.Count()
            for index = 1, 4 do
                scratch.credits = 1000 + index
                local snapshot, err = ns.Backups.Capture("manual", store)
                expect(snapshot, "capture failed: " .. tostring(err))
                expectEqual(scratch.credits, 1000 + index, "capture changed credits")
                expectEqual(ns.Inventory.Count(), items, "capture changed stock")
            end
            local slots = ns.Backups.Slots(store)
            expectEqual(#slots, 3, "rolling store should keep three snapshots")
            expectEqual(slots[1].credits, 1004, "newest snapshot missing")
            expectEqual(slots[3].credits, 1002, "oldest snapshot was not evicted")
        end)
    end)

    -----------------------------------------------------------------------
    test("a confirmed restore is exact and keeps a pre-restore backup", function()
        withScratch(nil, function(scratch)
            local store = ns.Backups.NewStore()
            ns.Inventory.Add({
                id = 8102, name = "Backup Test B", quality = 2, ilvl = 10,
                classID = 15, subclassID = 0, category = "misc", value = 50,
            })
            scratch.credits = 700
            local beforeItems = ns.Inventory.Count()
            local snapshot = ns.Backups.Capture("manual", store)
            expect(snapshot, "capture failed")

            scratch.credits = 900
            ns.Inventory.Add({
                id = 8103, name = "Backup Test C", quality = 2, ilvl = 10,
                classID = 15, subclassID = 0, category = "misc", value = 50,
            })
            local changedItems = ns.Inventory.Count()

            local blocked = ns.Backups.Restore(1, false, store)
            expect(not blocked, "restore ran without confirmation")
            expectEqual(ns.DB.Get().credits, 900, "unconfirmed restore changed credits")
            expectEqual(ns.Inventory.Count(), changedItems, "unconfirmed restore changed stock")
            expectEqual(#ns.Backups.Slots(store), 1, "unconfirmed restore created a backup")

            local ok, err = ns.Backups.Restore(1, true, store)
            expect(ok, "confirmed restore failed: " .. tostring(err))
            expectEqual(ns.DB.Get().credits, 700, "restore did not return exact credits")
            expectEqual(ns.Inventory.Count(), beforeItems, "restore did not return exact stock")

            local slots = ns.Backups.Slots(store)
            expectEqual(#slots, 2, "pre-restore backup was not captured")
            expectEqual(slots[1].reason, "pre-restore", "newest slot is not the safety backup")
            expectEqual(slots[1].credits, 900, "pre-restore backup has the wrong credits")
            expectEqual(slots[1].items, changedItems, "pre-restore backup has the wrong stock")
        end)
    end)

    -----------------------------------------------------------------------
    test("a failed restore leaves the current shop untouched", function()
        withScratch(nil, function(scratch)
            local store = ns.Backups.NewStore()
            scratch.credits = 321
            ns.Inventory.Add({
                id = 8104, name = "Backup Test D", quality = 2, ilvl = 10,
                classID = 15, subclassID = 0, category = "misc", value = 50,
            })
            expect(ns.Backups.Capture("manual", store), "capture failed")
            store.slots[1].text = "not a backup"
            scratch.credits = 654

            local ok = ns.Backups.Restore(1, true, store)
            expect(not ok, "corrupt backup was accepted")
            expectEqual(ns.DB.Get().credits, 654, "failed restore changed credits")
            expectEqual(ns.Inventory.Count(), 1, "failed restore changed stock")
            local slots = ns.Backups.Slots(store)
            expectEqual(#slots, 2, "failed restore did not keep a safety snapshot")
            expectEqual(slots[1].reason, "pre-restore", "safety snapshot missing")
            expectEqual(slots[1].credits, 654, "safety snapshot has the wrong credits")
        end)
    end)

    -----------------------------------------------------------------------
    test("starter crate grants stock without granting credits", function()
        withScratch(nil, function(scratch)
            local startingCredits = scratch.credits
            local granted = ns.Wholesaler.GrantStarter()
            expect(granted, "starter crate was not granted to an empty shop")
            expectEqual(ns.Inventory.Count(), 2, "starter crate should add two stacks")
            expectEqual(scratch.credits, startingCredits, "starter crate created credits")
            expect(scratch.settings.starterGranted, "starter crate was not marked as granted")

            local again = ns.Wholesaler.GrantStarter()
            expect(not again, "starter crate was granted twice")
            expectEqual(ns.Inventory.Count(), 2, "second starter crate changed stock")
        end)
    end)

    -----------------------------------------------------------------------
    test("wholesaler lots cost credits and become stock exactly once", function()
        withScratch(nil, function(scratch)
            scratch.credits = 5000
            local lots = ns.Wholesaler.Restock()
            expectEqual(#lots, 3, "expected three wholesale lots")
            local lot = lots[1]
            expect(lot.cost > 0, "lot has no price")
            expect(lot.retail > lot.cost, "lot has no plausible retail margin")

            local beforeCredits = scratch.credits
            local beforeStock = ns.Inventory.Count()
            local ok, record = ns.Wholesaler.Buy(1)
            expect(ok, "could not buy a wholesale lot")
            expect(record and record.count == lot.count, "lot contents were not stocked")
            expectEqual(scratch.credits, beforeCredits - lot.cost, "lot did not deduct its exact cost")
            expectEqual(ns.Inventory.Count(), beforeStock + 1, "lot did not add exactly one stock record")
            expect(lot.bought, "lot was not marked sold")
            expectEqual(scratch.stats.wholesaleBought, 1, "wholesale purchase was not counted")
            expectEqual(scratch.stats.wholesaleSpent, lot.cost, "wholesale spend was not counted")

            local again = ns.Wholesaler.Buy(1)
            expect(not again, "the same lot could be bought twice")
            expectEqual(scratch.credits, beforeCredits - lot.cost, "a failed second purchase changed credits")

            local restocks = scratch.shop.wholesale.restocks
            local creditsBeforeRestock = scratch.credits
            scratch.shop.wholesale.nextRestock = 1
            ns.Wholesaler.Tick(2)
            expectEqual(scratch.shop.wholesale.restocks, restocks + 1, "restock timer did not roll new lots")
            expectEqual(#ns.Wholesaler.Lots(), 3, "restock did not produce three lots")
            expectEqual(scratch.credits, creditsBeforeRestock, "restocking created credits")
        end)
    end)

    -----------------------------------------------------------------------
    test("salesperson auto-sells queued customers and consumes stock", function()
        withScratch(function(scratch)
            scratch.tier = 2
            scratch.employees.salesperson = 1
            scratch.credits = 50
            scratch.shop.nextArrival = 999
            scratch.stats.autoSales = 0
            scratch.shop.request = {
                day = U.today(), category = "weapon", label = "Weapons",
                bonus = 0.2, fulfilled = false,
            }
            ns.Inventory.Add({
                id = 7100, name = "Auto Sale Test Relic", quality = 2, ilvl = 40,
                classID = 15, subclassID = 0, category = "misc", value = 600,
            })
            local spawned = ns.Customers.TrySpawn({ personality = "gambler" })
            expect(spawned, "could not queue a customer for the salesperson")
        end, function(scratch)
            local record = ns.Inventory.RandomRecord()
            local market = ns.Market.Value(record)
            local beforeCredits = scratch.credits

            ns.Customers.Tick(13)

            expectEqual(scratch.stats.autoSales, 1, "salesperson did not close a queued sale")
            expect(#ns.Customers.Waiting() == 0, "auto-sold customer stayed in the queue")
            expect(ns.Inventory.Count() == 0, "auto-sale did not consume the stock")
            expect(scratch.credits > beforeCredits, "auto-sale did not pay credits")
            expect(scratch.stats.autoRevenue == scratch.credits - beforeCredits,
                "auto-sale revenue did not match the credits paid")
            expect(scratch.credits - beforeCredits <= math.floor(market * 0.8) + 1,
                "auto-sale paid above its discounted market price")

            local after = ns.Customers.Tick(13)
            expectEqual(scratch.stats.autoSales, 1, "salesperson sold without a customer")
            expect(after == nil, "a customer appeared with no stock")
        end)
    end)

    -----------------------------------------------------------------------
    test("questing auto-sell pays a third without a salesperson", function()
        withScratch(nil, function(scratch)
            scratch.settings.autoSell = false
            scratch.shop.nextArrival = 999
            scratch.shop.request = {
                day = U.today(), category = "cloth", label = "Cloth",
                bonus = 0.2, fulfilled = false,
            }
            ns.Inventory.Add({ id = 2589, name = "Linen Cloth", category = "cloth", value = 800 })
            local customer = ns.Customers.TrySpawn()
            expect(customer, "customer failed to queue")
            customer.maxPay = 300
            local credits = scratch.credits

            ns.Customers.Tick(60)
            expectEqual(scratch.credits, credits, "quest sale ran with the toggle off")
            expectEqual(#ns.Customers.Waiting(), 1, "customer disappeared before enabling questing")
            scratch.settings.questAutoSell = true
            ns.Customers.Tick(60)

            expectEqual(scratch.credits - credits, 120, "quest sale price or daily bonus")
            expectEqual(scratch.stats.autoSales, 1, "quest sale did not record an automatic sale")
            expectEqual(scratch.stats.autoRevenue, 120, "quest sale did not record revenue")
            expectEqual(ns.Inventory.Count(), 0, "quest sale did not consume stock")
            expectEqual(#ns.Customers.Waiting(), 0, "quest sale did not serve the queued customer")
            ns.Customers.Tick(60)
            expectEqual(scratch.credits - credits, 120, "quest sale created credits without stock")
        end)
    end)

    -----------------------------------------------------------------------
    test("every sale reports the exact credits it actually added", function()
        local cases = {
            { name = "accept", method = "accept" },
            { name = "counter", method = "counter" },
            { name = "salesperson", method = "autosale" },
            { name = "questing", method = "questsale" },
        }
        for _, case in ipairs(cases) do
            withScratch(nil, function(scratch)
                local record = ns.Inventory.Add({
                    id = 2589, name = "Delta Cloth", category = "cloth", value = 200,
                })
                expect(record, case.name .. ": no stock")
                local customer = ns.Customers.TrySpawn({ personality = "gullible" })
                expect(customer, case.name .. ": no customer")
                local before = scratch.credits
                local ok, price
                if case.method == "accept" then
                    expect(ns.Customers.StartNegotiation(1), "accept: no negotiation")
                    local accepted, result = ns.Negotiation.Accept()
                    ok, price = accepted, result and result.price
                elseif case.method == "counter" then
                    expect(ns.Customers.StartNegotiation(1), "counter: no negotiation")
                    local original = ns.Util.chance
                    ns.Util.chance = function() return true end
                    local countered, result = ns.Negotiation.Counter(1)
                    ns.Util.chance = original
                    ok, price = countered, result and result.price
                else
                    local sold, soldPrice = ns.Negotiation.AutoSell(
                        customer, 0.76, case.method == "questsale")
                    ok, price = sold, soldPrice
                end
                expect(ok, case.name .. ": sale failed")
                expectEqual(price, scratch.credits - before,
                    case.name .. ": reported price differs from credits added")
            end)
        end
    end)

    test("saved customers without an offer or ceiling are dropped, not shown as 0 gc", function()
        withScratch(nil, function(scratch)
            local record = ns.Inventory.Add({
                id = 2589, name = "Stale Cloth", category = "cloth", value = 100,
            })
            expect(record, "no stock for the stale customer")

            scratch.shop.current = {
                itemUid = record.uid, name = "Stale buyer",
                maxPay = 100, patience = 3, patienceMax = 6,
            }
            local clean = ns.DB.Normalize(scratch)
            expectEqual(clean.shop.current, nil, "customer without an offer survived")

            scratch.shop.current = {
                itemUid = record.uid, name = "Bad ceiling",
                offer = 100, maxPay = 50, patience = 3, patienceMax = 6,
            }
            clean = ns.DB.Normalize(scratch)
            expectEqual(clean.shop.current, nil, "customer with a ceiling below their offer survived")

            scratch.shop.current = {
                itemUid = record.uid, name = "Good buyer",
                offer = 50, maxPay = 100, patience = 3, patienceMax = 6,
            }
            scratch.shop.waiting = {
                { itemUid = record.uid, name = "Ghost buyer" },
                { itemUid = record.uid, name = "Queued buyer", offer = 10, maxPay = 20,
                  patience = 1, patienceMax = 2 },
            }
            clean = ns.DB.Normalize(scratch)
            expect(clean.shop.current and clean.shop.current.offer == 50, "valid customer was dropped")
            expectEqual(#clean.shop.waiting, 1, "invalid waiting customers survived")
            expectEqual(clean.shop.waiting[1].name, "Queued buyer", "wrong waiting customer survived")
        end)
    end)

    -----------------------------------------------------------------------
    test("throughput reports only recorded sales", function()
        withScratch(nil, function(scratch)
            ns.Throughput.Reset()
            local credits, customers = ns.Throughput.Rates()
            expectEqual(credits, 0, "empty throughput should be zero")
            expectEqual(customers, 0, "empty customer throughput should be zero")

            ns.Throughput.RecordSale(120)
            ns.Throughput.Tick(30)
            credits, customers = ns.Throughput.Rates()
            expect(math.abs(credits - 240) < 1, "credits per minute were wrong: " .. tostring(credits))
            expect(math.abs(customers - 2) < 0.01, "customer rate was wrong: " .. tostring(customers))
        end)
    end)

    -----------------------------------------------------------------------
    test("macro journal restores a run and rejects corruption", function()
        -- Macro-store fixtures exist only in the headless harness. Never touch
        -- or clear a real player's macros from /gps test.
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        local original = ns.DB.Scratch()
        original.settings.macroJournal = true
        original.credits = 4321
        original.tier = 2
        original.stats.sales = 11
        original.campaign.payments = 2
        original.campaign.paid = 7500
        original.museum.donated.weapon = { name = "Journal Blade" }
        original.regular.visits = 1
        original.regular.unlocked = true
        ns.db = original
        -- A save only runs once the journal state is known, exactly as after login.
        ns.Journal.TryLoad()

        local ok, status = ns.Journal.SaveNow()
        expect(ok, "journal save failed: " .. tostring(status))
        expect(status.chunks > 0 and status.chunks <= 24, "journal used an invalid chunk count")
        for index = 1, status.chunks do
            expect(MACRO_STORE[index] and #MACRO_STORE[index].body <= 255,
                "journal macro body exceeded the game limit")
        end

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        local loaded = ns.Journal.TryLoad()
        expect(loaded, "journal did not load: " .. tostring(ns.Journal.status.error))
        expectEqual(ns.DB.Get().credits, 4321, "journal lost credits")
        expectEqual(ns.DB.Get().campaign.payments, 2, "journal lost campaign progress")
        expectEqual(ns.DB.Get().museum.donated.weapon.name, "Journal Blade", "journal lost museum progress")
        expectEqual(ns.DB.Get().stats.sales, 11, "journal lost sales")
        expectEqual(#ns.DB.Get().history, 0, "journal should omit the verbose ledger")

        local corrupt = MACRO_STORE[1].body
        MACRO_STORE[1].body = corrupt:sub(1, #corrupt - 1) .. (corrupt:sub(-1) == "A" and "B" or "A")
        ns.db = ns.DB.Scratch()
        ns.db.settings.macroJournal = true
        local corrupted = ns.Journal.TryLoad()
        expect(not corrupted, "corrupt journal was accepted")
        expect(ns.Journal.status.error ~= nil, "corrupt journal did not report an error")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("login auto-load is bounded and settles", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        local realNow = ns.Util.now

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.settings.autoLoadJournal = true
        ns.db = db

        -- An empty macro list must not settle the gate before the last read: the
        -- list may still be arriving, and a save there would overwrite a real run.
        ns.Journal.status.loaded = false
        expect(ns.Journal.AutoLoad(), "auto-load did not arm")
        expect(ns.Journal.AutoPending(), "the login load was not pending")
        expect(not ns.Journal.status.loaded, "arming auto-load settled the gate early")

        -- The login summary waits on this: it must run once, after the load.
        local summaries = 0
        ns.Journal.AfterSettle(function() summaries = summaries + 1 end)

        local clock = realNow()
        ns.Util.now = function() return clock end
        local reads = 0
        for _ = 1, 12 do
            clock = clock + 60
            ns.Journal.Tick()
            if ns.Journal.AutoPending() then reads = reads + 1 end
        end
        ns.Util.now = realNow

        expect(not ns.Journal.AutoPending(), "auto-load kept retrying past its cap")
        expect(reads < 4, "auto-load spent more attempts than the cap allows")
        expect(ns.Journal.status.loaded, "the last auto-load attempt did not settle")
        expectEqual(ns.Journal.status.loadedBy, "login", "auto-load did not record its path")
        expectEqual(summaries, 1, "the login summary did not run exactly once after the load")

        -- Off in Settings means the manual button is the only way in again.
        db.settings.autoLoadJournal = false
        ns.Journal.status.loaded = false
        expect(not ns.Journal.AutoLoad(), "auto-load armed with the setting off")
        expect(not ns.Journal.AutoPending(), "a disabled auto-load was left pending")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("journal keeps the last good save when a write fails halfway", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local function macroCount()
            local count = 0
            for _ in pairs(MACRO_STORE) do count = count + 1 end
            return count
        end

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 1111
        db.tier = 2
        db.stats.sales = 3
        ns.db = db
        ns.Journal.TryLoad()
        expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))

        local first = ns.Journal.status.generation
        expect(first == "A" or first == "B", "a save did not report its generation")
        expect(ns.Journal.status.chunks > 1, "the test needs a multi-chunk save")
        local previousChunks = ns.Journal.status.chunks
        local previousBodies = {}
        for index = 1, previousChunks do
            local name = string.format("GPS%s%02d", first, index)
            local macroIndex = ns.Compat.MacroIndexByName(name)
            local _, body = ns.Compat.MacroInfo(macroIndex)
            previousBodies[index] = body
        end

        -- Progress that must never replace the good save if writing fails.
        db.credits = 9999
        db.stats.sales = 99

        local originalCreate, originalEdit = ns.Compat.CreateMacro, ns.Compat.EditMacro
        local writes = 0
        local function refuse()
            writes = writes + 1
            return writes >= 2
        end
        ns.Compat.CreateMacro = function(name, icon, body)
            if refuse() then return nil end
            return originalCreate(name, icon, body)
        end
        ns.Compat.EditMacro = function(index, name, icon, body)
            if refuse() then return false end
            return originalEdit(index, name, icon, body)
        end

        local ok = ns.Journal.SaveNow()
        ns.Compat.CreateMacro, ns.Compat.EditMacro = originalCreate, originalEdit

        expect(not ok, "a save whose writes fail must not report success")
        expect(ns.Journal.status.error ~= nil, "the failed save did not record an error")
        expect(ns.Journal.status.errorKind == "save", "a failed write must be tagged as a save error")
        expectEqual(ns.Journal.status.generation, first, "a failed save changed the current generation")
        for index = 1, previousChunks do
            local name = string.format("GPS%s%02d", first, index)
            local macroIndex = ns.Compat.MacroIndexByName(name)
            local _, body = ns.Compat.MacroInfo(macroIndex)
            expectEqual(body, previousBodies[index],
                "an interrupted save changed previous generation chunk " .. index)
        end

        -- A half-written generation has to lose to the previous committed one.
        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "the last good save did not load after a failed write: " ..
            tostring(ns.Journal.status.error))
        expectEqual(ns.DB.Get().credits, 1111, "a half-written save replaced the last good one")
        expectEqual(ns.DB.Get().stats.sales, 3, "a half-written save lost stats")

        -- The next save must still work, switch generation and clean up.
        local recovered = ns.DB.Get()
        recovered.credits = 2222
        recovered.stats.sales = 7
        ns.db = recovered
        expect(ns.Journal.SaveNow(), "recovery save failed: " .. tostring(ns.Journal.status.error))
        expect(ns.Journal.status.generation ~= first, "the recovery save reused the failed generation")
        expect(macroCount() <= 12, "more than one generation was left in the macro list: " .. macroCount())

        local again = ns.DB.Scratch()
        again.settings.macroJournal = true
        ns.db = again
        expect(ns.Journal.TryLoad(), "the recovered save did not load")
        expectEqual(ns.DB.Get().credits, 2222, "the recovered save did not restore")
        expectEqual(ns.DB.Get().stats.sales, 7, "the recovered save lost stats")

        -- Failing the last write (the commit header) is just as harmless: the
        -- payload is on disk but uncommitted, so it must still lose.
        local committed = ns.Journal.status.generation
        local writesInSave = ns.Journal.status.chunks
        ns.DB.Get().credits = 3333
        local calls = 0
        ns.Compat.CreateMacro = function(name, icon, body)
            calls = calls + 1
            if calls > writesInSave then return nil end
            return originalCreate(name, icon, body)
        end
        ns.Compat.EditMacro = function(index, name, icon, body)
            calls = calls + 1
            if calls > writesInSave then return false end
            return originalEdit(index, name, icon, body)
        end
        expect(not ns.Journal.SaveNow(), "a save that cannot commit must not report success")
        ns.Compat.CreateMacro, ns.Compat.EditMacro = originalCreate, originalEdit
        expectEqual(ns.Journal.status.generation, committed, "a failed commit changed the generation")

        local check = ns.DB.Scratch()
        check.settings.macroJournal = true
        ns.db = check
        expect(ns.Journal.TryLoad(), "the previous save did not load after a failed commit")
        expectEqual(ns.DB.Get().credits, 2222, "a failed commit destroyed the previous save")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    -- These four tests fill the client macro list on purpose. Each one cleans up
    -- through pcall so a failure cannot leave the list full and cap the tests
    -- that follow, which would hide the real cause behind five cascade failures.
    test("a save at the macro cap rewrites the committed generation", function()
        if type(__clearMacros) ~= "function" or type(__setMacroCap) ~= "function" then return end
        __clearMacros()
        __setMacroCap(18)
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local function journalMacros()
            local count = 0
            for _, macro in pairs(MACRO_STORE) do
                if type(macro.name) == "string" and macro.name:match("^GPS[ABJ]%d%d$") then
                    count = count + 1
                end
            end
            return count
        end

        local ok, err = pcall(function()
            local db = ns.DB.Scratch()
            db.settings.macroJournal = true
            db.credits = 700
            db.tier = 2
            db.stats.sales = 4
            ns.db = db
            ns.Journal.TryLoad()
            expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))
            local chunks = ns.Journal.status.chunks
            expect(chunks > 1, "the test needs a multi-chunk save")

            -- A player whose macro list is already full: every slot the journal
            -- does not own is taken, so a new chunk name cannot be created.
            for index = 1, 18 - chunks do
                CreateMacro("PLAYERSLOT" .. index, 134400, "/say goblin " .. index)
            end
            expectEqual(ns.Compat.MacroCount(), 18, "the macro list is not at its cap")

            db.credits = 4242
            db.stats.sales = 11
            expect(ns.Journal.SaveNow(), "a save at the macro cap failed: " ..
                tostring(ns.Journal.status.error))
            expect(ns.Journal.status.error == nil, "a save at the macro cap reported an error")
            expect(journalMacros() <= chunks,
                "a save at the macro cap spent slots it did not have: " .. journalMacros())

            local loaded = ns.DB.Scratch()
            loaded.settings.macroJournal = true
            ns.db = loaded
            expect(ns.Journal.TryLoad(), "the save made at the macro cap did not load: " ..
                tostring(ns.Journal.status.error))
            expectEqual(ns.DB.Get().credits, 4242, "a save at the macro cap lost credits")
            expectEqual(ns.DB.Get().stats.sales, 11, "a save at the macro cap lost sales")
        end)

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __setMacroCap(36)
        __clearMacros()
        if not ok then error(err, 0) end
    end)

    -----------------------------------------------------------------------
    test("an interrupted generation on a full list does not block the next save", function()
        if type(__clearMacros) ~= "function" or type(__setMacroCap) ~= "function" then return end
        __clearMacros()
        __setMacroCap(24)
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local function journalMacros()
            local count = 0
            for _, macro in pairs(MACRO_STORE) do
                if type(macro.name) == "string" and macro.name:match("^GPS[ABJ]%d%d$") then
                    count = count + 1
                end
            end
            return count
        end

        local ok, err = pcall(function()
            local db = ns.DB.Scratch()
            db.settings.macroJournal = true
            db.credits = 500
            db.tier = 1
            ns.db = db
            ns.Journal.TryLoad()
            expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))
            local chunks = ns.Journal.status.chunks
            local committed = ns.Journal.status.generation
            local other = committed == "A" and "B" or "A"

            -- Exactly what an interrupted save leaves behind: the pending header
            -- and one payload chunk of the other generation, uncommitted.
            CreateMacro(string.format("GPS%s01", other), 134400,
                string.format("--GPSJ2:%s:1:01:%02d:1234:p:AAAA", other, chunks))
            CreateMacro(string.format("GPS%s02", other), 134400,
                string.format("--GPSJ2:%s:1:02:%02d:1234:c:BBBB", other, chunks))
            for index = 1, 24 - chunks - 2 do
                CreateMacro("PLAYERSLOT" .. index, 134400, "/say hi " .. index)
            end
            expectEqual(ns.Compat.MacroCount(), 24, "the macro list is not at its cap")

            db.credits = 888
            expect(ns.Journal.SaveNow(), "a save after a partial write failed: " ..
                tostring(ns.Journal.status.error))
            expect(journalMacros() <= chunks,
                "the partial generation was left on the list: " .. journalMacros())

            local loaded = ns.DB.Scratch()
            loaded.settings.macroJournal = true
            ns.db = loaded
            expect(ns.Journal.TryLoad(), "the recovered save did not load: " ..
                tostring(ns.Journal.status.error))
            expectEqual(ns.DB.Get().credits, 888, "the recovered save did not restore progress")
        end)

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __setMacroCap(36)
        __clearMacros()
        if not ok then error(err, 0) end
    end)

    -----------------------------------------------------------------------
    test("a player macro on a journal name does not stop every save", function()
        if type(__clearMacros) ~= "function" or type(__setMacroCap) ~= "function" then return end
        __clearMacros()
        __setMacroCap(36)
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local ok, err = pcall(function()
            local db = ns.DB.Scratch()
            db.settings.macroJournal = true
            db.credits = 600
            db.tier = 3
            ns.db = db
            ns.Journal.TryLoad()
            expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))
            local committed = ns.Journal.status.generation
            local other = committed == "A" and "B" or "A"

            -- The player happens to own a macro called GPS<other>01. That name is
            -- not the journal's to touch, so the save has to use the generation it
            -- already owns instead of giving up for the character's life.
            CreateMacro(string.format("GPS%s01", other), 134400, "/say this one is mine")
            db.credits = 1350
            expect(ns.Journal.SaveNow(), "a name collision blocked the save: " ..
                tostring(ns.Journal.status.error))
            local owned = ns.Compat.MacroIndexByName(string.format("GPS%s01", other))
            local _, ownedBody = ns.Compat.MacroInfo(owned)
            expectEqual(ownedBody, "/say this one is mine", "the save overwrote a player macro")

            local loaded = ns.DB.Scratch()
            loaded.settings.macroJournal = true
            ns.db = loaded
            expect(ns.Journal.TryLoad(), "the save after a collision did not load: " ..
                tostring(ns.Journal.status.error))
            expectEqual(ns.DB.Get().credits, 1350, "the save after a collision lost progress")
        end)

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __setMacroCap(36)
        __clearMacros()
        if not ok then error(err, 0) end
    end)

    -----------------------------------------------------------------------
    test("a snapshot too large for the journal still saves the economy", function()
        if type(__clearMacros) ~= "function" or type(__setMacroCap) ~= "function" then return end
        __clearMacros()
        __setMacroCap(36)
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local ok, err = pcall(function()
            local db = ns.DB.Scratch()
            db.settings.macroJournal = true
            db.credits = 900
            db.tier = 2
            db.stats.sales = 6
            ns.db = db
            ns.Journal.TryLoad()
            expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))

            -- A museum filled far past what twelve macro bodies can hold. The
            -- stock is already dropped by the trim, so only the optional blocks
            -- can give way.
            for index = 1, 400 do
                db.museum.donated["stress" .. index] = { name = "Stress Artifact Number " .. index }
            end
            db.credits = 2600
            db.stats.sales = 19
            expect(ns.Journal.SaveNow(), "an oversized snapshot failed to save: " ..
                tostring(ns.Journal.status.error))

            local loaded = ns.DB.Scratch()
            loaded.settings.macroJournal = true
            ns.db = loaded
            expect(ns.Journal.TryLoad(), "the degraded save did not load: " ..
                tostring(ns.Journal.status.error))
            expectEqual(ns.DB.Get().credits, 2600, "the degraded save lost credits")
            expectEqual(ns.DB.Get().stats.sales, 19, "the degraded save lost sales")
        end)

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __setMacroCap(36)
        __clearMacros()
        if not ok then error(err, 0) end
    end)

    -----------------------------------------------------------------------
    test("journal still reads a save written before 1.6.4", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 6789
        db.stats.sales = 5
        ns.db = db
        ns.Journal.TryLoad()
        expect(ns.Journal.SaveNow(), "could not seed a save")

        -- Rewrite the committed generation as the 1.6.3 single-generation format.
        local bodies = {}
        for _, macro in pairs(MACRO_STORE) do
            local generation, counter, index, total, stamp, state, data =
                macro.body:match("^%-%-GPSJ2:([AB]):(%d+):(%d+):(%d+):(%d+):([cp]):(.*)$")
            if generation then
                bodies[tonumber(index)] = { total = tonumber(total), stamp = tonumber(stamp), data = data }
            end
        end
        expect(next(bodies) ~= nil, "nothing was written to migrate")
        __clearMacros()
        for index, chunk in pairs(bodies) do
            MACRO_STORE[index] = {
                name = string.format("GPSJ%02d", index),
                icon = 134400,
                body = string.format("--GPSJ1:%.0f:%.0f:%.0f:%s", index, chunk.total, chunk.stamp, chunk.data),
            }
        end

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "a pre-1.6.4 journal did not load: " ..
            tostring(ns.Journal.status.error))
        expectEqual(ns.DB.Get().credits, 6789, "the old journal lost credits")
        expectEqual(ns.DB.Get().stats.sales, 5, "the old journal lost stats")

        -- The next save moves to a generation and retires the old chunks.
        expect(ns.Journal.SaveNow(), "the save after an upgrade failed: " .. tostring(ns.Journal.status.error))
        local legacyLeft = 0
        for _, macro in pairs(MACRO_STORE) do
            if type(macro.name) == "string" and macro.name:sub(1, 4) == "GPSJ" then
                legacyLeft = legacyLeft + 1
            end
        end
        expectEqual(legacyLeft, 0, "pre-1.6.4 chunks were left behind after the upgrade save")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("SavedVariables handed over late are adopted, not overwritten", function()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        -- What a session looks like before the client hands over its table.
        local session = ns.DB.Scratch()
        ns.db = session

        local stored = ns.DB.Scratch()
        -- Scratch() flags the module; this test needs the live adoption path.
        ns.DB.scratch = false
        stored.credits = 9001
        stored.stats.sales = 42
        stored.settings.welcomeVersion = ns.VERSION
        stored.savedAt = 12345
        _G.GoblinPawnStarsDB = stored

        expect(ns.DB.Sync(), "a late SavedVariables table was not adopted")
        expectEqual(ns.DB.Get().credits, 9001, "late SavedVariables were ignored")
        expectEqual(ns.DB.Get().stats.sales, 42, "late SavedVariables lost stats")
        expectEqual(ns.DB.Get().settings.welcomeVersion, ns.VERSION,
            "the seen-splash flag did not survive")

        ns.DB.Save(true)
        expectEqual(_G.GoblinPawnStarsDB.credits, 9001,
            "a save wrote defaults over the table the client handed over")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
    end)

    -----------------------------------------------------------------------
    test("a save never overwrites a journal the session could not read", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 777
        db.stats.sales = 5
        ns.db = db
        expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))

        -- New session whose macro list is not answering yet. The first autosave
        -- must refuse instead of writing fresh defaults over that save.
        local session = ns.DB.Scratch()
        session.settings.macroJournal = true
        ns.db = session
        local originalCount = ns.Compat.MacroCount
        ns.Compat.MacroCount = function() return nil end
        ns.Journal.TryLoad()
        local ok = ns.Journal.SaveNow()
        ns.Compat.MacroCount = originalCount
        expect(not ok, "a save replaced a journal the session could not read")
        expect(ns.Journal.status.error ~= nil, "the refused save reported no error")

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "the last good journal was lost: " ..
            tostring(ns.Journal.status.error))
        expectEqual(ns.DB.Get().credits, 777, "the refused save destroyed the last good journal")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("a landed macro write counts even without a return value", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 432
        db.stats.sales = 2
        ns.db = db

        local originalCreate = ns.Compat.CreateMacro
        ns.Compat.CreateMacro = function(name, icon, body)
            originalCreate(name, icon, body)
            return nil
        end
        local ok, status = ns.Journal.SaveNow()
        ns.Compat.CreateMacro = originalCreate
        expect(ok, "a write that landed was reported as a failure: " .. tostring(status))

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "the save could not be read back: " ..
            tostring(ns.Journal.status.error))
        expectEqual(ns.DB.Get().credits, 432, "the save lost credits")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("journal keeps a normal shop and the seen-splash flag", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.settings.welcomeVersion = "1.6.2"
        db.settings.tourDone = true
        db.credits = 777
        db.tier = 2
        db.stats.sales = 12
        for index = 1, 20 do
            db.inventory[index] = {
                uid = index, id = 1000 + index, name = "Journal Shop " .. index,
                icon = "Interface\\Icons\\INV_Misc_Coin_01", quality = 2, ilvl = 20,
                classID = 15, subclassID = 0, category = "misc",
                value = 20 + index, count = 1, acquired = 1, source = "loot",
            }
        end
        ns.db = db

        local ok, status = ns.Journal.SaveNow()
        expect(ok, "normal shop journal save failed: " .. tostring(status))
        expect(not status.trimmed, "a normal shop should not need trimming")

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "normal shop journal did not load")
        expectEqual(ns.DB.Get().credits, 777, "normal shop lost credits")
        expectEqual(ns.DB.Get().settings.welcomeVersion, "1.6.2",
            "the splash flag did not survive a login")
        expectEqual(ns.Inventory.Count(), 20, "normal shop lost stock")

        -- Values that differ from the defaults must survive compaction even when
        -- they are falsy or zero.
        local edge = ns.DB.Scratch()
        edge.settings.macroJournal = true
        edge.settings.showWelcome = false
        edge.credits = 0
        ns.db = edge
        expect(ns.Journal.SaveNow(), "edge-case journal save failed")
        local empty = ns.DB.Scratch()
        empty.settings.macroJournal = true
        ns.db = empty
        expect(ns.Journal.TryLoad(), "edge-case journal did not load")
        expectEqual(ns.DB.Get().credits, 0, "compaction resurrected default credits")
        expect(ns.DB.Get().settings.showWelcome == false, "compaction lost a false setting")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("journal trims low-value stock before campaign state", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 12345
        db.tier = 5
        db.campaign.payments = 2
        db.campaign.paid = 7500
        db.museum.donated.weapon = { name = "Large Journal Blade" }
        for index = 1, 80 do
            db.inventory[index] = {
                uid = index, name = "Journal Bulk " .. index, quality = 2, ilvl = 20,
                classID = 15, subclassID = 0, category = "misc",
                value = index, count = 1, acquired = 1,
            }
        end
        ns.db = db

        local ok, status = ns.Journal.SaveNow()
        expect(ok, "large journal save failed: " .. tostring(status))
        expect(status.chunks <= 24, "large journal exceeded the chunk budget")
        expect(status.trimmed, "large journal did not trim inventory")

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "trimmed journal did not load")
        local loaded = ns.DB.Get()
        expectEqual(loaded.campaign.payments, 2, "trimming lost campaign state")
        expectEqual(loaded.credits, 12345, "trimming lost credits")
        expect(ns.Inventory.Count() < 80, "trimming kept the entire oversized inventory")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("journal trims a huge stockroom without losing the best stock", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 900
        for index = 1, 300 do
            db.inventory[index] = {
                uid = index, name = "Journal Crate " .. index, quality = 2, ilvl = 20,
                classID = 15, subclassID = 0, category = "misc",
                value = index, count = 1, acquired = 1,
            }
        end
        ns.db = db

        local ok, status = ns.Journal.SaveNow()
        expect(ok, "huge journal save failed: " .. tostring(status))
        expect(status.trimmed, "a 300-stack shop must trim")
        expect(status.chunks <= 12, "a trimmed save must fit one generation")

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "huge trimmed journal did not load")
        local loaded = ns.DB.Get().inventory
        local kept, cheapest, priciest = 0, math.huge, 0
        for _, record in pairs(loaded) do
            kept = kept + 1
            local value = tonumber(record.value) or 0
            if value < cheapest then cheapest = value end
            if value > priciest then priciest = value end
        end
        expect(kept > 0, "trimming dropped the entire inventory")
        expect(kept < 300, "trimming kept the entire inventory")
        expect(priciest == 300, "trimming dropped the most valuable stack")
        expect(cheapest >= 200, "trimming kept cheap stacks instead of the best ones")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("journal keeps writing after an unchanged autosave", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 4321
        ns.db = db

        expect(ns.Journal.SaveNow(), "seed save failed")
        -- The same shop again: the save is skipped as unchanged.
        expect(ns.Journal.SaveNow(), "an unchanged save must still report success")
        -- A skipped save used to leave the journal locked, so nothing ever wrote
        -- again in that session. The next real change has to land.
        ns.DB.Get().credits = 8765
        expect(ns.Journal.SaveNow(), "the save after an unchanged one failed")

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "journal did not load after the skipped save")
        expectEqual(ns.DB.Get().credits, 8765, "the journal stopped writing after an unchanged save")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("journal rebinds the live database before an immediate payment or reset", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local original = ns.DB.Scratch()
        original.settings.macroJournal = true
        original.credits = 2000
        original.campaign.payments = 0
        original.campaign.paid = 0
        ns.db = original
        expect(ns.Journal.SaveNow(), "could not seed the journal")

        -- Simulate a login where the restored table replaces the active one.
        local boot = ns.DB.Scratch()
        boot.settings.macroJournal = true
        ns.db = boot
        _G.GoblinPawnStarsDB = boot
        expect(ns.Journal.TryLoad(), "journal did not load: " .. tostring(ns.Journal.status.error))
        expect(_G.GoblinPawnStarsDB == ns.DB.Get(),
            "journal restore left the active database unbound")

        local ok, payment = ns.Campaign.Pay()
        expect(ok and payment.amount == 1500, "payment right after restore failed")
        expectEqual(ns.DB.Get().campaign.payments, 1, "payment right after restore did not stick")
        expectEqual(ns.DB.Get().credits, 500, "payment right after restore charged the wrong amount")

        -- The payment's immediate save must be readable before an autosave can run.
        local checkpoint = ns.DB.Scratch()
        checkpoint.settings.macroJournal = true
        ns.db = checkpoint
        _G.GoblinPawnStarsDB = checkpoint
        expect(ns.Journal.TryLoad(), "payment journal did not load")
        expectEqual(ns.DB.Get().campaign.payments, 1, "payment was not saved immediately")
        expectEqual(ns.DB.Get().credits, 500, "immediate payment save lost credits")

        -- Reset immediately after this restore, again before an autosave.
        ns.DB.Reset()
        expect(_G.GoblinPawnStarsDB == ns.DB.Get(),
            "reset after restore left the active database unbound")
        expectEqual(ns.DB.Get().campaign.payments, 0, "reset did not clear the campaign")
        local resetCredits = ns.DB.Get().credits
        expectEqual(resetCredits, ns.DB.Scratch().credits, "reset kept the old credit balance")

        local afterReset = ns.DB.Scratch()
        afterReset.settings.macroJournal = true
        ns.db = afterReset
        _G.GoblinPawnStarsDB = afterReset
        expect(ns.Journal.TryLoad(), "reset journal did not load")
        expectEqual(ns.DB.Get().campaign.payments, 0, "reset journal restored the old campaign")
        expectEqual(ns.DB.Get().credits, resetCredits, "reset journal restored old credits")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("franchise commits its deferred reset to the journal", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local original = ns.DB.Scratch()
        original.settings.macroJournal = true
        original.credits = 10000
        original.campaign.payments = 3
        original.campaign.paid = 32500
        original.campaign.completed = true
        original.campaign.mode = "endless"
        original.museum.unlocked = true
        original.museum.donated.weapon = { name = "Heirloom Blade" }
        original.regular.unlocked = true
        original.regular.visits = 1
        ns.db = original
        _G.GoblinPawnStarsDB = original
        expect(ns.Journal.SaveNow(), "could not seed the franchise journal")

        local ok, level = ns.Campaign.Franchise()
        expect(ok and level == 1, "franchise did not open the first level")
        expect(_G.GoblinPawnStarsDB == ns.DB.Get(),
            "franchise reset left the active database unbound")

        local checkpoint = ns.DB.Scratch()
        checkpoint.settings.macroJournal = true
        ns.db = checkpoint
        _G.GoblinPawnStarsDB = checkpoint
        expect(ns.Journal.TryLoad(), "franchise journal did not load")
        local loaded = ns.DB.Get()
        expectEqual(loaded.prestige.level, 1, "franchise level was not journaled")
        expectEqual(loaded.campaign.payments, 0, "franchise journal restored the old debt")
        expectEqual(loaded.museum.donated.weapon.name, "Heirloom Blade", "franchise lost the museum")
        expectEqual(loaded.regular.visits, 1, "franchise lost Marta's visits")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("the deed pays three notes and offers endless mode", function()
        withScratch(function(scratch)
            scratch.credits = 50000
            scratch.settings.macroJournal = false
        end, function(scratch)
            local ok, payment = ns.Campaign.Pay()
            expect(ok and payment.amount == 1500, "first payment failed")
            expectEqual(scratch.campaign.payments, 1, "first payment was not counted")
            expectEqual(scratch.credits, 48500, "first payment charged the wrong amount")
            expect(scratch.regular.unlocked, "first payment did not unlock Marta")

            ok = ns.Campaign.Pay()
            expect(ok, "second payment failed")
            ok = ns.Campaign.Pay()
            expect(ok, "third payment failed")
            expect(ns.Campaign.Completed(), "debt did not complete")
            expectEqual(scratch.campaign.paid, 32500, "debt total was wrong")
            expectEqual(scratch.credits, 17500, "payments charged the wrong total")
            expectEqual(scratch.stats.debtPaid, 32500, "lifetime debt stat was wrong")
            expectEqual(ns.Campaign.Mode(), "ending", "ending choice was not offered")

            expect(ns.Campaign.Endless(), "endless mode was rejected")
            expectEqual(ns.Campaign.Mode(), "endless", "endless mode did not stick")
        end)
    end)

    -----------------------------------------------------------------------
    test("the museum consumes stock and pays a permanent offer bonus", function()
        withScratch(function(scratch)
            scratch.credits = 2000
            scratch.settings.macroJournal = false
            ns.Campaign.Pay()
            for index, slot in ipairs(ns.Data.Museum.slots) do
                ns.Inventory.Add({
                    id = 8000 + index, name = "Museum Piece " .. index, quality = 2, ilvl = 20,
                    classID = 15, subclassID = 0, category = slot.key, value = 100,
                })
            end
        end, function(scratch)
            local beforeMuseum = ns.Museum.Count()
            local beforeStock = ns.Inventory.Count()
            local beforeCredits = scratch.credits
            local ok = ns.Museum.Donate("weapon")
            expect(ok, "weapon donation failed")
            expectEqual(ns.Museum.Count(), beforeMuseum + 1, "museum count did not advance")
            expectEqual(ns.Inventory.Count(), beforeStock - 1, "donation did not consume stock")
            expectEqual(scratch.credits, beforeCredits, "donation created credits")
            expect(not ns.Museum.Donate("weapon"), "the same slot was donated twice")

            for _, slot in ipairs(ns.Data.Museum.slots) do
                if not ns.Museum.Donated(slot.key) then ns.Museum.Donate(slot.key) end
            end
            expect(ns.Museum.Completed(), "museum did not complete")
            expect(math.abs(ns.Campaign.OfferBonus() - 0.05) < 0.001, "museum bonus was not applied")
        end)
    end)

    -----------------------------------------------------------------------
    test("Marta makes three paid visits and keeps her bonus", function()
        withScratch(function(scratch)
            scratch.credits = 5000
            scratch.settings.macroJournal = false
            ns.Campaign.Pay()
        end, function(scratch)
            for visit = 1, 3 do
                ns.Inventory.Add({
                    id = 9000 + visit, name = "Marta Test Piece " .. visit, quality = 3, ilvl = 40,
                    classID = 15, subclassID = 0, category = "misc", value = 400,
                })
                local called = ns.Regular.Call()
                expect(called, "Marta could not be invited on visit " .. visit)
                expect(ns.Customers.StartNegotiation(1), "Marta negotiation did not start")
                local accepted = ns.Negotiation.Accept()
                expect(accepted, "Marta sale failed on visit " .. visit)
            end
            expectEqual(ns.Regular.Visits(), 3, "Marta visits were not counted")
            expect(ns.Regular.Done(), "Marta's story did not complete")
            expect(scratch.stats.regularVisits == 3, "regular visits stat was wrong")
            expect(math.abs(ns.Campaign.OfferBonus() - 0.03) < 0.001, "Marta bonus was not applied")
        end)
    end)

    -----------------------------------------------------------------------
    test("franchise resets the run but keeps museum and prestige", function()
        withScratch(function(scratch)
            scratch.credits = 100000
            scratch.settings.macroJournal = false
            scratch.tier = 3
            scratch.prestige.level = 1
            scratch.achievements.first_sale = { at = 1 }
            scratch.museum.completed = true
            scratch.regular.done = true
            for _ = 1, 3 do ns.Campaign.Pay() end
        end, function(scratch)
            local ok, level = ns.Campaign.Franchise()
            expect(ok, "franchise failed")
            expectEqual(level, 2, "franchise level did not advance")
            local fresh = ns.DB.Get()
            expectEqual(fresh.credits, 250, "franchise did not reset credits")
            expectEqual(fresh.tier, 1, "franchise did not reset the shop tier")
            expectEqual(fresh.prestige.level, 2, "franchise level was lost")
            expect(fresh.museum.completed, "franchise lost the museum")
            expect(fresh.regular.done, "franchise lost Marta's story")
            expect(fresh.achievements.first_sale, "franchise lost achievements")
            expectEqual(fresh.campaign.payments, 0, "franchise did not start a new deed")
            expect(ns.Inventory.Count() >= 2, "franchise did not grant starter stock")
        end)
    end)

    -----------------------------------------------------------------------
    test("loot eligibility rejects junk and quest items", function()
        expect(ns.Data.IsEligible({ name = "Grey Rock", quality = 0, classID = 15, ilvl = 1 }) == false,
            "grey items should be ineligible")
        expect(ns.Data.IsEligible({ name = "Quest Thing", quality = 2, classID = 12, ilvl = 1 }) == false,
            "quest items should be ineligible")
        expect(ns.Data.IsEligible({ name = "Fine Sword", quality = 3, classID = 2, ilvl = 40 }) == true,
            "weapons should be eligible")
    end)

    -----------------------------------------------------------------------
    test("the scripted opening customers make the first counter a good bet", function()
        withScratch(nil, function(scratch)
            ns.Inventory.Add({
                id = 2592, name = "Wool Cloth", quality = 1, ilvl = 15,
                classID = 7, subclassID = 5, category = "cloth", value = 200,
            })
            local first, record = ns.Customers.TrySpawn()
            expect(first and record, "the first customer did not arrive")
            expectEqual(first.personality, "gullible", "first customer should be the scripted buyer")
            expect(first.maxPay >= ns.Market.Value(record), "the first buyer cannot cover a counter")
            expect(first.eager == true, "the first buyer should be eager")
            expect(first.offer <= first.maxPay * 0.46 + 1,
                "the first buyer opened at their ceiling, leaving nothing to haggle for")

            expect(ns.Customers.StartNegotiation(1), "first negotiation did not start")
            -- The window prints these odds, and the first counter is meant to be
            -- the round that teaches the loop. Both the fair and the greedy
            -- counter must be real favourites, not coin flips.
            local fairOdds = ns.Negotiation.Odds(ns.Negotiation.Suggested("fair"))
            expect(fairOdds and fairOdds.chance >= 0.80,
                "the first fair counter is not a strong favourite: "
                .. tostring(fairOdds and fairOdds.percent))
            local greedyOdds = ns.Negotiation.Odds(ns.Negotiation.Suggested("greedy"))
            expect(greedyOdds and greedyOdds.chance >= 0.55,
                "a greedy first counter is too unlikely: "
                .. tostring(greedyOdds and greedyOdds.percent))
            -- A suggested low counter leaves at least a quarter of their ceiling on
            -- the table, which is the margin the acceptance roll rewards.
            local low = ns.Negotiation.Suggested("low")
            local margin = (first.maxPay - low) / math.max(1, first.maxPay)
            expect(margin >= 0.25, "the first counter leaves too little margin: " .. tostring(margin))
            ns.Negotiation.Reject()

            local second = ns.Customers.TrySpawn()
            expectEqual(second.personality, "trader", "second customer should be the scripted trader")
            ns.Customers.Dismiss(1)
            local third = ns.Customers.TrySpawn()
            expectEqual(third.personality, "impatient", "third customer should be the scripted buyer")
            ns.Customers.Dismiss(1)
        end)
    end)

    -----------------------------------------------------------------------
    test("presets never suggest less than a high-opening customer's offer", function()
        withScratch(nil, function(scratch)
            ns.Inventory.Add({
                id = 2592, name = "High Opening Cloth", quality = 1, ilvl = 15,
                classID = 7, subclassID = 5, category = "cloth", value = 200,
            })
            local customer = ns.Customers.TrySpawn()
            expect(customer, "high-opening customer did not queue")
            expect(ns.Customers.StartNegotiation(1), "high-opening negotiation did not start")

            -- Their offer is above all three market-based presets.
            customer.offer = 280
            customer.maxPay = 300

            local low = ns.Negotiation.Suggested("low")
            local fair = ns.Negotiation.Suggested("fair")
            local greedy = ns.Negotiation.Suggested("greedy")
            expect(low >= customer.offer, "low preset is below the customer's offer")
            expect(fair >= customer.offer, "fair preset is below the customer's offer")
            expect(greedy >= customer.offer, "greedy preset is below the customer's offer")
            expect(low < fair and fair < greedy, "presets lost their increasing order")
            ns.Negotiation.Reject()
        end)
    end)

    -----------------------------------------------------------------------
    test("displayed counteroffer odds are the odds that roll", function()
        withScratch(nil, function(scratch)
            ns.Inventory.Add({
                id = 7100, name = "Odds Test Piece", quality = 3, ilvl = 60,
                classID = 2, subclassID = 7, category = "weapon", value = 1000,
            })
            ns.Customers.TrySpawn({ personality = "trader" })
            expect(ns.Customers.StartNegotiation(1), "negotiation did not start")

            -- Their current offer is always inside the ceiling, so the roll is live.
            local customer = ns.Negotiation.Active()
            local amount = math.max(1, math.floor(customer.offer or 0))
            local odds = ns.Negotiation.Odds(amount)
            expect(odds and odds.kind == "reach", "an in-range counter should be rollable")
            expectEqual(odds.percent, math.floor(odds.chance * 100 + 0.5), "percent does not match the chance")
            expect(odds.chance >= 0.05 and odds.chance <= 0.94, "chance left its clamp")

            -- "Absurd" has to clear both the hidden ceiling and the item value,
            -- and the random customer's offer can be small next to either. Pick a
            -- value that is unambiguously insulting so this test is deterministic.
            local absurdAmount = math.max(amount * 8,
                math.floor((customer.maxPay or 0) * 2) + 1, 2000)
            local absurd = ns.Negotiation.Odds(absurdAmount)
            expect(absurd.chance == 0 and absurd.kind == "insult",
                "an absurd demand should be flagged as an insult with no roll")
            local over = ns.Negotiation.Odds((customer.maxPay or 0) + 1)
            expect(over.chance == 0 and over.kind == "over",
                "an above-ceiling counter should show no chance")

            -- Capture the value the roll actually receives; the window prints
            -- this same number, so they must not diverge.
            local rolled
            local original = U.chance
            U.chance = function(probability) rolled = probability return false end
            local ok, payload = ns.Negotiation.Counter(amount)
            U.chance = original
            expect(ok and payload, "counter failed: " .. tostring(payload))
            expect(rolled, "an in-range counteroffer never rolled")
            expectEqual(rolled, odds.chance, "shown odds differ from the rolled odds")
        end)
    end)

    -----------------------------------------------------------------------
    test("verify reads the save back off the macros and matches the run", function()
        if type(__clearMacros) ~= "function" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        ns.db = ns.DB.Scratch()
        ns.db.settings.macroJournal = true
        ns.db.credits = 999
        ns.db.stats.sales = 4
        ns.Journal.TryLoad()

        local ok, detail = ns.Journal.Verify()
        expect(ok, "verify failed: " .. tostring(detail))
        expect(tostring(detail):find("999", 1, true) ~= nil, "verify did not report the saved credits")

        local text, state = ns.Journal.Health()
        expect(state == "ok", "health should report a fresh save, got " .. tostring(state))
        expect(tostring(text):find("saved", 1, true) ~= nil, "health text is missing the age")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("a second login restores the shop the first one sold from", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        -- Session A: one real sale, then the save the client would write.
        local first = ns.DB.Scratch()
        first.settings.macroJournal = true
        first.settings.welcomeVersion = ns.VERSION
        ns.db = first
        ns.Inventory.Add({
            id = 2592, name = "Wool Cloth", quality = 1, ilvl = 15,
            classID = 7, subclassID = 5, category = "cloth", value = 300,
        })
        ns.Customers.TrySpawn({ personality = "gullible" })
        expect(ns.Customers.StartNegotiation(1), "session A could not start")
        expect(ns.Negotiation.Accept(), "session A sale failed")
        local credits = ns.DB.Get().credits
        ns.Journal.TryLoad()
        expect(ns.Journal.SaveNow(true), "session A save failed")

        -- Session B: a brand new database, the journal is read, then the login
        -- event runs in the order the client runs it.
        ns.db = ns.DB.Scratch()
        ns.db.settings.macroJournal = true
        ns.Journal.TryLoad()
        ns.Clock.events.handlers.PLAYER_LOGIN()

        local restored = ns.DB.Get()
        expectEqual(restored.credits, credits, "session B lost the credits")
        expectEqual(restored.stats.sales, 1, "session B lost the sale")
        expect(restored.settings.welcomeVersion == ns.VERSION,
            "session B lost the seen-splash flag")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("the save codec survives hostile text and every truncation", function()
        withScratch(nil, function(scratch)
            local pieces = { '"', '\\', '\n', '\r', '\t', '|', '{', '}', ',', '=', '%', '\194\169', '\240\159\146\128' }
            for round = 1, 25 do
                local parts = {}
                for index = 1, 8 do
                    parts[index] = pieces[math.random(#pieces)]
                end
                local name = table.concat(parts)
                scratch.inventory[round] = {
                    uid = round, id = 1000 + round, name = name,
                    icon = "Interface\\Icons\\INV_Misc_Coin_01", quality = 1 + (round % 5),
                    ilvl = round, category = "misc", value = round * 7, count = 1,
                    counterfeit = false,
                }
                scratch.achievements["hostile_" .. round] = { at = round, name = name }
            end

            local encoded = ns.DB.Export()
            local payload, err = ns.Serialize.Decode(encoded)
            expect(payload, "hostile round trip failed: " .. tostring(err))
            expectEqual(payload.data.inventory[25].name, scratch.inventory[25].name,
                "hostile text changed in the round trip")

            -- A cut save must be refused, never crash the login path.
            for cut = 1, #encoded - 1, 17 do
                local ok = pcall(ns.Serialize.Decode, encoded:sub(1, cut))
                expect(ok, "decode threw on a payload truncated at " .. cut)
            end
        end)
    end)

    -----------------------------------------------------------------------
    test("report bundle is compact, pasteable and probes the client", function()
        ns.RecordError("test", "synthetic report failure")
        local text = ns.Report.Build()
        expect(type(text) == "string" and #text > 100, "report should build text")
        expect(text:sub(1, 4) == "GPS|", "report should start with the GPS| prefix")
        expect(text:find(ns.VERSION, 1, true) ~= nil, "report should carry the version")
        for _, needle in ipairs({ "api:", "journal:", "errors:", "econ:", "deed:", "pace:" }) do
            expect(text:find(needle, 1, true) ~= nil, "report is missing " .. needle)
        end
        expect(text:find("synthetic report failure", 1, true) ~= nil,
            "recorded errors should appear in the report")
        local lines = 1
        for _ in text:gmatch("\n") do lines = lines + 1 end
        expect(lines <= 12, "report must stay compact, got " .. lines .. " lines")

        for index, entry in ipairs(ns.errors or {}) do
            if entry.text == "synthetic report failure" then
                table.remove(ns.errors, index)
                break
            end
        end
    end)

    -----------------------------------------------------------------------
    test("a full macro list frees old chunks and saves again", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        -- 24 chunks from a pre-1.6.4 save plus the player's own macros fill the
        -- client's 36 slots. The upgrade save used to fail here forever.
        for index = 1, 24 do
            MACRO_STORE[index] = {
                name = string.format("GPSJ%02d", index),
                icon = 134400,
                body = string.format("--GPSJ1:%.0f:24:0:%s", index, string.rep("A", 8)),
            }
        end
        for index = 25, 36 do
            MACRO_STORE[index] = {
                name = "PLAYER" .. index,
                icon = 134400,
                body = "/say hello",
            }
        end

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 4321
        db.stats.sales = 6
        ns.db = db
        local settled = ns.Journal.TryLoad()
        expect(settled or ns.Journal.status.error ~= nil,
            "the full macro list crashed the loader")

        expect(ns.Journal.SaveNow(true), "a save failed with a full macro list: " ..
            tostring(ns.Journal.status.error))

        expect(ns.Journal.status.generation ~= nil, "the save never committed: " ..
            tostring(ns.Journal.status.error))
        expect(ns.Journal.status.error == nil, "the save left an error: " ..
            tostring(ns.Journal.status.error))
        for _, macro in pairs(MACRO_STORE) do
            expect(type(macro.name) ~= "string" or macro.name:sub(1, 4) ~= "GPSJ",
                "a pre-1.6.4 chunk survived the upgrade save")
        end

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "the migrated save did not load")
        expectEqual(ns.DB.Get().credits, 4321, "the migrated save lost credits")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("an idle autosave retires the old generation and waits for the counter", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 800
        db.stats.sales = 3
        ns.db = db
        ns.Journal.TryLoad()
        expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))
        local seeded = ns.Compat.MacroCount() or 0

        db.credits = 2400
        db.shop.current = { name = "Busy customer", offer = 10, ceiling = 20 }
        expect(not ns.Journal.SaveNow(), "an autosave ran while a customer was at the counter")
        expectEqual(ns.Compat.MacroCount() or 0, seeded,
            "a deferred save wrote macros while the counter was busy")

        db.shop.current = nil
        expect(ns.Journal.SaveNow(), "save after the counter cleared failed: " ..
            tostring(ns.Journal.status.error))

        local a, b = 0, 0
        for _, macro in pairs(MACRO_STORE) do
            local name = tostring(macro.name or "")
            if name:sub(1, 4) == "GPSA" then a = a + 1 end
            if name:sub(1, 4) == "GPSB" then b = b + 1 end
        end
        expect(a == 0 or b == 0, "both journal generations are still on the macro list")
        expectEqual(ns.Compat.MacroCount() or 0, ns.Journal.status.chunks or 0,
            "the save left stale chunks behind")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("a failed journal save waits instead of retrying every tick", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 600
        db.stats.sales = 1
        ns.db = db
        ns.Journal.TryLoad()
        expect(ns.Journal.SaveNow(), "seed save failed: " .. tostring(ns.Journal.status.error))

        local originalCreate, originalEdit = ns.Compat.CreateMacro, ns.Compat.EditMacro
        local mutations = 0
        ns.Compat.CreateMacro = function() mutations = mutations + 1; return nil end
        ns.Compat.EditMacro = function() mutations = mutations + 1; return false end

        db.credits = 601
        expect(not ns.Journal.SaveNow(), "a save whose writes fail must not report success")
        expect(ns.Journal.status.error ~= nil, "the failed save did not record an error")
        expect(ns.Journal.status.errorKind == "save", "a failed write must be tagged as a save error")
        local failed = mutations
        expect(failed > 0, "the failed save never attempted a write")

        -- The autosave calls J.Save every tick. It must honor the retry delay,
        -- not rewrite the macro list every second.
        for _ = 1, 10 do ns.Journal.Save() end
        expectEqual(mutations, failed, "a save retried before the retry delay")

        ns.Compat.CreateMacro, ns.Compat.EditMacro = originalCreate, originalEdit

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "the failed save destroyed the last good save")
        expectEqual(ns.DB.Get().credits, 600, "the failed save changed the last good save")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("saving waits for a manual load, and the load is one read only", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        -- Session A: a real save exists on the macro list.
        local first = ns.DB.Scratch()
        first.settings.macroJournal = true
        first.credits = 1200
        first.stats.sales = 4
        ns.db = first
        ns.Journal.TryLoad()
        expect(ns.Journal.SaveNow(true), "seed save failed: " .. tostring(ns.Journal.status.error))
        local seededChunks = ns.Compat.MacroCount() or 0
        local seededMacros = 0
        for _ in pairs(MACRO_STORE) do seededMacros = seededMacros + 1 end

        -- A login: nothing is read, so the header asks for a load and a save
        -- must refuse instead of stamping a fresh shop over the real one.
        ns.db = ns.DB.Scratch()
        ns.db.settings.macroJournal = true
        ns.db.credits = 5000
        ns.Journal.status.loaded = false
        expect(not ns.Journal.Loaded(), "the journal reported itself loaded at login")
        expect(not ns.Journal.SaveNow(true), "a save ran before the journal was loaded")
        local afterChunks = 0
        for _ in pairs(MACRO_STORE) do afterChunks = afterChunks + 1 end
        expectEqual(afterChunks, seededMacros, "an unloaded session wrote macros")
        expectEqual(ns.Compat.MacroCount() or 0, seededChunks,
            "an unloaded session changed the macro list")

        -- A manual load is one read: the saved run comes back, saving resumes.
        local ok, detail = ns.Journal.Load()
        expect(ok, "the manual load failed: " .. tostring(detail))
        expect(ns.Journal.Loaded(), "the manual load did not settle")
        expectEqual(ns.DB.Get().credits, 1200, "the manual load lost the saved credits")
        expectEqual(ns.DB.Get().stats.sales, 4, "the manual load lost the sales")
        ns.DB.Get().credits = 1201
        expect(ns.Journal.SaveNow(true), "a save after the manual load failed: " ..
            tostring(ns.Journal.status.error))

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("an autosave spends its macro writes across ticks, commit header last", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB
        local realGetTime = _G.GetTime
        local realNow = ns.Util.now

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 900
        db.stats.sales = 2
        ns.db = db
        ns.Journal.TryLoad()
        expect(ns.Journal.SaveNow(true), "seed save failed: " .. tostring(ns.Journal.status.error))
        local seeded = ns.Compat.MacroCount() or 0

        -- A clock that costs 20 ms per read, so one slice of the budget covers
        -- exactly one macro operation.
        local fake = 0
        _G.GetTime = function()
            fake = fake + 0.02
            return fake
        end
        -- Jump past the autosave throttle without waiting five minutes.
        ns.Util.now = function() return realNow() + 400 end

        ns.DB.Get().credits = 1500
        ns.Journal.Save()

        local staged = ns.Compat.MacroCount() or 0
        expect(staged > seeded, "the autosave wrote nothing")
        expect(staged <= seeded + 1,
            "the autosave wrote the whole generation in one tick (" .. staged .. " macros)")

        -- The first write is the pending header, so nothing can read this
        -- generation as current while the rest of it is still missing.
        local pendingHeader = false
        local committed = false
        for _, macro in pairs(MACRO_STORE) do
            local body = tostring(macro.body or "")
            if body:find(":p:", 1, true) then pendingHeader = true end
            if body:find(":c:", 1, true) then committed = true end
        end
        expect(pendingHeader, "the staged save did not write a pending header first")
        expect(committed, "the seeded generation should still be committed")

        for _ = 1, 160 do ns.Journal.Tick() end

        expect(ns.Journal.status.chunks > 0, "the staged save never committed")
        expectEqual(ns.Compat.MacroCount() or 0, ns.Journal.status.chunks,
            "the staged save left stale chunks behind")
        expectEqual(ns.Journal.status.generation, "B",
            "the staged save did not take the free generation")

        _G.GetTime = realGetTime
        ns.Util.now = realNow
        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    test("an unreadable journal settles so a save can replace it", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        -- A save cut off before its commit header: the payload is on the list,
        -- the generation never committed, and there is no previous generation.
        MACRO_STORE[1] = { name = "GPSA01", icon = 134400,
            body = "--GPSJ2:A:1:1:1:0:p:AAAA" }

        local db = ns.DB.Scratch()
        db.settings.macroJournal = true
        db.credits = 640
        db.stats.sales = 1
        ns.db = db

        local ok, detail = ns.Journal.Load()
        expect(not ok, "an uncommitted journal must not report a restore")
        expect(tostring(detail):find("incomplete", 1, true) ~= nil,
            "the load did not name the incomplete journal: " .. tostring(detail))
        expect(ns.Journal.Loaded(),
            "an unreadable journal left the session unable to save")

        db.credits = 641
        expect(ns.Journal.SaveNow(true),
            "a save could not replace the unreadable journal: " ..
            tostring(ns.Journal.status.error))
        expectEqual(ns.Compat.MacroCount() or 0, ns.Journal.status.chunks,
            "the replacement save left stale chunks behind")

        local fresh = ns.DB.Scratch()
        fresh.settings.macroJournal = true
        ns.db = fresh
        expect(ns.Journal.TryLoad(), "the replacement journal did not load")
        expectEqual(ns.DB.Get().credits, 641, "the replacement journal lost the credits")

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
    end)

    -----------------------------------------------------------------------
    -- Journal payload format 3 packs the stat and setting sections by position:
    -- a played shop spent 91% of its 2,520-character budget on field names and
    -- then refused to save at all with "journal is too large, even without
    -- stock". These two tests cover what the format buys and what it must keep.
    test("a played shop fits the macro journal and round-trips", function()
        if type(__clearMacros) ~= "function" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local ok, err = pcall(function()
            local db = ns.DB.Scratch()
            db.settings.macroJournal = true
            db.credits = 489
            db.tier = 2
            -- Fifty minutes of play touches every counter, so none of them can be
            -- omitted as a default any more.
            for key in pairs(db.stats) do db.stats[key] = 17 end
            db.stats.playtime = 3055
            db.stats.sales = 12
            db.stats.revenue = 389
            db.stats.bestSale = 62
            db.market.events = {
                { key = "war", untilAt = 3000, startedAt = 1200 },
                { key = "plague", untilAt = 3600, startedAt = 2400 },
            }
            db.shop.shopDayProgress = 0.39
            db.shop.request = {
                id = 70001, name = "Black Whelp Scale", category = "misc", value = 210, day = 1,
            }
            db.achievements.unlocked = { firstSale = 1200, rare = 3000 }
            db.settings.tourDone = true
            db.settings.welcomeVersion = 3
            db.settings.arrivalPositions = { compact = { x = 120.5, y = -340.25 } }
            db.museum.donated = {
                weapon = { name = "Rusted Longsword of the Fallen Keep", at = 2400 },
            }
            ns.db = db
            ns.Journal.TryLoad()
            for index = 1, 12 do
                ns.Inventory.Add({
                    id = 70000 + index, name = "Black Whelp Scale", quality = 2,
                    ilvl = 18, category = "misc", value = 120, count = 3,
                })
            end
            expect(ns.Inventory.Count() > 1, "the test needs stock to save")
            expect(ns.Journal.SaveNow(), "a played shop did not fit the journal: " ..
                tostring(ns.Journal.status.error))
            expect(ns.Journal.status.trimmed ~= true,
                "a played shop still had to throw stock away to fit")

            local loaded = ns.DB.Scratch()
            loaded.settings.macroJournal = true
            ns.db = loaded
            expect(ns.Journal.TryLoad(), "the played shop did not load: " ..
                tostring(ns.Journal.status.error))
            expectEqual(ns.DB.Get().credits, 489, "the played shop lost credits")
            expectEqual(ns.DB.Get().tier, 2, "the played shop lost its tier")
            expectEqual(ns.DB.Get().stats.sales, 12, "the played shop lost sales")
            expectEqual(ns.DB.Get().stats.playtime, 3055, "the played shop lost playtime")
            expectEqual(ns.DB.Get().settings.arrivalPace, "Normal", "the played shop lost settings")
            expect(ns.Inventory.Count() > 0, "the played shop lost its stock")
        end)

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
        if not ok then error(err, 0) end
    end)

    -----------------------------------------------------------------------
    test("a journal written without the positional format still loads", function()
        if type(__clearMacros) ~= "function" or type(MACRO_STORE) ~= "table" then return end
        __clearMacros()
        local real = ns.db
        local realGlobal = _G.GoblinPawnStarsDB

        local ok, err = pcall(function()
            -- The previous build wrote the whole shop table with its field names and
            -- no `format` marker. Those journals have to keep loading.
            local function b64(text)
                local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
                local out = {}
                local index = 1
                while index <= #text do
                    local a, b, c = text:byte(index, index + 2)
                    local n = (a or 0) * 65536 + (b or 0) * 256 + (c or 0)
                    local c1 = math.floor(n / 262144) % 64 + 1
                    local c2 = math.floor(n / 4096) % 64 + 1
                    local c3 = math.floor(n / 64) % 64 + 1
                    local c4 = n % 64 + 1
                    out[#out + 1] = alphabet:sub(c1, c1) .. alphabet:sub(c2, c2)
                        .. alphabet:sub(c3, c3) .. alphabet:sub(c4, c4)
                    index = index + 3
                end
                return table.concat(out)
            end
            local function checksum(text)
                local value = 5381
                for index = 1, #text do
                    value = (value * 33 + text:byte(index)) % 4294967296
                end
                return math.floor(value)
            end

            local text = ns.Serialize.Encode({
                version = 2,
                addon = "GoblinPawnStars",
                savedAt = 1000,
                data = { credits = 321, tier = 2, stats = { sales = 5, playtime = 1200 } },
            })
            local encoded = b64(text)
            local stamp = checksum(encoded)
            local chunkSize = 210
            local total = math.ceil(#encoded / chunkSize)
            expect(total >= 1 and total <= 12, "the crafted payload does not fit one generation")
            for index = 1, total do
                local piece = encoded:sub((index - 1) * chunkSize + 1, index * chunkSize)
                local body = string.format("--GPSJ2:A:7:%02d:%02d:%.0f:c:%s", index, total, stamp, piece)
                expect(CreateMacro(string.format("GPSA%02d", index), 134400, body),
                    "could not write test chunk " .. index)
            end

            local loaded = ns.DB.Scratch()
            loaded.settings.macroJournal = true
            ns.db = loaded
            expect(ns.Journal.TryLoad(), "a pre-format payload did not load: " ..
                tostring(ns.Journal.status.error))
            expectEqual(ns.DB.Get().credits, 321, "a pre-format payload lost credits")
            expectEqual(ns.DB.Get().stats.sales, 5, "a pre-format payload lost stats")
        end)

        ns.db = real
        _G.GoblinPawnStarsDB = realGlobal
        __clearMacros()
        if not ok then error(err, 0) end
    end)

    -----------------------------------------------------------------------
    test("shop events do not repeat back to back", function()
        withScratch(nil, function(scratch)
            local previous
            for _ = 1, 14 do
                local def = ns.Data.EncounterPick(scratch.tier, scratch.shop.encounterRecent)
                expect(def, "no event could be picked at tier 1")
                expect(def.key ~= previous, "the same event fired twice in a row: " .. tostring(def.key))
                ns.Encounters.Remember(ns.Data.EncounterIndex[def.key])
                previous = def.key
            end
            expect(#scratch.shop.encounterRecent <= 2, "the recency list grew without bound")

            -- Deterministic guard: whatever the dice do, an event listed as recent
            -- must not be drawn again while the tier still has other candidates.
            local blockedIndex = ns.Data.EncounterIndex.thief
            for _ = 1, 30 do
                local def = ns.Data.EncounterPick(1, { blockedIndex })
                expect(def, "the recency filter starved the pool")
                expect(def.key ~= "thief", "an event that just happened was drawn again")
            end

            ns.Inventory.Add({
                id = 4500, name = "Brass Key", quality = 2, ilvl = 20,
                classID = 15, subclassID = 0, category = "misc", value = 90,
            })
            ns.Encounters.Trigger("thief")
            expectEqual(scratch.shop.encounterRecent[1], ns.Data.EncounterIndex.thief,
                "a triggered event was not remembered as it happened")
        end)
    end)

    -----------------------------------------------------------------------
    test("reputation milestones unlock real perks", function()
        withScratch(nil, function(scratch)
            scratch.tier = 1
            scratch.reputation = 0
            local baseSlots = ns.Shop.WaitingSlots()
            local baseRare = ns.Shop.RareChance()
            expectEqual(ns.Shop.ReputationPerks().count, 0, "perks unlocked at zero reputation")
            expectEqual(ns.Shop.ReputationLabel(), "Nobody", "the label drifted from the milestone table")

            scratch.reputation = 120
            expectEqual(ns.Shop.ReputationLabel(), "Known", "the first milestone did not unlock")
            expectEqual(ns.Shop.WaitingSlots(), baseSlots + 1, "Known did not add its waiting slot")

            scratch.reputation = 260
            expect(ns.Shop.RareChance() > baseRare, "Respected did not raise the rare chance")
            expectEqual(ns.Shop.ReputationPerks().patience, 0, "patience unlocked before Trusted")

            ns.Inventory.Add({
                id = 7100, name = "Test Blade", quality = 3, ilvl = 40,
                classID = 2, subclassID = 7, category = "weapon", value = 500,
            })
            ns.Customers.TrySpawn({ personality = "trader" })
            local early = scratch.shop.waiting[#scratch.shop.waiting]
            expect(early, "no customer was generated")
            -- Rare customers get one extra round of their own; strip it so the
            -- assertion measures the reputation perk and not a lucky roll.
            local function withoutRare(customer)
                return customer.patienceMax - ((customer.rare and 1) or 0)
            end
            expectEqual(withoutRare(early), 4, "Trusted changed patience too early")

            scratch.reputation = 520
            ns.Customers.TrySpawn({ personality = "trader" })
            local trusted = scratch.shop.waiting[#scratch.shop.waiting]
            expect(trusted, "no customer was generated at Trusted")
            expectEqual(withoutRare(trusted), withoutRare(early) + 1,
                "Trusted did not add its haggling round")

            scratch.reputation = 820
            expectEqual(ns.Shop.ReputationPerks().offer, 0.05, "Legendary lost its offer bonus")
            expectEqual(ns.Shop.ReputationPerks().count, 4, "earlier perks were dropped")
            expectEqual(ns.Shop.ReputationLabel(), "Legendary", "the top milestone is not Legendary")
        end)
    end)

    -----------------------------------------------------------------------
    test("every personality speaks in every situation", function()
        local keys = { "greet", "offer", "accept", "refuse", "leave" }
        local real = ns.db
        for _, personality in ipairs(ns.Data.Personalities) do
            ns.db = ns.DB.Scratch()
            ns.db.tier = 3
            -- A preferred, high-quality piece so the contextual pools are used.
            local category = personality.prefer and personality.prefer[1] or "misc"
            ns.Inventory.Add({
                id = 8000, name = "Dialogue Test Piece", quality = 4, ilvl = 60,
                classID = 15, subclassID = 0, category = category, value = 900,
            })
            local ok, err = pcall(function()
                local customer = ns.Customers.TrySpawn({ personality = personality.key })
                expect(customer, "no customer for " .. personality.key)
                for _, key in ipairs(keys) do
                    local line = ns.Data.Dialogue.Line(customer, key,
                        { counter = "120", price = "340" })
                    expect(type(line) == "string" and #line > 0,
                        personality.key .. "/" .. key .. " produced an empty line")
                    expect(#line <= 200, personality.key .. "/" .. key .. " line is too long: " .. line)
                    expect(not line:find("{", 1, true),
                        personality.key .. "/" .. key .. " left a placeholder: " .. line)
                end
            end)
            ns.db = real
            if not ok then error(err, 0) end
        end
    end)

    -----------------------------------------------------------------------
    test("dialogue picks the contextual pool and falls back cleanly", function()
        withScratch(nil, function(scratch)
            local personality = ns.Data.PersonalityByKey.expecting or ns.Data.Personalities[2]
            scratch.tier = 2
            local prefer = personality.prefer[1]
            ns.Inventory.Add({
                id = 8100, name = "Context Gem", quality = 4, ilvl = 50,
                classID = 15, subclassID = 0, category = prefer, value = 600,
            })
            local customer = ns.Customers.TrySpawn({ personality = personality.key })
            expect(customer, "no customer was generated")
            local name = ns.Data.Dialogue.Explain(customer, "greet")
            expectEqual(name, "greetPrefer", "the preferred category did not select its pool")

            -- Unknown archetype: no voice of its own, so the generic fallback speaks.
            local stranger = { personality = "not_a_real_archetype", patience = 1,
                patienceMax = 1, offer = 10, itemUid = 99999 }
            local fallbackName = ns.Data.Dialogue.Explain(stranger, "greet")
            expectEqual(fallbackName, "fallback", "an unknown personality did not fall back")
            local line = ns.Data.Dialogue.Line(stranger, "greet")
            expect(#line > 0, "the fallback produced an empty line")

            -- Missing item context must not throw and must still speak.
            local itemless = { personality = personality.key, patience = 2,
                patienceMax = 3, offer = 0, itemUid = 123456 }
            local ok, text = pcall(ns.Data.Dialogue.Line, itemless, "offer")
            expect(ok, "a missing item broke dialogue: " .. tostring(text))
            expect(#text > 0, "a missing item produced an empty line")
        end)
    end)

    -----------------------------------------------------------------------
    test("dialogue does not repeat the last line and stays bounded", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            local prefer = "misc"
            ns.Inventory.Add({
                id = 8200, name = "Repeat Guard Piece", quality = 4, ilvl = 40,
                classID = 15, subclassID = 0, category = prefer, value = 500,
            })
            local customer = ns.Customers.TrySpawn({ personality = "collector" })
            expect(customer, "no customer was generated")

            local seen = {}
            local previous
            for _ = 1, 8 do
                local line = ns.Data.Dialogue.Line(customer, "offer")
                expect(line ~= previous, "the same line came back twice in a row: " .. line)
                seen[line] = true
                previous = line
                expect(#scratch.shop.recentLines <= 6, "dialogue memory grew past its bound")
            end
            expect(U.count(seen) >= 2, "the two-line pool never varied")

            -- The memory is part of the save, not session state.
            local before = #scratch.shop.recentLines
            expect(before > 0, "no memory was written")
            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            expectEqual(#ns.DB.Get().shop.recentLines, before,
                "the dialogue memory did not survive a save round trip")
        end)
    end)

    -----------------------------------------------------------------------
    test("dialogue survives old saves and broken customer records", function()
        -- A save written before the memory existed, plus junk in the new fields.
        local old = ns.DB.Normalize({
            credits = 400,
            shop = { recentLines = "not a table", encounterRecent = { 3, "x", 9, 9 } },
        })
        expect(type(old.shop.recentLines) == "table", "a broken memory was not repaired")
        expectEqual(#old.shop.recentLines, 0, "junk survived in the dialogue memory")
        expect(#old.shop.encounterRecent <= 2, "the event memory grew past its bound")

        withScratch(nil, function(scratch)
            scratch.tier = 2
            ns.Inventory.Add({
                id = 8300, name = "Edge Piece", quality = 1, ilvl = 10,
                classID = 15, subclassID = 0, category = "misc", value = 40,
            })
            -- Zero and negative patience, an archetype with an unknown preference.
            local zero = ns.Customers.TrySpawn({ personality = "impatient" })
            expect(zero, "no customer was generated")
            zero.patience = 0
            expect(#ns.Data.Dialogue.Line(zero, "leave") > 0, "zero patience produced no line")
            zero.patience = -4
            expect(#ns.Data.Dialogue.Line(zero, "refuse") > 0, "negative patience produced no line")

            -- An archetype whose preference list names a category no item uses.
            local odd = ns.Data.PersonalityByKey.suspicious
            local savedPrefer = odd.prefer
            odd.prefer = { "not_a_category" }
            local unknownPrefer = ns.Customers.TrySpawn({ personality = "suspicious" })
            odd.prefer = savedPrefer
            expect(unknownPrefer, "no customer was generated")
            local ok, line = pcall(ns.Data.Dialogue.Line, unknownPrefer, "greet")
            expect(ok and #line > 0, "an unknown preferred class broke dialogue")
            expect(not line:find("{", 1, true), "a placeholder survived: " .. tostring(line))
        end)
    end)

    -----------------------------------------------------------------------
    test("only a done deal makes a regular", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            ns.Inventory.Add({
                id = 9100, name = "Regular Test Blade", quality = 3, ilvl = 30,
                classID = 2, subclassID = 7, category = "weapon", value = 300,
            })
            local customer = ns.Customers.TrySpawn({ personality = "trader", rare = false })
            expect(customer, "no customer was generated")
            customer.maxPay = 100
            expectEqual(ns.Regulars.Remember(customer, 40), nil,
                "a haggled-down sale created a regular")
            expectEqual(#scratch.shop.regulars, 0, "a haggled-down sale was remembered")
            local entry = ns.Regulars.Remember(customer, 95)
            expect(entry, "a full-price sale did not create a regular")
            expectEqual(#scratch.shop.regulars, 1, "the regular was not stored")
            expectEqual(entry.visits, 1, "the first visit counted wrong")
            ns.Regulars.Remember(customer, 95)
            expectEqual(#scratch.shop.regulars, 1, "the same customer was stored twice")
            expectEqual(scratch.shop.regulars[1].visits, 2, "a repeat visit did not count")
        end)
    end)

    -----------------------------------------------------------------------
    test("the regular list stays bounded", function()
        withScratch(nil, function(scratch)
            for index = 1, 6 do
                ns.Regulars.Remember({
                    name = "Shopper " .. index, personality = "trader", maxPay = 100,
                }, 100)
            end
            expectEqual(#scratch.shop.regulars, ns.Data.Regulars.max,
                "the regular list grew past its cap")
            expect(#scratch.shop.regulars <= 3, "the cap is not small enough for the save")
        end)
    end)

    -----------------------------------------------------------------------
    test("returning customers keep their identity and earn loyalty", function()
        local firstPatience, firstOffer = ns.Regulars.Loyalty(1)
        expectEqual(firstPatience, 0, "a first visit already earned patience")
        expectEqual(firstOffer, 1, "a first visit already earned the offer premium")
        expectEqual(ns.Regulars.Loyalty(2), 1, "the second visit did not earn a round")
        local _, third = ns.Regulars.Loyalty(3)
        expectEqual(third, 1, "the offer premium came before the relationship was earned")
        local _, fourth = ns.Regulars.Loyalty(4)
        expect(fourth > 1, "the fourth visit did not earn the offer premium")

        withScratch(nil, function(scratch)
            scratch.tier = 2
            ns.Inventory.Add({
                id = 9200, name = "Regular Test Ring", quality = 4, ilvl = 40,
                classID = 4, subclassID = 0, category = "misc", value = 400,
            })
            local control = ns.Customers.TrySpawn({ personality = "collector", rare = false })
            expect(control, "no control customer")
            local back = ns.Customers.TrySpawn({
                personality = "collector", rare = false,
                name = "Old Friend", returning = 3,
            })
            expect(back, "no returning customer")
            expectEqual(back.name, "Old Friend", "the returning customer lost their name")
            expectEqual(back.returning, 3, "the visit count was not carried")
            expectEqual(back.patienceMax, control.patienceMax + 1,
                "a regular did not get their extra haggling round")
            expectEqual(ns.Regulars.Remember(back, back.maxPay).visits, 1,
                "the memory started a second entry for a new face")
        end)
    end)

    -----------------------------------------------------------------------
    test("regulars survive saves, junk is dropped and the journal omits them", function()
        local repaired = ns.DB.Normalize({
            shop = {
                regulars = {
                    { name = "Ghost", personality = "no_such_archetype" },
                    "junk",
                    { name = "", personality = "trader" },
                },
            },
        })
        expectEqual(#repaired.shop.regulars, 0, "invalid regulars survived normalization")

        withScratch(nil, function(scratch)
            scratch.tier = 1
            ns.Regulars.Remember({
                name = "Keeper", personality = "collector", maxPay = 50, race = "Orc",
            }, 50)
            expectEqual(#scratch.shop.regulars, 1, "the regular was not stored")
            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            local list = ns.DB.Get().shop.regulars
            expectEqual(#list, 1, "the regular did not survive a save round trip")
            expectEqual(list[1].name, "Keeper", "the regular's name did not survive")
            local snapshot = ns.DB.Snapshot()
            expectEqual(#snapshot.shop.regulars, 0,
                "the journal snapshot carries the regular names")
        end)
    end)

    -----------------------------------------------------------------------
    test("special orders only come from proven regulars", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            ns.Inventory.Add({ id = 9401, name = "Order Test Ring", quality = 3, ilvl = 30,
                classID = 4, subclassID = 0, category = "misc", value = 300 })
            ns.Regulars.Remember({ name = "Fresh Face", personality = "collector", maxPay = 200,
                race = "Orc", class = "Warrior", occupation = "Smith" }, 200)
            local entry = ns.Regulars.List()[1]
            expect(entry, "the regular was not remembered")
            -- The threshold is data, so the test proves the gate rather than the
            -- current number.
            local threshold = ns.Data.Regulars.orderMinVisits
            ns.Data.Regulars.orderMinVisits = 2
            expectEqual(ns.Regulars.PlaceOrder(entry), nil,
                "a regular below the visit threshold was allowed to order")
            ns.Data.Regulars.orderMinVisits = threshold

            entry.visits = 3
            local order = ns.Regulars.PlaceOrder(entry)
            expect(order, "a proven regular placed no order")
            expect(ns.Data.CategoryNames[order.category], "the order names no real shelf")
            expect(order.budget > 0, "the order has no implied budget")
            expectEqual(order.dueDay, (scratch.stats.shopDays or 0) + ns.Data.Regulars.orderDays,
                "the order has the wrong deadline")
            expectEqual(#ns.Regulars.Orders(), 1, "the order was not stored")
            expectEqual(ns.Regulars.PlaceOrder(entry), nil,
                "the same regular placed two orders at once")
            -- The empty shelf is what makes it an errand rather than a formality.
            expectEqual(ns.Regulars.StockFor(order.category), nil,
                "the wanted shelf was already in stock")
        end)
    end)

    -----------------------------------------------------------------------
    test("a delivered special order pays over market value and grows the relationship", function()
        withScratch(nil, function(scratch)
            scratch.tier = 3
            scratch.credits = 500
            local record = ns.Inventory.Add({ id = 9402, name = "Wanted Scepter", quality = 4, ilvl = 60,
                classID = 4, subclassID = 0, category = "gem", value = 500 })
            expect(record, "no stock for the order")
            local market = ns.Market.Value(record)

            ns.Regulars.Remember({ name = "Patron Test", personality = "merchant", maxPay = 500,
                race = "Human", class = "Mage", occupation = "Trader" }, 500)
            local entry = ns.Regulars.List()[1]
            entry.visits = 3
            local order = ns.Regulars.PlaceOrder(entry, "gem")
            expect(order, "no order was placed")

            local reputationBefore = scratch.reputation
            local customer = ns.Customers.TrySpawn({
                name = entry.name, personality = "merchant", returning = 3,
                order = order, record = record, orderBudget = order.budget,
            })
            expect(customer, "the order customer did not arrive")
            expect(customer.order, "the customer is not carrying the order")
            expectEqual(customer.orderCategory, "gem", "the order lost its shelf")
            expect(customer.maxPay > market, "the order ceiling is not a premium")
            expect(customer.offer >= customer.maxPay * 0.85,
                "the order opened like an ordinary haggle")

            expect(ns.Customers.StartNegotiation(1), "the order customer could not be served")
            local ok, payload = ns.Negotiation.Accept()
            expect(ok, "accepting the order offer failed")
            expect(payload.price > market, "the delivered order did not beat market value")
            expectEqual(#ns.Regulars.Orders(), 0, "the delivered order was not cleared")
            expectEqual(entry.fulfilled, 1, "the delivery was not counted")
            expect(entry.visits > 3, "delivering did not add goodwill")
            expect(scratch.reputation > reputationBefore, "delivering earned no reputation")
        end)
    end)

    -----------------------------------------------------------------------
    test("two delivered orders make a patron", function()
        withScratch(nil, function(scratch)
            scratch.tier = 3
            scratch.credits = 500
            ns.Inventory.Add({ id = 9403, name = "Patron Gem One", quality = 3, ilvl = 40,
                classID = 4, subclassID = 0, category = "gem", value = 300 })
            ns.Inventory.Add({ id = 9404, name = "Patron Gem Two", quality = 3, ilvl = 41,
                classID = 4, subclassID = 0, category = "gem", value = 320 })
            ns.Regulars.Remember({ name = "Patron Twin", personality = "trader", maxPay = 300,
                race = "Orc" }, 300)
            local entry = ns.Regulars.List()[1]
            entry.visits = 5

            for round = 1, 2 do
                local order = ns.Regulars.PlaceOrder(entry, "gem")
                expect(order, "order " .. round .. " was not placed")
                local record = ns.Regulars.StockFor("gem")
                expect(record, "no stock left to deliver")
                expect(ns.Customers.TrySpawn({ name = entry.name, personality = "trader",
                    returning = entry.visits, order = order, record = record,
                    orderBudget = order.budget }), "the regular did not arrive")
                expect(ns.Customers.StartNegotiation(1), "the regular could not be served")
                expect(ns.Negotiation.Accept(), "the order sale failed")
            end

            expect(entry.patron, "two deliveries did not earn patron status")
            local _, offer = ns.Regulars.Loyalty(entry.visits)
            expect(offer >= 1, "a patron lost the loyalty premium")
        end)
    end)

    -----------------------------------------------------------------------
    test("a lapsed order costs a little goodwill and nothing catastrophic", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.credits = 5000
            scratch.reputation = 200
            ns.Regulars.Remember({ name = "Forgetful", personality = "suspicious", maxPay = 100,
                race = "Orc" }, 100)
            local entry = ns.Regulars.List()[1]
            entry.visits = 4
            local order = ns.Regulars.PlaceOrder(entry)
            expect(order, "no order was placed")

            scratch.stats.shopDays = order.dueDay
            local lapsed = ns.Regulars.EndShopDay()
            expectEqual(lapsed, 1, "the deadline did not lapse the order")
            expectEqual(#ns.Regulars.Orders(), 0, "the lapsed order survived")
            expect(scratch.reputation < 200, "letting an order lapse cost nothing")
            expect(scratch.reputation >= 190, "letting an order lapse was too harsh")
            expectEqual(#ns.Regulars.List(), 1, "the regular was forgotten entirely")
            expect(ns.Regulars.List()[1].visits < 4, "goodwill did not cool")
            expect(ns.Regulars.List()[1].visits >= 1, "goodwill was wiped out")
            -- A lapse keeps them quiet for a day or two, it does not exile them.
            expectEqual(ns.Regulars.PlaceOrder(entry, "gem"), nil,
                "a soured regular asked again immediately")
        end)
    end)

    -----------------------------------------------------------------------
    test("orders survive saves, are capped and the journal omits them", function()
        local repaired = ns.DB.Normalize({
            shop = {
                orders = {
                    "junk",
                    { name = "", category = "gem" },
                    { name = "Ghost", category = "no_such_shelf", personality = "trader" },
                    { name = "Bad Face", category = "gem", personality = "no_such_archetype" },
                },
            },
        })
        expectEqual(#repaired.shop.orders, 0, "invalid orders survived normalization")

        local many = {}
        for index = 1, 6 do
            many[index] = { name = "Buyer " .. index, personality = "trader", category = "gem",
                budget = 100, placedDay = 0, dueDay = 3 }
        end
        local capped = ns.DB.Normalize({ shop = { orders = many } })
        expectEqual(#capped.shop.orders, ns.Data.Regulars.maxOrders,
            "the order list grew past its cap")

        withScratch(nil, function(scratch)
            scratch.tier = 2
            ns.Regulars.Remember({ name = "Saver", personality = "trader", maxPay = 200,
                race = "Orc" }, 200)
            local entry = ns.Regulars.List()[1]
            entry.visits = 3
            expect(ns.Regulars.PlaceOrder(entry, "gem"), "no order to save")

            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            local list = ns.DB.Get().shop.orders
            expectEqual(#list, 1, "the order did not survive a save round trip")
            expectEqual(list[1].name, "Saver", "the regular's name did not survive")
            expectEqual(list[1].category, "gem", "the wanted shelf did not survive")

            local snapshot = ns.DB.Snapshot()
            expectEqual(#snapshot.shop.orders, 0, "the journal snapshot carries order names")
        end)
    end)

    -----------------------------------------------------------------------
    test("patron status and order history survive a reload", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.credits = 500
            ns.Regulars.Remember({ name = "Durable Patron", personality = "merchant",
                maxPay = 500, race = "Human" }, 500)
            local entry = ns.Regulars.List()[1]
            entry.visits = 4
            entry.patron = true
            entry.fulfilled = 3
            local order = ns.Regulars.PlaceOrder(entry, "gem")
            expect(order and order.patron, "a patron's order was not marked as a patron order")
            -- Set after placing: a soured regular is not allowed to ask again.
            entry.souredDay = 1

            -- The normalize rebuild used to keep only identity and visits, which
            -- turned every patron back into a stranger on the next login.
            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            local saved = ns.Regulars.List()[1]
            expect(saved.patron, "patron status was lost across a save round trip")
            expectEqual(tonumber(saved.fulfilled), 3, "deliveries were lost across a save")
            expectEqual(tonumber(saved.souredDay), 1, "the sulk day was lost across a save")
            expectEqual(#ns.Regulars.Orders(), 1, "the patron order did not survive a save")
            expect(ns.Regulars.Orders()[1].patron, "the saved order lost its patron flag")

            -- A save that predates the field must not gain a phantom patron.
            local repaired = ns.DB.Normalize({ shop = { regulars = {
                { name = "Old Timer", personality = "trader", visits = 3 } } } })
            expectEqual(repaired.shop.regulars[1].patron, nil,
                "normalization invented patron status for an old save")
            expectEqual(tonumber(repaired.shop.regulars[1].fulfilled), 0,
                "normalization invented deliveries for an old save")
        end)
    end)

    -----------------------------------------------------------------------
    test("a patron's order is bigger, longer and pays more", function()
        withScratch(nil, function(scratch)
            scratch.tier = 3
            scratch.credits = 2000
            local data = ns.Data.Regulars
            ns.Regulars.Remember({ name = "Big Purse", personality = "merchant",
                maxPay = 500, race = "Human" }, 500)
            local entry = ns.Regulars.List()[1]
            entry.visits = 4
            entry.patron = true
            local day = tonumber(scratch.stats.shopDays) or 0
            local order = ns.Regulars.PlaceOrder(entry, "gem")
            expect(order, "a patron placed no order")

            local tier = ns.Data.Tier(scratch.tier)
            expectEqual(order.budget, math.floor(tier.budget * data.patronBudget),
                "a patron's order does not carry the patron budget")
            expectEqual(order.dueDay - order.placedDay, data.orderDays + data.patronDays,
                "a patron's order did not get the extra day")

            local record = ns.Inventory.Add({ id = 9410, name = "Patron Scepter", quality = 4,
                ilvl = 60, classID = 4, subclassID = 0, category = "gem", value = 500 })
            local market = ns.Market.Value(record)
            local normal = ns.Customers.TrySpawn({ name = entry.name, personality = "merchant",
                returning = 4, order = order, record = record, orderBudget = order.budget })
            local patron = ns.Customers.TrySpawn({ name = entry.name, personality = "merchant",
                returning = 4, patron = true, order = order, record = record,
                orderBudget = order.budget })
            expect(normal and patron, "the order customers did not arrive")
            expect(patron.maxPay > normal.maxPay,
                "patron status does not lift what they will pay for an order")
            expect(patron.maxPay >= math.floor(market * (data.patronPay - 0.01)),
                "the patron premium is not reaching the ceiling")
            expect(patron.patron == true, "the customer record lost the patron flag")

            -- Delivering to a patron: reputation and goodwill are both larger.
            scratch.reputation = 100
            local good = ns.Regulars.Fulfil({ name = entry.name, personality = "merchant",
                order = true }, 1000)
            expect(good, "the patron delivery was not recognised")
            expectEqual(math.floor(scratch.reputation + 0.5), 100 + data.patronRep,
                "delivering to a patron paid the wrong reputation")
        end)
    end)

    -----------------------------------------------------------------------
    test("the order card fits its own card at any font size", function()
        local W = ns.Widgets
        local function measureOf(lineHeight)
            return function(text)
                local lines = 1
                for _ in tostring(text):gmatch("\n") do lines = lines + 1 end
                return lines * lineHeight
            end
        end

        local both = { "Buyers want Gems.", "Order Wren: Gems · 2 days · 1,684 gc" }
        local keptDefault = W.FitLines(both, 46, measureOf(15))
        expectEqual(#keptDefault, 2, "a normal font dropped a line it had room for")
        expectEqual(keptDefault[2], both[2], "the order line was not the one kept")

        local keptLarge = W.FitLines(both, 46, measureOf(26))
        expectEqual(#keptLarge, 1, "a large font kept a line that does not fit")
        expectEqual(keptLarge[1], both[2], "the large font dropped the order line")

        local keptTiny = W.FitLines({ both[2] }, 8, measureOf(26))
        expectEqual(#keptTiny, 1, "the card emptied itself instead of clamping")

        local shortened = W.Shorten("Wren the Unreasonably Long", 16)
        expect(shortened:find("\226\128\166", 1, true), "a long name was not elided")
        expectEqual(W.Shorten("Wren", 16), "Wren", "a short name was changed")

        local line, days = ns.Regulars.SummaryLine({ label = "Gems", budget = 1684,
            placedDay = 0, dueDay = 2, name = "Wren", personality = "trader", category = "gem" })
        expect(line and line:find("Gems", 1, true), "the summary line lost the shelf")
        expect(line and line:find("2 days", 1, true), "the summary line lost the deadline")
        expectEqual(days, 2, "the summary line reported the wrong days left")
        expectEqual(ns.Regulars.SummaryLine(nil), nil, "a missing order produced a summary")
    end)

    -----------------------------------------------------------------------
    test("the counter streak arms a clean deal, pays it once and resets", function()
        ns.Streak.Reset()
        local limit = ns.Streak.Threshold()
        for index = 1, limit - 1 do
            ns.Streak.Hit()
            expectEqual(ns.Streak.Count(), index, "the streak did not count a landed counter")
            expectEqual(ns.Streak.Armed(), false, "the perk armed before the threshold")
        end
        ns.Streak.Hit()
        expect(ns.Streak.Armed(), "the threshold did not arm the clean deal")
        expectEqual(ns.Streak.Count(), limit, "the meter ran past its ceiling")
        expect(ns.Streak.Bonus() > 0, "an armed clean deal is worth nothing")
        expect(ns.Streak.Bonus() <= (ns.Data.Streak.maxBonus or 0.10),
            "the clean-deal bonus is not clamped")

        local bonus = ns.Streak.Consume()
        expect(bonus > 0, "spending the clean deal paid nothing")
        expectEqual(ns.Streak.Armed(), false, "the clean deal survived being spent")
        expectEqual(ns.Streak.Count(), 0, "spending the clean deal did not reset the meter")
        expectEqual(ns.Streak.Consume(), 0, "the clean deal could be spent twice")

        -- Losing the hand resets the meter but not a reward already earned.
        for _ = 1, limit do ns.Streak.Hit() end
        expect(ns.Streak.Armed(), "no clean deal to protect")
        ns.Streak.Miss()
        expectEqual(ns.Streak.Count(), 0, "a botched counter kept the streak")
        expect(ns.Streak.Armed(), "losing the streak also confiscated the earned perk")
        ns.Streak.Reset()
    end)

    -----------------------------------------------------------------------
    test("a clean deal pays over the agreed price, from the sale only", function()
        withScratch(nil, function(scratch)
            scratch.tier = 3
            scratch.credits = 1000
            scratch.shop.request = nil
            ns.Streak.Reset()
            local record = ns.Inventory.Add({ id = 9500, name = "Streak Relic", quality = 3, ilvl = 50,
                classID = 4, subclassID = 0, category = "gem", value = 400 })
            expect(record, "no stock for the streak sale")
            expect(ns.Customers.TrySpawn({ personality = "merchant" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")

            for _ = 1, ns.Streak.Threshold() do ns.Streak.Hit() end
            expect(ns.Streak.Armed(), "no clean deal armed")
            local customer = ns.Negotiation.Active()
            local amount = math.max(1, math.floor((customer.maxPay or 1) * 0.5))
            local expected = math.floor(amount * (1 + ns.Streak.Bonus()))
            local before = scratch.credits

            local previous = ns.Util.chance
            ns.Util.chance = function() return true end
            local ok, payload = ns.Negotiation.Counter(amount)
            ns.Util.chance = previous

            expect(ok and payload and payload.result == "accepted", "the counter did not land")
            expect(payload.cleanDeal, "the landed counter did not spend the clean deal")
            expect(payload.price >= expected, "the clean deal did not lift the price")
            expectEqual(scratch.credits - before, payload.price,
                "the clean deal paid something other than the sale")
            expectEqual(ns.Streak.Count(), 1, "the sale that spent the perk did not restart the streak")
            expectEqual(ns.Streak.Armed(), false, "the perk re-armed itself")

            -- A plain counter win with no perk still counts toward the meter.
            ns.Inventory.Add({ id = 9502, name = "Streak Relic II", quality = 3, ilvl = 51,
                classID = 4, subclassID = 0, category = "gem", value = 380 })
            expect(ns.Customers.TrySpawn({ personality = "merchant" }), "no second customer")
            expect(ns.Customers.StartNegotiation(1), "the second negotiation did not start")
            local second = ns.Negotiation.Active()
            ns.Util.chance = function() return true end
            local ok2, payload2 = ns.Negotiation.Counter(math.max(1, math.floor((second.maxPay or 1) * 0.5)))
            ns.Util.chance = previous
            expect(ok2 and payload2 and payload2.result == "accepted", "the second counter failed")
            expect(not payload2.cleanDeal, "a card with no armed perk paid one")
            expectEqual(ns.Streak.Count(), 2, "an ordinary win did not count toward the streak")
            ns.Streak.Reset()
        end)
    end)

    -----------------------------------------------------------------------
    test("a botched counter resets the streak in the live flow", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            ns.Streak.Reset()
            ns.Inventory.Add({ id = 9501, name = "Bungled Bangle", quality = 2, ilvl = 30,
                classID = 4, subclassID = 0, category = "gem", value = 200 })
            expect(ns.Customers.TrySpawn({ personality = "suspicious" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            for _ = 1, 3 do ns.Streak.Hit() end
            expectEqual(ns.Streak.Count(), 3, "the streak did not build")

            local customer = ns.Negotiation.Active()
            local previous = ns.Util.chance
            ns.Util.chance = function() return false end
            -- Ask exactly their ceiling: a failed roll can then only decline or
            -- walk away, never resolve into a sale on their own raised offer.
            local ok, payload = ns.Negotiation.Counter(customer.maxPay)
            ns.Util.chance = previous

            expect(ok, "a failed counter should still resolve")
            expect(payload.result == "declined" or payload.result == "left",
                "a failed counter reported a sale")
            expectEqual(ns.Streak.Count(), 0, "a botched counter kept the streak alive")
            ns.Streak.Reset()
        end)
    end)

    -----------------------------------------------------------------------
    test("the streak is session-only and never reaches a save", function()
        withScratch(nil, function(scratch)
            ns.Streak.Reset()
            for _ = 1, 3 do ns.Streak.Hit() end
            local encoded = ns.DB.Export()
            expect(not encoded:find("streak", 1, true), "the save carries streak state")
            local repaired = ns.DB.Normalize({ shop = {} })
            expectEqual(repaired.shop.streak, nil, "normalization invented streak state")
            expectEqual(repaired.shop.celebratedTier, 0, "a fresh save has no ceremony flag")
            ns.Streak.Reset()
        end)
    end)

    -----------------------------------------------------------------------
    test("a reputation tier celebrates once, survives a save and never replays", function()
        withScratch(nil, function(scratch)
            local celebrate = ns.UI and ns.UI.Celebrate
            local calls = 0
            if ns.UI then
                ns.UI.Celebrate = function() calls = calls + 1 return true end
            end

            ns.Ceremony.Forget()
            scratch.reputation = 200
            expectEqual(ns.Ceremony.Reached(), 1, "the reached tier is wrong below the second milestone")
            -- Crossing the second milestone (250) celebrates exactly once.
            ns.Shop.AddReputation(60)
            expectEqual(ns.Ceremony.Reached(), 2, "the tier did not rise")
            expectEqual(calls, 1, "crossing a tier did not celebrate exactly once")
            expectEqual(ns.Ceremony.Celebrated(), 2, "the ceremony flag was not saved")

            ns.Shop.AddReputation(30)
            expectEqual(calls, 1, "the same tier celebrated twice")

            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            expectEqual(ns.Ceremony.Celebrated(), 2, "the ceremony flag was lost across a save")
            ns.Ceremony.Sync()
            expectEqual(calls, 1, "a reload replayed the tier celebration")

            if ns.UI then ns.UI.Celebrate = celebrate end
        end)
    end)

    -----------------------------------------------------------------------
    test("a deed completion celebrates once and is not replayed", function()
        withScratch(nil, function(scratch)
            local celebrate = ns.UI and ns.UI.Celebrate
            local calls = 0
            if ns.UI then
                ns.UI.Celebrate = function() calls = calls + 1 return true end
            end

            scratch.stats.sales = 0
            ns.Achievements.Check()
            local before = calls
            -- The first sale milestone is a stat achievement and must fire the
            -- deed celebration, not just the old chat print.
            scratch.stats.sales = 5
            local unlocked = ns.Achievements.Check()
            expect(#unlocked > 0, "no achievement unlocked at five sales")
            expectEqual(calls, before + #unlocked, "deeds did not celebrate")

            ns.Achievements.Check()
            expectEqual(calls, before + #unlocked, "an already-unlocked deed celebrated again")
            if ns.UI then ns.UI.Celebrate = celebrate end
        end)
    end)

    -----------------------------------------------------------------------
    test("the wager states honest odds and is worth less than the safe offer", function()
        local personality = ns.Data.PersonalityByKey.desperate
        expect(personality and personality.gamble, "the desperate buyer cannot gamble")
        expect(personality.lines and personality.lines.wager, "the desperate buyer has no wager line")

        local best = 0
        local seen = 0
        for ceiling = 120, 900, 60 do
            for offer = 100, ceiling - 1, 40 do
                local terms = ns.Gamble.Terms({
                    personality = "desperate", offer = offer, maxPay = ceiling,
                })
                expect(terms, string.format("no wager at offer %d / ceiling %d", offer, ceiling))
                seen = seen + 1
                expect(terms.percent >= 12 and terms.percent <= 55,
                    "the stated odds left their clamp: " .. tostring(terms.percent))
                expect(terms.prize <= ceiling, "the prize exceeds their own ceiling")
                expect(terms.prize <= offer * 2, "the prize is more than twice the safe offer")
                expect(terms.prize > offer, "the win pays nothing extra")
                expect(terms.loss < offer, "the loss does not cost anything")
                local value = ns.Gamble.Value(terms)
                expect(value <= offer + 0.001,
                    string.format("the wager is not worse than accepting: %.1f vs %d", value, offer))
                if value / offer > best then best = value / offer end
            end
        end
        expect(seen > 50, "the sweep did not exercise the odds")
        -- Tempting, not free: around 94% of the safe offer when unclamped.
        expect(best > 0.90, "the wager is too punishing to ever take: " .. tostring(best))
        expect(best <= 1.0, "the wager can beat accepting outright")
    end)

    -----------------------------------------------------------------------
    test("the wager is offered once, only by a gambler with a real gap", function()
        expect(ns.Gamble.Terms({ personality = "desperate", offer = 100, maxPay = 300 }),
            "a desperate buyer with a gap has no wager")
        expectEqual(ns.Gamble.Terms({ personality = "trader", offer = 100, maxPay = 300 }), nil,
            "a non-gambling archetype offered a wager")
        expectEqual(ns.Gamble.Terms({ personality = "desperate", offer = 100, maxPay = 100 }), nil,
            "a wager was offered with nothing to gamble over")
        expectEqual(ns.Gamble.Terms({ personality = "desperate", offer = 0, maxPay = 300 }), nil,
            "a wager was offered against a zero offer")
        expectEqual(ns.Gamble.Terms({ personality = "desperate", offer = 100, maxPay = 300,
            gambled = true }), nil, "the wager could be taken twice")
        expectEqual(ns.Gamble.Terms(nil), nil, "terms were built for no customer")
    end)

    -----------------------------------------------------------------------
    test("winning the wager sells one unit at the stated ceiling", function()
        withScratch(nil, function(scratch)
            scratch.tier = 3
            scratch.credits = 1000
            -- Today's request deliberately matches the item: a flip settles at
            -- the terms it stated, so the request bonus must not inflate it.
            scratch.shop.request = {
                day = ns.Util.today(), category = "gem", bonus = 0.25, fulfilled = false,
            }
            local record = ns.Inventory.Add({ id = 9700, name = "Wager Relic", quality = 3,
                ilvl = 50, classID = 4, subclassID = 0, category = "gem", value = 400 })
            expect(record, "no stock for the wager")
            -- A large shelf (200 stacks, past any tier's capacity): the wager must
            -- still sell exactly the unit on the counter and nothing else.
            for index = 1, 200 do
                local uid = 900000 + index
                scratch.inventory[uid] = {
                    uid = uid, id = 9800 + index, name = "Filler " .. index,
                    quality = 1, ilvl = 10, classID = 4, subclassID = 0,
                    category = "gem", count = 1, value = 20,
                }
            end
            local stacksBefore = 0
            for _ in pairs(scratch.inventory) do stacksBefore = stacksBefore + 1 end

            expect(ns.Customers.TrySpawn({ personality = "desperate" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            local customer = ns.Negotiation.Active()
            customer.offer = 100
            customer.maxPay = 400
            local terms = ns.Gamble.Terms(customer)
            expect(terms, "no wager on the table")

            local before = scratch.credits
            local previous = ns.Util.chance
            ns.Util.chance = function() return true end
            local ok, payload = ns.Negotiation.Wager()
            ns.Util.chance = previous

            expect(ok and payload, "the wager did not resolve")
            expect(payload.won, "a winning roll lost")
            expectEqual(payload.price, terms.prize, "the win did not pay the stated prize")
            expectEqual(scratch.credits - before, payload.price,
                "the wager paid something other than one sale")
            expect(scratch.shop.request.fulfilled, "the winning wager did not satisfy the request")
            expectEqual(scratch.inventory[customer.itemUid], nil, "the sold unit stayed in stock")
            local stacksAfter = 0
            for _ in pairs(scratch.inventory) do stacksAfter = stacksAfter + 1 end
            expectEqual(stacksBefore - stacksAfter, 1, "the wager removed more than one stack")
            expectEqual(ns.Negotiation.Active(), nil, "the customer stayed at the counter")
            expectEqual(ns.Negotiation.Wager(), false, "a second wager was allowed")
        end)
    end)

    -----------------------------------------------------------------------
    test("losing the wager pays the discount and stings standing, never credits", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.credits = 500
            scratch.reputation = 100
            scratch.shop.request = nil
            ns.Inventory.Add({ id = 9701, name = "Wager Relic II", quality = 3, ilvl = 50,
                classID = 4, subclassID = 0, category = "gem", value = 400 })
            expect(ns.Customers.TrySpawn({ personality = "desperate" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            local customer = ns.Negotiation.Active()
            customer.offer = 100
            customer.maxPay = 400
            local terms = ns.Gamble.Terms(customer)
            expect(terms, "no wager on the table")

            local repCalls = {}
            local realAdd = ns.Shop.AddReputation
            ns.Shop.AddReputation = function(amount)
                repCalls[#repCalls + 1] = amount
                return realAdd(amount)
            end
            local before = scratch.credits
            local previous = ns.Util.chance
            ns.Util.chance = function() return false end
            local ok, payload = ns.Negotiation.Wager()
            ns.Util.chance = previous
            ns.Shop.AddReputation = realAdd

            expect(ok and payload, "the losing wager did not resolve")
            expect(not payload.won, "a losing roll won")
            expectEqual(payload.price, terms.loss, "the loss did not pay the stated discount")
            expect(payload.price < terms.offer, "the loss paid at least the safe offer")
            expectEqual(scratch.credits - before, payload.price,
                "the lost wager moved credits outside the sale")
            expectEqual(scratch.inventory[customer.itemUid], nil, "the sold unit stayed in stock")
            local sting = repCalls[#repCalls] or 0
            expectEqual(sting, -terms.sting, "a lost wager did not cost the stated standing")
            expect(scratch.reputation >= 0, "the sting pushed reputation below zero")
        end)
    end)

    -----------------------------------------------------------------------
    test("a used wager survives a reload without a new save field", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.shop.request = nil
            local record = ns.Inventory.Add({ id = 9702, name = "Wager Relic III", quality = 2,
                ilvl = 30, classID = 4, subclassID = 0, category = "gem", value = 300 })
            expect(record, "no stock for the reload test")
            expect(ns.Customers.TrySpawn({ personality = "desperate" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            local customer = ns.Negotiation.Active()
            customer.offer = 100
            customer.maxPay = 400
            expect(ns.Gamble.Terms(customer), "no wager before the reload")
            customer.gambled = true

            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            local restored = ns.DB.Get().shop.current
            expect(restored, "the saved customer was dropped")
            expect(restored.gambled == true, "the used wager did not survive the save")
            expectEqual(ns.Gamble.Terms(restored), nil, "a reload allowed the same wager again")

            -- Nothing new is written to the shop table itself: the flag lives on
            -- the customer the save already carries.
            local clean = ns.DB.Normalize({ shop = {} })
            expectEqual(clean.shop.wager, nil, "the wager invented a saved shop field")
            expectEqual(clean.shop.current, nil, "normalization invented a customer")
        end)
    end)

    -----------------------------------------------------------------------
    test("the wager never pays without a customer or a unit", function()
        withScratch(nil, function(scratch)
            scratch.credits = 500
            expectEqual(ns.Negotiation.Wager(), false, "a wager resolved with nobody at the counter")
            expectEqual(scratch.credits, 500, "a wager paid with nobody at the counter")

            ns.Inventory.Add({ id = 9703, name = "Wager Relic IV", quality = 2, ilvl = 30,
                classID = 4, subclassID = 0, category = "gem", value = 300 })
            expect(ns.Customers.TrySpawn({ personality = "desperate" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            local customer = ns.Negotiation.Active()
            customer.offer = 100
            customer.maxPay = 400
            scratch.inventory[customer.itemUid] = nil
            local ok = ns.Negotiation.Wager()
            expectEqual(ok, false, "a wager paid for a unit that no longer exists")
            expectEqual(scratch.credits, 500, "the failed wager still paid")
        end)
    end)

    -----------------------------------------------------------------------
    -- The A-board (plan item #4)
    -----------------------------------------------------------------------

    test("the a-board offers stocked lines with a lift inside its data band", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.inventory = {}
            -- The sign cannot advertise an empty shelf.
            expectEqual(#ns.Board.Candidates(), 0, "an empty shop was offered a board")

            ns.Inventory.Add({ id = 9110, name = "Board Bolt", quality = 2, ilvl = 20,
                classID = 7, subclassID = 5, category = "cloth", value = 40 })
            ns.Inventory.Add({ id = 9111, name = "Board Gem", quality = 2, ilvl = 20,
                classID = 3, subclassID = 0, category = "gem", value = 90 })

            local first = ns.Board.Candidates()
            expectEqual(#first, 2, "two stocked lines did not fill the board")
            local second = ns.Board.Candidates()
            expectEqual(second[1].key, first[1].key, "the board changed between reads on one day")
            expectEqual(second[2].key, first[2].key, "the second line changed between reads")
            expect(first[1].key ~= first[2].key, "the board offered the same line twice")
            for _, placard in ipairs(first) do
                local def = ns.Data.BoardByCategory[placard.key]
                expect(def, "the board offered a category with no placard")
                expect(placard.key == "cloth" or placard.key == "gem",
                    "the board offered a line that is not on the shelf: " .. tostring(placard.key))
                expect(placard.bonus >= def.low and placard.bonus <= def.high,
                    "the lift left its data band: " .. tostring(placard.bonus))
                expectEqual(placard.percent, math.floor(placard.bonus * 100 + 0.5),
                    "the stated percent is not the lift that is paid")
            end
        end)
    end)

    test("the a-board is chalked once a day and survives a reload", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.inventory = {}
            ns.Inventory.Add({ id = 9112, name = "Board Bolt II", quality = 2, ilvl = 20,
                classID = 7, subclassID = 5, category = "cloth", value = 40 })
            ns.Inventory.Add({ id = 9113, name = "Board Gem II", quality = 2, ilvl = 20,
                classID = 3, subclassID = 0, category = "gem", value = 90 })

            local candidates = ns.Board.Candidates()
            expectEqual(#candidates, 2, "the board did not fill up")
            local pick = candidates[1]
            local ok, placard = ns.Board.Chalk(pick.key)
            expect(ok and placard, "the first chalk of the day failed")
            expectEqual(ns.Board.Active().key, pick.key, "the chalked line is not active")

            local again, why = ns.Board.Chalk(candidates[2].key)
            expectEqual(again, false, "a second chalk on the same day was allowed")
            expect(type(why) == "string", "the refusal has no reason attached")
            expectEqual(ns.Board.Chalk("nonsense"), false, "a line that was not offered was chalked")

            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            local restored = ns.DB.Get().shop.board
            expect(restored, "the chalked board did not survive the save")
            expectEqual(restored.key, pick.key, "the chalked line changed across the save")
            expectEqual(restored.day, ns.Util.today(), "the saved board lost its day")
            expectEqual(restored.bonus, nil, "the board saved a number it should derive")
            expect(ns.Board.Active(), "the reloaded board is not active")

            -- A board from an earlier day stops counting without writing anything.
            ns.DB.Get().shop.board = { day = "1999-01-01", key = pick.key }
            expectEqual(ns.Board.Active(), nil, "a stale board stayed active")
            expectEqual(ns.Board.Bonus({ category = pick.key }), 0, "a stale board paid a lift")
            expectEqual(ns.Board.Traffic(), 1, "a stale board still shortened the wait")

            -- Edited saves: junk is dropped, never trusted, and a valid line is kept.
            local junk = ns.DB.Normalize({ shop = { board = { day = "2026-01-01", key = "nonsense" } } })
            expectEqual(junk.shop.board, nil, "a junk board survived normalization")
            local good = ns.DB.Normalize({ shop = { board = { day = "2026-01-01", key = pick.key } } })
            expectEqual(good.shop.board and good.shop.board.key, pick.key, "a valid board was dropped")
            local old = ns.DB.Normalize({ shop = {} })
            expectEqual(old.shop.board, nil, "an old save invented a board")
        end)
    end)

    test("a featured sale pays the chalked lift and removes one unit", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.credits = 500
            scratch.inventory = {}
            -- A request for a different line, so the lift measured here is the board's.
            scratch.shop.request = {
                day = ns.Util.today(), category = "gem", bonus = 0.2, fulfilled = false,
            }
            local record = ns.Inventory.Add({ id = 9114, name = "Board Bolt III", quality = 2,
                ilvl = 20, classID = 7, subclassID = 5, category = "cloth", value = 40 })
            expect(record, "no stock for the board sale")
            local candidates = ns.Board.Candidates()
            expectEqual(#candidates, 1, "one stocked line did not make a one-line board")
            expectEqual(candidates[1].key, "cloth", "the board did not offer the stocked line")
            expect(ns.Board.Chalk(candidates[1].key), "the shop could not chalk its line")

            expect(ns.Customers.TrySpawn({ personality = "trader" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            local customer = ns.Negotiation.Active()
            expectEqual(customer.itemUid, record.uid, "the customer did not take the stocked unit")
            customer.offer = 100
            local sales = scratch.stats.sales or 0
            local before = scratch.credits

            local ok, payload = ns.Negotiation.Accept()
            expect(ok and payload, "the featured sale did not complete")
            local expected = math.max(1, ns.Util.floor(100 * (1 + candidates[1].bonus)))
            expectEqual(payload.price, expected, "the sale did not pay the chalked lift")
            expect(payload.price > 100, "the board paid nothing at all")
            expectEqual(before + payload.price, scratch.credits, "the wallet moved outside the sale")
            expectEqual(scratch.stats.sales, sales + 1, "the featured sale was not counted")
            expectEqual(scratch.inventory[record.uid], nil, "the featured unit stayed in stock")
            -- Achievements can add their own line right after the sale, so look
            -- at the last few sale rows rather than assuming the first one.
            local said = false
            for _, entry in ipairs(ns.History.List("sale", 3)) do
                if entry.detail and entry.detail:find("A-board", 1, true) then said = true end
            end
            expect(said, "the ledger does not say the board paid")
        end)
    end)

    test("the a-board never inflates a flat wager", function()
        withScratch(nil, function(scratch)
            scratch.tier = 3
            scratch.credits = 1000
            scratch.inventory = {}
            scratch.shop.request = {
                day = ns.Util.today(), category = "gem", bonus = 0.2, fulfilled = false,
            }
            ns.Inventory.Add({ id = 9115, name = "Board Relic", quality = 3, ilvl = 40,
                classID = 4, subclassID = 0, category = "cloth", value = 300 })
            local candidates = ns.Board.Candidates()
            expect(candidates[1] and ns.Board.Chalk(candidates[1].key), "the board was not chalked")

            expect(ns.Customers.TrySpawn({ personality = "desperate" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            local customer = ns.Negotiation.Active()
            customer.offer = 100
            customer.maxPay = 400
            local terms = ns.Gamble.Terms(customer)
            expect(terms, "no wager on the table")

            local previous = ns.Util.chance
            ns.Util.chance = function() return true end
            local ok, payload = ns.Negotiation.Wager()
            ns.Util.chance = previous

            expect(ok and payload and payload.won, "the winning wager did not resolve")
            expectEqual(payload.price, terms.prize, "the board inflated the wager's quoted prize")
        end)
    end)

    test("the a-board brings buyers in without changing what they bring", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.inventory = {}
            ns.Inventory.Add({ id = 9116, name = "Steer Cloth", quality = 2, ilvl = 20,
                classID = 7, subclassID = 5, category = "cloth", value = 40 })
            ns.Inventory.Add({ id = 9117, name = "Steer Gem", quality = 2, ilvl = 20,
                classID = 3, subclassID = 0, category = "gem", value = 90 })

            local function sample()
                local counts = { cloth = 0, gem = 0 }
                for _ = 1, 400 do
                    scratch.shop.waiting = {}
                    scratch.shop.current = nil
                    if ns.Customers.TrySpawn({ personality = "trader" }) then
                        local customer = scratch.shop.waiting[1]
                        local record = customer and scratch.inventory[customer.itemUid]
                        if record then
                            counts[record.category] = (counts[record.category] or 0) + 1
                        end
                    end
                end
                return counts
            end

            local normal = ns.Shop.ArrivalInterval()
            expectEqual(ns.Board.Traffic(), 1, "an unchalked board changed the wait for a customer")
            local plain = sample()
            expect(plain.gem > 20, "the trader never looked at gems at all")

            local gem = nil
            for _, placard in ipairs(ns.Board.Candidates()) do
                if placard.key == "gem" then gem = placard end
            end
            expect(gem, "the board did not offer gems")
            expect(ns.Board.Chalk("gem"), "the gem line was not chalked")

            -- Advertising is footfall: the wait shrinks by exactly the data value.
            expectEqual(ns.Board.Traffic(), ns.Data.BoardTraffic,
                "the chalked board does not state the traffic it applies")
            local advertised = ns.Shop.ArrivalInterval()
            expect(advertised < normal, "the chalked board did not shorten the wait for a customer")
            expect(math.abs(advertised - normal * ns.Data.BoardTraffic) < 0.001,
                "the wait was not scaled by the data value")

            -- And the pick is untouched: the same trader brings the same mix.
            local featured = sample()
            expect(math.abs(featured.gem - plain.gem) < 30,
                string.format("the board changed which item customers bring (gem %d before, %d after)",
                    plain.gem, featured.gem))
            scratch.shop.waiting = {}
            scratch.shop.current = nil
        end)
    end)

    test("an unchalked day pays the plain offer and steers nothing", function()
        withScratch(nil, function(scratch)
            scratch.tier = 2
            scratch.credits = 500
            scratch.inventory = {}
            scratch.shop.request = {
                day = ns.Util.today(), category = "gem", bonus = 0.2, fulfilled = false,
            }
            local record = ns.Inventory.Add({ id = 9118, name = "Plain Bolt", quality = 2,
                ilvl = 20, classID = 7, subclassID = 5, category = "cloth", value = 40 })
            expect(record, "no stock")
            expectEqual(ns.Board.Active(), nil, "a board appeared without being chalked")
            expectEqual(ns.Board.Bonus(record), 0, "an unchalked board paid a lift")
            expectEqual(ns.Board.Traffic(), 1, "an unchalked board shortened the wait")
            expect(#ns.Board.Candidates() > 0, "a stocked shop had no board to offer")

            expect(ns.Customers.TrySpawn({ personality = "trader" }), "no customer")
            expect(ns.Customers.StartNegotiation(1), "the negotiation did not start")
            local customer = ns.Negotiation.Active()
            customer.offer = 100
            local ok, payload = ns.Negotiation.Accept()
            expect(ok and payload, "the plain sale did not complete")
            expectEqual(payload.price, 100, "an unchalked day did not pay the plain offer")
            expectEqual(scratch.inventory[record.uid], nil, "the plain unit stayed in stock")
        end)
    end)

    -----------------------------------------------------------------------
    -- The Curator's Request (plan item #5)
    -----------------------------------------------------------------------

    local function stockFor(theme, quality)
        for index, slot in ipairs(theme.slots or {}) do
            ns.Inventory.Add({
                id = 7200 + index,
                name = "Curator Piece " .. tostring(index) .. " " .. tostring(slot.category),
                quality = quality or 2,
                ilvl = 24,
                classID = 15, subclassID = 0,
                category = slot.category,
                value = 140 + index * 10,
            })
        end
    end

    test("the curator asks for a coherent trio that rotates every week", function()
        local data = ns.Data.Curator
        expect(type(data) == "table" and #data.themes >= 4, "expected at least four curator themes")
        local seen, themes = {}, {}
        for _, theme in ipairs(data.themes) do
            expect(type(theme.key) == "string" and not themes[theme.key],
                "a curator theme has no unique key")
            themes[theme.key] = true
            expect(type(theme.name) == "string" and type(theme.blurb) == "string",
                "a curator theme is missing its copy")
            expectEqual(#(theme.slots or {}), 3, "a curator theme must ask for three pieces")
            for _, slot in ipairs(theme.slots) do
                expect(ns.Data.CategoryIcons[slot.category],
                    "a curator slot asks for an unknown category: " .. tostring(slot.category))
                expect(not seen[slot.category], "a category is asked for by two themes")
                expect(type(slot.label) == "string" and type(slot.note) == "string",
                    "a curator slot is missing its label")
                seen[slot.category] = true
            end
        end
        local count = 0
        for _, _ in pairs(seen) do count = count + 1 end
        expectEqual(count, 12, "the themes do not cover every stock category")
        expect((data.minQuality or 0) >= 2, "the request must ask for quality 2 or better")
        expect((data.cap or 0) >= 1 and (data.perCompletion or 0) > 0,
            "the commission perk must be positive and capped")

        -- The rotation is a cycle: every theme is seen before any repeats, and
        -- the same week always asks for the same trio.
        local week = ns.Curator.Week()
        local current = ns.Curator.Theme(week)
        expect(current, "no theme for this week")
        local visited, distinct = {}, 0
        for offset = 0, #data.themes - 1 do
            local theme = ns.Curator.Theme(week + offset)
            expect(theme, "the rotation ran out of themes")
            if not visited[theme.key] then distinct = distinct + 1 end
            visited[theme.key] = true
        end
        expectEqual(distinct, #data.themes, "the rotation repeated itself before seeing every theme")
        expectEqual(ns.Curator.Theme(week + #data.themes).key, current.key,
            "the rotation did not come back around")
        expectEqual(ns.Curator.Theme(week).key, current.key, "the same week asked for two different themes")
        local left = ns.Curator.DaysLeft()
        expect(left >= 0 and left < (data.weekDays or 7), "days left is outside the week")
    end)

    test("a curator piece leaves stock and pays standing, never credits", function()
        local theme = ns.Curator.Theme()
        withScratch(function(scratch)
            scratch.credits = 40000
            scratch.settings.macroJournal = false
            scratch.inventory = {}
            ns.Campaign.Pay()
            stockFor(theme)
        end, function(scratch)
            local slot = theme.slots[1]
            local key = slot.category
            local beforeStock = ns.Inventory.Count()
            local beforeCredits = scratch.credits
            local beforeRep = scratch.reputation or 0
            expect(not ns.Curator.Donated(key), "the request started already filled")

            local ok, record = ns.Curator.Donate(key)
            expect(ok, "donating a wanted piece failed: " .. tostring(record))
            expectEqual(ns.Inventory.Count(), beforeStock - 1, "the donation did not consume stock")
            expectEqual(scratch.credits, beforeCredits, "the donation created credits")
            expect((scratch.reputation or 0) > beforeRep, "the donation paid no standing")
            expect(ns.Curator.Donated(key), "the slot did not record the piece")
            expectEqual(ns.Curator.Count(), 1, "the request count did not advance")
            expectEqual(ns.Curator.Donate(key), false, "the same slot was filled twice")

            -- A piece from another theme is not what this week asks for.
            local foreign
            for _, other in ipairs(ns.Data.Curator.themes) do
                if other.key ~= theme.key then foreign = other.slots[1].category end
            end
            ns.Inventory.Add({
                id = 7299, name = "A Piece Nobody Asked For", quality = 2, ilvl = 24,
                classID = 15, subclassID = 0, category = foreign, value = 200,
            })
            local refused, why = ns.Curator.Donate(foreign)
            expectEqual(refused, false, "the curator accepted a piece it did not ask for")
            expect(type(why) == "string" and why:find("not asking for that", 1, true),
                "the refusal does not say why: " .. tostring(why))

            -- A counterfeit is never museum material, exactly as the collection
            -- itself refuses one.
            scratch.inventory = {}
            ns.Inventory.Add({
                id = 7298, name = "A Very Convincing Copy", quality = 2, ilvl = 24,
                classID = 15, subclassID = 0, category = theme.slots[2].category,
                value = 300,
            }, { counterfeit = true })
            expectEqual(ns.Curator.Donate(theme.slots[2].category), false,
                "a counterfeit filled a curator slot")
        end)
    end)

    test("three curator pieces complete the request and pay the perk once", function()
        local theme = ns.Curator.Theme()
        withScratch(function(scratch)
            scratch.credits = 40000
            scratch.settings.macroJournal = false
            scratch.inventory = {}
            ns.Campaign.Pay()
            stockFor(theme)
        end, function(scratch)
            local beforeBonus = ns.Campaign.OfferBonus()
            for _, slot in ipairs(theme.slots) do
                local ok = ns.Curator.Donate(slot.category)
                expect(ok, "donating " .. tostring(slot.category) .. " failed")
            end
            expect(ns.Curator.Completed(), "the request did not complete at three of three")
            expectEqual(ns.Curator.Done(), 1, "the finished commission was not counted")
            local plaque = ns.Curator.LastDone()
            expect(plaque and plaque.theme == theme.key, "the display was not recorded")
            expectEqual(#(plaque.pieces or {}), 3, "the display does not name three pieces")

            local per = ns.Data.Curator.perCompletion
            expect(math.abs(ns.Curator.Bonus() - per) < 1e-9, "the perk is not the data value")
            expect(math.abs(ns.Campaign.OfferBonus() - (beforeBonus + per)) < 1e-9,
                "the curator perk never reached customer offers")
            expectEqual(ns.Curator.Donate(theme.slots[1].category), false,
                "a completed request accepted another piece")

            -- The perk stops at the cap: a save kept for a year cannot farm it.
            ns.Curator.State().done = 99
            local cap = ns.Data.Curator.cap
            expect(math.abs(ns.Curator.Bonus() - cap * per) < 1e-9, "the perk was not capped")
            expect(ns.Campaign.OfferBonus() <= 1, "the offer bonus left the economy")
            ns.Curator.State().done = 1
        end)
    end)

    test("a curator request expires with the week and keeps what it paid", function()
        local theme = ns.Curator.Theme()
        withScratch(function(scratch)
            scratch.credits = 40000
            scratch.settings.macroJournal = false
            scratch.inventory = {}
            ns.Campaign.Pay()
            stockFor(theme)
        end, function(scratch)
            expect(ns.Curator.Donate(theme.slots[1].category), "first piece failed")
            expect(ns.Curator.Donate(theme.slots[2].category), "second piece failed")
            expectEqual(ns.Curator.Count(), 2, "two pieces were not counted")
            local bonus = ns.Curator.Bonus()

            -- A save made last week: the first read starts a fresh request.
            local record = ns.Curator.State()
            record.week = record.week - 1
            expectEqual(ns.Curator.Count(), 0, "last week's pieces still count")
            expectEqual(ns.Curator.Donated(theme.slots[1].category), nil,
                "last week's donation survived the turn of the week")
            expectEqual(next(record.donated), nil, "the old slots were not cleared")
            expect(math.abs(ns.Curator.Bonus() - bonus) < 1e-9,
                "the turn of the week cost the earned perk")
            expectEqual(ns.Curator.Done(), 0, "an unfinished request counted as a commission")

            -- The new week asks for a fresh trio and accepts it.
            local fresh = ns.Curator.Theme()
            stockFor(fresh)
            for _, slot in ipairs(fresh.slots) do
                expect(ns.Curator.Donate(slot.category), "the fresh request refused " .. slot.category)
            end
            expect(ns.Curator.Completed(), "the fresh request did not complete")
            expectEqual(ns.Curator.Done(), 1, "the fresh commission was not counted")
        end)
    end)

    test("a curator request reloads from a save and junk state is cleaned", function()
        local theme = ns.Curator.Theme()
        withScratch(function(scratch)
            scratch.credits = 40000
            scratch.settings.macroJournal = false
            scratch.inventory = {}
            ns.Campaign.Pay()
            stockFor(theme)
        end, function(scratch)
            local key = theme.slots[1].category
            expect(ns.Curator.Donate(key), "the donation failed")
            local encoded = ns.DB.Export()
            expect(ns.DB.Import(encoded, true), "the export did not import")
            expectEqual(ns.Curator.Count(), 1, "the request did not survive the reload")
            expect(ns.Curator.Donated(key), "the donated slot was lost in the save")
            local restored = ns.DB.Get().museum.curator
            expect(restored and restored.week == ns.Curator.Week(), "the saved request lost its week")
            expectEqual(restored.done, 0, "a saved request invented a commission")

            -- Edited saves: unknown slots go, known ones stay, junk plaque goes.
            local junk = ns.DB.Normalize({ museum = { curator = {
                week = "nonsense", done = -5,
                donated = { nothing = { name = "x" }, mystery = { name = "y" } },
                lastDone = { theme = "nonsense", pieces = { 1, 2, 3 } },
            } } })
            expectEqual(junk.museum.curator.week, 0, "a junk week was kept")
            expectEqual(junk.museum.curator.done, 0, "a negative count was kept")
            expectEqual(junk.museum.curator.donated.nothing, nil, "an unknown slot survived")
            expectEqual(junk.museum.curator.lastDone, nil, "a junk display survived")

            local good = ns.DB.Normalize({ museum = { curator = {
                week = 12, done = 2,
                donated = { [key] = { name = "A Real Piece", quality = 3, at = 5 } },
                lastDone = { theme = theme.key, week = 11, pieces = { "One", "Two", "Three" } },
            } } })
            expectEqual(good.museum.curator.week, 12, "a valid week was dropped")
            expectEqual(good.museum.curator.done, 2, "a valid count was dropped")
            expect(good.museum.curator.donated[key], "a valid slot was dropped")
            expectEqual(good.museum.curator.donated[key].name, "A Real Piece", "the piece name was lost")
            expect(good.museum.curator.lastDone and good.museum.curator.lastDone.theme == theme.key,
                "a valid display was dropped")

            -- Saves older than this feature gain an empty request, nothing more.
            local old = ns.DB.Normalize({ museum = { unlocked = true } })
            expect(old.museum.curator and old.museum.curator.week == 0,
                "an old save did not gain an empty request")
            expectEqual(old.museum.curator.done, 0, "an old save invented commissions")
            expectEqual(next(old.museum.curator.donated), nil, "an old save invented donations")
        end)
    end)

    test("the curator stays shut until the first debt payment", function()
        local theme = ns.Curator.Theme()
        withScratch(function(scratch)
            scratch.settings.macroJournal = false
            scratch.inventory = {}
            scratch.campaign.payments = 0
            scratch.museum.unlocked = false
            scratch.museum.completed = false
            scratch.regular.unlocked = false
            stockFor(theme)
        end, function(scratch)
            expectEqual(ns.Curator.Unlocked(), false, "the curator opened before the first payment")
            local ok, why = ns.Curator.Donate(theme.slots[1].category)
            expectEqual(ok, false, "a locked curator accepted a piece")
            expect(type(why) == "string" and why:find("first debt payment", 1, true),
                "the refusal does not say why: " .. tostring(why))
            for _, slot in ipairs(ns.Curator.Slots()) do
                expectEqual(slot.donated, nil, "a locked request recorded a donation")
                expectEqual(slot.ready, nil, "a locked request offered a piece")
            end
            expectEqual(ns.Curator.Bonus(), 0, "a locked curator paid a bonus")

            scratch.credits = 40000
            expect(ns.Campaign.Pay(), "the first payment failed")
            expect(ns.Curator.Unlocked(), "the curator did not open after the first payment")
        end)
    end)

    return results
end

function D.Report()
    local results = D.Run()
    local passed, failed = 0, 0
    for _, result in ipairs(results) do
        if result.ok then
            passed = passed + 1
            ns.Print("|cff7bd66bPASS|r " .. result.name)
        else
            failed = failed + 1
            ns.Print("|cffff5555FAIL|r " .. result.name .. " — " .. tostring(result.error))
        end
    end
    ns.Print(string.format("Diagnostics: |cff7bd66b%d passed|r, %s%d failed|r", passed,
        failed > 0 and "|cffff5555" or "|cff888888", failed))
    return results, passed, failed
end
