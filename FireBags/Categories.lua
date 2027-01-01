-- Categories (option, off by default; bags and bank each): a sidebar on the
-- window's left -
--   All Items:  your bags as they are, with pinned items in a row on top too
--               (or, option "Group All Items by category": General, each of
--               your categories and Junk in titled sections, empty slots in
--               General - or, option "Collapse free slots", one tile with how
--               many; drop an item on a title to put it there)
--   Pinned:     items you pinned (Marks.lua)
--   Recent:     new items (bags only)
--   yours:      by item type (Options > FireBags > Categories), or dragged in
--   Junk:       grey items and items marked as junk (Marks.lua)
-- Clicking one shows only its items, packed together. Dropping an item on
-- one puts it there; on All Items, takes it out of everything (unpinned, not
-- junk, in no category). Items in no category are "General" (not listed).
-- Dropped on the other window's list at a banker, it moves there too (bags
-- to bank and back). Every category is listed, and Junk, even when empty
-- (something to drop on); Recent only when there's something new.
--
-- While the mouse is over the window or an item is on the cursor, a list
-- keeps the slots it showed (an item used up or moved doesn't make the rest
-- jump under the cursor); it's redone once both are done.
--
-- Each character has their own setup, ns.cats (saved in their
-- FireBagsDB.chars entry, as categorySetup): categories = { { id, name, bags,
-- bank }, ... } in order; categoryRules["<class>"] / ["<class>:<subclass>"] =
-- id (or "general"); categoryItems[itemID] = id (or "general"), from
-- dragging; and the options on the Categories page. Gear (weapons, armor) is
-- dragged in by the piece, not every copy of it (Marks.lua).
-- It was one setup for the whole account before: that one, still in
-- FireBagsDB itself, is only what a new character starts with.
local _, ns = ...
local API = ns.API

local Cat = {}
ns.Categories = Cat

local GENERAL, JUNK = "general", "junk"
Cat.GENERAL, Cat.JUNK = GENERAL, JUNK

local issecret = issecretvalue or function() return false end

local SETUP = { "categories", "categoryRules", "categoryItems", "nextCategory", "categoriesBags",
	"categoriesBank", "categoryGroups", "collapseFree", "sidebarCollapsed" }

local function Copy(v)
	if type(v) ~= "table" then return v end
	local t = {}
	for k, x in pairs(v) do t[k] = Copy(x) end
	return t
end

-- A character without a setup of their own gets a copy of the account's.
local function GiveSetup(db, char)
	if char.categorySetup then return end
	local setup = {}
	for _, key in ipairs(SETUP) do setup[key] = Copy(db[key]) end
	char.categorySetup = setup
end

function Cat.Init(db)
	if not db.categories then
		db.categories = { { id = "reagents", name = "Reagents", bags = true, bank = true } }
		db.categoryRules = { ["7"] = "reagents", ["5"] = "reagents" } -- Trade Goods, Reagent
	end
	db.categoryRules = db.categoryRules or {}
	db.categoryItems = db.categoryItems or {}
	db.nextCategory = db.nextCategory or 1
	for _, char in pairs(db.chars) do GiveSetup(db, char) end
end

ns.On("PLAYER_LOGIN", function()
	local key = ns.CharacterKey()
	local char = ns.db.chars[key] or {}
	ns.db.chars[key] = char
	GiveSetup(ns.db, char)
	ns.cats = char.categorySetup
end)

-- where: "bags" or "bank"
function Cat.Enabled(where)
	return ns.cats and ns.cats[where == "bank" and "categoriesBank" or "categoriesBags"] or false
end

-- All Items grouped by category in that window (then the bank's tabs are one
-- grid: Separate Tabs is off, Bags.lua).
function Cat.Grouped(where)
	return Cat.Enabled(where) and ns.cats.categoryGroups or false
end

function Cat.Find(id)
	for i, c in ipairs(ns.cats.categories) do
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
		local rules = ns.cats.categoryRules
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
		or ns.cats.categoryItems[itemID] or Cat.RuleOf(itemID)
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
	window.fbViewKeys, window.fbPinKeys, window.fbGroupKeys, window.fbGroupShown = nil, nil, nil, nil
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
local SIDEBAR_COLLAPSED = 26
local ROW = 22
local HEADER = 22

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

