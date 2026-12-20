-- Keep the measured 2 s deadline. Record timeout as a failure even if stock works.
do
 local server=game.ServerScriptService.SloppyTanks
 local function patch(module,key,value)
  local s=module.Source
  local i,j=string.find(s,key,1,true)
  assert(i and not string.find(s,key,j+1,true),key)
  module.Source=s:sub(1,i-1)..value..s:sub(j+1)
 end
 local c=server.HouseCollapse
 local key="function HouseCollapse.collapse(options: Options): boolean"
 patch(c,key,[==[
__AUTHORITY__
]==]..key)
 key="-- Low sills still stop a tank"
 patch(c,key,"local before=table.clone(state.gone)\n "..key)
 key="ruins[cover] = ruin"
 patch(c,key,key.."\n rememberBlocks(cover,state,data,ruin,before,turned)")
 key="current.pieces = pieces"
 patch(c,key,[==[
 local posError,axisError,total=0,0,0
 for body,info in data.bodies do
  if not info.stub then continue end
  for i,source in info.chunks do
   local p=pieces[body][i]
   local box=group.chunks[source].box
   local authored=frame*CFrame.new(box[1]*M,box[2]*M,box[3]*M)
   local function compare(cf)
    posError=math.max(posError,(cf.Position-authored.Position).Magnitude)
    axisError=math.max(axisError,(cf.RightVector-authored.RightVector).Magnitude,(cf.UpVector-authored.UpVector).Magnitude)
   end
   compare(p.CFrame)
   if current.bones then
    local seen=0
    for _,bone in current.bones[body] do
     if bone:GetAttribute("PackedSource")==source then
      seen+=1
      assert(bone:GetAttribute("PackedBody")==body)
      compare(bone.WorldCFrame*CFrame.fromMatrix(Vector3.zero,-Vector3.xAxis,Vector3.yAxis,-Vector3.zAxis))
     end
    end
    assert(seen==1)
   end
   total+=1
  end
 end
 assert(posError<0.001 and axisError<0.0001,"sill bind error "..posError.." "..axisError)
 game.ServerScriptService.PackedBench:SetAttribute("Bind_"..cover.id,game:GetService("HttpService"):JSONEncode({total,posError,axisError}))
 ]==]..key)
 key='folder:SetAttribute("PackedMeshes", nil)'
 patch(server.Arena,key,[==[warn("BenchFallback","stock",HouseCollapse.damagePartCount(mapId))
 ]==]..key)
end
