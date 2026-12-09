-- The price history, and the trend worked out from it.
--
-- Kept per auction house (ns.Realm): your faction's, and the neutral one.
-- Per item (realm.items[key]: the item ID, or a suffix's key - see
-- "Random-suffix items" below):
--   p  = lowest buyout per item in the latest scan (copper)
--   m  = the market price in the latest scan (Data.MarketPrice); missing in
--        prices saved before it was added - Data.Market falls back to p
--   q  = how many were listed then (0 = none in the latest full scan)
--   s  = when that scan was (time())
--   nm = name
--   b  = (suffixes only, see "Random-suffix items" below) the suffix's bonus
--        ID on its listings, for its tooltip and link (Data.ItemString)
--   d  = { [day] = price } - one price per day: the average of that day's
--        scans' market prices (days saved before market prices: the lowest
--        buyouts), yours and your guild's
--   dn = { [day] = scans } - how many scans a day's price averages (only
--        when more than one)
--   dq = { [day] = listed } - how many were listed that day: the average of
--        the same scans (days from before it was kept have none)
--   dr = { [day] = "low,high,listed low,listed high" } - the day's range: the
--        lowest and highest market price of its scans, and the fewest and
--        most listed (days from before it was kept have none); saved packed
--        as drp (see "Day ranges")
--   (td, n = the latest scan's day and its scans: how dn used to be kept)
--   l  = the latest scan's listings: "n,buyout,stack,bid;..." where n is how
--        many identical auctions there were (bid only for bid-only ones)
-- Per auction house (the realm table):
--   scans = { [day] = { scan time, ... } } (sorted) - which scans the day's
--        averages hold, yours and your guild's. A negative number stands for
--        the scans of a day kept before this was (Data.InitScans). Sync.lua
--        compares them to tell exactly what a guild member is missing.
--   held  = the full scan whose prices p/m/q/s hold (the newest you have
--        all of: yours, or one synced whole) - what sync passes on as the
--        latest prices
local _, ns = ...

local Data = {}
ns.Data = Data

local DAY = 86400

function Data.Today()
	return math.floor(ns.Now() / DAY)
end

function Data.DayTime(day)
	return day * DAY + DAY / 2
end

-- When the item was last seen: its latest price's time, or - for one known
-- only from synced day history, which has no time - its newest day's.
function Data.LastSeen(rec)
	if not rec then return nil end
	if rec.s then return rec.s end
	local last
	for day in pairs(rec.d or {}) do
		if not last or day > last then last = day end
	end
	return last and math.min(ns.Now(), Data.DayTime(last))
end

-- The market price: what most of it really sells around, not a few cheap
-- ones. Of all the units listed (with a buyout), take the cheapest quarter;
-- the market price is the one in the middle of those. So 40 at 1s 70c under
-- 1000 at 2s is 2s, one at 1s under 2000 at 2s is 2s, and 2000 at 2s under
-- 5000 at 3s is still 2s.
--   list: { ["buyout,stack,bid"] = auctions } (a scan's listings)
-- nil without buyouts.
local MARKET_SHARE = 0.25
function Data.MarketPrice(list)
	local units, total = {}, 0
	for key, n in pairs(list or {}) do
		local buyout, stack = key:match("^(%d+),(%d+)")
		buyout, stack = tonumber(buyout), tonumber(stack)
		if buyout and buyout > 0 and stack and stack > 0 then
			units[#units + 1] = { buyout / stack, stack * n }
			total = total + stack * n
		end
	end
	if total == 0 then return nil end
	table.sort(units, function(a, b) return a[1] < b[1] end)
	local target = math.ceil(math.max(1, math.ceil(total * MARKET_SHARE)) / 2)
	local count = 0
	for _, u in ipairs(units) do
		count = count + u[2]
		if count >= target then return math.floor(u[1] + 0.5) end
	end
	return math.floor(units[#units][1] + 0.5)
end

-- The item's market price (the lowest buyout for prices saved before market
-- prices were).
function Data.Market(rec)
	return rec and (rec.m or rec.p)
end

---------------------------------------------------------------------------
-- Random-suffix items ("of the Monkey", "of Shadow Wrath"): one item ID,
-- but each suffix is a different item with its own price. Each is kept as
-- an item of its own, under a key past every real item ID: the item ID plus
-- VARIANT times a code worked out from the suffix's name (the same on every
-- copy, so guild sync agrees). Plain items keep their item ID as key.
-- Told apart by name ("Dark Espadon" + "of Fire Protection"), or - for the
-- many listings the game gives no name - by the suffix's bonus ID in the
-- link, once a named listing has shown which suffix that is (Data.SuffixCode).
-- An item is taken for one once a scan sees a suffix on it
-- (ns.db.randomItems[itemID] = its own name, or true when not known); what
-- was kept under its plain ID before - every suffix mixed together - is
-- dropped then (Data.MarkRandom).
-- Keys go wherever item IDs did; anything asking the game about the item
-- (icon, quality, tooltip) goes by Data.ItemID(key) or Data.ItemString.
---------------------------------------------------------------------------
local VARIANT = 1000000
Data.VARIANT = VARIANT
local CODES = 1048573 -- (a prime; keys stay under 2^40, as Sync.lua takes)

-- A key's item ID.
function Data.ItemID(key)
	return key and key % VARIANT
end

function Data.IsVariant(key)
	return key >= VARIANT
end

function Data.IsRandom(itemID)
	local list = ns.db and ns.db.randomItems
	return list ~= nil and list[itemID] ~= nil
end

-- The item's own name (without a suffix); nil until the game has it.
function Data.OwnName(itemID)
	local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID)
	if type(name) == "string" and name ~= "" then return name end
	local saved = ns.db and ns.db.randomItems and ns.db.randomItems[itemID]
	return type(saved) == "string" and saved or nil
end

local function Code(text)
	local h = 0
	for i = 1, #text do h = (h * 31 + text:byte(i)) % CODES end
	return h + 1
end

-- The key for a listing or link named `name` of the item: its suffix's
-- when the name is the item's own and more ("Master's Gloves" + "of Shadow
-- Wrath"); else the item ID. own: the item's name, if known.
-- The suffix's name is remembered (ns.db.suffixNames[code]) for naming
-- synced ones.
function Data.KeyFromName(itemID, name, own)
	own = own or Data.OwnName(itemID)
	if not (own and type(name) == "string" and #name > #own + 1 and name:sub(1, #own + 1) == own .. " ") then
		return itemID
	end
	local text = name:sub(#own + 2)
	local code = Code(text)
	local db = ns.db
	if db then
		db.suffixNames = db.suffixNames or {}
		if db.suffixNames[code] ~= text then db.suffixNames[code] = text end
	end
	return itemID + code * VARIANT
end

local function Usable(link)
	return type(link) == "string" and not (issecretvalue and issecretvalue(link))
end

-- An item link's item ID; nil when it isn't one.
function Data.LinkItemID(link)
	return Usable(link) and tonumber(link:match("item:(%d+)")) or nil
end

-- The "item:..." part of a link (all of it: whatever makes the suffix).
function Data.ItemStringOf(link)
	return Usable(link) and link:match("item:[%-%d:]+") or nil
end

-- Forever's item strings carry the suffix as a bonus ID: field 13 says how
-- many, the IDs follow ("item:6557::::::::57:1490::1:1:12718:1:28:5256" -
-- 12718 is "of the Eagle", on any item).
local function BonusIDs(itemString)
	local fields, n = {}, 0
	for v in (itemString .. ":"):gmatch("([^:]*):") do
		n = n + 1
		fields[n] = v
	end
	local ids = {}
	-- (fields[1] is "item", so field k is fields[k + 1].)
	for k = 15, 14 + (tonumber(fields[14]) or 0) do ids[#ids + 1] = tonumber(fields[k]) end
	return ids
end

-- A named listing of a suffix shows which bonus ID that suffix is:
-- ns.db.suffixBonus[bonusID] = its code (false if two suffixes showed it).
-- (A suffix can have several: one per strength - "of the Eagle" on a higher
-- level item adds more.)
local onlyBonus -- [code] = its bonus ID, for codes with just one (nil: work out again)
function Data.LearnSuffix(itemString, key)
	if not (itemString and ns.db and Data.IsVariant(key)) then return end
	local ids = BonusIDs(itemString)
	if #ids ~= 1 then return end
	local map = ns.db.suffixBonus or {}
	ns.db.suffixBonus = map
	local code, was = math.floor(key / VARIANT), map[ids[1]]
	if was == nil then
		map[ids[1]] = code
		onlyBonus = nil
	elseif was ~= code and was ~= false then
		map[ids[1]] = false
		onlyBonus = nil
	end
end

-- The code of the suffix an item string shows, if it's a known one; whether
-- it has any bonus IDs (none: no suffix); and that suffix's bonus ID.
function Data.SuffixCode(itemString)
	local ids = BonusIDs(itemString)
	local map = ns.db and ns.db.suffixBonus
	if map then
		for _, id in ipairs(ids) do
			if map[id] then return map[id], true, id end
		end
	end
	return nil, #ids > 0
end

-- The bonus ID of a suffix that only has one; nil otherwise.
local function OnlyBonus(code)
	local map = ns.db and ns.db.suffixBonus
	if not map then return nil end
	if not onlyBonus then
		onlyBonus = {}
		for bonus, c in pairs(map) do
			if c then onlyBonus[c] = onlyBonus[c] == nil and bonus or false end
		end
	end
	return onlyBonus[code] or nil
end

-- The key an item link's prices are under: for an item known to have
-- suffixes, by the name it shows, else by its suffix's bonus ID.
function Data.KeyFromLink(link)
	local id = Data.LinkItemID(link)
	if not id then return nil end
	if not Data.IsRandom(id) then return id end
	local name = link:match("|h%[(.-)%]|h") or link:match("%[(.-)%]")
	local key = name and Data.KeyFromName(id, name) or id
	if key ~= id then return key end
	local code = Data.SuffixCode(Data.ItemStringOf(link) or "")
	return code and id + code * VARIANT or id
end

-- An item string for the key: for a suffix, with its bonus ID - the one on
-- its listings (rec.b), or the suffix's only one (synced ones) - so the game
-- shows it with the suffix; the plain item's if neither is known.
-- (Field 13 is how many bonus IDs; the fields before it can be left empty.)
function Data.ItemString(key, rec)
	local id = Data.ItemID(key)
	if Data.IsVariant(key) then
		local bonus = rec and rec.b or OnlyBonus(math.floor(key / VARIANT))
		if bonus then return ("item:%d::::::::::::1:%d"):format(id, bonus) end
	end
	return "item:" .. id
end

-- The key's item link; nil until the game has the item. For a suffix only
-- when the link shows the suffix's name.
function Data.Link(key, rec)
	local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
	if not GetInfo then return nil end
	local itemString = Data.ItemString(key, rec)
	if Data.IsVariant(key) and itemString == "item:" .. Data.ItemID(key) then return nil end
	local _, link = GetInfo(itemString)
	if link and Data.IsVariant(key) and link:match("%[(.-)%]") ~= Data.Name(key, rec) then return nil end
	return link
end

-- Shows the key's item in a tooltip: a suffix's own when its bonus ID is
-- known, else the plain item's.
function Data.SetTooltip(tooltip, key, rec)
	local itemString = Data.ItemString(key, rec)
	if Data.IsVariant(key) and itemString ~= "item:" .. Data.ItemID(key) then
		tooltip:SetHyperlink(itemString)
	else
		tooltip:SetItemByID(Data.ItemID(key))
	end
end

-- An item with suffixes has no record of its own, in any auction house (nor
-- an alert: it could never be seen or go off again). Returns true if an
-- alert went.
local function DropMixed(db, itemID)
	local alerts = false
	for _, realm in pairs(db.realms or {}) do
		if realm.items then realm.items[itemID] = nil end
		if realm.alerts and realm.alerts[itemID] then
			realm.alerts[itemID] = nil
			alerts = true
		end
	end
	return alerts
end

local function UpdateBadge()
	if ns.MinimapButton and ns.MinimapButton.UpdateBadge then ns.SafeCall(ns.MinimapButton.UpdateBadge) end
end

-- The item has suffixes: its mixed record goes.
-- own: the item's own name, if known.
function Data.MarkRandom(itemID, own)
	local db = ns.db
	if not db then return end
	db.randomItems = db.randomItems or {}
	local was = db.randomItems[itemID]
	if type(own) == "string" and was ~= own then db.randomItems[itemID] = own end
	if was ~= nil then return end
	if db.randomItems[itemID] == nil then db.randomItems[itemID] = true end
	if DropMixed(db, itemID) then UpdateBadge() end
end

-- Mixed records left from before an item was known to have suffixes (the
-- scan that found out could still count some of its listings as plain).
-- At load.
function Data.DropMixedRecords()
	local db = ns.db
	if not db or not db.randomItems then return end
	local alerts = false
	for itemID in pairs(db.randomItems) do
		if DropMixed(db, itemID) then alerts = true end
	end
	if alerts then UpdateBadge() end
end

-- house: see ns.Realm (nil = the auction house you're using).
function Data.Get(itemID, house)
	local realm = ns.Realm(house)
	return realm and itemID and realm.items[itemID]
end

-- prices = { [key] = { low = copper, qty = n, name = string|nil, b = bonus
--   ID|nil (suffixes) } }
-- complete: it was a full scan, so items missing from it aren't listed now.
-- house: the auction house it was scanned at (see ns.Realm).
-- random: { [itemID] = own name or true } found to have suffixes in this
-- scan. unsure: { [itemID] = true } with listings that couldn't be told
-- apart - their suffixes not seen aren't taken as gone.
function Data.CommitScan(prices, complete, house, random, unsure)
	local realm = ns.Realm(house)
	if not realm then return end
	for id, own in pairs(random or {}) do Data.MarkRandom(id, own) end
	local now, today = ns.Now(), Data.Today()
	Data.InitScans(realm)
	for id, p in pairs(prices) do
		-- (None for an item with suffixes: listings of it read before the scan
		-- knew would make its mixed record again.)
		if not Data.IsRandom(id) then
			local rec = realm.items[id]
			if not rec then
				rec = { d = {} }
				realm.items[id] = rec
			end
			local low = math.floor(p.low + 0.5)
			local market = math.max(low, Data.MarketPrice(p.list) or low)
			rec.p, rec.m, rec.q, rec.s = low, market, p.qty, now
			if p.name then rec.nm = p.name end
			if p.b then rec.b = p.b end
			if p.list then
				local parts = {}
				for key, count in pairs(p.list) do parts[#parts + 1] = count .. "," .. key end
				rec.l = table.concat(parts, ";")
			end
			Data.AddScan(rec, today, market, p.qty)
		end
	end
	if complete then
		for id, rec in pairs(realm.items) do
			if not prices[id] and not (unsure and id >= VARIANT and unsure[id % VARIANT]) then rec.q, rec.l = 0, nil end
		end
		realm.held = now
	end
	Data.AddScanTime(realm, today, now)
	realm.lastScan = now
	Data.Prune(house)
	if ns.Alerts then ns.SafeCall(ns.Alerts.CheckAll, house) end
end

-- Moves the old td/n into dn.
local function Upgrade(rec)
	if rec.td then
		if rec.n and rec.n > 1 and rec.d[rec.td] then
			rec.dn = rec.dn or {}
			rec.dn[rec.td] = rec.n
		end
		rec.td, rec.n = nil, nil
	end
end

-- How many scans the day's price averages (0 without one).
function Data.Scans(rec, day)
	if not rec.d[day] then return 0 end
	Upgrade(rec)
	return rec.dn and rec.dn[day] or 1
end

-- Sets the day's price and how many scans it averages (and how many were
-- listed, when known: nil leaves it as it was).
function Data.SetDay(rec, day, price, scans, listed)
	Upgrade(rec)
	rec.d[day] = price
	if listed and listed > 0 then
		rec.dq = rec.dq or {}
		rec.dq[day] = listed
	end
	if scans > 1 then
		rec.dn = rec.dn or {}
		rec.dn[day] = scans
	elseif rec.dn then
		rec.dn[day] = nil
		if not next(rec.dn) then rec.dn = nil end
	end
end

---------------------------------------------------------------------------
-- Day ranges (rec.dr = { [day] = "low,high,fewest,most" }) are saved packed,
-- one string per item (rec.drp = "day:low,high,fewest,most;..."), and
-- unpacked when first needed: the game reads a saved file as Lua, which
-- holds at most 2^18 different strings and numbers - past that it loads
-- nothing at all, and the addon starts empty. A string per item per day
-- (nearly all different) passed it on 2026-12-05.
---------------------------------------------------------------------------
local function Ranges(rec)
	local packed = rec.drp
	if packed then
		local dr = rec.dr or {}
		for day, v in packed:gmatch("(%d+):([^;]*)") do
			day = tonumber(day)
			-- (Days pruned while it was packed are left out.)
			if dr[day] == nil and rec.d and rec.d[day] then dr[day] = v end
		end
		rec.dr, rec.drp = next(dr) and dr or nil, nil
	end
	return rec.dr
end

local function PackRanges(items)
	for _, rec in pairs(items) do
		local dr = rec.dr
		if dr then
			local parts = {}
			for day, v in pairs(dr) do parts[#parts + 1] = day .. ":" .. v end
			rec.drp = #parts > 0 and table.concat(parts, ";") or nil
			rec.dr = nil
		end
	end
end

---------------------------------------------------------------------------
-- Saving the items. Even with ranges packed, the items' own prices, days
-- and counts passed 2^18 different numbers on 2026-12-08 and the file
-- loaded empty again. So at logout each auction house's items are packed
-- into a few long strings (realm.packed), which cost the file one constant
-- each, and unpacked at load (Data.UnpackItems, from Init.lua) - nothing
-- else ever sees them packed. Two forms: the fast one (see "Fast form"
-- below) when the game has it, else this text one:
--   realm.packed = { chunk, ... }, a chunk = records joined by "|"
--   a record = key~field=value~field=value...
--   a value  = a number, 'string, T / F, or {k@v^k@v... (a table of
--              numbers / strings by number or 'string)
-- Strings have % | ~ = ^ @ written as %XX.
---------------------------------------------------------------------------
local PER_CHUNK = 500 -- (about 150 KB of text each)
local format, gsub, find, byte, sub, gmatch, match = string.format, string.gsub, string.find, string.byte, string.sub, string.gmatch, string.match
local floor, tonumber, type, pairs = math.floor, tonumber, type, pairs
local SPECIAL = "[%%|~=%^@]"

local function Hex(c) return format("%%%02X", byte(c)) end
local function Unhex(h) return string.char(tonumber(h, 16)) end

local function EncNum(n)
	if n ~= n or n == math.huge or n == -math.huge then error("can't pack " .. tostring(n)) end
	if n == floor(n) and n < 2 ^ 53 and n > -2 ^ 53 then return format("%.0f", n) end
	return format("%.17g", n)
end
local function EncStr(s)
	if find(s, SPECIAL) then s = gsub(s, SPECIAL, Hex) end
	return "'" .. s
end
local function EncKey(k)
	local t = type(k)
	if t == "number" then return EncNum(k) end
	if t == "string" then return EncStr(k) end
	error("can't pack a " .. t .. " key")
end
local function EncPlain(v)
	local t = type(v)
	if t == "number" then return EncNum(v) end
	if t == "string" then return EncStr(v) end
	error("can't pack a " .. t .. " in a table")
end

-- One record's text; errors on what it can't hold (so the items are saved
-- as they are instead).
local function EncRecord(key, rec, out)
	local n = #out
	n = n + 1; out[n] = EncKey(key)
	for f, v in pairs(rec) do
		if type(f) ~= "string" or not find(f, "^[%a_][%w_]*$") then error("can't pack field " .. tostring(f)) end
		n = n + 1; out[n] = "~"
		n = n + 1; out[n] = f
		n = n + 1; out[n] = "="
		local t = type(v)
		if t == "number" then
			n = n + 1; out[n] = EncNum(v)
		elseif t == "string" then
			n = n + 1; out[n] = EncStr(v)
		elseif t == "boolean" then
			n = n + 1; out[n] = v and "T" or "F"
		elseif t == "table" then
			n = n + 1; out[n] = "{"
			local first = true
			for k, x in pairs(v) do
				if not first then n = n + 1; out[n] = "^" end
				first = false
				n = n + 1; out[n] = EncKey(k)
				n = n + 1; out[n] = "@"
				n = n + 1; out[n] = EncPlain(x)
			end
		else
			error("can't pack a " .. t)
		end
	end
end

local ToFast, IsFast, FromFast -- ("Fast form", below)
local fastOK = false
local FAST_RECORDS = 5000 -- per fast chunk (about 1.5 MB)

local function PackItems(items)
	if fastOK then
		local chunks, part, count = {}, {}, 0
		for key, rec in pairs(items) do
			part[key] = rec
			count = count + 1
			if count == FAST_RECORDS then
				chunks[#chunks + 1] = ToFast(part)
				part, count = {}, 0
			end
		end
		if count > 0 then chunks[#chunks + 1] = ToFast(part) end
		return chunks
	end
	local chunks, out, count = {}, {}, 0
	for key, rec in pairs(items) do
		if count > 0 then out[#out + 1] = "|" end
		EncRecord(key, rec, out)
		count = count + 1
		if count == PER_CHUNK then
			chunks[#chunks + 1] = table.concat(out)
			out, count = {}, 0
		end
	end
	if count > 0 then chunks[#chunks + 1] = table.concat(out) end
	return chunks
end

local function DecStr(s)
	s = sub(s, 2)
	if find(s, "%", 1, true) then s = gsub(s, "%%(%x%x)", Unhex) end
	return s
end
local function DecPlain(s)
	return tonumber(s) or DecStr(s)
end

local function UnpackChunk(chunk, items)
	if IsFast(chunk) then
		local t = FromFast(chunk)
		if type(t) ~= "table" then error("not a table") end
		for key, rec in pairs(t) do items[key] = rec end
		return
	end
	for rec in gmatch(chunk, "[^|]+") do
		local key, rest = match(rec, "^([^~]*)(.*)$")
		local t = {}
		for f, v in gmatch(rest, "~([^~=]+)=([^~]*)") do
			local c = byte(v, 1)
			if c == 123 then -- {
				local tab = {}
				for k, x in gmatch(sub(v, 2), "([^%^@]+)@([^%^]*)") do
					tab[tonumber(k) or DecStr(k)] = tonumber(x) or DecStr(x)
				end
				t[f] = tab
			elseif c == 39 then -- '
				t[f] = DecStr(v)
			elseif v == "T" then
				t[f] = true
			elseif v == "F" then
				t[f] = false
			else
				t[f] = tonumber(v) or error("bad number " .. v)
			end
		end
		items[DecPlain(key)] = t
	end
end

-- The same for any { [key] = record } (Archive.lua's day so far).
Data.PackRecords = PackItems
function Data.UnpackRecords(chunks, into)
	into = into or {}
	for _, chunk in ipairs(chunks) do UnpackChunk(chunk, into) end
	return into
end

-- Any value (tables nested as deep as they go) as one string, and back:
-- for logs too varied for the record form (Archive.lua). A table is
-- {key=value^key=value...}; numbers, 'strings and T / F as above, strings
-- also with { } escaped.
local ANY_SPECIAL = "[%%|~=%^@{}]"
local function Encode(v, out)
	local t = type(v)
	if t == "table" then
		out[#out + 1] = "{"
		local first = true
		for k, x in pairs(v) do
			if not first then out[#out + 1] = "^" end
			first = false
			local kt = type(k)
			if kt == "number" then out[#out + 1] = EncNum(k)
			elseif kt == "string" then out[#out + 1] = "'" .. (find(k, ANY_SPECIAL) and gsub(k, ANY_SPECIAL, Hex) or k)
			else error("can't pack a " .. kt .. " key") end
			out[#out + 1] = "="
			Encode(x, out)
		end
		out[#out + 1] = "}"
	elseif t == "number" then out[#out + 1] = EncNum(v)
	elseif t == "string" then out[#out + 1] = "'" .. (find(v, ANY_SPECIAL) and gsub(v, ANY_SPECIAL, Hex) or v)
	elseif t == "boolean" then out[#out + 1] = v and "T" or "F"
	else error("can't pack a " .. t) end
end

local function Decode(s, pos)
	if byte(s, pos) == 123 then -- {
		local t = {}
		pos = pos + 1
		if byte(s, pos) == 125 then return t, pos + 1 end
		while true do
			local k, v
			k, pos = Decode(s, pos)
			if byte(s, pos) ~= 61 then error("bad packed table at " .. pos) end -- =
			v, pos = Decode(s, pos + 1)
			t[k] = v
			local c = byte(s, pos)
			pos = pos + 1
			if c == 125 then return t, pos end -- }
			if c ~= 94 then error("bad packed table at " .. (pos - 1)) end -- ^
		end
	end
	local _, last = find(s, "^[^=%^{}]*", pos)
	local tok = sub(s, pos, last)
	local c = byte(tok, 1)
	local v
	if c == 39 then v = DecStr(tok)
	elseif tok == "T" then v = true
	elseif tok == "F" then v = false
	else v = tonumber(tok) or error("bad packed value at " .. pos) end
	return v, last + 1
end

function Data.Encode(v)
	local out = {}
	Encode(v, out)
	return table.concat(out)
end
function Data.Decode(s)
	local v, pos = Decode(s, 1)
	if pos ~= #s + 1 then error("bad packed value: " .. (#s + 1 - pos) .. " characters left over") end
	return v
end

---------------------------------------------------------------------------
-- Fast form: the game's own C_EncodingUtil does it in C, tens of times
-- quicker than the text form - CBOR, then Base64 so it's plain text:
--   "C1:" .. base64
-- Saved this way only once Data.CheckFast has seen it give back exactly
-- what it was given on this client; read whichever form it finds.
---------------------------------------------------------------------------
local EU = C_EncodingUtil
local HAVE_FAST = EU and EU.SerializeCBOR and EU.DeserializeCBOR and EU.EncodeBase64 and EU.DecodeBase64 and true

function ToFast(v) -- (declared above)
	local cbor = EU.SerializeCBOR(v)
	local text = cbor and EU.EncodeBase64(cbor)
	if not text then error("couldn't pack") end
	return "C1:" .. text
end
function IsFast(s) -- (declared above)
	local a, b, c = byte(s, 1, 3)
	return a == 67 and b == 49 and c == 58 -- C1:
end
function FromFast(s) -- (declared above)
	if not HAVE_FAST then error("this client can't read the fast form") end
	local cbor = EU.DecodeBase64(sub(s, 4))
	if not cbor then error("couldn't unpack") end
	local v = EU.DeserializeCBOR(cbor)
	if v == nil then error("couldn't unpack") end
	return v
end

-- Any value as one string, in whichever form saves quicker; and back.
function Data.Pack(v)
	if fastOK then return ToFast(v) end
	return Data.Encode(v)
end
function Data.Unpack(s)
	if IsFast(s) then return FromFast(s) end
	return Data.Decode(s)
end

local function Same(a, b)
	if a == b then return true end
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	for k, v in pairs(a) do
		if not Same(v, b[k]) then return false end
	end
	for k in pairs(b) do
		if a[k] == nil then return false end
	end
	return true
end

-- Whether the fast form gives back exactly what it's given: tried on the
-- awkward cases and samples of the real data, once per client build (at
-- login, Init.lua): db.fastCheck = { build, ok }.
function Data.CheckFast()
	local db = ns.db
	if not (HAVE_FAST and db) then fastOK = false return end
	local version, build = GetBuildInfo()
	build = tostring(version) .. "." .. tostring(build)
	local check = db.fastCheck
	if type(check) == "table" and check.build == build then
		fastOK = check.ok == true
		return
	end
	local bytes = {}
	for i = 0, 255 do bytes[#bytes + 1] = string.char(i) end
	local sample = {
		odd = {
			bytes = table.concat(bytes), empty = "", long = string.rep("ab", 50000),
			int = 2 ^ 53 - 1, neg = -123456789012, frac = 0.1, third = 1 / 3, zero = 0,
			yes = true, no = false, none = {},
			gaps = { 1, nil, 3, nil, nil, 6 }, gapStart = { nil, "b" }, mixed = { 1, 2, x = 3, [10] = 4 },
			keys = { [-1] = "a", [0] = "b", [2 ^ 40] = "c", ["1"] = "d", [1] = "e" },
			deep = { { { { { { 1 } } } } } },
		},
		items = {},
	}
	for _, realm in pairs(db.realms or {}) do
		local n = 0
		for key, rec in pairs(realm.items or {}) do
			sample.items[key] = rec
			n = n + 1
			if n >= 1000 then break end
		end
	end
	for key, v in pairs(db) do
		if type(v) == "table" and key ~= "realms" then sample[key] = v end
	end
	local ok, back = pcall(function() return FromFast(ToFast(sample)) end)
	ok = ok and Same(sample, back) or false
	db.fastCheck = { build = build, ok = ok }
	fastOK = ok
	if not ok then ns.Debug("fast saving off: the game's CBOR didn't give back the same") end
end

-- At load (Init.lua, before anything reads the items). A chunk that can't
-- be read stays in realm.packed, to be saved again as it was.
function Data.UnpackItems(db)
	for name, realm in pairs(db.realms or {}) do
		local packed = realm.packed
		if type(packed) == "table" then
			realm.items = type(realm.items) == "table" and realm.items or {}
			local kept = {}
			for _, chunk in ipairs(packed) do
				local ok, err = pcall(UnpackChunk, chunk, realm.items)
				if not ok then
					kept[#kept + 1] = chunk
					ns.ReportError("couldn't read some saved prices for " .. tostring(name) .. ": " .. tostring(err))
				end
			end
			realm.packed = #kept > 0 and kept or nil
		end
	end
end

-- Just before the game saves (Init.lua "Saving").
function Data.PackForSave()
	for name, realm in pairs(ns.db and ns.db.realms or {}) do
		local items = realm.items or {}
		PackRanges(items)
		local ok, chunks = pcall(PackItems, items)
		if ok then
			-- (Any left unread at load go first: the newer records win.)
			local all = {}
			for _, chunk in ipairs(realm.packed or {}) do all[#all + 1] = chunk end
			for _, chunk in ipairs(chunks) do all[#all + 1] = chunk end
			realm.packed = #all > 0 and all or nil
			realm.items = {}
		else
			ns.ReportError("couldn't pack " .. tostring(name) .. "'s prices: " .. tostring(chunks))
		end
	end
end

-- The day's range: lowest and highest market price, fewest and most listed
-- (listed ones nil when not known); nil without one.
function Data.Range(rec, day)
	local dr = Ranges(rec)
	local s = dr and dr[day]
	if not s then return nil end
	local pl, ph, ql, qh = s:match("^(%d+),(%d+),(%d*),(%d*)$")
	if not pl then return nil end
	return tonumber(pl), tonumber(ph), tonumber(ql), tonumber(qh)
end

-- Widens the day's range to take these in (any may be nil).
function Data.MergeRange(rec, day, pl, ph, ql, qh)
	local opl, oph, oql, oqh = Data.Range(rec, day)
	local function Low(a, b) if a and b then return math.min(a, b) end return a or b end
	local function High(a, b) if a and b then return math.max(a, b) end return a or b end
	pl, ph, ql, qh = Low(opl, pl), High(oph, ph), Low(oql, ql), High(oqh, qh)
	if not (pl and ph) then return end
	rec.dr = Ranges(rec) or {}
	rec.dr[day] = ("%.0f,%.0f,%s,%s"):format(pl, ph, ql and ("%.0f"):format(ql) or "", qh and ("%.0f"):format(qh) or "")
end

-- One more scan's market price (and how many were listed), into the day's
-- averages and range.
function Data.AddScan(rec, day, price, listed)
	Data.MergeRange(rec, day, price, price, listed, listed)
	local n = Data.Scans(rec, day)
	local old = rec.d[day]
	if old then price = math.floor(old + (price - old) / (n + 1) + 0.5) end
	local oldListed = rec.dq and rec.dq[day]
	if listed and oldListed then listed = math.floor(oldListed + (listed - oldListed) / (n + 1) + 0.5) end
	Data.SetDay(rec, day, price, n + 1, listed)
end

-- How many were listed on the day (nil when not known).
function Data.Listed(rec, day)
	return rec.dq and rec.dq[day]
end

-- Sets the day's range outright (nil low/high: none).
function Data.SetRange(rec, day, pl, ph, ql, qh)
	Ranges(rec)
	if not (pl and ph) then
		if rec.dr then
			rec.dr[day] = nil
			if not next(rec.dr) then rec.dr = nil end
		end
		return
	end
	rec.dr = rec.dr or {}
	rec.dr[day] = ("%.0f,%.0f,%s,%s"):format(pl, ph, ql and ("%.0f"):format(ql) or "", qh and ("%.0f"):format(qh) or "")
end

-- Forgets the item's prices for the day (not Volume's ds: that's yours alone).
function Data.ClearDay(rec, day)
	Ranges(rec)
	rec.d[day] = nil
	for _, k in ipairs({ "dn", "dq", "dr" }) do
		local t = rec[k]
		if t then
			t[day] = nil
			if not next(t) then rec[k] = nil end
		end
	end
end

---------------------------------------------------------------------------
-- Which scans each day's averages hold (realm.scans, see the top)
---------------------------------------------------------------------------
-- Prices kept before realm.scans: which scans each day holds isn't known.
-- It stands as one made-up scan, a negative number worked out from the
-- day's prices - so copies whose days were the same (synced before) have the
-- same one, and ones that differ, different ones: Sync.lua then adds those
-- days together, once. pause: as Data.Prune's.
local LOG_STEP = math.log(2 ^ 32) / 4095
local function Quantize(p) -- (as Sync.lua sends prices, so a price and its synced copy match)
	local code = (p and p > 1) and math.floor(math.log(p) / LOG_STEP + 0.5) or 0
	if code > 4095 then code = 4095 end
	return math.floor(math.exp(code * LOG_STEP) + 0.5)
end
local OLD_DAYS = 175743 -- how many different made-up scans there can be

function Data.InitScans(realm, pause)
	if not realm or realm.scans then return end
	local ids, n = {}, 0
	for id in pairs(realm.items) do
		n = n + 1
		ids[n] = id
	end
	local sums = {}
	for i = 1, n do
		local id = ids[i]
		local rec = realm.items[id]
		if rec and rec.d then
			for day, price in pairs(rec.d) do
				local v = (id * 7919 + Quantize(price) * 104729 + Data.Scans(rec, day) * 1299709
					+ (Data.Listed(rec, day) or 0) * 15485863) % 1000003
				sums[day] = ((sums[day] or 0) + (v * v + id) % OLD_DAYS) % OLD_DAYS
			end
		end
		if pause and i % 100 == 0 then pause() end
	end
	if realm.scans then return end -- (done meanwhile)
	realm.scans = {}
	for day, sum in pairs(sums) do realm.scans[day] = { -(sum + 1) } end
end

function Data.HasScan(realm, day, t)
	local set = realm.scans and realm.scans[day]
	if not set then return false end
	for _, v in ipairs(set) do
		if v == t then return true end
	end
	return false
end

function Data.AddScanTime(realm, day, t)
	Data.InitScans(realm)
	local set = realm.scans[day]
	if not set then
		realm.scans[day] = { t }
		return
	end
	for i, v in ipairs(set) do
		if v == t then return end
		if v > t then
			table.insert(set, i, t)
			return
		end
	end
	set[#set + 1] = t
end

local function PruneItem(realm, id, rec, oldest)
	local any = false
	for day in pairs(rec.d) do
		if day < oldest then
			rec.d[day] = nil
			if rec.dn then rec.dn[day] = nil end
			if rec.dq then rec.dq[day] = nil end
			if rec.ds then rec.ds[day] = nil end
			if rec.dr then rec.dr[day] = nil end
		else
			any = true
		end
	end
	if rec.dn and not next(rec.dn) then rec.dn = nil end
	if rec.dq and not next(rec.dq) then rec.dq = nil end
	if rec.ds and not next(rec.ds) then rec.ds = nil end
	if rec.dr and not next(rec.dr) then rec.dr = nil end
	if not any then realm.items[id] = nil end
end

-- Forget days older than the history setting (and items with nothing left).
-- pause: called now and then, to spread the work over frames (Sync.lua).
function Data.Prune(house, pause)
	local realm = ns.Realm(house)
	if not realm then return end
	local oldest = Data.Today() - ns.db.historyDays
	for day in pairs(realm.scans or {}) do
		if day < oldest then realm.scans[day] = nil end
	end
	if not pause then
		for id, rec in pairs(realm.items) do PruneItem(realm, id, rec, oldest) end
		return
	end
	-- The IDs first: items can come and go while it waits.
	local ids, n = {}, 0
	for id in pairs(realm.items) do
		n = n + 1
		ids[n] = id
	end
	for i = 1, n do
		if i % 50 == 0 then pause() end
		local id = ids[i]
		local rec = realm.items[id]
		if rec then PruneItem(realm, id, rec, oldest) end
	end
end

-- The item's days with prices, oldest first: { { day, price }, ... }
function Data.History(rec)
	local list = {}
	for day, price in pairs(rec.d) do list[#list + 1] = { day, price } end
	table.sort(list, function(a, b) return a[1] < b[1] end)
	return list
end

function Data.TrendDays()
	return math.max(2, math.min(ns.db.trendDays, ns.db.historyDays))
end

-- A straight line through the daily prices of the trend period (least squares).
-- Returns slope (copper per day), the line's value today, how many days back
-- the oldest price in the period is, and that price; nil with fewer than two
-- days of prices.
function Data.Fit(rec)
	local today = Data.Today()
	local from = today - Data.TrendDays()
	local n, sx, sy, sxx, sxy = 0, 0, 0, 0, 0
	local oldest = today
	for day, price in pairs(rec.d) do
		if day >= from then
			local x = day - today
			n, sx, sy, sxx, sxy = n + 1, sx + x, sy + price, sxx + x * x, sxy + x * price
			if day < oldest then oldest = day end
		end
	end
	if n < 2 then return nil end
	local den = n * sxx - sx * sx
	if den == 0 then return nil end
	local slope = (n * sxy - sx * sy) / den
	return slope, (sy - slope * sx) / n, math.max(1, today - oldest), rec.d[oldest]
end

-- How much the price moved over the days the trend period has prices for
-- (span: at most the trend period), in percent, and what the line projects
-- for the same time ahead. Only measuring the days that have prices keeps two
-- days of history from being stretched into a week-long rise or fall.
-- The move is from the real price on the period's first day to the line's
-- today: the line's own start can be far below any real price (flat for a
-- week, then a jump: 2s to 12s read as +2000%).
-- Returns pct, projected, slope, now, span; nil without enough history.
function Data.Trend(rec)
	local slope, now, span, before = Data.Fit(rec)
	if not slope then return nil end
	if not before or before <= 0 or now <= 0 then return nil end
	return (now - before) / before * 100, math.max(0, now + slope * span), slope, now, span
end

-- The latest scan's listings, cheapest first (bid-only ones last):
-- { { count = auctions, buyout = per stack, stack = n, unit = per item, bid = per stack }, ... }
-- (Scans saved before sellers were dropped have ",seller" after each entry;
-- the pattern ignores it.)
function Data.Listings(rec)
	local list = {}
	if not (rec and rec.l) then return list end
	for entry in rec.l:gmatch("[^;]+") do
		local n, buyout, stack, bid = entry:match("^(%d+),(%d+),(%d+),(%d+)")
		if n then
			buyout, stack, bid = tonumber(buyout), tonumber(stack), tonumber(bid)
			list[#list + 1] = {
				count = tonumber(n), buyout = buyout, stack = stack, bid = bid,
				unit = (buyout > 0 and buyout or bid) / math.max(1, stack),
			}
		end
	end
	table.sort(list, function(a, b)
		if (a.buyout > 0) ~= (b.buyout > 0) then return a.buyout > 0 end
		if a.unit ~= b.unit then return a.unit < b.unit end
		return a.stack < b.stack
	end)
	return list
end

-- key: an item ID, or a suffix's key (see "Random-suffix items").
function Data.Name(key, rec)
	local name = rec and rec.nm
	if name then return name end
	if Data.IsVariant(key) then
		-- Synced ones come without names: the item's own and the suffix's,
		-- if it's been seen (anywhere: suffixes are shared between items).
		local own = Data.OwnName(Data.ItemID(key))
		if not own then return nil end
		local text = ns.db and ns.db.suffixNames and ns.db.suffixNames[math.floor(key / VARIANT)]
		if text then return own .. " " .. text end
		return own .. " (other)"
	end
	if C_Item and C_Item.GetItemNameByID then
		name = C_Item.GetItemNameByID(key)
		if name and rec then rec.nm = name end
	end
	return name
end
