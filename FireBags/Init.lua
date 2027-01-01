-- Shared setup: saved settings, printing, and a tiny event bus every file uses.
local ADDON, ns = ...
ns.ADDON = ADDON

local DEFAULTS = {
	columns = 10,      -- slots per row in the bag window
	bankColumns = 14,  -- slots per row in the bank window
	slotSpacing = 4,   -- gap between slots (both windows)
	markScale = 1,     -- size of the lock and junk icons on items
	smoothScroll = true, -- the mouse wheel glides the slots instead of jumping
	bagRows = 8,       -- rows of slots the bag window shows (more scroll)
	bankRows = 10,     -- ...and the bank window
	bankTabsSeparate = false, -- bank tabs as their own sections (true) or one grid (false)
	scale = 1,
	locked = false,
	showKeyring = true,
	newItemGlow = true,
	redUnusable = true,  -- tint items you can't use red
	autoSellJunk = true, -- sell junk (and items marked as junk) when a vendor opens
	sortOnOpen = false,  -- sort your bags each time the bag window opens
	-- (These four are what a new character starts with: each has their own, Categories.lua.)
	categoriesBags = false, -- group the bag window's slots into categories
	categoriesBank = false, -- ...and the bank window's
	categoryGroups = false, -- All Items: each category in its own titled section (Categories.lua)
	collapseFree = false,   -- ...with General's empty slots as one tile saying how many
	tooltipCounts = true, -- "Bags: 12  Bank: 40" on item tooltips
	craftCounts = true,   -- profession windows count your bank too
	craftVendor = true,   -- ...and show how many more you could make by buying vendor reagents
	background = "default", -- window background: default, rock, marble, dark
}

function ns.Print(msg)
	print("|cffff8030FireBags|r: " .. msg)
end

---------------------------------------------------------------------------
-- Errors: WoW hides Lua errors unless scriptErrors is on, so FireBags prints
-- its own (each distinct message once per session).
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

---------------------------------------------------------------------------
-- Events: ns.On(event, fn) lets any file listen without its own frame.
-- Events that don't exist on this client are silently ignored.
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
	local started = ns.timings and debugprofilestop()
	for _, fn in ipairs(handlers[event]) do
		ns.SafeCall(fn, ...)
	end
	if started then ns.Timed(event, started) end
end)

---------------------------------------------------------------------------
-- Timings (only while /fbags profile runs): ns.timings[label] = { total,
-- worst, count } in ms. ns.Timed(label, debugprofilestop() from before).
---------------------------------------------------------------------------
function ns.Timed(label, started)
	local timings = ns.timings
	if not timings then return end
	local ms = debugprofilestop() - started
	local t = timings[label]
	if not t then
		t = { total = 0, worst = 0, count = 0 }
		timings[label] = t
	end
	t.total, t.count = t.total + ms, t.count + 1
	if ms > t.worst then t.worst = ms end
end

---------------------------------------------------------------------------
-- Saved settings
---------------------------------------------------------------------------
ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	FireBagsDB = FireBagsDB or {}
	local db = FireBagsDB
	for k, v in pairs(DEFAULTS) do
		if db[k] == nil then db[k] = v end
	end
	db.positions = db.positions or {}
	db.chars = db.chars or {} -- per-character data (bank snapshots)
	db.vendorItems = db.vendorItems or {} -- [itemID] = true for items merchants sell (Crafting.lua)
	-- Section order was for the whole account; it's per character now
	-- (Window.lua): each character starts from the old one.
	if db.sectionOrder then
		for _, char in pairs(db.chars) do
			if type(char) == "table" and not char.sectionOrder then
				char.sectionOrder = {}
				for where, list in pairs(db.sectionOrder) do
					local copy = {}
					for i, v in ipairs(list) do copy[i] = v end
					char.sectionOrder[where] = copy
				end
			end
		end
		db.sectionOrder = nil
	end

	-- Older versions saved a single window position.
	if db.position then
		db.positions.inventory = db.positions.inventory or db.position
		db.position = nil
	end
	-- v2: the stone background was briefly the default; go back to the frame's own.
	if (db.settingsVersion or 1) < 2 then
		db.background = "default"
		db.settingsVersion = 2
	end
	-- v3: a soul bag in the reagent bag slot was taken for a reagent bag, and
	-- the reagents it refused were remembered as never fitting one.
	if db.settingsVersion < 3 then
		db.refused = nil
		db.settingsVersion = 3
	end
	-- v4: reagents whose move into the reagent bag was checked too soon were
	-- remembered as never fitting one (Linen Cloth, Peacebloom...).
	if db.settingsVersion < 4 then
		db.refused = nil
		db.settingsVersion = 4
	end
	-- Sorting is always FireBags' own now (no "Sort with" choice).
	db.sortMode, db.blizzardBankOnce = nil, nil
	ns.db = db
	ns.MergeBlankRealm(db)
	ns.Categories.Init(db)
end)

---------------------------------------------------------------------------
-- The realm's name, for per-character keys ("Name - Realm"). Forever's
-- client started giving "" for it (2026-11-20): the last real name seen
-- stands in (before one's seen: the one in the saved keys), and a character
-- saved under the blank name ("Name - ") goes back with the rest.
---------------------------------------------------------------------------
function ns.RealmName()
	local name = GetRealmName and GetRealmName()
	if type(name) == "string" and name ~= "" then
		if ns.db then ns.db.realmName = name end
		return name
	end
	return ns.db and ns.db.realmName or ""
end

function ns.MergeBlankRealm(db)
	if not db.realmName then
		local found, count = nil, 0
		for key in pairs(db.chars) do
			local realm = key:match("^.- %- (.+)$")
			if realm and realm ~= found then found, count = realm, count + 1 end
		end
		if count == 1 then db.realmName = found end
	end
	local realm = db.realmName
	if not realm then return end
	for key, b in pairs(db.chars) do
		local name = key:match("^(.-) %- $")
		if name then
			local to = name .. " - " .. realm
			local a = db.chars[to]
			if not a then
				db.chars[to] = b
			else
				-- The newer bank snapshot, and the actions if any were set up since.
				if b.bank and (b.bank.time or 0) > (a.bank and a.bank.time or 0) then a.bank = b.bank end
				if b.actions and #b.actions > 0 then a.actions = b.actions end
				for k, v in pairs(b) do
					if a[k] == nil then a[k] = v end
				end
			end
			db.chars[key] = nil
		end
	end
end