-- All Items, grouped (option): the normal bags' slots under General (with
-- every empty slot), each category shown there, then Junk; special bags and
-- the keyring keep their own sections, after. Option collapseFree: General's
-- empty slots are one tile at its end instead, with how many (FreeTile); so
-- are each special bag's (soul bag, reagent bag...).
-- slotCat: ["bag:slot"] = the item's category (false: can't be read now;
-- nil: empty). While held, every slot stays in the section it was in (and a
-- slot just emptied stays, empty).
local FreeTile -- (below)
local function Group(window, sections, where, slotCat, hold, cached)
	local pool, others = {}, {}
	for _, s in ipairs(sections) do
		if s.family == 0 and s.key ~= "keyring" then pool[#pool + 1] = s else others[#others + 1] = s end
	end
	if #pool == 0 then
		window.fbGroupKeys = nil
		return sections
	end

	local previous = window.fbGroupKeys
	local byId = {}
	local function Section(id)
		local s = byId[id]
		if not s then
			s = { key = "cat:" .. id, title = Cat.Name(id), dropId = id, family = 0, plain = true,
				slots = {}, numSlots = 0, numFree = 0, countOnly = id ~= GENERAL }
			byId[id] = s
		end
		return s
	end
	Section(GENERAL)

	local assigned, shown, free = {}, {}, {}
	local collapse = ns.cats.collapseFree
	local wasShown = hold and window.fbGroupShown
	for _, s in ipairs(pool) do
		for _, entry in ipairs(s.bags) do
			for slot = 1, entry.numSlots do
				local key = entry.bag .. ":" .. slot
				local cat = slotCat[key]
				local id = hold and previous and previous[key]
				if not id then
					if cat == nil then
						id = GENERAL
					elseif cat == false then
						id = previous and previous[key] or GENERAL
					else
						id = cat
					end
				end
				-- (A category deleted or hidden here meanwhile: General.)
				if id ~= GENERAL and id ~= JUNK then
					local c = Cat.Find(id)
					if not (c and c[where]) then id = GENERAL end
				end
				assigned[key] = id
				local section = Section(id)
				section.numSlots = section.numSlots + 1
				if cat == nil then section.numFree = section.numFree + 1 end
				if collapse and cat == nil and id == GENERAL and not (wasShown and wasShown[key]) then
					free[#free + 1] = { entry.bag, slot }
				else
					section.slots[#section.slots + 1] = { entry.bag, slot }
					shown[key] = true
				end
			end
		end
	end
	if #free > 0 then byId[GENERAL].addButton = FreeTile(window, GENERAL, free, cached) end

	-- Special bags: their items, then their empty slots as a tile.
	if collapse then
		for i, s in ipairs(others) do
			if s.family ~= 0 and s.key ~= "keyring" then
				local slots, empty = {}, {}
				for _, entry in ipairs(s.bags) do
					for slot = 1, entry.numSlots do
						local key = entry.bag .. ":" .. slot
						if slotCat[key] == nil and not (wasShown and wasShown[key]) then
							empty[#empty + 1] = { entry.bag, slot }
						else
							slots[#slots + 1] = { entry.bag, slot }
							shown[key] = true
						end
					end
				end
				if #empty > 0 then
					local copy = {}
					for k, v in pairs(s) do copy[k] = v end
					copy.slots = slots
					copy.addButton = FreeTile(window, s.key, empty, cached)
					others[i] = copy
				end
			end
		end
	end
	window.fbGroupKeys, window.fbGroupShown = assigned, shown

	local result = { byId[GENERAL] }
	for _, c in ipairs(ns.cats.categories) do
		if c[where] then
			-- (Always shown: even empty, to drop items on.)
			if not byId[c.id] and c.always then Section(c.id).alwaysShow = true end
			if byId[c.id] then result[#result + 1] = byId[c.id] end
		end
	end
	if byId[JUNK] then result[#result + 1] = byId[JUNK] end
	for _, s in ipairs(others) do result[#result + 1] = s end
	return result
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
	window.fbByContent = nil -- (set below if where slots show depends on their items)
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
	local grouping = filter == ALL and ns.cats.categoryGroups
	local counts, icons = {}, {}
	local matched, pins = {}, {}
	local slotCat = grouping and {} or nil -- ["bag:slot"] = category; false: can't be read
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
						if slotCat then slotCat[entry.bag .. ":" .. slot] = cat end
					elseif slotCat then
						slotCat[entry.bag .. ":" .. slot] = false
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
		local body = sections
		if grouping then
			body = Group(window, sections, where, slotCat, hold, cached)
		else
			window.fbGroupKeys = nil
		end
		window.fbByContent = grouping or #pins > 0
		if #pins == 0 then return body end
		local result = { {
			key = "pinned", title = "Pinned", family = 0, plain = true, countOnly = true, dropId = PINNED,
			slots = pins, numSlots = #pins, numFree = 0, tag = "pin", addButton = PinAddButton(window),
		} }
		local first = body[1]
		if first and not first.title then first.title = where == "bank" and "Bank" or "Bags" end
		for _, s in ipairs(body) do result[#result + 1] = s end
		return result
	end

	window.fbPinKeys = nil
	window.fbByContent = true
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
	local items = ns.cats.categoryItems
	local own = Cat.RuleOf(itemID) ~= target and target or nil
	if Marks.IsGear(itemID) then
		items[itemID] = nil
		Marks.SetPieceCategory(itemID, bag, slot, own)
	else
		items[itemID] = own
	end
	Cat.Changed()
end

-- Dropped in a slot of the grouped All Items (an empty slot under General,
-- say): it goes in that section's category too, else it'd just go back to
-- its own. held: what's on the cursor ({ itemID, link, bag, slot }); dropped:
-- what just left it (this frame).
local held, dropped, droppedAt

ns.On("CURSOR_CHANGED", function()
	local kind, id, link = GetCursorInfo()
	if kind ~= "item" or not id then
		if held then dropped, droppedAt = held, GetTime() end
		held = nil
	else
		local bag, slot
		local loc = C_Cursor and C_Cursor.GetCursorItem and C_Cursor.GetCursorItem()
		if loc and loc.IsBagAndSlot and loc:IsBagAndSlot() then bag, slot = loc:GetBagAndSlot() end
		held = { id, link, bag, slot }
	end
end)

-- target: the section's category id (Junk, a category...); where: the window's
-- "bags"/"bank"; toBag, toSlot: the slot it was dropped in. (Not General or
-- Pinned: an item leaves its category only when dropped on General's header
-- or sidebar entry.)
function Cat.DroppedInto(target, where, toBag, toSlot)
	if not target or target == PINNED or target == GENERAL or not where then return end
	local item = held
	if item then
		local kind, id = GetCursorInfo()
		if kind == "item" and id == item[1] then return end -- (still on the cursor)
	elseif dropped and droppedAt == GetTime() then
		item = dropped
	else
		return
	end
	held, dropped = nil, nil
	local id, link, bag, slot = item[1], item[2], item[3], item[4]
	if not bag or (bag == toBag and slot == toSlot) then return end
	if select(3, API.GetItemInfo(id)) == 0 then return end -- (grey: always junk)
	local now = ns.Marks.IsForSale(id, bag, slot) and JUNK or Cat.Of(id, where, bag, slot)
	if now ~= target then Cat.Put(id, target, link, bag, slot) end
end

function Cat.DroppedOn(button)
	if button.fbDropId then ns.SafeCall(Cat.DroppedInto, button.fbDropId, button.fbWhere, button.fbBag, button.fbSlot) end
end

-- The item on the cursor, put there; it goes back to its slot - or, dropped
-- on the other window's list at a banker (bags to bank, bank to bags), over
-- to that side. window: the one it was dropped on.
function Cat.Drop(target, window)
	local kind, itemID, link = GetCursorInfo()
	if kind ~= "item" or not itemID then return false end
	local bag, slot
	local loc = C_Cursor and C_Cursor.GetCursorItem and C_Cursor.GetCursorItem()
	if loc and loc.IsBagAndSlot and loc:IsBagAndSlot() then bag, slot = loc:GetBagAndSlot() end
	local toBank
	if bag and window and ns.atBank then
		if window.catWhere == "bank" and ns.IsInventoryBag(bag) then
			toBank = true
		elseif window.catWhere == "bags" and ns.IsBankBag(bag) then
			toBank = false
		end
	end
	if toBank == nil then ClearCursor() end
	Cat.Put(itemID, target, link, bag, slot) -- (before it moves: gear is marked where it is)
	if toBank ~= nil and CursorHasItem() and not ns.Deposit.Place(bag, slot, toBank) then
		ClearCursor()
		UIErrorsFrame:AddMessage(toBank and "Your bank is full." or "Your bags are full.", 1, 0.1, 0.1)
	end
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
	local t = ns.cats.sidebarCollapsed
	return t and t[where] or false
end

local function SetCollapsed(window, on)
	ns.cats.sidebarCollapsed = ns.cats.sidebarCollapsed or {}
	ns.cats.sidebarCollapsed[window.catWhere] = on or nil
	window:RequestRefresh()
end

-- The look: the game's own - a tooltip-edged box, the quest log's row
-- highlight on hover, and its selected-quest bar on the one shown.
local GOLD = { 1, 0.82, 0 }

local function Row(bar, i)
	local r = bar.rows[i]
	if r then return r end
	r = CreateFrame("Button", nil, bar)
	r:SetSize(SIDEBAR_WIDTH - 8, ROW)
	r:RegisterForClicks("LeftButtonUp")
	r.sel = r:CreateTexture(nil, "BACKGROUND")
	r.sel:SetTexture("Interface\\QuestFrame\\UI-QuestLogTitleHighlight")
	r.sel:SetBlendMode("ADD")
	r.sel:SetVertexColor(1, 0.82, 0.2, 0.55)
	r.sel:SetAllPoints()
	local hl = r:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()
	r.icon = r:CreateTexture(nil, "ARTWORK")
	r.icon:SetSize(16, 16)
	r.icon:SetPoint("LEFT", 4, 0)
	r.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	r.count = r:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	r.count:SetPoint("RIGHT", -4, 0)
	r.text = r:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	r.text:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
	r.text:SetPoint("RIGHT", r.count, "LEFT", -4, 0)
	r.text:SetJustifyH("LEFT")
	r.text:SetWordWrap(false)
	-- (Gold text on the one shown, white on the rest; counts grey.)
	function r:SetSelected(on)
		self.sel:SetShown(on)
		self.text:SetFontObject(on and "GameFontNormalSmall" or "GameFontHighlightSmall")
		self.count:SetTextColor(0.6, 0.6, 0.6)
	end

	local function Drop(self)
		if CursorHasItem() then
			ns.SafeCall(Cat.Drop, self.id, bar:GetParent())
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
	local ok, f = pcall(CreateFrame, "Frame", nil, window, "BackdropTemplate")
	bar = ok and f or CreateFrame("Frame", nil, window)
	bar.rows = {}
	if bar.SetBackdrop then
		-- A box with the tooltip's edge, dark inside.
		bar:SetBackdrop({
			bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 12,
			insets = { left = 3, right = 3, top = 3, bottom = 3 },
		})
		bar:SetBackdropColor(0, 0, 0, 0.45)
		bar:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
	end
	local title = bar:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	title:SetPoint("TOPLEFT", 9, -8)
	title:SetText("Categories")
	bar.title = title
	-- Between the built-in entries and your categories.
	bar.sep = bar:CreateTexture(nil, "ARTWORK")
	bar.sep:SetColorTexture(0.6, 0.6, 0.6, 0.35)
	bar.sep:SetHeight(1)

	-- The spellbook's page arrows, small: hide or show the list.
	local toggle = CreateFrame("Button", nil, bar)
	toggle:SetSize(22, 22)
	toggle:SetPoint("TOPRIGHT", -2, -2)
	toggle:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
	function toggle:SetDirection(left)
		local name = left and "PrevPage" or "NextPage"
		self:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. name .. "-Up")
		self:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. name .. "-Down")
	end
	toggle:SetScript("OnClick", function()
		PlaySound(SOUNDKIT and SOUNDKIT.IG_ABILITY_PAGE_TURN or 836)
		SetCollapsed(window, not Collapsed(window.catWhere))
	end)
	toggle:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(Collapsed(window.catWhere) and "Show categories" or "Hide categories")
		GameTooltip:Show()
	end)
	toggle:SetScript("OnLeave", GameTooltip_Hide)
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
	-- Every category (shown in this window), empty or not: something to drop on.
	for _, c in ipairs(ns.cats.categories) do
		if c[where] then ids[#ids + 1] = c.id end
	end
	ids[#ids + 1] = JUNK

	local listed = {}
	for _, id in ipairs(ids) do listed[id] = true end
	-- (Held: what's being looked at stays listed, even at 0.)
	local filter = window.fbFilter
	if hold and filter and not listed[filter] and (filter == RECENT or filter == JUNK or Cat.Find(filter)) then
		listed[filter] = true
		ids[#ids + 1] = filter
	end

	local collapsed = Collapsed(where)
	bar.toggle:SetDirection(not collapsed)
	bar.title:SetShown(not collapsed)
	if collapsed then
		for _, r in ipairs(bar.rows) do r:Hide() end
		bar.sep:Hide()
		bar:SetSize(SIDEBAR_COLLAPSED, HEADER)
		window.sidebarWidth, window.sidebarHeight = SIDEBAR_COLLAPSED + 8, HEADER + 6
		return listed
	end

	local y = -HEADER - 6
	local selected = filter or ALL
	bar.sep:Hide()
	for i, id in ipairs(ids) do
		if i == firstCategory then
			-- (A line before your categories.)
			y = y - 4
			bar.sep:ClearAllPoints()
			bar.sep:SetPoint("TOPLEFT", 8, y)
			bar.sep:SetPoint("TOPRIGHT", -8, y)
			bar.sep:Show()
			y = y - 5
		end
		local r = Row(bar, i)
		r.id = id
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", 5, y)
		r.icon:SetTexture(ICONS[id] or icons[id] or DEFAULT_ICON)
		if id == JUNK then r.icon:SetVertexColor(1, 0.4, 0.3) else r.icon:SetVertexColor(1, 1, 1) end
		r.text:SetText(EntryName(id))
		r.count:SetText(counts[id] or 0)
		r:SetSelected(id == selected)
		r:Show()
		y = y - ROW
	end
	for i = #ids + 1, #bar.rows do bar.rows[i]:Hide() end
	bar:SetSize(SIDEBAR_WIDTH, -y + 6)
	window.sidebarWidth, window.sidebarHeight = SIDEBAR_WIDTH + 10, -y + 6
	return listed
end

-- A tile the size of a slot (the pin "+", the free slots): an empty bag
-- slot, with the game's square highlight, and a label.
local function Tile(window)
	local b = CreateFrame("Button", nil, window.fbContent or window)
	b:SetSize(ns.SLOT_SIZE, ns.SLOT_SIZE)
	local bg = b:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	if API.AtlasExists("bags-item-slot-blank") then
		bg:SetAtlas("bags-item-slot-blank")
	else
		bg:SetTexture("Interface\\Buttons\\UI-EmptySlot-Disabled")
		bg:SetTexCoord(0.140625, 0.859375, 0.140625, 0.859375)
	end
	local hl = b:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()
	b.label = b:CreateFontString(nil, "ARTWORK", "NumberFontNormal")
	b.label:SetPoint("CENTER")
	return b
end

-- The "+" at the end of the pinned row: drop an item on it to pin it.
function PinAddButton(window)
	local b = window.fbPinAdd
	if b then return b end
	b = Tile(window)
	local plus = b:CreateTexture(nil, "ARTWORK")
	plus:SetTexture("Interface\\PaperDollInfoFrame\\Character-Plus")
	plus:SetSize(ns.SLOT_SIZE * 0.4, ns.SLOT_SIZE * 0.4)
	plus:SetPoint("CENTER")
	plus:SetAlpha(0.8)
	local function Drop()
		if CursorHasItem() then ns.SafeCall(Cat.Drop, PINNED, window) end
	end
	b:SetScript("OnClick", Drop)
	b:SetScript("OnReceiveDrag", Drop)
	b:HookScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(CursorHasItem() and "Pin" or "Pinned")
		if not CursorHasItem() then
			GameTooltip:AddLine("Drag an item here to pin it. Drag it onto All Items to unpin it.", 1, 1, 1, true)
		end
		GameTooltip:Show()
	end)
	b:HookScript("OnLeave", GameTooltip_Hide)
	window.fbPinAdd = b
	return b
end

-- The grouped All Items' empty slots, as one tile with how many: drop an
-- item on it to put it in the first of them. One per section (key: General,
-- or a special bag's). free: { {bag, slot}, ... }; cached: the bank snapshot
-- (nothing to drop into); dropId: the category a dropped item goes in, if any.
function FreeTile(window, key, free, cached, dropId)
	window.fbFreeTiles = window.fbFreeTiles or {}
	local b = window.fbFreeTiles[key]
	if not b then
		b = Tile(window)
		-- A faded bag (as on empty slots), the count where a stack's goes.
		local bag = b:CreateTexture(nil, "BORDER")
		bag:SetPoint("TOPLEFT", 4, -4)
		bag:SetPoint("BOTTOMRIGHT", -4, 4)
		bag:SetTexture("Interface\\Icons\\INV_Misc_Bag_08")
		bag:SetTexCoord(0.07, 0.93, 0.07, 0.93)
		bag:SetDesaturated(true)
		bag:SetAlpha(0.35)
		b.label:ClearAllPoints()
		b.label:SetPoint("BOTTOMRIGHT", -3, 3)
		b:RegisterForClicks("LeftButtonUp")
		local function Drop(self)
			if self.cached or not CursorHasItem() then return end
			for _, s in ipairs(self.free) do
				if not API.GetSlotInfo(s[1], s[2]) then
					API.Pickup(s[1], s[2])
					if self.dropId then ns.SafeCall(Cat.DroppedInto, self.dropId, window.catWhere, s[1], s[2]) end
					return
				end
			end
		end
		b:SetScript("OnClick", Drop)
		b:SetScript("OnReceiveDrag", Drop)
		b:HookScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(("%d free slot%s"):format(#self.free, #self.free == 1 and "" or "s"))
			if not self.cached then GameTooltip:AddLine("Drop an item here to put it in one.", 1, 1, 1, true) end
			GameTooltip:Show()
		end)
		b:HookScript("OnLeave", GameTooltip_Hide)
		window.fbFreeTiles[key] = b
	end
	b.free, b.cached, b.dropId = free, cached, dropId
	b.label:SetText(#free)
	return b
end

---------------------------------------------------------------------------
-- Section titles in the windows (Window.lua) that take a dropped item: the
-- grouped All Items' (header.dropId: a category id, General, Junk, Pinned).
---------------------------------------------------------------------------
local HEADER_HELP = {
	[GENERAL] = "Drag an item here to take it out of its category.",
	[PINNED] = "Drag an item here to pin it.",
	[JUNK] = "Drag an item here to mark it as junk.",
}

function Cat.SetupHeader(h)
	h:RegisterForClicks("LeftButtonUp")
	local hl = h:CreateTexture(nil, "HIGHLIGHT")
	hl:SetPoint("TOPLEFT")
	hl:SetPoint("RIGHT")
	hl:SetHeight(18)
	hl:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.08)
	local function Drop(self)
		if self.dropId and CursorHasItem() then ns.SafeCall(Cat.Drop, self.dropId, self.fbWindow) end
	end
	h:SetScript("OnClick", Drop)
	h:SetScript("OnReceiveDrag", Drop)
	h:SetScript("OnEnter", function(self)
		if not self.dropId then return end
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		if CursorHasItem() then
			GameTooltip:SetText(self.dropId == GENERAL and "Take out of its category" or DropTip(self.dropId))
		else
			GameTooltip:SetText(EntryName(self.dropId))
			GameTooltip:AddLine(HEADER_HELP[self.dropId] or "Drag an item here to put it in this category.", 1, 1, 1, true)
		end
		GameTooltip:Show()
	end)
	h:SetScript("OnLeave", GameTooltip_Hide)
end
