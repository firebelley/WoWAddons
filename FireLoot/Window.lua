-- The FireLoot window: totals at the top, looted items by value below,
-- Start/Stop and Reset at the bottom. Drag to move.
local _, ns = ...
local Window = ns.Window

local WIDTH, HEIGHT = 300, 400
local ROW_H = 18
local DEFAULT_POINT = { "CENTER", "CENTER", -360, 60 }

local frame
local rows = {}
local itemsValue = 0

local function Clock(s)
	s = math.floor(s)
	return ("%d:%02d:%02d"):format(math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
end

local function Tip(region, title, line)
	region:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(title, 1, 1, 1)
		if line then GameTooltip:AddLine(line, nil, nil, nil, true) end
		GameTooltip:Show()
	end)
	region:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

---------------------------------------------------------------------------
-- Build
---------------------------------------------------------------------------

local stats = {}

local function Stat(key, label, tip, y)
	local line = CreateFrame("Frame", nil, frame)
	line:SetPoint("TOPLEFT", 14, y)
	line:SetPoint("TOPRIGHT", -14, y)
	line:SetHeight(16)
	line.label = line:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	line.label:SetPoint("LEFT")
	line.label:SetText(label)
	line.value = line:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	line.value:SetPoint("RIGHT")
	Tip(line, label, tip)
	stats[key] = line.value
end

local function Row(i)
	if rows[i] then return rows[i] end
	local content = frame.content
	local row = CreateFrame("Button", nil, content)
	row:SetHeight(ROW_H)
	row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
	row:SetPoint("RIGHT", content, "RIGHT")
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	row.icon = row:CreateTexture(nil, "ARTWORK")
	row.icon:SetSize(ROW_H - 2, ROW_H - 2)
	row.icon:SetPoint("LEFT", 2, 0)
	row.value = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	row.value:SetPoint("RIGHT", -2, 0)
	row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	row.name:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
	row.name:SetPoint("RIGHT", row.value, "LEFT", -6, 0)
	row.name:SetJustifyH("LEFT")
	row.name:SetWordWrap(false)
	row:SetScript("OnEnter", function(self)
		local e = self.entry
		if not e then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		if e.link and e.link:find("|H") then
			GameTooltip:SetHyperlink(e.link:match("|H(.-)|h"))
		else
			GameTooltip:SetItemByID(e.id)
		end
		GameTooltip:AddLine(" ")
		GameTooltip:AddDoubleLine(e.auction and "Auction price" or "Vendor price", ns.Money(e.each), 1, 0.82, 0, 1, 1, 1)
		if e.gone > 0 then
			GameTooltip:AddDoubleLine("Looted", e.n + e.gone, 1, 0.82, 0, 1, 1, 1)
			GameTooltip:AddDoubleLine("Destroyed or used", e.gone, 1, 0.82, 0, 1, 1, 1)
		end
		GameTooltip:Show()
	end)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)
	row:SetScript("OnClick", function(self)
		if self.entry and self.entry.link and HandleModifiedItemClick then HandleModifiedItemClick(self.entry.link) end
	end)
	rows[i] = row
	return row
end

local function SavePoint()
	local point, _, rel, x, y = frame:GetPoint()
	ns.db.point = { point, rel, x, y }
end

