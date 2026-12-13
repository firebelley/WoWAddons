-- FirePetXP: your hunter pet's experience as a bar, part of the pet's frame
-- until you move it: under its focus bar and as wide, dropping below the
-- debuff icons the game puts there while the pet has any. Shown while you
-- have a pet that can still level (a warlock's demons have no experience, a
-- pet at 60 has none left to gain); always shown in Edit Mode, where it's
-- moved, sized and turned off (FireEditMode.lua).
local ADDON = ...

local DEFAULTS = {
	shown = true,
	width = 120,  -- once moved; attached, it's as wide as the focus bar
	height = 11,
	-- textSize: nil = the pet frame's own bar text size
	-- point: { point, relativePoint, x, y } on UIParent once moved; nil = attached to the pet frame
}
local VERSION = 4 -- 1 sat loose under the portrait; 2 was 9 tall, 3 was 13: their sizes go to the new defaults

local MIN_W, MIN_H, MAX_W, MAX_H = 60, 6, 600, 40
local MIN_TEXT, MAX_TEXT = 6, 20
local GAP = 3                       -- below the focus bar, clear of the frame's border
-- In from each end of the focus bar, whose frame is wider than the bronze box
-- drawn around it: our border then lines up with that box's sides. INSET in
-- UI units, plus INSET_PX in screen pixels for the last fine step.
local INSET, INSET_PX = 4, 2
local FILL = { 160 / 255, 64 / 255, 224 / 255 } -- experience purple, flat
local BRONZE = { 0.55, 0.43, 0.24 } -- the frame's border
local TEXTURE = "Interface\\Buttons\\WHITE8X8"

local db, frame, bar, left, right
local editing = false
local last -- { cur, max }: the last readable experience (it may be hidden from addons in combat)

local function Secret(v)
	return issecretvalue and issecretvalue(v)
end

-- Short: 850, 4.3K, 12K. The amount so far rounds down (the bar never reads
-- full before it is), the amount needed to the nearest.
local function Number(n, nearest)
	local round = nearest and function(v) return math.floor(v + 0.5) end or math.floor
	if n < 1000 then return tostring(round(n)) end
	if n < (nearest and 9950 or 10000) then -- else it would round to "10.0K"
		return (string.format("%.1f", round(n / 100) / 10):gsub("%.0$", "")) .. "K"
	end
	return round(n / 1000) .. "K"
end

local function Copy(t)
	if type(t) ~= "table" then return t end
	local out = {}
	for k, v in pairs(t) do out[k] = Copy(v) end
	return out
end

-- The pet's experience, or nil when there's no pet that levels.
local function Read()
	if not (GetPetExperience and HasPetUI and HasPetUI()) then return nil end
	local ok, cur, max = pcall(GetPetExperience)
	if not ok or Secret(cur) or Secret(max) then return last end
	if not (cur and max and max > 0) then return nil end
	return { cur, max }
end

---------------------------------------------------------------------------
-- Where it goes
---------------------------------------------------------------------------
local function FocusBar() return PetFrameManaBar end

-- How far below the focus bar the pet's debuff icons reach, in our units; 0 without any.
local function AuraDrop(focus)
	local box = PetFrame and PetFrame.AuraFrameContainer
	if not (box and box:IsVisible()) then return 0 end
	local any = false
	for _, icon in ipairs({ box:GetChildren() }) do
		if icon:IsShown() then any = true break end
	end
	local fb, bb = focus:GetBottom(), box:GetBottom()
	if not (any and fb and bb) then return 0 end
	local drop = (fb * focus:GetEffectiveScale() - bb * box:GetEffectiveScale()) / frame:GetEffectiveScale()
	return math.max(0, drop)
end

-- One screen pixel, in our units.
local function Pixel()
	local factor = PixelUtil and PixelUtil.GetPixelToUIUnitFactor and PixelUtil.GetPixelToUIUnitFactor()
	if not factor then
		local _, h = GetPhysicalScreenSize()
		factor = 768 / h
	end
	return factor / frame:GetEffectiveScale()
