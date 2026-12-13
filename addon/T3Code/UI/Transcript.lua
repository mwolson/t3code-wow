-- Right side of the window: the selected thread's conversation, what the agent is
-- doing right now, and anything it is waiting on you for.

local _, ns = ...
local UI = ns.UI

local T = {}
ns.Transcript = T

T.echo = {}      -- threadId -> { text, at, after } sent but not yet in a snapshot
T.answers = {}   -- requestId -> { [questionId] = { value = true, ... } }
T.pendingCopy = {} -- cmdId -> { ed, owner } awaiting desktop clipboard result

local QUICK_REPLIES = {
	"Carry on.",
	"Looks good, thanks.",
	"Explain that more simply.",
	"Try a different approach.",
}

local BODY_FONT = "GameFontHighlight"
local CODE_FONT = "GameFontHighlightSmall"
local PAD_X = 10
local copyListed -- UISpecialFrames only wants the copy panel's name once, across rebuilds

---------------------------------------------------------------------------
-- Measuring text so rows get the right height

local measurer
local BODY_SPACING = 2

local function Measure(text, width, font, spacing)
	if not measurer then
		measurer = UIParent:CreateFontString(nil, "BACKGROUND", BODY_FONT)
		measurer:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -5000, 5000)
		measurer:SetJustifyH("LEFT")
		measurer:SetAlpha(0)
	end
	measurer:SetFontObject(font or BODY_FONT)
	measurer:SetSpacing(spacing or 0)
	measurer:SetWidth(width)
	measurer:SetText(text)
	return math.ceil(measurer:GetStringHeight())
end

function T:BodyWidth()
	local w = self.scrollBox and self.scrollBox:GetWidth() or 560
	if w < 100 then w = 560 end
	return w - PAD_X * 2 - 26
end

function T:CodeBodyWidth()
	return math.max(80, self:BodyWidth() - 16)
end

function T:CanCopyToClipboard()
	local b = ns.Store.data.bridge
	return type(b) == "table" and type(b.clip) == "string" and b.clip ~= "" and true or false
end

function T:IsRecentlyCopied(copyKey)
	return copyKey ~= nil and self.copiedKey == copyKey and self.copiedUntil ~= nil and GetTime() < self.copiedUntil
end

local function JoinPartsText(parts)
	local out = {}
	for _, part in ipairs(parts or {}) do
		if part.k == "c" then
			table.insert(out, "(code block)")
		elseif part.t and part.t ~= "" then
			table.insert(out, part.t)
		end
	end
	return table.concat(out, "\n")
end

function T:MessageText(m)
	if not m then return "" end
	if m.t and m.t ~= "" then return m.t end
	if m.p then return JoinPartsText(m.p) end
	return ""
end

function T:PlanText(v)
	if not v then return "" end
	if v.plan and v.plan ~= "" then return v.plan end
	if v.pp then return JoinPartsText(v.pp) end
	return ""
end

function T:CopyBoxOpen()
	return self.copyPanel and self.copyPanel:IsShown() and self.copyPanel or nil
end

