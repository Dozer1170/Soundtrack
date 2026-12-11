if not Tests then
  return
end

local Tests = Tests("Soundtrack", "PLAYER_ENTERING_WORLD")

local function CountOpens()
  local opens = 0
  Replace(Soundtrack.ChangelogDialog, "Open", function()
    opens = opens + 1
  end)
  return function()
    return opens
  end
end

function Tests:ChangelogDialog_ShowsOnceForANewVersion()
  local opens = CountOpens()
  SoundtrackAddon.db.global.LastSeenVersion = "1.0.0"
  Soundtrack.ChangelogDialog.CheckAndShow()
  Soundtrack.ChangelogDialog.CheckAndShow()
  AreEqual(1, opens())
end

function Tests:ChangelogDialog_ShowsAgainWhenTheNotesRevisionChanges()
  local opens = CountOpens()
  Soundtrack.ChangelogDialog.CheckAndShow()
  local revision = SoundtrackAddon.db.global.LastSeenChangelogRevision
  Exists(revision)

  -- Same version, but these notes were seen at an earlier revision
  SoundtrackAddon.db.global.LastSeenChangelogRevision = revision - 1
  Soundtrack.ChangelogDialog.CheckAndShow()
  AreEqual(2, opens())
  Soundtrack.ChangelogDialog.CheckAndShow()
  AreEqual(2, opens())
end

function Tests:ChangelogDialog_ShowsForSavesFromBeforeRevisions()
  local opens = CountOpens()
  Soundtrack.ChangelogDialog.CheckAndShow()
  SoundtrackAddon.db.global.LastSeenChangelogRevision = nil
  Soundtrack.ChangelogDialog.CheckAndShow()
  AreEqual(2, opens())
end
