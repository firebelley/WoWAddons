-- A tablet on the edge of the minimap: click for every character's craft
-- cooldowns (the crafts turned on in /fcd), right-click for the options, drag
-- to move it around the minimap. A badge counts the ones that are ready.
local _, ns = ...

local MB = {}
ns.MinimapButton = MB

local ICON = "Interface\\Icons\\INV_Misc_StoneTablet_05"
local BADGE_ATLAS = "communities-icon-notification"
local PAD = 10      -- inside the panel's border
local COL_GAP = 14  -- between the panel's columns
local ICON_SIZE = 16
local ROW_H = 20

local inited = false
local button, panel
local lines = {} -- the panel's rows

---------------------------------------------------------------------------
-- What to show
---------------------------------------------------------------------------
-- Turned-on crafts by character, this one first: { char, groups } (ns.Group).
local function Crafts()
	local now, me = ns.Now(), ns.me
	local list = {}
	for _, c in pairs(ns.db.chars) do
		local entries = {}
		for id, e in pairs(c.cds) do
			if ns.IsOn(e) and ns.IsCraft(id, e) then entries[#entries + 1] = e end
		end
		if #entries > 0 then list[#list + 1] = { char = c, groups = ns.Group(entries, now) } end
	end
	table.sort(list, function(a, b)
		if (a.char == me) ~= (b.char == me) then return a.char == me end
		return (a.char.name or "") < (b.char.name or "")
	end)
	return list
end

-- Ready, and not dismissed in the list on screen (that lasts until it's used).
local function Waiting(g)
	if not g.ready then return false end
	for _, e in ipairs(g.entries) do
		if not e.dismissed then return true end
	end
	return false
end

local function ReadyCount(list)
	local n = 0
	for _, t in ipairs(list) do
		for _, g in ipairs(t.groups) do
			if Waiting(g) then n = n + 1 end
		end
	end
	return n
end

local function ClickSound()
	if PlaySound and SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION then pcall(PlaySound, SOUNDKIT.IG_MAINMENU_OPTION) end
end

---------------------------------------------------------------------------
-- The panel: character, craft, time left
---------------------------------------------------------------------------
local function Line(i)
	if lines[i] then return lines[i] end
	local l = CreateFrame("Frame", nil, panel)
	l:SetHeight(ROW_H)
	l.name = l:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	l.name:SetPoint("LEFT")
	l.icon = l:CreateTexture(nil, "ARTWORK")
	l.icon:SetSize(ICON_SIZE, ICON_SIZE)
	l.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	l.label = l:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	l.label:SetPoint("LEFT", l.icon, "RIGHT", 4, 0)
	l.time = l:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	l.time:SetPoint("RIGHT")
	l.time:SetJustifyH("RIGHT")
	lines[i] = l
	return l
end

local function Fill()
	local rows = {}
	for _, t in ipairs(Crafts()) do
		for i, g in ipairs(t.groups) do
			rows[#rows + 1] = { name = i == 1 and ns.ClassName(t.char) or "", group = g }
		end
	end

	local nameW, labelW, timeW = 0, 0, 0
	for i, r in ipairs(rows) do
		local l, g = Line(i), r.group
		l.name:SetText(r.name)
		l.icon:SetTexture(g.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
		l.label:SetText(g.label)
		if g.ready then
			l.time:SetText("Ready")
			l.time:SetTextColor(0.25, 1, 0.25)
		else
			l.time:SetText(ns.Left(g.left))
			l.time:SetTextColor(1, 1, 1)
		end
		nameW = math.max(nameW, l.name:GetStringWidth())
		labelW = math.max(labelW, l.label:GetStringWidth())
		timeW = math.max(timeW, l.time:GetStringWidth())
	end

	local top = PAD + math.ceil(panel.title:GetStringHeight()) + 6
	local width = math.ceil(nameW + COL_GAP + ICON_SIZE + 4 + labelW + COL_GAP + timeW)
	for i, l in ipairs(lines) do
		if rows[i] then
			l.icon:ClearAllPoints()
			l.icon:SetPoint("LEFT", l, "LEFT", nameW + COL_GAP, 0)
			l:SetWidth(width)
			l:ClearAllPoints()
			l:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, -(top + (i - 1) * ROW_H))
			l:Show()
		else
			l:Hide()
		end
	end
	panel.empty:SetShown(#rows == 0)
	if #rows == 0 then width = panel.empty:GetStringWidth() end
	width = math.max(width, panel.title:GetStringWidth())
	panel:SetSize(width + 2 * PAD, top + math.max(#rows, 1) * ROW_H + PAD - 4)
end

-- Opens away from the screen's nearest corner, so it stays beside the button.
local function Anchor()
	local x, y = button:GetCenter()
	if not (x and y) then return end
	local s = button:GetEffectiveScale() / UIParent:GetEffectiveScale()
	local right = x * s > UIParent:GetWidth() / 2
	local top = y * s > UIParent:GetHeight() / 2
	panel:ClearAllPoints()
	panel:SetPoint((top and "TOP" or "BOTTOM") .. (right and "RIGHT" or "LEFT"), button,
		(top and "BOTTOM" or "TOP") .. (right and "LEFT" or "RIGHT"))
end

local function CreatePanel()
	panel = CreateFrame("Frame", "FireCooldownsCrafts", UIParent, "BackdropTemplate")
	panel:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 16,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	panel:SetBackdropColor(0, 0, 0, 0.9)
	panel:SetBackdropBorderColor(0.6, 0.6, 0.6)
	panel:SetFrameStrata("DIALOG")
	panel:SetClampedToScreen(true)
	panel:EnableMouse(true)
	panel:Hide()
	table.insert(UISpecialFrames, "FireCooldownsCrafts") -- (Escape closes it)

	panel.title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	panel.title:SetPoint("TOPLEFT", PAD, -PAD)
	panel.title:SetText("Craft cooldowns")
	panel.empty = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	panel.empty:SetPoint("TOPLEFT", panel.title, "BOTTOMLEFT", 0, -8)
	panel.empty:SetText("No crafts tracked. Turn them on in /fcd.")

	-- The times count down while it's open.
	local wait = 0
	panel:SetScript("OnUpdate", function(_, elapsed)
		wait = wait - elapsed
		if wait > 0 then return end
		wait = 1
		Fill()
	end)
end

local function TogglePanel()
	if not panel then CreatePanel() end
	if panel:IsShown() then
		panel:Hide()
	else
		Anchor()
		Fill()
		panel:Show()
	end
end

---------------------------------------------------------------------------
-- The button, the same look as the game's round minimap buttons
---------------------------------------------------------------------------
local function Place()
	local angle = math.rad(ns.db.minimapAngle or 230)
	local radius = Minimap:GetWidth() / 2 + 5 -- the same distance as other addons' minimap buttons
	button:ClearAllPoints()
	button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

-- While dragging, follow the cursor around the minimap's edge.
local function FollowCursor()
	local mx, my = Minimap:GetCenter()
	local scale = Minimap:GetEffectiveScale()
	local cx, cy = GetCursorPosition()
	ns.db.minimapAngle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
	Place()
end

local function Create()
	button = CreateFrame("Button", "FireCooldownsMinimapButton", Minimap)
	button:SetSize(31, 31)
	button:SetFrameStrata("MEDIUM")
	button:SetFrameLevel(8)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:RegisterForDrag("LeftButton")
	button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

	local bg = button:CreateTexture(nil, "BACKGROUND")
	bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	bg:SetSize(20, 20)
	bg:SetPoint("TOPLEFT", 7, -5)
	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetTexture(ICON)
	icon:SetSize(17, 17)
	icon:SetPoint("TOPLEFT", 7, -6)
	icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
	local border = button:CreateTexture(nil, "OVERLAY")
	border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	border:SetSize(53, 53)
	border:SetPoint("TOPLEFT")

	-- A red dot with how many are ready.
	local badge = CreateFrame("Frame", nil, button)
	badge:SetSize(16, 16)
	badge:SetPoint("CENTER", button, "TOPRIGHT", -5, -5)
	badge:SetFrameLevel(button:GetFrameLevel() + 2)
	local dot = badge:CreateTexture(nil, "ARTWORK")
	dot:SetAllPoints()
	if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(BADGE_ATLAS) then
		dot:SetAtlas(BADGE_ATLAS)
	else
		dot:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask")
		dot:SetVertexColor(0.85, 0.1, 0.1)
	end
	badge.count = badge:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	badge.count:SetPoint("CENTER", 0, 0)
	badge:Hide()
	button.badge = badge

	button:SetScript("OnClick", function(_, mouse)
		GameTooltip:Hide()
		ClickSound()
		if mouse == "RightButton" then
			if panel then panel:Hide() end
			ns.Options.Open()
		else
			TogglePanel()
		end
	end)
	button:SetScript("OnDragStart", function(self)
		if panel then panel:Hide() end
		self:LockHighlight()
		self:SetScript("OnUpdate", FollowCursor)
		GameTooltip:Hide()
	end)
	button:SetScript("OnDragStop", function(self)
		self:UnlockHighlight()
		self:SetScript("OnUpdate", nil)
	end)
	button:SetScript("OnEnter", function(self)
		if panel and panel:IsShown() then return end
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:SetText("FireCooldowns", 1, 1, 1)
		local n = ReadyCount(Crafts())
		if n > 0 then GameTooltip:AddLine(("%d %s ready"):format(n, n == 1 and "craft" or "crafts"), 0.25, 1, 0.25) end
		GameTooltip:AddLine(" ")
		GameTooltip:AddDoubleLine("Click", "Craft cooldowns", 1, 0.82, 0, 1, 1, 1)
		GameTooltip:AddDoubleLine("Right-click", "Options", 1, 0.82, 0, 1, 1, 1)
		GameTooltip:AddDoubleLine("Drag", "Move", 1, 0.82, 0, 1, 1, 1)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function() GameTooltip:Hide() end)
	Place()
end

---------------------------------------------------------------------------
-- After anything changes (called from Display.Refresh)
---------------------------------------------------------------------------
function MB.Refresh()
	if not inited then return end
	if not ns.db.minimap then
		if button then button:Hide() end
		if panel then panel:Hide() end
		return
	end
	if not button then Create() end
	button:Show()
	local n = ReadyCount(Crafts())
	button.badge.count:SetText(n > 9 and "9+" or tostring(n))
	button.badge:SetShown(n > 0)
	if panel and panel:IsShown() then Fill() end
end

function MB.Init()
	if not Minimap then return end
	inited = true
	MB.Refresh()
end
