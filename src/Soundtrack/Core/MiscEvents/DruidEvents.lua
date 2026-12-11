Soundtrack.DruidEvents = {}

local TRAVEL_FORM = 783
-- Classic and WoW Forever have separate forms for water and air, each with its
-- own aura; retail folds both into Travel Form and picks the shape from where
-- the druid is. Retail reuses some of these IDs as Travel Form auras (1066 is
-- "Travel Form" there), so they are only consulted when 783 is not active.
local AQUATIC_FORM = 1066 -- Classic, Forever
local FLIGHT_FORMS = {
	33943, -- Flight Form (Classic)
	40120, -- Swift Flight Form (Classic)
	1230914, -- Flight Form (Forever)
}

local function IsInSeparateFlightForm()
	for _, spellId in ipairs(FLIGHT_FORMS) do
		if Soundtrack.Auras.IsAuraActive(spellId) then
			return true
		end
	end
	return false
end

-- Which of the travel-type events the druid's current form calls for, or nil.
local function CurrentTravelFormEvent()
	if Soundtrack.Auras.IsAuraActive(TRAVEL_FORM) then
		if IsSwimming() then
			return SOUNDTRACK_DRUID_AQUATIC
		elseif IsFlyableArea() then
			return SOUNDTRACK_DRUID_FLIGHT
		end
		return SOUNDTRACK_DRUID_TRAVEL
	end
	if Soundtrack.Auras.IsAuraActive(AQUATIC_FORM) then
		return SOUNDTRACK_DRUID_AQUATIC
	end
	if IsInSeparateFlightForm() then
		return SOUNDTRACK_DRUID_FLIGHT
	end
	return nil
end

-- Aquatic Form implies swimming, but Status/Swimming sits a stack level above
-- the druid forms, so with music on both it would always drown Aquatic Form
-- out. Swimming asks this and stands aside instead, which lets the more
-- specific event win without moving every form above Status.
function Soundtrack.DruidEvents.AquaticFormOverridesSwimming()
	return CurrentTravelFormEvent() == SOUNDTRACK_DRUID_AQUATIC
		and Soundtrack.Events.EventHasTracks(ST_MISC, SOUNDTRACK_DRUID_AQUATIC)
end

-- Misc.OnUpdate only runs an update script whose own event has tracks, so each
-- form gets its own script: one shared script would only run when Travel Form
-- had tracks, leaving Aquatic and Flight silent on their own.
local function UpdateTravelFormEvent(eventName)
	return function()
		if CurrentTravelFormEvent() == eventName then
			Soundtrack.Misc.PlayEvent(eventName)
		else
			Soundtrack.Misc.StopEvent(eventName)
		end
	end
end

local function OnDruidProwlEvent()
	local class = UnitClass("player")
	if Soundtrack.Misc.WasStealthed and not IsStealthed() and class == "Druid" then
		Soundtrack.Misc.StopEvent(SOUNDTRACK_DRUID_PROWL)
		Soundtrack.Misc.WasStealthed = false
	elseif not Soundtrack.Misc.WasStealthed and IsStealthed() and class == "Druid" then
		if Soundtrack.Auras.IsAuraActive(5215) then
			Soundtrack.Misc.PlayEvent(SOUNDTRACK_DRUID_PROWL)
			Soundtrack.Misc.WasStealthed = true
		end
	end
end

function Soundtrack.DruidEvents.Register()
	if IsModernRetail() then
		Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_TIGER_DASH, 252216, ST_BUFF_LVL, true, false)
		Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_INCARNATION_TREE, 33891, ST_BUFF_LVL, true, false)
		Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_INCARNATION_BEAR, 102558, ST_BUFF_LVL, true, false)
		Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_INCARNATION_CAT, 102543, ST_BUFF_LVL, true, false)
		Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_INCARNATION_MOONKIN, 102560, ST_BUFF_LVL, true, false)
	end

	Soundtrack.Misc.RegisterUpdateScript( -- Druid Prowl
		SoundtrackMiscDUMMY,
		SOUNDTRACK_DRUID_PROWL,
		ST_BUFF_LVL,
		true,
		OnDruidProwlEvent,
		false
	)

	Soundtrack.Misc.RegisterEventScript( -- Update shapeshift form
		SoundtrackMiscDUMMY,
		SOUNDTRACK_DRUID_CHANGE,
		"UPDATE_SHAPESHIFT_FORM",
		ST_SFX_LVL,
		false,
		Soundtrack.ClassEvents.OnChangeShapeshiftEvent,
		true
	)

	for _, eventName in ipairs({ SOUNDTRACK_DRUID_TRAVEL, SOUNDTRACK_DRUID_AQUATIC, SOUNDTRACK_DRUID_FLIGHT }) do
		Soundtrack.Misc.RegisterUpdateScript(
			SoundtrackMiscDUMMY,
			eventName,
			ST_AURA_LVL,
			true,
			UpdateTravelFormEvent(eventName),
			false
		)
	end

	Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID, 0, 1, false, false)
	Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_DASH, 1850, ST_BUFF_LVL, true, false)
	Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_CAT, 768, ST_AURA_LVL, true, false)
	Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_BEAR, 5487, ST_AURA_LVL, true, false)
	Soundtrack.Misc.RegisterBuffEvent(SOUNDTRACK_DRUID_MOONKIN, 24858, ST_AURA_LVL, true, false)
end
