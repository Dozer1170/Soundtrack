Soundtrack.ChangelogDialog = {}

local CURRENT_VERSION = C_AddOns.GetAddOnMetadata("Soundtrack", "Version")

-- The release the notes below were written for. scripts/package.py refuses to
-- publish when this is not the version being uploaded, so a version bump cannot
-- ship the previous release's notes. Bump it in the same edit as the notes.
local CHANGELOG_VERSION = "7.2.0"

-- The single source of truth for this release's notes: scripts/package.py reads
-- this block straight out of this file and uploads it as the CurseForge
-- changelog, so the popup and the CurseForge release notes cannot drift apart.
-- Keep the lines hard-wrapped to about 60 characters, which is what fits the
-- popup frame.
local CHANGELOG_BODY = [[
- New Status/AFK event: plays while you are away and stops
  when you come back.
- The default track list now includes WoW Forever's music,
  387 tracks under "forever", plus Midnight and other retail
  tracks that were missing from it.
- Default tracks that showed a length of 0:00 now show their
  real length.
- Druid Aquatic Form music now plays even when Travel Form
  has no music assigned, and recognises the separate Aquatic
  and Flight Forms on WoW Forever and Classic.
- Aquatic Form music now takes over from Swimming music when
  both have tracks.
- Flight Form now shows under its own name on WoW Forever and
  Classic instead of as a blank entry.
]]

-- Headed with the version the notes are for rather than the version installed:
-- the two only differ on a working copy mid-bump, and there the notes' own
-- version is the honest label.
local CHANGELOG_TEXT = "What's new in " .. CHANGELOG_VERSION .. ":\n\n" .. CHANGELOG_BODY

function Soundtrack.ChangelogDialog.CheckAndShow()
    local lastSeen = SoundtrackAddon.db.global.LastSeenVersion or ""
    if lastSeen ~= CURRENT_VERSION then
        SoundtrackAddon.db.global.LastSeenVersion = CURRENT_VERSION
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
