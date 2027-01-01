-- Pins on the minimap: where they are around you, or on the minimap's edge
-- (faded) pointing the way when they're further off. Follows a rotating
-- minimap. Hidden where the game doesn't give your position (instances).
local _, ns = ...

local Minimap_ = {}
ns.Minimap = Minimap_

local SIZE = 16
local EDGE_SIZE = 12
-- The game draws your arrow in the minimap itself, under anything an addon
-- puts on it: an icon over it goes see-through so the arrow shows.
local ARROW_CLEAR = 8   -- the arrow's reach from the centre
local OVER_ARROW_ALPHA = 0.3
-- The arrow to the tracked pin: the game's navigation arrow (points up), at
-- its own size; else the minimap's guide arrow.
local ARROW_ATLAS = "Navigation-Tracked-Arrow"
local ARROW_FILE = "Interface\\Minimap\\ROTATING-MINIMAPGUIDEARROW"
local arrowW, arrowH = 24, 24
local ARROW_SCALE = 0.6 -- of the navigation arrow's own size
local INTERVAL = 0.05
-- Yards across the minimap at each zoom level, for clients without
-- C_Minimap.GetViewRadius.
local OUTDOOR = { [0] = 466.67, 400, 333.33, 266.67, 200, 133.33 }
local INDOOR = { [0] = 300, 240, 180, 120, 80, 50 }

local holder, pool, arrow = nil, {}, nil

local function Radius()
	if C_Minimap and C_Minimap.GetViewRadius then
		local ok, r = pcall(C_Minimap.GetViewRadius)
		if ok and type(r) == "number" and r > 0 and not ns.IsSecret(r) then return r end
	end
	local zoom = Minimap:GetZoom() or 0
	local list = (IsIndoors and IsIndoors()) and INDOOR or OUTDOOR
	return (list[zoom] or list[0]) / 2
end

local function Facing()
	if not (GetCVar and GetCVar("rotateMinimap") == "1") then return nil end
	local f = GetPlayerFacing and GetPlayerFacing()
	if not f or ns.IsSecret(f) then return nil end
	return f
end

Minimap_.Radius, Minimap_.Facing = Radius, Facing -- (Quests.lua draws with these too)

-- How see-through an icon of size at x, y (from the minimap's centre) is:
-- faded where it covers your arrow.
function Minimap_.Alpha(x, y, size)
	local reach = size / 2 + ARROW_CLEAR
	return (x * x + y * y < reach * reach) and OVER_ARROW_ALPHA or 1
end

local function HideAll(from)
	for i = from or 1, #pool do pool[i]:Hide() end
	if not from and arrow then arrow:Hide() end
	if not from and ns.Guild then ns.Guild.DrawMinimap(holder, nil) end
end

-- No pins and no guild dots: nothing to work out (this runs 20 times a second).
local function Nothing()
	if next(ns.mine) then return false end
	for _, list in pairs(ns.shared) do
		if next(list) then return false end
	end
	return not (ns.Guild and ns.Guild.Any())
end

local function Update()
	if not ns.db or not ns.db.minimap or Nothing() then return HideAll() end
	local map, px, py = ns.PlayerPos()
	if not map then return HideAll() end
	local half = Minimap:GetWidth() / 2
	local perYard = half / Radius()
	local scale = ns.db.minimapScale or 1
	local size, edgeSize = SIZE * scale, EDGE_SIZE * scale
	local facing = Facing()
	local cos, sin = 1, 0
	if facing then cos, sin = math.cos(facing), math.sin(facing) end
	local n = 0
	local showArrow = false
	ns.ForEach(function(owner, id, pin)
		local dx, dy = ns.Offset(pin, map, px, py)
		if not dx then return end
		-- east and north, turned with the minimap when it rotates
		local east, north = dx, -dy
		if facing then east, north = east * cos + north * sin, -east * sin + north * cos end
		local x, y = east * perYard, north * perYard
		local dist = math.sqrt(x * x + y * y)
		local edge = half - edgeSize / 2 - 2
		local off = dist > edge
		if off and ns.IsTracked(pin) then
			-- The tracked pin, off the minimap: an arrow on the edge instead.
			local r = half - math.max(arrowW, arrowH) * scale / 2 + 4
			arrow:SetSize(arrowW * scale, arrowH * scale)
			arrow.owner, arrow.id, arrow.pin = owner, id, pin
			arrow:ClearAllPoints()
			arrow:SetPoint("CENTER", Minimap, "CENTER", x / dist * r, y / dist * r)
			arrow.icon:SetRotation(math.atan2(-x, y))
			arrow:Show()
			showArrow = true
			return
		end
		if off then x, y = x / dist * edge, y / dist * edge end
		n = n + 1
		local f = pool[n]
		if not f then
			f = ns.CreatePinFrame(holder, SIZE)
			pool[n] = f
		end
		ns.SetPinFrame(f, owner, id, pin)
		f:SetSize(off and edgeSize or size, off and edgeSize or size)
		f:SetAlpha(off and 0.6 or Minimap_.Alpha(x, y, size))
		f.label:SetShown(not off)
		f:ClearAllPoints()
		f:SetPoint("CENTER", Minimap, "CENTER", x, y)
		f:Show()
	end)
	HideAll(n + 1)
	if not showArrow then arrow:Hide() end
	if ns.Guild then ns.Guild.DrawMinimap(holder, map, px, py, perYard, cos, sin, half) end
end

function Minimap_.Refresh()
	if holder then Update() end
end

local function Setup()
	if holder or not Minimap then return end
	holder = CreateFrame("Frame", nil, Minimap)
	holder:SetAllPoints(Minimap)
	holder:SetFrameLevel(Minimap:GetFrameLevel() + 5)
	arrow = CreateFrame("Frame", nil, holder)
	arrow:SetFrameLevel(holder:GetFrameLevel() + 2)
	arrow.icon = arrow:CreateTexture(nil, "OVERLAY")
	arrow.icon:SetAllPoints()
	ns.PinMouse(arrow)
	local info = C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(ARROW_ATLAS)
	if info and info.width and info.width > 0 then
		arrow.icon:SetAtlas(ARROW_ATLAS, false, "TRILINEAR")
		arrowW, arrowH = info.width * ARROW_SCALE, info.height * ARROW_SCALE
	else
		arrow.icon:SetTexture(ARROW_FILE, nil, nil, "TRILINEAR")
	end
	-- Smooth edges when turned (no snapping to the pixel grid).
	if arrow.icon.SetSnapToPixelGrid then
		arrow.icon:SetSnapToPixelGrid(false)
		arrow.icon:SetTexelSnappingBias(0)
	end
	arrow:Hide()
	local elapsed = 0
	holder:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed < INTERVAL then return end
		elapsed = 0
		local ok, err = pcall(Update)
		if not ok and ns.debug then ns.Print("minimap: " .. tostring(err)) end
	end)
