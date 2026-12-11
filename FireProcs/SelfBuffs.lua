-- Buff reminders: your own long buffs (Water Shield, Lightning Shield, Demon
-- Armor, Ice Armor, Inner Fire...) are announced when they're gone, and/or
-- keep an icon up until you cast them again.
--
-- Which buffs: any buff you cast on yourself from your spellbook that lasts a
-- minute or more, plus spells of yours the game credits to your pet (Soul
-- Link, which has no timer and drops when the pet dies or is dismissed), plus
-- long buffs a spell of yours gives under another name (Demonic Sacrifice:
-- Touch of Shadow, Burning Wish... - alternatives to each other; gone as you
-- cast a spell, like summoning a demon, just the icon, no alert). They're
-- learned as you cast them, and each can be turned off in Options > AddOns >
-- FireProcs > Buffs (or /fprocs buffs).
--
-- Tracking (Find Minerals, Find Herbs, Track Beasts...) counts too: it's read
-- from the minimap's tracking menu, and reminded when it goes off on its own
-- (dying, mostly) - not when you switch it off or to another one yourself.
--
-- Temporary weapon enchants (Firestone, poisons, sharpening stones, a
-- shaman's weapon imbues...) count too: they're on the weapon, not buffs, and
-- readable even in combat. Learned the first time you have one; reminded when
-- it runs out - not when you swap that weapon out or right-click it off.
--
-- Buffs from food, elixirs, scrolls... (yours, a minute or more, not from
-- your spellbook) are listed too, but off until you tick them. Each is named
-- with its effect - "Well Fed (Spell Damage +22)" - so one kind of Well Fed
-- can be reminded and not the others. Replacing it with another of the same
-- name (eating other food) isn't reminded.
--
-- Short buffs you keep up yourself (seals, Slice and Dice): under a minute,
-- from a spell with no cooldown of its own. These are combat-only by default:
-- when one drops during a fight, an alert and an icon until you recast it or
-- the fight ends; nothing out of combat. Short buffs
-- from spells with a cooldown (Sprint, Evasion, Shield Wall) are left alone -
-- they're meant to run out.
--
-- Everything is driven by the game's buff updates (it sends one when a buff
-- runs out, too) - nothing runs on a timer. In combat your buffs are hidden
-- from addons, but a buff seen before the fight can still be checked for by
-- its ID, and its end time is known (estimated from the cast when recast
-- mid-fight), so losing it mid-fight (expired, dispelled, charges used up)
-- is caught. Anything the game wouldn't tell us is caught when combat ends.
--
-- Each buff has two switches on the Buffs page: remind in fights, and out of
-- them (one that drops mid-fight with only the second on is reminded once the
-- fight ends).
--
-- Not reminded: recasting it (refresh), swapping it for an alternative (Water
-- Shield for Lightning Shield - these get linked so either one counts),
-- cancelling it yourself out of combat, or losing it by dying (that one is
-- reminded once you're alive again).
local _, ns = ...
local API, Spells = ns.API, ns.Spells

local MIN_DURATION = 60  -- seconds; shorter buffs aren't worth reminding about
local CANCEL_WINDOW = 1  -- a buff gone this soon after you right-click one off = cancelled on purpose
local ANNOUNCE_THROTTLE = 3
local LOGIN_CHECK = 5    -- seconds after login before checking what's missing
local END_MARGIN = 1     -- in combat, a hidden buff this close to its end time counts as gone
local GCD = 2            -- a cooldown this short right after casting is just the global cooldown
local ALIAS_WINDOW = 1   -- a buff under another name appears this soon after the spell that gives it
local JUDGEMENT = "Judgement" -- uses up a paladin's seal on purpose

local SelfBuffs = {}
ns.SelfBuffs = SelfBuffs

local present = {}  -- [name] = { instance, expires, icon } for tracked buffs on you now
local enchantGroups = {} -- (scratch: [group] = first enchant on you in it, each update)
local missing = {}  -- [group] = name of the buff to show for it
local missingSince = {} -- [group] = when it went missing, for hiding the icon after a while
local hideTimer     -- hides the next icon whose time is up (Options: "Hide the icon after")
local dismissed = {} -- [group] = true: icon right-clicked away, until the buff is back (this session)
local shown = {}       -- the reminder icons on screen right now: { name, icon } list
local diedWith = {} -- [name] = true for buffs lost by dying
local lastIDs       -- aura instance IDs at the last update
local live = false
local announcedAt = {}
local cancelledAt = -100 -- when you last right-clicked a buff off
local traceIDs = false   -- debug: said whether IDs are readable this fight
local updateSource       -- debug: what triggered the current look at your buffs

-- Right-clicking a buff (and /cancelaura macros via the buff frame) goes
-- through these; a buff that vanishes right after was cancelled, not lost.
local function OnCancel() cancelledAt = GetTime() end
for _, fn in ipairs({ "CancelUnitBuff", "CancelSpellByName" }) do
	if type(_G[fn]) == "function" then hooksecurefunc(fn, OnCancel) end
end
if C_UnitAuras and C_UnitAuras.CancelAuraByInstanceID then
	pcall(hooksecurefunc, C_UnitAuras, "CancelAuraByInstanceID", OnCancel)
end
-- Right-clicking a weapon enchant off.
if C_Spell and C_Spell.CancelItemTempEnchantment then
	pcall(hooksecurefunc, C_Spell, "CancelItemTempEnchantment", OnCancel)
end
if type(CancelItemTempEnchantment) == "function" then hooksecurefunc("CancelItemTempEnchantment", OnCancel) end
-- Turning tracking off (or switching it) on the minimap's tracking menu.
if type(CancelTrackingBuff) == "function" then hooksecurefunc("CancelTrackingBuff", OnCancel) end
if C_Minimap then
	for _, fn in ipairs({ "SetTracking", "ClearAllTracking" }) do
		if C_Minimap[fn] then pcall(hooksecurefunc, C_Minimap, fn, OnCancel) end
	end
end

-- Tracking abilities (Find Minerals, Find Herbs, Find Treasure, a hunter's
-- Track Beasts...) aren't buffs here but switches on the minimap's tracking
-- menu, so they're read from there. Calls fn(name, icon) for each one that's on.
local trackingKnown = {} -- [name] = true for tracking abilities you have, on or off
local function ForEachTracking(fn)
	local M = C_Minimap
	if not (M and M.GetNumTrackingTypes and M.GetTrackingInfo) then return end
	wipe(trackingKnown)
	for i = 1, M.GetNumTrackingTypes() or 0 do
		local ok, info, texture, active, kind = pcall(M.GetTrackingInfo, i)
		if ok and type(info) == "string" then -- older form: separate values
			info = { name = info, texture = texture, active = active, type = kind }
		end
		if ok and type(info) == "table" and info.type == "spell" and type(info.name) == "string"
			and not API.IsSecret(info.name) and not API.IsSecret(info.active) then
			trackingKnown[info.name] = true
			if info.active then fn(info.name, info.texture) end
		end
	end
end

-- Temporary weapon enchants. Calls fn(inventory slot, enchant info) for each.
local WEAPON_INV_SLOT = { [0] = 16, [1] = 17, [2] = 18 } -- Enum.WeaponSlot -> main hand, off hand, ranged
local SLOT_LABEL = { [16] = "Main hand", [17] = "Off hand", [18] = "Ranged" }
local function ForEachEnchant(fn)
	if not (C_Item and C_Item.GetWeaponEnchantInfo and Enum and Enum.WeaponSlot) then return end
	for _, slot in pairs(Enum.WeaponSlot) do
		local inv = WEAPON_INV_SLOT[slot]
		local ok, enchants = pcall(C_Item.GetWeaponEnchantInfo, slot)
		if inv and ok and type(enchants) == "table" then
			for _, e in pairs(enchants) do
				if type(e) == "table" and not API.IsSecret(e.hasEnchant) and e.hasEnchant then fn(inv, e) end
			end
		end
	end
end

-- An enchant's name, from the weapon's tooltip: the green line like
-- "Firestone 1 (2 hrs)" -> "Firestone". Remembered by enchant ID; if the
-- tooltip can't be read, "Main hand enchant".
-- A weapon can carry several enchants (a green line each): the one meant is
-- the line whose time is nearest this enchant's time left (leftMs).
local UNIT_SECONDS = { sec = 1, min = 60, hr = 3600, hrs = 3600, hour = 3600, hours = 3600, day = 86400, days = 86400 }
local function EnchantName(inv, enchantID, leftMs)
	if API.IsSecret(enchantID) then enchantID = nil end
	if API.IsSecret(leftMs) or type(leftMs) ~= "number" then leftMs = nil end
	local names = ns.db.enchantNames
	if enchantID and names[enchantID] then return names[enchantID] end
	local T = C_TooltipInfo
	local ok, data = false, nil
	if T and T.GetInventoryItem then ok, data = pcall(T.GetInventoryItem, "player", inv) end
	local best, bestOff
	if ok and type(data) == "table" and type(data.lines) == "table" then
		for _, line in ipairs(data.lines) do
			local text, c = line.leftText, line.leftColor
			if type(text) == "string" and not API.IsSecret(text) and type(c) == "table" and type(c.r) == "number"
				and not API.IsSecret(c.r) and c.r < 0.2 and c.g > 0.8 and c.b < 0.2 then
				local name, inside = text:match("^(.-)%s*%((%d[^%)]*)%)$")
				if name and name ~= "" then
					name = name:gsub("%s+%d+$", "")
					local n, unit = inside:match("^(%d+)%s*(%a+)")
					local seconds = n and UNIT_SECONDS[unit:lower()] and tonumber(n) * UNIT_SECONDS[unit:lower()]
					local off = (seconds and leftMs) and math.abs(seconds - leftMs / 1000) or math.huge
					if not best or off < bestOff then best, bestOff = name, off end
				end
			end
		end
	end
	if best then
		if enchantID then names[enchantID] = best end
		return best
	end
	return (SLOT_LABEL[inv] or "Weapon") .. " enchant"
end

-- Seconds until a buff runs out, or nil when its timer can't be trusted.
local function TimeLeft(info)
	local e = info.expires or 0
	if e <= 0 then return nil end
	local left = e - GetTime()
	if left < -60 or left > 7200 then return nil end -- not on the same clock
	return left
end

local function Entry(name) return ns.db.selfBuffs[name] end

-- Whether to remind about a buff in a fight (inFight) or out of one - each
-- buff's two checkboxes on the Buffs page. Unset: both, except short buffs
-- kept up in fights (seals), which are in combat only. ("on = false" is how a
-- buff turned off before there were two checkboxes was saved: both off.)
local function Wants(name, inFight)
	local e = Entry(name)
	if not e or e.on == false or ns.db.remindBuffs == false then return false end
	if inFight then return e.inCombat ~= false end
	if e.outOfCombat ~= nil then return e.outOfCombat end
	return not e.combat
end

local function Enabled(name) return Wants(name, true) or Wants(name, false) end

-- For the Buffs page.
function SelfBuffs.Wants(name, inFight) return Wants(name, inFight) end
function SelfBuffs.SetWants(name, inFight, on)
	local e = Entry(name)
	if not e then return end
	if e.on == false then e.inCombat, e.outOfCombat, e.on = false, false, nil end
	if inFight then e.inCombat = on else e.outOfCombat = on end
end

-- Alternatives (the shaman shields...) share a group; either one counts.
local function GroupOf(name)
	local e = Entry(name)
	return e and e.group or name
end

local function Link(a, b)
	local ga, gb = GroupOf(a), GroupOf(b)
	if ga == gb then return end
	for name, e in pairs(ns.db.selfBuffs) do
		if GroupOf(name) == gb then e.group = ga end
	end
	Entry(a).group = ga
	ns.Trace(("%s and %s replace each other: either one counts"):format(a, b))
end

local function GroupPresent(group)
	for name in pairs(present) do
		if GroupOf(name) == group then return true end
	end
	return false
end

-- A short buff you keep up yourself (a seal): its spell has no cooldown. Only
-- decided right after you cast it out of combat, when the cooldown it started
-- can be read (in combat cooldowns are hidden); remembered once learned.
local maintained = {} -- [name] = true/false, decided this session
local function IsMaintained(name)
	local e = Entry(name)
	if e then return e.combat == true end
	if maintained[name] ~= nil then return maintained[name] end
	if API.AurasRestricted() or not Spells.WasRecentlyCast(name) then return false end
	local _, cooldown = API.SpellCooldown(Spells.active[name])
	maintained[name] = cooldown <= GCD
	return maintained[name]
end

-- A buff with no timer that you keep up yourself, like Aspect of the Hawk:
-- not a form or stance, mount, tracking, or a spell with a cooldown (those
-- are meant to end: Shadowmeld).
local function KeptUp(a)
	local id = Spells.active[a.name]
	if not id or (Spells.forms and Spells.forms[a.name]) or trackingKnown[a.name] then return false end
	local J = C_MountJournal
	if J and J.GetMountFromSpell then
		local ok, mount = pcall(J.GetMountFromSpell, id)
		if not ok or mount then return false end
	end
	if not GetSpellBaseCooldown then return false end
	local ok, ms = pcall(GetSpellBaseCooldown, id)
	return ok and type(ms) == "number" and not API.IsSecret(ms) and ms <= GCD * 1000
end

-- A buff worth reminding about: yours, from a spell in your spellbook, long -
-- or short and kept up by you (combat-only reminders).
-- Returns true plus "combat" for those, or false plus the reason (only with
-- explain: it's for debug output, and runs for every buff, often).
-- The name of the food/elixir buff entry with this spell, if there is one.
local function ItemEntryFor(spellId)
	if not spellId or API.IsSecret(spellId) then return nil end
	for name, o in pairs(ns.db.selfBuffs) do
		if o.item and o.spellId == spellId then return name end
	end
end

local function IsCandidate(a, explain)
	local inBook = Spells.active[a.name] ~= nil
	-- Your spell that the game says your pet applied, like Soul Link: it lasts
	-- until the pet dies or is dismissed (no timer), and is worth recasting.
	if a.source == "pet" and inBook then return true end
	-- Yours: cast by you (a buff from anyone outside your group has no caster
	-- either - the game's own flag tells those apart, where it gives one).
	local byMe = a.source == "player" or (a.source == nil and a.fromMe ~= false)
	-- A long buff one of your spells gives under another name (Demonic
	-- Sacrifice -> Touch of Shadow): learned when it appears, fresh (its full
	-- time left), right as you cast that spell - a spell that isn't an attack,
	-- with nothing else cast or used since (an elixir, someone's Battle Shout
	-- landing then); then known by name.
	-- Known as food or an elixir already (by its spell): never a spell's, even
	-- if it once landed right as you cast one (Well Fed as you summoned your
	-- Imp) - such a mistaken entry is merged into the food's.
	local itemKnown = not inBook and ItemEntryFor(a.spellId)
	if itemKnown and Entry(a.name) and Entry(a.name).from then a.notAlias = true end
	if not inBook and not itemKnown and byMe and (a.source == "player" or a.fromMe) and (a.duration or 0) >= MIN_DURATION then
		local e = Entry(a.name)
		local from = Spells.LastBookCast and Spells.LastBookCast(ALIAS_WINDOW)
		local left = (a.expires or 0) - GetTime()
		local fresh = a.expires and a.expires > 0 and a.duration - left < ALIAS_WINDOW
		-- Checked again whenever it appears: not right after that spell, it was
		-- never that spell's (Well Fed landing as you cast Create Spellstone).
		if e and e.from then
			if not fresh or from == e.from then return true end
			a.notAlias = true
		end
		if not a.notAlias and from and not API.IsHarmfulSpell(Spells.active[from]) and fresh then
			a.from = from
			return true
		end
	end
	if not byMe then
		return false, explain and ("not cast by you (from " .. tostring(a.source or "someone outside your group") .. ")")
	end
	-- From an item of yours (food, an elixir): listed, off until ticked.
	if not inBook and (a.source == "player" or a.fromMe) and (a.duration or 0) >= MIN_DURATION then
		return true, "item"
	end
	if not inBook then
		return false, explain and ("no spell named %q in your spellbook (%d spells read)"):format(a.name, Spells.count)
	end
	local duration = a.duration or 0
	if duration >= MIN_DURATION then return true end
	if duration == 0 and KeptUp(a) then return true end
	if duration > 0 and IsMaintained(a.name) then return true, "combat" end
	if duration > 0 and maintained[a.name] == false then
		return false, explain and ("lasts %ss and its spell has a cooldown, so it's meant to run out"):format(tostring(duration))
	end
	return false, explain and ("lasts %ss (under %ss; short buffs from spells without a cooldown, like seals, are watched "
		.. "in combat once you cast them out of combat)"):format(tostring(duration), MIN_DURATION)
end

-- A buff's effect in a few words: "Your Spell Damage is increased by 22." ->
-- "Spell Damage +22". Every line of its text is read; the first effect that
-- isn't about experience is used (on this server every Well Fed also gives
-- more experience, so that part doesn't tell them apart).
local EFFECT_MAX = 32
local function Short(s)
	s = strtrim((s:gsub("[Uu]p to ", "")))
	local n = "(%d+%%?)"
	local what, num = s:match("^[Yy]our (.-) is increased by " .. n)
	if not what then what, num = s:match("^[Ii]ncreases? (.-) by " .. n) end
	if not what then what, num = s:match("^(.-) increased by " .. n) end
	if what then return (what:gsub("^[Yy]our ", "")) .. " +" .. num, true end
	local amount, kind = s:match("^[Rr]estores (%d+) (%a+) [pe][ev][re]r?y? 5 sec")
	if amount then return kind .. " +" .. amount .. " per 5 sec", true end
	if #s > EFFECT_MAX then s = s:sub(1, EFFECT_MAX):gsub("%s+%S*$", "") .. "..." end
	return s, false
end

-- texts: lines of the buff's text. Returns the effect, or nil if there's none.
local function Effect(texts)
	local best, bestRank -- rank: 3 = a stat, 2 = other text, 1 = experience
	for _, text in ipairs(texts) do
		if type(text) == "string" and not API.IsSecret(text) then
			text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("%.%s+", "\n")
			for s in text:gmatch("[^\n]+") do
				s = strtrim((s:gsub("%.%s*$", "")))
				-- (not the "15 minutes remaining" line)
				if s ~= "" and not s:find("remaining$") then
					local short, parsed = Short(s)
					local rank = s:lower():find("experience") and 1 or parsed and 3 or 2
					if short ~= "" and (not best or rank > bestRank) then best, bestRank = short, rank end
				end
			end
		end
	end
	if not best then return nil end
	return best:sub(1, 1):upper() .. best:sub(2)
end

local NAME_TRIES = 3
local nameTries = {} -- [spell ID] = times its effect couldn't be read

-- An item buff's name with its effect: "Well Fed (Spell Damage +22)".
-- Read from the buff's tooltip and its spell's description, remembered by
-- spell ID so the name stays the same.
local function ItemBuffName(a)
	local id = not API.IsSecret(a.spellId) and a.spellId or nil
	local names = ns.db.buffNames
	if id and names[id] then return names[id] end
	local texts = {}
	local T = C_TooltipInfo
	if a.instance and T and T.GetUnitBuffByAuraInstanceID then
		local ok, data = pcall(T.GetUnitBuffByAuraInstanceID, "player", a.instance)
		if ok and type(data) == "table" and type(data.lines) == "table" then
			for i = 2, #data.lines do -- (line 1 is its name)
				local line = data.lines[i]
				if type(line) == "table" then texts[#texts + 1] = line.leftText end
			end
		end
	end
	texts[#texts + 1] = API.SpellDescription(id)
	local effect = Effect(texts)
	if not effect then
		-- Not loaded yet: look again shortly; after a few tries, just its name.
		local key = id or a.name
		nameTries[key] = (nameTries[key] or 0) + 1
		if nameTries[key] > NAME_TRIES then return a.name end
		if id and C_Spell and C_Spell.RequestLoadSpellData then pcall(C_Spell.RequestLoadSpellData, id) end
		C_Timer.After(1, function() ns.SafeCall(SelfBuffs.Update, "buff name loaded") end)
		return nil
	end
	local name = a.name .. " (" .. effect .. ")"
	if id then names[id] = name end
	return name
end

local function Learn(a, kind)
	local db = ns.db
	local e = db.selfBuffs[a.name]
	if kind == "item" and not e then
		-- Known under an older name: renamed, its checkboxes kept.
		for old, o in pairs(db.selfBuffs) do
			if o.item and o.spellId and o.spellId == a.spellId then
				db.selfBuffs[old], db.selfBuffs[a.name] = nil, o
				for group, name in pairs(missing) do
					if name == old then missing[group] = a.name end
				end
				return ns.Trace(old .. " is now called " .. a.name)
			end
		end
		db.selfBuffs[a.name] = { icon = a.icon, duration = a.duration, spellId = a.spellId, item = true,
			base = a.base, inCombat = false, outOfCombat = false }
		ns.Print(("|cffffd100%s|r can be reminded: turn it on in /fprocs buffs."):format(a.name))
		return
	end
	if e then
		e.from = a.from or e.from
		e.icon = a.icon or e.icon
		e.duration = a.duration or e.duration -- to time it when recast in combat
		e.spellId = a.spellId or e.spellId     -- to ask whether it's hidden in combat
		if kind == "tracking" then e.tracking = true end
		if kind == "enchant" then e.enchant = true end
		return
	end
	db.selfBuffs[a.name] = { icon = a.icon, on = true, duration = a.duration, spellId = a.spellId, from = a.from,
		combat = kind == "combat" or nil,
		tracking = kind == "tracking" or nil, enchant = kind == "enchant" or nil }
	-- Given by the same spell as one you know (Demonic Sacrifice): either counts.
	if a.from then
		for other, o in pairs(db.selfBuffs) do
			if other ~= a.name and o.from == a.from then Link(other, a.name) break end -- (keeps that group: what's missing is filed under it)
		end
	end
	if a.quiet then return end
	if kind == "tracking" then
		ns.Print(("I'll let you know when |cffffd100%s|r is turned off. Turn that off in /fprocs buffs."):format(a.name))
	elseif kind == "combat" then
		ns.Print(("I'll let you know if |cffffd100%s|r drops during a fight. Turn that off in /fprocs buffs."):format(a.name))
	else
		ns.Print(("I'll let you know when |cffffd100%s|r is gone. Turn that off in /fprocs buffs."):format(a.name))
	end
end

-- Icons for what's missing. With a time limit set, an icon goes once it's been
-- up that long (the buff still counts as missing, so it isn't announced again
-- until you've recast it and lost it again).
local function Show()
	local list = {}
	local limit = (ns.db.remindIconMinutes or 0) * 60
	local soonest -- seconds until the next icon's time is up
	local fight = UnitAffectingCombat("player")
	-- In-combat-only buffs: forgotten when the fight ends.
	if not fight then
		for group, name in pairs(missing) do
			if not Wants(name, false) then missing[group], missingSince[group] = nil, nil end
		end
	end
	if ns.db.remindIcon ~= false then
		for group, name in pairs(missing) do
			if dismissed[group] then
				-- right-clicked away: stays missing (no new reminder), just not shown
			elseif not Enabled(name) then
				missing[group] = nil
			elseif Wants(name, fight) then
				missingSince[group] = missingSince[group] or GetTime()
				local left = limit > 0 and (missingSince[group] + limit - GetTime()) or nil
				if not left or left > 0 then
					list[#list + 1] = { name = name, icon = Entry(name).icon }
					if left and (not soonest or left < soonest) then soonest = left end
				end
			end
			-- (otherwise: out of combat only, and in a fight - shown once it ends)
		end
	end
	if hideTimer then hideTimer:Cancel() hideTimer = nil end
	if soonest then
		hideTimer = C_Timer.NewTimer(soonest + 0.05, function()
			hideTimer = nil
			ns.SafeCall(Show)
		end)
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	shown = list
	ns.Display.SetMissing(list)
end

local afterFight = {} -- [group] = name: dropped in a fight, to announce once it ends (out of combat only)

local function Announce(name)
	local now = GetTime()
	if ns.db.remindAnnounce ~= false and now - (announcedAt[name] or -100) >= ANNOUNCE_THROTTLE then
		announcedAt[name] = now
		ns.Display.Alert(name .. " is gone", Entry(name).icon)
	end
end

-- name is gone and should be recast. announce: say so (not for what's
-- missing after logging in - that's just an icon).
local function Remind(name, announce)
	if not Enabled(name) then return ns.Trace(name .. " is gone, but its reminder is turned off") end
	local group = GroupOf(name)
	if GroupPresent(group) then return ns.Trace(name .. " is gone, but an alternative to it is up") end
	if Entry(name).combat and Spells.WasRecentlyCast(JUDGEMENT) then
		return ns.Trace(name .. " is gone: used up by Judgement, not reminding")
	end
	local fight = UnitAffectingCombat("player") and true or false
	if not Wants(name, fight) then
		if not fight then return ns.Trace(name .. " is gone, but it's only reminded in fights") end
		-- Out of combat only: noted now, announced once the fight ends.
		missing[group], missingSince[group] = name, GetTime()
		if announce then afterFight[group] = name end
		return ns.Trace(name .. " dropped during a fight: reminding once it ends")
	end
	missing[group], missingSince[group] = name, GetTime()
	if announce then Announce(name) end
	ns.Trace(("%s is gone: reminding (noticed by the %s)"):format(name, updateSource or "game"))
end

-- The fight is over: announce what dropped in it that's only reminded out of combat.
local function AnnounceAfterFight()
	for group, name in pairs(afterFight) do
		if missing[group] == name and not dismissed[group] and not GroupPresent(group) and Wants(name, false) then
			Announce(name)
			ns.Trace(name .. " dropped during the fight: reminding now")
		end
	end
	wipe(afterFight)
end

-- Called after present has been updated; old: the tracked buffs before.
local function Lost(name, info, old)
	if Spells.WasRecentlyCast(name) then
		return ns.Trace(name .. " went away as you recast it (refreshed)")
	end
	-- Replaced by another buff of yours that appeared at the same moment (or
	-- that the same spell gives: Touch of Shadow for Burning Wish).
	-- (Not item buffs: one is never another's alternative. Nor tracking: the
	-- tracking menu has checkboxes, several can be on at once.)
	local from = Entry(name) and Entry(name).from
	local single = Entry(name) and (Entry(name).item or Entry(name).tracking)
	for other in pairs(present) do
		local o = Entry(other)
		if other ~= name and not old[other] and not single and not (o and (o.item or o.tracking))
			and (Spells.WasRecentlyCast(other) or (from and o and o.from == from)) then
			Link(other, name)
			return
		end
	end
	-- One a spell gave under another name, gone as you cast a spell (summoning
	-- a demon ends Demonic Sacrifice's): you did that, so no alert - but the
	-- icon stays up until you have it again.
	if from and Spells.RecentBookCast and Spells.RecentBookCast() then
		ns.Trace(("%s went as you cast %s: icon only"):format(name, Spells.RecentBookCast()))
		return Remind(name, false)
	end
	if info.enchant then
		if GetInventoryItemID("player", info.enchant) ~= info.item then
			return ns.Trace(name .. " went with the weapon you swapped out: not reminding")
		end
		-- Another enchant on that weapon that just appeared: a different
		-- poison/stone (either one counts from now on) - or the same one, whose
		-- name couldn't be read the first time (then the stand-in name is
		-- dropped). One that was already there doesn't count: a weapon can carry
		-- several (Spellstone and Wizard Oil), each reminded on its own.
		for other, o in pairs(present) do
			if o.enchant == info.enchant and not old[other] then
				if name == (SLOT_LABEL[info.enchant] or "Weapon") .. " enchant" then
					ns.db.selfBuffs[name] = nil
					return ns.Trace(name .. " is " .. other)
				end
				Link(other, name)
				return
			end
		end
	end
	-- Replaced by another of the same name (other food's Well Fed): on purpose.
	local e = Entry(name)
	if e and e.item then
		for other in pairs(present) do
			local o = Entry(other)
			if other ~= name and not old[other] and o and o.base == e.base then
				return ns.Trace(name .. " was replaced by " .. other .. ": not reminding")
			end
		end
	end
	if UnitIsDeadOrGhost("player") then
		diedWith[name] = true
		return
	end
	-- (Tracking is only ever switched off from its menu, and a weapon enchant
	-- from its icon, so that's on purpose even mid-fight.)
	if GetTime() - cancelledAt < CANCEL_WINDOW and (info.tracking or info.enchant or not UnitAffectingCombat("player")) then
		if not SelfBuffs.remindCancelled then
			return ns.Trace(name .. (info.tracking and " was turned off by you"
				or info.enchant and " was cancelled by you" or " was cancelled by you out of combat") .. ": not reminding")
		end
		ns.Trace(name .. " was cancelled by you, but /fprocs testcancel is on: reminding anyway")
	end
	Remind(name, true)
end

-- In combat: is a hidden buff still up, going by its IDs? true, false, or nil
-- when the game won't say. ids: every buff ID on you now, or nil if unknown.
-- A buff recast mid-fight can have several possible IDs; ones that are gone
-- are dropped, and it's up while any is left.
local function StillUp(info, ids)
	local set = info.instances
	if not set then
		if not info.instance then return nil end
		set = { [info.instance] = true }
	end
	if not next(set) then return nil end
	local any = false
	for id in pairs(set) do
		local exists
		if ids then
			exists = ids[id] and true or false
		else
			exists = API.AuraInstanceExists("player", id)
		end
		if exists == nil then return nil end
		if exists then any = true else set[id] = nil end
	end
	return any
end

-- A buff wrongly taken for one a spell gives under another name: it's an item
-- buff, filed under its new name with the same checkboxes.
local function UnAlias(old, new)
	local db = ns.db
	local e = db.selfBuffs[old]
	if not e then return end
	local fights, outside = Wants(old, true), Wants(old, false)
	db.selfBuffs[old] = nil
	for _, o in pairs(db.selfBuffs) do
		if o.group == old then o.group = nil end
	end
	for group in pairs(missing) do
		if group == old then missing[group], missingSince[group] = nil, nil end
	end
	present[old] = nil -- (not "lost": it's still on you, under its new name)
	local n = db.selfBuffs[new]
	if not n then
		n = { icon = e.icon, duration = e.duration, spellId = e.spellId, item = true, base = old }
		db.selfBuffs[new] = n
		n.inCombat, n.outOfCombat = fights, outside
	end
	-- (Already listed as food: its own checkboxes are the ones you set.)
	ns.Trace(("%s isn't %s's: now %s"):format(old, e.from, new))
end

-- source: what triggered this look, for debug output.
function SelfBuffs.Update(source)
	if not ns.db then return end
	updateSource = source
	local restricted = API.AurasRestricted()
	local now = {}
	local read = {} -- [name] = true for buffs readable right now
	API.ForEachAura("player", "HELPFUL", function(a)
		local ok, kind = IsCandidate(a)
		if ok and kind == "item" then
			a.base = a.name
			a.name = ItemBuffName(a)
			ok = a.name ~= nil
			if ok and a.notAlias then UnAlias(a.base, a.name) end
		end
		if ok then
			Learn(a, kind)
			read[a.name] = true
			local info = { instance = a.instance, expires = a.expires, icon = a.icon, spellId = a.spellId }
			-- Still listed a moment after its end time: it's gone, the list is stale.
			local left = TimeLeft(info)
			if not (left and left < -1) then now[a.name] = info end
		end
	end)
	-- Tracking: readable in combat too, so always taken as it is.
	ForEachTracking(function(name, icon)
		Learn({ name = name, icon = icon }, "tracking")
		now[name] = { icon = icon, tracking = true }
	end)
	-- Weapon enchants: readable in combat too.
	ForEachEnchant(function(inv, e)
		local name = EnchantName(inv, e.enchantID, e.timeLeft)
		local icon = e.enchantIconID
		if API.IsSecret(icon) or not icon or icon == 0 then icon = GetInventoryItemTexture("player", inv) end
		-- (A stand-in name is learned quietly: it's normally renamed a moment later.)
		Learn({ name = name, icon = icon, quiet = name == (SLOT_LABEL[inv] or "Weapon") .. " enchant" }, "enchant")
		local left = not API.IsSecret(e.timeLeft) and tonumber(e.timeLeft) or 0
		now[name] = { icon = icon, enchant = inv, item = GetInventoryItemID("player", inv),
			expires = left > 0 and GetTime() + left / 1000 or 0 }
	end)

	local ids = API.AuraInstanceIDs("player", "HELPFUL")
	if restricted and ns.tracing and not traceIDs then
		traceIDs = true
		local n = 0
		for _ in pairs(ids or {}) do n = n + 1 end
		ns.Trace(ids and ("in combat: %d buff IDs readable"):format(n) or "in combat: buff IDs not readable")
	elseif not restricted then
		traceIDs = false
	end
	if restricted then
		-- Buffs not in the readable list: gone if the game shows that buff even
		-- in combat; otherwise hidden, so still there unless their IDs say
		-- otherwise - and not at their end time. The game's update for a buff
		-- running out can come a moment before the end time we have for it
		-- (especially one estimated from a cast), hence the margin.
		for name, info in pairs(present) do
			if not now[name] then
				local left = TimeLeft(info)
				local there = not (info.tracking or info.enchant) and not (left ~= nil and left <= END_MARGIN)
				if there and API.SpellAuraHidden(info.spellId) == false then
					there = false
				elseif there then
					local up = StillUp(info, ids)
					if up ~= nil then
						there = up
					elseif ns.tracing and not info.unsure then
						info.unsure = true
						ns.Trace(name .. ": can't tell in combat if it's still up, so it counts until it runs out")
					end
				end
				if there then now[name] = info end
			end
		end
		-- A hidden buff you just cast (or recast): it's up for its full duration.
		-- IDs that appear right after the cast are watched: it's up while any of
		-- them is (another buff can appear at the same moment, like Flurry).
		local new = {}
		if ids and lastIDs then
			for id in pairs(ids) do
				if not lastIDs[id] then new[#new + 1] = { id = id, name = API.AuraNameByInstance("player", id) } end
			end
		end
		for name, e in pairs(ns.db.selfBuffs) do
			if not (e.tracking or e.enchant or read[name]) and Spells.WasRecentlyCast(name) then
				local info, t = now[name], GetTime()
				if not (info and info.recastAt and t - info.recastAt < 3) then
					local old = info
					info = {
						instances = {}, spellId = e.spellId, icon = e.icon, recastAt = t,
						expires = (e.duration or 0) > 0 and t + e.duration or 0,
					}
					-- Refreshed: the buff may keep its ID.
					if old and ids then
						for id in pairs(old.instances or { [old.instance or false] = true }) do
							if ids[id] then info.instances[id] = true end
						end
					end
					now[name] = info
					ns.Trace(("%s cast in combat: counted as up for %ss"):format(name, tostring(e.duration)))
				end
				for _, n in ipairs(new) do
					if not n.name or n.name == name then info.instances[n.id] = true end
				end
			end
		end
	end
	lastIDs = ids

	-- Swap in the new list first: the reminder checks what's up *now*.
	local old = present
	present = now

	-- Two weapon enchants on you at once aren't alternatives to each other:
	-- if they were linked, split them (the one the group isn't named after
	-- leaves it).
	wipe(enchantGroups)
	for name, info in pairs(present) do
		if info.enchant and Entry(name) then
			local group = GroupOf(name)
			local first = enchantGroups[group]
			if first then
				local leaving = name == group and first or name
				Entry(leaving).group = nil
				ns.Trace(("%s and %s are both on you: not alternatives, reminded separately"):format(first, name))
			else
				enchantGroups[group] = name
			end
		end
	end
	for name, info in pairs(old) do
		if not now[name] then
			if live then
				Lost(name, info, old)
			else
				ns.Trace(name .. " not seen right after a loading screen: checking again shortly")
			end
		end
	end

	for group in pairs(missing) do
		if GroupPresent(group) then missing[group], missingSince[group] = nil, nil end
	end
	for group in pairs(dismissed) do
		if GroupPresent(group) then dismissed[group] = nil end
	end
	Show()
end

-- Right-clicking a reminder icon: hide it until the buff is back.
function SelfBuffs.Dismiss(name)
	local group = GroupOf(name)
	dismissed[group] = true
	ns.Trace(name .. " reminder dismissed until you recast it")
	Show()
end

-- /fprocs hide: dismiss every reminder icon showing now, as if each were
-- right-clicked. Buffs that run out later get their icon as usual.
-- Returns how many were hidden.
function SelfBuffs.HideAll()
	local n = #shown
	for _, m in ipairs(shown) do dismissed[GroupOf(m.name)] = true end
	Show()
	return n
end

-- /fprocs show: bring back every dismissed reminder still outstanding.
-- Returns how many came back.
function SelfBuffs.ShowAll()
	local before = #shown
	wipe(dismissed)
	Show()
	return #shown - before
end

-- Whether any reminder icon is showing right now (for /fprocs toggle).
function SelfBuffs.AnyShown() return #shown > 0 end

-- After logging in: anything you usually have up that isn't.
local function CheckAtLogin()
	if UnitIsDeadOrGhost("player") then return end
	SelfBuffs.Update() -- the spellbook may not have been ready at the first look
	local groups = {}
	for name in pairs(ns.db.selfBuffs) do
		local g = GroupOf(name)
		-- Only your own spells: settings copied from another character can list theirs.
		-- (A buff a spell gives under another name: yours if that spell is.)
		local e = Entry(name)
		local yours = Spells.active[name] or (e.from and Spells.active[e.from])
			or (e.tracking and trackingKnown[name]) or e.enchant or e.item
		if Wants(name, false) and yours and not GroupPresent(g) and not groups[g] then
			groups[g] = true
			Remind(name, false)
		end
	end
	Show()
end

-- For the options page.
function SelfBuffs.Refresh()
	for group, name in pairs(missing) do
		if not Enabled(name) then missing[group] = nil end
	end
	SelfBuffs.Update()
end

function SelfBuffs.GroupOf(name) return GroupOf(name) end

-- For /fprocs status: what's up, what's missing, and whether IDs can be read.
function SelfBuffs.Describe()
	local up, gone = {}, {}
	for name, info in pairs(present) do
		local left = TimeLeft(info)
		local idCount = 0
		for _ in pairs(info.instances or {}) do idCount = idCount + 1 end
		up[#up + 1] = name .. ((info.instance or idCount == 1) and ""
				or idCount > 1 and (" (%d possible IDs)"):format(idCount) or " (no ID)")
			.. (left and (" %dm%02ds left"):format(math.floor(left / 60), math.floor(left % 60))
				or ((info.expires or 0) == 0 and " (no timer)")
				or (" (timer unreadable: ends %s, now %.0f)"):format(tostring(info.expires), GetTime()))
	end
	for _, name in pairs(missing) do gone[#gone + 1] = name end
	table.sort(up)
	table.sort(gone)
	local known = {}
	for name, e in pairs(ns.db.selfBuffs) do
		local fights, outside = Wants(name, true), Wants(name, false)
		known[#known + 1] = name .. (fights and outside and "" or fights and " (in combat)"
			or outside and " (out of combat)" or " (off)")
	end
	table.sort(known)
	return ("watching: %s; up: %s; missing: %s; buff IDs readable: %s"):format(
		#known > 0 and table.concat(known, ", ") or "none",
		#up > 0 and table.concat(up, ", ") or "none", #gone > 0 and table.concat(gone, ", ") or "none",
		API.AuraInstanceIDs("player", "HELPFUL") and "yes" or "no")
end

-- For /fprocs status: why each buff you have is or isn't watched.
function SelfBuffs.DescribeCurrent()
	local any = false
	local hidden = API.ForEachAura("player", "HELPFUL", function(a)
		any = true
		local ok, why = IsCandidate(a, true)
		print(("    %s (%ss, from %s): %s"):format(a.name, tostring(a.duration), tostring(a.source),
			ok and "|cff40ff40watched|r" or ("not watched - " .. why)))
	end)
	if not any then print("    (no readable buffs)") end
	if (hidden or 0) > 0 then print(("    + %d buff(s) hidden from addons right now"):format(hidden)) end
end

ns.OnUnit("UNIT_AURA", "player", function() SelfBuffs.Update("game's buff update") end)
ns.On("MINIMAP_UPDATE_TRACKING", function() SelfBuffs.Update("tracking change") end)
ns.On("WEAPON_ENCHANT_CHANGED", function() SelfBuffs.Update("weapon enchant change") end)
ns.On("WEAPON_SLOT_CHANGED", function() SelfBuffs.Update("weapon change") end)
ns.OnUnit("UNIT_INVENTORY_CHANGED", "player", function() SelfBuffs.Update("equipment change") end)

-- Buffs can stay hidden for a moment after combat ends; look again shortly
-- after, so anything lost in the fight is caught even if no buff changes.
ns.On("PLAYER_REGEN_ENABLED", function()
	SelfBuffs.Update("end of combat")
	C_Timer.After(1, function()
		ns.SafeCall(SelfBuffs.Update, "end of combat")
		ns.SafeCall(AnnounceAfterFight)
	end)
	C_Timer.After(3, function() ns.SafeCall(SelfBuffs.Update, "end of combat") end)
end)

-- After a loading screen your buffs can take a moment to come back, so look
-- silently first - then remind about anything from before it that didn't.
ns.On("PLAYER_ENTERING_WORLD", function(isLogin, isReload)
	local before = {}
	for name in pairs(present) do before[name] = true end
	live = false
	SelfBuffs.Update()
	live = true
	if isLogin or isReload then
		C_Timer.After(LOGIN_CHECK, function() ns.SafeCall(CheckAtLogin) end)
	else
		C_Timer.After(LOGIN_CHECK, function()
			ns.SafeCall(function()
				SelfBuffs.Update()
				for name in pairs(before) do
					if not present[name] then
						if UnitIsDeadOrGhost("player") then
							diedWith[name] = true
						else
							Remind(name, true)
						end
					end
				end
				Show()
			end)
		end)
	end
end)

local function Revived()
	if UnitIsDeadOrGhost("player") then return end
	C_Timer.After(1, function()
		ns.SafeCall(function()
			for name in pairs(diedWith) do Remind(name, true) end
			wipe(diedWith)
			Show()
		end)
	end)
end
ns.On("PLAYER_ALIVE", Revived)
ns.On("PLAYER_UNGHOST", Revived)
