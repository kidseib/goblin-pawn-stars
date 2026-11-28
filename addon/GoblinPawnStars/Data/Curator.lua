--[[ Goblin Pawn Stars -------------------------------------------------------
    Data/Curator.lua
    The Curator's Request: once a week the museum asks for a themed trio of
    pieces. Every theme covers three categories and the four themes cover all
    twelve, so a full rotation touches everything the shop can stock and no
    week repeats a theme until the rotation comes round again.

    Every number and every word the request uses lives here: the museum module
    only asks for a theme, a slot and a bonus.
--------------------------------------------------------------------------- ]]

local ADDON, ns = ...
local Data = ns.Data or {}
ns.Data = Data

Data.Curator = {
    name = "Curator Sable Vexmoth",
    title = "Keeper of the Curious Collection",
    -- One commission per week, counted from the real calendar day the client
    -- reports. The module derives the week; nothing is scheduled.
    weekDays = 7,
    minQuality = 2,
    -- A completed commission is a display and a small permanent perk; the perk
    -- stops growing after `cap` commissions, so the offer bonus stays bounded.
    perCompletion = 0.01,
    cap = 3,
    -- Every donated piece still pays a little standing: no gift is wasted,
    -- even the ones handed over in a week the player cannot finish.
    repPerPiece = 3,
    repOnComplete = 10,
    themes = {
        {
            key = "tinkerer",
            name = "The Tinkerer's Shelf",
            blurb = "A working engineer's shelf. Nothing decorative, nothing that still works.",
            display = "Vexmoth mounts the three pieces on a shelf bracket that is itself half a broken gear.",
            slots = {
                { category = "ore", label = "A Seam Worth Keeping",
                  note = "Ore, quality 2 or better" },
                { category = "gem", label = "A Stone Cut for No Neck",
                  note = "Gem, quality 2 or better" },
                { category = "recipe", label = "Instructions Nobody Followed",
                  note = "Recipe, quality 2 or better" },
            },
        },
        {
            key = "surgeon",
            name = "The Field Surgeon's Table",
            blurb = "Somebody bled on every piece. Vexmoth wants the stains, not the stitching.",
            display = "The pieces go under glass with a brass card reading FOUND, NOT GIVEN.",
            slots = {
                { category = "herb", label = "A Leaf That Stopped a Fever",
                  note = "Herb, quality 2 or better" },
                { category = "consumable", label = "A Flask With a Name On It",
                  note = "Consumable, quality 2 or better" },
                { category = "cloth", label = "A Bandage, Unused",
                  note = "Cloth, quality 2 or better" },
            },
        },
        {
            key = "guardroom",
            name = "The Guardroom Wall",
            blurb = "Three pieces of a garrison that no longer exists. The curator asks after the dents.",
            display = "The wall is rebuilt in the west hall, nail holes and all.",
            slots = {
                { category = "weapon", label = "A Blade With a Story",
                  note = "Weapon, quality 2 or better" },
                { category = "armor", label = "A Breastplate That Failed",
                  note = "Armor, quality 2 or better" },
                { category = "leather", label = "A Strap That Held",
                  note = "Leather, quality 2 or better" },
            },
        },
        {
            key = "oddities",
            name = "The Cabinet of Small Wonders",
            blurb = "The room where the collection stops apologising for itself.",
            display = "The cabinet gets a second key. Vexmoth keeps the first.",
            slots = {
                { category = "misc", label = "The Unclassifiable Thing",
                  note = "Curiosity, quality 2 or better" },
                { category = "enchant", label = "Dust With a Memory",
                  note = "Enchanting, quality 2 or better" },
                { category = "pet", label = "Something That Chose You",
                  note = "Companion, quality 2 or better" },
            },
        },
    },
}

Data.CuratorByKey = {}
for _, theme in ipairs(Data.Curator.themes) do
    Data.CuratorByKey[theme.key] = theme
end

-- Every category a theme can ask for, so the save can drop anything else.
Data.CuratorCategories = {}
for _, theme in ipairs(Data.Curator.themes) do
    for _, slot in ipairs(theme.slots) do
        Data.CuratorCategories[slot.category] = true
    end
end

-- Category icons are declared once, in Data/Items.lua.
Data.CuratorIcons = {}
for _, category in ipairs(Data.Categories or {}) do
    Data.CuratorIcons[category.key] = category.icon
end

function Data.CuratorIcon(key)
    return Data.CuratorIcons[key] or "Interface\\Icons\\INV_Misc_QuestionMark"
end

-- One line the tooltip, the toast and the ledger can all share.
function Data.CuratorLine(theme)
    if not theme then return "" end
    return string.format("%s — %d pieces", theme.name or "A curator's request",
        #(theme.slots or {}))
end