end

ns.OnChange(Minimap_.Refresh)

---------------------------------------------------------------------------
-- The paste button, right of the game's coordinates under the minimap: opens
-- a paste box over them (addons can't read the clipboard: Ctrl+V into it).
-- Pasting drops the pins in your zone and closes it.
---------------------------------------------------------------------------

local PASTE_BUTTON = 16 -- the button's click area
local PASTE_ICON = 24   -- its pin (the pin's art has space round it)
local PASTE_GAP = 2     -- between the coordinates and the button
local PASTE_WIDTH = 110
local PIN_ATLAS = "Waypoint-MapPin-Untracked"
local COORDS_TEXT = "^%s*%d+%.?%d*%s*,%s*%d+%.?%d*%s*$" -- "60.5, 54.1"

local function YourZone()
	local map = ns.PlayerPos()
	if map and ns.CanPlace(map, 0.5, 0.5) then return map end
	return nil, "pins can't go here."
end

-- The game's coordinates text under the minimap: found by what it shows and
-- where (the frame it's in isn't the same in every version of the game).
local function IsCoords(r)
	if r:GetObjectType() ~= "FontString" or not r:IsVisible() then return false end
	local text = r:GetText()
	if type(text) ~= "string" or ns.IsSecret(text) or not text:match(COORDS_TEXT) then return false end
	local x, y = r:GetCenter()
	local mx, bottom = Minimap:GetCenter(), Minimap:GetBottom()
	if not (x and mx and bottom) then return false end
	local k = r:GetEffectiveScale() / Minimap:GetEffectiveScale()
	x, y = x * k, y * k
	return math.abs(x - mx) < Minimap:GetWidth() / 2 and y < bottom + 10 and y > bottom - 80
end

local function FindCoords(frame, depth)
	local ok, regions = pcall(function() return { frame:GetRegions() } end)
	if ok then
		for _, r in ipairs(regions) do
			local ok2, yes = pcall(IsCoords, r)
			if ok2 and yes then return r end
		end
	end
	if depth <= 0 then return nil end
	local ok3, children = pcall(function() return { frame:GetChildren() } end)
	if not ok3 then return nil end
	for _, c in ipairs(children) do
		local found = FindCoords(c, depth - 1)
		if found then return found end
	end
	return nil
end

local function SearchCoords()
	for _, root in ipairs({ MinimapCluster or false, Minimap:GetParent() or false, UIParent or false }) do
		if root then
			local found = FindCoords(root, root == UIParent and 2 or 4)
			if found then return found end
		end
	end
	return nil
end

local function SetupPaste()
	if not ns.CreatePasteBox then return end
	local parent = Minimap:GetParent() or Minimap
	local button = CreateFrame("Button", nil, parent)
	button:SetSize(PASTE_BUTTON, PASTE_BUTTON)
	button:SetFrameLevel(Minimap:GetFrameLevel() + 10)
	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetSize(PASTE_ICON, PASTE_ICON)
	icon:SetPoint("CENTER")
	local glow = button:CreateTexture(nil, "HIGHLIGHT")
	glow:SetAllPoints(icon)
	glow:SetBlendMode("ADD")
	if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(PIN_ATLAS) then
		icon:SetAtlas(PIN_ATLAS)
		glow:SetAtlas(PIN_ATLAS)
	else
		icon:SetTexture("Interface\\COMMON\\Indicator-Yellow")
		glow:SetTexture("Interface\\COMMON\\Indicator-Yellow")
	end
	glow:SetAlpha(0.5)

	local box = ns.CreatePasteBox(parent, PASTE_WIDTH, YourZone, "Pins drop in your zone.")
	box:SetFrameStrata("HIGH")
	box:Hide()

	-- Placed at the end of the coordinates (kept there as they change width),
	-- the box over them. Until they're found (or with them off): under the
	-- minimap, where they'd be.
	-- (Digits aren't all as wide: measured with the widest digit in every
	-- place, so the button holds still as the numbers change.)
	local coords, placedAt
	local ruler = parent:CreateFontString(nil, "BACKGROUND")
	ruler:SetAlpha(0) -- (never anchored: measures, never drawn)
	local widest, rulerFont
	local function Width()
		local font, size, flags = coords:GetFont()
		if not font then return coords:GetStringWidth() end
		local id = font .. size .. (flags or "")
		if id ~= rulerFont then
			rulerFont, widest = id, "0"
			ruler:SetFont(font, size, flags)
			local most = 0
			for d = 0, 9 do
				ruler:SetText(tostring(d))
				local w = ruler:GetStringWidth()
				if w > most then most, widest = w, tostring(d) end
			end
		end
		-- (every number as two digits at least: no jump under 10)
		local sample = (coords:GetText() or ""):gsub("%d+", function(n) return #n < 2 and "0" .. n or n end, 1)
		sample = sample:gsub("(,%s*)(%d)([^%d])", "%10%2%3"):gsub("(,%s*)(%d)$", "%10%2")
		sample = sample:gsub("%d", widest)
		ruler:SetText(sample)
		return ruler:GetStringWidth()
	end
	local function Place()
		local ok, w = false, 0
		if coords then ok, w = pcall(Width) end
		if not ok then w = coords and coords:GetStringWidth() or 0 end
		local justify = coords and coords:GetJustifyH() or "CENTER"
		local key = coords and (justify .. math.floor(w + 0.5)) or "none"
		if key == placedAt then return end
		placedAt = key
		button:ClearAllPoints()
		box:ClearAllPoints()
		if not coords then
			button:SetPoint("LEFT", Minimap, "BOTTOM", 28, -17)
			box:SetPoint("CENTER", Minimap, "BOTTOM", 0, -17)
		elseif justify == "LEFT" then
			button:SetPoint("LEFT", coords, "LEFT", w + PASTE_GAP, 0)
			box:SetPoint("CENTER", coords, "LEFT", w / 2, 0)
		elseif justify == "RIGHT" then
			button:SetPoint("LEFT", coords, "RIGHT", PASTE_GAP, 0)
			box:SetPoint("CENTER", coords, "RIGHT", -w / 2, 0)
		else
			button:SetPoint("LEFT", coords, "CENTER", w / 2 + PASTE_GAP, 0)
			box:SetPoint("CENTER", coords, "CENTER", 0, 0)
		end
	end
	Place()
	local tries, elapsed = 0, 1
	button:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed < 0.25 then return end
		elapsed = 0
		if not coords and tries < 240 then -- (look for a minute, then stay put)
			tries = tries + 1
			if tries % 4 == 1 then coords = SearchCoords() end
		end
		Place()
	end)
	-- Done with it (pasted, Escape, a click elsewhere): out of the way.
	local closed = 0
	box:HookScript("OnEditFocusLost", function(self)
		self:SetText("")
		self:Hide()
		closed = GetTime()
	end)

	button:SetScript("OnClick", function()
		if box:IsShown() then
			box:ClearFocus()
		elseif GetTime() - closed > 0.2 then -- (not the click that just closed it)
			box:Show()
			box:SetFocus()
		end
	end)
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:SetText("Paste coordinates", 1, 1, 1)
		GameTooltip:AddLine("Click, then Ctrl+V. Pins drop in your zone.", nil, nil, nil, true)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function()
	Setup()
	local ok, err = pcall(SetupPaste)
	if not ok and ns.debug then ns.Print("paste button: " .. tostring(err)) end
end)
