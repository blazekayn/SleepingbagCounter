-- Counts down a Cozy Sleeping Bag nap on WoW: Forever.
-- One Well-Rested stack lands per minute, up to 3. Lying down at 3 stacks
-- refreshes the 2 hour buff after one minute.

local WELL_RESTED = 429959
local TRACKING = 429960 -- hidden aura; pulses Well-Rested every 60 seconds while in the bag
local BAG_AURA = 1331671 -- visible Resting aura from the bag itself, not a city or inn
local BAG_ITEM = 211527
local STACK_TIME = 60
local MAX_STACKS = 3
local DROP_GRACE = 1.0

local driver = CreateFrame("Frame")
local frame
local session
local wasInBag = false
local seenBag = false
local inCombat = false
local testStart
local poll = 0

local function IsSecret(value)
	return issecretvalue and issecretvalue(value) or false
end

local function Num(value)
	if value == nil or IsSecret(value) or type(value) ~= "number" then
		return nil
	end
	return value
end

local function ReadAura(spellID)
	if inCombat or not C_UnitAuras then
		return nil
	end
	local aura
	if C_UnitAuras.GetPlayerAuraBySpellID then
		local ok, result = pcall(C_UnitAuras.GetPlayerAuraBySpellID, spellID)
		if ok then
			aura = result
		end
	end
	if aura == nil and C_UnitAuras.GetUnitAuraBySpellID then
		local ok, result = pcall(C_UnitAuras.GetUnitAuraBySpellID, "player", spellID)
		if ok then
			aura = result
		end
	end
	if aura == nil or IsSecret(aura) then
		return nil
	end
	if issecrettable and issecrettable(aura) then
		return nil
	end
	return aura
end

local function StacksOf(aura)
	if not aura then
		return 0
	end
	local best = 0
	local applications = Num(aura.applications)
	local charges = Num(aura.charges)
	if applications and applications > best then
		best = applications
	end
	if charges and charges > best then
		best = charges
	end
	local points = aura.points
	if type(points) == "table" and not (issecrettable and issecrettable(points)) then
		local point = Num(points[1])
		if point and point > best and point <= MAX_STACKS then
			best = point
		end
	end
	if best < 1 then
		best = 1
	elseif best > MAX_STACKS then
		best = MAX_STACKS
	end
	return best
end

local function Chime()
	if not session or session.chimed then
		return
	end
	session.chimed = true
	local id = SOUNDKIT and (SOUNDKIT.READY_CHECK_READY or SOUNDKIT.ALARM_CLOCK_WARNING_2)
	if id then
		pcall(PlaySound, id, "Master")
	end
end

local function FormatClock(seconds, approximate)
	local whole = math.max(0, math.ceil(seconds - 0.001))
	local text = string.format("%d:%02d", math.floor(whole / 60), whole % 60)
	if approximate then
		return "~" .. text
	end
	return text
end

local function BuffLeftText(expiration)
	local exp = Num(expiration)
	if not exp then
		return nil
	end
	local left = exp - GetTime()
	if left <= 0 then
		return nil
	end
	if left >= 3600 then
		return string.format("%dh %dm left", math.floor(left / 3600), math.floor((left % 3600) / 60))
	end
	return string.format("%dm left", math.max(1, math.ceil(left / 60)))
end

local function EndSession()
	session = nil
end

local function JustEnteredBag()
	return seenBag and not wasInBag
end

local function BeginSession(aura, aligned)
	local stacks = aura and StacksOf(aura) or 0
	session = {
		mode = stacks >= MAX_STACKS and "refresh" or "build",
		phase = "count",
		stacks = stacks,
		anchor = GetTime(),
		started = GetTime(),
		aligned = aligned and true or false,
		expiration = aura and Num(aura.expirationTime) or nil,
		chimed = false,
		missingSince = nil,
	}
	testStart = nil
end

local function MarkDone(kind)
	if not session or session.phase == "done" then
		return
	end
	session.phase = "done"
	session.doneKind = kind
	session.aligned = true
	Chime()
end

