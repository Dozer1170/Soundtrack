Soundtrack.ChangelogDialog = {}

local CURRENT_VERSION = C_AddOns.GetAddOnMetadata("Soundtrack", "Version")

-- The release the notes below were written for. scripts/package.py refuses to
-- publish when this is not the version being uploaded, so a version bump cannot
-- ship the previous release's notes. Bump it in the same edit as the notes.
local CHANGELOG_VERSION = "7.3.0"
-- Bump this whenever the notes below change and the version does not, and set it
-- back to 1 with each new version. A player who has seen this version's notes sees
-- the popup again when it goes up, so edited notes can be read without a version
-- bump. scripts/package.py refuses to build while the notes differ from the last
-- commit that changed this or CHANGELOG_VERSION.
local CHANGELOG_REVISION = 1

-- The single source of truth for this release's notes: scripts/package.py reads
-- this block straight out of this file and uploads it as the CurseForge
-- changelog, so the popup and the CurseForge release notes cannot drift apart.
-- Keep the lines hard-wrapped to about 60 characters, which is what fits the
-- popup frame.
local CHANGELOG_BODY = [[
- The Encounters tab now lists the bosses of every dungeon,
  raid and scenario in your version of the game, plus world
  bosses on retail, so you can pick music before you fight
  them. Retail, WoW Forever and Classic each have their own
  list, in your game's language.
- Boss music you've already set up is unchanged. Bosses not
  on the list are added the first time you fight them.
- World bosses are listed under their continent.
- Instances start collapsed. A boss or instance you remove
  stays off the list.
- WoW Forever and Classic no longer list events their game
  doesn't have, such as Evokers, flying mounts, Mythic+ and
  pet battles. WoW Forever adds dances for both Skyborne.
]]

-- Headed with the version the notes are for rather than the version installed:
-- the two only differ on a working copy mid-bump, and there the notes' own
-- version is the honest label.
local CHANGELOG_TEXT = "What's new in " .. CHANGELOG_VERSION .. ":\n\n" .. CHANGELOG_BODY

function Soundtrack.ChangelogDialog.CheckAndShow()
    local global = SoundtrackAddon.db.global
    if global.LastSeenVersion ~= CURRENT_VERSION or global.LastSeenChangelogRevision ~= CHANGELOG_REVISION then
        global.LastSeenVersion = CURRENT_VERSION
        global.LastSeenChangelogRevision = CHANGELOG_REVISION
        Soundtrack.ChangelogDialog.Open()
    end
end

function Soundtrack.ChangelogDialog.Open()
    SoundtrackChangelogText:SetText(CHANGELOG_TEXT)
    SoundtrackChangelogFrame:Show()
    SoundtrackChangelogFrame:Raise()
end

function Soundtrack.ChangelogDialog.Close()
    SoundtrackChangelogFrame:Hide()
end
