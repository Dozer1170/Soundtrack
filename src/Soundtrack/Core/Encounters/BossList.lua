--[[
    Soundtrack addon for World of Warcraft

    Bosses known for each version of the game, so music can be assigned to a
    boss before it has been fought. Bosses missing from these lists are still
    saved when first encountered (see ENCOUNTER_START in BattleEvents.lua).

    The lists live in BossData/<Version>.lua, generated from the game's own
    tables by scripts/generateBossList.py with every language's names. Entries
    are added under the client's language, and a fight finds its entry by the
    encounter ID ENCOUNTER_START reports, so the names never have to match what
    the game says mid-fight.

    Instances can sit under further areas, any number deep: each area and
    instance names its parent area, e.g. "Area/Instance/Boss".
]]

Soundtrack.BossList = {
	Data = {},
	-- Order of the names in BossData; must match LOCALES in generateBossList.py
	Locales = { "enUS", "deDE", "esES", "esMX", "frFR", "itIT", "koKR", "ptBR", "ruRU", "zhCN", "zhTW" },
}

-- Clients whose language the data has under another code
local LOCALE_ALIASES = { enGB = "enUS", ptPT = "ptBR" }

-- Encounter ID -> its key, for the list registered at login
local keysByEncounterId = {}

function Soundtrack.BossList.GetForClient()
	local data = Soundtrack.BossList.Data
	if not IsRetail then
		return data.Classic
	end
	-- WoW Forever loads the Mainline files, so only its interface number tells it apart
	local interface = select(4, GetBuildInfo())
	if interface >= 16000 and interface < 20000 then
		return data.Forever
	end
	return data.Retail
end

-- Position of the client's language among each entry's names
local function GetLocaleIndex()
	local locale = GetLocale()
	locale = LOCALE_ALIASES[locale] or locale
	for i, code in ipairs(Soundtrack.BossList.Locales) do
		if code == locale then
			return i
		end
	end
	return 1
end

-- entry = { parent or map ID, enUS name, other names... }
local function GetName(entry, localeIndex)
	return entry[localeIndex + 1] or entry[2]
end

-- The key of an area or instance and every area above it, outermost first
local function GetPath(data, entry, localeIndex)
	local path = { GetName(entry, localeIndex) }
	local parentId = entry[1]
	while parentId do
		local parent = data.areas[parentId]
		table.insert(path, 1, GetName(parent, localeIndex))
		parentId = parent[1]
	end
	local keys = {}
	for i, segment in ipairs(path) do
		keys[i] = i == 1 and segment or (keys[i - 1] .. "/" .. segment)
	end
	return keys
end

