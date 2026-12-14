# Quake III Arena Maps for Garry's Mod

Play Quake III Arena maps in Garry's Mod as they are. The addon reads real Quake III `.bsp` maps and builds them
in game: geometry, collision, lightmaps, shader effects, skies, fog, water, mirrors, movers, jump pads,
teleporters, items, CTF flags and map sounds. Nothing is converted to a Source map.

**Requires** [Quake III Arena NPCs](https://github.com/cucusawdanny/gmod-q3npcs): weapons, items, movement and bots
come from it.

Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286

## This repository

It holds the code and build tools only. **It contains no Quake III game data**, so a clone is not playable until
you build the content from your own copy of Quake III Arena.

## Building

Needs Python 3 with Pillow, and the NPC pack in a folder next to this one (or pass `--npc`).

    py -3 -I tools/build_content.py "<Quake 3 Arena>/baseq3" [--npc "<NPC pack folder>"]

This fills `data_static/q3map`, `materials/q3map`, `sound/q3map`, `maps/` and `gamemodes/quake3`. Then put the
folder in `garrysmod/addons/`, or pack it with `gmad.exe`.

## Playing

- **Map list:** category **Quake 3 Arena**, or `map q3dm17` in the console.
- **Map browser:** `q3map_menu`, or *Utilities > Quake III Maps*.
- **Custom maps:** copy the map's `.pk3`, unchanged, into `garrysmod/maps/`, restart, and pick `q3_custom_maps`
  in the map list. A bare Quake III `.bsp` goes into `garrysmod/data/q3map/maps/` instead.

## Licence

Based on id Software's [Quake III Arena source code](https://github.com/id-Software/Quake-III-Arena), translated to
Lua and changed by cucusawdanny (November-December 2026).

GNU GPL version 2 or later, without warranty: see [LICENSE](LICENSE) and [CREDITS.txt](CREDITS.txt).
Quake III Arena game data belongs to id Software / ZeniMax and is not covered by that licence.
This is an unofficial fan project.
