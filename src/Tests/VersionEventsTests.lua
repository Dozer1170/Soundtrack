if not Tests then
  return
end

local Tests = Tests("Soundtrack", "PLAYER_ENTERING_WORLD")

-- Events retail has that neither WoW Forever nor Classic Era can ever fire. Events
-- named after a spell (Soar, Camouflage, Flight Form...) aren't listed: a spell the
-- game lacks has no name, so those already drop out, and the test client has no spells.
local MODERN_RETAIL_MISC = {
  "SOUNDTRACK_EVOKER", "SOUNDTRACK_MOUNT_FLYING", "SOUNDTRACK_LFG_COMPLETE", "SOUNDTRACK_MYTHIC_PLUS_EVENTS",
  "SOUNDTRACK_MYTHIC_PLUS_START", "SOUNDTRACK_MYTHIC_PLUS_COMPLETE_TIMED",
  "SOUNDTRACK_MYTHIC_PLUS_COMPLETE_OVER_TIME",
}
local EVERY_VERSION_MISC = {
  "SOUNDTRACK_DRUID", "SOUNDTRACK_ROGUE", "SOUNDTRACK_SWIMMING", "SOUNDTRACK_AFK",
}

local function UseVersion(version)
  IsRetail = version ~= "Classic"
  local interface = version == "Forever" and 16001 or (version == "Retail" and 120000 or 11505)
  Replace(_G, "GetBuildInfo", function() return "x", "1", "date", interface end)
end

local function RegisterEverything()
  SoundtrackAddon.db.profile.events[ST_MISC] = {}
  SoundtrackAddon.db.profile.events[ST_DANCE] = {}
  SoundtrackAddon.db.profile.events[ST_PETBATTLES] = {}
  Soundtrack.Misc.Initialize()
  Soundtrack.DanceEvents.Initialize()
  Soundtrack.PetBattleEvents.Initialize()
  Soundtrack.MountEvents.Initialize()
  return Soundtrack.Events.GetTable(ST_MISC), Soundtrack.Events.GetTable(ST_DANCE),
    Soundtrack.Events.GetTable(ST_PETBATTLES)
end

local function CountKeys(t)
  local n = 0
  for _ in pairs(t) do
    n = n + 1
  end
  return n
end

function Tests:VersionChecks_TellTheThreeVersionsApart()
  UseVersion("Retail")
  IsTrue(IsModernRetail())
  IsFalse(IsWoWForever())
  UseVersion("Forever")
  IsFalse(IsModernRetail())
  IsTrue(IsWoWForever())
  UseVersion("Classic")
  IsFalse(IsModernRetail())
  IsFalse(IsWoWForever())
  IsRetail = true
end

function Tests:Retail_ListsRetailOnlyEvents()
  UseVersion("Retail")
  local misc, dance, pets = RegisterEverything()
  for _, name in ipairs(MODERN_RETAIL_MISC) do
    Exists(misc[_G[name]], name)
  end
  Exists(misc[SOUNDTRACK_ACHIEVEMENT])
  Exists(dance["Dracthyr female"])
  IsTrue(dance["Windshaper Skyborne male"] == nil)
  Exists(pets[SOUNDTRACK_PVP_DUEL])
end

function Tests:ForeverAndClassic_HideRetailOnlyEvents()
  for _, version in ipairs({ "Forever", "Classic" }) do
    UseVersion(version)
    local misc, dance, pets = RegisterEverything()
    for _, name in ipairs(MODERN_RETAIL_MISC) do
      IsTrue(misc[_G[name]] == nil, version .. " lists " .. name)
    end
    for _, name in ipairs(EVERY_VERSION_MISC) do
      Exists(misc[_G[name]], version .. " is missing " .. name)
    end
    Exists(dance["Troll female"])
    IsTrue(dance["Blood Elf male"] == nil, version .. " lists Blood Elf")
    AreEqual(0, CountKeys(pets))
  end
  IsRetail = true
end

function Tests:Forever_ListsSkyborneDancesAndAchievements()
  UseVersion("Forever")
  local misc, dance = RegisterEverything()
  Exists(dance["High Order Skyborne female"])
  Exists(dance["Windshaper Skyborne male"])
  Exists(misc[SOUNDTRACK_ACHIEVEMENT])
  Exists(misc[SOUNDTRACK_BARBERSHOP])
  IsRetail = true
end

function Tests:Classic_HasNoAchievements()
  UseVersion("Classic")
  local misc = RegisterEverything()
  IsTrue(misc[SOUNDTRACK_ACHIEVEMENT] == nil)
  IsRetail = true
end

function Tests:Navigation_HidesPetBattlesOutsideRetail()
  UseVersion("Forever")
  LoadSourceFile("src/Soundtrack/Core/UI/SoundtrackNavigation.lua")
  IsTrue(SoundtrackNav.GetItemById("petbattles") == nil)
  Exists(SoundtrackNav.GetItemById("dances"))
  UseVersion("Retail")
  LoadSourceFile("src/Soundtrack/Core/UI/SoundtrackNavigation.lua")
  Exists(SoundtrackNav.GetItemById("petbattles"))
end
