# NavMeshNG

**Just want to use it? Subscribe on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3860888613). Nothing to set up.**

A navmesh generator for Garry's Mod, 100 % Lua. A map with no navmesh gets one by itself, so NextBots and bots can find their way, and the known bugs of the engine's generator are avoided. It also tells other addons what is indoors, and where the buildings and their rooms are.


A better way to solve this problem would be a native multithreaded generator but we can't really expect people to install a bin module.

![The navmesh of gm_construct](images/navmesh.jpg)

## Features

| | |
|---|---|
| **Automatic** | generates at map start when it is needed, saves the mesh in `maps/`, shows a progress bar |
| **The whole map** | starts from every spawn and from the floor of the map, not from one spawn only |
| **Made for a player's body** | no area or link that a player-sized body cannot use |
| **Large areas** | the floor is cut into large areas rather than thin strips: a bot crosses fewer borders, so it costs less CPU and walks straighter |
| **Tops of props** | rocks, towers and other large props one can stand on have their area |
| **Crouch areas** | low passages are in the mesh and marked as such |
| **Ladders** | found by itself, on the right side, joined at the foot and at the top |
| **Stairs and moving walkways** | stairs are marked; folding stairs, drawbridges and hatches have their floor in the mesh |
| **Real walls** | brush entities and props fixed by the map block the way; a door never does, even locked |
| **What one can break** | boards, vent grates, panes, thin walls, planks: the way is closed while they stand, open once they are broken |
| **Water that rises** | while moving water covers a floor, no path leads into it, and a bot caught there finds the way out |
| **Damage zones** | toxic water, a live cable: they have their own areas, marked "avoid" while they are on; no path leads into one that kills |
| **No useless areas** | the 3D skybox, deep water and the invisible floors under the map are left out |
| **Indoors or outdoors** | one fast call for other addons, on the server and on the client |
| **Buildings and rooms** | rooms, floors, doors, windows and stairs of each building |
| **Replaces the engine's generator** | `navmesh.BeginGeneration()` gives this mesh |
| **Backups** | a navmesh it replaces is copied first |

Every engine bug fixed and every special case handled, in one list: **[FEATURES.md](FEATURES.md)**. How each part works and what it cannot do: **[DETAILS.md](DETAILS.md)**.

### Indoors and outdoors

Red is indoors, green is outdoors.

![The same place: indoors in red, outdoors in green](images/indoors.jpg)

### Buildings and rooms

One colour per room, a frame on each door and window, a box around the building (`gm_lakeview`).

![The rooms of a house of gm_lakeview](images/rooms.jpg)

These two only give information to other addons: on their own they change nothing in the game.

## In the game

For super admins:

- **Q menu > Utilities > NavMeshNG**: the state of the navmesh, "Generate now", the settings, and the drawings above.
- **Tool gun > NavMeshNG > Buildings and rooms**: go round what was found, one building or room at a time.

To never generate by itself: untick "Generate automatically on new maps" in the panel, or set `navmeshng_navboot 0`.

## Convars

| Convar | Default | |
|---|---|---|
| `navmeshng_navboot` | 1 | generate at map start when needed |
| `navmeshng_navboot_save` | 1 | save the mesh in `maps/` |
| `navmeshng_navboot_progress` | 1 | progress bar for the players |
| `navmeshng_navboot_server_only` | 1 | the commands work from the server console only, except those of the panel |
| `navmeshng_detour` | 1 | `navmesh.BeginGeneration()` leads here |
| `navmeshng_zones` | 1 | indoors / outdoors |
| `navmeshng_rooms` | 1 | buildings and rooms |
| `navmeshng_navgen_provider` | 1 | read the walls and floors in the map file, about two times faster; 0 = engine traces only, same mesh |
| `navmeshng_navgen_ladders` | 1 | ladders |
| `navmeshng_navgen_walkways` | 1 | folding stairs, drawbridges, hatches |
| `navmeshng_navgen_entities` | 2 | what is a wall besides the map; 1 = not the glass a shot breaks |
| `navmeshng_navbreak` | 1 | the way behind what one can break opens when it breaks; 0 = a wall for good |
| `navmeshng_navgate` | 1 | the place of a door nobody can open by hand (locked, or opened by a button alone) is red while it is shut |
| `navmeshng_navwater` | 1 | paths follow the water that moves |
| `navmeshng_navhurt` | 1 | damage zones cut out and marked "avoid"; one that kills is closed |
| `navmeshng_navtrain` | 1 | the way of a train that kills is marked "avoid", all the time |
| `navmeshng_navprep_keep_awake` | 1 | keep an empty dedicated server awake while it generates |
| `navmeshng_navwave` | 1 | the shockwave admins see when everything is ready |

65 in all; the others are fine tuning, with their help text in the game.

## Commands

| Command | |
|---|---|
| `navmeshng_generate_now [stop]` | generate again and save, or stop |
| `navmeshng_nav_prepare` | the state of the navmesh |
| `navmeshng_nav_backups`, `navmeshng_nav_restore` | list the backups, put one back |
| `navmeshng_zones_rebuild`, `navmeshng_rooms_rebuild` | compute the in/out map or the rooms again |

## Hooks

| Hook | When |
|---|---|
| `NavMeshNG_GenerationStarted` | a generation starts |
| `NavMeshNG_GenerationFinished` | it ends |
| `NavMeshNG_MeshReady` | the navmesh can be used |
| `NavMeshNG_ZonesReady` | indoors / outdoors can be asked (server and client) |
| `NavMeshNG_RoomsReady` | the buildings and rooms can be asked |
| `NavMeshNG_OpeningChanged` | a pane broke or a door was removed |

```lua
hook.Add("NavMeshNG_RoomsReady", "my_addon", function(info)
	print(info.map, info.buildings .. " buildings", info.rooms .. " rooms")
end)

-- at any time
if NavMeshNG.Zones.IsIndoor(ply:GetPos()) then ... end
local here = NavMeshNG.Rooms.Where(ply:GetPos()) -- here.building, here.level, here.room
```

Every hook, call and field, for developers and LLMs: **[API.md](API.md)**.

## Good to know

- A huge map takes time: about 10 s for `gm_construct`, about 20 minutes for `gm_fork` on a dedicated server. It is done once per map.
- The climb of a ladder is up to the code of the NextBot, and `PathFollower:Compute` needs a cost function that accepts ladders.
- Tests: 1 324 pass, 26 are skipped (they need another addon or a map of their own). How to run them: [DETAILS.md](DETAILS.md#tests).

## License

MIT, see [LICENSE](LICENSE).
