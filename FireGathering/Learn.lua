-- What each node gives: the Classic table (Nodes.lua) moved towards what
-- your own gathering got. Counted per node, not per loot: a vein mined
-- twice is one node, and a drop from either loot counts once towards its
-- chance.
--   ns.Drops(name) -> { drops = { { id, chance, count }, ... }, n = your nodes }, or nil
--   ns.Value(name) -> what one node sells for after the cut (copper), or nil
-- /fg: what your gathering got, per node.
local ADDON, ns = ...

local PRIOR = 30     -- the table counts as this many nodes against your own
local LOG_MAX = 2000
local LOOT_WAIT = 5  -- seconds from a gather's cast finishing to its loot
local RECENT_MAX = 200

-- Gathering spells by name, and what kind of node each is for.
local GATHER = { ["mining"] = "mining", ["herb gathering"] = "herb", ["herbalism"] = "herb" }

local function SpellName(spellID)
	if type(spellID) ~= "number" or ns.IsSecret(spellID) then return nil end
	if C_Spell and C_Spell.GetSpellName then
		local ok, name = pcall(C_Spell.GetSpellName, spellID)
		if ok and type(name) == "string" and not ns.IsSecret(name) then return name end
	end
	local name = GetSpellInfo and GetSpellInfo(spellID)
	return type(name) == "string" and not ns.IsSecret(name) and name or nil
end

---------------------------------------------------------------------------
-- Seeing a gather: a gathering cast on a node, then loot from a game object.
---------------------------------------------------------------------------
local cast    -- { name, kind, guid = castGUID, done = time it finished }
local recent, recentOrder = {}, {} -- [loot source GUID] = { [itemID] = true }: nodes looted lately

-- The node under the mouse: the world tooltip's first line.
local function TooltipNode()
	if not (GameTooltip and GameTooltip:IsShown() and GameTooltipTextLeft1) then return nil end
	return ns.PlainText(GameTooltipTextLeft1:GetText())
end

ns.On("UNIT_SPELLCAST_SENT", function(unit, target, castGUID, spellID)
	if unit ~= "player" then return end
	local spell = SpellName(spellID)
	local kind = spell and GATHER[spell:lower()]
	local name = ns.NodeName(target)
	if not name and kind then
		name = ns.PlainText(target)
		if not name or name == "" then name = TooltipNode() end
		if name == "" then name = nil end
	end
	if ns.debug and kind then
		ns.Print(("gathering: %s"):format(ns.IsSecret(target) and "(secret)" or tostring(name or target)))
	end
	if not name then
		cast = nil
		return
	end
	local seeded = ns.NODE_BY_KEY[name:lower()]
	cast = { name = name, kind = kind or (seeded and seeded.kind) or "mining", guid = castGUID }
end)

ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, castGUID)
	if unit == "player" and cast and cast.guid == castGUID then cast.done = GetTime() end
end)

local function CastOver(unit, castGUID)
	if unit == "player" and cast and cast.guid == castGUID and not cast.done then cast = nil end
end
ns.On("UNIT_SPELLCAST_FAILED", CastOver)
ns.On("UNIT_SPELLCAST_INTERRUPTED", CastOver)

local function LootSource()
	if not GetLootSourceInfo then return nil end
	local ok, guid = pcall(GetLootSourceInfo, 1)
	if not ok or type(guid) ~= "string" or ns.IsSecret(guid) then return nil end
	return guid
end

-- "GameObject-0-server-instance-zone-objectID-spawn"
local function ObjectID(guid)
	local kind, _, _, _, _, id = strsplit("-", guid)
	return kind == "GameObject" and tonumber(id) or nil
end

