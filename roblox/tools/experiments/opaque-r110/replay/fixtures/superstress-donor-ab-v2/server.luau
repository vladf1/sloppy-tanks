 -- At the driver's original +0.95 s collapse check, verify each physical
 -- roof/floor chunk and the very same collision object created at stand-in.
 local records=require(game.ServerScriptService.SloppyTanks.HouseCollapse).bench
 for _,id in {71,72} do
  local row=records[id]
  local report,assemblies={},{}
  for src in row.motion do
   local info=row.parts[src]
   local p=info.p
   assert(p.Parent==arena.debrisFolder and p.CanCollide and not p.Anchored,"no motion "..src)
   assert(p:GetAttribute("BenchRaw")==src and p.Size==info.size and p.CollisionFidelity==info.fidelity)
   assert((p.Position-info.rest).Magnitude>0.001,"static roof "..src)
   local link=p:FindFirstChild("DrawBone")
   if workspace:GetAttribute("TestHybridHouses") then
    local joint=assert(link and link.Value,"no link "..src)
    assert(joint:GetAttribute("PackedSource")==src and joint:GetAttribute("PackedBody")==info.body)
    assert(p.Transparency==1 and not p.CastShadow)
   else
    assert(not link and p.Transparency<1)
   end
   -- MeshData marks clones massless. A welded non-root can contribute
   -- zero; require proof of the weld and a live positive assembly.
   local root=assert(p.AssemblyRootPart,"missing assembly "..src)
   local rootId=assert(root:GetAttribute("BenchRaw"),"foreign root "..src)
   local mass,assembly=p:GetMass(),p.AssemblyMass
   assert(row.parts[rootId] and row.parts[rootId].p==root and root.Parent==arena.debrisFolder)
   assert(root.CanCollide and not root.Anchored and assembly>0 and assembly<math.huge)
   assert(info.mass>0 and mass>=0)
   if mass==0 then
    assert(p.Massless and root~=p and root:GetMass()>0,"zero mass without a live root "..src)
    assert(table.find(p:GetConnectedParts(true),root),"not welded "..src)
   end
   table.insert(assemblies,{src,rootId,assembly})
   table.insert(report,{src,info.body,p.CollisionFidelity.Name,p.Size.X,p.Size.Y,p.Size.Z,info.mass,mass})
  end
  table.sort(report,function(a,b)return a[1]<b[1]end)
  table.sort(assemblies,function(a,b)return a[1]<b[1]end)
  print("BenchScrapAssembly"..id.." "..game:GetService("HttpService"):JSONEncode({rows=assemblies}))
  print("BenchScrapMotion"..id.." "..game:GetService("HttpService"):JSONEncode({rows=report}))
 end
 -- Preserve the normal simulation's clock, clearance check and rise animation.
 local function rebuilt(id)
  local house=arena.covers[id]
  return house.alive and house.model:GetAttribute("BenchRisen") and records[id].model==house.model
 end
 local limit=anchor+laterSeconds+13
 while os.clock()<limit and not (rebuilt(first) and rebuilt(later)) do task.wait() end
 assert(rebuilt(first) and rebuilt(later),"rebuild did not finish")
 stage(0,"rebuilt")
 while os.clock()<limit+2 and not ack do task.wait() end
 assert(ack,"rebuilt inventory unacknowledged")
 stage(0,"restrike")
 hit(later,1,"Standard")
