 local done="current.building = false"
 patch(m,done,done..[==[
 if mapId=="StressTest" then
  local id=tostring(cover.id)
  local recorder=game.ServerScriptService.PackedBench
  assert(not recorder:GetAttribute("Originals_"..id),"duplicate preparation "..id)
  local ledger={}
  for body,info in data.bodies do
   for i,src in info.chunks do
    local p=pieces[body][i]
    assert(p:GetAttribute("BenchRaw")==src and p:IsA("MeshPart") and not p:FindFirstChildWhichIsA("Bone"))
    assert(p.MeshContent.SourceType==Enum.ContentSourceType.Opaque and not p.MeshContent.Uri)
    assert(not p:GetAttribute("BenchDonorTemplate") and not p:GetAttribute("PackedHouseSkin"))
    assert(p.CollisionFidelity==Enum.CollisionFidelity.Hull or p.CollisionFidelity==Enum.CollisionFidelity.Box)
    assert(p:GetMass()>0 and p.Size.Magnitude>0)
    table.insert(ledger,{body,src,group.chunks[src].template or src,p.CollisionFidelity.Name,p.Size.X,p.Size.Y,p.Size.Z,p:GetMass()})
   end
  end
  recorder:SetAttribute("Originals_"..id,game:GetService("HttpService"):JSONEncode(ledger))
  folder:SetAttribute("BenchReady",cover.id)
 end
]==])
 local choice="return HouseFootings.packedReady(mapId) and valid()"
 patch(m,choice,[==[
 local ready=HouseFootings.packedReady(mapId) and valid()
 print("BenchStressTestAssembly",ready,math.round((os.clock()-deadline+PACKED_ASSEMBLY_WAIT)*1000))
 return ready]==])
end
