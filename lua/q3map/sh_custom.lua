-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III maps: the user's custom maps and the map list.
-- GMod lists maps/*.bsp of its search paths, reads that list when the game starts, and Lua cannot write a .bsp
-- (tested 2026-11-12: entries mounted at run time with game.MountGMA only show after a favourite click in the
-- menu). So the map list has ONE entry for all custom maps, shipped with the addon: q3_custom_maps (Quake 3
-- Arena category), an empty carrier level that opens the custom map menu (cl_menu.lua). A map picked there
-- plays in the plain carrier level q3map_void (sv_world.lua, data/q3map/next_map.txt).
-- The custom map files themselves are never changed.

Q3MAP = Q3MAP or {}
Q3MAP.CUSTOM_LEVEL = "q3_custom_maps"

-- names of the custom maps, sorted
local function customNames()
	if not Q3MAP.FS.Mounted then Q3MAP.FS.Mount() end
	local names = {}
	for _, m in ipairs(Q3MAP.FS.Maps()) do
		if m.custom and string.find(m.name, "^[%w_%-]+$") then names[#names + 1] = m.name end
	end
	table.sort(names)
	return names
end
Q3MAP.CustomNames = customNames

-- files an earlier version generated in data/q3map (run-time map-list entries and their icons): no longer used
hook.Add("Initialize", "q3map_custom", function()
	for _, f in ipairs({ "custom_entries.dat", "custom_entries.txt", "custom_thumbs.dat", "custom_thumbs.txt" }) do
		if file.Exists("q3map/" .. f, "DATA") then file.Delete("q3map/" .. f) end
	end
end)