local function Record(name, kind, guid, out)
	local db = ns.db
	local rec = db.nodes[name]
	if not rec then
		rec = { n = 0, loots = 0, hits = {}, totals = {}, kind = kind }
		db.nodes[name] = rec
	end
	rec.loots = rec.loots + 1
	local got = recent[guid]
	if not got then
		got = {}
		recent[guid] = got
		recentOrder[#recentOrder + 1] = guid
		if #recentOrder > RECENT_MAX then recent[table.remove(recentOrder, 1)] = nil end
		rec.n = rec.n + 1
	end
	local parts = {}
	for id, count in pairs(out) do
		rec.totals[id] = (rec.totals[id] or 0) + count
		if not got[id] then
			got[id] = true
			rec.hits[id] = (rec.hits[id] or 0) + 1
		end
		parts[#parts + 1] = id .. ":" .. count
	end
	table.insert(db.log, ("%d %s %s %s"):format(time(), name:gsub(" ", "_"), guid, table.concat(parts, ",")))
	while #db.log > LOG_MAX do table.remove(db.log, 1) end
	ns.version = ns.version + 1
end

local lootRead -- this loot window was already read (LOOT_READY and LOOT_OPENED both come)

local function ReadLoot()
	if lootRead or not ns.db then return end
	local guid = LootSource()
	local objectID = guid and ObjectID(guid)
	if not objectID then return end
	local known = ns.db.objects[objectID]
	local name, kind
	if cast and cast.done and GetTime() - cast.done <= LOOT_WAIT then
		name, kind = cast.name, cast.kind
		if known and known ~= name then return end -- the loot isn't from the node you cast on
	elseif known then
		name = known
		kind = ns.db.nodes[name] and ns.db.nodes[name].kind
	end
	if not name then return end
	local out = {}
	for slot = 1, GetNumLootItems() do
		local link = GetLootSlotLink(slot)
		local _, _, count = GetLootSlotInfo(slot)
		local id = type(link) == "string" and not ns.IsSecret(link) and tonumber(link:match("item:(%d+)"))
		if id and type(count) == "number" and not ns.IsSecret(count) and count > 0 then
			out[id] = (out[id] or 0) + count
		end
	end
	if not next(out) then return end
	lootRead = true
	cast = nil
	ns.db.objects[objectID] = name
	local seeded = ns.NODE_BY_KEY[name:lower()]
	Record(name, kind or (seeded and seeded.kind) or "mining", guid, out)
	if ns.debug then ns.Print(("recorded %s (%d nodes)"):format(name, ns.db.nodes[name].n)) end
end
ns.On("LOOT_READY", ReadLoot)
ns.On("LOOT_OPENED", ReadLoot)
ns.On("LOOT_CLOSED", function() lootRead = nil end)

---------------------------------------------------------------------------
-- What a node gives
---------------------------------------------------------------------------
local cache, cacheFor = {}, nil

function ns.Drops(name)
	if cacheFor ~= ns.version then cache, cacheFor = {}, ns.version end
	local d = cache[name]
	if d ~= nil then return d or nil end
	local seed = ns.NODE_BY_KEY[name:lower()]
	local rec = ns.db and ns.db.nodes[name]
	local n = rec and rec.n or 0
	local prior = seed and PRIOR or 0
	if prior + n == 0 then
		cache[name] = false
		return nil
	end
	local items = {}
	if seed then
		for _, drop in ipairs(seed.drops) do items[drop.id] = { p = drop.chance, a = (drop.min + drop.max) / 2 } end
	end
	if rec then
		for id in pairs(rec.hits) do items[id] = items[id] or { p = 0, a = 1 } end
	end
	local drops = {}
	for id, t in pairs(items) do
		local hits = rec and rec.hits[id] or 0
		local total = rec and rec.totals[id] or 0
		local chance = (t.p * prior + hits) / (prior + n)
		local expected = (t.p * t.a * prior + total) / (prior + n)
		if chance > 0 then drops[#drops + 1] = { id = id, chance = chance, count = expected / chance } end
	end
	table.sort(drops, function(a, b)
		if a.chance ~= b.chance then return a.chance > b.chance end
		return a.id < b.id
	end)
	d = { drops = drops, n = n }
	cache[name] = d
	return d
end

-- One node's worth at auction, after the cut; nil if nothing it gives has a price.
function ns.Value(name)
	local d = ns.Drops(name)
	if not d then return nil end
	local total, priced = 0, false
	for _, drop in ipairs(d.drops) do
		local price = ns.Price(drop.id)
		if price then total, priced = total + price * drop.chance * drop.count, true end
	end
	return priced and total * ns.AfterCut() or nil
end

function ns.ItemName(id)
	local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
	if not name and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
	return name or ns.ITEM_NAMES[id] or ("item " .. id)
end

function ns.Report()
	local any = false
	for _, node in ipairs(ns.AllNodes()) do
		local rec = ns.db.nodes[node.name]
		if rec and rec.n > 0 then
			any = true
			local parts = {}
			local ids = {}
			for id in pairs(rec.hits) do ids[#ids + 1] = id end
			table.sort(ids, function(a, b) return rec.hits[a] > rec.hits[b] end)
			for _, id in ipairs(ids) do
				parts[#parts + 1] = ("%s %d%%"):format(ns.ItemName(id), math.floor(rec.hits[id] / rec.n * 100 + 0.5))
			end
			ns.Print(("%s: %d nodes, %d loots - %s"):format(node.name, rec.n, rec.loots, table.concat(parts, ", ")))
		end
	end
	if not any then ns.Print("nothing gathered yet.") end
end
