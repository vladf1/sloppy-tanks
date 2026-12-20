-- Scratch only. Both arms retain r109's real readiness, launch and cancellation flow.
do
	assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit())
	local function change(module, needle, replacement)
		local s = module.Source
		local start, last = string.find(s, needle, 1, true)
		assert(start and not string.find(s, needle, last + 1, true), needle)
		module.Source = string.sub(s, 1, start - 1) .. replacement .. string.sub(s, last + 1)
	end
	local hybrid = workspace:GetAttribute("TestHybridHouses")
	assert(
		workspace:GetAttribute("TestPacedHouseAssets") == false and workspace:GetAttribute("TestPackedHouses") == hybrid
	)
	local server = game.ServerScriptService.SloppyTanks
	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks
	assert(server.HouseCollapse.Source:find("local PACKED_ASSEMBLY_WAIT = 2", 1, true))
	if hybrid then
		local wait = "return HouseFootings.packedReady(mapId) and valid()"
		change(
			server.HouseCollapse,
			wait,
			[==[local ready=HouseFootings.packedReady(mapId)
 local current=valid()
 print("BenchAssemblyDecision", if not current then "cancelled" elseif ready then "packed" else "fallback",
  "budget",PACKED_ASSEMBLY_WAIT,"elapsedMs",math.round((os.clock()-deadline+PACKED_ASSEMBLY_WAIT)*1000),
  "pending",HouseFootings.pending(mapId),"ready",ready)
 return ready and current]==]
		)
		change(server.Deployment, "then HouseCollapse.damagePartCount(plan.mapId)", "then __HYBRID_PARTS__")
	end
	local point = 'print("OpeningDamageReady", expected)'
	change(client.OpeningAssets, point, [==[
do
 local hybrid=workspace:GetAttribute("TestHybridHouses")
 local planned=game:GetService("HttpService"):JSONDecode([=[__PER_HOUSE__]=])
 local targets=game:GetService("HttpService"):JSONDecode([=[__TARGETS__]=])
 local cooked=0
 local seen,uris={},{}
 local n,raw,skins,joints=0,0,0,0
 local function exact()
  if arena:GetAttribute("PackedReleasePending") then return false end
  if hybrid and arena:GetAttribute("PackedMeshes")~=__SKINS__ then return false end
  if not hybrid and arena:GetAttribute("PackedMeshes")~=nil then return false end
  for _,part in parts do
   local bodies=part.Parent
   local house=bodies and bodies.Parent
   local id=house and tostring(house:GetAttribute("CoverId"))
   local uri=part.MeshContent.Uri
   if not id or not planned[id] or not part:IsDescendantOf(arena)
     or house:GetAttribute("Kind")~="House" or bodies.Name~="Bodies" or part.Transparency<1 then return false end
   if not seen[id] then seen[id]={raw=0,skins=0,joints=0} end
   local sample=seen[id]
   local root=part:FindFirstChildWhichIsA("Bone")
   local key=id.."/"..part.Name
   -- Raw c1..c3 on house 63 share names with skins. Keep their namespaces separate.
   local target=hybrid and part:GetAttribute("PackedHouseSkin") and targets[key]
   if target then
    if part:GetAttribute("BenchDonorTemplate")~=target.uri or uri or part.MeshContent.SourceType~=Enum.ContentSourceType.Opaque or not part:GetAttribute("PackedHouseSkin")
     or not root or root.Name~="r"..target.chunk or #root:GetChildren()~=#target.sources
     or part.MeshSize.Magnitude<=0 then return false end
    if target.texture and part.TextureContent.SourceType~=Enum.ContentSourceType.Opaque
       and part.TextureContent.Uri~=target.texture then return false end
    for i,src in target.sources do
     local joint=root:FindFirstChild("b"..target.chunk.."_"..i)
     if not joint or not joint:IsA("Bone") or joint:GetAttribute("PackedSource")~=src or joint:GetAttribute("PackedBody")~=target.bodies[i] then return false end
    end
    targets[key]=nil
    cooked+=1
   else
    if part:GetAttribute("PackedHouseSkin") or part:GetAttribute("BenchDonorTemplate") or not uri or uri=="" or part.MeshContent.SourceType~=Enum.ContentSourceType.Uri then return false end
    if not uris[uri] then n+=1 uris[uri]=true end
   end
   if part:GetAttribute("PackedHouseSkin") then
    if not root or part.CanCollide or part.CanQuery or part.CanTouch then return false end
    local count=#root:GetChildren()
    sample.skins+=1
    sample.joints+=count
    skins+=1
    joints+=count
   else
    if root then return false end
    sample.raw+=1
    raw+=1
   end
  end
  for id,row in planned do
   local found=seen[id]
   if not found or found.raw~=(if hybrid then row.raw else row.stock)
      or found.skins~=(if hybrid then row.skins else 0)
      or found.joints~=(if hybrid then row.joints else 0) then return false end
  end
  return (not hybrid or not next(targets)) and cooked==(if hybrid then __SKINS__ else 0) and n==(if hybrid then __HYBRID_IDS__ else __STOCK_IDS__)
 end
 if not exact() then
  warn("BenchBadDamageInventory",raw,skins,joints,n,cooked)
  return recover()
 end
 print("BenchDamageInventory",raw,skins,joints,n,cooked)
end
]==] .. point)
end
