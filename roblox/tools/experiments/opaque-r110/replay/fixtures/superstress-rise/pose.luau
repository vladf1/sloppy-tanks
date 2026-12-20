-- Shared readback only. Preserve the actual first ready world frames, not
-- standIn's calculated frame or placement at the moment of a later insertion.
local poseHttp=game:GetService("HttpService")
local initialPose={}
local function positionSample(model,entry)
 local folder=assert(model:FindFirstChild("Bodies"))
 local sets={draw={},raw={},rig={},bind={},sidecar={},motion={}}
 local function put(set,key,cf)
  assert(not set[key],"duplicate pose key "..key)
  set[key]=cf
 end
 local draws={}
 for _,p in model:GetChildren() do
  if p:IsA("MeshPart") and p:GetAttribute("Shown")==nil and p.Transparency<1 then
   table.insert(draws,p)
  end
 end
 -- The five Cover_Superstress chunks all have the name "root".
 table.sort(draws,function(a,b)
  for _,axis in {"X","Y","Z"} do
   if a.Size[axis]~=b.Size[axis] then return a.Size[axis]<b.Size[axis] end
  end
  for _,axis in {"X","Z","Y"} do
   if a.Position[axis]~=b.Position[axis] then return a.Position[axis]<b.Position[axis] end
  end
  return false
 end)
 for i,p in draws do put(sets.draw,i,p.CFrame) end
 for _,p in folder:GetChildren() do
  if p:GetAttribute("PackedHouseSkin") then
   put(sets.rig,p.Name,p.CFrame)
   local root=assert(p:FindFirstChildWhichIsA("Bone"))
   for _,bone in root:GetChildren() do put(sets.bind,assert(bone:GetAttribute("PackedSource")),bone.WorldCFrame) end
  else
   put(sets.raw,assert(p:GetAttribute("BenchRaw")),p.CFrame)
  end
 end
 if entry then
  assert(entry.model==model)
  for src,info in entry.parts do
   local p=info.p
   if p.Parent==folder then
    assert(sets.raw[src] and p:GetAttribute("BenchRaw")==src)
   else
    assert(not p.Parent and not sets.raw[src],"unexpected outside-body owner")
    put(sets.sidecar,src,p.CFrame)
   end
   if entry.motion[src] then put(sets.motion,src,p.CFrame) end
  end
 end
 return sets
end
local function differences(base,current)
 local result={}
 for name,frames in base do
  local offsets={}
  local group={bad=0,d=0,r=0}
  local now=current[name]
  for key,cf in frames do
   local p=assert(now[key],"missing "..name.." "..key)
   local delta=p.Position-cf.Position
   local angle=math.max((p.XVector-cf.XVector).Magnitude,(p.YVector-cf.YVector).Magnitude,(p.ZVector-cf.ZVector).Magnitude)
   table.insert(offsets,delta.Y)
   if delta.Magnitude>0.001 or angle>0.0001 then
    group.bad+=1
    group.example=group.example or key
   end
   group.d=math.max(group.d,delta.Magnitude)
   group.r=math.max(group.r,angle)
  end
  for key in now do assert(frames[key],"extra "..name.." "..key) end
  table.sort(offsets)
  group.n=#offsets
  if group.n>0 then
   group.low=offsets[1]
   group.median=offsets[math.ceil(group.n/2)]
   group.high=offsets[group.n]
  end
  result[name]=group
 end
 return result
end
local function reportPose(stage,id,model,entry,origin)
 local sample=positionSample(model,entry)
 if not stage then
  initialPose[id]=sample
  return
 end
 assert(model:GetAttribute("BenchRisen") and model:GetAttribute("CoverId")==id)
 local result=differences(initialPose[id],sample)
 result.at=math.round((os.clock()-origin)*1000)
 print("BenchRise"..stage..id.." "..poseHttp:JSONEncode(result))
end
