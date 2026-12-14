-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III maps: writes garrysmod/data/q3map/README.txt, the place players look when they want to add a map.

local TEXT = [[
QUAKE III ARENA MAPS - CUSTOM MAPS
==================================

The official Quake III Arena maps are already in the addon: find them in the
map list under "Quake 3 Arena". This file explains how to add your own.

HOW TO ADD A MAP (.pk3)
-----------------------
1. Download the map. Quake III maps come as a .pk3 file.
2. Copy the .pk3, exactly as it is, into the game's maps folder:

       garrysmod/maps/mymap.pk3

   Do not unpack, rename or edit it. The addon only reads the file; nothing
   in it is converted or changed, so maps whose licence forbids modification
   stay untouched.
3. Restart Garry's Mod.

HOW TO ADD A BARE MAP FILE (.bsp)
---------------------------------
A Quake III .bsp on its own must NOT go into garrysmod/maps: the game would
list it and then fail to open it, because it is not a Source map. Put it here:

       garrysmod/data/q3map/maps/mymap.bsp

A bare .bsp has no textures of its own. Unless it only uses the textures of
the official maps, also put the .pk3 it came from into garrysmod/maps.

HOW TO PLAY IT
--------------
Map list: under "Quake 3 Arena", pick  q3_custom_maps  and start the game.
It opens the custom map menu with a picture of each of your maps; click one
to play it. (Close the menu by mistake and it comes back after 3 seconds.)
The game builds its map list before any addon runs, so your maps cannot be
in it under their own names: q3_custom_maps is the one entry for all of
them.

Map browser: start any map, then either

   - open the console and type:   q3map_menu
   - or use the spawn menu:       Quake 3 Settings > Quake III > Maps

and click the map. The game changes level and loads it as a standalone map.
(Right click builds it inside the map you are in instead.)

Console alternative:  q3map_load mymap   /   q3map_unload

MULTIPLAYER
-----------
The server and every player need the same map files in the same place.

OTHER FILES IN THIS FOLDER
--------------------------
cache/               lighting and texture files made while loading maps.
All of it is made by the addon and are safe to delete; they are rebuilt
when needed (console: q3map_clearcache clears the cache).

REQUIREMENT
-----------
The Quake III Arena NPCs pack (Quake 3 Full Pack) must be installed:
weapons, items, flags, jump pads and bots come from it.
]]

hook.Add("Initialize", "q3map_readme", function()
	if file.Read("q3map/README.txt", "DATA") == TEXT then return end
	file.CreateDir("q3map")
	file.Write("q3map/README.txt", TEXT)
end)