function T:OpenCopyBox(ed, owner)
	if not ed then return end
	local parent = ns.Main and ns.Main.frame or UIParent
	local p = self.copyPanel
	if not p then
		local theme = ns.Theme.Get()
		p = CreateFrame("Frame", "T3CodeCopyPanel", parent)
		p:SetFrameStrata("FULLSCREEN_DIALOG")
		p:SetToplevel(true)
		p:SetSize(560, 340)
		p:SetPoint("CENTER", parent, "CENTER", 0, 0)
		p:SetMovable(true)
		p:EnableMouse(true)
		p:SetClampedToScreen(true)
		local bg = p:CreateTexture(nil, "BACKGROUND")
		if theme then
			ns.Theme.Paint(bg, theme.overlay)
			bg:SetAllPoints()
			ns.Theme.Edges(p, theme.popupBorder)
		else
			bg:SetAtlas("common-dropdown-bg")
			bg:SetPoint("TOPLEFT", -10, 3)
			bg:SetPoint("BOTTOMRIGHT", 10, -3)
			bg:SetAlpha(0.95)
			if not bg:GetAtlas() then bg:SetColorTexture(0.05, 0.05, 0.05, 0.95) end
			local solid = p:CreateTexture(nil, "BACKGROUND", nil, -1)
			solid:SetAllPoints()
			solid:SetColorTexture(0.03, 0.03, 0.03, 1)
		end

		local drag = CreateFrame("Frame", nil, p)
		drag:SetPoint("TOPLEFT", 0, 0)
		drag:SetPoint("TOPRIGHT", 0, 0)
		drag:SetHeight(30)
		drag:EnableMouse(true)
		drag:RegisterForDrag("LeftButton")
		drag:SetScript("OnDragStart", function() p:StartMoving() end)
		drag:SetScript("OnDragStop", function() p:StopMovingOrSizing() end)

		p.Title = UI.Text(p, "GameFontNormal", "LEFT")
		p.Title:SetPoint("TOPLEFT", 14, -10)
		p.Title:SetPoint("RIGHT", -14, 0)
		p.Title:SetWordWrap(false)

		local inset = UI.Inset(p)
		inset:SetPoint("TOPLEFT", 12, -32)
		inset:SetPoint("BOTTOMRIGHT", -12, 42)
		p.Inset = inset

		local box = CreateFrame("Frame", nil, inset, theme and "T3CodeCopyBoxModernTemplate" or "T3CodeCopyBoxTemplate")
		box:SetPoint("TOPLEFT", 8, -6)
		box:SetPoint("BOTTOMRIGHT", -8, 6)
		box:RegisterCallback("OnEscapePressed", function() p:Hide() end, T)
		p.Box = box

		p.Close = UI.Button(p, "Close", 72, function() p:Hide() end)
		p.Close:SetPoint("BOTTOMRIGHT", -12, 10)
		p.SelectAll = UI.Button(p, "Select all", 86, function()
			local eb = p.Box:GetEditBox()
			if eb then
				eb:SetFocus()
				eb:HighlightText()
			end
		end)
		p.SelectAll:SetPoint("RIGHT", p.Close, "LEFT", -6, 0)
		p.CopyClip = UI.Button(p, "Copy to clipboard", 132, function()
			if p.ed then
				T:CopyBlock(p.ed, p.owner)
				p:Hide()
			end
		end, true)
		p.CopyClip:SetPoint("RIGHT", p.SelectAll, "LEFT", -6, 0)

		p.Hint = UI.Text(p, "GameFontDisableSmall", "LEFT")
		p.Hint:SetPoint("BOTTOMLEFT", 14, 16)
		p.Hint:SetPoint("RIGHT", p.CopyClip, "LEFT", -8, 0)
		p.Hint:SetWordWrap(false)

		p:SetScript("OnHide", function(self)
			local eb = self.Box and self.Box:GetEditBox()
			if eb then eb:ClearFocus() end
			ns:Fire("CopyBoxClosed", self.owner)
		end)
		p:Hide()
		if not copyListed then
			tinsert(UISpecialFrames, "T3CodeCopyPanel")
			copyListed = true
		end
		self.copyPanel = p
	end
	p.ed = ed
	p.owner = owner
	local label = ed.lang and ed.lang ~= "" and ("Copy " .. ed.lang) or "Copy code"
	p.Title:SetText(label)
	local canClip = self:CanCopyToClipboard() and ed.msgKey ~= nil and ed.blockN ~= nil
	p.CopyClip:SetShown(canClip)
	p.Hint:ClearAllPoints()
	p.Hint:SetPoint("BOTTOMLEFT", 14, 16)
	p.Hint:SetPoint("RIGHT", canClip and p.CopyClip or p.SelectAll, "LEFT", -8, 0)
	local keyHint = (IsMacClient and IsMacClient() and "Cmd+C" or "Ctrl+C") .. " to copy · Esc to close"
	if ed.truncated then
		keyHint = canClip and (keyHint .. " · truncated here, use Copy to clipboard for all") or (keyHint .. " · truncated")
	end
	p.Hint:SetText(keyHint)
	p.Box:SetText(ed.raw or "")
	p:Show()
	local eb = p.Box:GetEditBox()
	if eb then
		eb:SetCursorPosition(0)
		eb:SetFocus()
		eb:HighlightText()
	end
	PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
	ns:Fire("CopyBoxOpened", p)
end

function T:CopyBlock(ed, owner)
	if not ed then return end
	if not self:CanCopyToClipboard() or not ed.threadId or not ed.msgKey or not ed.blockN then
		self:OpenCopyBox(ed, owner)
		return
	end
	local cmd = ns.Transport:Send("copy", ed.threadId, ed.msgKey, tostring(ed.blockN))
	if not cmd then
		self:OpenCopyBox(ed, owner)
		return
	end
	self.pendingCopy[cmd] = { ed = ed, owner = owner }
	self.copiedKey = ed.copyKey
	self.copiedUntil = GetTime() + 2
	PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
	self:ShowCopied()
	C_Timer.After(2.1, function()
		if T.copiedKey == ed.copyKey and T.copiedUntil and GetTime() >= T.copiedUntil then
			T.copiedKey = nil
			T:ShowCopied()
		end
	end)
end

---------------------------------------------------------------------------
-- Element initializers

-- A reply's speaker turns red while that reply is read aloud, and a click on it then
-- stops the reading.
local function ShowSpeak(button, m)
	button.reading = ns.Reading(ns.ReadingKey(ns.viewId, m.n))
	UI.TintActive(button.Icon, button.reading)
end

local function QueueReflow(ed, needed)
	if needed > (ed.height or 0) + 1 then
		ed.height = needed
		if ed.fixKey then T.heightFix[ed.fixKey] = needed end
		if not T.reflowQueued then
			T.reflowQueued = true
			C_Timer.After(0, function()
				T.reflowQueued = nil
				T:Reflow()
			end)
		end
	end
end

