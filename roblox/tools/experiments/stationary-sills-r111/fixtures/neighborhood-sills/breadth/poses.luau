 -- Track all authored stub/source pairs, including multi-material stubs. Keep
 -- their actual client placement to compare against a stock run at the same ID.
 local poses={}
 local function pose(entry)
  if entry.joint then
   return entry.joint.TransformedWorldCFrame*CFrame.fromMatrix(Vector3.zero,-Vector3.xAxis,Vector3.yAxis,-Vector3.zAxis)
  end
  return entry.mesh.CFrame
 end
 for id,held in observer.held do
  local bySource={}
  local stubs=observer.plan[tostring(id)].stubs
  for p,r in held do
   if r.rig then
    for _,joint in assert(p:FindFirstChildWhichIsA("Bone")):GetChildren() do
     local src=tostring(joint:GetAttribute("PackedSource"))
     local body=assert(stubs[src])
     assert(body==joint:GetAttribute("PackedBody") and not bySource[src])
     bySource[src]={body=body,mesh=p,joint=joint}
    end
   elseif not observer.hybrid then
    local src=p.Name:sub(2)
    if stubs[src] then
     assert(not bySource[src])
     bySource[src]={body=stubs[src],mesh=p}
    end
   end
  end
  for src in stubs do
   local e=assert(bySource[src],"missing authored pose")
   e.bind=pose(e)
  end
  poses[id]=bySource
 end
 local function finalState(id)
  local observed={}
  local margin=require(storage.Shared.Config).HouseSkinBurialMargin
  for src,e in poses[id] do
   local mesh,joint=e.mesh,e.joint
   local buried=false
   if joint then
    assert(joint.Parent.Parent==mesh and mesh.Parent.Name=="Ruins")
    assert(joint:GetAttribute("PackedSource")==tonumber(src) and joint:GetAttribute("PackedBody")==e.body)
    buried=joint.CFrame.Y<=-margin
   else
    buried=not mesh.Parent
   end
   local frame=pose(e)
   local shift=frame.Position-e.bind.Position
   local rot=math.max((frame.XVector-e.bind.XVector).Magnitude,(frame.YVector-e.bind.YVector).Magnitude)
   if buried and joint then
    assert(shift.Y<=-margin and Vector3.new(shift.X,0,shift.Z).Magnitude<0.01 and rot<0.001)
   elseif not buried then
    assert(mesh.Parent.Name=="Ruins" and mesh.Transparency<1 and mesh.LocalTransparencyModifier<1)
    assert(shift.Magnitude<0.01 and rot<0.001)
   end
   local record={e.body,tonumber(src),if buried then "shatter" else "ruin"}
   for _,x in {e.bind:GetComponents()} do table.insert(record,math.round(x*100000)) end
   table.insert(observed,record)
  end
  table.sort(observed,function(a,b) return a[2]<b[2] end)
  script:SetAttribute("Pose_"..id,http:JSONEncode(observed))
 end
 local function retirement()
  local done=false
  local listener=pulse.OnClientEvent:Connect(function(kind)
   if kind=="retiredSills" then done=true end
  end)
  pulse:FireServer("retireSills")
  local deadline=os.clock()+15
  repeat run.RenderStepped:Wait() until done or os.clock()>=deadline
  listener:Disconnect()
  assert(done,"server secondary hits incomplete")
  local pending=0
  repeat
   run.RenderStepped:Wait()
   pending=0
   for id,row in rows do
    if row.samples==0 then continue end
    for _,e in poses[id] do
     if e.joint then
      if e.joint.CFrame.Y>-require(storage.Shared.Config).HouseSkinBurialMargin or e.mesh.Transparency<1 or e.mesh.CastShadow or e.mesh:HasTag(tag) then pending+=1 end
     elseif e.mesh.Parent then pending+=1 end
    end
   end
  until pending==0 or os.clock()>=deadline
  assert(pending==0,"client spent sill geometry after follow-up "..pending)
 end
