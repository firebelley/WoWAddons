-- Your disenchants: what each gave, kept by kind and item level (all
-- characters), so the values follow what this game really gives.
--   FireDisenchantDB.seen[kind][itemLevel] = { n = disenchants, [itemID] = total }
--   FireDisenchantDB.log = { "time itemID itemLevel requiredLevel kind id:count,...", ... }
--     (itemID 0, kind "unknown": a disenchant whose item couldn't be told)
-- /fde table: yours next to the table's, per band. (/fde: the profit window, Window.lua.)
local ADDON, ns = ...

local LOG_MAX = 2000
local LOOT_WAIT = 10 -- seconds from the cast starting to its loot

ns.version = 0 -- goes up with every disenchant recorded

local db
ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	FireDisenchantDB = FireDisenchantDB or {}
	db = FireDisenchantDB
	db.seen = db.seen or {}
	db.log = db.log or {}
	ns.db = db
	ns.version = ns.version + 1
end)

-- How many disenchants of kind in the item levels low-high you've done, and
-- what they gave in all: n, { [itemID] = total }.
function ns.Seen(kind, low, high)
	local n, totals = 0, {}
	local byLevel = db and db.seen[kind]
	if not byLevel then return 0, totals end
	for level = low, high do
		local s = byLevel[level]
		if s then
			n = n + (s.n or 0)
			for id, count in pairs(s) do
				if type(id) == "number" then totals[id] = (totals[id] or 0) + count end
			end
		end
	end
	return n, totals
end

-- item: what was disenchanted ({ itemID, kind, itemLevel, requiredLevel }),
-- or nil when it couldn't be told (then only the profit window counts it).
local function Record(item, out)
	local s
	if item then
		local byLevel = db.seen[item.kind] or {}
		db.seen[item.kind] = byLevel
		s = byLevel[item.itemLevel] or { n = 0 }
		byLevel[item.itemLevel] = s
		s.n = s.n + 1
	end
	local parts = {}
	for id, count in pairs(out) do
		if s then s[id] = (s[id] or 0) + count end
		parts[#parts + 1] = id .. ":" .. count
	end
	table.insert(db.log, ("%d %d %d %d %s %s"):format(time(), item and item.itemID or 0, item and item.itemLevel or 0,
		item and item.requiredLevel or 0, item and item.kind or "unknown", table.concat(parts, ",")))
	while #db.log > LOG_MAX do table.remove(db.log, 1) end
	ns.version = ns.version + 1
	ns.Ledger.Disenchanted(item and item.itemID, out)
end

---------------------------------------------------------------------------
-- Seeing a disenchant, by what it gives: loot with enchanting materials in
-- it, not from a creature. (Not by the spell: with an Arcane Salvager it
-- may not be plain Disenchant.) What was disenchanted: the gear item locked
-- in your bags while you cast, else the gear item you last clicked.
---------------------------------------------------------------------------
local function IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) end

local MATS = {} -- [itemID] = true: everything the table has disenchants give
for _, bands in pairs(ns.BANDS) do
	for _, band in ipairs(bands) do
		for _, o in ipairs(band.outputs) do MATS[o[2]] = true end
	end
end

-- The last bag item used (clicking it while Disenchant waits for an item).
local lastUsed, lastUsedAt
if C_Container and C_Container.UseContainerItem and hooksecurefunc then
	hooksecurefunc(C_Container, "UseContainerItem", function(bag, slot)
		local info = C_Container.GetContainerItemInfo(bag, slot)
		lastUsed, lastUsedAt = info and info.itemID, GetTime()
	end)
end

-- The item being disenchanted: the one disenchantable item locked in your
-- bags, else the one just used.
local function Target()
	local found, count = nil, 0
	local bags = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
	for bag = 0, bags do
		for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
			local info = C_Container.GetContainerItemInfo(bag, slot)
			if info and info.isLocked and info.itemID and ns.Kind(info.itemID) then
				found, count = info.itemID, count + 1
			end
		end
	end
	if count > 1 then found = nil end -- more than one: can't tell
	if not found and lastUsed and GetTime() - (lastUsedAt or 0) < 2 and ns.Kind(lastUsed) then
		found = lastUsed
	end
	return found
