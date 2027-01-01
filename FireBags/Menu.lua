-- The gear button by the bag window's search box (and on the bank window): a
-- small menu of the settings people change most, and links to the rest. In
-- the game's own look: a dropdown list's dark dialog box, checkboxes, gold
-- section titles, the quest log's highlight.
local _, ns = ...
local API = ns.API

local Menu = {}
ns.Menu = Menu

local WIDTH = 230
local ROW = 18
local HEAD = 18
local INSET = 15 -- inside the dialog border

local function RefreshInventory() ns.inventory:RequestRefresh() end
local function CategoriesChanged() ns.Categories.Changed() end
local function AnyCategories() return ns.cats.categoriesBags or ns.cats.categoriesBank end

-- Where an entry's setting is saved: own = with this character's categories.
local function StoreOf(entry) return entry.own and ns.cats or ns.db end

-- What's in it, top to bottom. key: the setting (StoreOf); on: after it
-- changes; enabled: greyed out when it returns false.
local ENTRIES = {
	{ head = "Bags" },
	{ key = "sortOnOpen", label = "Sort when opened" },
	{ key = "newItemGlow", label = "New items glow", on = RefreshInventory },
	{ key = "redUnusable", label = "Unusable items in red", on = function() FireBags.UpdateButtons() end },
	{ key = "autoSellJunk", label = "Sell junk at vendors" },
	{ key = "showKeyring", label = "Show the keyring", on = RefreshInventory },
	{ head = "Categories" },
	{ key = "categoriesBags", own = true, label = "List in bags", on = CategoriesChanged },
	{ key = "categoriesBank", own = true, label = "List in bank", on = CategoriesChanged },
	{ key = "categoryGroups", own = true, label = "Group All Items by category", on = CategoriesChanged, enabled = AnyCategories,
		tip = "All Items shows each category in its own section." },
	{ key = "collapseFree", own = true, label = "Collapse free slots", on = CategoriesChanged,
		enabled = function() return AnyCategories() and ns.cats.categoryGroups end,
		tip = "In grouped All Items, General's empty slots are one tile showing how many.",
		needs = "Turn on Group All Items by category first." },
	{ head = "Windows" },
	{ key = "locked", label = "Lock positions" },
	{ key = "smoothScroll", label = "Smooth scrolling" },
	{ key = "tooltipCounts", label = "Bag and bank counts in tooltips" },
}

local LINKS = {
	{ label = "Edit categories...", run = function()
		local sub = ns.categoryOptions
		local id = sub and (sub.GetID and sub:GetID() or sub.ID)
		if id then pcall(Settings.OpenToCategory, id) else ns.Options.Open() end
	end },
	{ label = "All options...", run = function() ns.Options.Open() end },
}