local function Build()
	frame = CreateFrame("Frame", "FireLootFrame", UIParent, "BackdropTemplate")
	frame:SetSize(WIDTH, HEIGHT)
	frame:SetFrameStrata("MEDIUM")
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true)
	frame:SetMovable(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SavePoint()
	end)
	if frame.SetBackdrop then
		frame:SetBackdrop({
			bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 16,
			insets = { left = 4, right = 4, top = 4, bottom = 4 },
		})
		frame:SetBackdropColor(0.05, 0.05, 0.05, 0.92)
		frame:SetBackdropBorderColor(0.8, 0.6, 0.2, 1)
	end
	local p = ns.db.point or DEFAULT_POINT
	frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])

	local icon = frame:CreateTexture(nil, "ARTWORK")
	icon:SetSize(24, 24)
	icon:SetPoint("TOPLEFT", 10, -10)
	icon:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")

	local title = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 6, 0)
	title:SetText("FireLoot")

	frame.status = frame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	frame.status:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -2)

	local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 0, 0)
	close:SetScript("OnClick", function() Window.Hide() end)

	local y = -42
	Stat("time", "Time", "How long tracking has been on.", y); y = y - 17
	Stat("copper", "Gold looted", "Coins looted.", y); y = y - 17
	Stat("items", "Items", "Looted items at current auction prices. Vendor price if not on the auction house. Destroyed or used items don't count.", y); y = y - 17
	Stat("total", "Total", "Gold looted plus items.", y); y = y - 17
	Stat("hour", "Per hour", "Total per hour of tracking.", y); y = y - 21

	local line = frame:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(0.8, 0.6, 0.2, 0.4)
	line:SetHeight(1)
	line:SetPoint("TOPLEFT", 10, y)
	line:SetPoint("TOPRIGHT", -10, y)
	y = y - 5

	local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 10, y)
	scroll:SetPoint("BOTTOMRIGHT", -30, 40)
	local content = CreateFrame("Frame", nil, scroll)
	content:SetSize(WIDTH - 40, 1)
	scroll:SetScrollChild(content)
	frame.scroll, frame.content = scroll, content

	frame.empty = frame:CreateFontString(nil, "ARTWORK", "GameFontDisable")
	frame.empty:SetPoint("TOP", scroll, "TOP", 10, -20)
	frame.empty:SetText("Nothing looted yet.")

	frame.toggle = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	frame.toggle:SetSize(90, 22)
	frame.toggle:SetPoint("BOTTOMLEFT", 12, 12)
	frame.toggle:SetScript("OnClick", function() ns.SetOn(not ns.char.on) end)

	local reset = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	reset:SetSize(90, 22)
	reset:SetPoint("BOTTOMRIGHT", -12, 12)
	reset:SetText("Reset")
	reset:SetScript("OnClick", function() StaticPopup_Show("FIRELOOT_RESET") end)

	-- The clock ticks once a second while tracking.
	local elapsed = 0
	frame:SetScript("OnUpdate", function(_, dt)
		elapsed = elapsed + dt
		if elapsed < 1 then return end
		elapsed = 0
		if ns.char.on then Window.UpdateClock() end
	end)
end

-- Add a key only; never replace StaticPopupDialogs (taints Blizzard code).
StaticPopupDialogs["FIRELOOT_RESET"] = {
	text = "Clear everything FireLoot has counted?",
	button1 = YES or "Yes",
	button2 = NO or "No",
	OnAccept = function() ns.Reset() end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
}

---------------------------------------------------------------------------
-- Refresh
---------------------------------------------------------------------------

function Window.UpdateClock()
	if not (frame and frame:IsShown()) then return end
	local secs = ns.Elapsed()
	local total = ns.char.copper + itemsValue
	stats.time:SetText(Clock(secs))
	stats.hour:SetText(secs >= 60 and ns.Money(total * 3600 / secs) or "-")
end

function Window.Refresh()
	if not (frame and frame:IsShown()) then return end
	local c = ns.char

	local list = {}
	itemsValue = 0
	for id, it in pairs(c.items) do
		if it.n > 0 then
			local each, auction = ns.UnitValue(id, it.link)
			local e = { id = id, n = it.n, gone = it.gone or 0, link = it.link, each = each, auction = auction, value = each * it.n }
			itemsValue = itemsValue + e.value
			list[#list + 1] = e
		end
	end
	table.sort(list, function(a, b)
		if a.value ~= b.value then return a.value > b.value end
		return a.id < b.id
	end)

	for i, e in ipairs(list) do
		local row = Row(i)
		row.entry = e
		row.icon:SetTexture((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(e.id)) or GetItemIcon(e.id))
		local name = e.link and e.link:gsub("|h%[(.-)%]|h", "|h%1|h") or ("item:" .. e.id)
		row.name:SetText(e.n > 1 and (name .. " |cffffffffx" .. e.n .. "|r") or name)
		row.value:SetText(ns.Money(e.value))
		row:Show()
	end
	for i = #list + 1, #rows do
		rows[i].entry = nil
		rows[i]:Hide()
	end
	frame.content:SetHeight(math.max(1, #list * ROW_H))
	frame.empty:SetShown(next(c.items) == nil)

	stats.copper:SetText(ns.Money(c.copper))
	stats.items:SetText(ns.Money(itemsValue))
	stats.total:SetText(ns.Money(c.copper + itemsValue))
	frame.status:SetText(c.on and "|cff40ff40Tracking|r" or "Stopped")
	frame.toggle:SetText(c.on and "Stop" or "Start")
	Window.UpdateClock()
end

function Window.Show()
	if not frame then Build() end
	frame:Show()
	ns.db.shown = true
	Window.Refresh()
end

function Window.Hide()
	if frame then frame:Hide() end
	ns.db.shown = false
end

function Window.Toggle()
	if frame and frame:IsShown() then Window.Hide() else Window.Show() end
end
