--[[ Goblin Pawn Stars -------------------------------------------------------
    Modules/Curator.lua
    The Curator's Request. Once a week the museum asks for a themed trio; the
    shop either keeps three eligible pieces long enough to hand them over or it
    does not. A finished request becomes a display in the collection and a small
    permanent offer bonus, capped so it can never outgrow the museum itself.

    State is four fields on the existing museum record: the week the donations
    belong to, the (at most three) filled slots, the number of commissions ever
    finished, and the last plaque. A week that has turned is one integer
    compare, so expiry needs no timer and nothing polls.

    Cost: one bounded pass over the inventory when a slot is donated or asked
    about, one integer compare per read, no per-frame work.
--------------------------------------------------------------------------- ]]

local ADDON, ns = ...
local U = ns.Util
local DB = ns.DB
local C = {}
ns.Curator = C

local function def()
    return ns.Data.Curator
end

local function clampInt(value, low, high)
    value = math.floor(tonumber(value) or low)
    if value < low then return low end
    if value > high then return high end
    return value
end

--[[ The real calendar day behind U.today(), as days since 1970-01-01, so a
     "week" is seven actual days rather than seven rows of a made-up calendar.
     Pure arithmetic: no clock reads, nothing to keep in sync. ]]
local function dayNumber(day)
    local y, m, d = tostring(day or ""):match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return 0 end
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    if m <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yearOfEra = y - era * 400
    local monthPart = (m + 9) % 12
    local dayOfYear = math.floor((153 * monthPart + 2) / 5) + d - 1
    local dayOfEra = yearOfEra * 365 + math.floor(yearOfEra / 4) - math.floor(yearOfEra / 100) + dayOfYear
    return era * 146097 + dayOfEra - 719468
end

function C.Week(day)
    return math.floor(dayNumber(day or U.today()) / 7)
end

-- Days until the request rotates, counting today as one of the remaining days.
function C.DaysLeft(day)
    local span = math.max(1, math.floor(tonumber(def().weekDays) or 7))
    local today = dayNumber(day or U.today())
    return span - (today % span) - 1
end

local function themes()
    return def().themes or {}
end

--[[ The theme for a week. A straight rotation, not a roll: every theme is seen
     before any repeats, and two players in the same week are asked for the same
     trio. ]]
