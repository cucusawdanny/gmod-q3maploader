-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): full Quake III shader stages for map surfaces, drawn by the NPC pack's stage renderer
-- (Q3NPC.RenderShader: every stage its own pass with Q3's blend function, depth write, rgbGen / alphaGen, tcMod
-- chain, animMap, alphaFunc). This file only translates a shader script read from the mounted pk3s into the
-- pack's shader definition, with the textures extracted to data/q3map/cache and the surface's lightmap page as
-- the $lightmap stage.

Q3MAP = Q3MAP or {}
Q3MAP.PortalAlpha = Q3MAP.PortalAlpha or {}

local function dataPath(file) return file and ("../data/" .. file) or nil end

local function plainColor(rg)
	local k = rg and rg[1]
	return k == nil or k == "identity" or k == "identitylighting"
end
local function isOpaqueOrFilter(st)
	local s, d = st.src, st.dst
	return not s or (s == "GL_ONE" and d == "GL_ZERO") or (s == "GL_DST_COLOR" and d == "GL_ZERO") or (s == "GL_ZERO" and d == "GL_SRC_COLOR")
end

-- texture x lightmap and nothing else: drawn in one LightmappedGeneric pass instead of stages
function Q3MAP.IsSimpleLightmapped(def)
	if def.deforms then return false end
	local tex, lm = 0, 0
	for _, st in ipairs(def.stages) do
		if st.map == "$lightmap" then
			lm = lm + 1
			if st.tcMods then return false end
		elseif st.map and string.sub(st.map, 1, 1) ~= "$" then
			tex = tex + 1
			if st.tcMods or st.anim or st.tcGen or not plainColor(st.rgbGen) or st.alphaGen or not isOpaqueOrFilter(st) then return false end
		else
			return false
		end
	end
	return tex == 1 and lm == 1
end

local VERTEX_GEN = { vertex = true, exactvertex = true, oneminusvertex = true }

