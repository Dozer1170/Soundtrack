if not Tests then
	return
end

local Tests = Tests("Soundtrack", "BossList")

local function Encounters()
	return Soundtrack.Events.GetTable(ST_ENCOUNTER)
end

local function OnInterface(interface)
	Replace(_G, "GetBuildInfo", function()
		return "1.0.0", "1", "date", interface
	end)
end

local function OnLocale(locale)
	Replace(_G, "GetLocale", function()
		return locale
	end)
end

local function InInstance(zoneText)
	Replace(Soundtrack.ZoneEvents, "GetCurrentZonePaths", function()
		return { "Instances/" .. zoneText, "Instances" }
	end)
end

local function StartEncounter(encounterId, encounterName)
	SoundtrackAddon.db.profile.settings.EnableBattleMusic = true
	Soundtrack.BattleEvents.OnEvent(nil, "ENCOUNTER_START", encounterId, encounterName)
end

-- Names follow Soundtrack.BossList.Locales: enUS, then deDE.
local function UseList()
	Replace(Soundtrack.BossList.Data, "Retail", {
		areas = {
			[10] = { nil, "Mountain", "Berg" },
			[11] = { 10, "Depths" },
		},
		instances = {
			[1] = { nil, "Deadmines", "Todesminen" },
			[2] = { 11, "Vault" },
		},
		encounters = {
			[100] = { 1, "Edwin VanCleef", "Edwin van Cleef" },
			[101] = { 1, "Cookie" },
			[200] = { 2, "Deep Boss" },
		},
	})
	Soundtrack.BossList.Register()
end

function Tests:GetForClient_PicksTheListForEachVersion()
	Replace(Soundtrack.BossList, "Data", { Retail = "r", Forever = "f", Classic = "c" })

	OnInterface(120105)
	AreEqual("r", Soundtrack.BossList.GetForClient())

	OnInterface(16001)
	AreEqual("f", Soundtrack.BossList.GetForClient())

	Replace(_G, "IsRetail", false)
	OnInterface(11505)
	AreEqual("c", Soundtrack.BossList.GetForClient())
end

function Tests:Register_AddsBossesUnderTheirInstance()
	UseList()

	Exists(Encounters()["Deadmines"])
	Exists(Encounters()["Deadmines/Edwin VanCleef"])
	Exists(Encounters()["Deadmines/Cookie"])
	AreEqual(ST_BOSS_LVL, Encounters()["Deadmines/Cookie"].priority)
end

function Tests:Register_AddsEveryLevelOfNestedAreas()
	UseList()

	Exists(Encounters()["Mountain"])
	Exists(Encounters()["Mountain/Depths"])
	Exists(Encounters()["Mountain/Depths/Vault"])
	Exists(Encounters()["Mountain/Depths/Vault/Deep Boss"])
end

function Tests:Register_StartsNewAreasCollapsed()
	UseList()

	IsFalse(Encounters()["Deadmines"].expanded)
	IsFalse(Encounters()["Mountain/Depths"].expanded)
end

function Tests:Register_UsesTheClientLanguage()
	OnLocale("deDE")

	UseList()

	Exists(Encounters()["Todesminen/Edwin van Cleef"])
	-- No German name: the English one stands in
	Exists(Encounters()["Todesminen/Cookie"])
	Exists(Encounters()["Berg/Depths/Vault/Deep Boss"])
	AreEqual(nil, Encounters()["Deadmines"])
end

function Tests:Register_TreatsEnGBAsEnglish()
	OnLocale("enGB")

	UseList()

	Exists(Encounters()["Deadmines/Cookie"])
end

function Tests:Register_KeepsAssignedTracks()
	UseList()
	Encounters()["Deadmines/Cookie"].tracks = { "track" }
	Encounters()["Deadmines"].expanded = true

	Soundtrack.BossList.Register()

	AreEqual("track", Encounters()["Deadmines/Cookie"].tracks[1])
	IsTrue(Encounters()["Deadmines"].expanded)
end

function Tests:Register_DoesNotRestoreRemovedBossesOrAreas()
	Soundtrack.BossList.Forget("Deadmines/Cookie")
	Soundtrack.BossList.Forget("Mountain/Depths")

	UseList()

	AreEqual(nil, Encounters()["Deadmines/Cookie"])
	Exists(Encounters()["Deadmines/Edwin VanCleef"])
	AreEqual(nil, Encounters()["Mountain/Depths/Vault/Deep Boss"])
	AreEqual(nil, Soundtrack.BossList.GetEncounterKey(200))
end

