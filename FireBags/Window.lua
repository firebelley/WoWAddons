-- Shared window builder for the bag and bank windows: Blizzard frame styling,
-- title/portrait, side tabs, saved position, and the section grid layout.
local _, ns = ...
local API = ns.API

local SLOT = 37
local SPACING = 4 -- default gap between slots (option: slotSpacing)
local SECTION_TITLE = 18
local SECTION_GAP = 8
local FOOTER_HEIGHT = 20
local TAB_SIZE = 32
local TAB_GAP = 12
local MIN_WIDTH = 250
local SCROLLBAR = 24 -- room kept on the right for the scrollbar
local COLUMN_GAP = 16 -- between sections side by side

ns.SLOT_SIZE = SLOT
ns.windows = {}

-- Empty-slot tints so special sections are easy to tell apart.
local SECTION_TINT = {
	main = { 1, 1, 1 },
	keyring = { 1, 0.9, 0.5 },
	default = { 0.65, 0.85, 1 },
}

---------------------------------------------------------------------------
-- Frame styling
--
-- Try Blizzard's own window templates first (same look as the default bag,
-- bank and character windows). If none exist on this client, fall back to a
-- simple dark backdrop.
---------------------------------------------------------------------------
local TEMPLATES = { "PortraitFrameFlatTemplate", "PortraitFrameTemplate", "ButtonFrameTemplate" }

-- Content insets and where the status line / tabs go, per style.
local METRICS_BLIZZARD = { left = 12, right = 12, top = 64, bottom = 12, statusX = 62, statusY = -30, tabX = 0, tabTop = -40, titleInfoX = 62, titleInfoY = -12.5 }
local METRICS_FALLBACK = { left = 10, right = 10, top = 50, bottom = 10, statusX = 12, statusY = -30, tabX = -2, tabTop = -34, titleInfoX = 12, titleInfoY = -16 }

local function Mix(target, source)
	for k, v in pairs(source) do target[k] = v end
end

local function ApplyFallbackStyle(f)
	if not f.SetBackdrop and BackdropTemplateMixin then
		Mix(f, BackdropTemplateMixin)
		f:HookScript("OnSizeChanged", f.OnBackdropSizeChanged)
	end
	if f.SetBackdrop then
		f:SetBackdrop({
			bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 16,
			insets = { left = 4, right = 4, top = 4, bottom = 4 },
		})
		f:SetBackdropColor(0.05, 0.05, 0.07, 0.92)
		f:SetBackdropBorderColor(0.4, 0.4, 0.45, 1)
	end

	f.fbTitle = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	f.fbTitle:SetPoint("TOP", 0, -10) -- centred, leaving the left for title info

	local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 2, 2)
	f.CloseButton = close
end

local function CreateStyledFrame(name)
	for _, template in ipairs(TEMPLATES) do
		if API.TemplateExists(template) ~= false then
			local ok, f = pcall(CreateFrame, "Frame", name, UIParent, template)
			if ok and f then
				if f.CloseButton then
					if f.Inset then f.Inset:Hide() end
					if ButtonFrameTemplate_HideButtonBar and f.Inset then
						pcall(ButtonFrameTemplate_HideButtonBar, f)
					end
					return f, METRICS_BLIZZARD
				end
				-- The template didn't actually apply; style this frame ourselves.
				ApplyFallbackStyle(f)
				return f, METRICS_FALLBACK
			end
		end
	end
	local f = CreateFrame("Frame", name, UIParent)
	ApplyFallbackStyle(f)
	return f, METRICS_FALLBACK
end

local function SetWindowTitle(f, text)
	if f.SetTitle then
		f:SetTitle(text)
		return
	end
	local t = (f.TitleContainer and f.TitleContainer.TitleText) or f.TitleText or f.fbTitle
	if t then t:SetText(text) end
end

local function SetWindowPortrait(f, icon)
	if f.SetPortraitToAsset then
		f:SetPortraitToAsset(icon)
		return
	end
	local p = (f.PortraitContainer and f.PortraitContainer.portrait) or f.portrait
	if p then
		if SetPortraitToTexture then SetPortraitToTexture(p, icon) else p:SetTexture(icon) end
	end
end

---------------------------------------------------------------------------
-- Window methods
---------------------------------------------------------------------------
local Window = {}

function Window:SetStatus(text)
	self.statusText:SetText(text or "")
