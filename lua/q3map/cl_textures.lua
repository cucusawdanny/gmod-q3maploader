-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): textures straight from the mounted pk3s.
-- GMod can load .jpg / .png from garrysmod/data as materials, so images are extracted once into
-- data/q3map/cache (JPG as is, TGA converted to PNG) and loaded from there.

Q3MAP = Q3MAP or {}

local sbyte, schar, ssub, tconcat = string.byte, string.char, string.sub, table.concat
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local floor = math.floor

local CACHE = "q3map/cache/"

-- ---- PNG writer (stored deflate: no compression, the files are a local cache) ----
local crcTable
local function crc32(s)
	if not crcTable then
		crcTable = {}
		for i = 0, 255 do
			local c = i
			for _ = 1, 8 do
				if band(c, 1) == 1 then c = bxor(rshift(c, 1), 0xEDB88320) else c = rshift(c, 1) end
			end
			crcTable[i] = c
		end
	end
	local c = 0xFFFFFFFF
	for i = 1, #s do c = bxor(rshift(c, 8), crcTable[band(bxor(c, sbyte(s, i)), 255)]) end
	c = bxor(c, 0xFFFFFFFF)
	if c < 0 then c = c + 4294967296 end
	return c
end
local function be32(n)
	return schar(floor(n / 16777216) % 256, floor(n / 65536) % 256, floor(n / 256) % 256, n % 256)