local function ShowCopiedButton(button, ed)
	if not button or not ed then return end
	button:SetText(T:IsRecentlyCopied(ed.copyKey) and "Copied" or "Copy")
end

local function InitMessage(frame, ed)
	if not frame.Body then
		frame.Label = frame:CreateFontString(nil, "ARTWORK", UI.Font("GameFontNormalSmall"))
		frame.Label:SetPoint("TOPLEFT", PAD_X, -6)
		frame.Body = frame:CreateFontString(nil, "ARTWORK", UI.Font(BODY_FONT))
		frame.Body:SetPoint("TOPLEFT", frame.Label, "BOTTOMLEFT", 0, -4)
		frame.Body:SetJustifyH("LEFT")
		frame.Body:SetJustifyV("TOP")
		frame.Body:SetSpacing(BODY_SPACING)
		frame.Speak = UI.IconButton(frame, "voicechat-icon-speaker", 18, nil, nil)
		frame.Speak.Background:Hide()
		frame.Speak:SetPoint("TOPRIGHT", -6, -4)
		frame.Speak:SetAlpha(0.8)
		UI.Tooltip(frame.Speak, function(self) return self.reading and "Stop reading aloud" or "Read aloud" end)
		frame.Time = frame:CreateFontString(nil, "ARTWORK", UI.Font("GameFontDisableSmall"))
		frame.Time:SetPoint("RIGHT", frame.Speak, "LEFT", -6, 0)
	end
	local m = ed.msg
	if m.r == "u" then
		frame.Label:SetText(ns.Color("gold", ed.echo and "You  |cff9d9d9d(sending…)|r" or "You"))
	else
		frame.Label:SetText(ns.Color("agent", "Agent") .. (m.live and ns.Color("grey", "  writing…") or ""))
	end
	frame.Time:SetText(m.at and date("%H:%M", m.at) or "")
	frame.Speak:SetShown(m.r == "a")
	frame.Speak:SetScript("OnClick", function()
		if ns.Reading(ns.ReadingKey(ns.viewId, m.n)) then ns.Hush() else ns.Speak(T:MessageText(m), ns.viewId, m.n) end
	end)
	ShowSpeak(frame.Speak, m)
	if ed.headerOnly then
		frame.Body:SetText("")
		frame.Body:Hide()
		return
	end
	frame.Body:Show()
	frame.Body:SetWidth(T:BodyWidth())
	frame.Body:SetText(ns.Theme.Markup(ed.text or m.t or ""))
	-- If the real text is taller than estimated (font or scale differences), grow the
	-- row and lay the list out again rather than letting the next row overlap it.
	QueueReflow(ed, 34 + math.ceil(frame.Body:GetStringHeight()))
end

local function InitCont(frame, ed)
	if not frame.Body then
		frame.Body = frame:CreateFontString(nil, "ARTWORK", UI.Font(BODY_FONT))
		frame.Body:SetPoint("TOPLEFT", PAD_X, -2)
		frame.Body:SetJustifyH("LEFT")
		frame.Body:SetJustifyV("TOP")
		frame.Body:SetSpacing(BODY_SPACING)
	end
	frame.Body:SetWidth(T:BodyWidth())
	frame.Body:SetText(ns.Theme.Markup(ed.text or ""))
	QueueReflow(ed, 8 + math.ceil(frame.Body:GetStringHeight()))
end

