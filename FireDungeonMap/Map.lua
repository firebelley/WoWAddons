-- FireDungeonMap: draws the whole dungeon inside the world map.
-- The art is the game's own minimap tiles, loaded by FileDataID; Data.lua
-- (generated offline) says which tiles a dungeon uses and where they go.
local ADDON, ns = ...

local MIN_ZOOM_FACTOR, MAX_ZOOM = 0.5, 8 -- zoom out to half the fit, in to 8 px per yard
local SUBLEVELS = 16 -- draw-order buckets for stacked floors (ARTWORK -8..7)

local overlay, canvas, worldButton
local tabs = {}
local terrainPool, wmoPool = {}, {}
local shownMap, shownPart
local forcedMap          -- /dmap <id> preview
local userHidden         -- "World map" clicked; reset when the map closes
local chosenPart = {}    -- [mapID] = part index the player picked
local zoom, ox, oy = 1, 0, 0
local dragging

local function Print(msg) print("|cffff8000FireDungeonMap|r: " .. msg) end

local function CurrentMapID()
	if forcedMap then return forcedMap end
	local _, itype, _, _, _, _, _, instanceID = GetInstanceInfo()
	if itype and itype ~= "none" and ns.Maps[instanceID] then return instanceID end
end

-- The wing you're in: the part whose area names include your subzone.
local function GuessPart(map)
	local here = {}
	for _, t in ipairs({ GetSubZoneText(), GetMinimapZoneText(), GetZoneText() }) do
		if t and t ~= "" then here[t] = true end
	end
	for i, part in ipairs(map.parts) do
		for _, n in ipairs(part.names) do
			if here[n] then return i end
		end
	end
	return 1
end

---------------------------------------------------------------- view

local function ApplyView()
	canvas:SetScale(zoom)
	canvas:ClearAllPoints()
	canvas:SetPoint("TOPLEFT", overlay, "TOPLEFT", ox / zoom, -oy / zoom)
end

local function FitZoom()
	local part = shownMap and ns.Maps[shownMap].parts[shownPart]
	if not part then return 1 end
	local w, h = overlay:GetSize()
	return math.min(w / part.w, h / part.h) * 0.95
end

local function Fit()
	local part = shownMap and ns.Maps[shownMap].parts[shownPart]
	if not part then return end
	zoom = FitZoom()
	local w, h = overlay:GetSize()
	ox = (w - part.w * zoom) / 2
	oy = (h - part.h * zoom) / 2
	ApplyView()
end

-- Cursor position in overlay units, from its top-left.
local function Cursor()
	local x, y = GetCursorPosition()
	local s = overlay:GetEffectiveScale()
	return x / s - overlay:GetLeft(), overlay:GetTop() - y / s
end

local function OnWheel(_, delta)
	local cx, cy = Cursor()
	local mx, my = (cx - ox) / zoom, (cy - oy) / zoom
	local minZoom = FitZoom() * MIN_ZOOM_FACTOR
	zoom = math.max(minZoom, math.min(MAX_ZOOM, zoom * (delta > 0 and 1.25 or 0.8)))
	ox, oy = cx - mx * zoom, cy - my * zoom
	ApplyView()
end

local function OnMouseDown(_, button)
	if button == "LeftButton" then
		local cx, cy = Cursor()
		dragging = { cx, cy, ox, oy }
	end
end

local function OnMouseUp(_, button)
	if button == "RightButton" then Fit() end
	dragging = nil
end

local function OnUpdate()
	if dragging then
		if not IsMouseButtonDown("LeftButton") then dragging = nil return end
		local cx, cy = Cursor()
		ox, oy = dragging[3] + cx - dragging[1], dragging[4] + cy - dragging[2]
		ApplyView()
	end
end

---------------------------------------------------------------- drawing

local function GetTex(pool, i, layer, sub)
	local t = pool[i]
	if not t then
		t = canvas:CreateTexture(nil, layer)
		pool[i] = t
	end
	t:SetDrawLayer(layer, sub)
	t:Show()
	return t
end

local function Draw(mapID, partIndex)
	local part = ns.Maps[mapID].parts[partIndex]
	canvas:SetSize(part.w, part.h)

	local size, ter = ns.TERRAIN_SIZE, part.terrain
	local n = 0
	for i = 1, #ter, 3 do
		n = n + 1
		local t = GetTex(terrainPool, n, "BACKGROUND", 0)
		t:SetTexture(ter[i], "CLAMP", "CLAMP")
		t:SetSize(size, size)
		t:ClearAllPoints()
		t:SetPoint("TOPLEFT", canvas, "TOPLEFT", ter[i + 1], -ter[i + 2])
	end
	for i = n + 1, #terrainPool do terrainPool[i]:Hide() end

	-- Tiles come lowest floor first; later ones draw on top.
	local wmo = part.wmo
	local count = #wmo / 6
	n = 0
	for i = 1, #wmo, 6 do
		n = n + 1
		local sub = math.floor((n - 1) * SUBLEVELS / count) - 8
		local t = GetTex(wmoPool, n, "ARTWORK", sub)
		t:SetTexture(wmo[i], "CLAMP", "CLAMP")
		t:SetSize(wmo[i + 3], wmo[i + 4])
		t:ClearAllPoints()
		t:SetPoint("CENTER", canvas, "TOPLEFT", wmo[i + 1], -wmo[i + 2])
		t:SetRotation(wmo[i + 5])
	end
	for i = n + 1, #wmoPool do wmoPool[i]:Hide() end
