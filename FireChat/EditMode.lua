-- The chat background's opacity, in Edit Mode: a slider above the game's own
-- Chat Frame settings, there while the chat frame is selected.
--   Beside the game's window, never in it: the game lays out what's in there,
--   and anything of ours would taint that. (Above, as FireMove's box is below.)
--   Like the game's settings, a change waits for Edit Mode's Save; Revert All
--   Changes, or leaving without saving, puts it back. Left with only ours
--   unsaved (the game doesn't ask then), our own box asks.
local _, ns = ...
local EditMode = {}
ns.EditMode = EditMode

local STEP = 5 -- percent
local strip, ask
local loading -- the slider is being set, not dragged
local dirty   -- shown, not saved yet
local stash   -- { alpha } just before a revert (see Made)

-- The Fire addons' unsaved Edit Mode changes: { [addon] = true }. Shared, so
-- each one keeps the game's Save and Revert buttons on for the others' too.
FireEditModeUnsaved = FireEditModeUnsaved or {}

local function SyncButtons()
	FireEditModeUnsaved.FireChat = dirty or nil
	local m = EditModeManagerFrame
	if not (m and m.HasActiveChanges) then return end
	local on = m:HasActiveChanges() and true or false
	for _, v in pairs(FireEditModeUnsaved) do
		if v then on = true end
	end
	if m.SaveChangesButton then m.SaveChangesButton:SetEnabled(on) end
	if m.RevertAllChangesButton then m.RevertAllChangesButton:SetEnabled(on) end
end

local function Percent() return math.floor(ns.GetBackgroundAlpha() * 100 + 0.5) end

local function RefreshSlider()
	if not (strip and strip:IsShown()) then return end
	loading = true
	strip.slider:Init(Percent(), 0, 100, 100 / STEP, strip.formatters)
	loading = false
end

local function Changed(alpha)
	ns.ShowBackground(alpha)
	dirty = alpha ~= ns.db.bgAlpha
	SyncButtons()
end

local function Commit()
	ns.db.bgAlpha = ns.ShownBackground()
	dirty = false
	SyncButtons()
end

local function Revert()
	if not dirty then return end
	dirty = false
	ns.ShowBackground(ns.db.bgAlpha)
	RefreshSlider()
	SyncButtons()
end

---------------------------------------------------------------------------
-- Left Edit Mode with only ours unsaved. Our own box, not the game's popups:
-- writing to those taints the Escape key.
---------------------------------------------------------------------------
local function Ask(alpha)
	if not ask then
		ask = CreateFrame("Frame", "FireChatUnsaved", UIParent, "BackdropTemplate")
		ask:SetSize(330, 96)
		ask:SetFrameStrata("DIALOG")
		ask:EnableMouse(true)
		ask:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 32,
			insets = { left = 11, right = 12, top = 12, bottom = 11 },
		})
		local text = ask:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		text:SetPoint("TOP", 0, -22)
		text:SetWidth(290)
		text:SetText("Save your chat background change?")
		local function Button(label, point, x, onClick)
			local b = CreateFrame("Button", nil, ask, "UIPanelButtonTemplate")
			b:SetSize(120, 22)
			b:SetPoint(point, ask, "BOTTOM", x, 18)
			b:SetText(label)
			b:SetScript("OnClick", onClick)
		end
		Button(SAVE or "Save", "BOTTOMRIGHT", -6, function()
			ask:Hide()
			ns.ShowBackground(ask.alpha)
			Commit()
		end)
		Button("Discard", "BOTTOMLEFT", 6, function() ask:Hide() end)
	end
	ask.alpha = alpha
	ask:ClearAllPoints()
	ask:SetPoint("TOP", 0, -135)
	ask:Show()
	-- Under the other Fire addons' boxes, once they've had their turn to ask.
	C_Timer.After(0, function()
		for _, name in ipairs({ "FireMoveUnsaved", "FireEditModeUnsavedBox" }) do
			local other = _G[name]
			if other and other:IsShown() then
				ask:ClearAllPoints()
				ask:SetPoint("TOP", other, "BOTTOM", 0, -6)
			end
		end
	end)
end

