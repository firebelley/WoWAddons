-- Scrolling Combat Text for Self, moved like your damage numbers.
--
-- The game draws these itself (Blizzard_CombatText), and its timing lives in
-- tables that can't be changed without tainting the code that shows the
-- secret amounts. But a line's text and colour can be copied as they are,
-- secret or not, into a font string of FireNumbers' own. So the game's lines
-- still run, unseen (its frame at alpha 0), and FireNumbers draws a copy of
-- each one, thrown like your damage numbers: up and out to one side (sides
-- alternate), then falling back - by your size, rise, fall, spread, ease and
-- duration. Like damage numbers, a line keeps one size; crits are just bigger.
local _, ns = ...
local SelfText = {}
ns.SelfText = SelfText

-- The game throws damage numbers in the world: up at a random Rise between
-- its min and max, pulled down by Fall, both in yards and the game's own
-- time. Self numbers fly the same throw, by the same settings. Two things the
-- game doesn't reveal are matched by eye, side by side with damage numbers
-- (at Rise 3.85-7, Fall 4, Spread 2, Ease 0.2, Duration 0.7):
local YARD = 42 -- UI pixels per yard
-- How fast the game plays a throw: at those settings its numbers peak and
-- fall within 0.7 seconds, which in yards and seconds would take 1-3.5.
local SPEED = 2.8
local SIDEWAYS = 0.3 -- sideways speed, as a share of the rise speed
local SPREAD = 5 -- UI pixels left or right of the start point per unit of Spread
local OFFSET_Y = 120 -- the start point, raised from the game's, in UI pixels
-- Ease bends time (below 1: a number shoots off, then slows). The game's Ease
-- curves its numbers harder than the same power would here: 0.2 there looks
-- like 0.9 here. Both are straight-line at 1.
local EASE_POW = math.log(0.9) / math.log(0.2)
-- The game's line heights: hits, and crits once they've settled.
local HEIGHT, CRIT_HEIGHT = 25, 30
local FADE = 0.3 -- the last share of a line's life, fading out
local MAX_LINES = 30

local function Num(cvar, default)
	local ok, v = pcall(GetCVar, cvar)
	return ok and tonumber(v) or default
end

local on = false -- ours draw (FireNumbers style); off: the game's own show
local scale, riseMin, riseMax, fall, spread, ease, life = 1, 1, 1, 0, 0, 1, 1.9
local side = 1 -- the side the next line is thrown to
local font
-- Drawn at the line's real size, outlined like damage numbers. (The game's
-- own font for these is a fixed-size one, shrunk per line; set up from an
-- addon, that spaces the letters out.)
local FLAGS = "OUTLINE"

local frame = CreateFrame("Frame", nil, UIParent)
frame:SetAllPoints()
frame:Hide()
local lines, free = {}, {}
local mirrored = setmetatable({}, { __mode = "k" }) -- the game's lines already copied

