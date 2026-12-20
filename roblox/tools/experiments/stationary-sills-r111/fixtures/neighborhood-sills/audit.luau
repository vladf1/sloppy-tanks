-- This probe verifies provenance, identity, status and flags only. Review video for pixels.
local bench={parts=__COUNT__,held={},owners={},hybrid=__HYBRID__}
local provider=game:GetService("ContentProvider")
local plan=game:GetService("HttpService"):JSONDecode([=[__PLAN__]=])
bench.plan=plan
local function uriOk(uri)
 return uri and uri:match("^rbxassetid://[1-9]%d*$")
end
function bench.verify(arena,stage)
 local b=bench.hybrid
 assert(arena:GetAttribute("PackedMeshes")== (if b then 95 else nil) and not arena:GetAttribute("PackedReleasePending"))
 assert(stage=="vote" and not bench.voted or stage=="hull" and bench.voted)
 local seen,donors,uris={},{},{}
 local parts,rigs,joints,refs,distinct,opaque,houses=0,0,0,0,0,0,0
 for _,house in arena.Cover:GetChildren() do
  if house:GetAttribute("Kind")~="House" then continue end
  local owner=house:GetAttribute("CoverId")
  local id=tostring(owner)
  local expected=assert(plan[id])
  assert(not seen[owner])
  houses+=1 seen[owner]=true
  local raw,batches={},{}
  for _,name in expected.raw do raw["c"..name]=(raw["c"..name] or 0)+1 end
  for _,batch in expected.rigs do batches["c"..batch.chunk]=batch end
  local held=bench.held[owner] or {}
  bench.held[owner]=held
  for _,part in assert(house:FindFirstChild("Bodies")):GetChildren() do
   assert(part:IsA("MeshPart") and part.Transparency==1 and part:GetAttribute("Shown")~=nil)
   assert(not part.CanCollide and not part.CanQuery and not part.CanTouch)
   local root=part:FindFirstChildWhichIsA("Bone")
   local mesh,uri=part.MeshContent,part.MeshContent.Uri
   local donor=part:GetAttribute("BenchDonorTemplate")
   local tx=part.TextureContent.Uri
   if tx then assert(provider:GetAssetFetchStatus(tx)==Enum.AssetFetchStatus.Success) end
   if root and b then
    assert(donor and donor==assert(batches[part.Name]).digest and not donors[part.Name] and not uri and mesh.SourceType==Enum.ContentSourceType.Opaque)
    assert(part.MeshSize.Magnitude>0)
    donors[part.Name]=true opaque+=1
   else
    assert(not donor and uriOk(uri) and mesh.SourceType==Enum.ContentSourceType.Uri)
    assert(provider:GetAssetFetchStatus(uri)==Enum.AssetFetchStatus.Success,"unready "..uri)
    if not uris[uri] then distinct+=1 uris[uri]=true end
    refs+=1
   end
   parts+=1
   if stage=="vote" then
    held[part]={uri=uri,donor=donor,texture=tx,rig=root~=nil}
    bench.owners[part]=owner
   else
    local old=assert(held[part],"replaced instance "..id)
    assert(old.uri==uri and old.donor==donor and old.texture==tx)
   end
   if root then
    local batch=assert(batches[part.Name],"unexpected rig "..id.."/"..part.Name)
    batches[part.Name]=nil rigs+=1
    assert((part:GetAttribute("PackedHouseSkin")==true)==b and root.Name=="r"..batch.chunk)
    assert(#root:GetChildren()==#batch.bodies)
    for i,body in batch.bodies do
     local joint=assert(root:FindFirstChild("b"..batch.chunk.."_"..body))
     assert(joint:IsA("Bone") and joint:GetAttribute("PackedSource")==batch.sources[i] and joint:GetAttribute("PackedBody")==body)
     joints+=1
    end
   else
    assert(not part:GetAttribute("PackedHouseSkin"))
    raw[part.Name]=assert(raw[part.Name],id.." unexpected "..part.Name)-1
    if raw[part.Name]==0 then raw[part.Name]=nil end
   end
  end
  assert(not next(raw) and not next(batches),"incomplete "..id)
 end
 print("BenchVillageInventory",stage,houses,parts,refs,distinct,opaque,rigs,joints)
 assert(houses==37 and parts==bench.parts and refs==(if b then 1313 else 2021) and distinct==(if b then 1311 else 2017))
 assert(opaque==(if b then 95 else 0) and rigs==(if b then 95 else 0) and joints==(if b then 708 else 0))
 bench.voted=true
end
return bench
