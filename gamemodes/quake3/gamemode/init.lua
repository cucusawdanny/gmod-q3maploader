-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

include("shared.lua")
AddCSLuaFile("shared.lua")
AddCSLuaFile("cl_init.lua")

-- Choosing this gamemode starts at the Quake III lobby (the Game Server screen, in the void level): on any level that
-- isn't a Quake III map level, go to maps/q3map_void.bsp
hook.Add("InitPostEntity", "q3_gamemode_lobby", function()
	timer.Simple(1, function()
		if #ents.FindByName("q3map_void") > 0 then return end
		if file.Exists("maps/q3map_void.bsp", "GAME") then RunConsoleCommand("changelevel", "q3map_void") end
	end)
end)