end

-- A message shown instead of slots (e.g. "visit a banker...").
function Window:SetMessage(text)
	self.messageText:SetText(text or "")
	self.messageText:SetShown(text ~= nil)
end

-- Text on the left side of the title bar (e.g. gold).
function Window:SetTitleInfo(text)
	self.titleInfoText:SetText(text or "")
end

-- Text on the right side of the title bar (e.g. a currency). The returned
-- frame covers the text, for tooltips.
function Window:SetTitleRight(text)
	local fs = self.titleRight.text
	fs:SetText(text or "")
	self.titleRight:SetWidth(math.max(1, fs:GetStringWidth()))
	self.titleRight:SetShown(text ~= nil and text ~= "")
	return self.titleRight
end

function Window:SetFooter(text)
	if self.footerText then self.footerText:SetText(text or "") end
end

-- A row under the slots (the bank's bag slots): room is made for it while
-- it's shown. Call RequestRefresh after showing or hiding it.
function Window:SetBottomBar(bar)
	self.bottomBar = bar
	bar:ClearAllPoints()
	bar:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", self.metrics.left, self.metrics.bottom)
end

-- Where the side tab at index i (from 0) goes, from the window's top right.
function Window:TabOffset(i)
	return self.metrics.tabX, self.metrics.tabTop - i * (TAB_SIZE + TAB_GAP)
end
ns.TAB_PITCH = TAB_SIZE + TAB_GAP

-- The side tabs' look (the action buttons' too, Actions.lua): the spellbook's
-- side-tab frame, an icon that presses in, a hover highlight.
function ns.StyleTab(tab)
	tab:SetSize(TAB_SIZE, TAB_SIZE)

	local art = tab:CreateTexture(nil, "BACKGROUND")
	art:SetTexture("Interface\\SpellBook\\SpellBook-SkillLineTab")
	art:SetSize(64, 64)
	art:SetPoint("TOPLEFT", -3, 11)

	tab.icon = tab:CreateTexture(nil, "ARTWORK")
	tab.icon:SetAllPoints()

	local highlight = tab:CreateTexture(nil, "HIGHLIGHT")
	highlight:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
	highlight:SetBlendMode("ADD")
	highlight:SetAllPoints()

	tab:HookScript("OnMouseDown", function(self)
		self.icon:ClearAllPoints()
		self.icon:SetPoint("TOPLEFT", 1, -1)
		self.icon:SetPoint("BOTTOMRIGHT", 1, -1)
	end)
	tab:HookScript("OnMouseUp", function(self)
		self.icon:ClearAllPoints()
		self.icon:SetAllPoints()
	end)
end