-- Adds every listed boss to the Encounters table, except ones the user removed
-- or whose instance or area they removed.
function Soundtrack.BossList.Register()
	keysByEncounterId = {}
	local data = Soundtrack.BossList.GetForClient()
	if not data then
		return
	end

	local localeIndex = GetLocaleIndex()
	local removed = SoundtrackAddon.db.profile.removedEncounters or {}
	local events = Soundtrack.Events.GetTable(ST_ENCOUNTER)
	local instancePaths = {}
	local added = false

	for encounterId, encounter in pairs(data.encounters) do
		local mapId = encounter[1]
		local path = instancePaths[mapId]
		if not path then
			path = GetPath(data, data.instances[mapId], localeIndex)
			instancePaths[mapId] = path
		end

		local key = path[#path] .. "/" .. GetName(encounter, localeIndex)
		local keep = not removed[key]
		for _, areaKey in ipairs(path) do
			keep = keep and not removed[areaKey]
		end

		if keep then
			keysByEncounterId[encounterId] = key
			-- Parents are added before their children, which the event tree needs.
			-- Sorting waits until everything is in: there are over a thousand.
			for _, areaKey in ipairs(path) do
				if not events[areaKey] then
					Soundtrack.AddEvent(ST_ENCOUNTER, areaKey, ST_BOSS_LVL, true, nil, true)
					-- Start areas collapsed, or the tab opens on every boss in the game
					events[areaKey].expanded = false
					added = true
				end
			end
			if not events[key] then
				added = true
			end
			Soundtrack.AddEvent(ST_ENCOUNTER, key, ST_BOSS_LVL, true, nil, true)
		end
	end

	if added then
		Soundtrack.SortEvents(ST_ENCOUNTER)
	end
end

-- The listed entry for an encounter ID, or nil when it isn't listed (or was removed).
function Soundtrack.BossList.GetEncounterKey(encounterId)
	return keysByEncounterId[encounterId]
end

-- Remembers a removal, so Register doesn't bring the entry back at the next login.
function Soundtrack.BossList.Forget(key)
	local profile = SoundtrackAddon.db.profile
	profile.removedEncounters = profile.removedEncounters or {}
	profile.removedEncounters[key] = true
	-- A removed boss, or anything under a removed area, is learned afresh if fought
	for id, listedKey in pairs(keysByEncounterId) do
		if listedKey == key or listedKey:sub(1, #key + 1) == key .. "/" then
			keysByEncounterId[id] = nil
		end
	end
end

-- Older clients ignore GetRealZoneText's map ID and return the current zone
local function ZoneTextTakesMapId()
	return GetRealZoneText(0) ~= GetRealZoneText(1)
end

-- Every boss the Encounter Journal knows, as { name, encounter ID, map ID }
local function GetJournalEncounters()
	local encounters = {}
	if not EJ_GetNumTiers then
		return nil
	end
	local previousTier = EJ_GetCurrentTier and EJ_GetCurrentTier()
	for tier = 1, EJ_GetNumTiers() do
		EJ_SelectTier(tier)
		for _, isRaid in ipairs({ false, true }) do
			local index = 1
			local journalInstanceId = EJ_GetInstanceByIndex(index, isRaid)
			while journalInstanceId do
				-- Bosses are read from the selected instance; the client ignores an instance argument
				EJ_SelectInstance(journalInstanceId)
				local bossIndex = 1
				local _, _, journalEncounterId = EJ_GetEncounterInfoByIndex(bossIndex)
				while journalEncounterId do
					local name, _, _, _, _, _, encounterId, mapId = EJ_GetEncounterInfo(journalEncounterId)
					if name and encounterId and encounterId > 0 then
						table.insert(encounters, { name = name, id = encounterId, mapId = mapId })
					end
					bossIndex = bossIndex + 1
					_, _, journalEncounterId = EJ_GetEncounterInfoByIndex(bossIndex)
				end
				index = index + 1
				journalInstanceId = EJ_GetInstanceByIndex(index, isRaid)
			end
		end
	end
	-- 0 until the journal has been opened, and not a tier it accepts back
	if previousTier and previousTier >= 1 then
		EJ_SelectTier(previousTier)
	end
	return encounters
end

-- Compares the list for this client with the names and IDs the client itself
-- reports, so it can be checked without fighting every boss. Prints a summary
-- and keeps the details in SavedVariables (SoundtrackDB.global.bossCheck).
-- Run with /st checkbosses.
function Soundtrack.BossList.Check()
	if InCombatLockdown() then
		Soundtrack.Chat.Message("Boss check: leave combat first.")
		return
	end

	local data = Soundtrack.BossList.GetForClient()
	if not data then
		Soundtrack.Chat.Message("Boss check: no boss list for this version of the game.")
		return
	end

	local localeIndex = GetLocaleIndex()
	local _, build, _, interface = GetBuildInfo()
	local report = {
		locale = GetLocale(),
		build = build,
		interface = interface,
		bossesMatch = 0,
		bossNotListed = {},
		bossOnOtherMap = {},
		bossNamedDifferently = {},
		instancesMatch = 0,
		instanceNamedDifferently = {},
	}

	local journal = GetJournalEncounters()
	if journal then
		for _, boss in ipairs(journal) do
			local listed = data.encounters[boss.id]
			local label = boss.id .. " " .. boss.name
			if not listed then
				table.insert(report.bossNotListed, label .. " (map " .. tostring(boss.mapId) .. ")")
			elseif boss.mapId and listed[1] ~= boss.mapId then
				table.insert(report.bossOnOtherMap, label .. ": listed on map " .. listed[1] .. ", journal says " .. boss.mapId)
			else
				-- ENCOUNTER_START uses the list's name; the journal's can differ and that's fine
				local name = GetName(listed, localeIndex)
				if name ~= boss.name then
					table.insert(report.bossNamedDifferently, boss.id .. " listed \"" .. name .. "\", journal \"" .. boss.name .. "\"")
				end
				report.bossesMatch = report.bossesMatch + 1
			end
		end
	end

	local zoneTextChecked = ZoneTextTakesMapId()
	if zoneTextChecked then
		for mapId, instance in pairs(data.instances) do
			local listedName = GetName(instance, localeIndex)
			local zoneText = GetRealZoneText(mapId)
			if zoneText and zoneText ~= "" then
				if zoneText == listedName then
					report.instancesMatch = report.instancesMatch + 1
				else
					table.insert(report.instanceNamedDifferently, mapId .. " listed \"" .. listedName .. "\", zone \"" .. zoneText .. "\"")
				end
			end
		end
	end

	for _, list in pairs(report) do
		if type(list) == "table" then
			table.sort(list)
		end
	end
	if SoundtrackAddon.db.global then
		SoundtrackAddon.db.global.bossCheck = report
	end

	local message = Soundtrack.Chat.Message
	if journal then
		message(string.format(
			"Boss check: %d bosses match the journal, %d not listed, %d on another map, %d named differently.",
			report.bossesMatch, #report.bossNotListed, #report.bossOnOtherMap, #report.bossNamedDifferently))
	else
		message("Boss check: this client has no Encounter Journal, so only instance names were checked.")
	end
	if zoneTextChecked then
		message(string.format("Boss check: %d instance names match the zone text, %d differ.",
			report.instancesMatch, #report.instanceNamedDifferently))
	else
		message("Boss check: this client can't look up zone names by map, so instance names weren't checked.")
	end
	message("Boss check: details are saved when you log out or /reload.")
	return report
end