function Tests:EncounterStart_FindsAListedBossByIdWhateverTheZoneIsCalled()
	UseList()
	InInstance("The Deadmines")

	StartEncounter(100, "Edwin VanCleef")

	AreEqual("Deadmines/Edwin VanCleef", Soundtrack.BattleEvents.GetCurrentEncounterKey())
	AreEqual(nil, Encounters()["The Deadmines/Edwin VanCleef"])
	AreEqual(nil, Encounters()["The Deadmines"])
end

function Tests:EncounterStart_FindsANestedBoss()
	UseList()
	InInstance("Vault")

	StartEncounter(200, "Deep Boss")

	AreEqual("Mountain/Depths/Vault/Deep Boss", Soundtrack.BattleEvents.GetCurrentEncounterKey())
end

function Tests:EncounterStart_StillSavesUnlistedBosses()
	UseList()
	InInstance("New Dungeon")

	StartEncounter(999, "New Boss")

	Exists(Encounters()["New Dungeon/New Boss"])
	AreEqual("New Dungeon/New Boss", Soundtrack.BattleEvents.GetCurrentEncounterKey())
end

function Tests:EncounterStart_SavesARemovedBossAgainWhenFought()
	UseList()
	Soundtrack.BossList.Forget("Deadmines/Cookie")
	InInstance("Deadmines")

	StartEncounter(101, "Cookie")

	Exists(Encounters()["Deadmines/Cookie"])
end

local function TrackPlayedFor()
	local played = nil
	Replace(Soundtrack, "PlayEvent", function(tableName, eventName)
		played = tableName .. ":" .. eventName
	end)
	return function()
		return played
	end
end

function Tests:EncounterStart_PlaysTheListedEntrysMusic()
	UseList()
	InInstance("The Deadmines")
	Encounters()["Deadmines/Edwin VanCleef"].tracks = { "listed" }
	local played = TrackPlayedFor()

	StartEncounter(100, "Edwin VanCleef")

	AreEqual(ST_ENCOUNTER .. ":Deadmines/Edwin VanCleef", played())
end

function Tests:EncounterStart_PlaysMusicAssignedUnderTheZoneName()
	UseList()
	InInstance("The Deadmines")
	Soundtrack.AddEvent(ST_ENCOUNTER, "The Deadmines", ST_BOSS_LVL, true)
	Encounters()["The Deadmines"].tracks = { "old" }
	local played = TrackPlayedFor()

	StartEncounter(100, "Edwin VanCleef")

	AreEqual(ST_ENCOUNTER .. ":The Deadmines", played())
end

function Tests:EncounterStart_PrefersTheListedEntryOverTheZoneName()
	UseList()
	InInstance("The Deadmines")
	Soundtrack.AddEvent(ST_ENCOUNTER, "The Deadmines", ST_BOSS_LVL, true)
	Encounters()["The Deadmines"].tracks = { "old" }
	Encounters()["Deadmines"].tracks = { "listed" }
	local played = TrackPlayedFor()

	StartEncounter(100, "Edwin VanCleef")

	AreEqual(ST_ENCOUNTER .. ":Deadmines", played())
end

function Tests:Stage_FallsBackToTheSameStageUnderTheZoneName()
	UseList()
	InInstance("The Deadmines")
	Soundtrack.AddEvent(ST_ENCOUNTER, "The Deadmines", ST_BOSS_LVL, true)
	Soundtrack.AddEvent(ST_ENCOUNTER, "The Deadmines/Edwin VanCleef", ST_BOSS_LVL, true)
	Soundtrack.AddEvent(ST_ENCOUNTER, "The Deadmines/Edwin VanCleef/Stage 2", ST_BOSS_LVL, true)
	Encounters()["The Deadmines/Edwin VanCleef/Stage 2"].tracks = { "old stage" }
	StartEncounter(100, "Edwin VanCleef")
	local played = TrackPlayedFor()

	Soundtrack.BossPhases.OnStageChanged("Edwin VanCleef", 2)

	AreEqual(ST_ENCOUNTER .. ":The Deadmines/Edwin VanCleef/Stage 2", played())
	Exists(Encounters()["Deadmines/Edwin VanCleef/Stage 2"])
end

