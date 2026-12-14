-- Quake III Arena Maps for Garry's Mod
-- Copyright (C) 2026 cucusawdanny - https://github.com/cucusawdanny/gmod-q3maploader
-- Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3856176286
-- Ported Quake III Arena code: Copyright (C) 1999-2005 id Software, Inc.
-- Modified: translated from Quake III Arena's C source and changed by cucusawdanny, Nov-Dec 2026.
-- GNU GPL version 2 or later, NO WARRANTY. See LICENSE and CREDITS.txt
-- (in the addon package: data_static/q3map/license.txt and credits.txt).

-- Quake III Mount (client): the map browser (q3map_menu, also the "Maps" page of the Quake 3 Settings tab).

-- direct: change level to the map's own entry; otherwise build it inside the current map
local function request(name, direct)
	net.Start("q3map_request")
	net.WriteString(name or "")
	net.WriteBool(direct or false)
	net.SendToServer()
end

-- customOnly: the custom map menu (the level q3_custom_maps): only the user's own maps
local frame
function Q3MAP.OpenMenu(customOnly)
	if IsValid(frame) then frame:Remove() end
	if not Q3MAP.FS.Mounted then Q3MAP.FS.Mount() end

	frame = vgui.Create("DFrame")
	frame:SetTitle(customOnly and "Quake III custom maps" or "Quake III Arena maps")
	frame:SetSize(math.min(ScrW() - 80, 920), math.min(ScrH() - 80, 640))
	frame:Center()
	frame:MakePopup()

	local top = vgui.Create("DPanel", frame)
	top:Dock(TOP)
	top:SetTall(54)
	top:DockMargin(0, 0, 0, 6)
	top.Paint = nil

	local status = vgui.Create("DLabel", top)
	status:Dock(FILL)
	status:SetWrap(true)
	status:SetTextColor(color_white)
	local maps = Q3MAP.FS.Mounted and Q3MAP.FS.Maps() or {}
	if customOnly then
		local own = {}
		for _, m in ipairs(maps) do if m.custom then own[#own + 1] = m end end
		maps = own
		frame.q3empty = #own == 0
		status:SetText(#own > 0 and string.format("Your custom Quake III maps: %d. Click a map to play it.", #own)
			or "No custom maps found. Copy a map's .pk3, exactly as released, into garrysmod/maps/ and restart the game (garrysmod/data/q3map/README.txt has the details).")
	elseif Q3MAP.FS.Mounted then
		status:SetText(string.format("%d Quake III maps packed, %d custom .pk3 (from garrysmod/maps/ or garrysmod/data/q3map/).\nClick a map to play it (changes level). Right click builds it inside the current map (%s) instead.",
			Q3MAP.FS.PackedMaps or 0, #Q3MAP.FS.Paks, game.GetMap()))
	else
		status:SetText("No Quake III maps found. The addon's packed maps are missing; custom maps go into garrysmod/data/q3map/ (a map's .pk3 as released, or maps/<name>.bsp).")
	end

	if not customOnly then
		local unload = vgui.Create("DButton", top)
		unload:Dock(RIGHT)
		unload:SetWide(110)
		unload:DockMargin(6, 12, 0, 12)
		unload:SetText("Unload map")
		unload.DoClick = function() request("") end
	end

	if not customOnly and Q3NPC and Q3NPC.OpenLobby then
		local lobbyBtn = vgui.Create("DButton", top)
		lobbyBtn:Dock(RIGHT)
		lobbyBtn:SetWide(120)
		lobbyBtn:DockMargin(6, 12, 0, 12)
		lobbyBtn:SetText("Game Server (match)")
		lobbyBtn.DoClick = function() frame:Close() RunConsoleCommand("q3npc_lobby") end
	end

	local rescan = vgui.Create("DButton", top)
	rescan:Dock(RIGHT)
	rescan:SetWide(80)
	rescan:DockMargin(6, 12, 0, 12)
	rescan:SetText("Rescan")
	rescan.DoClick = function()
		Q3MAP.FS.Mount()
		-- (the custom map menu through the picker, so it keeps opening again when closed)
		if customOnly and Q3MAP.OpenPicker then Q3MAP.OpenPicker() else Q3MAP.OpenMenu(customOnly) end
	end

	local scroll = vgui.Create("DScrollPanel", frame)
	scroll:Dock(FILL)
	local grid = vgui.Create("DIconLayout", scroll)
	grid:Dock(FILL)
	grid:SetSpaceX(6)
	grid:SetSpaceY(6)

	if not Q3MAP.FS.Mounted then return frame end
	local pending = {}
	for _, m in ipairs(maps) do
		local tile = grid:Add("DButton")
		tile:SetSize(170, 150)
		tile:SetText("")
		tile.q3mapTile = true
		tile.DoClick = function()
			request(m.name, true)
			frame.q3chosen = true
			frame:Close()
		end
		tile.DoRightClick = function()
			request(m.name, false)
			frame.q3chosen = true
			frame:Close()
		end
		tile.Paint = function(self, w, h)
			surface.SetDrawColor(self:IsHovered() and 70 or 35, self:IsHovered() and 60 or 35, 35, 255)
			surface.DrawRect(0, 0, w, h)
			if self.shot then
				surface.SetDrawColor(255, 255, 255, 255)
				surface.SetMaterial(self.shot)
				surface.DrawTexturedRect(3, 3, w - 6, 110)
			end
			draw.SimpleText(m.name, "DermaDefaultBold", w / 2, 118, color_white, TEXT_ALIGN_CENTER)
			draw.SimpleText(m.longname or (m.custom and "custom map" or ""), "DermaDefault", w / 2, 133, Color(200, 200, 200), TEXT_ALIGN_CENTER)
		end
		if m.thumb then
			tile.shot = Material(m.thumb, "smooth")
		elseif m.levelshot then
			pending[#pending + 1] = { tile = tile, shot = m.levelshot }
		end
	end
	-- level shots are extracted from the pk3 a few per frame
	local i = 0
	timer.Create("q3map_menu_shots", 0, 0, function()
		if not IsValid(frame) then timer.Remove("q3map_menu_shots") return end
		local t = SysTime()
		while SysTime() - t < 0.01 do
			i = i + 1
			local p = pending[i]
			if not p then timer.Remove("q3map_menu_shots") return end
			if IsValid(p.tile) then p.tile.shot = Q3MAP.GetImageMaterial(p.shot, true) end
		end
	end)
	return frame
end

concommand.Add("q3map_menu", function() Q3MAP.OpenMenu() end)

-- The map list has one entry for all custom maps, "q3_custom_maps" (Quake 3 Arena category; sh_custom.lua): an
-- empty carrier level in which the custom map menu opens by itself. Closed without picking a map, it opens again
-- 3 seconds later, since the empty level has nothing else to offer (not when there are no custom maps: then it
-- only says how to add one). Any other carrier level with no map to build opens the full browser once.
local function emptyCarrier()
	if not GetGlobalBool("q3map_void", false) or not GetGlobalBool("q3map_empty", false) or GetGlobalString("q3map_name", "") ~= "" or Q3MAP.World then return false end
	return not (Q3MAP.Jobs and Q3MAP.Jobs.load ~= nil)
end
Q3MAP.MENU_REOPEN = 3
local function openPicker()
	if not emptyCarrier() then return end
	-- the plain carrier level is the Quake III "Game Server" lobby of the NPC pack (Q3NPC.OpenLobby, cl_lobby.lua)
	if string.lower(game.GetMap()) == "q3map_void" and Q3NPC and Q3NPC.OpenLobby then Q3NPC.OpenLobby() return end
	local customOnly = string.lower(game.GetMap()) == Q3MAP.CUSTOM_LEVEL
	local f = Q3MAP.OpenMenu(customOnly)
	if not customOnly or not IsValid(f) or f.q3empty then return end
	local oldClose = f.OnClose
	f.OnClose = function(self, ...)
		if oldClose then oldClose(self, ...) end
		if self.q3chosen then return end
		timer.Create("q3map_picker_reopen", Q3MAP.MENU_REOPEN, 1, function()
			if not IsValid(frame) then openPicker() end
		end)
	end
end
Q3MAP.OpenPicker = openPicker
hook.Add("InitPostEntity", "q3map_picker", function()
	timer.Simple(4, openPicker)
end)

hook.Add("PopulateToolMenu", "q3map_menu", function()
	-- the "Quake 3 Settings" tab (registered by the NPC pack's cl_menu.lua, category "Quake III"): a page "Maps"
	spawnmenu.AddToolMenuOption("Quake3Settings", "Quake III", "q3map_maps", "Maps", "", "", function(panel)
		panel:ClearControls()
		panel:Help("Quake III Arena maps are in the map list under Quake 3. The browser also lists custom maps from garrysmod/data/q3map/.")
		panel:Button("Open the map browser", "q3map_menu")
		panel:Button("Unload the Quake III map", "q3map_unload")
		panel:NumSlider("Lightmap brightness", "q3map_lightscale", 0.5, 4, 2)
		panel:ControlHelp("How bright the map's baked lighting is (a multiplier on the lightmaps, 0.5 to 4). Higher is brighter. Default: 2.00. Press \"Rebuild the map's graphics\" to apply it to a loaded map.")
		panel:CheckBox("Use lightmaps (off: vertex lighting)", "q3map_lightmode")
		panel:NumSlider("Curve detail", "q3map_patchlevel", 1, 10, 0)
		panel:ControlHelp("How smooth curved surfaces (arches, pipes, bowls) are: segments per curve, 1 to 10. Higher is smoother but costs more frame rate. Default: 5. Press \"Rebuild the map's graphics\" to apply it to a loaded map.")
		panel:Button("Rebuild the map's graphics", "q3map_rebuild")
		panel:Button("Clear the extracted texture cache", "q3map_clearcache")
	end)
end)
