-- Categories (option, off by default; bags and bank each): your normal bags'
-- slots are shown grouped by what's in them, under titles -
--   General:  everything not in another category, and every empty slot
--   yours:    by item type (Options > FireBags > Categories), or items you
--             drag onto the category's title
--   Junk:     grey items and items marked as junk (Marks.lua)
-- A view only: no item moves for it (sorting puts the bags in this order
-- too, Sort.lua). Special bags and the keyring keep their own sections.
--
-- While the mouse is over the window or an item is on the cursor, slots stay
-- in the category they were in (an item dropped in an empty slot doesn't
-- jump away under the cursor); they're regrouped once both are done.
--
-- Saved (all characters): db.categories = { { id, name, bags, bank }, ... }
-- in order; db.categoryRules["<class>"] / ["<class>:<subclass>"] = id (or
-- "general"); db.categoryItems[itemID] = id (or "general"), from dragging.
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
-- category isn't shown there. (Junk is up to the caller.)
function Cat.Of(itemID, where)
	if not itemID then return GENERAL end
	local id = ns.db.categoryItems[itemID] or Cat.RuleOf(itemID)
	if id == GENERAL then return GENERAL end
	local c = Cat.Find(id)
	if not (c and c[where]) then return GENERAL end
	return id
end

-- For sorting: 0 for General, then each category's place in the list.
function Cat.Rank(itemID, where)
	local id = Cat.Of(itemID, where)
	if id == GENERAL then return 0 end
	local _, i = Cat.Find(id)
	return i or 0
end

-- After any change to the categories: regroup now (even under the mouse).
function Cat.Changed()
	wipe(ruleCache)
	for _, w in ipairs(ns.windows or {}) do
		w.fbCatAssigned = nil
		w:RequestRefresh()
	end
end

---------------------------------------------------------------------------
-- Grouping a window's sections
---------------------------------------------------------------------------
-- What's in a slot, for grouping: itemID (false: there's something, but it
-- can't be read), and whether it's junk. Nothing for an empty slot.
function Cat.LiveItem(bag, slot)
	local info = API.GetSlotInfo(bag, slot)
	if not info then return nil end
	local id = info.itemID
	if issecret(id) or issecret(info.quality) then return false end
	local junk = (info.quality == 0 or ns.Marks.IsForSale(id, bag, slot)) and not info.hasNoValue
	return id, junk
end

-- itemAt(bag, slot) as above. previous: the last grouping ([bag..":"..slot] =
-- id); hold: keep every slot where it was. Returns the sections and the grouping.
local function Group(sections, where, itemAt, previous, hold)
	local pool, others = {}, {}
	for _, s in ipairs(sections) do
		if s.family == 0 and s.key ~= "keyring" then
			table.insert(pool, s)
		else
			table.insert(others, s)
		end
	end
	if #pool == 0 then return sections, {} end

	local byId = {}
	local function Section(id)
		local s = byId[id]
		if not s then
			s = { key = "cat:" .. id, title = Cat.Name(id), catId = id, family = 0, plain = true,
				slots = {}, numSlots = 0, numFree = 0, countOnly = id ~= GENERAL }
			byId[id] = s
		end
		return s
	end
	Section(GENERAL)

	local assigned = {}
	for _, s in ipairs(pool) do
		for _, entry in ipairs(s.bags) do
			for slot = 1, entry.numSlots do
				local key = entry.bag .. ":" .. slot
				local itemID, isJunk = itemAt(entry.bag, slot)
				local id = hold and previous and previous[key]
				if not id then
					if itemID == nil then
						id = GENERAL
					elseif itemID == false then
						id = previous and previous[key] or GENERAL
					elseif isJunk then
						id = JUNK
					else
						id = Cat.Of(itemID, where)
					end
				end
				-- (A category deleted meanwhile: General.)
				if id ~= GENERAL and id ~= JUNK and not Cat.Find(id) then id = GENERAL end
				assigned[key] = id
				local section = Section(id)
				table.insert(section.slots, { entry.bag, slot })
				section.numSlots = section.numSlots + 1
				if itemID == nil then section.numFree = section.numFree + 1 end
			end
		end
	end

	local result = { byId[GENERAL] }
	for _, c in ipairs(ns.db.categories) do
		-- (Always shown: even when empty, to drag items in.)
		if not byId[c.id] and c.always and c[where] then Section(c.id).alwaysShow = true end
		if byId[c.id] then table.insert(result, byId[c.id]) end
	end
	if byId[JUNK] then table.insert(result, byId[JUNK]) end
	for _, s in ipairs(others) do table.insert(result, s) end
	return result, assigned