-- Revert All Changes, or leaving Edit Mode (the game reverts what's unsaved).
local function Reverted()
	if not dirty then return end
	local alpha = ns.ShownBackground()
	stash = { alpha }
	C_Timer.After(0, function() stash = nil end)
	Revert()
	local m, theirs = EditModeManagerFrame, EditModeUnsavedChangesDialog
	if not m:IsEditModeActive() and not (theirs and theirs:IsShown()) then Ask(alpha) end
end

-- A new layout, which is also how Save works on a preset one: the game reverts
-- first, then saves. What was unsaved is saved with it (not for imports).
local function Made(_, _, _, _, imported)
	if stash and not imported then
		ns.ShowBackground(stash[1])
		Commit()
	end
end

---------------------------------------------------------------------------
-- The slider
---------------------------------------------------------------------------
-- As the game does for its opacity sliders: the yellow box is out of the way
-- while the mouse is on ours, so the background can be seen.
local function Peek(on)
	local sel = DEFAULT_CHAT_FRAME.Selection
	if strip.peek == on or not sel then return end
	strip.peek = on
	sel:SetAlpha(on and 0 or 1)
end

local function CreateStrip(dialog)
	strip = CreateFrame("Frame", "FireChatEditStrip", UIParent)
	strip:Hide()
	strip:SetFrameStrata("DIALOG")
	strip:SetFrameLevel(200)
	strip:SetClampedToScreen(true)
	strip:SetPoint("BOTTOMLEFT", dialog, "TOPLEFT")
	strip:SetPoint("BOTTOMRIGHT", dialog, "TOPRIGHT")
	strip:SetHeight(60)
	strip:EnableMouse(true)
	local ok, border = pcall(CreateFrame, "Frame", nil, strip, "DialogBorderTranslucentTemplate")
	if ok then border:SetAllPoints() end

	-- Sized and placed as the game's rows, to line up with Width and Height.
	local label = strip:CreateFontString(nil, "ARTWORK", "GameFontHighlightMedium")
	label:SetSize(100, 32)
	label:SetJustifyH("LEFT")
	label:SetPoint("LEFT", 20, 0)
	label:SetText("Background")
	local s = CreateFrame("Frame", nil, strip, "MinimalSliderWithSteppersTemplate")
	strip.slider = s
	s:SetSize(200, 32)
	s:SetPoint("LEFT", label, "RIGHT", 5, 0)
	local right = MinimalSliderWithSteppersMixin.Label.Right
	strip.formatters = {
		[right] = CreateMinimalSliderFormatter(right, function(v) return ("%d%%"):format(v + 0.5) end),
	}
	s:RegisterCallback(MinimalSliderWithSteppersMixin.Event.OnValueChanged, function(_, v)
		if loading then return end
		Changed(math.floor(v / STEP + 0.5) * STEP / 100)
	end, strip)

	strip:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Background", 1, 1, 1)
		GameTooltip:AddLine("0% is see-through, 100% is solid.", nil, nil, nil, true)
		GameTooltip:Show()
	end)
	strip:SetScript("OnLeave", function() GameTooltip:Hide() end)
	strip:SetScript("OnUpdate", function()
		Peek(strip:IsMouseOver() or s.Slider:IsDraggingThumb() or false)
	end)
	strip:SetScript("OnHide", function() Peek(false) end)
end

-- Edit Mode selected something: ours shows for the chat frame only.
local function Selected(dialog)
	strip:SetShown(dialog.attachedToSystem == DEFAULT_CHAT_FRAME)
	RefreshSlider()
end

function EditMode.Init()
	local m, dialog = EditModeManagerFrame, EditModeSystemSettingsDialog
	if strip or not (m and m.RevertAllChanges and dialog and dialog.AttachToSystemFrame) then return end
	CreateStrip(dialog)
	hooksecurefunc(dialog, "AttachToSystemFrame", Selected)
	dialog:HookScript("OnHide", function() strip:Hide() end)
	hooksecurefunc(m, "SaveLayouts", Commit)
	hooksecurefunc(m, "RevertAllChanges", Reverted)
	-- Its button calls the game's own function directly (bound when Edit Mode
	-- loaded), not through the hook above: its click too.
	if m.RevertAllChangesButton then m.RevertAllChangesButton:HookScript("OnClick", Reverted) end
	hooksecurefunc(m, "MakeNewLayout", Made)
	-- The Chat Frame window's own Revert Changes.
	hooksecurefunc(m, "RevertSystemChanges", function(_, frame)
		if frame == DEFAULT_CHAT_FRAME then Revert() end
	end)
	-- The game turns its buttons off when it has nothing unsaved: on again for ours.
	hooksecurefunc(m, "SetHasActiveChanges", SyncButtons)
	EventRegistry:RegisterCallback("EditMode.Enter", function() if ask then ask:Hide() end end, EditMode)
end
