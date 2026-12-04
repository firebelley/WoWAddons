-- Health bars that slide to a new value instead of jumping.
--
-- Health is secret in combat, so an addon can't do the math to animate it.
-- But a status bar can ease toward a value by itself (SetValue's interpolation
-- argument), secrets included. The game's own bars don't use it, and changing
-- their code would taint it. So FireNumbers lays its own bar over each health
-- bar, copies its texture, masks and colour, hides the game's fill, and passes
-- along every value the game sets. Heal and absorb overlays stay the game's.
local _, ns = ...
local Bars = {}
ns.Bars = Bars

local EASE = Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.ExponentialEaseOut
local SNAP = Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.Immediate

local FRAMES = { "PlayerFrame", "TargetFrame", "FocusFrame", "PetFrame", "TargetFrameToT", "FocusFrameToT" }

local smooth = {} -- game health bar -> { game, bar, tex, ... }
local enabled = false
local snapping = false -- a frame just changed unit: jump, don't slide from the last one

-- The game hides Lua errors by default: keep the first of each kind for /fnum bars.
local errors = {}
local function Try(what, fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok and not errors[what] then errors[what] = tostring(err) end
end

-- Make ours look like the game's fill; hide the game's once ours can show.
local function Copy(s)
	local fill = s.game:GetStatusBarTexture()
	if not fill then return end
	local asset = fill:GetAtlas() or fill:GetTexture()
	if asset and asset ~= s.asset then
		s.asset = asset
		s.bar:SetStatusBarTexture(asset)
		s.tex = s.bar:GetStatusBarTexture()
		s.masked = nil
	end
	local tex = s.tex
	if not tex then return end
	if s.masked ~= fill then
		s.masked = fill
		-- Above the bar's backdrop, below the game's glows and text.
		tex:SetDrawLayer("ARTWORK", -8)
		for i = 1, (fill.GetNumMaskTextures and fill:GetNumMaskTextures() or 0) do
			local mask = fill:GetMaskTexture(i)
			if mask then tex:AddMaskTexture(mask) end
		end
		if tex.SetTexelSnappingBias then tex:SetTexelSnappingBias(0) end
		if tex.SetSnapToPixelGrid then tex:SetSnapToPixelGrid(false) end
	end
	-- Colour only: a texture's alpha is its colour's alpha, and the game's fill
	-- is hidden by setting that to 0.
	local r, g, b = fill:GetVertexColor()
	tex:SetVertexColor(r, g, b, 1)
	if enabled and fill:GetAlpha() ~= 0 then fill:SetAlpha(0) end
end

local function Mode() return snapping and SNAP or EASE end

-- Ours jumps to whatever the game's bar shows now.
local function Sync(s)
	Try("Copy", Copy, s)
	Try("SetMinMaxValues", function() s.bar:SetMinMaxValues(s.game:GetMinMaxValues()) end)
	Try("SetValue", function() s.bar:SetValue(s.game:GetValue()) end)
end

local function Attach(game, isPlate)
	if not game or not game.SetValue then return end
	if smooth[game] then return smooth[game] end
	local bar = CreateFrame("StatusBar", nil, game)
	bar:SetAllPoints(game)
	if bar.SetUsingParentLevel then bar:SetUsingParentLevel(true) else bar:SetFrameLevel(game:GetFrameLevel()) end
	bar:EnableMouse(false)
	local s = { game = game, bar = bar, plate = isPlate }
	smooth[game] = s

	-- Every value the game sets, ours follows.
	hooksecurefunc(game, "SetMinMaxValues", function(_, lo, hi)
		if enabled then Try("SetMinMaxValues", bar.SetMinMaxValues, bar, lo, hi, Mode()) end
	end)
	hooksecurefunc(game, "SetValue", function(_, value)
		if not enabled then return end
		Try("Copy", Copy, s)
		Try("SetValue", bar.SetValue, bar, value, Mode())
	end)
	hooksecurefunc(game, "SetStatusBarColor", function() if enabled then Try("Copy", Copy, s) end end)
	hooksecurefunc(game, "SetStatusBarTexture", function() if enabled then Try("Copy", Copy, s) end end)
	return s
end

-- Nameplates: the game reuses each plate's frame for unit after unit. Not
-- protected, so they're hooked whenever one shows, in combat too (forbidden
-- plates, which addons can't touch, are skipped by GetNamePlateForUnit).
local function PlateBar(plate)
	local frame = plate and plate.UnitFrame
	return frame and (frame.healthBar or (frame.HealthBarsContainer and frame.HealthBarsContainer.healthBar))
end

local function AttachPlate(plate)
	local s = Attach(PlateBar(plate), true)
	if not s then return end
	s.bar:Show()
	Sync(s) -- a new unit on this plate: start from its health, not the last one's
	s.bar:SetToTargetValue()
end

local function PlateAdded(unit)
	-- After the game has given the plate its frame and unit.
	C_Timer.After(0, function()
		if enabled then Try("Nameplate", function() AttachPlate(C_NamePlate.GetNamePlateForUnit(unit)) end) end
	end)
end

-- Show ours and hide the game's fill, or the other way round. Waits for the
-- end of combat: the game's unit frames are protected then.
local pending
local function Apply()
	if InCombatLockdown() then
		pending = true
		return
	end
	pending = nil
	if enabled then
		for _, name in ipairs(FRAMES) do
			local frame = _G[name]
			Attach(frame and frame.healthbar)
		end
		if C_NamePlate and C_NamePlate.GetNamePlates then
			Try("Nameplate", function()
				for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do AttachPlate(plate) end
			end)
		end
	end
	for _, s in pairs(smooth) do
		s.bar:SetShown(enabled)
		if enabled then
			Sync(s)
		else
			local fill = s.game:GetStatusBarTexture()
			if fill then fill:SetAlpha(1) end
		end
	end
end

-- A new target (or focus, pet...): show its health at once.
local function SnapFrames()
	for _, s in pairs(smooth) do
		if not s.plate then s.bar:SetToTargetValue() end
	end
end

local function Snap()
	SnapFrames()
	if snapping then return end
	snapping = true
	C_Timer.After(0, function()
		snapping = false
		SnapFrames()
	end)
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event, unit)
	if event == "PLAYER_REGEN_ENABLED" then
		if pending then Apply() end
	elseif event == "NAME_PLATE_UNIT_ADDED" then
		PlateAdded(unit)
	else
		Snap()
	end