local function AdvanceTo(stacks, now)
	session.stacks = stacks
	session.anchor = now
	session.aligned = true
	if session.mode == "build" and stacks >= MAX_STACKS then
		MarkDone("full")
	end
end

local function ApplyBuff(aura)
	if not session or session.phase == "done" then
		return
	end
	if not aura then
		return
	end
	local now = GetTime()
	local stacks = StacksOf(aura)
	local expiration = Num(aura.expirationTime)
	local increased = stacks > session.stacks
	if increased then
		AdvanceTo(stacks, now)
	elseif session.mode == "build" and expiration and session.expiration and expiration > session.expiration + 30 then
		-- Duration jumped, but the stack count did not. Count the minute anyway.
		AdvanceTo(math.min(MAX_STACKS, session.stacks + 1), now)
	elseif session.mode == "refresh" and expiration and session.expiration and expiration > session.expiration + 30 then
		session.aligned = true
		MarkDone("refresh")
	end
	if expiration then
		session.expiration = expiration
	end
end

local function SessionVisible()
	return session ~= nil
end

local function Remaining()
	if not session or session.phase == "done" then
		return 0, false
	end
	local needed = session.mode == "refresh" and STACK_TIME or (MAX_STACKS - session.stacks) * STACK_TIME
	if not session.aligned then
		return needed, true
	end
	return math.max(0, needed - (GetTime() - session.anchor)), false
end

local function BarFraction()
	if not session or session.phase == "done" then
		return 1
	end
	local now = GetTime()
	if session.mode == "refresh" then
		if not session.aligned then
			return 0
		end
		return math.min(1, (now - session.anchor) / STACK_TIME)
	end
	local fraction = 0
	if session.aligned then
		fraction = math.min(1, (now - session.anchor) / STACK_TIME)
	end
	return math.min(1, (session.stacks + fraction) / MAX_STACKS)
end

local function InSleepingBag()
	-- City and inn rest is IsResting(). The bag applies its own aura.
	return ReadAura(BAG_AURA) or ReadAura(TRACKING)
end

local function PollAuras()
	if inCombat then
		return
	end
	local inBag = InSleepingBag()
	local buff = ReadAura(WELL_RESTED)
	if inBag then
		if not session then
			BeginSession(buff, JustEnteredBag())
		else
			session.missingSince = nil
		end
		ApplyBuff(buff)
	elseif session then
		local now = GetTime()
		session.missingSince = session.missingSince or now
		if now - session.missingSince > DROP_GRACE then
			EndSession()
		end
	end
	wasInBag = inBag and true or false
	seenBag = true
end

local function DetailText()
	if session.phase == "done" then
		local left = BuffLeftText(session.expiration)
		local label = session.doneKind == "refresh" and "Refreshed" or "Fully rested"
		if left then
			return label .. "  ·  " .. left
		end
		return label
	end
	if session.mode == "refresh" then
		return session.aligned and "3/3  ·  until refresh" or "3/3  ·  up to 1 min"
	end
	if session.aligned and Remaining() <= 0 then
		return string.format("%d/3  ·  waiting on the stack", session.stacks)
	end
	if session.aligned then
		return string.format("%d/3  ·  to full stacks", session.stacks)
	end
	local minutes = math.max(0, MAX_STACKS - session.stacks)
	return string.format("%d/3  ·  up to %d min", session.stacks, minutes)
end

local function Paint()
	local showingTest = testStart and not SessionVisible()
	local show = showingTest or SessionVisible()
	if inCombat then
		show = false
	end
	frame:SetAlpha(show and 1 or 0)
	frame:EnableMouse(show and not (SleepingBagCounterDB and SleepingBagCounterDB.locked))

	if showingTest then
		local elapsed = GetTime() - testStart
		local remain = math.max(0, 6 - elapsed)
		frame.time:SetText(FormatClock(remain * 20, false))
		frame.detail:SetText("Test  ·  1/3 to 3 stacks")
		frame.bar:SetValue(math.min(1, elapsed / 6))
		frame.bar:SetStatusBarColor(0.45, 0.65, 0.95)
		if remain <= 0 then
			testStart = nil
		end
		return
	end
	if not session then
		return
	end

	local remain, approximate = Remaining()
	if session.phase == "done" then
		frame.time:SetText("Ready")
		frame.bar:SetStatusBarColor(0.35, 0.82, 0.45)
	else
		frame.time:SetText(FormatClock(remain, approximate))
		if session.mode == "refresh" then
			frame.bar:SetStatusBarColor(0.95, 0.72, 0.28)
		else
			frame.bar:SetStatusBarColor(0.45, 0.65, 0.95)
		end
	end
	frame.detail:SetText(DetailText())
	frame.bar:SetValue(BarFraction())