-- Side tabs: icon buttons sticking out of the window's right edge.
function Window:AddTab(opts)
	local tab = CreateFrame("Button", nil, self)
	ns.StyleTab(tab)
	tab:SetPoint("TOPLEFT", self, "TOPRIGHT", self:TabOffset(#self.tabs))

	if API.AtlasExists(opts.atlas) then
		tab.icon:SetAtlas(opts.atlas)
	else
		tab.icon:SetTexture(opts.icon)
		tab.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	end

	tab.selected = tab:CreateTexture(nil, "OVERLAY")
	tab.selected:SetTexture("Interface\\Buttons\\CheckButtonHilight")
	tab.selected:SetBlendMode("ADD")
	tab.selected:SetAllPoints()
	tab.selected:Hide()

	function tab:SetSelected(on) self.selected:SetShown(on) end
	function tab:SetEnabledLook(on) self.icon:SetDesaturated(not on) end

	tab:SetScript("OnClick", opts.onClick)
	tab:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(opts.title)
		local text = type(opts.text) == "function" and opts.text() or opts.text
		if text then GameTooltip:AddLine(text, 1, 1, 1, true) end
		GameTooltip:Show()
	end)
	tab:SetScript("OnLeave", GameTooltip_Hide)

	table.insert(self.tabs, tab)
	-- Keep the tabs on screen when the window is dragged to the right edge.
	self:SetClampRectInsets(0, TAB_SIZE, 0, 0)
	return tab
end

---------------------------------------------------------------------------
-- Background: an opaque, tiling texture behind the slots.
---------------------------------------------------------------------------
local BACKGROUNDS = {
	rock = "Interface\\FrameGeneral\\UI-Background-Rock",
	marble = "Interface\\FrameGeneral\\UI-Background-Marble",
	dark = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
}
ns.BACKGROUNDS = BACKGROUNDS

function Window:ApplyBackground()
	if not self.fbBg then
		local bg = self:CreateTexture(nil, "BACKGROUND", nil, 2)
		if self.Bg then
			bg:SetAllPoints(self.Bg)
		else
			bg:SetPoint("TOPLEFT", 4, -4)
			bg:SetPoint("BOTTOMRIGHT", -4, 4)
		end
		self.fbBg = bg
	end
	local path = BACKGROUNDS[ns.db.background]
	if path then
		self.fbBg:SetTexture(path, "REPEAT", "REPEAT")
		self.fbBg:SetHorizTile(true)
		self.fbBg:SetVertTile(true)
		self.fbBg:Show()
	else
		self.fbBg:Hide() -- "default": the frame's own background
	end
end

---------------------------------------------------------------------------
-- Position
---------------------------------------------------------------------------
function Window:ApplyPosition()
	local anchor = self.opts.anchor
	local pos = ns.db.positions[self.opts.key] or self.opts.defaultPosition
	self:ClearAllPoints()
	self:SetPoint(anchor, UIParent, anchor, pos.x, pos.y)
end

-- Saved relative to the window's anchor corner, so the bag window grows up and
-- to the left and the bank window grows down and to the right.
function Window:SavePosition()
	local scale = self:GetEffectiveScale() / UIParent:GetEffectiveScale()
	local x, y
	if self.opts.anchor == "TOPLEFT" then
		x = self:GetLeft()
		y = self:GetTop() - UIParent:GetTop() / scale
	else
		x = self:GetRight() - UIParent:GetRight() / scale
		y = self:GetBottom()
	end
	ns.db.positions[self.opts.key] = { x = x, y = y }
	self:ApplyPosition()
end

---------------------------------------------------------------------------
-- Layout
--
-- sections: from ns.GroupSections, or made by Categories.lua - then a
-- section may list its slots, { {bag, slot}, ... }, instead of whole bags,
-- and have a `tag` (a second set of buttons for the same slots: the pinned
-- row), an `addButton` (placed after its slots) or `alwaysShow` (shown even
-- with no slots). acquire(bag, slot, section) returns the button for that
-- slot; each button has an fbUpdate method. The categories sidebar, if any,
-- sits on the left: sidebarWidth, sidebarHeight.
--
-- The window's size doesn't change with what's in it: as wide as its slots
-- per row (option), as tall as its rows option. The slots are in a scroll
-- area (self.fbContent; buttons go in it), with a scrollbar when they don't fit.
---------------------------------------------------------------------------
---------------------------------------------------------------------------
-- The order of a window's sections, yours to change: each special bag (quiver,
-- soul bag, reagent bag, keyring...) is moved up or down with the arrows on its
-- title; your main bags (with their categories) move as one. Pinned stays on
-- top. Each character has their own (their bags differ):
-- ns.db.chars[character].sectionOrder[where] = { key, ... } ("main" for the
-- main bags). A bag that's not there now (taken off) keeps its place in it.
---------------------------------------------------------------------------
local function SavedOrder(where, create)
	local char = ns.db.chars and ns.CharacterKey and ns.db.chars[ns.CharacterKey()]
	if not char then return create and {} or nil end
	if create then
		char.sectionOrder = char.sectionOrder or {}
		char.sectionOrder[where] = char.sectionOrder[where] or {}
	end
	return char.sectionOrder and char.sectionOrder[where]
end
local function UnitOf(section)
	if section.key == "pinned" or section.key == "filter" then return nil end
	if section.family ~= 0 then return section.key end
	return "main"
end

