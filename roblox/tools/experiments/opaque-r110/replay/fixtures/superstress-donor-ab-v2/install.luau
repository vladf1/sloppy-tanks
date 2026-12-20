-- Installed only in disposable forced-Team copies. Neither arm can submit its
-- untimed vote with pending collision bodies. No changes to the ordinary draw gate.
do
 assert(game.PlaceId==0 and game:GetService("RunService"):IsEdit())
 assert(workspace:GetAttribute("Level")=="Superstress")
 local function patch(m,needle,replacement)
  local s=m.Source
  local i,j=s:find(needle,1,true)
  assert(i and not s:find(needle,j+1,true),needle)
  m.Source=s:sub(1,i-1)..replacement..s:sub(j+1)
 end
 local cli=game.StarterPlayer.StarterPlayerScripts.SloppyTanks
 local srv=game.ServerScriptService.SloppyTanks
 assert(not cli:FindFirstChild("BenchScrap"))
 local audit=Instance.new("ModuleScript")
 audit.Name="BenchScrap"
 audit.Source=[===[__AUDIT__]===]
 audit.Parent=cli
 patch(cli.HudVote,"and not OpeningAssets.ready()","and true -- include already-warm openings in this trial")
 local field="local proceed = OpeningAssets.waitForField(screen, cancelled)"
 patch(cli.HudVote,field,field..[==[
  if proceed then
   assert(ballot.suggested=="Superstress" and map=="Superstress" and not ballot.deadline)
   local bench=require(script.Parent.BenchScrap)
   local arena=assert(workspace:FindFirstChild("Arena"))
   local start=os.clock()
   print("BenchScrapOrdinary",start)
   proceed=OpeningAssets.waitForSoloField(screen,cancelled,arena,"Balanced",bench.parts)
   assert(proceed and not cancelled() and arena==workspace.Arena,"Scrap damage gate failed")
   bench.verify(arena,"vote",cancelled)
   print("BenchScrapGuardMs",math.round(1000*(os.clock()-start)))
  end
]==])
 local send='Net.remote("Command"):FireServer({'
 patch(cli.HudVote,send,[==[if ready then
   local bench=require(script.Parent.BenchScrap)
   assert(bench.voted and not bench.sent,"unguarded or repeated Team launch")
   bench.sent=true
   print("BenchScrapVote",ballot.id)
  end
  ]==]..send)
 -- Unlike CDN MeshParts, locally made originals have no URI or reliable c<id> name.
 local m=srv.HouseCollapse
 patch(m,"local HouseCollapse = {}","local HouseCollapse = { bench = {} }")
 local clone="part.CFrame = frame * CFrame.new(center)"
 patch(m,clone,clone..[==[
   if group.script.Name=="Bodies_Superstress" then part:SetAttribute("BenchRaw",id) end
]==])
 local done="current.building = false"
 patch(m,done,done..[==[
 if mapId=="Superstress" then
  local hybrid=workspace:GetAttribute("TestHybridHouses")
  local ledger={model=model,parts={},motion={},raw=0,total=0}
  local function record(src,p,body)
   assert(p:IsA("MeshPart") and not p:GetAttribute("BenchDonorTemplate") and not p:GetAttribute("PackedHouseSkin"))
   assert(not p.MeshContent.Uri and p.MeshContent.SourceType==Enum.ContentSourceType.Opaque)
   assert(p:GetAttribute("BenchRaw")==src and not ledger.parts[src] and not p:FindFirstChildWhichIsA("Bone"))
   assert(p.CollisionFidelity==Enum.CollisionFidelity.Hull or p.CollisionFidelity==Enum.CollisionFidelity.Box)
   if p.Parent==folder then ledger.raw+=1 else assert(hybrid and not p.Parent) end
   ledger.total+=1
   ledger.parts[src]={p=p,body=body,size=p.Size,rest=p.Position,fidelity=p.CollisionFidelity,mass=p:GetMass()}
  end
  if not hybrid then
   for i,src in data.ruin do record(src,pieces[0][i],0) end
  end
  for body,info in data.bodies do
   for i,src in info.chunks do
    record(src,pieces[body][i],body)
    if info.roof and (info.sheet or info.floor) then ledger.motion[src]=true end
   end
  end
  assert(ledger.total==(if hybrid then 105-#data.ruin else 105))
  assert(ledger.raw==(if hybrid then 48 else 105) and next(ledger.motion))
  local prev=HouseCollapse.bench[cover.id]
  assert(not prev or prev.model~=model,"reused old house")
  HouseCollapse.bench[cover.id]=ledger
  folder:SetAttribute("BenchReady",cover.id)
 end
]==])
 local clear="rising[cover] = nil\n\t\t\t-- Arena.restore"
 patch(srv.Levels.Superstress,clear,'rise.model:SetAttribute("BenchRisen",true)\n\t\t\t'..clear)
end
