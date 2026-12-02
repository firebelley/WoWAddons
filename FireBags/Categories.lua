-- Categories (option, off by default; bags and bank each): a sidebar on the
-- window's left -
--   All Items:  your bags as they are, with pinned items in a row on top too
--   Pinned:     items you pinned (Marks.lua)
--   Recent:     new items (bags only)
--   yours:      by item type (Options > FireBags > Categories), or dragged in
--   Junk:       grey items and items marked as junk (Marks.lua)
-- Clicking one shows only its items, packed together. Dropping an item on
-- one puts it there; on All Items, takes it out of everything (unpinned, not
-- junk, in no category). Items in no category are "General" (not listed).
--
-- While the mouse is over the window or an item is on the cursor, a list
-- keeps the slots it showed (an item used up or moved doesn't make the rest
-- jump under the cursor); it's redone once both are done.
--
-- Saved (all characters): db.categories = { { id, name, bags, bank }, ... }
-- in order; db.categoryRules["<class>"] / ["<class>:<subclass>"] = id (or
-- "general"); db.categoryItems[itemID] = id (or "general"), from dragging.
-- Gear (weapons, armor) is dragged in by the piece, not every copy of it
-- (Marks.lua, per character).
local _, ns = ...
local API = ns.API

local Cat = {}
ns.Categories = Cat

local GENERAL, JUNK = "general", "junk"
Cat.GENERAL, Cat.JUNK = GENERAL, JUNK

local issecret = issecretvalue or function() return false end

function Cat.Init(db)
	if not db.categories then
		db.categories = { { id = "reagents", name = "Reagents", bags = true, bank = true } }
		db.categoryRules = { ["7"] = "reagents", ["5"] = "reagents" } -- Trade Goods, Reagent
	end
	db.categoryRules = db.categoryRules or {}
	db.categoryItems = db.categoryItems or {}
	db.nextCategory = db.nextCategory or 1
end

-- where: "bags" or "bank"
function Cat.Enabled(where)
	return ns.db and ns.db[where == "bank" and "categoriesBank" or "categoriesBags"] or false
end

function Cat.Find(id)
	for i, c in ipairs(ns.db.categories) do
		if c.id == id then return c, i end
	end
end

function Cat.Name(id)
	if id == GENERAL then return "General" end
	if id == JUNK then return "Junk" end
	local c = Cat.Find(id)
	return c and c.name or "?"
end

---------------------------------------------------------------------------
-- Which category an item goes in
---------------------------------------------------------------------------
local ruleCache = {} -- [itemID] = category id from the type rules

-- By item type only (not what was dragged): the subclass's rule, else the class's.
function Cat.RuleOf(itemID)
	local id = ruleCache[itemID]
	if id then return id end
	local classID, subClassID = select(6, API.GetItemInfoInstant(itemID))
	if classID then
		local rules = ns.db.categoryRules
		id = rules[classID .. ":" .. (subClassID or 0)] or rules[tostring(classID)]
	end
	id = id or GENERAL
	ruleCache[itemID] = id
	return id
end

-- The category (id) an item shows in, in that window; General if its
-- category isn't shown there. (Junk is up to the caller.) bag, slot, cached:
-- where it is (as Marks.IsPinned), for a piece dragged in on its own.
function Cat.Of(itemID, where, bag, slot, cached)
	if not itemID then return GENERAL end
	local id = ns.Marks.PieceCategory(itemID, bag, slot, cached)
		or ns.db.categoryItems[itemID] or Cat.RuleOf(itemID)
	if id == GENERAL then return GENERAL end
	local c = Cat.Find(id)
	if not (c and c[where]) then return GENERAL end
	return id
end

-- After any change to the categories: redo the views now (even under the mouse).
function Cat.Changed()
	wipe(ruleCache)
	for _, w in ipairs(ns.windows or {}) do
		Cat.Release(w)
		w:RequestRefresh()
	end
end

-- Forget what a window showed (its lists are made afresh next time).
function Cat.Release(window)
	window.fbViewKeys, window.fbPinKeys = nil, nil
end