function C.Theme(week)
    local list = themes()
    if #list == 0 then return nil end
    local index = (math.floor(tonumber(week) or C.Week()) % #list) + 1
    return list[index]
end

local function state()
    local db = DB.Get()
    if type(db.museum) ~= "table" then db.museum = { donated = {}, completed = false, unlocked = false } end
    local museum = db.museum
    if type(museum.curator) ~= "table" then
        museum.curator = { week = 0, donated = {}, done = 0 }
    end
    local record = museum.curator
    if type(record.donated) ~= "table" then record.donated = {} end
    record.done = clampInt(record.done, 0, 1000)
    return record
end

function C.State()
    return state()
end

--[[ The whole expiry rule: a request belongs to the week it was started in.
     Nothing runs on a tick; the first read after the week turns clears the
     slots, and the finished commissions stay. ]]
function C.Sync()
    local record = state()
    local week = C.Week()
    if record.week ~= week then
        record.week = week
        record.donated = {}
    end
    return record
end

function C.Unlocked()
    local db = DB.Get()
    if db.campaign and (db.campaign.payments or 0) >= 1 then return true end
    if ns.Museum and ns.Museum.Unlocked() then return true end
    return false
end

function C.Donated(key)
    if not key then return nil end
    return C.Sync().donated[key]
end

function C.Total()
    local theme = C.Theme()
    return theme and #(theme.slots or {}) or 0
end

function C.Count()
    local record = C.Sync()
    local theme = C.Theme(record.week)
    if not theme then return 0 end
    local count = 0
    for _, slot in ipairs(theme.slots or {}) do
        if record.donated[slot.category] then count = count + 1 end
    end
    return count
end

function C.Completed()
    local total = C.Total()
    return total > 0 and C.Count() >= total
end

--[[ The cheapest eligible piece is offered first, exactly like the museum
     itself: a request never quietly throws away the shop's best stock. ]]
function C.Eligible(key)
    if not key or not C.Unlocked() then return nil end
    local record = C.Sync()
    if record.donated[key] then return nil end
    local minQuality = tonumber(def().minQuality) or 2

    local best
    for _, item in pairs(DB.Get().inventory or {}) do
        if item and item.category == key
            and (tonumber(item.quality) or 1) >= minQuality
            and not item.counterfeit then
            local value = ns.Market.Value(item)
            if not best or value < best.value then
                best = { record = item, value = value }
            end
        end
    end
    return best and best.record or nil
end

--[[ How a slot reads right now: what it asks for, whether it is filled, and
     what the shop could put in it. Used by the panel and its tooltips. ]]
function C.Slots()
    local record = C.Sync()
    local theme = C.Theme(record.week)
    local out = {}
    if not theme then return out end
    for index, slot in ipairs(theme.slots or {}) do
        local donated = record.donated[slot.category]
        out[index] = {
            index = index,
            key = slot.category,
            label = slot.label,
            note = slot.note,
            icon = ns.Data.CuratorIcon(slot.category),
            donated = donated,
            ready = (not donated) and C.Unlocked() and C.Eligible(slot.category) or nil,
        }
    end
    return out
end

function C.Done()
    return C.Sync().done
end

function C.LastDone()
    local record = C.Sync()
    return record.lastDone
end

--[[ The permanent perk: one small slice of offer bonus per finished commission,
     capped in data so a player cannot farm the museum into a runaway economy. ]]
function C.Bonus()
    local cap = math.max(0, math.floor(tonumber(def().cap) or 0))
    local per = tonumber(def().perCompletion) or 0
    local done = math.min(cap, C.Done())
    return done * per
end

function C.NextCompletionBonus()
    local cap = math.max(0, math.floor(tonumber(def().cap) or 0))
    local per = tonumber(def().perCompletion) or 0
    if C.Done() >= cap then return 0 end
    return per
end

local function perkText()
    local percent = math.floor((tonumber(def().perCompletion) or 0) * 100 + 0.5)
    return string.format("+%d%% customer offers, permanently", percent)
end

function C.PerkText()
    return perkText()
end

--[[ Hand one piece to the curator. It consumes a real virtual stock unit — the
     only thing the perk is ever paid with — and pays standing, never credits.
     Returns ok, record, completed. ]]
function C.Donate(key)
    local record = C.Sync()
    local theme = C.Theme(record.week)
    if not theme then return false, "The curator has no request this week." end
    if not C.Unlocked() then return false, "The museum opens after the first debt payment." end

    local slot
    for _, entry in ipairs(theme.slots or {}) do
        if entry.category == key then slot = entry break end
    end
    if not slot then return false, "The curator is not asking for that." end
    if record.donated[key] then return false, "That part of the request is already filled." end

    local item = C.Eligible(key)
    if not item then
        return false, "You need a non-counterfeit " .. tostring(slot.note or key) .. " in stock."
    end
    if not ns.Inventory.Remove(item.uid, 1) then
        return false, "That piece is no longer in stock."
    end

    record.donated[key] = {
        name = item.name,
        icon = item.icon,
        quality = item.quality,
        at = U.now(),
    }
    if ns.Shop and ns.Shop.AddReputation then
        ns.Shop.AddReputation(tonumber(def().repPerPiece) or 0)
    end
    ns.History.Add({
        kind = "museum",
        text = "Gave " .. tostring(item.name) .. " to " .. tostring(def().name or "the curator"),
        amount = 0,
        icon = item.icon,
        detail = slot.label,
    })

    local completed = C.Count() >= #(theme.slots or {})
    if completed then
        record.done = record.done + 1
        record.lastDone = {
            theme = theme.key,
            week = record.week,
            pieces = {},
        }
        for index, entry in ipairs(theme.slots or {}) do
            local donated = record.donated[entry.category]
            record.lastDone.pieces[index] = donated and donated.name or entry.label
        end
        if ns.Shop and ns.Shop.AddReputation then
            ns.Shop.AddReputation(tonumber(def().repOnComplete) or 0)
        end
        ns.History.Add({
            kind = "museum",
            text = tostring(theme.name) .. " is complete",
            amount = 0,
            icon = ns.Data.CuratorIcon((theme.slots or {})[1] and theme.slots[1].category or "misc"),
            detail = (record.done <= (tonumber(def().cap) or 0)) and perkText() or "the curator owes you a favour",
        })
        if ns.UI and ns.UI.Toast then
            ns.UI.Toast(string.format("%s · %s", theme.name or "The request is complete",
                record.done <= (tonumber(def().cap) or 0) and perkText() or "The curator owes you a favour."))
        end
    elseif ns.UI and ns.UI.Toast then
        ns.UI.Toast(string.format("%s. %d of %d pieces for %s.",
            tostring(item.name), C.Count(), #(theme.slots or {}), tostring(theme.name or "the curator")))
    end

    if ns.Achievements then ns.Achievements.Check() end
    if ns.Journal then ns.Journal.SaveNow() end
    return true, item, completed
end
