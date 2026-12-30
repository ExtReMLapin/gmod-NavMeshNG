# The contract: what our navmesh tells a bot

Garry's Mod has no rule that every navmesh follows. This page is ours: what each thing of a map becomes in the mesh, how your code reads it, and what your bot should do with it.

**Everything is in the navmesh itself.** Your addon needs no call of ours: `navmesh.*`, `CNavArea` and `CNavLadder` are enough, if your bots compute their path again every second or two. [One hook](#when-the-map-changes) lets them react at once instead.

The calls for the rooms and the indoors are in [API.md](API.md), the reasons of our choices in [FEATURES.md](FEATURES.md#choices-we-stand-by), how each part works in [DETAILS.md](DETAILS.md).

1. [The rules in short](#the-rules-in-short)
2. [Thing by thing](#thing-by-thing)
3. [Ask for a path](#ask-for-a-path)
4. [Search the way yourself](#search-the-way-yourself)
5. [What stands in a closed area](#what-stands-in-a-closed-area)
6. [When the map changes](#when-the-map-changes)
7. [What the mesh does not tell](#what-the-mesh-does-not-tell)
8. [Your own marks](#your-own-marks)
9. [When this contract holds](#when-this-contract-holds)

## The rules in short

| Your code sees | It means | Your bot |
|---|---|---|
| no area | nobody can stand there, or nobody should go there (the bottom of a lake) | does not go |
| `area:IsBlocked()` | closed **for now** | goes round, or [opens the way](#what-stands-in-a-closed-area) |
| ... with `NAV_MESH_TRANSIENT` | what stands there can go away: most often one can **break** it, sometimes only an event of the map takes it away | breaks it, or goes round |
| ... without it | a door nobody can open by hand, an open trapdoor, the hole of a broken plank, or a wall | waits, or goes round |
| `area:IsDamaging()` | it hurts there **now** | goes round; if it is the only way, you decide: cross or wait |
| `NAV_MESH_AVOID`, and links that lead in | the way of a train, or the choice of the mapper | goes round if it can |
| `NAV_MESH_AVOID`, and no link that leads in | flooded, or it kills at once: do not go in **now** | stays out. If it is inside, the links that are left lead it out |
| no link that leads in, no `NAV_MESH_AVOID` | a place one cannot walk to (a roof) | does not choose it as a goal |
| a link one way only | one falls or jumps there and cannot come back the same way | thinks before it goes |
| a ladder that `area:GetLadders()` does not give, or with no area at its other end | it cannot be taken from this area, or not now | forgets it |
| `area:IsUnderwater()` | the floor is wet **now**, an inch of water or toxic water included. With this addon it follows the water; the game alone answers false on a new mesh, and never changes its answer afterwards | nothing to do: where it is too deep there is no area, or no link in |
| `NAV_MESH_CROUCH` | a standing body does not fit | crouches |
| `NAV_MESH_STAIRS` | stairs | walks up, does not jump |
| `NAV_MESH_NO_JUMP`, `NAV_MESH_PRECISE`, `NAV_MESH_CLIFF` | low ceiling; narrow, walk straight; beside a drop of 300 u or more with no railing | takes care |

The blocked areas, the damage, the "avoid" of a danger or of the water, the links and the ladders that are cut come and go while the map runs. The rest stays.

## Thing by thing

| In the map | In the mesh | It ends |
|---|---|---|
| boards, vent grate, pane, wall one can break | blocked + `NAV_MESH_TRANSIENT`; the links stay | when it breaks, is taken away or comes loose |
| wall that an event of the map takes away | the same | when it is gone |
| plank one can walk on and break | a floor like any other; **once broken**, blocked and without links | after a map cleanup |
| `prop_door_rotating`, locked | blocked by the game itself; the links stay | when it is unlocked |
| garage door, sliding gate, `func_door`: locked, or opened by a button only | blocked while it is shut; the links stay | when it **begins** to open (wait until it is out of the way), or when it is unlocked if a hand can then open it. Blocked again once it is shut |
| any other shut door: a hand or a trigger opens it | **no mark, no hook**: your bot has to see it and open it, see [below](#what-stands-in-a-closed-area) | |
| locked hatch (a door in a floor or a ceiling) | the floors above and below stay free; the ladder through it has no area at its ends, the falls through it have no link | when it is unlocked or opens |
| trapdoor one walks on | shut: a floor. **Open**: blocked, and the floor **around** it gets links down to the floor below, 200 u at most | when it shuts |
| water that rises (deeper than 64 u) | `NAV_MESH_AVOID`, no link in, links out | when it goes down |
| water that stays, deeper than 64 u | no area | never |
| toxic pool, live cable (a `trigger_hurt`) | areas of their own, `IsDamaging()` + `NAV_MESH_AVOID` | 2 s after it is switched off |
| what kills at once (200 damage a second or more) | the same, and no link in | the same |
| way of a train that kills | areas of their own, `NAV_MESH_AVOID`, no `IsDamaging()` | never |
| ladder | given by the area at its foot and the area at its top (`GetBottomArea()`, `GetTopForwardArea()`, never the other three); one ladder from each floor to the next | |
| ladder that begins 64 to 200 u over the floor | one only goes **down** it: given by the area at the top only, although `GetBottomArea()` names the floor below | never |
| ladder that leads to no floor | not in the mesh | |
| ladder that the map turned off | still given by the areas, but with no area at its ends | when the map turns it on |
| ledge, gap, window sill | a link: 54 u up, 200 u down, 150 u across at most | |
| low passage, 39 u at least | `NAV_MESH_CROUCH` | never |
| `func_nav_blocker`, marks put by a person | kept as they are | |
| `func_nav_avoid`, `func_nav_prefer` | `NAV_MESH_FUNC_COST`: the flag does not say which of the two | |
| prop that can move, or that a player spawned | no floor on it, no wall | |

Several can be true in one place (a locked door in a flooded room): the way opens when all of them are over. Every flag of the game: [the table](DETAILS.md#the-flags-of-an-area).

## Ask for a path

`path:Compute(bot, goal)`, the search of the game, reads a part of this only:

| | |
|---|---|
| blocked areas | never crossed. Your cost function is not even called for them: no cost can let a bot through |
| links that are cut | never taken |
| `NAV_MESH_AVOID`, `IsDamaging()` | **ignored** without a cost function of yours |
| ladders | **never taken** without a cost function of yours |
| a way that needs a door opened or a board broken | never proposed, even when it is the only one |

Three traps, all measured:

- **No way**: `Compute` answers false, but the path it leaves is "valid". It ends with a straight line to the goal, through the walls. Read the answer.
- **A goal in a blocked area**: it answers true, and the path stops in the area before.
- **A bot that stands in a blocked area** (a door shut on it): it finds no way at all, not even out. Walk it straight to the nearest area beside that is not blocked, then ask.

A cost function that reads the marks:

```lua
local found = path:Compute(bot, goal, function(area, from, ladder, elevator, length)
	if not IsValid(from) then return 0 end

	local dist = IsValid(ladder) and ladder:GetLength() or length > 0 and length or area:GetCenter():Distance(from:GetCenter())

	if area:IsDamaging() then dist = dist * 20 -- it hurts there now; return -1 instead for a bot that never crosses it
	elseif area:HasAttributes(NAV_MESH_AVOID) then dist = dist * 5 end -- the way of a train, deep water, or the choice of a mapper

	if area:HasAttributes(NAV_MESH_CROUCH) then dist = dist * 2 end

	if not IsValid(ladder) then -- a bot that cannot climb: return -1 when there is a ladder
		local up = from:ComputeAdjacentConnectionHeightChange(area)

		if up > bot.loco:GetJumpHeight() or up < -bot.loco:GetDeathDropHeight() then return -1 end
		if up > bot.loco:GetStepHeight() then dist = dist * 3 end -- the bot has to jump
	end

	return from:GetCostSoFar() + dist
end)

if not found then path:Invalidate() end -- no way now: choose another goal, or try again later
```

Then your bot has to do what the path asks: `loco:Jump()` or `loco:JumpAcrossGap()` for a link that goes up more than a step or over a gap, the climb of a ladder, a smaller hull in a crouch area. A NextBot does none of these by itself.

**To choose a goal**: `navmesh.GetNavArea` and `navmesh.GetNearestNavArea` give blocked areas too. Take an area that is not blocked and not `IsDamaging()`, then ask for a path: only its answer says if one can walk there.

## Search the way yourself

`area:GetAdjacentAreas()` gives the blocked areas too, and `area:GetLadders()` the ladders that are off. The ways out of an area, as our mesh means them:

```lua
local function WaysFrom(area)
	local ways = {}

	for _, to in ipairs(area:GetAdjacentAreas()) do
		if not to:IsBlocked() then ways[#ways + 1] = {to = to} end
	end

	for _, ladder in ipairs(area:GetLadders()) do -- those that can be taken from here
		local low, high = ladder:GetBottomArea(), ladder:GetTopForwardArea()
		local to = high == area and low or high

		if IsValid(to) and to ~= area and not to:IsBlocked() then ways[#ways + 1] = {to = to, ladder = ladder} end
	end

	return ways
end
```

This is also the only way to let a bot plan "I break this board, it is shorter": keep the blocked areas in your search, at a high price, and look at what stands in them.

## What stands in a closed area

The mesh says "closed for now", not by what. The thing is there, look at it:

```lua
local DOORS = {prop_door_rotating = true, func_door = true, func_door_rotating = true, func_movelinear = true, momentary_door = true}

-- what closes this area, and what one can do: "break", "locked", "door"; nil: nothing a bot can do
local function WhatBlocks(area)
	local low, high = area:GetCorner(0), area:GetCorner(2)
	OrderVectors(low, high)
	local door

	for _, ent in ipairs(ents.FindInBox(low - Vector(16, 16, 0), high + Vector(16, 16, 72))) do
		if ent:IsSolid() and ent:CreatedByMap() and not ent:IsNPC() then
			if area:HasAttributes(NAV_MESH_TRANSIENT) and ent:Health() > 0 and ent:GetInternalVariable("m_takedamage") ~= 0 then return ent, "break" end
			if DOORS[ent:GetClass()] then door = ent end
		end
	end

	if door then return door, door:GetInternalVariable("m_bLocked") == true and "locked" or "door" end
end
```

- "break": hit it until the area is no longer blocked.
- "locked": somebody has to unlock it. "door": something else opens it, a button most of the time; the mesh does not know which.
- **A shut door on an area that is not blocked** can be opened: when a trace in front of your bot meets one of the `DOORS`, call `door:Use(bot, bot)` and wait until it has moved.

## When the map changes

A path is worked out once, from the mesh of that moment: a bot already on its way does not know that a passage closed. Two ways to follow:

- **without us**: compute the path again every second or two. The new path takes the mesh as it is now;
- **with the hook** `NavMeshNG_AreasChanged`: it gives the list of the areas whose marks, links or ladders changed. Is one of them on my path? Then compute it again.

```lua
hook.Add("NavMeshNG_AreasChanged", "my_bots", function(areas)
	local changed = {}
	for _, area in ipairs(areas) do changed[area:GetID()] = true end

	for _, bot in ipairs(my_bots) do
		if not bot.path:IsValid() then bot.repath = true end -- it had no way: perhaps now

		for _, segment in ipairs(bot.path:GetAllSegments() or {}) do
			if IsValid(segment.area) and changed[segment.area:GetID()] then bot.repath = true break end
		end
	end
end)
```

- It comes in the moment after the change, within a second for the water. One event can call it more than once.
- After a map cleanup everything is as at the start of the map, and the hook gives what changed.
- **When the whole mesh is made again**, all the areas you kept are dead: `IsValid(area)` first, and keep places, not areas nor their numbers. `NavMeshNG_MeshReady` says that the new ones are there. While the new mesh is made, the old one is used without the marks of the moment.

## What the mesh does not tell

- **What opens the way**: which button, which key.
- **Lifts, moving platforms, teleporters**: no link goes by them.
- **Folding stairs and drawbridges**: their floor is in the mesh even while they are folded away. Look before you send somebody there.
- **Where a train is**, and the dangers that move, that a filter keeps for somebody, or that no `trigger_hurt` makes: a swinging cable, a blade, a fire.
- **Who a danger hurts**: one that hurts players only is marked too.
- **A ladder that ends behind something one can break**: it is not cut.
- **What others change**: another addon (`MarkAsBlocked`, `Disconnect`...), or the map that switches a `func_nav_*` brush, is in the mesh but not in our hook.
- **A body larger than a player's** (26 u wide, 72 u high, 36.5 u crouched): the mesh is not made for it.
- `area:GetLightIntensity()` is 1 everywhere: the light is not computed.
- The numbers of the areas have holes: go through `navmesh.GetAllNavAreas()`, not from 1 to `GetNavAreaCount()`.

## Your own marks

The simplest is to put none: keep your own table of the areas you refuse and answer -1 for them in your cost function. If you do mark the mesh:

- an area that you blocked, or marked "avoid", before us stays so: we never take off a mark that was there;
- on an area that we hold already, your mark goes away with ours: put it again when it changes;
- `MarkAsUnblocked()` takes the mark of everybody off, ours too, and ours comes back at the next change only;
- `navmesh.Save()` writes the mesh without our marks of the moment.

## When this contract holds

For a mesh of ours, which is every map unless a server turned the generation off. To know it:

```lua
local info = NavMeshNG and NavMeshNG.ReadyInfo() -- nil: no addon, or no finished mesh
if info and info.ours then ... end
```

On another navmesh, the water, the dangers, the doors and the ladders are followed too, but the areas are not cut around them: a mark may cover a larger floor, or be missing. What one can break is not followed there.

A server can turn a part off: `navmeshng_navbreak` (what breaks), `navmeshng_navgate` (doors and hatches, but a locked `prop_door_rotating` is marked by the game), `navmeshng_navwater` (water), `navmeshng_navhurt` (dangers), `navmeshng_navtrain` (trains), `navmeshng_detour` (`IsUnderwater()`). All are on by default.