---------------------------------------------------------------------------
-- What's in a slot: itemID (false: something that can't be read now), is it
-- junk, its icon, is it new. Nothing for an empty slot.
---------------------------------------------------------------------------
function Cat.LiveItem(bag, slot)
	local info = API.GetSlotInfo(bag, slot)
	if not info then return nil end
	local id = info.itemID
	if issecret(id) or issecret(info.quality) then return false end
	local junk = (info.quality == 0 or ns.Marks.IsForSale(id, bag, slot)) and not info.hasNoValue
	return id, junk, info.iconFileID, ns.NewItems.IsNew(bag, slot)
end

---------------------------------------------------------------------------
-- The view
---------------------------------------------------------------------------
local ALL, PINNED, RECENT = "all", "pinned", "recent"
Cat.ALL, Cat.PINNED, Cat.RECENT = ALL, PINNED, RECENT

local SIDEBAR_WIDTH = 150
local SIDEBAR_COLLAPSED = 20
local ROW = 22
local HEADER = 20

local function EntryName(id)
	if id == ALL then return "All Items" end
	if id == PINNED then return "Pinned" end
	if id == RECENT then return "Recent" end
	return Cat.Name(id)
end

-- A list that keeps the slots it showed while held, new ones after them.
local function Keep(list, previous, hold)
	if not (hold and previous) then return list end
	local kept, seen = {}, {}
	for _, key in ipairs(previous) do
		local bag, slot = key:match("^(-?%d+):(%d+)$")
		kept[#kept + 1] = { tonumber(bag), tonumber(slot) }
		seen[key] = true
	end
	for _, s in ipairs(list) do
		local key = s[1] .. ":" .. s[2]
		if not seen[key] then kept[#kept + 1] = s end
	end
	return kept
end

local function Keys(list)
	local keys = {}
	for i, s in ipairs(list) do keys[i] = s[1] .. ":" .. s[2] end
	return keys
end

-- Redo the view once the mouse has left the window and the cursor is empty.
local function WatchRelease(window)
	if window.fbCatTicker then return end
	window.fbCatTicker = C_Timer.NewTicker(0.2, function(ticker)
		if window:IsShown() and (CursorHasItem() or window:IsMouseOver()) then return end
		ticker:Cancel()
		window.fbCatTicker = nil
		Cat.Release(window)
		if window:IsShown() then window:RequestRefresh() end
	end)
end

local UpdateSidebar, PinAddButton -- (below)

-- No list (off, or nothing to show yet).
function Cat.HideSidebar(window)
	if window.fbSidebar then window.fbSidebar:Hide() end
	window.sidebarWidth, window.sidebarHeight = 0, 0
end

-- For a window's refresh: what to show. sections: its bags (Bags.lua);
-- where: "bags" or "bank"; itemAt(bag, slot) as Cat.LiveItem; cached: a
-- bank snapshot.
function Cat.View(window, sections, where, itemAt, cached)
	if not Cat.Enabled(where) then
		Cat.HideSidebar(window)
		return sections
	end
	if not window.fbCatHooked then
		window.fbCatHooked = true
		window:HookScript("OnHide", function(self)
			self.fbFilter = nil
			Cat.Release(self)
		end)
	end

	local filter = window.fbFilter or ALL
	local counts, icons = {}, {}
	local matched, pins = {}, {}
	local Marks = ns.Marks
	for _, section in ipairs(sections) do
		for _, entry in ipairs(section.bags) do
			for slot = 1, entry.numSlots do
				local id, junk, icon, isNew = itemAt(entry.bag, slot)
				if id ~= nil then
					counts[ALL] = (counts[ALL] or 0) + 1
					if id then
						local pinned = Marks.IsPinned(id, entry.bag, slot, cached)
						if pinned then
							counts[PINNED] = (counts[PINNED] or 0) + 1
							pins[#pins + 1] = { entry.bag, slot }
						end
						if isNew then counts[RECENT] = (counts[RECENT] or 0) + 1 end
						local cat = junk and JUNK or Cat.Of(id, where, entry.bag, slot, cached)
						if cat ~= GENERAL then
							counts[cat] = (counts[cat] or 0) + 1
							icons[cat] = icons[cat] or icon
						end
						if filter == cat or (filter == PINNED and pinned) or (filter == RECENT and isNew) then
							matched[#matched + 1] = { entry.bag, slot }
						end
					end
				end
			end
		end
	end

	local hold = not ns.IsSorting() and (CursorHasItem() or window:IsMouseOver())
	local listed = UpdateSidebar(window, where, counts, icons, hold)
	if not listed[filter] then
		filter = ALL
		window.fbFilter = nil
	end
	if hold then WatchRelease(window) end

	if filter == ALL then
		window.fbViewKeys = nil
		pins = Keep(pins, window.fbPinKeys, hold)
		window.fbPinKeys = Keys(pins)
		if #pins == 0 then return sections end
		local result = { {
			key = "pinned", title = "Pinned", family = 0, plain = true, countOnly = true,
			slots = pins, numSlots = #pins, numFree = 0, tag = "pin", addButton = PinAddButton(window),
		} }
		local first = sections[1]
		if first and not first.title then first.title = where == "bank" and "Bank" or "Bags" end
		for _, s in ipairs(sections) do result[#result + 1] = s end
		return result
	end

	window.fbPinKeys = nil
	if window.fbViewFilter ~= filter then window.fbViewKeys = nil end
	matched = Keep(matched, window.fbViewKeys, hold)
	window.fbViewKeys, window.fbViewFilter = Keys(matched), filter
	return { {
		key = "filter", title = EntryName(filter), family = 0, plain = true, countOnly = true, alwaysShow = true,
		slots = matched, numSlots = #matched, numFree = 0,
	} }
end

---------------------------------------------------------------------------
-- Dropping an item on an entry
---------------------------------------------------------------------------
-- target: a category id, PINNED, JUNK, or ALL (out of everything).
function Cat.Put(itemID, target, link, bag, slot)
	if target == RECENT then return end
	local Marks = ns.Marks
	if target == PINNED then
		Marks.SetPinned(itemID, bag, slot, true)
		Cat.Changed()
		return
	end
	local quality = select(3, API.GetItemInfo(itemID))
	if target == JUNK then
		if quality ~= 0 and not Marks.IsForSale(itemID, bag, slot) then
			Marks.ToggleSell(itemID, link, bag, slot)
		end
		Cat.Changed()
		return
	end
	if quality == 0 and target ~= ALL then
		UIErrorsFrame:AddMessage("Grey items are always junk.", 1, 0.1, 0.1)
		return
	end
	if quality ~= 0 and Marks.IsForSale(itemID, bag, slot) then Marks.ToggleSell(itemID, link, bag, slot) end
	if target == ALL then
		if Marks.IsPinned(itemID, bag, slot) then Marks.SetPinned(itemID, bag, slot, false) end
		target = GENERAL
	end
	local items = ns.db.categoryItems
	local own = Cat.RuleOf(itemID) ~= target and target or nil
	if Marks.IsGear(itemID) then
		items[itemID] = nil
		Marks.SetPieceCategory(itemID, bag, slot, own)
	else
		items[itemID] = own
	end
	Cat.Changed()
end

-- The item on the cursor, put there; it goes back to its slot.
function Cat.Drop(target)
	local kind, itemID, link = GetCursorInfo()
	if kind ~= "item" or not itemID then return false end
	local bag, slot
	local loc = C_Cursor and C_Cursor.GetCursorItem and C_Cursor.GetCursorItem()
	if loc and loc.IsBagAndSlot and loc:IsBagAndSlot() then bag, slot = loc:GetBagAndSlot() end
	ClearCursor()
	Cat.Put(itemID, target, link, bag, slot)
	return true
end

---------------------------------------------------------------------------
-- The sidebar
---------------------------------------------------------------------------
local ICONS = {
	[ALL] = "Interface\\Icons\\INV_Misc_Bag_08",
	[PINNED] = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_1",
	[RECENT] = "Interface\\Icons\\INV_Misc_PocketWatch_01",
	[JUNK] = "Interface\\AddOns\\FireBags\\Junk",
}
local DEFAULT_ICON = "Interface\\Icons\\INV_Misc_Bag_10"

local HELP = {
	[ALL] = "Drag an item here to unpin it and take it out of its category.",
	[PINNED] = "Drag an item here to pin it.",
	[JUNK] = "Drag an item here to mark it as junk.",
}

local function DropTip(id)
	if id == ALL then return "Take out of its category" end
	if id == PINNED then return "Pin" end
	if id == JUNK then return "Mark as junk" end
	return "Put in " .. EntryName(id)
end

local function Collapsed(where)
	local t = ns.db.sidebarCollapsed
	return t and t[where] or false
end

local function SetCollapsed(window, on)
	ns.db.sidebarCollapsed = ns.db.sidebarCollapsed or {}
	ns.db.sidebarCollapsed[window.catWhere] = on or nil
	window:RequestRefresh()
end

local function Row(bar, i)
	local r = bar.rows[i]
	if r then return r end
	r = CreateFrame("Button", nil, bar)
	r:SetSize(SIDEBAR_WIDTH - 8, ROW)
	r:RegisterForClicks("LeftButtonUp")
	r.icon = r:CreateTexture(nil, "ARTWORK")
	r.icon:SetSize(16, 16)
	r.icon:SetPoint("LEFT", 4, 0)
	r.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	r.count = r:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	r.count:SetPoint("RIGHT", -4, 0)
	r.text = r:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	r.text:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
	r.text:SetPoint("RIGHT", r.count, "LEFT", -4, 0)
	r.text:SetJustifyH("LEFT")
	r.text:SetWordWrap(false)
	local hl = r:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()
	r.sel = r:CreateTexture(nil, "BACKGROUND")
	r.sel:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	r.sel:SetVertexColor(1, 0.8, 0.2, 0.7)
	r.sel:SetBlendMode("ADD")
	r.sel:SetAllPoints()

	local function Drop(self)
		if CursorHasItem() then
			ns.SafeCall(Cat.Drop, self.id)
			return true
		end
	end
	r:SetScript("OnReceiveDrag", Drop)
	r:SetScript("OnClick", function(self)
		if Drop(self) then return end
		local window = bar:GetParent()
		window.fbFilter = self.id ~= ALL and self.id or nil
		Cat.Release(window)
		window:ScrollToTop()
		window:RequestRefresh()
	end)
	r:SetScript("OnEnter", function(self)
		local help = HELP[self.id] or (self.id ~= RECENT and "Drag an item here to put it in this category.")
		if not CursorHasItem() and not help then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		if CursorHasItem() then
			GameTooltip:SetText(DropTip(self.id))
		else
			GameTooltip:SetText(EntryName(self.id))
			GameTooltip:AddLine(help, 1, 1, 1, true)
		end
		GameTooltip:Show()
	end)
	r:SetScript("OnLeave", GameTooltip_Hide)
	bar.rows[i] = r
	return r
end

local function Sidebar(window)
	local bar = window.fbSidebar
	if bar then return bar end
	bar = CreateFrame("Frame", nil, window)
	bar.rows = {}
	local title = bar:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	title:SetPoint("TOPLEFT", 4, -4)
	title:SetText("Categories")
	bar.title = title
	local line = bar:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(1, 1, 1, 0.12)
	line:SetWidth(1)
	line:SetPoint("TOPRIGHT", 0, 0)
	line:SetPoint("BOTTOMRIGHT", 0, 0)
	bar.line = line

	local toggle = CreateFrame("Button", nil, bar)
	toggle:SetSize(16, 16)
	toggle:SetPoint("TOPRIGHT", -2, -2)
	toggle.text = toggle:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	toggle.text:SetPoint("CENTER")
	toggle:SetScript("OnClick", function() SetCollapsed(window, not Collapsed(window.catWhere)) end)
	toggle:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(Collapsed(window.catWhere) and "Show categories" or "Hide categories")
		GameTooltip:Show()
	end)
	toggle:SetScript("OnLeave", GameTooltip_Hide)
	local hl = toggle:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\Buttons\\UI-Common-MouseHilight")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()
	bar.toggle = toggle

	window.fbSidebar = bar
	return bar
end

-- Lists the entries; returns which are listed ([id] = true).
function UpdateSidebar(window, where, counts, icons, hold)
	local bar = Sidebar(window)
	local m = window.metrics
	bar:ClearAllPoints()
	bar:SetPoint("TOPLEFT", window, "TOPLEFT", m.left, -m.top)
	bar:Show()

	local ids = { ALL, PINNED }
	if (counts[RECENT] or 0) > 0 then ids[#ids + 1] = RECENT end
	local firstCategory = #ids + 1
	for _, c in ipairs(ns.db.categories) do
		if c[where] and ((counts[c.id] or 0) > 0 or c.always) then ids[#ids + 1] = c.id end
	end
	if (counts[JUNK] or 0) > 0 then ids[#ids + 1] = JUNK end

	local listed = {}
	for _, id in ipairs(ids) do listed[id] = true end
	-- (Held: what's being looked at stays listed, even at 0.)
	local filter = window.fbFilter
	if hold and filter and not listed[filter] and (filter == RECENT or filter == JUNK or Cat.Find(filter)) then
		listed[filter] = true
		ids[#ids + 1] = filter
	end

	local collapsed = Collapsed(where)
	bar.toggle.text:SetText(collapsed and ">" or "<")
	bar.title:SetShown(not collapsed)
	if collapsed then
		for _, r in ipairs(bar.rows) do r:Hide() end
		bar:SetSize(SIDEBAR_COLLAPSED, HEADER)
		window.sidebarWidth, window.sidebarHeight = SIDEBAR_COLLAPSED + 6, HEADER
		return listed
	end

	local y = -HEADER
	local selected = filter or ALL
	for i, id in ipairs(ids) do
		if i == firstCategory then y = y - 6 end -- (a gap before your categories)
		local r = Row(bar, i)
		r.id = id
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", 4, y)
		r.icon:SetTexture(ICONS[id] or icons[id] or DEFAULT_ICON)
		if id == JUNK then r.icon:SetVertexColor(1, 0.4, 0.3) else r.icon:SetVertexColor(1, 1, 1) end
		r.text:SetText(EntryName(id))
		r.count:SetText(counts[id] or 0)
		r.sel:SetShown(id == selected)
		r:Show()
		y = y - ROW
	end
	for i = #ids + 1, #bar.rows do bar.rows[i]:Hide() end
	bar:SetSize(SIDEBAR_WIDTH, -y + 4)
	window.sidebarWidth, window.sidebarHeight = SIDEBAR_WIDTH + 8, -y + 4
	return listed
end

-- The "+" at the end of the pinned row: drop an item on it to pin it.
function PinAddButton(window)
	local b = window.fbPinAdd
	if b then return b end
	b = CreateFrame("Button", nil, window.fbContent or window)
	b:SetSize(ns.SLOT_SIZE, ns.SLOT_SIZE)
	local bg = b:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	if API.AtlasExists("bags-item-slot-blank") then
		bg:SetAtlas("bags-item-slot-blank")
	else
		bg:SetTexture("Interface\\Buttons\\UI-EmptySlot-Disabled")
		bg:SetTexCoord(0.140625, 0.859375, 0.140625, 0.859375)
	end
	local plus = b:CreateTexture(nil, "ARTWORK")
	plus:SetTexture("Interface\\PaperDollInfoFrame\\Character-Plus")
	plus:SetSize(ns.SLOT_SIZE * 0.45, ns.SLOT_SIZE * 0.45)
	plus:SetPoint("CENTER")
	local hl = b:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()
	local function Drop()
		if CursorHasItem() then ns.SafeCall(Cat.Drop, PINNED) end
	end
	b:SetScript("OnClick", Drop)
	b:SetScript("OnReceiveDrag", Drop)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(CursorHasItem() and "Pin" or "Pinned")
		if not CursorHasItem() then
			GameTooltip:AddLine("Drag an item here to pin it. Drag it onto All Items to unpin it.", 1, 1, 1, true)
		end
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", GameTooltip_Hide)
	window.fbPinAdd = b
	return b
end