-- texture x lightmap (either order) as the first two stages, then more: the pair is drawn in one LightmappedGeneric
-- pass and only the other stages as stages (cl_render.lua). Returns those other stages, or nil.
local VERTEX_RGB = { vertex = true, exactvertex = true, oneminusvertex = true, lightingdiffuse = true }
function Q3MAP.SplitLightmapPair(def)
	local st = def.stages
	if def.deforms or not st or #st < 3 then return nil end
	if not Q3MAP.IsSimpleLightmapped({ stages = { st[1], st[2] } }) then return nil end
	local rest = {}
	for i = 3, #st do
		local s = st[i]
		-- (what the pair's meshes cannot feed: a second lightmap, environment coordinates, vertex colours)
		if s.map == "$lightmap" or s.tcGen or (s.rgbGen and VERTEX_RGB[s.rgbGen[1]]) or (s.alphaGen and VERTEX_RGB[s.alphaGen[1]]) then return nil end
		rest[#rest + 1] = s
	end
	return rest
end

-- def: parsed shader script; lmFile: cache file of the surface's lightmap page (nil: none); key: unique name;
-- lmBefore: the stages follow a texture x lightmap pair drawn elsewhere (the overbright rules below apply as if the
-- lightmap stage were among them). Returns the NPC pack's compiled shader with extra fields: hasLM, needColor, hasEnv,
-- q3deforms
function Q3MAP.StagedShader(def, lmFile, key, forceNoCull, lmBefore)
	local stages = {}
	local hasLMStage, alphaTested, vertexLit = lmBefore and true or false, false, false
	local function isFilter(st)
		return (st.src == "GL_DST_COLOR" and st.dst == "GL_ZERO") or (st.src == "GL_ZERO" and st.dst == "GL_SRC_COLOR")
	end
	for _, st in ipairs(def.stages) do
		local maps, isLM
		if st.map == "$lightmap" and not lmFile then
			-- a surface without a lightmap: Quake III binds the white image there, the stage changes nothing
			maps = nil
		elseif st.depthEqual and alphaTested and isFilter(st) then
			-- "depthFunc equal" after an alpha tested stage: light only the pixels that stage drew. There is no
			-- depth-equal test to be had here, and drawn everywhere the stage darkens the whole polygon (the black
			-- boxes around coralctf's fish), so the texture is lit by the surface's vertex colours instead
			maps = nil
			vertexLit = true
		elseif st.map == "$lightmap" then
			maps = { dataPath(lmFile) }
			isLM = true
			hasLMStage = true
		elseif st.map == "$whiteimage" or st.map == "*white" then
			maps = { "$white" }
		elseif st.anim then
			maps = {}
			for _, n in ipairs(st.anim) do
				local p = Q3MAP.TexturePath(n, st.clamp)
				if p then maps[#maps + 1] = p end
			end
			if #maps == 0 then maps = nil end
		elseif st.map then
			local p = Q3MAP.TexturePath(st.map, st.clamp)
			maps = p and { p } or nil
		end
		if st.alphaFunc then alphaTested = true end
		if maps then
			stages[#stages + 1] = { maps = maps, clamp = st.clamp or isLM, src = st.src, dst = st.dst, alphaFunc = st.alphaFunc,
				rgbGen = st.rgbGen, alphaGen = st.alphaGen, tcGen = st.tcGen, tcMods = st.tcMods, fps = st.anim and st.anim.freq,
				depthWrite = st.depthWrite, q3lm = isLM or nil,
				q3filter = (st.src == "GL_DST_COLOR" and st.dst == "GL_ZERO") or (st.src == "GL_ZERO" and st.dst == "GL_SRC_COLOR") }
		end
	end
	if #stages == 0 then return nil end
	local first = stages[1]
	local blended = first.src ~= nil and not (first.src == "GL_ONE" and first.dst == "GL_ZERO")
	local nocull = forceNoCull or def.cull == "none" or def.cull == "disable" or def.cull == "twosided"
	Q3NPC.Shaders[key] = { stages = stages, translucent = blended and not first.alphaFunc, cull = nocull and "none" or nil,
		polygonOffset = def.polygonOffset }
	Q3NPC.CompiledShaders[key] = nil
	local c = Q3NPC.GetShader(key)
	if not c then return nil end
	c.deforms = nil -- (the pack's deform code is for models; map deforms are done in cl_render)
	c.q3deforms = def.deforms
	if vertexLit then c.needColor = true end
	for _, s in ipairs(c.stages) do
		local d = s.def
		if d.alphaGen and d.alphaGen[1] == "portal" then
			-- alphaGen portal (RB_CalcPortalAlpha: the fog of a portal thickens with the distance to it): the NPC pack
			-- has no such alpha, so it is a constant that cl_mirror.lua sets every frame
			Q3MAP.PortalAlpha[#Q3MAP.PortalAlpha + 1] = { def = d, range = tonumber(d.alphaGen[2]) or 256 }
			d.alphaGen = { "const", 0 }
		end
		if d.q3lm then c.hasLM = true end
		if s.env then c.hasEnv = true end
		local rg, ag = d.rgbGen and d.rgbGen[1], d.alphaGen and d.alphaGen[1]
		if VERTEX_GEN[rg] or VERTEX_GEN[ag] then c.needColor = true end
		-- Quake III shows texture x lightmap at twice the brightness (overbright bits): the multiply becomes 2 x src x dst
		if hasLMStage and d.q3filter then
			s.src, s.dst = BLEND_DST_COLOR, BLEND_SRC_COLOR
			-- the x2 above is 1.37 in the display's gamma space; Quake III's overbright (lightmap shift) plus the hardware
			-- gamma ramp make x2 there, which is 2^2.2 / 2 more in linear (stage colours above 1 hold in HDR)
			if plainColor(d.rgbGen) then d.rgbGen = { "const", 2.3, 2.3, 2.3 } end
		elseif hasLMStage and s.src == BLEND_DST_COLOR and s.dst == BLEND_SRC_ALPHA and plainColor(d.rgbGen) then
			-- the *_shiny shaders (lightmap, then the texture with dst_color / src_alpha) had no x2 at all
			d.rgbGen = { "const", 4.59, 4.59, 4.59 }
		end
	end
	return c
end
