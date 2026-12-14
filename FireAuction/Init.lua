-- Shared setup: saved settings, printing, money/time formatting and a tiny
-- event bus every file uses.
local ADDON, ns = ...
ns.ADDON = ADDON

local DEFAULTS = {
	autoScan = true,  -- scan by itself when you open the auction house (if the game allows one)
	tooltip = true,   -- auction price + trend in item tooltips
	minimapButton = true, -- the coin on the minimap (MinimapButton.lua)
	markValuable = true,  -- gold coin on bag items worth at least markPrice (BagIcons.lua)
	markPrice = 5000,     -- copper per item (50 silver)
	craftProfit = true,   -- profit line in profession windows (Crafting.lua)
	craftWorth = true,    -- "Worth as <crafted item>" on reagent tooltips, from your saved recipes (Crafting.lua)
	announceSales = true, -- big announcement when one of your auctions sells (Sales.lua)
	sellAtMarket = true,  -- the sell page starts at the market price, not the cheapest listing's (QuickBuy.lua SellStartPrice)
	quickBuyCheapest = false, -- Quick buy takes only the lowest price within "Up to" per click (QuickBuy.lua)
	quickBuyAsk = 100000, -- copper: Quick buy asks before one click spends more (10g), once per AH visit (0 = never)
	quickBuyLeave = 1, -- Quick buy leaves at least this many listed under "Up to" (QuickBuy.lua Walk; 0 = off)
	quickBuyMargin = 10, -- percent: Quick buy asks when "Up to" is within this of the market price, once per AH visit (0 = never)
	historyDays = 30, -- how many days of prices to keep
	trendDays = 7,    -- how far back the trend looks (and how far ahead it projects)
}
ns.DEFAULTS = DEFAULTS

-- The game allows a full auction house scan about this often.
ns.SCAN_COOLDOWN = 15 * 60

-- Now, in seconds since 1970 (as time()), by the realm's clock: your PC's
-- clock being wrong doesn't misdate anything, and guild members' scans share
-- one clock. Your PC's when the game doesn't give it.
function ns.Now()
	local t = GetServerTime and GetServerTime()
	if t and t > 0 then return t end
	return time()
end

function ns.Print(msg)
	print("|cffff8030FireAuction|r: " .. msg)
end

ns.debug = false
-- Also kept in ns.db.debugLog (the last DEBUG_LINES), to read after a
-- /reload. Turning debug on starts it afresh.
local DEBUG_LINES = 500
function ns.Debug(msg)
	if not ns.debug then return end
	print("|cff80a0ffFireAuction debug|r: " .. msg)
	local db = ns.db
	if not db then return end
	db.debugLog = db.debugLog or {}
	local log = db.debugLog
	log[#log + 1] = ("%s %.3f %s"):format(date("%H:%M:%S"), GetTime(), msg)
	if #log > DEBUG_LINES then table.remove(log, 1) end
end

---------------------------------------------------------------------------
-- Errors: WoW hides Lua errors unless scriptErrors is on, so FireAuction
-- prints its own (each distinct message once per session).
---------------------------------------------------------------------------
local reported = {}
function ns.ReportError(err)
	local msg = tostring(err)
	if reported[msg] then return end
	reported[msg] = true
	ns.Print("|cffff4040error:|r " .. msg)
end

function ns.SafeCall(fn, ...)
	return xpcall(fn, ns.ReportError, ...)
end

-- The standard click sound for our own buttons (Blizzard's play it in their
-- own click handlers); checkboxes get the on / off ones. sound: a SOUNDKIT
-- name to play instead.
function ns.ClickSound(widget, sound)
	widget:HookScript("OnClick", function(self)
		if not (PlaySound and SOUNDKIT) then return end
		local kit = SOUNDKIT[sound or "IG_MAINMENU_OPTION"]
		if not sound and self.GetChecked and self:GetObjectType() == "CheckButton" then
			kit = self:GetChecked() and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF
		end
		if kit then PlaySound(kit) end
	end)
end

---------------------------------------------------------------------------
-- Events: ns.On(event, fn). Events this client doesn't have are ignored.
---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local handlers = {}

function ns.On(event, fn)
	if not handlers[event] then
		handlers[event] = {}
		pcall(eventFrame.RegisterEvent, eventFrame, event)
	end
	table.insert(handlers[event], fn)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
	for _, fn in ipairs(handlers[event]) do
		ns.SafeCall(fn, ...)
	end
end)