end)

function Bars.Available() return EASE ~= nil and SNAP ~= nil end

function Bars.SetEnabled(on)
	if not Bars.Available() then return end
	enabled = on and true or false
	if not events.started then
		events.started = true
		events:RegisterEvent("PLAYER_TARGET_CHANGED")
		events:RegisterEvent("PLAYER_FOCUS_CHANGED")
		events:RegisterEvent("PLAYER_ENTERING_WORLD")
		events:RegisterUnitEvent("UNIT_TARGET", "target", "focus")
		events:RegisterUnitEvent("UNIT_PET", "player")
		events:RegisterEvent("PLAYER_REGEN_ENABLED")
		events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
	end
	Apply()
end

---------------------------------------------------------------------------
-- /fnum bars: what each bar is doing, to find why one doesn't show.
---------------------------------------------------------------------------
local function Show(...)
	local out = {}
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if issecretvalue and issecretvalue(v) then
			out[i] = "secret"
		elseif type(v) == "number" then
			out[i] = ("%.2f"):format(v):gsub("%.?0+$", "")
		else
			out[i] = tostring(v)
		end
	end
	return table.concat(out, " ")
end

function Bars.Report(Print)
	Print(("health bars: %s%s%s"):format(enabled and "on" or "off",
		Bars.Available() and "" or " (this client's bars can't slide)", pending and ", waiting for combat to end" or ""))
	for what, err in pairs(errors) do print(("  error in %s: %s"):format(what, err)) end
	local plates, showing = 0, 0
	for _, s in pairs(smooth) do
		if s.plate then
			plates = plates + 1
			if s.bar:IsVisible() then showing = showing + 1 end
		end
	end
	print(("  nameplates: %d hooked, %d showing"):format(plates, showing))
	for _, name in ipairs(FRAMES) do
		local frame = _G[name]
		local game = frame and frame.healthbar
		local s = game and smooth[game]
		if not frame then
			print("  " .. name .. ": not in this client")
		elseif not s then
			print("  " .. name .. ": not hooked" .. (game and "" or " (no health bar)"))
		else
			local b, t, fill = s.bar, s.tex, game:GetStatusBarTexture()
			print(("  %s: shown %s, alpha %s, level %s (game %s), %s, size %s"):format(name, Show(b:IsVisible()),
				Show(b:GetEffectiveAlpha()), Show(b:GetFrameLevel()), Show(game:GetFrameLevel()), Show(b:GetFrameStrata()),
				Show(b:GetSize())))
			print(("    value %s of %s, game %s of %s"):format(Show(b:GetValue()), Show(b:GetMinMaxValues()),
				Show(game:GetValue()), Show(game:GetMinMaxValues())))
			if t then
				print(("    ours: %s, shown %s, alpha %s, layer %s, colour %s, masks %s, fill width %s"):format(
					Show(t:GetAtlas() or t:GetTexture()), Show(t:IsShown()), Show(t:GetAlpha()), Show(t:GetDrawLayer()),
					Show(t:GetVertexColor()), Show(t:GetNumMaskTextures()), Show(t:GetWidth())))
			else
				print("    ours: no texture")
			end
			if fill then
				print(("    game's: %s, alpha %s, layer %s, colour %s, masks %s"):format(
					Show(fill:GetAtlas() or fill:GetTexture()), Show(fill:GetAlpha()), Show(fill:GetDrawLayer()),
					Show(fill:GetVertexColor()), Show(fill:GetNumMaskTextures())))
			end
		end
	end
end
