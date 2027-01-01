-- Proc buffs: buffs from you that you didn't cast - Clearcasting, Flurry,
-- Enrage, Shadow Trance, Holy Strength (Crusader), trinket and set procs...
-- Plus long buffs other players give you (Arcane Intellect, Fortitude...).
local _, ns = ...
local API, Spells = ns.API, ns.Spells

local STAY_MAX = 60 -- proc buffs up to this long get an icon until they end;
                    -- longer ones only get the announcement
local PROC_MAX = 300 -- a buff of yours longer than this is food, an elixir, a
                     -- scroll or a spell's (Demonic Sacrifice's) - not a proc

local Auras = {}
ns.Auras = Auras

local present = {} -- candidate buffs at the last scan, by key
local seen = {}    -- every buff at the last scan, by key (for debug output)
local procs = {}   -- keys of buffs announced as procs (shown in the icon row)
local lastSignature
local live = false -- false while taking the silent first look after loading
local wasRestricted = false
local fightAt = -100 -- when the last fight started
ns.On("PLAYER_REGEN_DISABLED", function() fightAt = GetTime() end)

-- In combat, this client hides most buffs from addons (only some spells' buffs
-- stay readable). Readable ones are handled as usual; hidden ones are assumed
-- unchanged until combat ends, when everything is checked again: a proc from
-- the fight that wasn't noticed then is announced if most of it is left.
Auras.hidden = 0