---------------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------------
local GOLD = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
local SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
local COPPER = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"

-- "12g 34s 56c" with coin icons; small coins are left off big amounts.
-- How long an auction lasts, in seconds, by the duration's place in the Sell
-- page's list (1 = the shortest). Read from the game's own labels ("2 Hours"),
-- as the lengths differ between clients; 2, 8 and 24 hours if they can't be read.
function ns.DurationSeconds(index)
	local text = ({ AUCTION_DURATION_ONE, AUCTION_DURATION_TWO, AUCTION_DURATION_THREE })[index]
	local hours = type(text) == "string" and tonumber(text:match("(%d+)"))
	return (hours or ({ 2, 8, 24 })[index] or 24) * 3600
end

-- Auctions you've cancelled (from any window). The game also says an auction
-- was cancelled - or expired - when part of a commodity listing sells, so a
-- cancel only counts if it's one of these.
local cancelled = {}
if C_AuctionHouse and C_AuctionHouse.CancelAuction and hooksecurefunc then
	hooksecurefunc(C_AuctionHouse, "CancelAuction", function(auctionID)
		if auctionID then cancelled[auctionID] = ns.Now() end
	end)
end
function ns.YouCancelled(auctionID)
	local at = auctionID and cancelled[auctionID]
	return at ~= nil and ns.Now() - at < 300
