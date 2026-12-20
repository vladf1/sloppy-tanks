do
 assert(game.PlaceId==0 and game:GetService("RunService"):IsEdit())
 assert(workspace:GetAttribute("Level")==nil and not workspace:GetAttribute("TestPacedHouseAssets"))
 local srv=game.ServerScriptService.SloppyTanks
 local cli=game.StarterPlayer.StarterPlayerScripts.SloppyTanks
 local function patch(module,key,value)
  local s=module.Source
  local i,j=string.find(s,key,1,true)
  assert(i and not string.find(s,key,j+1,true),key)
  module.Source=s:sub(1,i-1)..value..s:sub(j+1)
 end
 local audit=Instance.new("ModuleScript")
 audit.Name="BenchVillage"
 audit.Source=[===[__AUDIT__]===]
 audit.Parent=cli
 local key='print("OpeningDamageReady", expected)'
 patch(cli.OpeningAssets,key,[==[require(script.Parent.BenchVillage).verify(arena,"vote")
    ]==]..key)
 key="current.pieces = pieces"
 patch(srv.HouseCollapse,key,[==[
 if mapId=="Neighborhood" then
  local recorder=game.ServerScriptService.PackedBench
  local attr="Originals_"..cover.id
  assert(not recorder:GetAttribute(attr),"duplicate house")
  local ledger={}
  local static=arena:GetAttribute("PackedMeshes")~=nil
  for body,info in data.bodies do
   for i,src in info.chunks do
    local p=pieces[body][i]
    assert(p.Name=="c"..src and p.MeshContent.Uri and not p:FindFirstChildWhichIsA("Bone"))
    assert(not p:GetAttribute("BenchDonorTemplate") and not p:GetAttribute("PackedHouseSkin"))
    if static and info.stub then assert(not p.Parent)
    else assert(p.Parent==folder) end
    table.insert(ledger,{body,src,src,p.MeshContent.Uri,p.CollisionFidelity.Name})
   end
  end
  for _,src in data.ruin do
   assert(folder:FindFirstChild("c"..src),"no original floor")
  end
  recorder:SetAttribute(attr,game:GetService("HttpService"):JSONEncode(ledger))
 end
 current.pieces = pieces]==])
 key="ruins[cover] = ruin"
 patch(srv.HouseCollapse,key,key..[==[
 local result={}
 for body,info in data.bodies do
  if not info.stub then continue end
  local bones=state.bones and state.bones[body]
  local packed={}
  if bones then
   for _,bone in bones do
    assert(bone:GetAttribute("PackedBody")==body and bone.Parent.Parent.Parent==options.ruins)
    packed[bone:GetAttribute("PackedSource")]=bone.CFrame.Y<=-BURIAL_MARGIN
   end
  end
  for i,src in info.chunks do
   local original=pieces[body][i]
   local destroyed=original.Parent==nil
   if bones then
    assert(destroyed and packed[src]~=nil)
    destroyed=packed[src]
   else
    assert(destroyed or original.Parent==options.ruins)
   end
   table.insert(result,{body,src,if destroyed then "shatter" else "ruin"})
  end
 end
 game.ServerScriptService.PackedBench:SetAttribute("Sills_"..cover.id,game:GetService("HttpService"):JSONEncode(result))
]==])
 if workspace:GetAttribute("TestPackedHouses") then
  local f=srv.HouseFootings
  key='function HouseFootings.hasPacked(mapId: string): boolean'
  patch(f,key,key..[==[
 if mapId=="Neighborhood" and experimentalPack() then return true end]==])
  key='assert(uri and uri:match("^rbxassetid://[1-9]%d*$"), `invalid mesh {id}`)'
  patch(f,key,[==[if entry.group=="Sills" then
  assert(not moving and not uri and part:GetAttribute("BenchDonorTemplate")==entry.digest)
  assert(part.MeshContent.SourceType==Enum.ContentSourceType.Opaque and part.HasSkinnedMesh)
 else
  ]==]..key.."\n end")
  key='function HouseFootings.preparePacked(mapId: string, sourceHash: string)'
  patch(f,key,[==[
__COOK__
]==]..key..[==[
 if mapId=="Neighborhood" and experimentalPack() then
  cookSills(mapId,sourceHash)
  return
 end]==])
  key='then HouseCollapse.damagePartCount(plan.mapId)'
  patch(srv.Deployment,key,"then 1408")
  key='return HouseFootings.packedReady(mapId) and valid()'
  patch(srv.HouseCollapse,key,[==[local ready=HouseFootings.packedReady(mapId) and valid()
 print("BenchSillAssembly",ready,math.round((os.clock()-deadline+PACKED_ASSEMBLY_WAIT)*1000))
 return ready]==])
 end
end