end
local function chunk(kind, data)
	return be32(#data) .. kind .. data .. be32(crc32(kind .. data))
end
local function adler32(s)
	local a, b = 1, 0
	local n = #s
	local i = 1
	while i <= n do
		local last = math.min(i + 5551, n) -- largest run before the sums need a modulo
		for j = i, last do
			a = a + sbyte(s, j)
			b = b + a
		end
		a, b = a % 65521, b % 65521
		i = last + 1
	end
	return b * 65536 + a
end
-- raw: scanlines, each prefixed with filter byte 0. colorType 2 = RGB, 6 = RGBA
function Q3MAP.EncodePNG(w, h, colorType, raw)
	local parts = { "\120\1" }
	local n, i = #raw, 1
	while i <= n do
		local len = math.min(65535, n - i + 1)
		local final = (i + len > n) and 1 or 0
		parts[#parts + 1] = schar(final, len % 256, floor(len / 256), 255 - len % 256, 255 - floor(len / 256))
		parts[#parts + 1] = ssub(raw, i, i + len - 1)
		i = i + len
	end
	parts[#parts + 1] = be32(adler32(raw))
	return "\137PNG\r\n\26\n" .. chunk("IHDR", be32(w) .. be32(h) .. schar(8, colorType, 0, 0, 0))
		.. chunk("IDAT", tconcat(parts)) .. chunk("IEND", "")
end

-- ---- TGA reader -> PNG scanlines ----
-- returns w, h, raw RGBA scanlines (top row first, filter bytes included), hasAlpha
function Q3MAP.DecodeTGA(s)
	local idLen, cmapType, kind = sbyte(s, 1, 3)
	if cmapType ~= 0 or (kind ~= 2 and kind ~= 10 and kind ~= 3) then return nil end
	local w = sbyte(s, 13) + sbyte(s, 14) * 256
	local h = sbyte(s, 15) + sbyte(s, 16) * 256
	local bpp, desc = sbyte(s, 17, 18)
	local bytes = bpp / 8
	if bytes ~= 3 and bytes ~= 4 and bytes ~= 1 then return nil end
	local pos = 19 + idLen
	local npix = w * h
	local px = {} -- one string per pixel (RGBA)
	local function pixel(o)
		if bytes == 4 then
			local b, g, r, a = sbyte(s, o, o + 3)
			return schar(r, g, b, a)
		elseif bytes == 3 then
			local b, g, r = sbyte(s, o, o + 2)
			return schar(r, g, b, 255)
		end
		local v = sbyte(s, o)
		return schar(v, v, v, 255)
	end
	if kind == 10 then
		local i = 0
		while i < npix do
			local c = sbyte(s, pos)
			if not c then return nil end
			pos = pos + 1
			local count = c % 128 + 1
			if c >= 128 then
				local p = pixel(pos)
				pos = pos + bytes
				for _ = 1, count do
					i = i + 1
					px[i] = p
				end
			else
				for _ = 1, count do
					i = i + 1
					px[i] = pixel(pos)
					pos = pos + bytes
				end
			end
		end
	else
		if #s < pos + npix * bytes - 1 then return nil end
		for i = 1, npix do
			px[i] = pixel(pos)
			pos = pos + bytes
		end
	end
	local topDown = band(desc, 0x20) ~= 0
	local rows = {}
	for y = 0, h - 1 do
		local src = topDown and y or (h - 1 - y)
		rows[y + 1] = "\0" .. tconcat(px, "", src * w + 1, src * w + w)
	end
	return w, h, tconcat(rows), bytes == 4
end

-- ---- cache + materials ----
local texCache = {}
local dirsMade = false
local function ensureDirs()
	if dirsMade then return end
	file.CreateDir("q3map")
	file.CreateDir("q3map/cache")
	dirsMade = true
end
local function writeFile(name, data)
	ensureDirs()
	local f = file.Open(name, "wb", "DATA")
	if not f then return false end
	f:Write(data)
	f:Close()
	return true
end
Q3MAP.WriteCache = function(name, data) return writeFile(CACHE .. name, data) end
Q3MAP.CachePath = CACHE

local function cacheName(path, ext)
	return CACHE .. string.gsub(string.gsub(path, "%.[a-z]+$", ""), "[^%w]", "_") .. ext
end

-- loads a data/ image as a texture; flags like "mips smooth noclamp"
function Q3MAP.DataTexture(dataPath, flags)
	local m = Material("../data/" .. dataPath, flags)
	if not m or m:IsError() then return nil end
	return m:GetTexture("$basetexture"), m
end

Q3MAP.ImageMaterials = Q3MAP.ImageMaterials or {}
Q3MAP.TextureFiles = Q3MAP.TextureFiles or {}   -- key -> data/ relative cache file
Q3MAP.TexStats = { loaded = 0, converted = 0, missing = 0 }

-- Quake III image name (with or without extension) -> a path for Material(), or nil when there is no such image.
-- Packed textures are plain materials: the NPC pack's (materials/q3npc/<quake path>) or this addon's
-- (materials/q3map/<quake path>). Images of the user's own maps are read from their .pk3 / loose files and
-- written to the data cache once (JPG as is, TGA as PNG); the originals are never changed.
local pathCache = {}
local PACKED = { "q3npc/", "q3map/" }
function Q3MAP.TexturePath(name)
	name = string.lower(string.gsub(name, "\\", "/"))
	local p = pathCache[name]
	if p ~= nil then return p or nil end
	local stem = string.match(name, "^(.*)%.[a-z0-9]+$") or name
	for _, base in ipairs(PACKED) do
		for _, ext in ipairs({ ".png", ".jpg" }) do
			if file.Exists("materials/" .. base .. stem .. ext, "GAME") then
				p = base .. stem .. ext
				break
			end
		end
		if p then break end
	end
	if not p then
		local path = Q3MAP.FS.FindImage(name)
		if path then
			local isJpg = ssub(path, -4) == ".jpg"
			local out = cacheName(path, isJpg and ".jpg" or ".png")
			if not file.Exists(out, "DATA") then
				local data = Q3MAP.FS.Read(path)
				if data and not isJpg then
					local w, h, raw = Q3MAP.DecodeTGA(data)
					data = w and Q3MAP.EncodePNG(w, h, 6, raw) or nil
					Q3MAP.TexStats.converted = Q3MAP.TexStats.converted + 1
				end
				if data then writeFile(out, data) end
			end
			if file.Exists(out, "DATA") then p = "../data/" .. out end
		end
	end
	pathCache[name] = p or false
	return p
end

-- Quake III image name -> ITexture, or nil. The texture keeps its alpha.
function Q3MAP.GetTexture(name, clamp)
	local key = string.lower(name) .. (clamp and "|c" or "")
	local t = texCache[key]
	if t ~= nil then return t or nil end
	local tex
	local path = Q3MAP.TexturePath(name)
	if path then
		local m = Material(path, clamp and "mips smooth" or "mips smooth noclamp")
		if m and not m:IsError() then
			tex = m:GetTexture("$basetexture")
			Q3MAP.ImageMaterials[key] = m
		end
	end
	if tex then Q3MAP.TexStats.loaded = Q3MAP.TexStats.loaded + 1 else Q3MAP.TexStats.missing = Q3MAP.TexStats.missing + 1 end
	texCache[key] = tex or false
	return tex
end

-- the image as a material (UnlitGeneric), for UI
function Q3MAP.GetImageMaterial(name, clamp)
	if not Q3MAP.GetTexture(name, clamp) then return nil end
	return Q3MAP.ImageMaterials[string.lower(name) .. (clamp and "|c" or "")]
end

concommand.Add("q3map_clearcache", function()
	local files = file.Find(CACHE .. "*", "DATA")
	for _, f in ipairs(files or {}) do file.Delete(CACHE .. f) end
	texCache, pathCache = {}, {}
	print("[Q3 Maps] cache cleared: " .. #(files or {}) .. " files")
end, nil, "Delete the extracted lightmap / texture cache in garrysmod/data/q3map/cache (made again the next time a map loads; run q3map_rebuild afterwards to redraw the loaded map)")
