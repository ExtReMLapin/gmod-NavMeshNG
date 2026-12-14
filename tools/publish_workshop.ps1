<#
PUBLISH A NAV-ONLY ADDON TO THE STEAM WORKSHOP: DESIGN ONLY (NavMeshNG research).
NOTHING HAS EVER BEEN PUBLISHED WITH IT. By default it is a DRY RUN: it writes the .vdf that steamcmd needs and PRINTS the command.
It uploads only with -Publish AND a Steam account name in $env:GMOD_WS_USER (the owner's own, typed by him; steamcmd asks for the password
and Steam Guard itself, or reuses its cached login). An agent must never pass -Publish.

How GMod Workshop uploads work today: gmad packs the folder into a .gma, then
  steamcmd +login <user> +workshop_build_item <vdf> +quit
with a VDF {appid 4000, contentfolder = folder holding ONLY the .gma, previewfile = a jpg, title, description, changenote,
publishedfileid = 0 for a new item or the existing id to update, visibility 0 public / 1 friends / 2 private / 3 unlisted}.

Usage (dry run):
  powershell -File publish_workshop.ps1 -Gma <work>\navmesh-research\addons\x.gma -Preview <work>\navmesh-research\addons\x.jpg `
      -Title "Navmesh: d1_trainstation_02" -Description "..." -ChangeNote "first upload" -Visibility 2
#>
param(
	[Parameter(Mandatory = $true)][string]$Gma,
	[Parameter(Mandatory = $true)][string]$Preview,
	[Parameter(Mandatory = $true)][string]$Title,
	[string]$Description = "Navigation mesh (.nav) only. Install the map separately.",
	[string]$ChangeNote = "update",
	[long]$PublishedFileId = 0,
	[ValidateRange(0, 3)][int]$Visibility = 2,
	[string]$SteamCmd = "D:\steamcmd\steamcmd.exe",
	[switch]$Publish
)
$ErrorActionPreference = "Stop"
if (-not (Test-Path $Gma)) { throw "no .gma at $Gma" }
if (-not (Test-Path $Preview)) { throw "no preview image at $Preview (Steam requires one, jpg/png/gif under 1 MB)" }
$stage = Join-Path ([IO.Path]::GetTempPath()) ("navws_" + [IO.Path]::GetFileNameWithoutExtension($Gma))
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item $Gma (Join-Path $stage "addon.gma") -Force
function Esc([string]$s) { return $s.Replace('\', '\').Replace('"', '\"') }
$vdf = @"
"workshopitem"
{
	"appid"		"4000"
	"publishedfileid"		"$PublishedFileId"
	"contentfolder"		"$(Esc $stage)"
	"previewfile"		"$(Esc (Resolve-Path $Preview).Path)"
	"visibility"		"$Visibility"
	"title"		"$(Esc $Title)"
	"description"		"$(Esc $Description)"
	"changenote"		"$(Esc $ChangeNote)"
}
"@
$vdfPath = Join-Path $stage "item.vdf"
Set-Content -Path $vdfPath -Value $vdf -Encoding ascii
$user = $env:GMOD_WS_USER
$cmd = "`"$SteamCmd`" +login $(if ($user) { $user } else { '<steam user>' }) +workshop_build_item `"$vdfPath`" +quit"
Write-Output "VDF written: $vdfPath"
Write-Output "Command: $cmd"
if (-not $Publish) { Write-Output "DRY RUN: nothing uploaded (pass -Publish, as the owner, to upload)."; exit 0 }
if (-not $user) { throw "set `$env:GMOD_WS_USER to the Steam account name first" }
& $SteamCmd +login $user +workshop_build_item $vdfPath +quit
