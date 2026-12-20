-- Server only on a disposable local place. Cook actual templates, never ApplyMesh.
-- Sills use the same unweighted root and b<chunk>_<body> convention as Village.
local function cookSills(mapId,sourceHash)
 if packedByMap[mapId] then return end
 packedByMap[mapId]={}
 loading[mapId]=1
 local start=os.clock()
 local temporary=Instance.new("Model")
 local stats={decode=0,skin=0,faces=0,content=0,part=0,active=0,peak=0,count=0}
 local ok,result=pcall(function()
  local store=ServerStorage.MeshIndexes
  local cook=require(store.LocalBenchSkinCook)
  local index=require(ServerStorage.LocalBenchPages.Metadata)
  local bodies=require(store.Bodies_Neighborhood)
  local ruins=require(store.Ruins_Neighborhood)
  assert(sourceHash==index.sourceHash and bodies.hash==sourceHash and #index.chunks==95)
  local service=game:GetService("AssetService")
  local anchor=Instance.new("Part")
  anchor.Anchored=true
  anchor.CFrame=CFrame.identity
  anchor.Parent=temporary
  local bind=CFrame.fromMatrix(Vector3.zero,-Vector3.xAxis,Vector3.yAxis,-Vector3.zAxis)
  local function build(id)
   local item=index.chunks[id]
   local offset=center(item.box)
   local content=cook("Sills",id,offset,item.digest,stats)
   local began=os.clock()
   local template=assert(service:CreateMeshPartAsync(content,{CollisionFidelity=Enum.CollisionFidelity.Box}))
   template.Parent=temporary
   stats.part+=os.clock()-began
   assert(template.Archivable and template.HasSkinnedMesh and template.MeshContent.SourceType==Enum.ContentSourceType.Opaque)
   local size=Vector3.new(item.box[4],item.box[5],item.box[6])
   assert((template.MeshSize-size).Magnitude<TOLERANCE,"bad bounds "..id)
   template.Name="c"..id
   template.Size=size
   template.CFrame=CFrame.new(offset)
   template:SetAttribute("BenchDonorTemplate",item.digest)
   template:SetAttribute("PackedHouseSkin",true)
   local root=Instance.new("Bone")
   root.Name="r"..id
   root.CFrame=bind
   root.Parent=anchor
   for i,body in item.bodies do
    assert(ruins[item.owner].bodies[body].stub)
    local joint=Instance.new("Bone")
    joint.Name="b"..id.."_"..body
    joint.CFrame=CFrame.new(bind:PointToObjectSpace(center(item.pivots[i])))
    joint.Parent=root
   end
  end
  local pos,workers,failed=0,6,nil
  local function worker()
   while pos<#index.chunks and not failed do
    pos+=1
    stats.active+=1
    stats.peak=math.max(stats.peak,stats.active)
    local success,reason=pcall(build,pos)
    stats.active-=1
    if not success then failed=tostring(reason) break end
    stats.count+=1
   end
   workers-=1
  end
  for _=1,workers do task.defer(worker) end
  while workers>0 do task.wait() end
  assert(not failed,failed or "cook failed")
  assert(stats.count==95 and stats.peak<=6)
  local houses=templates(temporary,index,bodies.chunks,ruins,"Footings")
  local placed,joints,n=0,0,0
  for owner,house in houses do
   n+=1
   for _,part in house.parts do
    assert(not part.Parent and part:GetAttribute("PackedHouseSkin"))
    placed+=1
   end
   for _,entry in ruins[owner].bodies do
    for _,src in entry.chunks do
     assert((house.sources[src]==true)==(entry.stub==true),"incomplete static selection")
     if entry.stub then joints+=1 end
    end
   end
  end
  assert(n==37 and placed==95 and joints==708)
  return houses
 end)
 temporary:Destroy()
 if ok then
  packedByMap[mapId]=result
  stats.wall=os.clock()-start
  print("BenchSillCook "..game:GetService("HttpService"):JSONEncode(stats))
 else
  warn("BenchSillCookFailed",result)
 end
 loading[mapId]=0
end
