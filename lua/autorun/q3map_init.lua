-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III maps: loader. Expansion of the Quake III NPCs addon: runs Quake III .bsp maps in GMod as they
-- are (the stock maps are packed in the addon, custom ones are read from garrysmod/data/q3map/).
Q3MAP = Q3MAP or {}

local function shared(f)
	if SERVER then AddCSLuaFile(f) end
	include(f)
end
local function client(f)
	if SERVER then AddCSLuaFile(f) else include(f) end
end
local function server(f)
	if SERVER then include(f) end
end

shared("q3map/sh_inflate.lua")
shared("q3map/sh_pk3.lua")
shared("q3map/sh_bsp.lua")
shared("q3map/sh_geom.lua")
shared("q3map/sh_fog.lua")
shared("q3map/sh_aas.lua")
shared("q3map/sh_world.lua")
shared("q3map/sh_water.lua")
shared("q3map/sh_readme.lua")
shared("q3map/sh_custom.lua")
shared("q3map/sh_speakers.lua")

client("q3map/cl_textures.lua")
client("q3map/cl_shaders.lua")
client("q3map/cl_stages.lua")
client("q3map/cl_sky.lua")
client("q3map/cl_render.lua")
client("q3map/cl_mirror.lua")
client("q3map/cl_fog.lua")
client("q3map/cl_stairs.lua")
client("q3map/cl_entcull.lua")
client("q3map/cl_npcfog.lua")
client("q3map/cl_modellight.lua")
client("q3map/cl_menu.lua")

server("q3map/sv_world.lua")
server("q3map/sv_nav.lua")

-- index the maps once the file system is up
hook.Add("Initialize", "q3map_mount", function()
	local ok = Q3MAP.FS.Mount()
	print(ok and string.format("[Q3 Maps] %d Quake III maps packed, %d custom pk3", Q3MAP.FS.PackedMaps or 0, #Q3MAP.FS.Paks)
		or "[Q3 Maps] no Quake III maps found (the addon's data_static/q3map content is missing)")
	-- expansion pack: pickups, pads, teleports, weapons and bots are the NPC pack's
	if not (Q3NPC and Q3NPC.Loaded) then
		print("[Q3 Maps] The Quake III NPC pack (Quake 3 Full Pack) is missing: subscribe to it, Quake III maps cannot load without it.")
	end
end)

Q3MAP.Loaded = true
