-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Maps (client): fog and water on other addons' and the game's models (NPCs, props, ragdolls, weapons...).
-- The NPC pack's own models (bots, items, weapons) ask Q3MAP.ModelFog; a Source model knows nothing of the map's fog
-- volumes and stood in the water / fog untinted. Quake III gives every opaque model surface in a fog volume the fog
-- passes of the map (RB_FogPass): the finished surface is drawn again, first multiplying the frame buffer by a
-- colour (BLEND_ZERO / BLEND_SRC_COLOR), then adding another (BLEND_ONE / BLEND_ONE), no depth write. Here the same
-- is done with the model: the same factors, the same gamma convention ($color / colour modulation are taken as gamma
-- values and made linear, measured with the "fogcal" autotest mode: the factors are handed out encoded, as Q3NPC
-- passes them to its fog materials). The passes use flat white materials per material slot of the model
-- (MaterialOverrideByIndex): alpha-tested ones keep their cut-out, translucent / additive ones draw nothing.
-- Models with a translucent render colour / mode get their colour multiplied by the linear factor instead.

local cvNpcFog = CreateClientConVar("q3map_npcfog", "1", true, false, "Fog and water tint on other addons' and the game's models in a Quake III map's fog volumes")

local PASS = { ["$basetexture"] = "vgui/white", ["$color"] = "[1 1 1]", ["$model"] = 1 }
local plainMat = CreateMaterial("q3map_npcfog_plain", "UnlitGeneric", PASS)
local nullMat = CreateMaterial("q3map_npcfog_null", "UnlitGeneric", { ["$basetexture"] = "vgui/white", ["$model"] = 1, ["$translucent"] = 1, ["$alpha"] = 0 })

local FLAG_ADDITIVE, FLAG_ALPHATEST, FLAG_TRANSLUCENT = 128, 256, 2097152
local cutMats = {}
local function passMaterial(name)
	local m = Material(name)
	if not m or m:IsError() then return plainMat end
	local f = m:GetInt("$flags") or 0
	local shader = string.lower(m:GetShader() or "")
	if bit.band(f, FLAG_ADDITIVE + FLAG_TRANSLUCENT) ~= 0 or string.find(shader, "wireframe", 1, true) then return nullMat end
	if bit.band(f, FLAG_ALPHATEST) ~= 0 then
		local c = cutMats[name]
		if not c then
			local tex = m:GetTexture("$basetexture")
			c = CreateMaterial("q3map_npcfog_cut_" .. string.gsub(name, "[^%w]", "_"), "UnlitGeneric", {
				["$basetexture"] = tex and tex:GetName() or "vgui/white", ["$color"] = "[1 1 1]", ["$model"] = 1,
				["$alphatest"] = 1, ["$alphatestreference"] = m:GetFloat("$alphatestreference") or 0.5 })
			cutMats[name] = c
		end
		return c
	end
	return plainMat
end

-- per model: the pass material of every material slot (cached)
local slotCache = {}
local function slotsOf(ent)
	local mdl = ent:GetModel()
	if not mdl then return nil end
	local l = slotCache[mdl]
	if not l then
		l = { allPlain = true }
		for i, name in ipairs(ent:GetMaterials() or {}) do
			l[i] = passMaterial(name)
			if l[i] ~= plainMat then l.allPlain = false end
		end
		slotCache[mdl] = l
	end
	return l
end

-- draw(self, flags) is the entity's normal drawing (cl_modellight.lua wraps its lighting around it and calls this)
function Q3MAP.DrawFogged(self, flags, draw)
	draw = draw or self.DrawModel
	local mr, mg, mb, ar, ag, ab
	if cvNpcFog:GetBool() then mr, mg, mb, ar, ag, ab = Q3MAP.ModelFog(self:WorldSpaceCenter()) end
	local F = Q3MAP.NpcFogForce -- (calibration by the autotest)
	if F and mr then mr, mg, mb, ar, ag, ab = F[1], F[2], F[3], F[4], F[5], F[6] end
	if not mr then
		draw(self, flags)
		return
	end
	local slots = slotsOf(self)
	if not slots or #slots == 0 or self:GetRenderMode() ~= RENDERMODE_NORMAL or self:GetColor().a ~= 255 then
		-- translucent: only the colour is multiplied (by the linear factor: colour modulation of a normal material)
		local lr, lg, lb = Q3MAP.ModelFogLinear(self:WorldSpaceCenter())
		if lr then render.SetColorModulation(lr, lg, lb) end
		draw(self, flags)
		render.SetColorModulation(1, 1, 1)
		return
	end
	draw(self, flags)
	render.OverrideDepthEnable(true, false)
	if slots.allPlain then
		render.ModelMaterialOverride(plainMat)
	else
		for i = 1, #slots do self:SetSubMaterial(i - 1, "!" .. slots[i]:GetName()) end
	end
	render.SetColorModulation(mr, mg, mb)
	render.OverrideBlend(true, BLEND_ZERO, BLEND_SRC_COLOR, BLENDFUNC_ADD, BLEND_ZERO, BLEND_SRC_COLOR, BLENDFUNC_ADD)
	draw(self, flags)
	if ar > 0.004 or ag > 0.004 or ab > 0.004 then
		render.SetColorModulation(ar, ag, ab)
		render.OverrideBlend(true, BLEND_ONE, BLEND_ONE, BLENDFUNC_ADD, BLEND_ONE, BLEND_ONE, BLENDFUNC_ADD)
		draw(self, flags)
	end
	if slots.allPlain then
		render.ModelMaterialOverride(nil)
	else
		for i = 1, #slots do self:SetSubMaterial(i - 1) end
	end
	render.OverrideBlend(false)
	render.OverrideDepthEnable(false)
	render.SetColorModulation(1, 1, 1)
end

local function fogDraw(self, flags) Q3MAP.DrawFogged(self, flags) end

local touched = {}
local nextScan = 0

local function release()
	for e in pairs(touched) do
		if IsValid(e) and e.RenderOverride == fogDraw then e.RenderOverride = nil end
		touched[e] = nil
	end
end

-- (only for models cl_modellight.lua does not wrap: it calls DrawFogged itself)
hook.Add("Think", "q3map_npcfog", function()
	local now = RealTime()
	if now < nextScan then return end
	nextScan = now + 0.5
	local world = Q3MAP.World
	if not (world and world.ready and world.fog and world.fog.list and #world.fog.list > 0 and cvNpcFog:GetBool()) then
		if next(touched) then release() end
		return
	end
	for _, e in ipairs(ents.GetAll()) do
		local cl = e:GetClass()
		if not touched[e] and (e:IsNPC() or e:IsNextBot() or (cl:sub(1, 5) == "prop_" and cl ~= "prop_static") or cl == "class C_ClientRagdoll")
			and cl ~= "q3npc_bot" and cl ~= "q3npc_bot_npc" and not e.RenderOverride and not (Q3MAP.ModelLight and Q3MAP.ModelLight.active()) then
			e.RenderOverride = fogDraw
			touched[e] = true
		end
	end
	for e in pairs(touched) do
		if not IsValid(e) then touched[e] = nil end
	end
end)
