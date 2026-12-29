-- THE IN/OUT MAP, CLIENT: receives the file of the server (sv_zones.lua), answers NavMeshNG.Zones.IsIndoor / Lookup (sh_zonemap.lua), and for a super admin draws the
-- boxes in the world while navmeshng_zones_show is 1 (red = indoors, green = outdoors, the one you are in brighter, a cyan line up to the roof, the text under the
-- crosshair says what is here). The switches are in the panel of the Q menu (cl_navmenu.lua). The drawing comes from GryMod (cl_zonemap.lua).
--   hook NavMeshNG_ZonesReady({map, boxes})   the map has arrived on this client
--   NavMeshNG.ZonesView: .OnData(index, count, data)   .Select(pos)   .BoxAt(pos)   .HudLines(pos)   .MayDraw(ply)   .StatusText()   .Drawing()   .map

NavMeshNG = NavMeshNG or {}

local V = NavMeshNG.ZonesView or {}
NavMeshNG.ZonesView = V

local HOOK = "navmeshng_zones"
local CELL, LAYER_H = 128, 128
local MAX_DRAWN = 800

local show = CreateClientConVar("navmeshng_zones_show", "0", false, false, "Draw the in/out map of the level around you (red = indoors, green = outdoors)")
local showIn = CreateClientConVar("navmeshng_zones_show_in", "1", true, false, "In/out map drawing: the indoor zones")
local showOut = CreateClientConVar("navmeshng_zones_show_out", "1", true, false, "In/out map drawing: the outdoor zones")
local range = CreateClientConVar("navmeshng_zones_range", "3000", true, false, "In/out map drawing: how far around you, in units", 256, 20000)
local faces = CreateClientConVar("navmeshng_zones_show_faces", "1", true, false, "In/out map drawing: the filled volumes")
local edges = CreateClientConVar("navmeshng_zones_show_edges", "1", true, false, "In/out map drawing: the edges of the boxes and the line up to the roof")

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The file

local pieces, expected
local bounds -- one {mins, maxs, state} a box, made at the first drawing

local function drop()
	V.map, NavMeshNG.Zones.index, bounds, V.selected = nil, nil, nil, nil
end

