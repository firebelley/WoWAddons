-- Options > AddOns > FireBags > Categories: turning categories on (bags,
-- bank), and editing them. The list on the left (General first and Junk
-- last, fixed); the selected category on the right: its name, where it shows,
-- and the item types that go in it.
--
-- Item types: each type is in one category at most - ticking it in one takes
-- it from another (the row says which). A class's subtypes go with it, unless
-- a subtype is put elsewhere or unticked on its own.
local _, ns = ...
local Cat = ns.Categories

local GENERAL, JUNK = Cat.GENERAL, Cat.JUNK
-- Item classes offered (vanilla's), in this order.
local CLASSES = { 0, 2, 4, 7, 5, 9, 12, 15, 6, 11, 1, 13 }
local ROW = 20
local LIST_WIDTH = 170
local MAX_CATEGORIES = 12

local function ClassName(c)
	local fn = (C_Item and C_Item.GetItemClassInfo) or GetItemClassInfo
	local ok, name = pcall(fn, c)
	return ok and type(name) == "string" and name ~= "" and name or nil
end

local function SubName(c, s)
	local fn = (C_Item and C_Item.GetItemSubClassInfo) or GetItemSubClassInfo
	local ok, name = pcall(fn, c, s)
	if not (ok and type(name) == "string" and name ~= "") then return nil end
	if name:lower():find("obsolete") then return nil end
	return name
end

-- { { class, name, subs = { { sub, name }, ... } }, ... } (once)
local types
local function Types()
	if types then return types end
	types = {}
	for _, c in ipairs(CLASSES) do
		local name = ClassName(c)
		if name then
			local subs = {}
			for s = 0, 30 do
				local sn = SubName(c, s)
				-- (A class with one subtype named like it has nothing to split.)
				if sn then table.insert(subs, { sub = s, name = sn }) end
			end
			if #subs == 1 then subs = {} end
			table.insert(types, { class = c, name = name, subs = subs })
		end
	end
	return types
end

---------------------------------------------------------------------------
-- Rules: who has a type
---------------------------------------------------------------------------
local function Rules() return ns.cats.categoryRules end

local function ClassOwner(c) return Rules()[tostring(c)] or GENERAL end

local function SubOwner(c, s)
	return Rules()[c .. ":" .. s] or Rules()[tostring(c)] or GENERAL
end

local function ToggleClass(sel, c)
	local rules, key = Rules(), tostring(c)
	if rules[key] == sel then
		rules[key] = nil
	else
		rules[key] = sel
		-- Its subtypes unticked here before come back with it.
		for k, v in pairs(rules) do
			if v == GENERAL and k:match("^" .. c .. ":") then rules[k] = nil end
		end
	end
	Cat.Changed()
end

local function ToggleSub(sel, c, s)
	local rules, key = Rules(), c .. ":" .. s
	local classHere = rules[tostring(c)] == sel
	if SubOwner(c, s) == sel then
		-- Untick: out of this category (to General, or wherever its class goes).
		rules[key] = classHere and GENERAL or nil
	else
		rules[key] = (not classHere) and sel or nil
	end
	Cat.Changed()
end

local function DraggedCount(id)
	local n = 0
	for _, v in pairs(ns.cats.categoryItems) do
		if v == id then n = n + 1 end
	end
	return n + ns.Marks.PiecesIn(id)
end

local function ClearDragged(id)
	local items = ns.cats.categoryItems
	for k, v in pairs(items) do
		if v == id then items[k] = nil end
	end
	ns.Marks.PiecesIn(id, true)
	Cat.Changed()
end

---------------------------------------------------------------------------
-- The page
---------------------------------------------------------------------------
local function Build(parent)
	local panel = CreateFrame("Frame")
	panel:Hide()
	local selected = GENERAL
	local expanded = {} -- [class] = true
	local Redraw -- (below)

	local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 16, -16)
	title:SetText("Categories")

	local function Checkbox(text, tip, x, y, get, set)
		local cb = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
		cb:SetSize(26, 26)
		cb:SetPoint("TOPLEFT", x, y)
		local label = cb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		label:SetPoint("LEFT", cb, "RIGHT", 4, 1)
		label:SetText(text)
		cb:SetHitRectInsets(0, -(label:GetStringWidth() + 8), 0, 0)
		cb:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
		cb:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(text, 1, 1, 1)
			GameTooltip:AddLine(tip, nil, nil, nil, true)
			GameTooltip:Show()
		end)
		cb:SetScript("OnLeave", GameTooltip_Hide)
		cb.fbGet = get
		return cb
	end

	local function SetMode(key)
		return function(on)
			ns.cats[key] = on
			Cat.Changed()
		end
	end
	local bagsBox = Checkbox("Categories list in your bags",
		"A list on the left of the bag window: click a category to see only its items.", 16, -46,
		function() return ns.cats.categoriesBags end, SetMode("categoriesBags"))
	local bankBox = Checkbox("Categories list in your bank",
		"The same, in the bank window.", 16, -72,
		function() return ns.cats.categoriesBank end, SetMode("categoriesBank"))
	local groupBox = Checkbox("Group All Items by category",
		"All Items shows each category in its own section, with empty slots under General.", 300, -46,
		function() return ns.cats.categoryGroups end, SetMode("categoryGroups"))
	local freeBox = Checkbox("Collapse free slots",
		"In grouped All Items, General's empty slots are one tile showing how many.", 300, -72,
		function() return ns.cats.collapseFree end, SetMode("collapseFree"))

	local hint = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	hint:SetPoint("TOPLEFT", 20, -104)
	hint:SetText("Drag an item onto a category in the list to put it there.")

	-------------------------------------------------------------------------
	-- Left: the list
	-------------------------------------------------------------------------
	local TOP = -128
	local listBg = CreateFrame("Frame", nil, panel, "BackdropTemplate")
	listBg:SetPoint("TOPLEFT", 16, TOP)
	listBg:SetSize(LIST_WIDTH, (MAX_CATEGORIES + 2) * ROW + 10)
	listBg:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 12,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	listBg:SetBackdropColor(0, 0, 0, 0.5)
	listBg:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)

	local listRows = {}
	local function ListRow(i)
		local r = listRows[i]
		if r then return r end
		r = CreateFrame("Button", nil, listBg)
		r:SetSize(LIST_WIDTH - 10, ROW)
		r:SetPoint("TOPLEFT", 5, -5 - (i - 1) * ROW)
		r.text = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		r.text:SetPoint("LEFT", 6, 0)
		r.text:SetPoint("RIGHT", -4, 0)
		r.text:SetJustifyH("LEFT")
		local hl = r:CreateTexture(nil, "HIGHLIGHT")
		hl:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		hl:SetBlendMode("ADD")
		hl:SetAllPoints()
		r.sel = r:CreateTexture(nil, "BACKGROUND")
		r.sel:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		r.sel:SetVertexColor(1, 0.8, 0.2, 0.6)
		r.sel:SetBlendMode("ADD")
		r.sel:SetAllPoints()
		r:SetScript("OnClick", function(self)
			selected = self.id
			Redraw()
		end)
		listRows[i] = r
		return r
	end

	local function Button(text, w, onClick)
		local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
		b:SetSize(w, 22)
		b:SetText(text)
		b:SetScript("OnClick", function() ns.SafeCall(onClick) end)
		return b
	end

	local nameBox -- (right side)
	local addButton = Button("Add", 80, function()
		if #ns.cats.categories >= MAX_CATEGORIES then return end
		local id = "c" .. ns.cats.nextCategory
		ns.cats.nextCategory = ns.cats.nextCategory + 1
		table.insert(ns.cats.categories, { id = id, name = "New Category", bags = true, bank = true })
		selected = id
		Cat.Changed()
		Redraw()
		nameBox:SetFocus()
		nameBox:HighlightText()
	end)
	addButton:SetPoint("TOPLEFT", listBg, "BOTTOMLEFT", 0, -6)

	-- Delete asks again on the button itself ("Sure?") for a few seconds.
	local deleteArmed
	local deleteButton
	deleteButton = Button("Delete", 80, function()
		local c, i = Cat.Find(selected)
		if not c then return end
		if deleteArmed ~= selected then
			deleteArmed = selected
			deleteButton:SetText("Sure?")
			C_Timer.After(3, function()
				deleteArmed = nil
				deleteButton:SetText("Delete")
			end)
			return
		end
		deleteArmed = nil
		deleteButton:SetText("Delete")
		table.remove(ns.cats.categories, i)
		for k, v in pairs(ns.cats.categoryRules) do
			if v == c.id then ns.cats.categoryRules[k] = nil end
		end
		for k, v in pairs(ns.cats.categoryItems) do
			if v == c.id then ns.cats.categoryItems[k] = nil end
		end
		ns.Marks.PiecesIn(c.id, true)
		selected = GENERAL
		Cat.Changed()
		Redraw()
	end)
	deleteButton:SetPoint("LEFT", addButton, "RIGHT", 10, 0)

	local function Move(delta)
		local list = ns.cats.categories
		local _, i = Cat.Find(selected)
		if not i then return end
		local j = i + delta
		if j < 1 or j > #list then return end
		list[i], list[j] = list[j], list[i]
		Cat.Changed()
		Redraw()
	end
	local upButton = Button("Up", 80, function() Move(-1) end)
	upButton:SetPoint("TOPLEFT", addButton, "BOTTOMLEFT", 0, -4)
	local downButton = Button("Down", 80, function() Move(1) end)
	downButton:SetPoint("LEFT", upButton, "RIGHT", 10, 0)

	-------------------------------------------------------------------------
	-- Right: the selected category
	-------------------------------------------------------------------------
	local right = CreateFrame("Frame", nil, panel)
	right:SetPoint("TOPLEFT", listBg, "TOPRIGHT", 16, 0)
	right:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -16, 16)

	local heading = right:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	heading:SetPoint("TOPLEFT", 0, -2)

	nameBox = CreateFrame("EditBox", nil, right, "InputBoxTemplate")
	nameBox:SetSize(200, 20)
	nameBox:SetPoint("TOPLEFT", 6, -2)
	nameBox:SetAutoFocus(false)
	nameBox:SetMaxLetters(24)
	local function SaveName(self)
		local c = Cat.Find(selected)
		local text = strtrim(self:GetText() or "")
		if c and text ~= "" and text ~= c.name then
			c.name = text
			Cat.Changed()
		end
		self:ClearFocus()
		Redraw()
	end
	nameBox:SetScript("OnEnterPressed", SaveName)
	nameBox:SetScript("OnEditFocusLost", SaveName)
	nameBox:SetScript("OnEscapePressed", function(self)
		self:ClearFocus()
		Redraw()
	end)

	local about = right:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	about:SetPoint("TOPLEFT", 0, -28)
	about:SetPoint("RIGHT", 0, 0)
	about:SetJustifyH("LEFT")

	local function WhereBox(key, text, x)
		local cb = CreateFrame("CheckButton", nil, right, "UICheckButtonTemplate")
		cb:SetSize(24, 24)
		cb:SetPoint("TOPLEFT", x, -26)
		local label = cb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		label:SetPoint("LEFT", cb, "RIGHT", 2, 1)
		label:SetText(text)
		cb:SetHitRectInsets(0, -(label:GetStringWidth() + 8), 0, 0)
		cb:SetScript("OnClick", function(self)
			local c = Cat.Find(selected)
			if c then
				c[key] = self:GetChecked() and true or false
				Cat.Changed()
			end
		end)
		return cb
	end
	local showLabel = right:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	showLabel:SetPoint("TOPLEFT", 0, -31)
	showLabel:SetText("Show in:")
	local bagsWhere = WhereBox("bags", "Bags", 60)
	local bankWhere = WhereBox("bank", "Bank", 130)
	local alwaysBox = WhereBox("always", "Always show", 210)
	alwaysBox:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Always show", 1, 1, 1)
		GameTooltip:AddLine("Shown in grouped All Items even when empty.", nil, nil, nil, true)
		GameTooltip:Show()
	end)
	alwaysBox:SetScript("OnLeave", GameTooltip_Hide)

	local typesLabel = right:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	typesLabel:SetPoint("TOPLEFT", 0, -60)
	typesLabel:SetText("Item types")

	local scroll = CreateFrame("ScrollFrame", nil, right, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 0, -78)
	scroll:SetPoint("BOTTOMRIGHT", -24, 40)
	local content = CreateFrame("Frame", nil, scroll)
	content:SetSize(1, 1)
	scroll:SetScrollChild(content)
	scroll:SetScript("OnSizeChanged", function(self, w) content:SetWidth(w) end)

	local dragged = right:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	dragged:SetPoint("BOTTOMLEFT", 0, 12)
	local clearButton = Button("Clear", 70, function()
		ClearDragged(selected)
		Redraw()
	end)
	clearButton:SetParent(right)
	clearButton:SetPoint("LEFT", dragged, "RIGHT", 10, 0)

	local typeRows = {}
	local function TypeRow(i)
		local r = typeRows[i]
		if r then return r end
		r = CreateFrame("Frame", nil, content)
		r:SetHeight(ROW)
		r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW)
		r:SetPoint("RIGHT", content, "RIGHT")
		r.expand = CreateFrame("Button", nil, r)
		r.expand:SetSize(14, 14)
		r.expand:SetPoint("LEFT", 2, 0)
		r.expand:SetScript("OnClick", function(self)
			local c = self:GetParent().class
			expanded[c] = not expanded[c] or nil
			Redraw()
		end)
		r.check = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
		r.check:SetSize(22, 22)
		r.check:SetScript("OnClick", function(self)
			local row = self:GetParent()
			if row.sub then ToggleSub(selected, row.class, row.sub) else ToggleClass(selected, row.class) end
			Redraw()
		end)
		r.text = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		r.text:SetPoint("LEFT", r.check, "RIGHT", 2, 1)
		r.owner = r:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		r.owner:SetPoint("RIGHT", -4, 0)
		typeRows[i] = r
		return r
	end

	local function OwnerText(owner)
		if owner == GENERAL or owner == selected then return "" end
		return "in " .. Cat.Name(owner)
	end

	local function DrawTypes()
		local n = 0
		for _, t in ipairs(Types()) do
			-- (Open by itself when some of its subtypes are here but not all of it.)
			local open = expanded[t.class]
			if open == nil and ClassOwner(t.class) ~= selected then
				for _, s in ipairs(t.subs) do
					if SubOwner(t.class, s.sub) == selected then open = true break end
				end
			end
			n = n + 1
			local r = TypeRow(n)
			r.class, r.sub = t.class, nil
			r.check:SetPoint("LEFT", 18, 0)
			r.check:SetChecked(ClassOwner(t.class) == selected)
			r.text:SetText(t.name)
			r.owner:SetText(OwnerText(ClassOwner(t.class)))
			if #t.subs > 0 then
				local tex = open and "Interface\\Buttons\\UI-MinusButton-Up" or "Interface\\Buttons\\UI-PlusButton-Up"
				r.expand:SetNormalTexture(tex)
				r.expand:Show()
			else
				r.expand:Hide()
			end
			r:Show()
			if open then
				for _, s in ipairs(t.subs) do
					n = n + 1
					local sr = TypeRow(n)
					sr.class, sr.sub = t.class, s.sub
					sr.expand:Hide()
					sr.check:SetPoint("LEFT", 40, 0)
					local owner = SubOwner(t.class, s.sub)
					sr.check:SetChecked(owner == selected)
					sr.text:SetText(s.name)
					sr.owner:SetText(OwnerText(owner))
					sr:Show()
				end
			end
		end
		for i = n + 1, #typeRows do typeRows[i]:Hide() end
		content:SetHeight(math.max(1, n * ROW))
	end

	function Redraw()
		bagsBox:SetChecked(ns.cats.categoriesBags and true or false)
		bankBox:SetChecked(ns.cats.categoriesBank and true or false)
		groupBox:SetChecked(ns.cats.categoryGroups and true or false)
		freeBox:SetChecked(ns.cats.collapseFree and true or false)

		-- The list: General, yours, Junk.
		local ids = { GENERAL }
		for _, c in ipairs(ns.cats.categories) do table.insert(ids, c.id) end
		table.insert(ids, JUNK)
		for i, id in ipairs(ids) do
			local r = ListRow(i)
			r.id = id
			local fixed = id == GENERAL or id == JUNK
			r.text:SetText(fixed and ("|cffaaaaaa" .. Cat.Name(id) .. "|r") or Cat.Name(id))
			r.sel:SetShown(id == selected)
			r:Show()
		end
		for i = #ids + 1, #listRows do listRows[i]:Hide() end

		local c, index = Cat.Find(selected)
		addButton:SetEnabled(#ns.cats.categories < MAX_CATEGORIES)
		deleteButton:SetEnabled(c ~= nil)
		upButton:SetEnabled(index ~= nil and index > 1)
		downButton:SetEnabled(index ~= nil and index < #ns.cats.categories)

		local own = c ~= nil
		nameBox:SetShown(own)
		heading:SetShown(not own)
		showLabel:SetShown(own)
		bagsWhere:SetShown(own)
		bankWhere:SetShown(own)
		alwaysBox:SetShown(own)
		typesLabel:SetShown(own)
		scroll:SetShown(own)
		about:SetShown(not own)
		if own then
			if not nameBox:HasFocus() then nameBox:SetText(c.name) end
			bagsWhere:SetChecked(c.bags and true or false)
			bankWhere:SetChecked(c.bank and true or false)
			alwaysBox:SetChecked(c.always and true or false)
			DrawTypes()
		else
			heading:SetText(Cat.Name(selected))
			about:SetText(selected == GENERAL
				and "Everything that isn't in another category. Drag an item onto All Items to put it back here."
				or "Grey items, and items you mark as junk (Alt-right-click). Sold at vendors with your junk.")
		end

		local count = selected ~= JUNK and DraggedCount(selected) or 0
		dragged:SetShown(count > 0)
		clearButton:SetShown(count > 0)
		dragged:SetText(("Items you dragged here: %d"):format(count))
	end

	panel:SetScript("OnShow", function() ns.SafeCall(Redraw) end)

	local sub = Settings.RegisterCanvasLayoutSubcategory(parent, panel, "Categories")
	return sub
end

-- Called by Options.lua with its category, once that's registered.
function ns.BuildCategoryOptions(parent)
	if not (Settings and Settings.RegisterCanvasLayoutSubcategory) then return end
	ns.categoryOptions = Build(parent)
end
