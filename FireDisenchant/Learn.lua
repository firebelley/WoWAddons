-- Your disenchants: what each gave, kept by kind and item level (all
-- characters), so the values follow what this game really gives.
--   FireDisenchantDB.seen[kind][itemLevel] = { n = disenchants, [itemID] = total }
--   FireDisenchantDB.log = { "time itemID itemLevel requiredLevel kind id:count,...", ... }
-- /fde table: yours next to the table's, per band. (/fde: the profit window, Window.lua.)
local ADDON, ns = ...

local LOG_MAX = 2000
local DISENCHANT = 13262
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

local function Record(pending, out)
	local byLevel = db.seen[pending.kind] or {}
	db.seen[pending.kind] = byLevel
	local s = byLevel[pending.itemLevel] or { n = 0 }
	byLevel[pending.itemLevel] = s
	s.n = s.n + 1
	local parts = {}
	for id, count in pairs(out) do
		s[id] = (s[id] or 0) + count
		parts[#parts + 1] = id .. ":" .. count
	end
	table.insert(db.log, ("%d %d %d %d %s %s"):format(time(), pending.itemID, pending.itemLevel,
		pending.requiredLevel, pending.kind, table.concat(parts, ",")))
	while #db.log > LOG_MAX do table.remove(db.log, 1) end
	ns.version = ns.version + 1
	ns.Ledger.Disenchanted(pending.itemID, out)
end

---------------------------------------------------------------------------
-- Seeing a disenchant: the cast starts on a bag item (locked while it
-- casts), then its loot opens.
---------------------------------------------------------------------------
local function IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) end

local function SpellName(id)
	if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
	return GetSpellInfo and (GetSpellInfo(id)) or nil
end

local deName
local function IsDisenchant(spellID)
	if spellID == nil or IsSecret(spellID) then return false end
	if spellID == DISENCHANT then return true end
	deName = deName or SpellName(DISENCHANT)
	return deName ~= nil and SpellName(spellID) == deName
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

local pending -- { itemID, kind, itemLevel, requiredLevel, at }

ns.On("UNIT_SPELLCAST_START", function(unit, _, spellID)
	if unit ~= "player" or not IsDisenchant(spellID) then return end
	pending = nil
	local itemID = Target()
	if not itemID then return end
	local kind, itemLevel, requiredLevel = ns.Kind(itemID)
	pending = { itemID = itemID, kind = kind, itemLevel = itemLevel, requiredLevel = requiredLevel, at = GetTime() }
end)

local function CastStopped(unit, _, spellID)
	if unit == "player" and IsDisenchant(spellID) then pending = nil end
end
ns.On("UNIT_SPELLCAST_INTERRUPTED", CastStopped)
ns.On("UNIT_SPELLCAST_FAILED", CastStopped)

-- Loot from a creature or object isn't a disenchant's.
local function FromItem()
	if not GetLootSourceInfo then return true end
	local ok, guid = pcall(GetLootSourceInfo, 1)
	if not ok or type(guid) ~= "string" or IsSecret(guid) then return true end
	return not (guid:find("^Creature") or guid:find("^GameObject") or guid:find("^Vehicle")
		or guid:find("^Pet") or guid:find("^Player"))
end

local function ReadLoot()
	if not (pending and db) or GetTime() - pending.at > LOOT_WAIT then return end
	if not FromItem() then return end
	local out, any = {}, false
	for slot = 1, GetNumLootItems() do
		local link = GetLootSlotLink(slot)
		local _, _, count = GetLootSlotInfo(slot)
		local id = type(link) == "string" and not IsSecret(link) and tonumber(link:match("item:(%d+)"))
		if id and type(count) == "number" and count > 0 then
			out[id] = (out[id] or 0) + count
			any = true
		end
	end
	if not any then return end
	Record(pending, out)
	pending = nil
end
ns.On("LOOT_READY", ReadLoot)
ns.On("LOOT_OPENED", ReadLoot)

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