local function InitCode(frame, ed)
	if not frame.Box then
		local theme = ns.Theme.Get()
		local box = CreateFrame("Frame", nil, frame)
		box:SetPoint("TOPLEFT", PAD_X, -2)
		box:SetPoint("BOTTOMRIGHT", -(PAD_X + 26), 2)
		if theme then
			local bg = ns.Theme.Solid(box, theme.panel)
			bg:SetAllPoints()
			ns.Theme.Edges(box, theme.hairline)
			local rule = ns.Theme.Solid(box, theme.hairline, "ARTWORK")
			rule:SetHeight(1)
			rule:SetPoint("TOPLEFT", 1, -26)
			rule:SetPoint("TOPRIGHT", -1, -26)
		else
			local bg = box:CreateTexture(nil, "BACKGROUND")
			bg:SetColorTexture(0.04, 0.04, 0.07, 0.6)
			bg:SetAllPoints()
			local borderColor = { 0.45, 0.38, 0.25, 0.55 }
			ns.Theme.Edges(box, borderColor)
			local rule = ns.Theme.Solid(box, borderColor, "ARTWORK")
			rule:SetHeight(1)
			rule:SetPoint("TOPLEFT", 1, -26)
			rule:SetPoint("TOPRIGHT", -1, -26)
		end
		frame.Box = box

		frame.Lang = box:CreateFontString(nil, "ARTWORK", UI.Font("GameFontDisableSmall"))
		frame.Lang:SetPoint("TOPLEFT", 8, -7)
		frame.Lang:SetJustifyH("LEFT")

		frame.Copy = UI.Button(box, "Copy", 58)
		frame.Copy:SetHeight(20)
		frame.Copy:SetPoint("TOPRIGHT", -4, -3)
		frame.Copy:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		UI.Tooltip(frame.Copy, function()
			return T:CanCopyToClipboard() and "Copy to clipboard" or "Copy block"
		end, function()
			if T:CanCopyToClipboard() then
				return "Copies this block straight to your clipboard. Right-click to open it in a text box."
			end
			return "Open this block in a text box so you can copy it (Ctrl+C)."
		end)

		frame.Select = UI.Button(box, "Select", 58)
		frame.Select:SetHeight(20)
		frame.Select:SetPoint("RIGHT", frame.Copy, "LEFT", -4, 0)
		UI.Tooltip(frame.Select, "Open copy box", "Show this block in a text box so you can select and copy it manually.")

		frame.Body = box:CreateFontString(nil, "ARTWORK", UI.Font(CODE_FONT))
		frame.Body:SetPoint("TOPLEFT", 8, -32)
		frame.Body:SetJustifyH("LEFT")
		frame.Body:SetJustifyV("TOP")
		frame.Body:SetSpacing(BODY_SPACING)
		if theme then
			ns.Theme.SetText(frame.Body, theme.text)
		else
			frame.Body:SetTextColor(0.66, 0.78, 0.98)
		end
	end
	frame.Lang:SetText(ed.lang and ed.lang ~= "" and ed.lang or "code")
	local canClip = T:CanCopyToClipboard()
	frame.Select:SetShown(canClip)
	frame.Copy.ed = ed
	frame.Select.ed = ed
	frame.Copy:SetScript("OnClick", function(self, button)
		if button == "RightButton" or not T:CanCopyToClipboard() then
			T:OpenCopyBox(ed, self)
		else
			T:CopyBlock(ed, self)
		end
	end)
	frame.Select:SetScript("OnClick", function(self)
		T:OpenCopyBox(ed, self)
	end)
	ShowCopiedButton(frame.Copy, ed)
	frame.Body:SetWidth(T:CodeBodyWidth())
	frame.Body:SetText(ed.display or "")
	QueueReflow(ed, 42 + math.ceil(frame.Body:GetStringHeight()))
end

local function InitNote(frame, ed)
	if not frame.Text then
		frame.Icon = frame:CreateTexture(nil, "ARTWORK")
		frame.Icon:SetSize(16, 16)
		frame.Icon:SetPoint("TOPLEFT", PAD_X, -6)
		frame.Text = frame:CreateFontString(nil, "ARTWORK", UI.Font("GameFontNormal"))
		frame.Text:SetPoint("TOPLEFT", frame.Icon, "TOPRIGHT", 6, 0)
		frame.Text:SetJustifyH("LEFT")
		frame.Text:SetJustifyV("TOP")
		frame.Anim = frame.Icon:CreateAnimationGroup()
		local rot = frame.Anim:CreateAnimation("Rotation")
		rot:SetDegrees(-360)
		rot:SetDuration(1.4)
		frame.Anim:SetLooping("REPEAT")
	end
	frame.Text:SetWidth(T:BodyWidth() - 22)
	local text = ed.text
	if ed.since then text = string.format("%s  |cff9d9d9d(%s)|r", text, ns.Duration(time() - ed.since)) end
	frame.Text:SetText(ns.Theme.Markup(text))
	local theme = ns.Theme.Get()
	if theme then ns.Theme.SetText(frame.Text, theme.text) end
	local mark = ed.icon or "common-icon-forwardarrow"
	if not UI.SetIcon(frame.Icon, mark, 16) then frame.Icon:SetAtlas(mark) end
	if ed.spin then frame.Anim:Play() else frame.Anim:Stop() end
end

