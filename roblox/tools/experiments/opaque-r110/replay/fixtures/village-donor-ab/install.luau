-- Local file in Edit only. Both arms run the normal untimed Quick Play worker
-- first, then the same r110 damage quiet/recheck gate before the one ready vote.
do
 assert(game.PlaceId==0 and game:GetService("RunService"):IsEdit())
 local srv=game.ServerScriptService.SloppyTanks
 local cli=game.StarterPlayer.StarterPlayerScripts.SloppyTanks
 local function change(module,needle,to)
  local s=module.Source
  local a,b=s:find(needle,1,true)
  assert(a and not s:find(needle,b+1,true),needle)
  module.Source=s:sub(1,a-1)..to..s:sub(b+1)
 end
 assert(not cli:FindFirstChild("BenchVillage"))
 local audit=Instance.new("ModuleScript")
 audit.Name="BenchVillage"
 audit.Source=[===[__AUDIT__]===]
 audit.Parent=cli
 change(cli.HudVote,"and not OpeningAssets.ready()","and true -- Studio: run the damage gate on a warm Play too")
 local ordinary="local proceed = OpeningAssets.waitForField(screen, cancelled)"
 change(cli.HudVote,ordinary,ordinary..[==[
  if proceed then
   local bench=require(script.Parent.BenchVillage)
   local arena=assert(workspace:FindFirstChild("Arena"))
   print("BenchOrdinaryReady",os.clock())
   assert(ballot.suggested=="Village" and map=="Village" and not ballot.deadline)
   proceed=OpeningAssets.waitForSoloField(screen,cancelled,arena,"Balanced",bench.parts)
   assert(proceed and not cancelled(),"BenchVillageGateFailed")
   bench.verify(arena,"vote")
  end
]==])
 local command='Net.remote("Command"):FireServer({'
 change(cli.HudVote,command,[==[if ready then
   local bench=require(script.Parent.BenchVillage)
   assert(bench.voted and not bench.sent,"duplicate or ungated Play")
   bench.sent=true
   print("BenchVillageVote",ballot.id)
  end
  ]==]..command)
 change(srv.HouseCollapse,"current.pieces = pieces",[==[
 if mapId=="Village" then
  local id=tostring(cover.id)
  local recorder=game.ServerScriptService.PackedBench
  assert(not recorder:GetAttribute("Originals_"..id),"duplicate preparation "..id)
  local ledger={}
  for body,info in data.bodies do
   for i,src in info.chunks do
    local p=pieces[body][i]
    local alias=group.chunks[src].template or src
    local uri=assert(p.MeshContent.Uri)
    assert(p.Name=="c"..alias and p:IsA("MeshPart") and not p:FindFirstChildWhichIsA("Bone"))
    assert(not p:GetAttribute("BenchDonorTemplate") and not p:GetAttribute("PackedHouseSkin"))
    table.insert(ledger,{body,src,alias,uri,p.CollisionFidelity.Name})
   end
  end
  recorder:SetAttribute("Originals_"..id,game:GetService("HttpService"):JSONEncode(ledger))
 end
 current.pieces = pieces]==])
 local decision="return HouseFootings.packedReady(mapId) and valid()"
 change(srv.HouseCollapse,decision,[==[
 local ready=HouseFootings.packedReady(mapId) and valid()
 print("BenchVillageAssembly",ready,math.round((os.clock()-deadline+PACKED_ASSEMBLY_WAIT)*1000))
 return ready]==])
end
