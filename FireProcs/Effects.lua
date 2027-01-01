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
-- - melee attack speed ("increasing melee attack speed by 30%": Deadly
--   Aspects' Quick Strikes): the game says when you swing and how long that
--   swing takes, so one exactly that much shorter than the last is the haste.
--   It also says when your attack speed changes (not to what): a buff that
--   comes with your swing and changes it is the haste too, known at once.
-- - spells becoming free, instant or faster: Changes.lua, already.
-- Some talents need no measuring: "when you kill a non-trivial enemy... you
-- gain Rapid Killing" happens on every such kill. So when something dies and a
-- buff appears that moment, you have it. (Never for a talent with a chance to
-- work on a kill: other buffs come with a kill too, like Thrill of Adventure.)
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
local talents = {} -- { p = talent, how = "shots"/"spells"/"kill"/nil, factor, melee, lasts }
                     -- factor/melee: ranged/melee attack speed, 1.3 = 30% faster
local builtFrom, unread

-- Works on every kill: "when you kill a...", "after killing a...", with no
-- "20% chance" to. ("20% increased critical strike chance" is an effect.)
local function OnEveryKill(d)
	return (d:find("when you kill a", 1, true) or d:find("after killing a", 1, true)) and not d:find("%d%% chance")
end

-- kind: "ranged" or "melee".
local function SpeedFactor(d, kind)
	local pct = d:match(kind .. " attack speed by (%d+)%%")
	return pct and 1 + tonumber(pct) / 100
end

local function Talents()
	local passives = Spells.passives
	if builtFrom == passives and not unread then return talents end
	builtFrom, unread = passives, false
	wipe(talents)
	for _, p in ipairs(passives or {}) do
		if p.talent then
			local d = Spells.PassiveText(p)
			if d == "" then unread = true end
			if OnEveryKill(d) then
				talents[#talents + 1] = { p = p, how = "kill", lasts = DEFAULT_LASTS }
			elseif d:find("chance", 1, true) then
				local t = { p = p, lasts = tonumber(d:match("for (%d+) sec")) or DEFAULT_LASTS }
				t.factor, t.melee = SpeedFactor(d, "ranged"), SpeedFactor(d, "melee")
				if t.factor then
					t.how = "shots"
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

-- The talent a buff on you (readable: out of combat) belongs to when it's named
-- differently, by what its tooltip says it does: Quick Shots, "Ranged attack
-- speed increased by 30%." -> Deadly Aspects (Quick Strikes: melee). Or nil.
function Effects.TalentFor(instance)
	local T = C_TooltipInfo
	if not (instance and T and T.GetUnitBuffByAuraInstanceID) then return nil end
	local ok, data = pcall(T.GetUnitBuffByAuraInstanceID, "player", instance)
	if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
	for _, line in ipairs(data.lines) do
		local text = line.leftText
		text = type(text) == "string" and not API.IsSecret(text) and text:lower() or ""
		local ranged = tonumber(text:match("ranged attack speed increased by (%d+)%%"))
		local melee = tonumber(text:match("melee attack speed increased by (%d+)%%"))
		for _, t in ipairs((ranged or melee) and Talents() or {}) do
			if (ranged and t.factor == 1 + ranged / 100) or (melee and t.melee == 1 + melee / 100) then return t.p.name end
		end
	end
	return nil
end

-- What happened in your fights this session, kept in the saved data to check
-- how this works out (the latest ones; started over each login).
local LOG_MAX = 400
local function Log(kind, value)
	local f = ns.db and ns.db.fightLog
	if not f then return end
	if #f >= LOG_MAX then table.remove(f, 1) end
	f[#f + 1] = ("%.2f %s %s"):format(GetTime(), kind, tostring(value))
end

---------------------------------------------------------------------------
-- A buff appeared (not from your own cast)
---------------------------------------------------------------------------
local lastCount       -- buffs on the game's buff bar at its last redraw
local grewAt = -1     -- when a redraw last showed exactly one more buff
local gainedAt = -1   -- when a redraw last showed more buffs, however many
local auraAt = -2     -- when your buffs last changed
local batchAt = -2    -- when they first changed since the last check
local killAt = -100   -- when something last died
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
	if before and now and now > before then gainedAt = GetTime() end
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

-- Buffs that came as something died: your on-every-kill talents.
local KILL_WINDOW = 0.1
local function WithKill(at) return math.abs(at - killAt) <= KILL_WINDOW end

local function CheckKill()
	if gainedAt < batchAt or not WithKill(gainedAt) then return end
	Log("buff", ("appeared %.2f after a kill"):format(gainedAt - killAt))
	if gainedAt - ownCastAt < OWN_CAST and gainedAt >= ownCastAt then return Log("not by the kill", "you just cast something") end
	if IsInGroup() and Effects.GroupBuffedYou(gainedAt) then return end
	for _, t in ipairs(Talents()) do
		if t.how == "kill" then
			Log("announce", t.p.name .. ": a buff came with a kill")
			ns.Trace(t.p.name .. ": a buff came with a kill")
			ns.Proc(t.p.name, t.p.icon, "aura", "detectBuffs")
		end
	end
end

---------------------------------------------------------------------------
-- Melee swings
---------------------------------------------------------------------------
local SWING_WINDOW = 0.1   -- a buff this close to your swing came with it
local SWING_SLACK = 0.02   -- how exactly a swing's length has to fit (1.28-1.32 for 1.3)
local MAIN, OFF, RANGED = 0, 1, 2 -- Enum.PlayerSwingType

local swingLength = {}     -- [swing type] = seconds: your last swing's, or read out of combat
local lastSwing = -100     -- when you last swung (either hand)
local spedUpAt, spedUpBy = -100, nil -- when a swing came that much shorter than the one before
local hasteGain = nil      -- when you last gained a buff that a melee talent may explain
local speedAt = -100       -- when the game last said your attack speed changed
local speedEventOK = true  -- false once it said so with nothing changed: no proof then

local function FindMelee(factor)
	local only, n = nil, 0
	for _, t in ipairs(Talents()) do
		if t.melee and (not factor or math.abs(t.melee - factor) <= SWING_SLACK) then only, n = t, n + 1 end
	end
	return n == 1 and only or nil
end

local function AnnounceMelee(talent, why)
	hasteGain = nil
	Log("announce", talent.p.name .. ": " .. why)
	ns.Trace(talent.p.name .. ": " .. why)
	ns.Proc(talent.p.name, talent.p.icon, "aura", "detectBuffs")
end

-- A swing shorter by what a talent promises, after you gained a buff.
local function CheckSpedUp()
	if not hasteGain or spedUpAt < hasteGain - SWING_WINDOW then return false end
	local talent = FindMelee(spedUpBy)
	if not talent or spedUpAt - hasteGain > talent.lasts then return false end
	AnnounceMelee(talent, ("your swings are %.0f%% faster since a buff appeared"):format((spedUpBy - 1) * 100))
	return true
end

local function CheckSwing()
	if gainedAt < batchAt or not FindMelee() then return end
	if gainedAt >= ownCastAt and gainedAt - ownCastAt < OWN_CAST then return end -- your own spell's buff
	hasteGain = gainedAt
	if CheckSpedUp() then return end
	local swung, sped = math.abs(gainedAt - lastSwing), math.abs(gainedAt - speedAt)
	Log("buff", ("appeared %.2f from a swing, %.2f from a speed change"):format(swung, sped))
	if swung > SWING_WINDOW or sped > SWING_WINDOW or not speedEventOK then return end
	if IsInGroup() and Effects.GroupBuffedYou(gainedAt) then return end -- (the next swing tells)
	AnnounceMelee(FindMelee(), "a buff came with your swing and changed your attack speed")
end

local function OnSwing(length, kind)
	local t = GetTime()
	if API.IsSecret(kind) or API.IsSecret(length) or type(length) ~= "number" or length <= 0 then
		lastSwing = t -- (not seen so far: then only the speed change can tell)
		return Log("swing", "hidden")
	end
	local before = swingLength[kind]
	swingLength[kind] = length
	if kind ~= MAIN and kind ~= OFF then return end
	lastSwing = t
	Log("swing", ("%s %.3f"):format(kind == MAIN and "main" or "off", length))
	if before and before / length > 1 + SWING_SLACK then
		spedUpAt, spedUpBy = t, before / length
		CheckSpedUp()
	end
end

-- Your attack speed, while it can be read. Returns whether it changed.
local function ReadSwingLengths()
	if API.AurasRestricted() or not UnitAttackSpeed then return nil end
	local ok, main, off, ranged = pcall(UnitAttackSpeed, "player")
	if not ok then return nil end
	local changed = false
	local function Keep(kind, v)
		if API.IsSecret(v) or type(v) ~= "number" or v <= 0 then return end
		if math.abs((swingLength[kind] or 0) - v) > 0.001 then changed = true end
		swingLength[kind] = v
	end
	Keep(MAIN, main)
	Keep(OFF, off)
	Keep(RANGED, ranged)
	return changed
end

local function OnAttackSpeed()
	local t = GetTime()
	local changed = ReadSwingLengths()
	if changed == nil then
		Log("speed", "changed")
	elseif not changed and t - speedAt > SWING_WINDOW and speedEventOK then
		-- Said with a buff that didn't change it? Then it can't tell haste from
		-- other buffs. (Checked next frame: the buff may be told after it.)
		C_Timer.After(0, function()
			if auraAt ~= t then return end
			speedEventOK = false
			Log("speed", "said to change when it didn't")
		end)
	end
	speedAt = t
end

local function CheckAppeared()
	if UnitAffectingCombat("player") then
		Log("auras", ("changed: hidden %s, bar %s, your cast %.2f before"):format(tostring(API.AurasRestricted()),
			grewAt >= auraAt and grewAt - auraAt <= CHECK_DELAY and "one longer" or "not longer", auraAt - ownCastAt))
	end
	if not API.AurasRestricted() then return end -- (out of combat, Auras.lua sees the buff itself)
	CheckKill()
	CheckSwing()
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
	elseif shot and math.abs(auraAt - shot) <= SAME_MOMENT and WithKill(auraAt) then
		Log("not instant", "something died at that moment")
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
	ReadSwingLengths()
	ns.db.lastFight = nil
	ns.db.fightLog = {}
end)

ns.OnUnit("UNIT_AURA", "player", function()
	auraAt = GetTime()
	if queued then return end
	queued = true
	batchAt = auraAt
	C_Timer.After(CHECK_DELAY, QueuedCheck)
end)

-- Something died: by you or your group, or anything near you (an enemy can die
-- from your Serpent Sting). Who it was may be hidden; that it happened isn't.
local function OnDeath(event)
	return function()
		if killAt ~= GetTime() then Log("death", event) end
		killAt = GetTime()
	end
end
ns.On("PARTY_KILL", OnDeath("PARTY_KILL"))
ns.On("UNIT_DIED", OnDeath("UNIT_DIED"))

ns.On("PLAYER_SWING", OnSwing)
ns.OnUnit("UNIT_ATTACK_SPEED", "player", OnAttackSpeed)
ns.On("PLAYER_REGEN_ENABLED", ReadSwingLengths)

ns.OnUnit("UNIT_RANGEDDAMAGE", "player", ReadNormalSpeed)
ns.On("PLAYER_EQUIPMENT_CHANGED", function()
	ReadNormalSpeed()
	wipe(swingLength) -- (another weapon, another length: nothing to compare the next swing with)
	ReadSwingLengths()
end)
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
		elseif t.how == "kill" then
			how = "in combat, as something dies"
		else
			how = "out of combat only"
		end
		if t.melee then
			how = (t.how == "shots" and how .. "; " or "") .. "in combat, by your melee swings"
		end
		parts[#parts + 1] = ("%s: %s"):format(t.p.name, how)
	end
	return #parts > 0 and table.concat(parts, "; ") or "none"
end
