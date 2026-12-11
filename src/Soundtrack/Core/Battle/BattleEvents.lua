--[[
    Soundtrack addon for World of Warcraft

    Battle events functions.
    Functions that manage battle situation changes.
]]

Soundtrack.BattleEvents = {}

-- Classifications for mobs
local classifications = {
	"minus",
	"normal",
	"rare",
	"elite",
	"rareelite",
	"worldboss",
	"boss"
}

-- Initialize difficulties only once. Prevents de-escalations during combat. -Gotest
local highestClassification = 1

-- Battle event priority for mob types
local battleEvents = {
	SOUNDTRACK_NORMAL_MOB,
	SOUNDTRACK_ELITE_MOB,
	SOUNDTRACK_RARE,
	SOUNDTRACK_BOSS_BATTLE,
	SOUNDTRACK_PVP_BATTLE,
}

-- Returns a classification number. Used to compare classifications
function Soundtrack.BattleEvents.GetClassificationLevel(classificationText)
	for i, c in ipairs(classifications) do
		if c == classificationText then
			return i
		end
	end
	Soundtrack.Chat.TraceBattle("Cannot find classification : " .. classificationText)
	return 0
end

-- Gets classification text from clasification level
local function GetClassificationText(classificationLevel)
	return classifications[classificationLevel]
end

-- targets. Thanks to Athame!
-- Returns classification, pvpEnabled
function Soundtrack.BattleEvents.GetGroupEnemyClassification()
	local prefix
	local total
	if GetNumGroupMembers() > 0 then
		prefix = "raid"
		total = GetNumGroupMembers()
	else
		prefix = "party"
		total = GetNumSubgroupMembers()
	end

	-- create table of units
	local units = {}

	-- add you!
	table.insert(units, "player")

	-- add your party/raid members
	if not SoundtrackAddon.db.profile.settings.YourEnemyLevelOnly then
		if total > 0 then
			for index = 1, total do
				table.insert(units, prefix .. index)
			end
		end
	end

	-- add your pet
	if UnitExists("pet") then
		table.insert(units, "pet")
	end

	-- add your party/raid pets
	if not SoundtrackAddon.db.profile.settings.YourEnemyLevelOnly then
		for index = 0, total do
			if UnitExists(prefix .. "pet" .. index) then
				table.insert(units, prefix .. "pet" .. index)
			end
		end
	end

	-- add boss units (boss1 through boss5)
	for index = 1, 5 do
		if UnitExists("boss" .. index) then
			table.insert(units, "boss" .. index)
		end
	end

	local pvpEnabled = false

	for _, unit in ipairs(units) do
		local unitIsBoss = string.match(unit, "^boss%d") ~= nil
		local target = unit .. "target"
		-- Boss units don't need "target" suffix
		if unitIsBoss then
			target = unit
		end
		local unitExists = UnitExists(target)
		local unitIsEnemy = not UnitIsFriend("player", target)
		local unitIsAlive = not UnitIsDeadOrGhost(target)

		if unitExists and unitIsEnemy and unitIsAlive then
			local unitIsPlayer = UnitIsPlayer(target)
			local unitCanAttack = UnitCanAttack("player", target)
			local unitClass = UnitClassification(target)

			-- Check for pvp
			if not pvpEnabled then
				pvpEnabled = unitIsPlayer and unitCanAttack
			end

			local classificationLevel = Soundtrack.BattleEvents.GetClassificationLevel(unitClass)
			-- Boss overrides all other classifications
			if unitIsBoss then
				classificationLevel = Soundtrack.BattleEvents.GetClassificationLevel("boss")
			end
			if classificationLevel > highestClassification then
				highestClassification = classificationLevel
			end
		end
	end

	local classificationText = GetClassificationText(highestClassification)
	Soundtrack.Chat.TraceBattle("GetGroupEnemyClassification: classification=" ..
		tostring(classificationText) .. ", pvpEnabled=" .. tostring(pvpEnabled))
	return classificationText, pvpEnabled
end

-- When the player is engaged in battle, this determines
-- the type of battle.
local function GetBattleType()
	local classification, pvpEnabled = Soundtrack.BattleEvents.GetGroupEnemyClassification()
	if pvpEnabled then
		return SOUNDTRACK_PVP_BATTLE
	else
		if classification == "boss" then -- Boss
			return SOUNDTRACK_BOSS_BATTLE -- Boss (party)
		end

		if classification == "rareelite" or classification == "rare" then
			return SOUNDTRACK_RARE -- Rare mob
		end

		if classification == "elite" then -- Elite mob
			return SOUNDTRACK_ELITE_MOB
		end

		if classification == "normal" or classification == "minus" then -- Normal mob
			return SOUNDTRACK_NORMAL_MOB
		end
	end

	return "InvalidBattle"
