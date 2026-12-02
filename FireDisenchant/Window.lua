-- The profit window (/fde): gear bought to disenchant against what its
-- materials are worth (Ledger.lua), since New session, today, the last 7
-- days or all of it. New session only marks a time (ns.db.sessionStart);
-- nothing is deleted.
local _, ns = ...

local Window = {}
ns.Window = Window

local WIDTH = 320
local ROW_H = 18
local MAX_MATS = 14
local PERIODS = {
	{ "session", "Session", function() return ns.db.sessionStart or 0 end },
	{ "today", "Today", function()
		local t = date("*t")
		return time() - (t.hour * 3600 + t.min * 60 + t.sec)
	end },
	{ "week", "7 days", function() return time() - 7 * 86400 end },
	{ "all", "All", function() return 0 end },
}
local OLD_PERIODS = { "today", "week", "all" } -- ns.db.period was an index into these

local frame, buttons, rows, newSession = nil, {}, {}, nil

local function PeriodIndex()
	local key = ns.db.period
	if type(key) == "number" then key = OLD_PERIODS[key] end
	for i, p in ipairs(PERIODS) do
		if p[1] == key then return i end
	end
	return 1
end

local function Signed(copper)
	copper = math.floor(copper + 0.5)
	if copper == 0 then return ns.Money(0) end
	return (copper > 0 and "|cff40ff40+" or "|cffff5050-") .. ns.Money(math.abs(copper)) .. "|r"
end

local function Row(i)
	local r = rows[i]
	if r then return r end
	r = {}
	local y = -58 - (i - 1) * ROW_H
	r.label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	r.label:SetPoint("TOPLEFT", 16, y)
	r.label:SetJustifyH("LEFT")
	r.label:SetWidth(170)
	r.label:SetWordWrap(false)
	r.count = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	r.count:SetPoint("TOPRIGHT", frame, "TOPLEFT", 214, y)
	r.count:SetJustifyH("RIGHT")
	r.money = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	r.money:SetPoint("TOPRIGHT", -16, y)
	r.money:SetJustifyH("RIGHT")
	rows[i] = r
	return r
end

local function ItemName(id)
	local name, _, quality = C_Item.GetItemInfo(id)
	if not name and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
	local c = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
	name = name or ("item " .. id)
	return c and c.hex and (c.hex .. name .. "|r") or name
end

function Window.Refresh()
	if not (frame and frame:IsShown()) then return end
	local period = PeriodIndex()
	for i, b in ipairs(buttons) do
		if i == period then b:LockHighlight() else b:UnlockHighlight() end
	end
	local s = ns.Ledger.Summary(PERIODS[period][3]())
	local lines = {}
	if PERIODS[period][1] == "session" and ns.db.sessionStart then
		lines[1] = { "|cff999999Since " .. date("%b %d %H:%M", ns.db.sessionStart) .. "|r" }
	end
	for _, line in ipairs({
		{ "Bought", s.bought, ns.Money(s.spent) },
		{ "Disenchanted", s.opened, ns.Money(s.cost) },
		{ "Materials", nil, ns.Money(s.value) },
		{ "Profit", nil, Signed(s.value - s.cost), true },
		{ "Left to disenchant", s.heldN, ns.Money(s.heldCost) },
		{},
	}) do lines[#lines + 1] = line end
	local mats = {}
	for id, count in pairs(s.mats) do
		local market = FireAuction.Price(id)
		mats[#mats + 1] = { id = id, count = count, value = market and market * count * (1 - FireAuction.Cut()) }
	end
	table.sort(mats, function(a, b) return (a.value or 0) > (b.value or 0) end)
	if #mats > 0 then lines[#lines + 1] = { "|cffffd100Materials|r" } end
	for i, m in ipairs(mats) do
		if i > MAX_MATS then
			lines[#lines + 1] = { ("|cff999999%d more|r"):format(#mats - MAX_MATS) }
			break
		end
		lines[#lines + 1] = { ItemName(m.id), m.count, m.value and ns.Money(m.value) or "|cff999999no price|r" }
	end
	if s.bought == 0 and s.opened == 0 then
		lines[#lines + 1] = { "|cff999999Gear you buy on the auction house shows here.|r" }
	end
	for i, line in ipairs(lines) do
		local r = Row(i)
		r.label:SetText(line[1] or "")
		r.label:SetWidth(line[2] == nil and line[3] == nil and (WIDTH - 32) or 170)
		r.count:SetText(line[2] and tostring(line[2]) or "")
		r.money:SetText(line[3] or "")
		local font = line[4] and "GameFontNormal" or "GameFontHighlight"
		r.label:SetFontObject(font)
		r.label:Show(); r.count:Show(); r.money:Show()
	end
	for i = #lines + 1, #rows do
		rows[i].label:Hide(); rows[i].count:Hide(); rows[i].money:Hide()
	end
	frame:SetHeight(58 + #lines * ROW_H + 44) -- room for New session under the rows
end

local function Build()
	local ok, f = pcall(CreateFrame, "Frame", "FireDisenchantFrame", UIParent, "BasicFrameTemplateWithInset")
	if not ok then
		f = CreateFrame("Frame", "FireDisenchantFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate")
		if f.SetBackdrop then
			f:SetBackdrop({
				bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
				edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
				tile = true, tileSize = 32, edgeSize = 32,
				insets = { left = 11, right = 12, top = 12, bottom = 11 },
			})
		end
		local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", -4, -4)
	end
	frame = f
	f:SetSize(WIDTH, 200)
	f:SetFrameStrata("HIGH")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, rel, x, y = self:GetPoint()
		ns.db.point = { point, rel, x, y }
	end)
	local p = ns.db.point or { "CENTER", "CENTER", 0, 0 }
	f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
	f:Hide()
	table.insert(UISpecialFrames, "FireDisenchantFrame")
	f:SetScript("OnShow", Window.Refresh)

	local title = type(f.TitleText) == "table" and f.TitleText or f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	if title ~= f.TitleText then title:SetPoint("TOP", 0, -8) end
	title:SetText("Disenchant profit")

	local function Click()
		if PlaySound and SOUNDKIT then PlaySound(SOUNDKIT.IG_MAINMENU_OPTION) end
	end
	local width = (WIDTH - 32 - 4 * (#PERIODS - 1)) / #PERIODS
	for i, period in ipairs(PERIODS) do
		local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
		b:SetSize(width, 22)
		b:SetPoint("TOPLEFT", 16 + (i - 1) * (width + 4), -28)
		b:SetText(period[2])
		b:SetScript("OnClick", function()
			ns.db.period = period[1]
			Click()
			Window.Refresh()
		end)
		buttons[i] = b
	end

	newSession = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	newSession:SetSize(120, 22)
	newSession:SetPoint("BOTTOM", 0, 14)
	newSession:SetText("New session")
	newSession:SetScript("OnClick", function()
		ns.db.sessionStart = time()
		ns.db.period = "session"
		Click()
		Window.Refresh()
	end)
end

function Window.Toggle()
	if not ns.db then return end
	if not frame then Build() end
	frame:SetShown(not frame:IsShown())
end

-- Material names arrive a moment after they're first asked for (this fires
-- for every item the game loads, so once a moment at most).
local waiting = false
ns.On("GET_ITEM_INFO_RECEIVED", function()
	if waiting or not (frame and frame:IsShown()) then return end
	waiting = true
	C_Timer.After(0.5, function()
		waiting = false
		Window.Refresh()
	end)
end)
