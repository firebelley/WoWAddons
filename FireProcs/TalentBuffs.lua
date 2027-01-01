-- Proc buffs in combat, asked for one at a time.
--
-- In combat the game hides your buffs from addons, and the usual way of
-- reading them (going through the list) stops working entirely. But some
-- buffs it never hides, and those can still be asked for one at a time - by
-- name or by spell ID. So each time your buffs change in a fight, these are
-- looked up, and one that has just appeared is the proc:
-- - each proc buff seen before, by its spell ID (learned out of combat, by
--   Auras.lua: Quick Shots, whose talent is called Deadly Aspects);
-- - each talent of yours that works by chance, or says you gain a buff of its
--   own name (Rapid Killing), by its name (Fingers of Frost, whose buff has
--   the talent's name).
-- Buffs the game does hide simply come back as nothing: /fprocs status says
-- which ones those are. (Out of combat, Auras.lua sees every buff anyway.)
local _, ns = ...
local API, Spells = ns.API, ns.Spells

local CHECK_DELAY = 0.05

local TalentBuffs = {}
ns.TalentBuffs = TalentBuffs

local names = {}      -- talent names to look up (rebuilt when the talents change)
local builtFrom       -- the Spells.passives list `names` was made from
local unread = false  -- some talent's text hadn't loaded yet: read again next time
local up = {}         -- [name or spell ID] = true while that buff is on you
local explained = {}  -- [name] = true once /fprocs debug has said it's hidden
local silent = true   -- the first look in a fight only notes what's already there

-- Talents that work by chance, or give a buff named after them ("you gain
-- Rapid Killing"): their tooltip says so.
local function Names()
	local passives = Spells.passives
	if builtFrom ~= passives or unread then
		builtFrom = passives
		unread = false
		wipe(names)
		for _, p in ipairs(passives or {}) do
			if p.talent then
				local text = Spells.PassiveText(p)
				if text == "" then unread = true end
				if text:find("chance", 1, true) or text:find("gain " .. p.name:lower(), 1, true) then
					names[#names + 1] = p
				end
			end
		end
	end
	return names
end

-- true = on you, false = not on you, nil = hidden by the game.
local function Lookup(name)
	local fn = C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName
	if not fn then return nil end
	local ok, aura = pcall(fn, "player", name, "HELPFUL")
	if not ok or API.IsSecret(aura) then return nil end
	if aura == nil then return false end
	return type(aura) == "table" and not API.IsSecret(aura.name), aura
end

-- true = on you, false = not on you, nil = hidden by the game.
local function LookupID(id)
	local fn = C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID
	if not fn then return nil end
	local ok, aura = pcall(fn, id)
	if not ok or API.IsSecret(aura) then return nil end
	if aura == nil then return false end
	return type(aura) == "table", aura
end

-- How the game hides a spell's buff: Enum.SecrecyLevel (0 never, 1 always,
-- 2 depends - in combat, for one), or nil if it won't say.
local ALWAYS_SECRET = 1
local function Secrecy(id)
	local S = C_Secrets
	if not (S and S.GetSpellAuraSecrecy) then return nil end
	local ok, level = pcall(S.GetSpellAuraSecrecy, id)
	if not ok or API.IsSecret(level) or type(level) ~= "number" then return nil end
	return level
end
local SECRECY_TEXT = { [0] = "never hidden", [1] = "hidden in combat", [2] = "may be hidden in combat" }

-- Auras.lua, out of combat: a proc buff of yours. Remembered by spell ID.
function TalentBuffs.Learn(a)
	local id = a.spellId
	if type(id) ~= "number" or API.IsSecret(id) or type(a.name) ~= "string" then return end
	local known = ns.db.procBuffs[id]
	if known and known.name == a.name then return end
	local secrecy = Secrecy(id)
	ns.db.procBuffs[id] = { name = a.name, icon = a.icon, secrecy = secrecy }
	ns.Trace(("%s (id %d) remembered: %s"):format(a.name, id, SECRECY_TEXT[secrecy] or "the game won't say if it's hidden in combat"))
end

-- A buff with no timer is the talent's own passive showing, not a proc.
local function Permanent(aura)
	local d = aura and aura.duration
	return type(d) == "number" and not API.IsSecret(d) and d <= 0
end

-- One lookup's result. key: the name or spell ID it was looked up by.
local function Found(key, name, icon, found, aura)
	if not explained[key] and (found == nil or type(key) == "number") then
		explained[key] = true
		ns.Trace(name .. (found == nil and ": can't be looked up in combat (the game hides it)"
			or ": can be looked up in this fight"))
	end
	if found == nil then
		return
	elseif found and not up[key] then
		up[key] = true
		if not silent and not Permanent(aura) then
			if Spells.WasRecentlyCast(name, type(key) == "number" and key or nil) then
				return ns.Trace(name .. ": appeared in combat, but you just cast or used it")
			end
			ns.Trace(name .. ": found in combat")
			ns.Proc(name, (aura and not API.IsSecret(aura.icon) and aura.icon) or icon, "aura", "detectBuffs")
		end
	elseif not found then
		up[key] = nil
	end
end

local function Check()
	if not API.AurasRestricted() then
		wipe(up) -- (out of combat, Auras.lua announces them)
		silent = true
		return
	end
	for id, b in pairs(ns.db.procBuffs) do
		if b.secrecy ~= ALWAYS_SECRET then
			-- (The game may answer "not on you" for a buff it's hiding: ask first.)
			if API.SpellAuraHidden(id) then
				Found(id, b.name, b.icon, nil)
			else
				Found(id, b.name, b.icon, LookupID(id))
			end
		end
	end
	for _, p in ipairs(Names()) do
		Found(p.name, p.name, p.icon, Lookup(p.name))
	end
	silent = false
end

local queued = false
local function QueuedCheck()
	queued = false
	ns.SafeCall(Check)
end
local function RequestCheck()
	if queued then return end
	queued = true
	C_Timer.After(CHECK_DELAY, QueuedCheck)
end

-- UNIT_AURA still fires in combat; its contents are hidden, but it says when
-- to look.
ns.OnUnit("UNIT_AURA", "player", RequestCheck)
ns.On("PLAYER_REGEN_DISABLED", RequestCheck) -- (the silent first look)
ns.On("PLAYER_REGEN_ENABLED", function()
	wipe(up)
	wipe(explained) -- (said again each fight: hidden or not can change)
	silent = true
end)

-- For /fprocs status: what a lookup by name gives right now.
function TalentBuffs.Describe()
	local parts = {}
	for _, p in ipairs(Names()) do
		local found = Lookup(p.name)
		parts[#parts + 1] = p.name .. " (" .. (found == nil and "hidden" or found and "on you" or "not on you") .. ")"
	end
	return #parts > 0 and table.concat(parts, ", ") or "none"
end

-- For /fprocs status: the proc buffs remembered, and whether combat hides them.
function TalentBuffs.DescribeLearned()
	local parts = {}
	for id, b in pairs(ns.db.procBuffs) do
		parts[#parts + 1] = ("%s (%s)"):format(b.name, SECRECY_TEXT[b.secrecy] or "unknown")
	end
	table.sort(parts)
	return #parts > 0 and table.concat(parts, ", ") or "none yet (each is learned the first time it's seen out of combat)"
end
