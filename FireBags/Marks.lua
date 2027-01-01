-- Marks you put on items with an Alt-click (again to take it off):
--   Locked (Alt+left-click):  the item stays where it is when sorting, and
--                             can't be sold, deposited, mailed, traded or
--                             disenchanted (ItemButtons.lua guards it).
--   Junk (Alt+right-click):   the item is sold along with your junk.
--
-- Both are per character. A lock belongs to that one item (by its GUID, which
-- never changes), so it goes wherever you move the item yourself - another
-- slot, the bank - and ends when the item is gone (sold, mailed, used up).
-- A locked stack that's used up or merged away passes its lock to another
-- stack of the same item, if you have one (reagents: the game may take from
-- the locked stack first).
-- With All Items grouped by category, a lock keeps the item's place in its
-- category instead of its slot (Sort.lua); moving it by hand sets a new one.
-- Junk marks on gear (weapons, armor) work the same way: that one piece, not
-- the next copy you pick up. On anything else they're by item ID, so every
-- copy of it is sold.
--
-- Pins (Categories.lua: dropped on "Pinned" in the sidebar) work like junk
-- marks: gear by the piece, the rest by item ID. Pinned items show in a row
-- at the top of the bag window, as well as in their slot. So does the
-- category a piece of gear was dragged into (other items' go by item ID, in
-- Categories.lua).
local _, ns = ...
local API = ns.API

local Marks = {}
ns.Marks = Marks

local locks = {} -- [item GUID] = { bag, slot, id = item ID }: where it was last seen
local sell = {}  -- [itemID] = true
local sellGear = {} -- [item GUID] = { bag, slot }, like locks
local at = {}    -- [bag] = { [slot] = true }: locks by slot (rebuilt from locks)
local gearAt = {} -- the same for sellGear
local pinned = {} -- [itemID] = true
local pinnedGear = {} -- [item GUID] = { bag, slot }
local pinAt = {} -- by slot, for pinnedGear
local catGear = {} -- [item GUID] = { bag, slot, category id }
local catAt = {} -- [bag] = { [slot] = category id }

local function ByPlace(into, from)
	wipe(into)
	for _, pos in pairs(from) do
		into[pos[1]] = into[pos[1]] or {}
		into[pos[1]][pos[2]] = pos[3] or true
	end
end

local function Rebuild()
	ByPlace(at, locks)
	ByPlace(gearAt, sellGear)
	ByPlace(pinAt, pinnedGear)
	ByPlace(catAt, catGear)
end

-- Weapons and armor: marked one by one.
local function IsGear(itemID)
	local classID = itemID and select(6, API.GetItemInfoInstant(itemID))
	return classID == 2 or classID == 4
end
Marks.IsGear = IsGear

ns.On("PLAYER_LOGIN", function()
	local key = ns.CharacterKey()
	local char = ns.db.chars[key] or {}
	ns.db.chars[key] = char
	char.locks = nil -- the first version locked slots, not items
	char.lockedItems = char.lockedItems or {}
	char.sell = char.sell or {}
	char.sellGear = char.sellGear or {}
	char.pinned = char.pinned or {}
	char.pinnedGear = char.pinnedGear or {}
	char.categoryGear = char.categoryGear or {}
	locks, sell, sellGear = char.lockedItems, char.sell, char.sellGear
	pinned, pinnedGear, catGear = char.pinned, char.pinnedGear, char.categoryGear
	Rebuild()
end)

function Marks.IsLocked(bag, slot)
	local t = at[bag]
	return t ~= nil and t[slot] == true
end