-- Returns "proc", "gift" (a long buff from someone else) or nil plus the reason
-- (only with explain: it's for debug output, and runs for every buff, often).
local function Classify(a, explain)
	-- Some procs carry no caster at all, and neither do buffs from anyone
	-- outside your group (a passing priest's Renew): the game's own flag tells
	-- them apart. Where it won't say, a short buff with nobody behind it is
	-- treated as yours (buffs from group members name them: "party1"...).
	local mine = a.source == "player"
		or (a.source == nil and a.fromMe ~= false and a.duration > 0 and (a.fromMe or a.duration <= STAY_MAX))
	if mine then
		-- Permanent buffs are passives and stances, never procs.
		if a.duration <= 0 then return nil, "permanent (passive, stance or aura)" end
		if a.duration > PROC_MAX then
			return nil, explain and ("yours and %ss long: food, an elixir or the like"):format(tostring(a.duration))
		end
		local own = Spells.OwnSpellFor(a.name)
		if own then return nil, explain and ("belongs to your spell " .. Spells.Describe(own)) end
		return "proc"
	end
	if a.source == nil and a.fromMe then return nil, "yours, but permanent" end
	-- Short buffs from others are left out - healers' HoTs would never stop.
	if a.duration > STAY_MAX then return "gift" end
	return nil, explain and ("from %s, %ss long (only buffs over %ss from others count)"):format(
		tostring(a.source), tostring(a.duration), STAY_MAX)
end

local function Describe(a)
	return ("%s (id %s, from %s, %ss)"):format(a.name, tostring(a.spellId), tostring(a.source), tostring(a.duration))
end

-- A fight just ended and this proc buff can be read: is it one you gained in
-- the fight (Rapid Killing, from the kill that ended it) and haven't been told
-- about? Returns the name to announce it by, or nil plus the reason.
local function MissedInFight(a, before)
	-- (A refreshed buff keeps its instance; one gained anew gets another.)
	if before and (not a.instance or a.instance == before.instance) then return nil, "you had it before the fight" end
	local left = a.expires - GetTime()
	if left < a.duration / 2 then return nil, "gained in the fight, but mostly over" end
	local name = ns.Effects.TalentFor(a.instance) or a.name -- (Quick Shots: announced as Deadly Aspects)
	if ns.NoticedSince(name, fightAt) or ns.SpellChangedNear(a.expires - a.duration) then
		return nil, "already noticed in the fight"
	end
	return name
end

function Auras.Update()
	local restricted = API.AurasRestricted()
	-- Just left combat: buffs that were hidden reappear, most of them not new.
	local resync = wasRestricted and not restricted
	wasRestricted = restricted

	local now, seenNow, sig = {}, {}, {}
	Auras.hidden = API.ForEachAura("player", "HELPFUL", function(a)
		Spells.RememberIcon(a.name, a.icon)
		local key = a.spellId or a.name
		seenNow[key] = true
		local kind, why = Classify(a, ns.tracing)
		if kind then
			a.gift = kind == "gift"
			now[key] = a
			-- Remembered, to be asked for by ID in combat (TalentBuffs.lua).
			if kind == "proc" and not restricted and not Spells.WasRecentlyCast(a.name, a.spellId) then
				ns.TalentBuffs.Learn(a)
			end
		else
			if a.source == "player" then
				sig[#sig + 1] = a.name -- your own spells: stealth, shouts, seals...
			end
			if ns.tracing and live and not seen[key] then
				ns.Trace("buff " .. Describe(a) .. " skipped: " .. why)
			end
		end
	end)
	API.ForEachAura("player", "HARMFUL", function(a) sig[#sig + 1] = a.name end)
	seen = seenNow

	if restricted then
		local t = GetTime()
		for key, a in pairs(present) do
			if not now[key] and API.AuraIsSecret(a.spellId) and (a.expires == 0 or a.expires > t) then
				now[key] = a
			end
		end
	end

	-- Gaining or losing one of these (stealth, Forbearance, a stun...) changes what
	-- you can cast, which mustn't be mistaken for an ability lighting up.
	table.sort(sig)
	local signature = table.concat(sig, "\031")
	if lastSignature and signature ~= lastSignature then ns.Reactive.Quiet() end
	lastSignature = signature

	if live and not resync and Spells.count > 0 then
		for key, a in pairs(now) do
			if not present[key] then
				if not a.gift and Spells.WasRecentlyCast(a.name, a.spellId) then
					ns.Trace("buff " .. Describe(a) .. " skipped: you just cast or used it")
				elseif ns.Proc(a.name, a.icon, "aura", a.gift and "detectGifts" or "detectBuffs") then
					ns.Trace("buff " .. Describe(a) .. " announced")
					if a.duration <= STAY_MAX then procs[key] = true end
				end
			end
		end
	end
	if live and resync and Spells.count > 0 then
		for key, a in pairs(now) do
			if not a.gift and a.duration <= STAY_MAX and not Spells.WasRecentlyCast(a.name, a.spellId) then
				local name, why = MissedInFight(a, present[key])
				if not name then
					ns.Trace("buff " .. Describe(a) .. " skipped after the fight: " .. why)
				elseif ns.Proc(name, a.icon, "aura", "detectBuffs") then
					ns.Trace("buff " .. Describe(a) .. " announced: gained in the fight")
					procs[key] = true
				end
			end
		end
	end
	present = now

	local list = {}
	for key in pairs(procs) do
		local a = now[key]
		if a and not ns.db.muted[a.name] then
			list[#list + 1] = a
		else
			procs[key] = nil
		end
	end
	table.sort(list, function(x, y) return x.name < y.name end)
	ns.Display.SetAuras(list)
end

-- For /fprocs debug: what FireProcs makes of every buff you have right now.
function Auras.DescribeCurrent()
	local any = false
	local hidden = API.ForEachAura("player", "HELPFUL", function(a)
		any = true
		local kind, why = Classify(a, true)
		ns.Trace("  " .. Describe(a) .. ": " .. (kind and ("counts (" .. kind .. ")") or ("skipped, " .. why)))
	end)
	if not any then ns.Trace("  (no readable buffs)") end
	if hidden > 0 then ns.Trace(("  + %d buff(s) hidden from addons right now"):format(hidden)) end
end

ns.OnUnit("UNIT_AURA", "player", function() Auras.Update() end)

-- A fight just ended: your buffs can be read again, but nothing changes to
-- say so - look now (and a moment later, in case the game takes a moment to
-- lift the hiding), while the fight's procs are still on you.
local function LookAfterFight() ns.SafeCall(Auras.Update) end
ns.On("PLAYER_REGEN_ENABLED", function()
	LookAfterFight()
	C_Timer.After(0.5, LookAfterFight)
end)

-- After any loading screen, take a silent look so existing buffs aren't announced.
ns.On("PLAYER_ENTERING_WORLD", function()
	live = false
	Auras.Update()
	live = true
end)
