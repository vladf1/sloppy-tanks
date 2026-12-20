 -- Caller owns the original first two shots, timings and camera. Observe references
 -- across reparenting. These are eligibility samples, not proof of visible pixels.
 local observer=require(player.PlayerScripts.SloppyTanks.BenchVillage)
 observer.verify(arena,"hull")
 local rows,rigs,physical,remaining={},{},{},{}
 local tag=require(storage.Shared.Config).OpeningMeshTag
 for id,held in observer.held do
  local row={rigs={},moves={},samples=0,unsafe=0,raw={hidden={},backed={},visible={}}}
  rows[id]=row
  remaining[id]=table.clone(observer.plan[tostring(id)].motion)
  for p,s in held do
   if s.rig then
    local item={name=p.Name,uri=s.uri,donor=s.donor,backed=0,shown=0,ruin=0,camera=0}
    table.insert(row.rigs,item)
    rigs[p]=item
   end
  end
 end
 local function moved(id,src,p)
  local info=assert(remaining[id][src])
  assert(p.Name=="c"..info[2] and p:IsA("MeshPart") and not rigs[p] and not p:GetAttribute("PackedHouseSkin"))
  assert(p.MeshContent.SourceType==Enum.ContentSourceType.Uri and p.MeshContent.Uri)
  local hidden=p.Transparency>=1
  assert(not hidden,"changed collider visibility")
  rows[id].moves[src]=p.MeshContent.Uri
  physical[p]=true
  remaining[id][src]=nil
 end
 local function inspect(id,camera)
  local row=rows[id]
  row.samples+=1
  for p,s in observer.held[id] do
   if s.rig then
    assert(p.Parent and p:IsDescendantOf(arena) and p.MeshContent.Uri==s.uri and p:GetAttribute("BenchDonorTemplate")==s.donor,"lost rig")
    assert(not p.CanCollide and not p.CanTouch and not p.CanQuery,"physical rig")
    if s.donor then assert(p.MeshContent.SourceType==Enum.ContentSourceType.Opaque and p.MeshSize.Magnitude>0) end
   end
   if not p.Parent then continue end
   if not physical[p] and p.CanCollide and p.Parent==arena.Debris then
    for src,m in remaining[id] do
     if p.Name=="c"..m[2] then moved(id,src,p) break end
    end
   end
   local backed=backings[id]==true and backedParts[p]
   if not s.rig then
    assert(s.uri and p.MeshContent.Uri==s.uri and p.TextureContent.Uri==s.texture)
    local state=if p.Transparency>=1 then "hidden" elseif backed then "backed" else "visible"
    local tally=row.raw[state]
    local mesh=status(s.uri)
    local texture=if s.texture then status(s.texture) else "Success"
    tally[mesh]=(tally[mesh] or 0)+1
    if s.texture then
     local key="texture"..texture
     tally[key]=(tally[key] or 0)+1
    end
    if mesh~="Success" or texture~="Success" then
     tally.first=tally.first or {ms(),p.Name,s.uri,mesh,texture,camera==id}
     if state=="visible" then
      row.unsafe+=1
      row.firstUnsafe=row.firstUnsafe or tally.first
     end
    end
   end
   if p.Transparency>=1 then
    if s.rig and rigs[p].shown>0 and p:HasTag(tag) then row.rehidden=true end
    continue
   end
   if s.rig then
    local item=rigs[p]
    if backed then item.backed+=1 else
     item.shown+=1
     if p.LocalTransparencyModifier>=1 then row.rehidden=true end
     if p.Parent.Name=="Ruins" then
      item.ruin+=1
      if camera==id then item.camera+=1 end
     end
    end
   end
  end
 end
 local function sweep()
  local ids=http:JSONDecode(script:GetAttribute("Sweep"))
  local layout=require(storage.Shared.Layout).maps[level]
  local M=require(storage.Shared.Config).M
  local frames,missed,lethal={},{},{}
  for _,id in ids do frames[id]={} end
  -- CAMERA
  pulse:FireServer("continue")
  local deadline=os.clock()+10+#ids*3.5
  while not finished and os.clock()<deadline do
   run.RenderStepped:Wait()
   updateBackings()
   if focus then inspect(focus,renderedView) end
  end
  listener:Disconnect()
  run:UnbindFromRenderStep("SweepView")
  assert(finished and index==#ids,"incomplete camera sweep")
  local visited,moves,total=0,0,0
  for id,row in rows do
   for p,s in observer.held[id] do
    if s.rig then
     assert(p.Parent and p:IsDescendantOf(arena) and p.MeshContent.Uri==s.uri and p:GetAttribute("BenchDonorTemplate")==s.donor)
     local item=rigs[p]
     if p.Parent.Name=="Ruins" and p.Transparency>=1 and not p.CastShadow and not p:HasTag(tag) then
      local margin=require(storage.Shared.Config).HouseSkinBurialMargin
      local root=assert(p:FindFirstChildWhichIsA("Bone"))
      local count=0
      for _,joint in root:GetChildren() do
       assert(joint.CFrame.Y<=-margin,"retired rig has a surviving bone")
       count+=1
      end
      item.retiredBones=count
     end
     total+=1
    end
   end
   if not frames[id] and id~=first and id~=later then continue end
   visited+=1
   row.at=frames[id]
   row.missing=remaining[id]
   for _ in row.moves do moves+=1 end
   script:SetAttribute("Village_"..id,http:JSONEncode(row))
  end
  log("VillageSweep",{visited=visited,moves=moves,retained=total,missed=missed,lethal=lethal})
 end