end

local function SavePosition()
	local point, _, relativePoint, x, y = frame:GetPoint(1)
	x, y = Num(x), Num(y)
	if not point or not x or not y then
		return
	end
	SleepingBagCounterDB = SleepingBagCounterDB or {}
	SleepingBagCounterDB.point = point
	SleepingBagCounterDB.relativePoint = relativePoint
	SleepingBagCounterDB.x = x
	SleepingBagCounterDB.y = y
end

local function ApplyPosition()
	frame:ClearAllPoints()
	local db = SleepingBagCounterDB
	if db and db.point and Num(db.x) and Num(db.y) then
		frame:SetPoint(db.point, UIParent, db.relativePoint or db.point, db.x, db.y)
	else
		frame:SetPoint("TOP", UIParent, "TOP", 0, -160)
	end
end

local function BuildFrame()
	frame = CreateFrame("Frame", "SleepingBagCounterFrame", UIParent, "BackdropTemplate")
	frame:SetSize(320, 74)
	frame:SetFrameStrata("MEDIUM")
	frame:SetClampedToScreen(true)
	frame:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		edgeSize = 14,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	frame:SetBackdropColor(0.04, 0.05, 0.09, 0.92)
	frame:SetBackdropBorderColor(0.72, 0.58, 0.28, 1)
	frame:SetMovable(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function(self)
		if not SleepingBagCounterDB or not SleepingBagCounterDB.locked then
			self:StartMoving()
		end
	end)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SavePosition()
	end)

	frame.icon = frame:CreateTexture(nil, "ARTWORK")
	frame.icon:SetSize(40, 40)
	frame.icon:SetPoint("LEFT", 12, 6)
	frame.icon:SetTexture("Interface\\Icons\\Spell_Nature_Sleep")
	frame.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

	frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	frame.title:SetPoint("TOPLEFT", frame.icon, "TOPRIGHT", 10, 2)
	frame.title:SetText("Sleeping Bag")
	frame.title:SetTextColor(0.95, 0.8, 0.4)

	frame.time = frame:CreateFontString(nil, "OVERLAY")
	local font, _, flags = GameFontHighlight:GetFont()
	frame.time:SetFont(font or STANDARD_TEXT_FONT, 26, flags or "OUTLINE")
	frame.time:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -16, -10)
	frame.time:SetJustifyH("RIGHT")
	frame.time:SetText("0:00")

	frame.detail = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.detail:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 0, -2)
	frame.detail:SetWidth(190)
	frame.detail:SetWordWrap(false)
	frame.detail:SetJustifyH("LEFT")
	frame.detail:SetTextColor(0.82, 0.86, 0.92)

	frame.bar = CreateFrame("StatusBar", nil, frame)
	frame.bar:SetPoint("BOTTOMLEFT", 12, 12)
	frame.bar:SetPoint("BOTTOMRIGHT", -12, 12)
	frame.bar:SetHeight(12)
	frame.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
	frame.bar:SetMinMaxValues(0, 1)
	frame.bar:SetValue(0)
	local bg = frame.bar:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0, 0, 0, 0.55)

	frame:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:SetText("Sleeping Bag")
		GameTooltip:AddLine("Time left in the bag to reach 3 Well-Rested stacks. At 3 stacks, this is the minute until the buff refreshes.", 1, 1, 1, true)
		GameTooltip:AddLine("A ~ time is the longest it can take. It snaps to the real minute when the next stack lands.", 0.8, 0.8, 0.8, true)
		if not SleepingBagCounterDB or not SleepingBagCounterDB.locked then
			GameTooltip:AddLine("Drag to move. /sbc lock to lock it.", 0.6, 0.75, 1)
		end
		GameTooltip:Show()
	end)
	frame:SetScript("OnLeave", GameTooltip_Hide)
	frame:SetAlpha(0)
	ApplyPosition()