end

---------------------------------------------------------------- tabs

local function UpdateTabs()
	local map = shownMap and ns.Maps[shownMap]
	local count = map and #map.parts > 1 and #map.parts or 0
	local x, y, maxX = 8, -8, overlay:GetWidth() - 8
	for i = 1, math.max(count, #tabs) do
		local b = tabs[i]
		if i <= count then
			if not b then
				b = CreateFrame("Button", nil, overlay, "UIPanelButtonTemplate")
				b:SetHeight(22)
				b:SetScript("OnClick", function(self)
					chosenPart[shownMap] = self.index
					ns.Refresh()
				end)
				tabs[i] = b
			end
			b.index = i
			b:SetText(map.parts[i].names[1] or ("Part " .. i))
			local w = b:GetFontString():GetStringWidth() + 24
			b:SetWidth(w)
			if x > 8 and x + w > maxX then x, y = 8, y - 24 end
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", overlay, "TOPLEFT", x, y)
			x = x + w + 4
			if i == shownPart then b:LockHighlight() else b:UnlockHighlight() end
			b:Show()
		elseif b then
			b:Hide()
		end
	end
end

---------------------------------------------------------------- setup

function ns.Refresh()
	if not overlay then return end
	local mapID = not userHidden and WorldMapFrame:IsShown() and CurrentMapID()
	if not mapID then
		overlay:Hide()
		shownMap = nil
		return
	end
	local map = ns.Maps[mapID]
	local part = chosenPart[mapID] or GuessPart(map)
	if part > #map.parts then part = 1 end
	overlay:Show()
	if mapID ~= shownMap or part ~= shownPart then
		shownMap, shownPart = mapID, part
		Draw(mapID, part)
		Fit()
	end
	UpdateTabs()
end

local function Setup()
	if overlay or not WorldMapFrame or not WorldMapFrame.ScrollContainer then return end
	local sc = WorldMapFrame.ScrollContainer

	overlay = CreateFrame("Frame", "FireDungeonMapOverlay", sc)
	overlay:SetAllPoints(sc)
	overlay:SetFrameLevel(math.min(sc:GetFrameLevel() + 1000, 9000))
	overlay:SetClipsChildren(true)
	overlay:EnableMouse(true)
	overlay:EnableMouseWheel(true)
	overlay:SetScript("OnMouseWheel", OnWheel)
	overlay:SetScript("OnMouseDown", OnMouseDown)
	overlay:SetScript("OnMouseUp", OnMouseUp)
	overlay:SetScript("OnUpdate", OnUpdate)
	overlay:SetScript("OnSizeChanged", function() if shownMap then Fit() end end)
	overlay:Hide()

	local bg = overlay:CreateTexture(nil, "BACKGROUND", nil, -8)
	bg:SetAllPoints()
	bg:SetColorTexture(0, 0, 0, 1)

	canvas = CreateFrame("Frame", nil, overlay)
	canvas:SetSize(1, 1)

	worldButton = CreateFrame("Button", nil, overlay, "UIPanelButtonTemplate")
	worldButton:SetText("World map")
	worldButton:SetSize(worldButton:GetFontString():GetStringWidth() + 24, 22)
	worldButton:SetPoint("BOTTOMRIGHT", overlay, "BOTTOMRIGHT", -8, 8)
	worldButton:SetFrameLevel(overlay:GetFrameLevel() + 10)
	worldButton:SetScript("OnClick", function()
		userHidden = true
		ns.Refresh()
	end)

	WorldMapFrame:HookScript("OnShow", ns.Refresh)
	WorldMapFrame:HookScript("OnHide", function()
		userHidden, forcedMap = nil, nil
		overlay:Hide()
		shownMap = nil
	end)
	ns.Refresh()
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("ZONE_CHANGED")
f:RegisterEvent("ZONE_CHANGED_INDOORS")
f:RegisterEvent("ZONE_CHANGED_NEW_AREA")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:SetScript("OnEvent", function(_, event, name)
	if event == "PLAYER_LOGIN" or (event == "ADDON_LOADED" and name == "Blizzard_WorldMap") then
		Setup()
	elseif event == "PLAYER_ENTERING_WORLD" then
		wipe(chosenPart)
		ns.Refresh()
	elseif overlay and overlay:IsShown() and not chosenPart[shownMap or 0] then
		ns.Refresh() -- moved to another wing
	end
end)

-- /dmap <mapID>: preview a dungeon from anywhere. /dmap: list them.
SLASH_FIREDUNGEONMAP1 = "/dmap"
SlashCmdList.FIREDUNGEONMAP = function(msg)
	local id = tonumber(msg)
	if not id or not ns.Maps[id] then
		local ids = {}
		for k in pairs(ns.Maps) do ids[#ids + 1] = k end
		table.sort(ids)
		for _, k in ipairs(ids) do Print(k .. " " .. ns.Maps[k].name) end
		return
	end
	Setup()
	forcedMap, userHidden = id, nil
	if not WorldMapFrame:IsShown() then ToggleWorldMap() end
	ns.Refresh()
end
