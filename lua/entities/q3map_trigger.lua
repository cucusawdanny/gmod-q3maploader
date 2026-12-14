-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount: marker for a map jump pad / teleporter (trigger_push, trigger_teleport brush model).
-- Server only, invisible. It is listed in the NPC pack's Q3NPC.JumpPads so bots route over map pads the way
-- they do over placed ones: the bot code reads GetPos() and .LandPos. The touching itself is in sv_world.lua.
ENT.Type = "point"
ENT.IsQ3MapPiece = true

function ENT:Initialize()
	Q3NPC.JumpPads = Q3NPC.JumpPads or {}
	Q3NPC.JumpPads[self] = true
end

function ENT:OnRemove()
	if Q3NPC and Q3NPC.JumpPads then Q3NPC.JumpPads[self] = nil end
end
