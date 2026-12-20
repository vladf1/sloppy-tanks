-- Keep the five opening donor checks untouched. Then visit the URI-free
-- clones, retaining the exact instance reference captured at first control.
-- Render flags and approximate projected bounds do not establish pixel coverage.
local function sweep()
 local ids=http:JSONDecode(script:GetAttribute("Sweep"))
 local tag=require(storage.Shared.Config).OpeningMeshTag
 local M=require(storage.Shared.Config).M
 -- INSERT_FRUSTUM
 local motion=http:JSONDecode([=[__MOTION_MAP__]=])
 local layout=require(storage.Shared.Layout).maps[level]
 local watch,rows,missing,links,frames={}, {}, {}, {}, {}
 local missed,lethal={},{}
 local all,bindings=0,0
 for _,id in ids do
  rows[id]={}
  frames[id]={}
  missing[id]=motion[tostring(id)]
  links[id]={}
 end
 for p,orig in opaquePart do
  local id=orig.owner
  local entry=assert(expectedOpaque[orig.key])
  assert(entry.part==p)
  bindings+=verifyOpaque(p,entry)
  all+=1
  local row
  if rows[id] then
   if p.Transparency<1 or not p:HasTag(tag) or p.Parent.Name~="Bodies" then missed[tostring(id)]="visibleBeforeSweep" end
   row={owner=id,name=p.Name,key=orig.key,donor=entry.uri,joints=orig.joints,texture=p.TextureContent.Uri,
    unbacked=0,backed=0,ruin=0,retired=0,projected=0,center=0,camera=0,cameraRuin=0}
   table.insert(rows[id],row)
  end
  table.insert(watch,{part=p,owner=id,initial=p.Parent,donor=entry.uri,texture=entry.texture,
    row=row,spheres=if row then bindBounds(p,id) else nil})
 end
 assert(all==125 and bindings==1085)
 for _,id in ids do assert(#rows[id]==expected[tostring(id)][1]) end
 local phase,focus,view,frame="waiting",nil,first,0
 local index=0
 local finished=false
 local function frameFor(id,offset)
  local def=layout.cover[id]
  local at=Vector3.new(def.x,def.h*0.35,def.z)*M
  return CFrame.lookAt(at+offset*M,at)
 end
 local camera=frameFor(first,Vector3.new(7,14,15))
 local renderedView
 run:BindToRenderStep("SweepView",Enum.RenderPriority.Last.Value+10,function()
  workspace.CurrentCamera.CFrame=camera
  workspace.CurrentCamera.FieldOfView=46
  renderedView=view
 end)
 local listener=pulse.OnClientEvent:Connect(function(kind,id,step)
  if kind~="sweep" then return end
  phase=step
  if step=="end" then finished=true return end
  frames[id][step]=ms()
  if step=="reveal" or step=="damaged" then
   if step=="damaged" then missed[tostring(id)]="damagedBeforeStrike" end
   index+=1
   assert(ids[index]==id,"bad sweep order")
   focus=id
  elseif step=="lethal" then
   table.insert(lethal,id)
  elseif step=="close" then
   camera=frameFor(id,Vector3.new(7,14,15))
   view=id
  elseif step=="ruin" then
   camera=frameFor(id,Vector3.new(-7,14,-15))
  end
  assert(focus==id)
 end)
 local function linked()
  for _,link in collections:GetTagged("PackedHouseMotion") do
   local bone=link.Value
   local p=link.Parent
   local skin=bone and bone.Parent and bone.Parent.Parent
   local donor=opaquePart[skin]
   if not donor or not p or not missing[donor.owner] then continue end
   local id=donor.owner
   local src=tostring(bone:GetAttribute("PackedSource"))
   assert(p.Name=="c"..src and p.Transparency==1 and p:IsA("MeshPart") and not p:GetAttribute("PackedHouseSkin"),"unexpected moving collider")
   if not missing[id][src] then continue end
   assert(missing[id][src]==bone:GetAttribute("PackedBody"),"wrong bone holds collider")
   if p.CanCollide and p:IsDescendantOf(arena.Debris) then
    local mesh=p.MeshContent
    assert(mesh.SourceType==Enum.ContentSourceType.Uri and mesh.Uri and mesh.Uri~="","wrong collider source")
    links[id][src]=mesh.Uri
    missing[id][src]=nil
   end
  end
 end
 local function observe(item,now)
  local p,row=item.part,item.row
  assert(p.Parent and p:IsDescendantOf(arena) and p:GetAttribute("PackedHouseSkin"),"lost sweep donor")
  assert(not p.CanCollide and not p.CanTouch and not p.CanQuery,"physical donor")
  local mesh=p.MeshContent
  assert(mesh.SourceType==Enum.ContentSourceType.Opaque and not mesh.Uri and p.MeshSize.Magnitude>0 and p:GetAttribute("BenchDonorTemplate")==item.donor,"changed or empty donor")
  if not row then return end
  local ruin=p.Parent.Name=="Ruins"
  if p.Parent~=item.initial and not ruin then row.unexpectedParent=true end
  if p.Transparency>=1 then
   if not p:HasTag(tag) then
    if row.ruin==0 then row.spentEarly=true end
    row.retired+=1
   elseif row.unbacked>0 then row.unexpectedHidden=true end
   return
  end
  if not row.firstSeen then
   row.firstSeen=now
   if row.owner~=focus then missed[tostring(row.owner)]="neighborReveal" end
  end
  if p.LocalTransparencyModifier>=1 then row.unexpectedHidden=true end
  if backedParts[p] then row.backed+=1 return end
  row.unbacked+=1
  row.firstUnbacked=row.firstUnbacked or now
  if item.texture then
   local texture=p.TextureContent
   if texture.SourceType~=Enum.ContentSourceType.Opaque and not (texture.Uri==item.texture and status(item.texture)=="Success") then
    row.badTexture=true
   end
  end
  if ruin then
   row.ruin+=1
   row.firstRuin=row.firstRuin or now
  end
  if focus==item.owner and renderedView==item.owner then
   row.camera+=1
   if ruin then row.cameraRuin+=1 end
   local _,center=workspace.CurrentCamera:WorldToViewportPoint(p.Position)
   if center then row.center+=1 end
   if inFrustum(item.spheres) then row.projected+=1 end
  end
 end
 pulse:FireServer("continue")
 local deadline=os.clock()+10+#ids*3.5
 while not finished and os.clock()<deadline do
  run.RenderStepped:Wait()
  frame+=1
  updateBackings()
  local now=ms()
  for _,item in watch do observe(item,now) end
  if frame%4==1 then linked() end
 end
 listener:Disconnect()
 run:UnbindFromRenderStep("SweepView")
 assert(finished and index==#ids,"incomplete camera sweep")
 checkDonorCount()
 local n,joints,checked,moved=0,0,0,0
 for p,orig in opaquePart do
  local entry=expectedOpaque[orig.key]
  assert(entry.part==p and p.Parent and p:IsDescendantOf(arena),"lost donor identity")
  joints+=verifyOpaque(p,entry)
  n+=1
 end
 assert(n==125 and joints==1085)
 for _,id in ids do
  checked+=#rows[id]
  for _ in links[id] do moved+=1 end
  script:SetAttribute("Sweep_"..id,http:JSONEncode({rows=rows[id],at=frames[id],missing=missing[id],colliders=links[id]}))
 end
 log("SweepSummary",{houses=index,skins=checked,retained=n,joints=joints,moved=moved,frames=frame,missed=missed,lethal=lethal})
end
sweep()