end

local function LoadBagIcon()
	if not frame or not C_Item or not C_Item.GetItemIconByID then
		return
	end
	local ok, icon = pcall(C_Item.GetItemIconByID, BAG_ITEM)
	if ok and icon and not IsSecret(icon) then
		frame.icon:SetTexture(icon)
	end
end

local function Status()
	local stacks = "none"
	local buff = ReadAura(WELL_RESTED)
	if buff then
		stacks = tostring(StacksOf(buff))
	elseif inCombat then
		stacks = "hidden in combat"
	end
	local bag = InSleepingBag() and "yes" or "no"
	local mode = session and (session.phase .. " " .. session.mode) or "idle"
	print(string.format("Sleeping Bag Counter: stacks %s, in sleeping bag %s, %s.", stacks, bag, mode))
end

driver:SetScript("OnUpdate", function(_, elapsed)
	poll = poll + elapsed
	if poll >= 0.2 then
		poll = 0
		PollAuras()
	end
	if frame then
		Paint()
	end
end)

driver:RegisterEvent("ADDON_LOADED")
driver:RegisterEvent("PLAYER_ENTERING_WORLD")
driver:RegisterEvent("PLAYER_UPDATE_RESTING")
driver:RegisterUnitEvent("UNIT_AURA", "player")
driver:RegisterEvent("PLAYER_REGEN_DISABLED")
driver:RegisterEvent("PLAYER_REGEN_ENABLED")
driver:RegisterEvent("GET_ITEM_INFO_RECEIVED")
driver:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" and arg1 == "SleepingbagCounter" then
		SleepingBagCounterDB = SleepingBagCounterDB or {}
		BuildFrame()
		LoadBagIcon()
		if not SleepingBagCounterDB.introduced then
			SleepingBagCounterDB.introduced = true
			print("|cff7ec8ffSleeping Bag Counter|r is ready. Lie down in a Cozy Sleeping Bag and the countdown will show. Drag it to move it, then /sbc lock.")
		end
	elseif event == "PLAYER_REGEN_DISABLED" then
		inCombat = true
	elseif event == "PLAYER_REGEN_ENABLED" then
		inCombat = false
		PollAuras()
	elseif event == "GET_ITEM_INFO_RECEIVED" then
		LoadBagIcon()
	elseif event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_UPDATE_RESTING" or event == "UNIT_AURA" then
		PollAuras()
	end
end)

SLASH_SLEEPINGBAGCOUNTER1 = "/sbc"
SLASH_SLEEPINGBAGCOUNTER2 = "/sleepingbag"
SlashCmdList.SLEEPINGBAGCOUNTER = function(message)
	local command = string.lower(string.match(message or "", "^%s*(%S*)") or "")
	SleepingBagCounterDB = SleepingBagCounterDB or {}
	if command == "lock" then
		SleepingBagCounterDB.locked = true
		print("Sleeping Bag Counter locked.")
	elseif command == "unlock" then
		SleepingBagCounterDB.locked = false
		print("Sleeping Bag Counter unlocked. Drag the timer to move it.")
	elseif command == "reset" then
		SleepingBagCounterDB.point = nil
		ApplyPosition()
		print("Sleeping Bag Counter position reset.")
	elseif command == "test" then
		if testStart then
			testStart = nil
			print("Sleeping Bag Counter test hidden.")
		else
			testStart = GetTime()
			if session then
				print("Sleeping Bag Counter test is armed. It shows when you are not in the bag.")
			else
				print("Sleeping Bag Counter test. /sbc test again to hide it.")
			end
		end
	elseif command == "status" then
		Status()
	else
		print("Sleeping Bag Counter commands: /sbc lock, /sbc unlock, /sbc reset, /sbc test, /sbc status")
	end
	if frame then
		Paint()
	end
end
