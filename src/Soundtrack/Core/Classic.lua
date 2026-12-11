IsRetail = false

-- WoW Forever loads the Mainline files too, so only its interface number tells it apart
function IsWoWForever()
	if not IsRetail then
		return false
	end
	local interface = select(4, GetBuildInfo())
	return interface >= 16000 and interface < 20000
end

-- Current retail, with what neither WoW Forever nor Classic Era has: Death Knights,
-- Evokers, the newer races, Mythic+, pet battles, the dungeon finder and so on
function IsModernRetail()
	return IsRetail and not IsWoWForever()
end