end

local function Place()
	frame:ClearAllPoints()
	local p, focus = db.point, FocusBar()
	if p then
		frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
		frame:SetSize(db.width, db.height)
	elseif focus then
		local width = (focus:GetWidth() or 0) * focus:GetEffectiveScale() / frame:GetEffectiveScale()
		local inset = INSET + INSET_PX * Pixel()
		frame:SetPoint("TOPLEFT", focus, "BOTTOMLEFT", inset, -(GAP + AuraDrop(focus)))
		frame:SetSize(width > 2 * inset and width - 2 * inset or db.width, db.height)
	else
		frame:SetPoint("CENTER", UIParent, "CENTER", 0, -200)
		frame:SetSize(db.width, db.height)
	end
end

-- Kept from its top left, as it's sized from its bottom right.
local function Pin()
	local x, y = frame:GetLeft(), frame:GetTop()
	if not (x and y) then return end
	db.width = math.floor(frame:GetWidth() + 0.5) -- leaving the focus bar: keeps its width
	db.point = { "TOPLEFT", "BOTTOMLEFT", math.floor(x + 0.5), math.floor(y + 0.5) }
	Place()
end

---------------------------------------------------------------------------
-- The bar
---------------------------------------------------------------------------
-- The frame's own bar text.
local function BaseFont()
	local source = PetFrameManaBarText or TextStatusBarText or GameFontHighlightSmall
	return source:GetFont()
end

local function TextSize()
	if db.textSize then return db.textSize end
	local _, size = BaseFont()
	return math.floor((size or 10) + 0.5)
end

-- A flat fill. (Not the focus bar's own art: its left end is dark,
-- meant to sit under the portrait, so a low bar barely showed.)
local function Texture()
	bar:SetStatusBarTexture(TEXTURE)
	bar:SetStatusBarColor(FILL[1], FILL[2], FILL[3])
end

local function Refresh()
	local file, _, flags = BaseFont()
	for _, fs in ipairs({ left, right }) do
		fs:SetFont(file or STANDARD_TEXT_FONT, TextSize(), flags or "OUTLINE")
	end

	local xp = Read()
	last = xp
	if xp then
		bar:SetMinMaxValues(0, xp[2])
		bar:SetValue(xp[1])
		left:SetFormattedText("%d%%", math.floor(xp[1] / xp[2] * 100))
		right:SetFormattedText("%s / %s", Number(xp[1]), Number(xp[2], true))
	elseif editing then
		bar:SetMinMaxValues(0, 1)
		bar:SetValue(0.6)
		left:SetText("60%")
		right:SetText("XP")
	end
	frame:SetShown(editing or (db.shown and xp ~= nil))
end

local function Build()
	frame = CreateFrame("Frame", "FirePetXPFrame", UIParent)
	frame:SetFrameStrata("LOW")
	frame:SetFrameLevel(10)
	frame:SetClampedToScreen(true)
	if frame.SetDontSavePosition then frame:SetDontSavePosition(true) end

	-- Its border sits outside it, like the frame's around its bars: a dark line, then bronze.
	local border = CreateFrame("Frame", nil, frame, "BackdropTemplate")
	border:SetPoint("TOPLEFT", -2, 2)
	border:SetPoint("BOTTOMRIGHT", 2, -2)
	border:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
	border:SetBackdropColor(0, 0, 0, 0.75)
	border:SetBackdropBorderColor(BRONZE[1], BRONZE[2], BRONZE[3], 1)
	local inner = border:CreateTexture(nil, "BORDER")
	inner:SetPoint("TOPLEFT", 1, -1)
	inner:SetPoint("BOTTOMRIGHT", -1, 1)
	inner:SetColorTexture(0, 0, 0, 1)

	bar = CreateFrame("StatusBar", nil, frame)
	bar:SetAllPoints()
	bar:SetFrameLevel(border:GetFrameLevel() + 1)
	Texture()

	left = bar:CreateFontString(nil, "OVERLAY")
	left:SetPoint("LEFT", 2, 0)
	right = bar:CreateFontString(nil, "OVERLAY")
	right:SetPoint("RIGHT", -2, 0)
	for _, fs in ipairs({ left, right }) do
		fs:SetShadowOffset(1, -1)
	end
	left:SetTextColor(1, 1, 1)          -- the percent: what matters
	right:SetTextColor(0.8, 0.8, 0.8)   -- the amounts: a step back

	-- Follow the pet frame: its debuff icons coming and going, its bars resized.
	if PetFrame and PetFrame.UpdateAuras then
		hooksecurefunc(PetFrame, "UpdateAuras", function()
			if not db.point then Place() end
		end)
	end
	local focus = FocusBar()
	if focus then
		focus:HookScript("OnSizeChanged", function()
			if not db.point then Place() end
		end)
	end

	Place()
	Refresh()
