local hybrid=__HYBRID__
local plan=game:GetService("HttpService"):JSONDecode([=[__PLAN__]=])
local provider=game:GetService("ContentProvider")
local bench={hybrid=hybrid,parts=if hybrid then 106 else 210,held={},models={}}
local function inventory(arena,rebuild)
 if arena~=workspace:FindFirstChild("Arena") or arena:GetAttribute("PackedReleasePending") then return end
 if arena:GetAttribute("PackedMeshes")~=(if hybrid then 10 else nil) then return end
 local found={}
 for _,house in arena.Cover:GetChildren() do
  if house:GetAttribute("Kind")~="House" then continue end
  local id=house:GetAttribute("CoverId")
  local folder=house:FindFirstChild("Bodies")
  if not folder or folder:GetAttribute("BenchReady")~=id then return end
  if rebuild and not house:GetAttribute("BenchRisen") then return end
  if #folder:GetChildren()~=(if hybrid then 53 else 105) then return end
  assert(not found[id] and plan[tostring(id)])
  found[id]=folder
 end
 if found[71] and found[72] then return found end
end
function bench.verify(arena,stage,cancelled)
 local rebuild=stage=="rebuild"
 local found=inventory(arena,rebuild)
 if stage~="hull" then
  local deadline=os.clock()+2
  while not found and os.clock()<deadline and not cancelled() do
   task.wait()
   found=inventory(arena,rebuild)
  end
  assert(not cancelled())
 end
 assert(found,"Scrap missing final collision marker or parts at "..stage)
 local donors,held,models={},{},{}
 local n=0
 for owner,folder in found do
  local spec=plan[tostring(owner)]
  local sources,batches={},{}
  local nr,ns,nj=0,0,0
  models[owner]=folder.Parent
  if rebuild then assert(models[owner]~=bench.models[owner]) end
  if stage=="hull" then assert(models[owner]==bench.models[owner] and bench.sent) end
  for _,src in spec.raw do sources[src]=true end
  for _,batch in spec.rigs do batches["c"..batch.chunk]=batch end
  for _,p in folder:GetChildren() do
   assert(p:IsA("MeshPart") and p.Transparency==1 and p:GetAttribute("Shown")~=nil)
   assert(p.Anchored and not p.CanTouch and not p.CanQuery and not p.CanCollide)
   assert(p.MeshContent.SourceType==Enum.ContentSourceType.Opaque and not p.MeshContent.Uri and p.MeshSize.Magnitude>0)
   local uri=p.TextureContent.Uri
   if uri then assert(provider:GetAssetFetchStatus(uri)==Enum.AssetFetchStatus.Success,"texture "..uri) end
   local donor,src=p:GetAttribute("BenchDonorTemplate"),p:GetAttribute("BenchRaw")
   local root=p:FindFirstChildWhichIsA("Bone")
   if p:GetAttribute("PackedHouseSkin") then
    local row=assert(batches[p.Name],"wrong skin")
    assert(hybrid and not src and donor and donor:match("^rbxassetid://%d+$") and not donors[donor])
    donors[donor]=true
    assert(root and root.Name=="r"..row.chunk and #root:GetChildren()==#row.sources)
    for i,id in row.sources do
     local b=assert(root:FindFirstChild("b"..row.chunk.."_"..i))
     assert(b:IsA("Bone") and b:GetAttribute("PackedBody")==row.bodies[i] and b:GetAttribute("PackedSource")==id)
     nj+=1
    end
    batches[p.Name]=nil
    ns+=1
   else
    assert(src and sources[src] and not donor and not root,"wrong local raw body")
    sources[src]=nil
    nr+=1
   end
   local key=tostring(owner).."/"..(donor or src)
   if stage=="hull" then assert(bench.held[p]==key,"replaced body before hull") end
   if rebuild then assert(not bench.held[p],"stale body after rebuild") end
   held[p]=key
   n+=1
  end
  assert(not next(sources) and not next(batches))
  assert(nr==(if hybrid then 48 else 105) and ns==(if hybrid then 5 else 0) and nj==(if hybrid then 57 else 0))
  print("BenchScrapInventory",stage,owner,nr,ns,nj)
 end
 assert(n==bench.parts)
 bench.held,bench.models=held,models
 if stage=="vote" then bench.voted=true end
end
return bench
