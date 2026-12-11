-- Proc talents in combat, recognised by what they do.
--
-- In combat the game hides your buffs from addons - which buff just appeared
-- can't be read. Two things can still be told:
-- - THAT a buff appeared: the game's buff bar shows one more, as your buffs
--   change, and you didn't just cast anything;
-- - what it then does, if that can be measured.
-- Each talent of yours that works by chance says in its tooltip what it does,
-- so when a buff appears, the effect that talent promises is watched for. If
-- it happens, that talent procced. If it doesn't, nothing is announced.
--
-- Effects that can be measured:
-- - ranged attack speed ("increasing ranged attack speed by 30%": Deadly
--   Aspects' Quick Shots): your Auto Shots are timed. Casting and moving only
--   ever delay a shot, so shots exactly that much closer together than your
--   normal speed (read out of combat) can only be the haste.
-- - spells becoming free, instant or faster: Changes.lua, already.
-- Others (more crit, more damage, "as if frozen") change nothing an addon can
-- read in combat: those talents are announced out of combat only.
-- /fprocs status lists which is which.
local _, ns = ...
local API, Spells = ns.API, ns.Spells

local Effects = {}
ns.Effects = Effects

local CHECK_DELAY = 0.1 -- the buff bar redraws on the same event: look after it has
local OWN_CAST = 0.5    -- a buff this soon after a cast of yours is that cast's
local GAP_SLACK = 0.12  -- seconds a sped-up gap may be off (seen: 1.23-1.40 for 1.31)
local DEFAULT_LASTS = 10 -- seconds to watch, when the talent doesn't say

---------------------------------------------------------------------------
-- Talents and what they do
---------------------------------------------------------------------------
local talents = {} -- { p = talent, how = "shots"/"spells"/nil, factor, lasts }
local builtFrom, unread

local function Talents()
	local passives = Spells.passives
	if builtFrom == passives and not unread then return talents end
	builtFrom, unread = passives, false
	wipe(talents)
	for _, p in ipairs(passives or {}) do
		if p.talent then
			local d = Spells.PassiveText(p)
			if d == "" then unread = true end
			if d:find("chance", 1, true) then
				local t = { p = p, lasts = tonumber(d:match("for (%d+) sec")) or DEFAULT_LASTS }
				local pct = d:match("ranged attack speed by (%d+)%%")
				if pct then
					t.how, t.factor = "shots", 1 + tonumber(pct) / 100
				elseif d:find("cast time", 1, true) or d:find("instant", 1, true) or d:find("mana cost", 1, true)
					or d:find("costs no", 1, true) or d:find("cast faster", 1, true) then
					t.how = "spells"
				end
				talents[#talents + 1] = t
			end
		end
	end
	return talents
end

-- What happened in your fights this session, kept in the saved data to check
-- how this works out (capped; started over each login).
local LOG_MAX = 400
local function Log(kind, value)
	local f = ns.db and ns.db.fightLog
	if not f or #f >= LOG_MAX then return end
	f[#f + 1] = ("%.2f %s %s"):format(GetTime(), kind, tostring(value))
end

---------------------------------------------------------------------------
-- A buff appeared (not from your own cast)
---------------------------------------------------------------------------
local lastCount       -- buffs on the game's buff bar at its last redraw
local grewAt = -1     -- when a redraw last showed exactly one more buff
local auraAt = -2     -- when your buffs last changed
local ownCastAt = -100
local casting = false
local appeared        -- when the last buff appeared that a talent may explain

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

-- (The bar also redraws on its own, when a long buff nears its end and stops
-- being tucked away: so the growth has to come with a buff change.)
local function OnRedraw()
	local before, now = lastCount, BuffCount()
	lastCount = now
	if before and now and now == before + 1 then grewAt = GetTime() end
end

---------------------------------------------------------------------------
-- Auto Shot timing
---------------------------------------------------------------------------
local SAME_MOMENT = 0.03 -- a buff this close to an Auto Shot came with it

local normalSpeed     -- seconds between Auto Shots, read out of combat
local lastShot        -- when the last Auto Shot went off
local shotBefore      -- the last Auto Shot at or before the buff appeared
local shotsReadable   -- in combat: true = an Auto Shot was readable, false = only hidden casts seen
local autoRepeat = {} -- [spellID] = true/false

local function IsAutoShot(spellID)
	local known = autoRepeat[spellID]
	if known ~= nil then return known end
	known = false
	for _, fn in ipairs({ C_Spell and C_Spell.IsRangedAutoAttackSpell, C_Spell and C_Spell.IsAutoRepeatSpell, IsAutoRepeatSpell }) do
		local ok, yes = pcall(fn, spellID)
		if ok and not API.IsSecret(yes) and yes then known = true break end
	end
	autoRepeat[spellID] = known
	return known
end

local function ReadNormalSpeed()
	if API.AurasRestricted() or not UnitRangedDamage then return end
	local ok, s = pcall(UnitRangedDamage, "player")
	if ok and not API.IsSecret(s) and type(s) == "number" and s > 0 then normalSpeed = s end
end

-- Your one talent that speeds up shots, or nil (none, or several to choose from).
local function OnlyShotTalent()
	local only, n = nil, 0
	for _, t in ipairs(Talents()) do
		if t.how == "shots" then
			only, n = t, n + 1
		end
	end
	return n == 1 and only or nil, n
end

local function Announce(talent, why)
	appeared, shotBefore = nil, nil
	Log("announce", talent.p.name .. ": " .. why)
	ns.Trace(talent.p.name .. ": " .. why)
	ns.Proc(talent.p.name, talent.p.icon, "aura", "detectBuffs")
end

local function CheckAppeared()
	if UnitAffectingCombat("player") then
		Log("auras", ("changed: hidden %s, bar %s, your cast %.2f before"):format(tostring(API.AurasRestricted()),
			grewAt >= auraAt and grewAt - auraAt <= CHECK_DELAY and "one longer" or "not longer", auraAt - ownCastAt))
	end
	if not API.AurasRestricted() then return end -- (out of combat, Auras.lua sees the buff itself)
	if grewAt < auraAt or grewAt - auraAt > CHECK_DELAY then return end
	if auraAt - ownCastAt < OWN_CAST then return end -- your own spell's buff
	local shot = lastShot
	if shot and normalSpeed and auraAt - shot > 3 * normalSpeed then shot = nil end -- (from an earlier fight)
	appeared, shotBefore = auraAt, shot
	Log("buff", shot and ("appeared %.2f after a shot"):format(auraAt - shot) or "appeared")
	-- A buff that comes the very moment an Auto Shot fires is from that shot -
	-- unless someone in your group finished a cast that same moment: then the
	-- next shot has to confirm it.
	if shot and math.abs(auraAt - shot) <= SAME_MOMENT and IsInGroup() and Effects.GroupBuffedYou(auraAt) then
		Log("not instant", "a group member cast at that moment")
	elseif shot and math.abs(auraAt - shot) <= SAME_MOMENT then
		local only, n = OnlyShotTalent()
		if only then return Announce(only, "a buff came with an Auto Shot") end
		Log("not instant", n .. " talents speed up shots")
	end
	ns.Trace("a buff appeared in combat: watching for a proc talent's effect")
end

-- Sped up by `factor` since the buff: is this gap (prev to t) that much
-- shorter than normal? Only gaps that start after the buff count: the shot
-- already under way when it lands isn't sped up. (Casting or moving only ever
-- delay a shot: a gap that short can only be the haste.)
-- Gaps vary by about a tenth of a second: allow that much, but never so much
-- an ordinary gap could pass.
local function OnSpeedUp(t, prev, factor)
	local expected = normalSpeed / factor
	local slack = math.min(GAP_SLACK, (normalSpeed - expected) / 3)
	return prev > appeared + SAME_MOMENT and math.abs((t - prev) - expected) <= slack
end

local function OnShot(t)
	local prev = lastShot
	if prev and normalSpeed and t - prev > 3 * normalSpeed then prev = nil end -- (a pause: no gap to time)
	lastShot = t
	Log("shot", prev and ("gap %.2f"):format(t - prev) or "first")
	if not (prev and appeared and normalSpeed) then return end
	for _, talent in ipairs(Talents()) do
		if talent.how == "shots" and t - appeared <= talent.lasts and OnSpeedUp(t, prev, talent.factor) then
			return Announce(talent, ("shots %.0f%% faster since a buff appeared"):format((talent.factor - 1) * 100))
		end
	end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local queued = false
local function QueuedCheck()
	queued = false
	ns.SafeCall(CheckAppeared)
end

ns.On("PLAYER_LOGIN", function()
	if BuffFrame and type(BuffFrame.UpdateAuraButtons) == "function" then
		hooksecurefunc(BuffFrame, "UpdateAuraButtons", function() ns.SafeCall(OnRedraw) end)
		OnRedraw()
	end
	ReadNormalSpeed()
	ns.db.lastFight = nil
	ns.db.fightLog = {}
end)

ns.OnUnit("UNIT_AURA", "player", function()
	auraAt = GetTime()
	if queued then return end
	queued = true
	C_Timer.After(CHECK_DELAY, QueuedCheck)
end)

ns.OnUnit("UNIT_RANGEDDAMAGE", "player", ReadNormalSpeed)
ns.On("PLAYER_EQUIPMENT_CHANGED", ReadNormalSpeed)
ns.On("PLAYER_REGEN_ENABLED", function() Log("fight", "ends") end)
ns.On("PLAYER_REGEN_DISABLED", function()
	-- (Neither the last shot - the opening shot fires the same moment the
	-- fight starts - nor a buff that appeared in the last fight: still timed.)
	Log("fight", ("starts, normal speed %s"):format(tostring(normalSpeed)))
end)

-- Your own casts that can buff you: instant ones as you cast them, ones with
-- a cast time as they finish. Not damage spells (Serpent Sting, Arcane Shot:
-- no buff from those), nor starting your auto attack or Auto Shot - and Auto
-- Shot isn't "sent" by you each time, so a proc it triggers still counts.
local function IsAutoAttack(spellID)
	if API.IsSecret(spellID) or type(spellID) ~= "number" then return false end
	if IsAutoShot(spellID) then return true end
	local fn = C_Spell and C_Spell.IsAutoAttackSpell
	local ok, yes = false, nil
	if fn then ok, yes = pcall(fn, spellID) end
	return ok and not API.IsSecret(yes) and yes and true or false
end
-- (A hidden spell counts: it might buff you.)
local function MayBuffYou(spellID)
	if API.IsSecret(spellID) or type(spellID) ~= "number" then return true end
	return not IsAutoAttack(spellID) and not API.IsHarmfulSpell(spellID)
end
ns.OnUnit("UNIT_SPELLCAST_SENT", "player", function(_, _, _, spellID)
	if MayBuffYou(spellID) then ownCastAt = GetTime() end
end)
ns.OnUnit("UNIT_SPELLCAST_START", "player", function(_, _, spellID) casting = MayBuffYou(spellID) end)
ns.OnUnit("UNIT_SPELLCAST_CHANNEL_START", "player", function(_, _, spellID)
	if MayBuffYou(spellID) then ownCastAt = GetTime() end
end)
for _, event in ipairs({ "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED" }) do
	ns.OnUnit(event, "player", function() casting = false end)
end
ns.OnUnit("UNIT_SPELLCAST_SUCCEEDED", "player", function(_, _, spellID)
	local t = GetTime()
	if casting then ownCastAt = t end
	casting = false
	if API.IsSecret(spellID) then
		if API.AurasRestricted() then Log("cast", "hidden") end
		if API.AurasRestricted() and shotsReadable == nil then
			shotsReadable = false
			ns.Trace("a cast of yours was hidden in combat (if Auto Shots are too, they can't be timed)")
		end
		return
	end
	if type(spellID) == "number" and not IsAutoShot(spellID) then Log("cast", spellID) end
	if type(spellID) == "number" and IsAutoShot(spellID) then
		if API.AurasRestricted() then shotsReadable = true end
		OnShot(t)
	end
end)

-- Group members' casts: a buff from one of them could land the same moment
-- as your Auto Shot. (Their damage spells don't count.)
local groupCasts = {} -- { at, spellID or false if hidden }, the last second's
ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
	if API.IsSecret(unit) or type(unit) ~= "string" then return end
	if not (unit:find("^party%d") or unit:find("^raid%d")) or unit:find("pet") then return end
	local id = not API.IsSecret(spellID) and type(spellID) == "number" and spellID or false
	if id and API.IsHarmfulSpell(id) then return end
	local t = GetTime()
	while groupCasts[1] and t - groupCasts[1].at > 1 do table.remove(groupCasts, 1) end
	groupCasts[#groupCasts + 1] = { at = t, spellID = id }
	Log("group cast", unit .. " " .. tostring(id or "hidden"))
end)

-- Did a group member's cast at `at` put a buff on you? Their spell's buff,
-- if the game shows it, is looked up on you; if hidden, it might have.
local function OnYou(spellID)
	local fn = C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID
	if not fn then return true end
	local ok, aura = pcall(fn, spellID)
	return not ok or aura ~= nil
end
function Effects.GroupBuffedYou(at)
	for _, c in ipairs(groupCasts) do
		if math.abs(at - c.at) <= SAME_MOMENT then
			if not c.spellID or API.SpellAuraHidden(c.spellID) ~= false or OnYou(c.spellID) then
				Log("group cast", tostring(c.spellID or "hidden") .. " may have buffed you")
				return true
			end
		end
	end
	return false
end

---------------------------------------------------------------------------
-- /fprocs status
---------------------------------------------------------------------------
function Effects.Describe()
	local parts = {}
	for _, t in ipairs(Talents()) do
		local how
		if t.how == "shots" then
			how = shotsReadable == false and "out of combat only (your casts were hidden in the last fight)"
				or "in combat, by Auto Shot timing" .. (shotsReadable and "" or " (not tried in a fight yet)")
		elseif t.how == "spells" then
			how = "in combat, by your spells changing"
		else
			how = "out of combat only"
		end
		parts[#parts + 1] = ("%s: %s"):format(t.p.name, how)
	end
	return #parts > 0 and table.concat(parts, "; ") or "none"
end