end

---------------------------------------------------------------------------
-- Edit Mode
---------------------------------------------------------------------------
local function RegisterEditMode()
	FireEditMode.Register({
		name = "FirePetXP",
		label = "Pet XP",
		frame = frame,
		GetState = function()
			return { point = Copy(db.point), width = db.width, height = db.height, textSize = db.textSize }
		end,
		SetState = function(s)
			db.point, db.width, db.height, db.textSize = s.point, s.width, s.height, s.textSize
			Place()
			Refresh()
		end,
		Moved = Pin,
		Toggle = {
			get = function() return db.shown end,
			set = function(on)
				db.shown = on
				Refresh()
			end,
		},
		resize = { MIN_W, MIN_H, MAX_W, MAX_H },
		Sizing = function(w, h)
			db.width, db.height = w, h
			Refresh()
		end,
		settings = {
			{
				label = "Text Size", min = MIN_TEXT, max = MAX_TEXT, step = 1,
				get = TextSize,
				set = function(v)
					db.textSize = v
					Refresh()
				end,
			},
		},
		Default = function()
			db.point = nil
			Place()
		end,
		IsDefault = function() return db.point == nil end,
		Editing = function(on)
			editing = on
			Place() -- the pet frame may have been moved or sized
			Refresh()
		end,
	})
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(self, event, arg)
	if event == "ADDON_LOADED" then
		if arg ~= ADDON then return end
		self:UnregisterEvent("ADDON_LOADED")
		FirePetXPDB = FirePetXPDB or {}
		db = FirePetXPDB
		local version = db.version or 1
		if version < 2 and not db.point then db.width, db.height, db.textSize = nil, nil, nil end
		if version < 3 and db.height == 9 then db.height = nil end
		if version < 4 and db.height == 13 then db.height = nil end -- old defaults: the new one
		db.version = VERSION
		for k, v in pairs(DEFAULTS) do
			if db[k] == nil then db[k] = v end
		end
		Build()
		RegisterEditMode()
		self:RegisterEvent("PLAYER_ENTERING_WORLD")
		self:RegisterEvent("UNIT_PET_EXPERIENCE")
		self:RegisterEvent("UNIT_PET")
		self:RegisterEvent("UNIT_LEVEL")
		self:RegisterEvent("PET_UI_UPDATE")
		self:RegisterEvent("PLAYER_REGEN_ENABLED") -- catch up on anything hidden in combat
		return
	end
	if event == "UNIT_PET" and arg ~= "player" then return end
	if event == "UNIT_PET_EXPERIENCE" and arg ~= "player" and arg ~= "pet" then return end
	if event == "UNIT_LEVEL" and arg ~= "pet" then return end
	if event == "UNIT_PET" then last = nil end -- a different pet, or none
	if (event == "UNIT_PET" or event == "PLAYER_ENTERING_WORLD") and not db.point then Place() end
	Refresh()
end)