function SelfText.Refresh()
	local db = ns.DB
	on = db and not db.gameStyle and true or false
	scale = Num("WorldTextScale_v2", 1)
	riseMax = Num("WorldTextRandomZMax_v2", 1)
	riseMin = math.min(Num("WorldTextRandomZMin_v2", riseMax), riseMax)
	fall = Num("WorldTextGravity_v2", 0)
	spread = math.max(0, Num("WorldTextRandomXY_v2", 0))
	ease = math.max(0.01, Num("WorldTextRampPow_v2", 1)) ^ EASE_POW
	life = math.max(0.1, Num("WorldTextRampDuration_v2", 1.9))
	if db then db.selfTune = nil end -- from the tuning commands, now gone
	local gameFont = CombatTextFont and CombatTextFont:GetFont()
	font = db and db.font or gameFont or "Fonts\\FRIZQT__.TTF"
	if CombatText then CombatText:SetAlpha(on and 0 or 1) end
	if not on then
		for i = #lines, 1, -1 do
			lines[i]:Hide()
			free[#free + 1] = table.remove(lines, i)
		end
	end
end

-- Where a line starts: the game's own start point. It anchors lines to the
-- bottom of the 3D view (WorldFrame), offset by half the view's height in the
-- view's units - read in the UI's units, which puts it below mid-screen,
-- near your character.
local function Origin()
	local at = CombatText and CombatText.textLocations
	local x, y = at and at.startX, at and at.startY
	if type(x) ~= "number" or type(y) ~= "number" then
		x, y = 0, WorldFrame:GetHeight() / 2
	end
	-- Same point, measured from UIParent: anything anchored to WorldFrame is
	-- protected, and can't be moved by an addon in combat.
	local k = WorldFrame:GetEffectiveScale() / UIParent:GetEffectiveScale()
	local left, right, bottom = WorldFrame:GetLeft(), WorldFrame:GetRight(), WorldFrame:GetBottom()
	if left and right and bottom then
		x = x + (left + right) / 2 * k
		y = y + bottom * k
	else
		x = x + UIParent:GetWidth() / 2
	end
	return x, y
end

-- The game hides Lua errors by default: keep the first of each kind for /fnum self.
local errors, copied = {}, 0
local function Try(what, fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok and not errors[what] then errors[what] = tostring(err) end
	return ok
end

-- A copy of one of the game's lines.
local function Add(source)
	local fs
	if #lines >= MAX_LINES then
		fs = table.remove(lines, 1)
	else
		fs = table.remove(free) or frame:CreateFontString(nil, "OVERLAY")
	end
	lines[#lines + 1] = fs
	frame:Show()
	fs.age = 0
	local rise = riseMin + math.random() * (riseMax - riseMin)
	fs.vy = rise
	side = -side
	fs.vx = side * SIDEWAYS * fs.vy
	fs.ox, fs.oy = Origin()
	fs.oy = fs.oy + OFFSET_Y
	fs.x = fs.ox + (math.random() * 2 - 1) * spread * SPREAD
	local height = (source.isCrit and CRIT_HEIGHT or HEIGHT) * scale
	fs:SetFont(font, math.floor(height + 0.5), FLAGS)
	fs:SetText(source:GetText())
	fs:SetTextColor(source:GetTextColor())
	fs:SetAlpha(1)
	fs:ClearAllPoints()
	fs:SetPoint("TOP", UIParent, "BOTTOMLEFT", fs.x, fs.oy)
	fs:Show()
	copied = copied + 1
end

local function Move(self, elapsed)
	for i = #lines, 1, -1 do
		local fs = lines[i]
		fs.age = (fs.age or life) + elapsed
		if fs.age >= life then
			fs:Hide()
			free[#free + 1] = table.remove(lines, i)
		else
			-- Thrown: steady sideways, up against gravity, in yards and the
			-- game's time.
			local t = SPEED * life * (fs.age / life) ^ ease
			local x = YARD * fs.vx * t
			local y = YARD * (fs.vy * t - 0.5 * fall * t * t)
			fs:SetPoint("TOP", UIParent, "BOTTOMLEFT", fs.x + x, fs.oy + y)
			local share = fs.age / life
			fs:SetAlpha(share > 1 - FADE and (1 - share) / FADE or 1)
		end
	end
	if #lines == 0 then self:Hide() end
end

frame:SetScript("OnUpdate", function(self, elapsed)
	if not Try("Move", Move, self, elapsed) then
		-- Don't fail every frame: drop what's showing.
		for i = #lines, 1, -1 do
			lines[i]:Hide()
			free[#free + 1] = table.remove(lines, i)
		end
		self:Hide()
	end
end)

local hooked = false
function SelfText.Hook()
	if hooked or not (CombatText and CombatText.AddMessage) then return end
	hooked = true
	SelfText.Refresh()
	-- The game's newest line: copy it once (its strings are pooled and reused).
	hooksecurefunc(CombatText, "AddMessage", function(game)
		if not on then return end
		local list = game.activeFontStrings
		local source = list and list[#list]
		if source and not mirrored[source] then
			mirrored[source] = true
			Try("Add", Add, source)
		end
	end)
	if CombatText.ReleaseFontString then
		hooksecurefunc(CombatText, "ReleaseFontString", function(_, source) mirrored[source] = nil end)
	end
end

---------------------------------------------------------------------------
-- /fnum self: why self numbers might not show. /fnum self test: a fake one.
---------------------------------------------------------------------------
local TEST_SOURCE = {
	GetText = function() return "+123" end,
	GetTextColor = function() return 0.1, 1, 0.1 end,
}

function SelfText.Report(Print, test)
	if test then
		Try("Add", Add, TEST_SOURCE)
		local fs = lines[#lines]
		local function Describe(when)
			if not fs then
				print("  " .. when .. ": no line")
				return
			end
			local ok, msg = pcall(function()
				local path, size, flags = fs:GetFont()
				return ("  %s: text %s, visible %s, alpha %s (frame %s, shown %s), font %s %s %s, at %s,%s size %sx%s, age %s"):format(
					when, tostring(fs:GetText()), tostring(fs:IsVisible()), tostring(fs:GetAlpha()),
					tostring(frame:GetEffectiveAlpha()), tostring(frame:IsShown()), tostring(path), tostring(size),
					tostring(flags), tostring(fs:GetLeft()), tostring(fs:GetBottom()), tostring(fs:GetStringWidth()),
					tostring(fs:GetStringHeight()), tostring(fs.age))
			end)
			print(ok and msg or ("  " .. when .. ": " .. tostring(msg)))
		end
		Print(("test number added. life %s, rise %s-%s, fall %s, size %s"):format(life, riseMin, riseMax,
			fall, scale))
		Describe("now")
		C_Timer.After(0.3, function() Describe("0.3s later") end)
		for what, err in pairs(errors) do print(("  error in %s: %s"):format(what, err)) end
		return
	end
	local loaded = C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("Blizzard_CombatText")
	local okSetting, setting = pcall(GetCVar, "enableFloatingCombatText")
	Print(("self numbers: %s, game's setting %s, game's code %s, hooked %s"):format(on and "FireNumbers'" or "the game's",
		okSetting and tostring(setting) or "?", loaded and "loaded" or "not loaded", tostring(hooked)))
	print(("  copied %d, showing %d, game's text alpha %s, font %s"):format(copied, #lines,
		CombatText and tostring(CombatText:GetAlpha()) or "-", tostring(font)))
	local okOrigin, x, y = pcall(Origin)
	print(("  start point %s, screen %dx%d"):format(okOrigin and ("%d, %d"):format(x, y) or tostring(x),
		UIParent:GetWidth(), UIParent:GetHeight()))
	for what, err in pairs(errors) do print(("  error in %s: %s"):format(what, err)) end
end