end

local currentBattleTypeIndex = 0 -- Used to determine battle priorities and escalations
local currentEncounterName = nil -- Set by ENCOUNTER_START, cleared by ENCOUNTER_END
-- For a listed boss, the zone-named key it would have been saved under, whose
-- music (or its instance's) still plays when the listed entry has none.
local currentEncounterFallbackKey = nil

-- Returns the instance name used to prefix encounter keys, e.g. "The Nexus" from
-- the zone path "Instances/The Nexus/The Nexus Point". Returns nil outside instances.
function Soundtrack.BattleEvents.GetEncounterZonePrefix()
	local zonePaths = Soundtrack.ZoneEvents.GetCurrentZonePaths()
	local zonePath = zonePaths and zonePaths[1] or nil
	if not zonePath then
		return nil
	end
	return zonePath:match("^[^/]+/([^/]+)") or zonePath
end

-- Builds the zone-prefixed event key for an encounter and makes sure every
-- ancestor node exists, so the Encounters tree renders the entry correctly.
-- Ancestors must be registered before their children (see AddEventNode in Sorting.lua).
function Soundtrack.BattleEvents.RegisterEncounterKey(encounterName, ...)
	if IsNullOrEmpty(encounterName) then
		return nil
	end

	local fullKey = encounterName
	local zonePrefix = Soundtrack.BattleEvents.GetEncounterZonePrefix()
	if zonePrefix then
		Soundtrack.AddEvent(ST_ENCOUNTER, zonePrefix, ST_BOSS_LVL, true)
		fullKey = zonePrefix .. "/" .. encounterName
	end
	Soundtrack.AddEvent(ST_ENCOUNTER, fullKey, ST_BOSS_LVL, true)

	-- Optional trailing path segments (e.g. a boss phase) nested under the encounter
	for _, segment in ipairs({ ... }) do
		fullKey = fullKey .. "/" .. segment
		Soundtrack.AddEvent(ST_ENCOUNTER, fullKey, ST_BOSS_LVL, true)
	end

	return fullKey
end

-- Plays the most specific encounter event that actually has tracks assigned,
-- walking up the key's path ("Zone/Boss/Stage 2" -> "Zone/Boss" -> "Zone") and
-- finally falling back to the generic boss battle event.
function Soundtrack.BattleEvents.PlayEncounterEvent(fullKey)
	if IsNullOrEmpty(fullKey) then
		return
	end

	-- A boss phase outranks the encounter it belongs to. Boss mods can report
	-- stage 1 before ENCOUNTER_START arrives, so redirect rather than relying on
	-- the two events arriving in a particular order.
	local stageKey = Soundtrack.BossPhases.GetCurrentStageKey()
	if stageKey and stageKey:sub(1, #fullKey + 1) == fullKey .. "/" then
		fullKey = stageKey
	end

	local fallbackKey = currentEncounterFallbackKey
	if fallbackKey and fullKey:sub(1, #currentEncounterName + 1) == currentEncounterName .. "/" then
		-- A stage: its zone-named counterpart is the same stage under the old key
		fallbackKey = fallbackKey .. fullKey:sub(#currentEncounterName + 1)
	end

	for _, startKey in ipairs({ fullKey, fallbackKey }) do
		local key = startKey
		while key do
			if Soundtrack.Events.EventHasTracks(ST_ENCOUNTER, key) then
				Soundtrack.PlayEvent(ST_ENCOUNTER, key)
				return
			end
			key = key:match("^(.*)/[^/]*$")
		end
	end

	Soundtrack.PlayEvent(ST_BATTLE, SOUNDTRACK_BOSS_BATTLE)
end

-- The encounter key currently set by ENCOUNTER_START, or nil when not in an encounter.
function Soundtrack.BattleEvents.GetCurrentEncounterKey()
	return currentEncounterName
end

local function StartVictoryMusic()
	if SoundtrackAddon.db.profile.settings.EnableBattleMusic then
		if not UnitIsDeadOrGhost("player") then
			local battleEventName = Soundtrack.Events.Stack[ST_BATTLE_LVL].eventName
			local bossEventName = Soundtrack.Events.Stack[ST_BOSS_LVL].eventName
			if bossEventName ~= nil then
				local victoryEvent = Soundtrack.GetEvent(ST_MISC, SOUNDTRACK_VICTORY_BOSS)
				if victoryEvent ~= nil and victoryEvent.soundEffect == true then
					Soundtrack.PlayEvent(ST_MISC, SOUNDTRACK_VICTORY_BOSS)
					Soundtrack.StopEventAtLevel(ST_BATTLE_LVL)
					Soundtrack.StopEventAtLevel(ST_BOSS_LVL)
				else
					Soundtrack.StopEventAtLevel(ST_BATTLE_LVL)
					Soundtrack.StopEventAtLevel(ST_BOSS_LVL)
					Soundtrack.PlayEvent(ST_MISC, SOUNDTRACK_VICTORY_BOSS)
				end
			elseif battleEventName ~= nil then
				local victoryEvent = Soundtrack.GetEvent(ST_MISC, SOUNDTRACK_VICTORY)
				if victoryEvent ~= nil and victoryEvent.soundEffect == true then
					Soundtrack.PlayEvent(ST_MISC, SOUNDTRACK_VICTORY)
					Soundtrack.StopEventAtLevel(ST_BATTLE_LVL)
					Soundtrack.StopEventAtLevel(ST_BOSS_LVL)
				else
					Soundtrack.StopEventAtLevel(ST_BATTLE_LVL)
					Soundtrack.StopEventAtLevel(ST_BOSS_LVL)
					Soundtrack.PlayEvent(ST_MISC, SOUNDTRACK_VICTORY)
				end
			else
				Soundtrack.StopEventAtLevel(ST_BATTLE_LVL)
				Soundtrack.StopEventAtLevel(ST_BOSS_LVL)
			end
		else
			Soundtrack.StopEventAtLevel(ST_BATTLE_LVL)
			Soundtrack.StopEventAtLevel(ST_BOSS_LVL)
		end
	end
end

local function StopCombatMusic()
	Soundtrack.Chat.TraceBattle("Stop Combat Music")
	StartVictoryMusic()
	currentBattleTypeIndex = 0 -- we are out of battle
	--Reset difficulties outside of combat. -Gotest
	highestClassification = 1
end

local function AnalyzeBattleSituation()
	-- Don't re-analyze during a named encounter; ENCOUNTER_START already set music.
	if currentEncounterName then
		return
	end

	local battleType = GetBattleType()
	local battleTypeIndex = IndexOf(battleEvents, battleType)

	-- If we're in cooldown, but a higher battle is already playing, keep that one,
	-- otherwise we can escalate the battle music.
	-- If we are out of combat, we play the battle event.
	-- If we are in combat, we only escalate if option is turned on
	if
		currentBattleTypeIndex == 0
		or battleType == SOUNDTRACK_BOSS_BATTLE
		or (SoundtrackAddon.db.profile.settings.EscalateBattleMusic and battleTypeIndex > currentBattleTypeIndex)
	then
		Soundtrack.PlayEvent(ST_BATTLE, battleType)
	end
	currentBattleTypeIndex = battleTypeIndex
end

-- True when a battle event is currently playing
Soundtrack.BattleEvents.Stealthed = false

function Soundtrack.BattleEvents.OnLoad(self)
	self:RegisterEvent("PLAYER_REGEN_DISABLED")
	self:RegisterEvent("PLAYER_REGEN_ENABLED")
	self:RegisterEvent("PLAYER_UNGHOST")
	self:RegisterEvent("PLAYER_ALIVE")
	self:RegisterEvent("PLAYER_DEAD")
	self:RegisterEvent("ZONE_CHANGED_NEW_AREA")
	self:RegisterEvent("ENCOUNTER_START")
	self:RegisterEvent("ENCOUNTER_END")
end

local nextUpdateTime = 0
local updateInterval = 1.0

function Soundtrack.BattleEvents.OnUpdate(_, _)
	local currentTime = GetTime()

	if currentBattleTypeIndex > 0 then
		if currentTime > nextUpdateTime then
			nextUpdateTime = currentTime + updateInterval
			AnalyzeBattleSituation()
		end
	end
end

function Soundtrack.BattleEvents.OnEvent(_, event, ...)
	_, arg2, _, _, arg5, _, _, _, _, _, _, _, _, _, _, _, _, arg18, _, _, arg21, _, _ = select(1, ...)

	if event == "PLAYER_REGEN_DISABLED" then
		if not SoundtrackAddon.db.profile.settings.EnableBattleMusic then
			return
		end

		-- If we re-enter combat after cooldown, clear timers.
		Soundtrack.Timers.Remove("BattleCooldown")

		-- For instanced encounters, ENCOUNTER_START already set the music.
		if currentEncounterName then
			currentBattleTypeIndex = IndexOf(battleEvents, SOUNDTRACK_BOSS_BATTLE)
		else
			AnalyzeBattleSituation()
		end
	elseif event == "PLAYER_REGEN_ENABLED" then
		if SoundtrackAddon.db.profile.settings.BattleCooldown > 0 then
			Soundtrack.Timers.AddTimer(
				"BattleCooldown",
				SoundtrackAddon.db.profile.settings.BattleCooldown,
				StopCombatMusic
			)
		else
			StopCombatMusic()
		end
	elseif event == "PLAYER_UNGHOST" then
		Soundtrack.StopEvent(ST_MISC, SOUNDTRACK_GHOST)
	elseif event == "PLAYER_ALIVE" then
		Soundtrack.Chat.TraceBattle("PLAYER_ALIVE")
		if UnitIsDeadOrGhost("player") then
			Soundtrack.PlayEvent(ST_MISC, SOUNDTRACK_GHOST)
			currentBattleTypeIndex = 0
		else
			Soundtrack.StopEvent(ST_MISC, SOUNDTRACK_GHOST)
		end
	elseif event == "PLAYER_DEAD" then
		Soundtrack.Chat.TraceBattle("PLAYER_DEAD")
		if UnitIsDeadOrGhost("player") then
			Soundtrack.StopEventAtLevel(ST_BATTLE_LVL)
			Soundtrack.PlayEvent(ST_MISC, SOUNDTRACK_DEATH)
			--Reset difficulties outside of combat. -Gotest
			currentBattleTypeIndex = 0 -- we are out of battle
			highestClassification = 1
		end
		currentBattleTypeIndex = 0 -- out of combat
	elseif event == "ZONE_CHANGED_NEW_AREA" then
		Soundtrack.Chat.TraceBattle("ZONE_CHANGED_NEW_AREA")
	elseif event == "ENCOUNTER_START" then
		local encounterId, encounterName = ...
		local fullKey = Soundtrack.BossList.GetEncounterKey(encounterId)
		currentEncounterFallbackKey = nil
		if fullKey then
			local zonePrefix = Soundtrack.BattleEvents.GetEncounterZonePrefix()
			if zonePrefix and not IsNullOrEmpty(encounterName) then
				currentEncounterFallbackKey = zonePrefix .. "/" .. encounterName
			end
		else
			-- Not listed: save it under the instance name (e.g. "The Nexus/Anomalus" from path "Instances/The Nexus/The Nexus Point")
			fullKey = Soundtrack.BattleEvents.RegisterEncounterKey(encounterName)
		end
		if not fullKey then
			return
		end
		currentEncounterName = fullKey
		Soundtrack.Chat.TraceBattle("Encounter started: " .. tostring(encounterName) .. " (" .. fullKey .. ")")
		if SoundtrackAddon.db.profile.settings.EnableBattleMusic then
			Soundtrack.BattleEvents.PlayEncounterEvent(fullKey)
			currentBattleTypeIndex = IndexOf(battleEvents, SOUNDTRACK_BOSS_BATTLE)
		end
	elseif event == "ENCOUNTER_END" then
		local _, encounterName = ...
		Soundtrack.Chat.TraceBattle("Encounter ended: " .. tostring(encounterName))
		currentEncounterName = nil
		currentEncounterFallbackKey = nil
		Soundtrack.BossPhases.Reset()
		StopCombatMusic()
	end
end

function Soundtrack.BattleEvents.Initialize()
	Soundtrack.AddEvent(ST_BATTLE, SOUNDTRACK_NORMAL_MOB, ST_BATTLE_LVL, true)
	Soundtrack.AddEvent(ST_BATTLE, SOUNDTRACK_ELITE_MOB, ST_BATTLE_LVL, true)
	Soundtrack.AddEvent(ST_BATTLE, SOUNDTRACK_BOSS_BATTLE, ST_BOSS_LVL, true)
	Soundtrack.AddEvent(ST_BATTLE, SOUNDTRACK_PVP_BATTLE, ST_BOSS_LVL, true)
	Soundtrack.AddEvent(ST_BATTLE, SOUNDTRACK_RARE, ST_BOSS_LVL, true)
	Soundtrack.AddEvent(ST_MISC, SOUNDTRACK_VICTORY, ST_BATTLE_LVL, false, true)
	Soundtrack.AddEvent(ST_MISC, SOUNDTRACK_VICTORY_BOSS, ST_BOSS_LVL, false, true)
	Soundtrack.AddEvent(ST_MISC, SOUNDTRACK_DEATH, ST_DEATH_LVL, true, false)
	Soundtrack.AddEvent(ST_MISC, SOUNDTRACK_GHOST, ST_DEATH_LVL, true, false)
end