end
-- An auction listed at `at` lasting `length` seconds has run its time (near
-- enough: the game's clock and ours differ a little).
function ns.TimeUp(at, length)
	return at ~= nil and length ~= nil and ns.Now() >= at + length - 600
end

function ns.Money(copper)
	copper = math.floor((copper or 0) + 0.5)
	local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
	local parts = {}
	-- Gold always with its silver (so sums add up); copper only under a gold.
	if g > 0 then parts[#parts + 1] = (BreakUpLargeNumbers and BreakUpLargeNumbers(g) or g) .. GOLD end
	if s > 0 or g > 0 then parts[#parts + 1] = s .. SILVER end
	if (c > 0 and g == 0) or #parts == 0 then parts[#parts + 1] = c .. COPPER end
	return table.concat(parts, " ")
end

-- "+12%" in green, "-8%" in red, "0%" in grey.
function ns.Percent(pct)
	if math.abs(pct) < 0.5 then return "|cff9999990%|r" end
	local rounded = pct > 0 and math.floor(pct + 0.5) or math.ceil(pct - 0.5)
	local text = ("%+d%%"):format(rounded)
	return (pct > 0 and "|cff40ff40" or "|cffff5050") .. text .. "|r"
end

function ns.TimeAgo(t)
	local s = math.max(0, ns.Now() - (t or 0))
	if s < 60 then return "just now" end
	if s < 3600 then
		local m = math.floor(s / 60)
		return m .. (m == 1 and " minute ago" or " minutes ago")
	end
	if s < 86400 then
		local h = math.floor(s / 3600)
		return h .. (h == 1 and " hour ago" or " hours ago")
	end
	local d = math.floor(s / 86400)
	return d .. (d == 1 and " day ago" or " days ago")
end

-- The newest full scan we have: our own, or one a guild member synced.
-- Returns its time (0 = none) and whether it came from a sync.
function ns.LastScan(realm)
	if not realm then return 0, false end
	local own, synced = realm.lastScan or 0, realm.syncedFull or 0
	return math.max(own, synced), synced > own
end

-- "Last scan 5 minutes ago (synced)", or nil if there's none.
function ns.LastScanText(realm)
	local t, synced = ns.LastScan(realm)
	if t <= 0 then return nil end
	return "Last scan " .. ns.TimeAgo(t) .. (synced and " (synced)" or "")
end

---------------------------------------------------------------------------
-- Saved settings
---------------------------------------------------------------------------
-- The game loads nothing at all from a saved file it can't read (one too
-- big: "Saving" below), and the addon would start empty and save
-- that over it. FireAuctionCharDB (saved per character, in its own file)
-- notes that there were prices, so that's caught and told loudly at login,
-- while the game's FireAuction.lua.bak still has the last good copy.
local function CheckLoaded()
	local note = FireAuctionCharDB
	if FireAuctionDB ~= nil or not (type(note) == "table" and (note.items or 0) > 0) then return end
	local msg = "your saved prices didn't load - the game couldn't read FireAuction's saved file."
		.. " Before you /reload or log out, copy WTF\\Account\\<account>\\SavedVariables\\FireAuction.lua.bak"
		.. " somewhere safe: it's the last good copy, and the game replaces it when it next saves."
	ns.Print("|cffff4040" .. msg .. "|r")
	C_Timer.After(8, function()
		ns.Print("|cffff4040saved prices didn't load - see the message above before you /reload or log out.|r")
		if RaidNotice_AddMessage and RaidWarningFrame then
			RaidNotice_AddMessage(RaidWarningFrame, "FireAuction: saved prices didn't load - see chat", { r = 1, g = 0.25, b = 0.25 })
		end
	end)
end

ns.On("PLAYER_LOGOUT", function()
	local n = 0
	for _, realm in pairs(ns.db and ns.db.realms or {}) do
		for _ in pairs(realm.items or {}) do n = n + 1 end
	end
	FireAuctionCharDB = FireAuctionCharDB or {}
	FireAuctionCharDB.items = n
end)

---------------------------------------------------------------------------
-- Saving: so the saved files never get near that limit, everything kept
-- in tables is saved packed into text and unpacked at load - the items
-- (Data.lua "Saving the items"), the archive (Archive.lua "Saving"), and
-- here the rest of FireAuctionDB but its plain settings:
--   db.packed = { [key] = text (Data.Pack) }
-- One that can't be read stays packed, to be saved again as it was.
---------------------------------------------------------------------------
local function UnpackRest(db)
	local packed = db.packed
	if type(packed) ~= "table" then return end
	for key, s in pairs(packed) do
		local ok, v = pcall(ns.Data.Unpack, s)
		if ok then
			-- (Over one an older version made empty, not knowing it was packed.)
			db[key], packed[key] = v, nil
		else
			ns.ReportError("couldn't read the saved " .. tostring(key) .. ": " .. tostring(v))
		end
	end
	if not next(packed) then db.packed = nil end
end

local function PackRest(db)
	local packed = type(db.packed) == "table" and db.packed or {}
	for key, v in pairs(db) do
		if type(v) == "table" and key ~= "realms" and key ~= "packed" and packed[key] == nil then
			local ok, s = pcall(ns.Data.Pack, v)
			if ok then
				packed[key], db[key] = s, nil
			else
				ns.ReportError("couldn't pack the " .. tostring(key) .. ": " .. tostring(s))
			end
		end
	end
	db.packed = next(packed) and packed or nil
end

-- The saved tables (FireAuctionDB, FireAuctionHistoryDB) stay just as they
-- were loaded - packed - all session: the addon works on copies of them
-- (ns.db, Archive.lua's db), which are packed and put in their place only
-- at logout, once all of it packed. Should the game save without that
-- (closed during a loading screen, 2026-12-14: everything unpacked was
-- saved, too big to load), it saves what it loaded.
-- Packed, a saved table is mostly long strings: copying it is quick.
function ns.CopySaved(t, seen)
	seen = seen or {}
	if seen[t] then return seen[t] end
	local out = {}
	seen[t] = out
	for k, v in pairs(t) do
		out[k] = type(v) == "table" and ns.CopySaved(v, seen) or v
	end
	return out
end

-- Whether all of it packed (else what didn't).
local function AllPacked(db)
	for key, realm in pairs(db.realms or {}) do
		if next(realm.items or {}) then return false, "the prices of " .. tostring(key) end
	end
	local kept = db.packed or {}
	for key, v in pairs(db) do
		if type(v) == "table" and key ~= "realms" and key ~= "packed" and kept[key] == nil then
			return false, "the " .. tostring(key)
		end
	end
	return true
end

-- Registered at login, after every file's own: so it runs last, once
-- nothing else will change them.
local packing
ns.On("PLAYER_LOGIN", function()
	if packing then return end
	packing = true
	ns.SafeCall(ns.Data.CheckFast)
	ns.On("PLAYER_LOGOUT", function()
		local t0 = debugprofilestop()
		if ns.Archive then ns.SafeCall(ns.Archive.PackForSave) end -- (and puts it in place)
		local db = ns.db
		if not db then return end
		ns.SafeCall(ns.Data.PackForSave)
		ns.SafeCall(PackRest, db)
		local ok, why = AllPacked(db)
		FireAuctionCharDB = FireAuctionCharDB or {}
		if ok then
			db.packMs = math.floor(debugprofilestop() - t0 + 0.5) -- (how long saving took, for checking)
			FireAuctionDB = db
			FireAuctionCharDB.notSaved = nil
		else
			-- What was loaded is saved again; told at the next login.
			FireAuctionCharDB.notSaved = why
		end
	end)
end)

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	ns.SafeCall(CheckLoaded)
	local note = FireAuctionCharDB
	-- (Set at logout when the copy didn't all pack: then what was loaded was saved again.)
	for _, why in ipairs({ type(note) == "table" and note.notSaved or false, type(note) == "table" and note.historyNotSaved or false }) do
		if why then ns.Print(("|cffff4040last session wasn't saved (%s didn't pack) - please report this.|r"):format(tostring(why))) end
	end
	local t0 = debugprofilestop()
	local db = ns.CopySaved(type(FireAuctionDB) == "table" and FireAuctionDB or {})
	UnpackRest(db)
	-- "Leave one at the seed price" became "leave N under Up to": off stays off.
	if db.quickBuyLeaveSeed == false and db.quickBuyLeave == nil then db.quickBuyLeave = 0 end
	db.quickBuyLeaveSeed = nil
	for k, v in pairs(DEFAULTS) do
		if db[k] == nil then db[k] = v end
	end
	db.realms = db.realms or {} -- ["Realm - Faction"] = { items = {...}, lastScan, lastRequest }
	db.vendorPrices = db.vendorPrices or {} -- [itemID] = copper per item, learned at merchants
	db.favorites = db.favorites or {} -- [itemID] = true: pinned to the top of the price window
	db.recipes = db.recipes or {} -- [recipeID] = { o = output itemID, m = made per craft, r = { { qty, itemID, ... }, ... } }
	db.craftMaxPrice, db.targetProfit = nil, nil -- replaced by craftWorth
	db.quickBuy = db.quickBuy or {} -- [itemID] = { want = how many, max = copper each } (QuickBuy.lua)
	-- db.randomItems: [itemID] = own name (or true) for items with random suffixes, each priced on its own;
	-- db.suffixNames, db.suffixBonus: what each suffix is called, and its bonus ID in links (Data.lua)
	db.suffixSamples = nil -- (was for working out how links carry the suffix)
	ns.db = db
	ns.Data.UnpackItems(db) -- (saved packed: Data.lua "Saving the items")
	db.unpackMs = math.floor(debugprofilestop() - t0 + 0.5) -- (how long loading took, for checking)
	local moved = ns.MergeBlankRealm and ns.MergeBlankRealm(db)
	if moved and moved > 0 then ns.Print("prices and sales saved without a realm name were put back under " .. db.realmName .. ".") end
	ns.SafeCall(ns.Data.DropMixedRecords)
end)

-- Prices per auction house: your faction's ("Realm - Horde") and the neutral
-- one in Booty Bay, Gadgetzan and Everlook ("Realm - Neutral").
--   house: "faction" or "neutral"; nil means the one you're using - the
--   neutral house while you're at it (ns.house, set by Scan.lua), otherwise
--   your faction's.
ns.house = nil

-- The auction house's cut of a sale: 5%, the neutral one's 15%.
function ns.Cut(house)
	return (house or ns.house) == "neutral" and 0.15 or 0.05
end

function ns.HouseName(house)
	house = house or ns.house or "faction"
	if house == "neutral" then return "Neutral" end
	return UnitFactionGroup("player") or "Faction"
end

function ns.Realm(house)
	if not ns.db then return nil end
	local faction = UnitFactionGroup("player")
	if not faction then return nil end -- too early
	house = house or ns.house or "faction"
	local key = ns.RealmName() .. " - " .. (house == "neutral" and "Neutral" or faction)
	local realms = ns.db.realms
	if not realms[key] then realms[key] = { items = {}, lastScan = 0, lastRequest = 0 } end
	return realms[key]
end