local function InitOption(button, ed)
	if not button.Label then
		button.Bullet = button:CreateTexture(nil, "ARTWORK")
		button.Bullet:SetSize(10, 10)
		button.Bullet:SetPoint("LEFT", PAD_X + 6, 0)
		button.Label = button:CreateFontString(nil, "ARTWORK", UI.Font("GameFontNormal"))
		button.Label:SetPoint("LEFT", button.Bullet, "RIGHT", 8, 0)
		button.Label:SetPoint("RIGHT", -8, 0)
		button.Label:SetJustifyH("LEFT")
		button.Label:SetWordWrap(false)
		local hl = button:CreateTexture(nil, "HIGHLIGHT")
		local theme = ns.Theme.Get()
		if theme then
			ns.Theme.Paint(hl, theme.hover)
		else
			hl:SetAtlas("Options_List_Hover")
			hl:SetAlpha(0.5)
		end
		hl:SetAllPoints()
		button:SetScript("OnEnter", function(self)
			if not self.desc or self.desc == "" then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(self.Label:GetText(), 1, 0.82, 0)
			GameTooltip:AddLine(self.desc, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		button:SetScript("OnLeave", function() GameTooltip:Hide() end)
	end
	button.desc = ed.desc
	local theme = ns.Theme.Get()
	if ed.checked ~= nil then
		if theme then
			-- The kit's check box, square: the accent when checked, the control's
			-- border color when not.
			ns.Theme.Paint(button.Bullet, ed.checked and theme.accent or theme.controlBorder)
			button.Bullet:SetSize(10, 10)
		else
			button.Bullet:SetTexture(ed.checked and "Interface\\Buttons\\UI-CheckBox-Check" or "Interface\\Buttons\\UI-CheckBox-Up")
			button.Bullet:SetSize(16, 16)
		end
	else
		button.Bullet:SetTexture("Interface\\Buttons\\WHITE8X8")
		if theme then
			-- A short accent mark. A white square sat in the same colour as the words.
			ns.Theme.Paint(button.Bullet, theme.accent)
			button.Bullet:SetSize(3, 10)
		else
			button.Bullet:SetVertexColor(0.9, 0.9, 0.9)
			button.Bullet:SetSize(7, 7)
		end
	end
	button.Label:SetText(ed.label)
	if theme then
		button.Label:SetFontObject(ed.primary and "T3ModernBodyBold" or "T3ModernBody")
		ns.Theme.SetText(button.Label, ed.primary and theme.text or theme.muted)
	elseif ed.primary then
		button.Label:SetTextColor(1, 1, 1)
	else
		button.Label:SetTextColor(NORMAL_FONT_COLOR:GetRGB())
	end
	button:SetScript("OnClick", function()
		PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		ed.onClick()
	end)
end

---------------------------------------------------------------------------

function T:Create(parent, header, composer)
	local inset
	if ns.Theme.Get() then
		-- The conversation sits on the window's own ground;
		-- the composer below is the panel.
		inset = CreateFrame("Frame", nil, parent)
	else
		inset = UI.Inset(parent)
	end
	inset:SetPoint("TOPLEFT", header, "BOTTOMLEFT", -2, -4)
	inset:SetPoint("BOTTOMRIGHT", composer, "TOPRIGHT", 0, 4)
	self.inset, self.header, self.top = inset, header, header

	local scrollBox = CreateFrame("Frame", nil, inset, "WowScrollBoxList")
	scrollBox:SetPoint("TOPLEFT", 4, -4)
	scrollBox:SetPoint("BOTTOMRIGHT", -20, 4)
	local scrollBar = CreateFrame("EventFrame", nil, inset, "MinimalScrollBar")
	scrollBar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", 4, 0)
	scrollBar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 4, 0)

	local view = CreateScrollBoxListLinearView(4, 8, 0, 0, 4)
	view:SetElementFactory(function(factory, ed)
		if ed.kind == "msg" then factory("T3CodeMessageRowTemplate", InitMessage)
		elseif ed.kind == "cont" then factory("T3CodeContRowTemplate", InitCont)
		elseif ed.kind == "code" then factory("T3CodeCodeRowTemplate", InitCode)
		elseif ed.kind == "option" then factory("T3CodeOptionRowTemplate", InitOption)
		else factory("T3CodeNoteRowTemplate", InitNote) end
	end)
	view:SetElementExtentCalculator(function(_, ed) return ed.height or 24 end)
	ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, view)
	UI.StyleScrollBar(scrollBar)
	self.scrollBox, self.scrollBar, self.view = scrollBox, scrollBar, view

	scrollBox:SetScript("OnSizeChanged", function() T:Relayout() end)
end

-- Drop the conversation's frames: the window is being rebuilt under another design.
function T:Teardown()
	if self.copyPanel then
		self.copyPanel:Hide()
		self.copyPanel = nil
	end
	self.inset, self.header, self.top = nil, nil, nil
	self.scrollBox, self.scrollBar, self.view = nil, nil, nil
	self.key, self.dp = nil, nil
	self.copiedKey, self.copiedUntil = nil, nil
end

-- What the conversation hangs under: the header, or the family bar while it's shown.
function T:SetTop(anchor)
	anchor = anchor or self.header
	if anchor == self.top then return end
	self.top = anchor
	self.inset:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", -2, -4)
end

function T:Relayout()
	self.key = nil
	if ns.Main.frame and ns.Main.frame:IsShown() then self:Refresh() end
end