function Window:OrderSections(sections)
	local where = self.catWhere
	if not where then return sections end
	local saved = SavedOrder(where) or {}
	local rank = {}
	for i, key in ipairs(saved) do rank[key] = i end

	local top, units, byKey = {}, {}, {}
	for _, section in ipairs(sections) do
		local key = UnitOf(section)
		if not key then
			top[#top + 1] = section
		else
			if not byKey[key] then
				byKey[key] = {}
				units[#units + 1] = { key = key, default = #units + 1 }
			end
			table.insert(byKey[key], section)
		end
	end
	-- (Ones not placed yet keep their usual place, after the placed ones.)
	table.sort(units, function(a, b)
		local ra, rb = rank[a.key] or (1000 + a.default), rank[b.key] or (1000 + b.default)
		return ra < rb
	end)

	local result, order = top, {}
	for i, unit in ipairs(units) do
		order[i] = unit.key
		local list = byKey[unit.key]
		-- (The main bags under something else: titled, to tell them apart.)
		if unit.key == "main" and i > 1 and not list[1].title then
			list[1].title = where == "bank" and "Bank" or "Bags"
		end
		for _, section in ipairs(list) do result[#result + 1] = section end
		-- The arrows, on a special bag's title (when there's somewhere to go).
		if unit.key ~= "main" and #units > 1 and list[1].title then
			list[1].move = { up = i > 1, down = i < #units }
			list[1].moveKey = unit.key
		end
	end
	self.fbSectionOrder = order
	return result
end

-- Move a section (its key) one place up (-1) or down (1).
function Window:MoveSection(key, delta)
	local order = self.fbSectionOrder
	if not order then return end
	for i, k in ipairs(order) do
		if k == key then
			local j = i + delta
			if j < 1 or j > #order then return end
			order[i], order[j] = order[j], order[i]
			-- Into the saved list: the bags here now take the places they had
			-- in it (new ones at the end); ones not here keep theirs.
			local saved = SavedOrder(self.catWhere, true)
			local here = {}
			for _, v in ipairs(order) do here[v] = true end
			local inSaved = {}
			for _, v in ipairs(saved) do inSaved[v] = true end
			for _, v in ipairs(order) do
				if not inSaved[v] then saved[#saved + 1] = v end
			end
			local n = 0
			for idx, v in ipairs(saved) do
				if here[v] then
					n = n + 1
					saved[idx] = order[n]
				end
			end
			self:RequestRefresh()
			return
		end
	end
end

local ARROW_UP = "Interface\\Buttons\\UI-ScrollBar-ScrollUpButton-Up"
local ARROW_DOWN = "Interface\\Buttons\\UI-ScrollBar-ScrollDownButton-Up"
local ARROW_SIZE = 18

local function Arrow(h, texture, delta, tip)
	local a = CreateFrame("Button", nil, h)
	a:SetSize(ARROW_SIZE, ARROW_SIZE)
	a:SetNormalTexture(texture)
	a:SetHighlightTexture("Interface\\Buttons\\UI-ScrollBar-ScrollUpButton-Highlight", "ADD")
	a:SetScript("OnClick", function()
		if h.moveKey then h.fbWindow:MoveSection(h.moveKey, delta) end
	end)
	a:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(tip)
		GameTooltip:Show()
	end)
	a:SetScript("OnLeave", GameTooltip_Hide)
	a:Hide()
	return a
end

-- Shows the arrows while the mouse is over the title (set by LayoutSections).
local function ShowArrows(h)
	local over = h.move and h:IsMouseOver(4, -2, 0, 0) or false
	h.up:SetShown(over and h.move.up)
	h.down:SetShown(over and h.move.down)
end

-- A section's title: its name, how full it is, and a hairline to the right
-- edge. A Button, so the grouped All Items' titles take dropped items
-- (section.dropId, Categories.lua).
function Window:Header(i)
	local h = self.headers[i]
	if h then return h end
	h = CreateFrame("Button", nil, self.fbContent)
	h.text = h:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	h.text:SetPoint("TOPLEFT", 1, -3)
	h.text:SetJustifyH("LEFT")
	h.line = h:CreateTexture(nil, "ARTWORK")
	h.line:SetColorTexture(1, 0.82, 0, 0.22)
	h.line:SetHeight(1)
	h.line:SetPoint("LEFT", h.text, "RIGHT", 8, 0)
	-- (Nothing in it: a line saying so, a slot high.)
	h.hint = h:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	h.hint:SetPoint("LEFT", h, "TOPLEFT", 4, -SECTION_TITLE - SLOT / 2)
	h.fbWindow = self
	ns.Categories.SetupHeader(h)
	-- (Special bags: up/down arrows after the title, while hovered.)
	h.up = Arrow(h, ARROW_UP, -1, "Move up")
	h.up:SetPoint("LEFT", h.text, "RIGHT", 4, 0)
	h.down = Arrow(h, ARROW_DOWN, 1, "Move down")
	h.down:SetPoint("LEFT", h.up, "RIGHT", -2, 0)
	self.headers[i] = h
	return h
end

function Window:LayoutSections(sections, acquire)
	sections = self:OrderSections(sections)
	local m = self.metrics
	local cols = ns.db[self.opts.columnsKey]
	local SPACING = ns.db.slotSpacing or SPACING
	local left = m.left + (self.sidebarWidth or 0) -- where the slots start
	local content = self.fbContent

	-- Buttons that stay put aren't hidden and re-shown (that's slow for a
	-- whole bag's worth); only the ones no longer used are hidden at the end.
	local previous = self.shownButtons
	self.shownButtons = {}

	local gridWidth = cols * SLOT + (cols - 1) * SPACING
	local width = math.max(MIN_WIDTH, left + gridWidth + SCROLLBAR + m.right)
	local headerIndex = 0
	local anySlots = false
	local extras = {} -- addButtons shown

	-- Sections go on rows ("shelves"), in order: one fitting in what's left of
	-- a row goes beside the one before it (a few items each: side by side, not
	-- a row each). One with more items than a row holds gets the whole width.
	-- The last on each row has its title's line run to the right edge.
	local shelf -- { top, bottom, x (where the next could go), members = { {header, x, w}, ... } }
	local y = 0 -- (in the scroll area, from its top: where the next row goes)
	local function CloseShelf()
		if not shelf then return end
		for k, mem in ipairs(shelf.members) do
			local w = k == #shelf.members and (gridWidth - mem.x) or mem.w
			mem.header:SetWidth(w)
			local line = w - mem.header.text:GetStringWidth() - 10
			mem.header.line:SetShown(line > 4)
			mem.header.line:SetWidth(math.max(1, line))
		end
		y = shelf.bottom - SECTION_GAP
		shelf = nil
	end

	for _, section in ipairs(sections) do
		if section.numSlots > 0 or section.alwaysShow then
			anySlots = true
			local n = section.slots and #section.slots or section.numSlots
			if section.addButton then n = n + 1 end

			local header
			if section.title then
				headerIndex = headerIndex + 1
				header = self:Header(headerIndex)
				local text = section.title
				if section.extra then text = text .. "  |cffffffff" .. section.extra .. "|r" end
				local used = section.numSlots - section.numFree
				if section.countOnly then
					text = ("%s  |cff8c8c8c%d|r"):format(text, used)
				else
					text = ("%s  |cff8c8c8c%d/%d|r"):format(text, used, section.numSlots)
				end
				-- (An empty one that takes drops: just its title, saying so.)
				if section.dropId and n == 0 then text = text .. "   |cff5c5c5cdrop items here|r" end
				header.text:SetText(text)
				header.dropId = section.dropId
				header:EnableMouse(section.dropId ~= nil)
				header.move, header.moveKey = section.move, section.moveKey
				header:SetScript("OnUpdate", section.move and ShowArrows or nil)
				if not section.move then
					header.up:Hide()
					header.down:Hide()
				end
				header.hint:Hide()
				header:SetHeight(SECTION_TITLE)
				header:Show()
			end
			local compact = header and section.dropId and n == 0 -- (title only)
			local hint = n == 0 and not compact -- ("Nothing here", a slot high)

			-- How wide: its slots (one row, or the whole width if more), and
			-- room for its title.
			local full = n > cols or hint
			local span = full and cols or math.max(n, 1)
			local w = full and gridWidth or (span * SLOT + (span - 1) * SPACING)
			if header and not full then
				w = math.max(w, header.text:GetStringWidth() + 12 + (section.move and 2 * ARROW_SIZE or 0))
			end
			if w > gridWidth then full, w = true, gridWidth end

			-- Beside the last section, or on a new row.
			local x
			if shelf and not full and shelf.x + COLUMN_GAP + w <= gridWidth then
				x = shelf.x + COLUMN_GAP
			else
				CloseShelf()
				shelf = { top = y, bottom = y, x = 0, members = {} }
				x = 0
			end
			local top = shelf.top
			if header then
				header:ClearAllPoints()
				header:SetPoint("TOPLEFT", content, "TOPLEFT", x, top)
				shelf.members[#shelf.members + 1] = { header = header, x = x, w = w }
			end
			local slotsTop = header and (top - SECTION_TITLE) or top

			local tint = SECTION_TINT[section.key]
				or (section.plain and SECTION_TINT.main)
				or SECTION_TINT.default
			local index = 0
			local function Spot(b)
				local col = index % span
				local row = math.floor(index / span)
				-- (Placed only when that changed: this runs on every change to the bags.)
				local bx, by = x + col * (SLOT + SPACING), slotsTop - row * (SLOT + SPACING)
				if b.fbX ~= bx or b.fbY ~= by then
					b:ClearAllPoints()
					b:SetPoint("TOPLEFT", content, "TOPLEFT", bx, by)
					b.fbX, b.fbY = bx, by
				end
				index = index + 1
			end
			local function Place(bag, slot)
				local b = acquire(bag, slot, section)
				-- (An item dropped in this slot goes in this section's category.)
				b.fbDropId, b.fbWhere = section.dropId, self.catWhere
				Spot(b)
				if b.fbTint ~= tint then
					b:fbSetTint(tint[1], tint[2], tint[3])
					b.fbTint = tint
				end
				if not b:IsShown() then b:Show() end
				b:fbUpdate()
				self.shownButtons[b] = true
			end
			if section.slots then
				for _, s in ipairs(section.slots) do Place(s[1], s[2]) end
			else
				for _, entry in ipairs(section.bags) do
					for slot = 1, entry.numSlots do Place(entry.bag, slot) end
				end
			end
			if section.addButton then
				Spot(section.addButton)
				section.addButton:Show()
				extras[section.addButton] = true
			end

			local bottom
			if compact then
				bottom = slotsTop + SECTION_GAP / 2 -- (title only: tighter)
			elseif index == 0 then
				if header then
					header.hint:SetText("Nothing here. Drag items onto it in the list.")
					header.hint:Show()
					header:SetHeight(SECTION_TITLE + SLOT)
				end
				bottom = slotsTop - SLOT
			else
				bottom = slotsTop - math.ceil(index / span) * (SLOT + SPACING) + SPACING
			end
			shelf.bottom = math.min(shelf.bottom, bottom)
			shelf.x = full and gridWidth or (x + w)
		end
	end
	CloseShelf()
	y = y + SECTION_GAP -- (no gap after the last row)

	for b in pairs(previous) do
		if not self.shownButtons[b] then b:Hide() end
	end
	for j = headerIndex + 1, #self.headers do self.headers[j]:Hide() end
	for b in pairs(self.shownExtras or {}) do
		if not extras[b] then b:Hide() end
	end
	self.shownExtras = extras

	if not anySlots and self.messageText:IsShown() then
		self.messageText:SetWidth(width - m.left - m.right)
	end

	-- The scroll area: its rows option tall (room for a few titles too), or
	-- the sidebar's height if that's more.
	local rows = ns.db[self.opts.rowsKey] or 8
	local view = rows * (SLOT + SPACING) - SPACING + 2 * SECTION_TITLE
	view = math.max(view, self.sidebarHeight or 0)
	local contentHeight = math.max(1, -y)
	content:SetSize(gridWidth, contentHeight)
	local scroll = self.fbScroll
	scroll:ClearAllPoints()
	scroll:SetPoint("TOPLEFT", self, "TOPLEFT", left, -m.top)
	scroll:SetSize(gridWidth, view)
	local needed = contentHeight > view + 1
	if scroll.ScrollBar then scroll.ScrollBar:SetShown(needed) end
	if not needed then scroll:SetVerticalScroll(0) end
	-- The categories list runs the scroll area's full height.
	local sidebar = self.fbSidebar
	if sidebar and sidebar:IsShown() then sidebar:SetHeight(view) end

	local height = m.top + view + m.bottom + (self.footerText and FOOTER_HEIGHT or 0)
	local bar = self.bottomBar
	if bar and bar:IsShown() then
		height = height + bar:GetHeight() + SECTION_GAP
		width = math.max(width, m.left + m.right + bar:GetWidth())
	end
	self:SetSize(width, height)
end

-- Back to the top of the slots (a new list in them).
function Window:ScrollToTop()
	local scroll = self.fbScroll
	if not scroll then return end
	scroll.fbTarget = nil
	scroll:SetVerticalScroll(0)
end

-- Smooth wheel scrolling (option): each notch moves where the view is headed, and it
-- glides there (a driver frame's OnUpdate, only while it's moving).
local WHEEL_ROWS = 2   -- slot rows per notch
local GLIDE = 16       -- how fast it closes in (higher: snappier)

local function Glide(driver, elapsed)
	local scroll = driver:GetParent()
	local goal = scroll.fbTarget
	if goal then goal = math.min(goal, scroll:GetVerticalScrollRange()) end
	local now = scroll:GetVerticalScroll()
	if not goal or math.abs(goal - now) < 0.5 then
		if goal then scroll:SetVerticalScroll(goal) end
		scroll.fbTarget = nil
		driver:SetScript("OnUpdate", nil)
		return
	end
	scroll:SetVerticalScroll(now + (goal - now) * (1 - math.exp(-GLIDE * elapsed)))
end

local function SmoothWheel(scroll)
	local driver = CreateFrame("Frame", nil, scroll)
	scroll:SetScript("OnMouseWheel", function(self, delta)
		local range = self:GetVerticalScrollRange()
		if range <= 0 then return end
		local from = self.fbTarget or self:GetVerticalScroll()
		local to = math.max(0, math.min(range, from - delta * WHEEL_ROWS * (SLOT + (ns.db.slotSpacing or SPACING))))
		if ns.db.smoothScroll then
			self.fbTarget = to
			driver:SetScript("OnUpdate", Glide)
		else
			self.fbTarget = nil
			self:SetVerticalScroll(to)
		end
	end)
	-- Grabbing the scrollbar stops a glide.
	local bar = scroll.ScrollBar
	if bar then
		bar:HookScript("OnMouseDown", function() scroll.fbTarget = nil end)
		for _, b in ipairs({ bar.ScrollUpButton, bar.ScrollDownButton }) do
			if b then b:HookScript("OnClick", function() scroll.fbTarget = nil end) end
		end
	end
end

-- Lay the window out again (and time it, while /fbags profile runs).
function Window:Refresh()
	local started = ns.timings and debugprofilestop()
	self.opts.refresh(self)
	if started then ns.Timed("redraw " .. self.opts.key, started) end
end

-- Refresh of visible buttons (locks, cooldowns) without relayout.
function Window:UpdateButtons()
	if not self:IsShown() then return end
	-- A categories view (Categories.lua: fbByContent) puts slots where their
	-- items belong: mid-sort it'd show items in the wrong place, so it stays
	-- as it was till the sort is over, then is redone at once.
	if self.fbByContent and ns.IsSorting() then return end
	local started = ns.timings and debugprofilestop()
	for b in pairs(self.shownButtons) do b:fbUpdate() end
	if started then ns.Timed("slots " .. self.opts.key, started) end
end

-- The same, once on the next frame however many times it's asked for in this
-- one - for events that come in bursts (cooldowns, item info loading).
function Window:RequestButtonUpdate()
	if not self:IsShown() or self.buttonsPending then return end
	self.buttonsPending = true
	C_Timer.After(0, function()
		self.buttonsPending = false
		ns.SafeCall(self.UpdateButtons, self)
	end)
end

-- Just one slot's button, e.g. when that item is picked up or put down.
-- Sorting locks and unlocks every slot it touches, so this has to be cheap.
function Window:UpdateSlot(bag, slot)
	if not (bag and slot and self:IsShown() and self.fbLive) then return end
	-- (Mid-sort, every slot locks and unlocks again and again: the slots are
	-- redrawn together a few times a second instead - RequestRefresh.)
	if ns.IsSorting() then
		self:RequestRefresh()
		return
	end
	local key = bag .. ":" .. slot
	for _, k in ipairs({ key, "pin" .. key }) do -- (and its copy in the pinned row)
		local b = self.fbLive[k]
		if b and self.shownButtons[b] then b:fbUpdate() end
	end
end

-- Coalesce bursts of events into one layout pass. While a sort runs, the bags
-- change many times a second but their layout doesn't: then only the slots
-- are redrawn, less often, and the whole window once the sort is over.
function Window:RequestRefresh()
	self.dirty = true
	if not self:IsShown() or self.refreshPending then return end
	self.refreshPending = true
	C_Timer.After(ns.IsSorting() and 0.3 or 0.05, function()
		self.refreshPending = false
		if self:IsShown() and self.dirty then
			if ns.IsSorting() then
				ns.SafeCall(self.UpdateButtons, self) -- (still dirty: laid out after)
			else
				self.dirty = false
				ns.SafeCall(self.Refresh, self)
			end
		end
	end)
end

---------------------------------------------------------------------------
-- Constructor
--
-- opts: name, title, icon, key (for saved position), anchor ("TOPLEFT" or
-- "BOTTOMRIGHT"), defaultPosition {x, y}, columnsKey (db setting), footer
-- (bool), openSound, closeSound, refresh(window)
---------------------------------------------------------------------------
function ns.CreateWindow(opts)
	local f, metrics = CreateStyledFrame(opts.name)
	Mix(f, Window)
	f.opts = opts
	f.metrics = metrics
	f.tabs = {}
	f.headers = {}
	f.shownButtons = {}
	f.dirty = true

	f:Hide()
	f:SetFrameStrata("HIGH")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:SetSize(MIN_WIDTH, 200)

	SetWindowTitle(f, opts.title)
	if opts.icon then SetWindowPortrait(f, opts.icon) end
	f.CloseButton:SetScript("OnClick", function() f:Hide() end)

	-- Text on the left of the title bar, just right of the portrait. It lives on
	-- a child frame so it draws above the template's title bar art.
	local titleInfo = CreateFrame("Frame", nil, f)
	titleInfo:SetAllPoints(f)
	titleInfo:SetFrameLevel(f.CloseButton:GetFrameLevel())
	f.titleInfoText = titleInfo:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f.titleInfoText:SetJustifyH("LEFT")
	if f.TitleContainer then
		-- Modern templates: the title bar strip, so it's vertically centred.
		f.titleInfoText:SetPoint("LEFT", f.TitleContainer, "LEFT", 4, 0)
	else
		f.titleInfoText:SetPoint("LEFT", f, "TOPLEFT", metrics.titleInfoX, metrics.titleInfoY)
	end

	-- Right side of the title bar, just left of the close button.
	local titleRight = CreateFrame("Frame", nil, f)
	titleRight:SetFrameLevel(f.CloseButton:GetFrameLevel())
	titleRight:SetHeight(16)
	local TITLE_RIGHT_GAP = 8 -- space between the text and the close button
	titleRight:SetPoint("RIGHT", f.CloseButton, "LEFT", -TITLE_RIGHT_GAP, 0)
	titleRight.text = titleRight:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	titleRight.text:SetPoint("RIGHT")
	titleRight:Hide()
	f.titleRight = titleRight

	f.statusText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f.statusText:SetPoint("TOPLEFT", metrics.statusX, metrics.statusY)
	f.statusText:SetJustifyH("LEFT")

	-- The scroll area for the slots (LayoutSections).
	local scroll = CreateFrame("ScrollFrame", opts.name .. "Scroll", f, "UIPanelScrollFrameTemplate")
	scroll:SetSize(1, 1)
	scroll.scrollBarHideable = true -- (no bar while everything fits)
	if scroll.ScrollBar then scroll.ScrollBar.scrollStep = 2 * (SLOT + SPACING) end
	local content = CreateFrame("Frame", nil, scroll)
	content:SetSize(1, 1)
	scroll:SetScrollChild(content)
	SmoothWheel(scroll)
	f.fbScroll, f.fbContent = scroll, content

	f.messageText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.messageText:SetPoint("TOPLEFT", metrics.left + 2, -metrics.top)
	f.messageText:SetJustifyH("LEFT")
	f.messageText:Hide()

	if opts.footer then
		f.footerText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		f.footerText:SetPoint("BOTTOMRIGHT", -metrics.right - 2, metrics.bottom)
	end

	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(self)
		if not ns.db.locked then self:StartMoving() end
	end)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		self:SavePosition()
	end)

	f:HookScript("OnShow", function(self)
		self:ScrollToTop()
		self.dirty = false
		ns.SafeCall(self.Refresh, self)
		if opts.openSound then PlaySound(opts.openSound) end
	end)
	f:HookScript("OnHide", function()
		if opts.closeSound then PlaySound(opts.closeSound) end
	end)

	-- Escape closes the window.
	table.insert(UISpecialFrames, opts.name)
	table.insert(ns.windows, f)
	return f
end

function ns.ApplyWindowSettings()
	for _, w in ipairs(ns.windows) do
		w:SetScale(ns.db.scale)
		w:ApplyBackground()
		w:ApplyPosition()
		w:RequestRefresh()
	end
end

ns.On("PLAYER_LOGIN", function() ns.ApplyWindowSettings() end)