function Tests:GeneratedData_EveryEntryHasANameAndAKnownParent()
	for _, version in ipairs({ "Retail", "Forever", "Classic" }) do
		LoadSourceFile("src/Soundtrack/Core/Encounters/BossData/" .. version .. ".lua")
		local data = Soundtrack.BossList.Data[version]
		Exists(data)
		local count = 0
		for id, encounter in pairs(data.encounters) do
			count = count + 1
			Exists(data.instances[encounter[1]], version .. " encounter " .. id .. " has no instance")
			IsTrue(type(encounter[2]) == "string" and encounter[2] ~= "")
			IsFalse(encounter[2]:find("/", 1, true) ~= nil)
		end
		for _, instance in pairs(data.instances) do
			IsTrue(instance[1] == nil or data.areas[instance[1]] ~= nil)
			IsTrue(type(instance[2]) == "string" and instance[2] ~= "")
		end
		IsTrue(count > 100, version .. " lists only " .. count .. " bosses")
	end
	AreEqual("Edwin VanCleef", Soundtrack.BossList.Data.Classic.encounters[2747][2])
end

-- A journal with one tier holding the given dungeons: { { boss = { name, encounterId, mapId }, ... }, ... }
local function UseJournal(dungeons)
	Replace(_G, "EJ_GetNumTiers", function()
		return 1
	end)
	Replace(_G, "EJ_GetCurrentTier", function()
		return 1
	end)
	Replace(_G, "EJ_SelectTier", function() end)
	Replace(_G, "EJ_GetInstanceByIndex", function(index, isRaid)
		if not isRaid and dungeons[index] then
			return 1000 + index
		end
	end)
	-- Like the client: bosses come from the selected instance, and an instance argument is ignored
	local selected = nil
	Replace(_G, "EJ_SelectInstance", function(journalInstanceId)
		selected = journalInstanceId - 1000
	end)
	Replace(_G, "EJ_GetEncounterInfoByIndex", function(index)
		local boss = selected and dungeons[selected][index]
		if boss then
			return boss[1], "", selected * 100 + index
		end
	end)
	Replace(_G, "EJ_GetEncounterInfo", function(journalEncounterId)
		local boss = dungeons[math.floor(journalEncounterId / 100)][journalEncounterId % 100]
		return boss[1], "", journalEncounterId, 0, "", 0, boss[2], boss[3]
	end)
end

local function UseZoneTexts(byMapId)
	Replace(_G, "GetRealZoneText", function(mapId)
		return byMapId[mapId] or ""
	end)
end

function Tests:Check_ReportsWhatDiffersFromTheJournalAndZoneNames()
	UseList()
	SoundtrackAddon.db.global = {}
	UseJournal({
		{ { "Edwin VanCleef", 100, 1 }, { "Cookie the Cook", 101, 1 }, { "Unlisted", 300, 1 } },
		{ { "Deep Boss", 200, 7 } },
	})
	UseZoneTexts({ [0] = "Eastern Kingdoms", [1] = "The Deadmines", [2] = "Vault" })

	local report = Soundtrack.BossList.Check()

	AreEqual(2, report.bossesMatch)
	AreEqual("300 Unlisted (map 1)", report.bossNotListed[1])
	AreEqual("200 Deep Boss: listed on map 2, journal says 7", report.bossOnOtherMap[1])
	AreEqual("101 listed \"Cookie\", journal \"Cookie the Cook\"", report.bossNamedDifferently[1])
	AreEqual(1, report.instancesMatch)
	AreEqual("1 listed \"Deadmines\", zone \"The Deadmines\"", report.instanceNamedDifferently[1])
	AreEqual(report, SoundtrackAddon.db.global.bossCheck)
end

function Tests:Check_SkipsZoneNamesWhenTheClientIgnoresTheMapId()
	UseList()
	Replace(_G, "GetRealZoneText", function()
		return "Here"
	end)

	local report = Soundtrack.BossList.Check()

	AreEqual(0, report.instancesMatch)
	AreEqual(0, #report.instanceNamedDifferently)
end

function Tests:Check_WorksWithoutAJournal()
	UseList()
	-- The test client has no Encounter Journal, like Classic Era
	UseZoneTexts({ [0] = "Eastern Kingdoms", [1] = "Deadmines" })

	local report = Soundtrack.BossList.Check()

	AreEqual(0, report.bossesMatch)
	AreEqual(1, report.instancesMatch)
end

function Tests:Check_RefusesInCombat()
	UseList()
	Replace(_G, "InCombatLockdown", function()
		return true
	end)

	AreEqual(nil, Soundtrack.BossList.Check())
end

function Tests:Check_RunsBeforeTheJournalHasBeenOpened()
	UseList()
	UseJournal({ { { "Edwin VanCleef", 100, 1 } } })
	Replace(_G, "EJ_GetCurrentTier", function()
		return 0
	end)
	Replace(_G, "EJ_SelectTier", function(tier)
		if tier < 1 then
			error("Usage: EJ_SelectTier(index) Invalid index " .. tier)
		end
	end)

	local report = Soundtrack.BossList.Check()

	AreEqual(1, report.bossesMatch)
end
