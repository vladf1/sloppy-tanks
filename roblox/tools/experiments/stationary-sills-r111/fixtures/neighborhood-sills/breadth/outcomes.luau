-- Test-only authority audit. A non-stub panel can shatter at impact, or
-- transfer as its exact old part into the physical debris pile.
do
 local m=game.ServerScriptService.SloppyTanks.HouseCollapse
 local function patch(key,value)
  local s=m.Source
  local i,j=string.find(s,key,1,true)
  assert(i and not string.find(s,key,j+1,true),key)
  m.Source=s:sub(1,i-1)..value..s:sub(j+1)
 end
 local key="local function shatter(cover: any, state: Standing, body: number, from: Vector3)"
 patch(key,[==[
local benchOwners={}
local function tracePiece(cover,part,fate)
 local trace=assert(benchOwners[cover.id])
 local d=assert(trace.identity[part],"replacement collider")
 assert(not trace.actions[d.src] and part.MeshContent.Uri==d.uri and part.CollisionFidelity==d.mode)
 local cf=part.CFrame
 local pos=(cf.Position-d.bind.Position).Magnitude
 local axes=math.max((cf.RightVector-d.bind.RightVector).Magnitude,(cf.UpVector-d.bind.UpVector).Magnitude)
 assert(pos<0.001 and axes<0.0001,"shifted source "..d.src.." before "..fate)
 trace.maxPosition=math.max(trace.maxPosition,pos)
 trace.maxAxes=math.max(trace.maxAxes,axes)
 if fate=="shatter" then
  assert(part.Parent and part.Anchored and not part.CanCollide)
 else
  assert(part.Parent and part.Parent.Name=="Debris" and not part.Anchored and part.CanCollide and part.Transparency<1)
 end
 trace.actions[d.src]={d.body,fate}
end
]==]..key)
 key="current.pieces = pieces"
 patch(key,[==[
 local trace={identity={},actions={},maxPosition=0,maxAxes=0}
 benchOwners[cover.id]=trace
 for body,info in data.bodies do
  if info.stub then continue end
  for i,src in info.chunks do
   local p=pieces[body][i]
   trace.identity[p]={src=tostring(src),body=body,uri=p.MeshContent.Uri,bind=p.CFrame,mode=p.CollisionFidelity}
  end
 end
 ]==]..key)
 key="removeSection(parts, state.bones and state.bones[body])"
 patch(key,[==[
 if not state.data.bodies[body].stub then
  for _,p in parts do tracePiece(cover,p,"shatter") end
 end
 ]==]..key..[==[
 for _,p in parts do assert(not p.Parent) end
]==])
 key="return falling"
 patch(key,[==[
 for _,p in falling do tracePiece(cover,p,"drop") end
 ]==]..key)
 key="ruins[cover] = ruin"
 patch(key,key..[==[
 local observed=assert(benchOwners[cover.id])
 for _,data in observed.identity do assert(observed.actions[data.src],"unresolved original "..data.src) end
 observed.identity=nil
 game.ServerScriptService.PackedBench:SetAttribute("Actions_"..cover.id,game:GetService("HttpService"):JSONEncode(observed))
 benchOwners[cover.id]=nil
]==])
end