-- A mark on the piece of gear in that slot: its value
-- (true, or a category id), or nil. cached = a bank snapshot's slot (by where
-- the piece was last seen).
local GUIDAt
local function OnPiece(byGUID, byPlace, itemID, bag, slot, cached)
	if itemID == nil or not bag or next(byGUID) == nil or not IsGear(itemID) then return nil end
	local guid
	if not cached then guid = GUIDAt(bag, slot) end
	if guid then
		local pos = byGUID[guid]
		return pos and (pos[3] or true)
	end
	if guid == false then return nil end -- (empty)
	local t = byPlace[bag] -- (can't be told: where it was last seen)
	return t and t[slot]
end

-- A mark by item ID, or by the piece in that slot.
local function Marked(byID, byGUID, byPlace, itemID, bag, slot, cached)
	if itemID == nil then return false end
	if byID[itemID] then return true end
	return OnPiece(byGUID, byPlace, itemID, bag, slot, cached) ~= nil
end

-- Marked as junk. Give the slot for gear (marked one by one).
function Marks.IsForSale(itemID, bag, slot, cached)
	return Marked(sell, sellGear, gearAt, itemID, bag, slot, cached)
end

function Marks.IsPinned(itemID, bag, slot, cached)
	return Marked(pinned, pinnedGear, pinAt, itemID, bag, slot, cached)
end

-- The category a piece was dragged into (nil: none of its own).
function Marks.PieceCategory(itemID, bag, slot, cached)
	return OnPiece(catGear, catAt, itemID, bag, slot, cached)
end

function Marks.AnyPinned()
	return next(pinned) ~= nil or next(pinnedGear) ~= nil
end

---------------------------------------------------------------------------
-- Item GUIDs
---------------------------------------------------------------------------
local loc = ItemLocation and ItemLocation.CreateEmpty and ItemLocation:CreateEmpty()

-- The GUID of the item in a slot; false if the slot is empty, nil if it
-- can't be told (hidden in combat, say).
function GUIDAt(bag, slot)
	if not (loc and C_Item and C_Item.GetItemGUID) then return nil end
	loc:SetBagAndSlot(bag, slot)
	if C_Item.DoesItemExist and not C_Item.DoesItemExist(loc) then return false end
	local ok, guid = pcall(C_Item.GetItemGUID, loc)
	if ok and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then return guid end
end

Marks.GUIDAt = GUIDAt

-- An item's lock (by GUID): { bag, slot, id, cat, at } or nil. cat, at: its
-- place in its category when All Items is grouped (Sort.lua keeps it there).
function Marks.LockOf(guid)
	return locks[guid]
end

-- Where an item is now (bag, slot), or nil if not in a bag you can see.
local function Find(guid)
	if not (C_Item and C_Item.GetItemLocation) then return nil end
	local ok, where = pcall(C_Item.GetItemLocation, guid)
	if ok and where and where.IsBagAndSlot and where:IsBagAndSlot() then return where:GetBagAndSlot() end
end

---------------------------------------------------------------------------
-- Alt-clicking an item (ItemButtons.lua): left locks it, right marks it as
-- junk. A click with a modifier never picks up or uses a bag item, so these
-- can't move, sell or drop anything by accident.
---------------------------------------------------------------------------
local function Changed()
	Rebuild()
	FireBags.UpdateButtons()
	if ns.UpdateJunkTab then ns.UpdateJunkTab() end
	-- (The categories list counts junk and pinned items.)
	for _, w in ipairs(ns.windows or {}) do
		if w.catWhere and ns.Categories.Enabled(w.catWhere) then w:RequestRefresh() end
	end
end

function Marks.ToggleLock(bag, slot)
	local guid = GUIDAt(bag, slot)
	if not guid then return end
	if locks[guid] then
		locks[guid] = nil
	else
		local info = API.GetSlotInfo(bag, slot)
		locks[guid] = { bag, slot, id = info and info.itemID }
	end
	Changed()
end

-- When a mark can't be made: in the error text at the top of the screen.
local function Refuse(text)
	UIErrorsFrame:AddMessage(text, 1, 0.1, 0.1)
end

-- bag, slot: where it is (none for a bank snapshot's item). The link isn't
-- used now (no message when it works).
function Marks.ToggleSell(itemID, link, bag, slot)
	if not itemID then return end
	local guid = bag and IsGear(itemID) and GUIDAt(bag, slot)
	if sell[itemID] then
		sell[itemID] = nil
	elseif guid and sellGear[guid] then
		sellGear[guid] = nil
	elseif select(11, API.GetItemInfo(itemID)) == 0 then
		Refuse("Can't be sold.")
		return
	elseif IsGear(itemID) then
		if not guid then
			Refuse("Mark gear in your bags, or at the bank.")
			return
		end
		sellGear[guid] = { bag, slot }
	else
		sell[itemID] = true
	end
	Changed()
end

-- Pin (on) or unpin an item; bag, slot: where it is (needed for gear).
function Marks.SetPinned(itemID, bag, slot, on)
	if not itemID then return end
	local guid = bag and IsGear(itemID) and GUIDAt(bag, slot)
	if on then
		if IsGear(itemID) then
			if not guid then
				Refuse("Pin gear in your bags, or at the bank.")
				return
			end
			pinnedGear[guid] = { bag, slot }
		else
			pinned[itemID] = true
		end
	else
		pinned[itemID] = nil
		if guid then pinnedGear[guid] = nil end
	end
	Changed()
end

-- Put a piece of gear in a category, or (id nil) take it
-- out. Returns true if done.
function Marks.SetPieceCategory(itemID, bag, slot, id)
	local guid = bag and GUIDAt(bag, slot)
	if not guid then
		Refuse("Move gear in your bags, or at the bank.")
		return false
	end
	catGear[guid] = id and { bag, slot, id } or nil
	Changed()
	return true
end

-- Pieces (this character's) in a category: how many, or (clear) take them out.
function Marks.PiecesIn(id, clear)
	local n = 0
	for guid, pos in pairs(catGear) do
		if pos[3] == id then
			n = n + 1
			if clear then catGear[guid] = nil end
		end
	end
	if clear and n > 0 then Changed() end
	return n
end

---------------------------------------------------------------------------
-- Following locked items (and gear marked as junk or pinned) as they move
---------------------------------------------------------------------------
local function Readable(bag)
	if ns.IsInventoryBag(bag) then return true end
	return ns.atBank and ns.IsBankLoaded() and ns.IsBankBag(bag)
end

-- (Not until the bags have surely loaded after logging in, nor during a
-- loading screen: a lock is only dropped when its item is gone, and bags
-- still loading look empty.)
local ready = false

-- Another stack of itemID in a bag you can see, not locked already: its GUID,
-- bag and slot.
local function OtherStack(itemID)
	local bags = {}
	for _, bag in ipairs(ns.GetInventoryBagIDs()) do bags[#bags + 1] = bag end
	if ns.atBank and ns.IsBankLoaded() then
		for _, bag in ipairs(ns.GetBankBagIDs()) do bags[#bags + 1] = bag end
	end
	for _, bag in ipairs(bags) do
		for slot = 1, API.GetNumSlots(bag) do
			local info = API.GetSlotInfo(bag, slot)
			if info and info.itemID == itemID then
				local guid = GUIDAt(bag, slot)
				if guid and not locks[guid] then return guid, bag, slot end
			end
		end
	end
end

-- passOn: locks (a used-up stack's lock goes to another stack of it).
local function FollowAll(marks, passOn)
	local any, gone = false, nil
	for guid, pos in pairs(marks) do
		local bag, slot = Find(guid)
		if bag then
			if bag ~= pos[1] or slot ~= pos[2] then
				pos[1], pos[2] = bag, slot
				any = true
				-- Moved by hand: its place in its category is where it's put.
				if passOn and not ns.SortMoving() then pos.at = nil end
			end
			if passOn and not pos.id then -- (locks from before ids were kept)
				local info = API.GetSlotInfo(bag, slot)
				pos.id = info and info.itemID
			end
		elseif Readable(pos[1]) and API.GetNumSlots(pos[1]) >= pos[2] then
			-- Not in any bag, and something else (or nothing) where it was: it's gone.
			local there = GUIDAt(pos[1], pos[2])
			if there ~= nil and there ~= guid then
				marks[guid] = nil
				any = true
				if passOn and pos.id and not IsGear(pos.id) then
					gone = gone or {}
					gone[#gone + 1] = pos.id
				end
			end
		end
	end
	-- (After the loop: adding keys mid-pairs isn't safe.)
	for _, itemID in ipairs(gone or {}) do
		local guid, bag, slot = OtherStack(itemID)
		if guid then marks[guid] = { bag, slot, id = itemID } end
	end
	return any
end

local function Follow()
	if not ready then return end
	local a = FollowAll(locks, true)
	local b = FollowAll(sellGear)
	local c = FollowAll(pinnedGear)
	local d = FollowAll(catGear)
	if a or b or c or d then Changed() end
end

-- Gear marked as junk by item ID (before it was by piece): the pieces you
-- have now keep the mark, later copies don't get it.
local function MoveGearMarks()
	local ids = {}
	for itemID in pairs(sell) do
		if IsGear(itemID) then ids[itemID] = true end
	end
	if next(ids) == nil then return end
	for _, bag in ipairs(ns.GetInventoryBagIDs()) do
		for slot = 1, API.GetNumSlots(bag) do
			local info = API.GetSlotInfo(bag, slot)
			local guid = info and ids[info.itemID] and GUIDAt(bag, slot)
			if guid then sellGear[guid] = { bag, slot } end
		end
	end
	for itemID in pairs(ids) do sell[itemID] = nil end
	Changed()
end

-- Gear dragged into a category by item ID (before it was by piece): the pieces in your bags now keep it.
local function MoveCategoryItems()
	local items = ns.cats.categoryItems
	if not items then return end
	local any = false
	for _, bag in ipairs(ns.GetInventoryBagIDs()) do
		for slot = 1, API.GetNumSlots(bag) do
			local info = API.GetSlotInfo(bag, slot)
			local id = info and items[info.itemID]
			local guid = id and IsGear(info.itemID) and GUIDAt(bag, slot)
			if guid and not catGear[guid] then
				catGear[guid] = { bag, slot, id }
				any = true
			end
		end
	end
	for itemID in pairs(items) do
		if IsGear(itemID) then
			items[itemID] = nil
			any = true
		end
	end
	if any then
		Changed()
		ns.Categories.Changed()
	end
end

ns.On("PLAYER_LOGIN", function()
	C_Timer.After(5, function()
		ready = true
		ns.SafeCall(MoveGearMarks)
		ns.SafeCall(MoveCategoryItems)
		Follow()
	end)
end)
ns.On("BAG_UPDATE_DELAYED", Follow)
-- A loading screen (a teleport, say): hold still till the bags are back.
local zoning = 0
ns.On("PLAYER_LEAVING_WORLD", function()
	if not ready then return end
	ready = false
	zoning = zoning + 1
end)
ns.On("PLAYER_ENTERING_WORLD", function()
	if ready or zoning == 0 then return end -- (logging in: PLAYER_LOGIN's timer)
	local this = zoning
	C_Timer.After(3, function()
		if zoning ~= this then return end
		ready = true
		Follow()
	end)
end)
ns.On("BANKFRAME_OPENED", function() C_Timer.After(0.5, Follow) end)
