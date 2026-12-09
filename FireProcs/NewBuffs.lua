-- Proc buffs in combat, by noticing a new buff appear.
--
-- In combat the game hides your buffs from addons: not even their names can
-- be read, so a proc's buff can't be recognised (and a talent's buff often has
-- another name than the talent anyway: Deadly Aspects gives "Quick Shots").
-- But the game's own buff bar still shows how many buffs you have, and the
-- game still passes along each new buff's name and icon - unreadable, but
-- they can be shown as they are. So: one more buff on the bar, one buff just
-- added, and nothing cast by you a moment before = a proc, announced with
-- its own name and icon.
--
-- Not told apart: a buff someone else puts on you mid-fight (a healer's heal
-- over time) looks the same. And as the name can't be read, these can't be
-- muted by name. (Buffs whose name can be read go the usual way.)
-- Out of combat, Auras.lua sees every buff anyway.
local _, ns = ...
local API, Spells = ns.API, ns.Spells

local CHECK_DELAY = 0.1 -- the buff bar redraws on the same event: look after it has
local OWN_CAST = 0.5    -- a buff this soon after a cast of yours is that cast's

local lastCount   -- buffs on the game's buff bar at its last redraw
local grewAt = -1 -- when a redraw last showed exactly one more buff
local auraAt = -2 -- when your buffs last changed
local pending     -- the single aura just added then (its data, maybe hidden)
local ownCastAt = -100
local casting = false

-- Buffs on the game's buff bar right now, or nil if it can't be told.
local function BuffCount()
	local bf = BuffFrame
	if not (bf and type(bf.auraFrames) == "table") then return nil end
	local n = 0
	for _, b in ipairs(bf.auraFrames) do
		local shown = b:IsShown()
		if API.IsSecret(shown) then return nil end
		if shown and not b.isAuraAnchor then
			local t = b.buttonInfo and b.buttonInfo.auraType
			if API.IsSecret(t) then return nil end
			if t == "Buff" then n = n + 1 end
		end
	end
	return n
end

-- Each time the buff bar redraws. (It also redraws on its own, when a long
-- buff nears its end and stops being tucked away: that's why the growth has
-- to come with a buff change, at the same moment.)
local function OnRedraw()
	local before, now = lastCount, BuffCount()
	lastCount = now
	if before and now and now == before + 1 then grewAt = GetTime() end
end

local function Check()
	local a = pending
	pending = nil
	if not API.AurasRestricted() then return end -- (out of combat, Auras.lua announces it)
	if grewAt < auraAt or grewAt - auraAt > CHECK_DELAY then return end
	if auraAt - ownCastAt < OWN_CAST then return ns.Trace("a buff appeared as you cast something: not a proc") end
	if not a then return ns.Trace("a buff appeared, but the game didn't say which") end
	local name, icon = a.name, a.icon
	if not API.IsSecret(icon) and type(icon) ~= "number" and type(icon) ~= "string" then icon = nil end
	if not API.IsSecret(name) then
		if type(name) ~= "string" then return end
		if Spells.OwnSpellFor(name) or Spells.WasRecentlyCast(name) then
			return ns.Trace(name .. ": appeared in combat, but it's from your own spell")
		end
		ns.Trace(name .. ": appeared in combat")
		return ns.Proc(name, icon, "aura", "detectBuffs")
	end
	if ns.db.detectBuffs == false then return end
	ns.Trace("a buff appeared in combat (its name is hidden): announced")
	ns.Display.Alert(name, icon)
end

local queued = false
local function QueuedCheck()
	queued = false
	ns.SafeCall(Check)
end

ns.On("PLAYER_LOGIN", function()
	if BuffFrame and type(BuffFrame.UpdateAuraButtons) == "function" then
		hooksecurefunc(BuffFrame, "UpdateAuraButtons", function() ns.SafeCall(OnRedraw) end)
		OnRedraw()
	end
end)

ns.OnUnit("UNIT_AURA", "player", function(_, info)
	auraAt = GetTime()
	pending = nil
	local added = type(info) == "table" and not API.IsSecret(info) and info.addedAuras
	if type(added) == "table" and not API.IsSecret(added) and #added == 1 and type(added[1]) == "table" then
		pending = added[1]
	end
	if queued then
		pending = nil -- (two changes at once: can't tell which buff is which)
		return
	end
	queued = true
	C_Timer.After(CHECK_DELAY, QueuedCheck)
end)

-- Your own casts: instant ones as you cast them, ones with a cast time as
-- they finish. (Auto Shot and the like aren't "sent" by you, so a proc they
-- trigger still counts.)
ns.OnUnit("UNIT_SPELLCAST_SENT", "player", function() ownCastAt = GetTime() end)
ns.OnUnit("UNIT_SPELLCAST_START", "player", function() casting = true end)
ns.OnUnit("UNIT_SPELLCAST_CHANNEL_START", "player", function() ownCastAt = GetTime() end)
ns.OnUnit("UNIT_SPELLCAST_SUCCEEDED", "player", function()
	if casting then ownCastAt = GetTime() end
	casting = false
end)
for _, event in ipairs({ "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED" }) do
	ns.OnUnit(event, "player", function() casting = false end)
end