end

local function Item(itemID, at)
	local kind, itemLevel, requiredLevel = ns.Kind(itemID)
	if not kind then return nil end
	return { itemID = itemID, kind = kind, itemLevel = itemLevel, requiredLevel = requiredLevel, at = at }
end

local pending -- Item(): the gear locked during your last cast

-- Any spell of yours (out of combat): which gear item it's on, if any.
local function Cast(unit, _, spellID)
	if unit ~= "player" or InCombatLockdown() then return end
	local itemID = Target()
	if itemID then pending = Item(itemID, GetTime()) end
end
ns.On("UNIT_SPELLCAST_START", Cast)
ns.On("UNIT_SPELLCAST_CHANNEL_START", Cast)
ns.On("UNIT_SPELLCAST_SUCCEEDED", Cast)

-- Loot from a creature, a player or a pet isn't a disenchant's.
local function FromCreature()
	if not GetLootSourceInfo then return false end
	local ok, guid = pcall(GetLootSourceInfo, 1)
	if not ok or type(guid) ~= "string" or IsSecret(guid) then return false end
	return (guid:find("^Creature") or guid:find("^Vehicle") or guid:find("^Pet") or guid:find("^Player")) ~= nil
end

local doneAt -- when this loot was read (LOOT_READY and LOOT_OPENED both come)

local function ReadLoot()
	if doneAt and GetTime() - doneAt < 2 or not db or FromCreature() then return end
	local out, mats = {}, false
	for slot = 1, GetNumLootItems() do
		local link = GetLootSlotLink(slot)
		local _, _, count = GetLootSlotInfo(slot)
		local id = type(link) == "string" and not IsSecret(link) and tonumber(link:match("item:(%d+)"))
		if id and type(count) == "number" and count > 0 then
			out[id] = (out[id] or 0) + count
			if MATS[id] then mats = true end
		end
	end
	if not mats then return end
	doneAt = GetTime()
	local now = GetTime()
	local item = pending and now - pending.at <= LOOT_WAIT and pending or nil
	if not item and lastUsed and now - (lastUsedAt or 0) <= LOOT_WAIT then item = Item(lastUsed, now) end
	pending, lastUsed = nil, nil
	Record(item, out)
end
ns.On("LOOT_READY", ReadLoot)
ns.On("LOOT_OPENED", ReadLoot)
ns.On("LOOT_CLOSED", function() doneAt = nil end)

---------------------------------------------------------------------------
-- /fde
---------------------------------------------------------------------------
local KIND_NAMES = { armor = "Green armor", weapon = "Green weapons", rare = "Blues" }

local function ItemName(id)
	local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
	return name or ("item " .. id)
end

local function Report()
	local any = false
	for _, kind in ipairs({ "armor", "weapon", "rare" }) do
		for _, band in ipairs(ns.BANDS[kind]) do
			local n, totals = ns.Seen(kind, band.low, band.high)
			if n > 0 then
				any = true
				local counts = ns.TableCounts(band)
				local yours = {}
				for id, t in pairs(totals) do yours[id] = t / n end
				local mine, listed = ns.Worth(yours), ns.Worth(counts)
				ns.Print(("%s %d-%d: %d disenchanted, %s each (table %s)"):format(KIND_NAMES[kind], band.low, band.high,
					n, mine and ns.Money(mine) or "?", listed and ns.Money(listed) or "?"))
				local extra = {}
				for id, t in pairs(totals) do
					if not counts[id] then extra[#extra + 1] = ItemName(id) .. " x" .. t end
				end
				if #extra > 0 then ns.Print("   not in the table: " .. table.concat(extra, ", ")) end
			end
		end
	end
	if not any then ns.Print("no disenchants recorded yet.") end
end

SLASH_FIREDISENCHANT1 = "/fde"
SlashCmdList.FIREDISENCHANT = function(msg)
	if strtrim(msg or ""):lower() == "table" then Report() else ns.Window.Toggle() end
end