---------------------------------------------------------------------------
-- The menu (one, moved to whichever window's gear opened it)
---------------------------------------------------------------------------
local menu, rows

local function Highlight(r)
	local hl = r:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()
end

local function Update()
	for _, r in ipairs(rows) do
		local on = StoreOf(r.entry)[r.entry.key] and true or false
		local enabled = not r.entry.enabled or r.entry.enabled()
		r.check:SetShown(on)
		r:SetEnabled(enabled)
		r.box:SetDesaturated(not enabled)
		r.check:SetDesaturated(not enabled)
		if enabled then r.text:SetTextColor(1, 1, 1) else r.text:SetTextColor(0.5, 0.5, 0.5) end
	end
end

local function CheckRow(entry, y)
	local r = CreateFrame("Button", nil, menu)
	r:SetPoint("TOPLEFT", INSET - 4, y)
	r:SetPoint("TOPRIGHT", -INSET + 4, y)
	r:SetHeight(ROW)
	r.entry = entry
	Highlight(r)

	-- The game's checkbox, small.
	r.box = r:CreateTexture(nil, "ARTWORK")
	r.box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
	r.box:SetSize(18, 18)
	r.box:SetPoint("LEFT", 2, 0)
	r.check = r:CreateTexture(nil, "OVERLAY")
	r.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
	r.check:SetAllPoints(r.box)

	r.text = r:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	r.text:SetPoint("LEFT", r.box, "RIGHT", 4, 0)
	r.text:SetPoint("RIGHT", -2, 0)
	r.text:SetJustifyH("LEFT")
	r.text:SetText(entry.label)

	r:SetScript("OnClick", function()
		local store = StoreOf(entry)
		store[entry.key] = not store[entry.key]
		PlaySound(store[entry.key] and (SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or 856)
			or (SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF or 857))
		if entry.on then ns.SafeCall(entry.on) end
		Update()
	end)
	if entry.tip then
		r:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(entry.label, 1, 1, 1)
			GameTooltip:AddLine(entry.tip, nil, nil, nil, true)
			if entry.enabled and not entry.enabled() then
				GameTooltip:AddLine(entry.needs or "Turn on a categories list first.", 1, 0.3, 0.3, true)
			end
			GameTooltip:Show()
		end)
		r:SetScript("OnLeave", GameTooltip_Hide)
		if r.SetMotionScriptsWhileDisabled then r:SetMotionScriptsWhileDisabled(true) end
	end
	rows[#rows + 1] = r
end

local function Heading(text, y)
	local fs = menu:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	fs:SetPoint("TOPLEFT", INSET, y - 4)
	fs:SetText(text)
end

local function LinkRow(link, y)
	local r = CreateFrame("Button", nil, menu)
	r:SetPoint("TOPLEFT", INSET - 4, y)
	r:SetPoint("TOPRIGHT", -INSET + 4, y)
	r:SetHeight(ROW)
	Highlight(r)
	local text = r:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	text:SetPoint("LEFT", 4, 0)
	text:SetText(link.label)
	r:SetScript("OnClick", function()
		PlaySound(SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION or 857)
		menu:Hide()
		ns.SafeCall(link.run)
	end)
end

local function Build()
	local ok, f = pcall(CreateFrame, "Frame", "FireBagsMenu", UIParent, "BackdropTemplate")
	menu = ok and f or CreateFrame("Frame", "FireBagsMenu", UIParent)
	menu:SetFrameStrata("FULLSCREEN_DIALOG")
	menu:SetToplevel(true)
	menu:EnableMouse(true)
	menu:SetClampedToScreen(true)
	menu:Hide()
	if menu.SetBackdrop then
		-- A dropdown list's box.
		menu:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 32,
			insets = { left = 11, right = 12, top = 12, bottom = 11 },
		})
	end
	rows = {}

	local y = -INSET + 2
	for i, e in ipairs(ENTRIES) do
		if e.head then
			if i > 1 then y = y - 6 end
			Heading(e.head, y)
			y = y - HEAD
		else
			CheckRow(e, y)
			y = y - ROW
		end
	end
	y = y - 8
	for _, link in ipairs(LINKS) do
		LinkRow(link, y)
		y = y - ROW
	end
	menu:SetSize(WIDTH, -y + INSET - 2)

	-- A click anywhere else closes it.
	ns.On("GLOBAL_MOUSE_DOWN", function()
		if menu:IsShown() and not menu:IsMouseOver() and not (menu.owner and menu.owner:IsMouseOver()) then
			menu:Hide()
		end
	end)
	menu:SetScript("OnHide", function()
		if menu.owner then menu.owner:SetActive(false) end
	end)
end

local function Toggle(gear)
	if not menu then Build() end
	if menu:IsShown() and menu.owner == gear then
		menu:Hide()
		return
	end
	menu:Hide()
	menu.owner = gear
	-- (The window's size option scales it too.)
	menu:SetScale(gear:GetEffectiveScale() / UIParent:GetEffectiveScale())
	menu:ClearAllPoints()
	menu:SetPoint("TOPRIGHT", gear, "BOTTOMRIGHT", 6, -2)
	Update()
	menu:Show()
	gear:SetActive(true)
end

---------------------------------------------------------------------------
-- The gear button: an action button's look, small - the gear icon in the
-- square slot frame, pressed in while its menu is open.
---------------------------------------------------------------------------
local SIZE = 20

function Menu.AddGear(window)
	local gear = CreateFrame("Button", nil, window)
	gear:SetSize(SIZE, SIZE)
	local icon = gear:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints()
	icon:SetTexture("Interface\\Icons\\INV_Misc_Gear_01")
	icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	-- (The frame art is 64px around a 36px button.)
	local frame = gear:CreateTexture(nil, "OVERLAY")
	frame:SetTexture("Interface\\Buttons\\UI-Quickslot2")
	frame:SetSize(SIZE * 64 / 36, SIZE * 64 / 36)
	frame:SetPoint("CENTER")
	local pushed = gear:CreateTexture(nil, "OVERLAY", nil, 1)
	pushed:SetTexture("Interface\\Buttons\\UI-Quickslot-Depress")
	pushed:SetAllPoints()
	pushed:Hide()
	local hl = gear:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()

	function gear:SetActive(on)
		self.active = on
		pushed:SetShown(on)
	end
	gear:SetScript("OnMouseDown", function() pushed:Show() end)
	gear:SetScript("OnMouseUp", function(self) pushed:SetShown(self.active or false) end)
	gear:SetScript("OnClick", function(self)
		PlaySound(SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION or 857)
		Toggle(self)
	end)
	gear:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("Settings")
		GameTooltip:Show()
	end)
	gear:SetScript("OnLeave", GameTooltip_Hide)
	window:HookScript("OnHide", function()
		if menu and menu.owner == gear then menu:Hide() end
	end)
	window.gearButton = gear
	return gear
end