end

-- Regroup once the mouse has left the window and the cursor is empty.
local function WatchRelease(window)
	if window.fbCatTicker then return end
	window.fbCatTicker = C_Timer.NewTicker(0.2, function(ticker)
		if window:IsShown() and (CursorHasItem() or window:IsMouseOver()) then return end
		ticker:Cancel()
		window.fbCatTicker = nil
		if window:IsShown() then window:RequestRefresh() end
	end)
end

-- For a window's refresh: its sections, grouped. where: "bags" or "bank".
function Cat.Apply(window, sections, where, itemAt)
	local previous = window.fbCatAssigned
	local hold = previous ~= nil and not ns.IsSorting() and (CursorHasItem() or window:IsMouseOver())
	local grouped, assigned = Group(sections, where, itemAt, previous, hold)
	window.fbCatAssigned = assigned
	if hold then WatchRelease(window) end
	return grouped
end

---------------------------------------------------------------------------
-- Dragging an item onto a category's title
---------------------------------------------------------------------------
-- Put an item in a category (General: out of any; Junk: marked as junk).
function Cat.Put(itemID, catId, link, bag, slot)
	link = link or ("item:" .. itemID)
	local quality = select(3, API.GetItemInfo(itemID))
	local Marks = ns.Marks
	if catId == JUNK then
		if quality ~= 0 and not Marks.IsForSale(itemID, bag, slot) then
			Marks.ToggleSell(itemID, link, bag, slot)
		end
		Cat.Changed()
		return
	end
	if quality == 0 then
		UIErrorsFrame:AddMessage("Grey items are always junk.", 1, 0.1, 0.1)
		return
	end
	if Marks.IsForSale(itemID, bag, slot) then Marks.ToggleSell(itemID, link, bag, slot) end
	local items = ns.db.categoryItems
	items[itemID] = nil
	if Cat.RuleOf(itemID) ~= catId then items[itemID] = catId end
	Cat.Changed()
end

-- The item on the cursor, put in the category; it goes back to its slot.
function Cat.Drop(catId)
	local kind, itemID, link = GetCursorInfo()
	if kind ~= "item" or not itemID then return false end
	local bag, slot
	local loc = C_Cursor and C_Cursor.GetCursorItem and C_Cursor.GetCursorItem()
	if loc and loc.IsBagAndSlot and loc:IsBagAndSlot() then bag, slot = loc:GetBagAndSlot() end
	ClearCursor()
	Cat.Put(itemID, catId, link, bag, slot)
	return true
end

-- Titles of categories in the windows (Window.lua) are drop targets.
local HEADER_TEXT = {
	[GENERAL] = "Drag an item here to take it out of its category.",
	[JUNK] = "Drag an item here to mark it as junk.",
}
function Cat.SetupHeader(header)
	header:RegisterForClicks("LeftButtonUp")
	local hl = header:CreateTexture(nil, "HIGHLIGHT")
	hl:SetTexture("Interface\\Buttons\\UI-Listbox-Highlight2")
	hl:SetBlendMode("ADD")
	hl:SetAllPoints()
	hl:SetAlpha(0.35)
	local function Drop(self)
		if CursorHasItem() then ns.SafeCall(Cat.Drop, self.catId) end
	end
	header:SetScript("OnClick", Drop)
	header:SetScript("OnReceiveDrag", Drop)
	header:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		local name = Cat.Name(self.catId)
		if CursorHasItem() then
			GameTooltip:SetText(self.catId == JUNK and "Mark as junk" or ("Put in " .. name))
		else
			GameTooltip:SetText(name)
			GameTooltip:AddLine(HEADER_TEXT[self.catId] or "Drag an item here to put it in this category.", 1, 1, 1, true)
		end
		GameTooltip:Show()
	end)
	header:SetScript("OnLeave", GameTooltip_Hide)
end
