-- Shared setup: saved settings, printing, and a tiny event bus every file uses.
local ADDON, ns = ...
ns.ADDON = ADDON

local DEFAULTS = {
	sound = true,
	showIcons = true,  -- icons (with timers) for active proc buffs under the announcements
	scale = 1,         -- size of the announcements
	hold = 1.5,        -- seconds an announcement stays before fading
	-- What to announce (see Options.lua).
	detectBuffs = true,     -- proc buffs: Clearcasting, Flurry...
	detectAbilities = true, -- abilities that light up: Overpower, Execute...
	glowButtons = true,     -- ...and make their action buttons glow
	detectChanges = true,   -- spells that become free/instant: Missile Barrage...
	detectDrain = true,     -- life-drain heals: Touch of the Grave
	detectGifts = true,     -- long buffs from other players: Arcane Intellect...
	detectTriggered = true, -- spells that go off by themselves
	-- Buff reminders (see SelfBuffs.lua).
	remindBuffs = true,     -- notice when your own long buffs are gone
	remindAnnounce = true,  -- ...announce it once
	remindIcon = true,      -- ...and keep an icon up until you recast it
	remindIconMinutes = 0,  -- ...or until this many minutes have passed (0 = no limit)
	missingInBuffs = false, -- ...shown among your buffs (the game's buff frame) instead (Display.lua)
	-- Timer bars on the game's buff icons (see BuffBars.lua).
	buffBars = false,
	buffBarHeight = 4,      -- pixels
	buffBarCenter = false,  -- shrink from both ends toward the middle
	buffBarAbove = false,   -- above the icons instead of below
}
ns.DEFAULTS = DEFAULTS

function ns.Print(msg)
	print("|cffff8030FireProcs|r: " .. msg)
end

-- /fprocs debug: explains every decision in chat.
ns.tracing = false
function ns.Trace(msg)
	if ns.tracing then print("|cff80a0ffFireProcs debug|r: " .. msg) end
end

---------------------------------------------------------------------------
-- Errors: WoW hides Lua errors unless scriptErrors is on, so FireProcs prints
-- its own (each distinct message once per session).
---------------------------------------------------------------------------
local reported = {}
function ns.ReportError(err)
	local msg = tostring(err)
	if reported[msg] then return end
	reported[msg] = true
	ns.Print("|cffff4040error:|r " .. msg)
end

-- (xpcall passes the arguments itself: no table or function made per call.)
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
	for _, fn in ipairs(handlers[event]) do
		ns.SafeCall(fn, ...)
	end
end)

-- Like ns.On, but only for one unit (so UNIT_AURA from the whole raid doesn't
-- wake us up). fn receives the same arguments as the event.
-- In combat the game hides which unit some events (UNIT_AURA...) are about,
-- and comparing a hidden value fails - so when the game already filters to
-- the unit, don't check it again.
function ns.OnUnit(event, unit, fn)
	local f = CreateFrame("Frame")
	if pcall(f.RegisterUnitEvent, f, event, unit) then
		f:SetScript("OnEvent", function(_, _, _, ...) ns.SafeCall(fn, unit, ...) end)
	else
		pcall(f.RegisterEvent, f, event)
		f:SetScript("OnEvent", function(_, _, u, ...)
			if issecretvalue and issecretvalue(u) then return end
			if u == unit then ns.SafeCall(fn, u, ...) end
		end)
	end
end

---------------------------------------------------------------------------
-- Saved settings, per character (FireProcsCharDB).
--
-- They used to be shared by the whole account (FireProcsDB). A character's
-- first login with per-character settings starts from a copy of those, so
-- nothing has to be set up again; FireProcsDB itself is left alone, so every
-- character - including new ones - starts from the same place.
---------------------------------------------------------------------------
local function Copy(t)
	if type(t) ~= "table" then return t end
	local out = {}
	for k, v in pairs(t) do out[k] = Copy(v) end
	return out
end

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	if type(FireProcsCharDB) ~= "table" then
		FireProcsCharDB = type(FireProcsDB) == "table" and Copy(FireProcsDB) or {}
	end
	local db = FireProcsCharDB
	for k, v in pairs(DEFAULTS) do
		if db[k] == nil then db[k] = v end
	end
	db.muted = db.muted or {} -- [spell name] = true, or "auto" when FireProcs muted it
	db.seen = db.seen or {}   -- [spell name] = true for every proc announced so far
	db.selfBuffs = db.selfBuffs or {} -- [buff name] = { icon, on, group } for buff reminders
	db.enchantNames = db.enchantNames or {} -- [weapon enchant ID] = name read from the weapon's tooltip
	db.buffNames = db.buffNames or {} -- [spell ID] = item buff's name with its effect, "Well Fed (Spell Damage +22)"
	-- Item buffs were first named after their text's first line, which for
	-- Well Fed here can be the experience bonus they all share: named again
	-- once (their settings move to the new name).
	if not db.buffNamesRead then
		wipe(db.buffNames)
		db.buffNamesRead = true
	end
	db.procBuffs = db.procBuffs or {} -- [spell ID] = { name, icon, secrecy }: proc buffs seen (TalentBuffs.lua)
	db.enchantDurations = db.enchantDurations or {} -- [weapon enchant ID] = longest seconds left seen (BuffBars.lua)
	-- Two enchants on one weapon used to get each other's length (Wizard Oil
	-- saved as 2 hours, from a Spellstone): forget them once; each is learned
	-- again the next time it's applied.
	if not db.enchantDurationsMatched then
		wipe(db.enchantDurations)
		db.enchantDurationsMatched = true
	end
	-- Buffs "a spell of yours gives under another name" used to be learned from
	-- anything appearing as you cast (someone's Battle Shout, an elixir): those
	-- are dropped once; real ones (Demonic Sacrifice's) are learned again.
	if not db.aliasesChecked then
		for name, e in pairs(db.selfBuffs) do
			if type(e) == "table" and e.from then db.selfBuffs[name] = nil end
		end
		db.aliasesChecked = true
	end
	-- Weapon enchants used to be linked as alternatives when another one was
	-- on the same weapon (Wizard Oil "replaced" by a Spellstone that was there
	-- all along), so the oil was never reminded: unlink them once. Real
	-- replacements (one poison for another) are learned again.
	if not db.enchantGroupsChecked then
		for _, e in pairs(db.selfBuffs) do
			local g = type(e) == "table" and e.group and db.selfBuffs[e.group]
			if type(e) == "table" and (e.enchant or (type(g) == "table" and g.enchant)) then e.group = nil end
		end
		db.enchantGroupsChecked = true
	end
	-- Tracking used to be linked when one went on as another went off (Find
	-- Herbs with Track Humanoids), but several can be on at once: unlink once.
	if not db.trackingGroupsChecked then
		for _, e in pairs(db.selfBuffs) do
			local g = type(e) == "table" and e.group and db.selfBuffs[e.group]
			if type(e) == "table" and (e.tracking or (type(g) == "table" and g.tracking)) then e.group = nil end
		end
		db.trackingGroupsChecked = true
	end
	ns.db = db
end)