function V.OnData(index, count, data)
	if count == 0 then
		pieces = nil
		drop()

		return
	end

	if index == 0 then
		pieces, expected = {data}, count
	elseif pieces and expected == count and index == #pieces then
		pieces[#pieces + 1] = data
	else
		pieces = nil

		return
	end

	if #pieces < expected then return end

	local map = NavMeshNG.ZoneMap.Decode(table.concat(pieces))
	pieces = nil
	drop()

	if map then
		V.map, NavMeshNG.Zones.index = map, NavMeshNG.ZoneMap.Index(map)

		local ran, err = pcall(hook.Run, "NavMeshNG_ZonesReady", {map = game.GetMap(), boxes = #map.boxes})

		if not ran then ErrorNoHalt("[navmeshng] NavMeshNG_ZonesReady: " .. tostring(err) .. "\n") end
	end
end

net.Receive("navmeshng_zones_data", function()
	local index, count, length = net.ReadUInt(16), net.ReadUInt(16), net.ReadUInt(16)

	V.OnData(index, count, length > 0 and net.ReadData(length) or "")
end)

-- asked until the map is there, ten times at most: the first ones may leave before the server knows this client
timer.Create(HOOK, 3, 10, function()
	if V.map then
		timer.Remove(HOOK)

		return
	end

	if pcall(net.Start, "navmeshng_zones_want") then net.SendToServer() end
end)

-- ---------------------------------------------------------------------------------------------------------------------------------------
-- The drawing

local boundsFor -- the map the boxes were made from

local function boxes()
	if not V.map then return nil end

	if bounds and boundsFor == V.map then return bounds end

	bounds, boundsFor = {}, V.map

	for i, b in ipairs(V.map.boxes) do
		local z = b.layer * LAYER_H
		bounds[i] = {mins = Vector(b.x1 * CELL, b.y1 * CELL, z - LAYER_H / 2), maxs = Vector((b.x2 + 1) * CELL, (b.y2 + 1) * CELL, z + LAYER_H / 2), state = b.state, ceil = b.ceil}
	end

	return bounds
end

local function distance2(b, p)
	local dx = math.max(b.mins.x - p.x, 0, p.x - b.maxs.x)
	local dy = math.max(b.mins.y - p.y, 0, p.y - b.maxs.y)
	local dz = math.max(b.mins.z - p.z, 0, p.z - b.maxs.z)

	return dx * dx + dy * dy + dz * dz
end

-- the boxes within the range of pos, the nearest first, of the kinds that are shown
function V.Select(pos)
	local out, far = {}, {}
	local limit = range:GetFloat() ^ 2
	local wanted = {[1] = showOut:GetBool(), [2] = showIn:GetBool()}

	for _, b in ipairs(boxes() or {}) do
		local d = wanted[b.state] and distance2(b, pos)

		if d and d <= limit then
			out[#out + 1] = b
			far[b] = d
		end
	end

	table.sort(out, function(a, b) return far[a] < far[b] end)

	for i = #out, MAX_DRAWN + 1, -1 do out[i] = nil end

	return out
end

function V.MayDraw(ply)
	return ply ~= nil and ply:IsSuperAdmin() == true
end

-- the number of the box of the place, the layers asked in the order Lookup asks them
function V.BoxAt(pos)
	if not V.map then return nil end

	local ZM = NavMeshNG.ZoneMap
	local cx, cy, layer = ZM.CellOf(pos.x), ZM.CellOf(pos.y), ZM.Layer(pos.z)

	for _, l in ipairs({layer, layer + 1, layer - 1}) do
		for i, b in ipairs(V.map.boxes) do
			if b.layer == l and cx >= b.x1 and cx <= b.x2 and cy >= b.y1 and cy <= b.y2 then return i end
		end
	end
end

-- the three lines under the crosshair (the last two nil when there is no box)
local function missing()
	return NavMeshNG.NavProgressView.Running() and "In/out map: not ready yet, see the bar at the top of the screen" or "In/out map: the server has none"
end

function V.HudLines(pos)
	if not V.map then return missing() end

	local i = V.BoxAt(pos)

	if not i then return "In/out map: unknown here (no box), counts as outdoors" end

	local b = V.map.boxes[i]
	local height = NavMeshNG.ZoneMap.CLASSES[b.ceil]
	local what = b.state == 2 and "indoors" or "outdoors"

	if not height then
		what = what .. ", open sky"
	elseif b.ceil == #NavMeshNG.ZoneMap.CLASSES then
		what = what .. ", roof " .. height .. " units up or more"
	else
		what = what .. ", roof about " .. height .. " units up"
	end

	return "In/out map: box " .. i .. " / " .. #V.map.boxes, what,
		string.format("layer %d, cells x %d..%d, y %d..%d (%d x %d)", b.layer, b.x1, b.x2, b.y1, b.y2, b.x2 - b.x1 + 1, b.y2 - b.y1 + 1)
end

function V.StatusText()
	return V.map and ("In/out map: ready, " .. #V.map.boxes .. " boxes") or missing()
end

local FACE = {[1] = Color(40, 200, 80, 25), [2] = Color(230, 60, 50, 35)}
local FACE_HERE = {[1] = Color(40, 200, 80, 70), [2] = Color(230, 60, 50, 90)}
local WIRE = {[1] = Color(60, 255, 110, 140), [2] = Color(255, 90, 70, 180)}
local ROOF = Color(0, 255, 255)
local ORIGIN, NOANGLE = Vector(0, 0, 0), Angle(0, 0, 0)
local lineFrom, lineTo = Vector(0, 0, 0), Vector(0, 0, 0)
local nextSelect, here = 0, nil
local from, shown = Vector(0, 0, 0), nil -- where the boxes were chosen, with which settings: standing still, they are not chosen again

local function draw3d(_, skybox, skybox3d)
	if skybox or skybox3d then return end

	local ply = LocalPlayer()

	if not IsValid(ply) or not V.MayDraw(ply) then return end

	if not V.selected or RealTime() >= nextSelect then
		local pos, now = ply:GetPos(), range:GetString() .. showIn:GetString() .. "/" .. showOut:GetString()
		nextSelect = RealTime() + 0.25

		if not V.selected or now ~= shown or pos:DistToSqr(from) > 256 then
			V.selected, from, shown = V.Select(pos), pos, now

			local i = V.BoxAt(pos)
			here = i and bounds and bounds[i]
		end
	end

	local showFaces, showEdges = faces:GetBool(), edges:GetBool()

	render.SetColorMaterial()

	for _, b in ipairs(V.selected) do
		if showFaces then
			render.DrawBox(ORIGIN, NOANGLE, b.mins, b.maxs, b == here and FACE_HERE[b.state] or FACE[b.state])
		end

		if showEdges then
			render.DrawWireframeBox(ORIGIN, NOANGLE, b.mins, b.maxs, WIRE[b.state], b ~= here)

			local height = NavMeshNG.ZoneMap.CLASSES[b.ceil]

			if height then
				local base = (b.mins.z + b.maxs.z) / 2
				lineFrom:SetUnpacked((b.mins.x + b.maxs.x) / 2, (b.mins.y + b.maxs.y) / 2, base)
				lineTo:SetUnpacked(lineFrom.x, lineFrom.y, base + height)
				render.DrawLine(lineFrom, lineTo, ROOF, true)
			end
		end
	end
end

local hudAt, hudText = 0, {}

local function hud()
	local ply = LocalPlayer()

	if not IsValid(ply) or not V.MayDraw(ply) then return end

	-- the lines are made a few times a second, not at each frame
	if RealTime() >= hudAt then
		hudAt, hudText = RealTime() + 0.25, {V.HudLines(ply:GetPos())}
	end

	for i, text in ipairs(hudText) do
		draw.SimpleTextOutlined(text, "DermaDefaultBold", ScrW() / 2, ScrH() / 2 + 60 + i * 18, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_TOP, 1, color_black)
	end
end

local drawing = false

function V.Drawing()
	return drawing
end

local function sync()
	drawing = show:GetBool()
	V.selected = nil

	if drawing then
		NavMeshNG.Fault.Hook("PostDrawTranslucentRenderables", HOOK, draw3d)
		NavMeshNG.Fault.Hook("HUDPaint", HOOK, hud)
	else
		hook.Remove("PostDrawTranslucentRenderables", HOOK)
		hook.Remove("HUDPaint", HOOK)
	end
end

cvars.AddChangeCallback("navmeshng_zones_show", sync, HOOK)

for _, name in ipairs({"navmeshng_zones_show_in", "navmeshng_zones_show_out", "navmeshng_zones_range"}) do
	cvars.AddChangeCallback(name, function() V.selected = nil end, HOOK)
end

sync()
