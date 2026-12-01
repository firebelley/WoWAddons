-- Price alerts: set in the price window ("Set alert"), per item and auction
-- house. When a new price comes in - your own scan, or one synced from your
-- guild - and the market price is at or below / at or above what you set,
-- you're told: big text, a sound, a line in chat, and the game's taskbar icon
-- flashes. Once per crossing: it tells you again only after the price has
-- been back on the other side. While an item's past its alert price, it's
-- pinned to the top of the price window and counted on the minimap button.
--
-- Kept: realm.alerts = { [itemID] = { below = copper, above = copper,
--   inBelow = true, inAbove = true } } (in* = told already, for this crossing)
local _, ns = ...

local Alerts = {}
ns.Alerts = Alerts

function Alerts.Get(id, house)
	local realm = ns.Realm(house)
	return realm and realm.alerts and realm.alerts[id]
end

-- "at or below 50s, at or above 1g"; nil without an alert.
function Alerts.Text(a)
	if not a then return nil end
	local parts = {}
	if a.below then parts[#parts + 1] = "at or below " .. ns.Money(a.below) end
	if a.above then parts[#parts + 1] = "at or above " .. ns.Money(a.above) end
	return #parts > 0 and table.concat(parts, ", ") or nil
end

---------------------------------------------------------------------------
-- Telling you: everything that fires in one go comes out together.
---------------------------------------------------------------------------
local queue = {}

local function ItemText(id, rec)
	local name = ns.Data.Name(id, rec) or ("item " .. id)
	local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
	local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
	return (c and c.hex) and (c.hex .. name .. "|r") or name
end

local function Flush()
	local list = queue
	queue = {}
	if #list == 0 then return end
	for _, e in ipairs(list) do
		local link = C_Item and C_Item.GetItemInfo and select(2, C_Item.GetItemInfo(e.id))
		ns.Print(("|cffffd200Alert:|r %s %s %s |cff999999(your alert: %s; %s auction house, %s)|r"):format(
			link or ItemText(e.id, e.rec), e.low and "is down to" or "is up to", ns.Money(e.price),
			(e.low and "at or below " or "at or above ") .. ns.Money(e.limit), ns.HouseName(e.house),
			ns.TimeAgo(e.rec.s)))
	end
	local e = list[1]
	local big = #list == 1
		and ("%s %s %s"):format(ItemText(e.id, e.rec), e.low and "down to" or "up to", ns.Money(e.price))
		or ("%d price alerts - see chat"):format(#list)
	if RaidNotice_AddMessage and RaidWarningFrame then
		RaidNotice_AddMessage(RaidWarningFrame, big, { r = 1, g = 0.82, b = 0 })
	elseif UIErrorsFrame then
		UIErrorsFrame:AddMessage(big, 1, 0.82, 0)
	end
	pcall(PlaySound, SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959, "Master")
	if FlashClientIcon then pcall(FlashClientIcon) end
end

local function Fire(id, rec, house, low, price, limit)
	queue[#queue + 1] = { id = id, rec = rec, house = house, low = low, price = price, limit = limit }
	if #queue == 1 then C_Timer.After(0.5, function() ns.SafeCall(Flush) end) end
end

---------------------------------------------------------------------------
-- Checking
---------------------------------------------------------------------------
-- Is the item's latest market price past its alert? low, high, price.
local function Past(a, rec)
	local price = rec and ns.Data.Market(rec)
	if not (a and price and (rec.q or 0) > 0) then return false, false end
	return (a.below and price <= a.below) or false, (a.above and price >= a.above) or false, price
end

-- "below" / "above" when the item's at its alert price now, else nil.
function Alerts.Hit(realm, id)
	local a = realm and realm.alerts and realm.alerts[id]
	if not a then return nil end
	local low, high = Past(a, realm.items[id])
	return low and "below" or high and "above" or nil
end

-- How many items are at their alert price, in an auction house ("faction" / "neutral").
function Alerts.Count(house)
	local realm = ns.Realm(house)
	local n = 0
	for id in pairs(realm and realm.alerts or {}) do
		if Alerts.Hit(realm, id) then n = n + 1 end
	end
	return n
end

-- Something may have crossed: the minimap button's count, a moment later (once
-- for a whole scan or sync).
local changePending = false
local function Changed()
	if changePending then return end
	changePending = true
	C_Timer.After(0.5, function()
		changePending = false
		if ns.MinimapButton then ns.SafeCall(ns.MinimapButton.UpdateBadge) end
	end)
end

-- The item's price just changed (realm: ns.Realm(house)).
function Alerts.Check(realm, house, id, rec)
	local a = realm and realm.alerts and realm.alerts[id]
	if not (a and rec) then return end
	local low, high, price = Past(a, rec)
	if low and not a.inBelow then Fire(id, rec, house, true, price, a.below) end
	if high and not a.inAbove then Fire(id, rec, house, false, price, a.above) end
	a.inBelow, a.inAbove = low or nil, high or nil
	Changed()
end

-- After a scan: every item with an alert.
function Alerts.CheckAll(house)
	local realm = ns.Realm(house)
	if not (realm and realm.alerts) then return end
	for id in pairs(realm.alerts) do Alerts.Check(realm, house, id, realm.items[id]) end
end

-- below / above: copper, nil or 0 for none. Tells you straight away if the
-- price is already there.
function Alerts.Set(id, house, below, above)
	local realm = ns.Realm(house)
	if not realm then return end
	below = (below and below > 0) and below or nil
	above = (above and above > 0) and above or nil
	realm.alerts = realm.alerts or {}
	if not (below or above) then
		realm.alerts[id] = nil
		if not next(realm.alerts) then realm.alerts = nil end
		Changed()
		return
	end
	realm.alerts[id] = { below = below, above = above }
	Alerts.Check(realm, house, id, realm.items[id])
end

---------------------------------------------------------------------------
-- The editor: a small panel by the price window's "Set alert" button.
---------------------------------------------------------------------------
local editor

local COINS = {
	{ "Interface\\MoneyFrame\\UI-GoldIcon", 10000, 6, 46 },
	{ "Interface\\MoneyFrame\\UI-SilverIcon", 100, 2, 26 },
	{ "Interface\\MoneyFrame\\UI-CopperIcon", 1, 2, 26 },
}

-- A row of gold / silver / copper boxes; returns get, set.
local function MoneyRow(parent, label, y, boxes)
	local text = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	text:SetPoint("TOPLEFT", 16, y - 4)
	text:SetText(label)
	local row = {}
	local x = 96
	for i, coin in ipairs(COINS) do
		local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
		box:SetSize(coin[4], 20)
		box:SetPoint("TOPLEFT", x, y)
		box:SetAutoFocus(false)
		box:SetNumeric(true)
		box:SetMaxLetters(coin[3])
		local icon = parent:CreateTexture(nil, "ARTWORK")
		icon:SetTexture(coin[1])
		icon:SetSize(13, 13)
		icon:SetPoint("LEFT", box, "RIGHT", 2, 0)
		row[i] = box
		boxes[#boxes + 1] = box
		x = x + coin[4] + 22
	end
	local function Get()
		local v = 0
		for i, coin in ipairs(COINS) do v = v + (tonumber(row[i]:GetText()) or 0) * coin[2] end
		return v
	end
	local function Set(v)
		v = v or 0
		row[1]:SetText(v > 0 and tostring(math.floor(v / 10000)) or "")
		row[2]:SetText(v > 0 and tostring(math.floor(v / 100) % 100) or "")
		row[3]:SetText(v > 0 and tostring(math.floor(v) % 100) or "")
	end
	return Get, Set
end

local function BuildEditor()
	local ok, f = pcall(CreateFrame, "Frame", "FireAuctionAlertEditor", UIParent, "BasicFrameTemplateWithInset")
	if not ok then
		f = CreateFrame("Frame", "FireAuctionAlertEditor", UIParent, "BackdropTemplate")
		f:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 32,
			insets = { left = 11, right = 12, top = 12, bottom = 11 },
		})
		local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", -4, -4)
	end
	f:SetSize(300, 156)
	f:SetFrameStrata("DIALOG")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:EnableMouse(true)
	f:Hide()
	table.insert(UISpecialFrames, "FireAuctionAlertEditor")

	local title = type(f.TitleText) == "table" and f.TitleText or f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	if title ~= f.TitleText then title:SetPoint("TOP", 0, -6) end
	f.title = title

	local head = f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	head:SetPoint("TOPLEFT", 16, -32)
	head:SetText("Alert when the market price is")

	local boxes = {}
	f.getBelow, f.setBelow = MoneyRow(f, "At or below", -54, boxes)
	f.getAbove, f.setAbove = MoneyRow(f, "At or above", -80, boxes)

	local function Save()
		Alerts.Set(f.id, f.house, f.getBelow(), f.getAbove())
		f:Hide()
		if ns.Window then ns.Window.Refresh() end
	end
	for i, box in ipairs(boxes) do
		box:SetScript("OnEnterPressed", Save)
		box:SetScript("OnEscapePressed", function() f:Hide() end)
		box:SetScript("OnTabPressed", function()
			local step = IsShiftKeyDown() and -1 or 1
			boxes[(i - 1 + step) % #boxes + 1]:SetFocus()
		end)
	end

	local save = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	save:SetSize(90, 22)
	save:SetPoint("BOTTOMRIGHT", -14, 14)
	save:SetText(SAVE or "Save")
	save:SetScript("OnClick", Save)
	ns.ClickSound(save)

	local clear = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	clear:SetSize(90, 22)
	clear:SetPoint("RIGHT", save, "LEFT", -6, 0)
	clear:SetText("Remove")
	clear:SetScript("OnClick", function()
		Alerts.Set(f.id, f.house, nil, nil)
		f:Hide()
		if ns.Window then ns.Window.Refresh() end
	end)
	ns.ClickSound(clear)
	f.clear = clear

	editor = f
end

-- Opens the editor for the item, by anchor (toggles if it's already open for it).
function Alerts.Edit(id, house, anchor)
	if not editor then BuildEditor() end
	if editor:IsShown() and editor.id == id and editor.house == house then
		editor:Hide()
		return
	end
	editor.id, editor.house = id, house
	local rec = ns.Data.Get(id, house)
	editor.title:SetText(ns.Data.Name(id, rec) or ("item " .. id))
	local a = Alerts.Get(id, house)
	editor.setBelow(a and a.below)
	editor.setAbove(a and a.above)
	editor.clear:SetEnabled(a ~= nil)
	editor:ClearAllPoints()
	editor:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -4)
	editor:Show()
end

function Alerts.CloseEditor()
	if editor then editor:Hide() end
end