-- The bridge reformats messages (markdown, escapes), so the echo is matched by
-- time, not text: it goes once a message of yours arrives that is newer than the
-- newest message shown when you sent it. Both times come from T3 Code's clock.
-- (Message numbers won't do: T3 Code sends a bounded window and renumbers it.)
function T:AddLocalEcho(threadId, text)
	local after
	local v = ns.Store.data.view
	if v and v.id == threadId and not v.loading then
		after = 0
		for _, m in ipairs(v.msgs or {}) do
			if type(m.at) == "number" and m.at > after then after = m.at end
		end
	end
	self.echo[threadId] = { text = text, at = time(), after = after }
	self.followBottom = true
	self:Refresh(true)
end

---------------------------------------------------------------------------
-- Building the element list

T.heightFix = {} -- corrected row heights, by text and width

-- Without the thread's messages at send time, compare with this PC's clock, with
-- slack for a T3 Code server whose clock differs.
local function EchoArrived(echo, m)
	if echo.after then return type(m.at) == "number" and m.at > echo.after end
	return type(m.at) == "number" and m.at >= echo.at - 30
end

local function MessageElement(msg, echo, opts)
	opts = opts or {}
	if opts.headerOnly then
		return { kind = "msg", msg = msg, echo = echo, headerOnly = true, height = 22 }
	end
	local width = T:BodyWidth()
	local text = opts.text or msg.t or ""
	local fixKey = "m:" .. math.floor(width) .. ":" .. text
	local height = math.max(34 + Measure(text, width, UI.Font(BODY_FONT), BODY_SPACING), T.heightFix[fixKey] or 0)
	return { kind = "msg", msg = msg, echo = echo, text = text, height = height, fixKey = fixKey }
end

local function ContElement(text)
	local width = T:BodyWidth()
	local fixKey = "c:" .. math.floor(width) .. ":" .. text
	local height = math.max(8 + Measure(text, width, UI.Font(BODY_FONT), BODY_SPACING), T.heightFix[fixKey] or 0)
	return { kind = "cont", text = text, height = height, fixKey = fixKey }
end

local function CodeElement(msgKey, part)
	local width = T:CodeBodyWidth()
	local raw = part.c or ""
	local display = part.t or raw:gsub("|", "||")
	local fixKey = "k:" .. math.floor(width) .. ":" .. display
	local height = math.max(42 + Measure(display, width, UI.Font(CODE_FONT), BODY_SPACING), T.heightFix[fixKey] or 0)
	return {
		kind = "code",
		threadId = ns.viewId,
		msgKey = msgKey,
		blockN = part.n,
		lang = part.l or "",
		raw = raw,
		display = display,
		truncated = part.tr or nil,
		copyKey = tostring(ns.viewId) .. ":" .. tostring(msgKey) .. ":" .. tostring(part.n),
		height = height,
		fixKey = fixKey,
	}
end

local function AppendMessageElements(list, m, echo)
	if not m.p or #m.p == 0 then
		table.insert(list, MessageElement(m, echo))
		return
	end
	local msgKey = m.id or tostring(m.n)
	local headerShown = false
	for _, part in ipairs(m.p) do
		if part.k == "c" then
			if not headerShown then
				table.insert(list, MessageElement(m, echo, { headerOnly = true }))
				headerShown = true
			end
			table.insert(list, CodeElement(msgKey, part))
		else
			if not headerShown then
				table.insert(list, MessageElement(m, echo, { text = part.t }))
				headerShown = true
			else
				table.insert(list, ContElement(part.t))
			end
		end
	end
	if not headerShown then
		table.insert(list, MessageElement(m, echo))
	end
end

local function Note(text, icon, opts)
	local width = T:BodyWidth() - 22
	local e = { kind = "note", text = text, icon = icon, height = 14 + math.max(16, Measure(text, width, UI.Font("GameFontNormal"))) }
	if opts then for k, v in pairs(opts) do e[k] = v end end
	return e
end

local function Option(label, onClick, desc, extra)
	local e = { kind = "option", label = label, onClick = onClick, desc = desc, height = 26 }
	if extra then for k, v in pairs(extra) do e[k] = v end end
	return e
end

function T:AnswerQuestion(view, pending, q, value)
	local req = self.answers[pending.id] or {}
	self.answers[pending.id] = req
	if q.multi then
		req[q.id] = req[q.id] or {}
		req[q.id][value] = not req[q.id][value] or nil
	else
		req[q.id] = { [value] = true }
	end
	-- Single question, single choice: answer right away.
	if #pending.questions == 1 and not q.multi then
		self:SubmitAnswers(view.id, pending)
	else
		self:Refresh(true)
	end
end

function T:SubmitAnswers(threadId, pending, customText)
	local req = self.answers[pending.id] or {}
	local args = {}
	for _, q in ipairs(pending.questions) do
		local chosen = req[q.id]
		if chosen then
			for value in pairs(chosen) do
				table.insert(args, q.id)
				table.insert(args, value)
			end
		elseif customText and customText ~= "" then
			table.insert(args, q.id)
			table.insert(args, customText)
		end
	end
	if #args == 0 then return false end
	ns.Transport:Send("answer", threadId, pending.id, unpack(args))
	self.answered = self.answered or {}
	self.answered[pending.id] = true
	self:Refresh(true)
	return true
end

-- Called by the composer when a question is open and the player types an answer.
function T:CustomAnswer(text)
	local v = ns.Store:View()
	local p = v and v.pending
	if not p or p.kind ~= "question" then return false end
	for _, q in ipairs(p.questions) do
		if q.custom then return self:SubmitAnswers(v.id, p, text) end
	end
	return false
end

function T:Elements()
	local list = {}
	local main = ns.Main
	if main.mode == "new" then
		table.insert(list, Note(ns.Color("gold", "Start a new thread") .. "\n\nPick the project above, describe the task in the box below and press "
			.. ns.Color("white", "Start") .. ". The agent runs on your computer with your T3 Code defaults.", "common-icon-forwardarrow"))
		return list
	end
	local id = ns.viewId
	if not id then
		local b = ns.Store.data.bridge or {}
		local lines = { ns.Color("gold", "T3 Code") .. (b.host and ns.Color("grey", "  on " .. b.host) or "") }
		local active = ns.Store:Active()
		if #active > 0 then
			table.insert(lines, string.format("\n%d thread%s need%s you or %s working.", #active, #active == 1 and "" or "s", #active == 1 and "s" or "", #active == 1 and "is" or "are"))
		end
		table.insert(lines, "\nPick a thread on the left to read it and reply, or start a new one.")
		if ns.Gamepad:IsActive() then
			table.insert(lines, "\n" .. ns.Gamepad:HelpText())
		end
		table.insert(list, Note(table.concat(lines, "\n"), "common-icon-forwardarrow"))
		return list
	end

	local t = ns.Store:Thread(id)
	local v = ns.Store:View()
	if not v then
		table.insert(list, Note(ns.Color("grey", "Loading…"), "common-icon-undo", { spin = true }))
		return list
	end
	if v.loading then
		table.insert(list, Note(ns.Color("grey", "Loading…"), "common-icon-undo", { spin = true }))
		return list
	end
	if v.more then
		table.insert(list, Note(ns.Color("grey", "Earlier messages are in T3 Code."), "common-icon-undo"))
	end
	local echo = self.echo[id]
	for _, m in ipairs(v.msgs or {}) do
		AppendMessageElements(list, m)
		if echo and m.r == "u" and EchoArrived(echo, m) then
			self.echo[id] = nil
			echo = nil
		end
	end
	if echo and time() - echo.at < 120 then
		table.insert(list, MessageElement({ r = "u", t = echo.text:gsub("|", "||"), at = echo.at }, true))
	end

	if v.err and t and t.s == "failed" then
		table.insert(list, Note(ns.Color("red", v.err), "common-icon-redx"))
	end

	local p = v.pending
	if p and not (self.answered and self.answered[p.id]) then
		if p.kind == "approval" then
			local body = ns.Color("orange", "The agent wants to " .. p.what:lower() .. ":")
			if p.files then
				for _, f in ipairs(p.files) do
					local delta = ""
					if f.a or f.d then delta = "  " .. ns.Color("green", "+" .. (f.a or 0)) .. " " .. ns.Color("red", "-" .. (f.d or 0)) end
					body = body .. "\n" .. ns.Color("white", f.f) .. delta
				end
			elseif p.detail ~= "" then
				body = body .. "\n" .. ns.Color("white", p.detail)
			end
			table.insert(list, Note(body, "common-icon-forwardarrow"))
			local function Approve(decision)
				return function()
					ns.Transport:Send("approve", id, p.id, decision)
					self.answered = self.answered or {}
					self.answered[p.id] = true
					self:Refresh(true)
				end
			end
			table.insert(list, Option("Approve", Approve("accept"), nil, { primary = true }))
			table.insert(list, Option("Approve for this session", Approve("acceptForSession")))
			if p.always then
				table.insert(list, Option("Always allow this", Approve("acceptAlways"), "Don't ask again for this command."))
			end
			table.insert(list, Option("Decline", Approve("decline")))
		elseif p.kind == "question" then
			local req = self.answers[p.id] or {}
			local custom = false
			for _, q in ipairs(p.questions) do
				local head = q.h and q.h ~= "" and (ns.Color("gold", q.h) .. "\n") or ""
				table.insert(list, Note(head .. ns.Color("white", q.q), "common-icon-forwardarrow"))
				for _, o in ipairs(q.opts) do
					local checked
					if q.multi or #p.questions > 1 then checked = (req[q.id] and req[q.id][o.v]) and true or false end
					table.insert(list, Option(o.l, function() T:AnswerQuestion(v, p, q, o.v) end, o.d, { checked = checked }))
				end
				if q.custom then custom = true end
			end
			if #p.questions > 1 or (p.questions[1] and p.questions[1].multi) then
				table.insert(list, Option("Submit answers", function() T:SubmitAnswers(id, p) end, nil, { primary = true }))
			end
			if custom then
				table.insert(list, Note(ns.Color("grey", "Or type your own answer below and press Send."), "common-icon-forwardarrow"))
			end
		end
	elseif t and t.s == "plan" then
		if v.pp and #v.pp > 0 then
			local heading = ns.Color("orange", "The agent has a plan ready:")
			local first = v.pp[1]
			local startAt = 1
			if first and first.k ~= "c" then
				table.insert(list, Note(heading .. "\n\n" .. (first.t or ""), "common-icon-forwardarrow"))
				startAt = 2
			else
				table.insert(list, Note(heading, "common-icon-forwardarrow"))
			end
			for i = startAt, #v.pp do
				local part = v.pp[i]
				if part.k == "c" then
					table.insert(list, CodeElement("plan", part))
				elseif part.t and part.t ~= "" then
					table.insert(list, ContElement(part.t))
				end
			end
		else
			table.insert(list, Note(ns.Color("orange", "The agent has a plan ready") .. (v.plan and (":\n\n" .. v.plan) or "."), "common-icon-forwardarrow"))
		end
		table.insert(list, Option("Read the plan aloud", function() ns.Speak(T:PlanText(v), id, "plan") end))
		table.insert(list, Option("Implement the plan", function() ns.Main:Send("Implement the plan.") end, nil, { primary = true }))
		table.insert(list, Option("Explain the plan more simply", function() ns.Main:Send("Explain the plan more simply.") end))
	end

	if v.sum then
		table.insert(list, Note(ns.Color("grey", v.sum), "common-icon-checkmark"))
	end
	if v.queued then
		table.insert(list, Note(ns.Color("orange", v.queued .. (v.queued == 1 and " follow-up is" or " follow-ups are") .. " queued until this run finishes."), "common-icon-undo"))
	end
	if t and (t.s == "working" or t.run) then
		table.insert(list, Note(ns.Color("agent", (t.run and t.l) or v.act or t.l or "Working"), "common-icon-undo", { spin = true, since = t.st, live = true }))
	elseif t and (t.s == "open" or t.s == "failed" or t.s == "waiting") and ns.db.settings.quickReplies and not p then
		for _, text in ipairs(QUICK_REPLIES) do
			table.insert(list, Option(text:gsub("%.$", ""), function() ns.Main:Send(text) end))
		end
	end
	return list
end

-- Re-measure rows with the same elements (after a height correction).
function T:Reflow()
	if not self.scrollBox or not self.dp then return end
	local atBottom = not self.scrollBox:HasScrollableExtent() or self.scrollBox:GetScrollPercentage() > 0.97
	self.scrollBox:SetDataProvider(self.dp, ScrollBoxConstants.RetainScrollPosition)
	if atBottom then self.scrollBox:ScrollToEnd(ScrollBoxConstants.NoScrollInterpolation) end
end

function T:ShowReading()
	if not self.scrollBox then return end
	self.scrollBox:ForEachFrame(function(frame, ed)
		if ed.kind == "msg" and frame.Speak then ShowSpeak(frame.Speak, ed.msg) end
	end)
end

function T:ShowCopied()
	if not self.scrollBox then return end
	self.scrollBox:ForEachFrame(function(frame, ed)
		if ed.kind == "code" and frame.Copy then ShowCopiedButton(frame.Copy, ed) end
	end)
end

ns:On("WindowHidden", function()
	T.pendingCopy = {}
	if T.copyPanel and T.copyPanel:IsShown() then T.copyPanel:Hide() end
end)

ns:On("CommandResult", function(r)
	if not r or not T.pendingCopy[r.id] then return end
	local pending = T.pendingCopy[r.id]
	T.pendingCopy[r.id] = nil
	if r.ok == false then
		if T.copiedKey == pending.ed.copyKey then
			T.copiedKey = nil
			T:ShowCopied()
		end
		T:OpenCopyBox(pending.ed, pending.owner)
	end
end)

function T:Refresh(force)
	if not self.scrollBox then return end
	local echo = ns.viewId and self.echo[ns.viewId]
	-- What the rows show besides the transcript itself: quick replies and the failed
	-- note follow the thread's status, and with no thread picked the note counts the
	-- active threads and names the machine. None of that is part of the transcript the
	-- bridge sends, so it goes in the key.
	local t = ns.Store:Thread(ns.viewId)
	local context
	if ns.viewId then
		context = t and ((t.s or "") .. "|" .. (t.l or "")) or "gone"
	else
		context = (ns.Store.listKey or "") .. "|" .. tostring((ns.Store.data.bridge or {}).host or "")
			.. "|" .. tostring(ns.Gamepad and ns.Gamepad:IsActive()) .. "|" .. tostring(ns.db.settings.subagentRows)
	end
	local key = table.concat({
		tostring(ns.viewId), ns.Store.viewKey or "", ns.Main.mode, context,
		echo and time() - echo.at < 120 and echo.at or 0, math.floor(self:BodyWidth()),
		tostring(self:CanCopyToClipboard()),
	}, ":")
	if key == self.key and not force then
		self.scrollBox:ForEachFrame(function(frame, ed)
			if ed.live then InitNote(frame, ed) end
		end)
		return
	end
	local viewChanged = self.lastViewId ~= ns.viewId
	self.key = key
	self.lastViewId = ns.viewId
	local atBottom = viewChanged or self.followBottom or not self.scrollBox:HasScrollableExtent() or self.scrollBox:GetScrollPercentage() > 0.97
	self.followBottom = nil
	local dp = CreateDataProvider(self:Elements())
	self.dp = dp
	self.scrollBox:SetDataProvider(dp, atBottom and ScrollBoxConstants.DiscardScrollPosition or ScrollBoxConstants.RetainScrollPosition)
	if atBottom then self.scrollBox:ScrollToEnd(ScrollBoxConstants.NoScrollInterpolation) end
	ns:Fire("TranscriptRebuilt")
end
