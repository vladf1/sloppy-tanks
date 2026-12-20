-- The physical preparation marker is per cover. A replicated folder
-- containing only its hidden skins must not satisfy this gate.
local bench={parts=__COUNT__,held={},owners={},hybrid=__HYBRID__}
local plan=game:GetService("HttpService"):JSONDecode([=[__PLAN__]=])
bench.plan=plan
local function ready(arena)
 if arena~=workspace:FindFirstChild("Arena") or arena:GetAttribute("PackedReleasePending") then return end
 if arena:GetAttribute("PackedMeshes")~=(if bench.hybrid then 36 else nil) then return end
 local found={}
 for _,h in arena.Cover:GetChildren() do
  if h:GetAttribute("Kind")~="House" then continue end
  local id=h:GetAttribute("CoverId")
  local spec=assert(plan[tostring(id)])
  local folder=h:FindFirstChild("Bodies")
  if not folder or folder:GetAttribute("BenchReady")~=id or #folder:GetChildren()~=#spec.raw+#spec.rigs then return end
  assert(not found[id])
  found[id]=folder
 end
 for owner=89,96 do if not found[owner] then return end end
 return found
end
function bench.verify(arena,stage,cancelled)
 local found=ready(arena)
 if stage=="vote" then
  local untilTime=os.clock()+2
  while not found and os.clock()<untilTime and not cancelled() do task.wait() found=ready(arena) end
  assert(not cancelled() and not bench.sent)
 else
  assert(stage=="hull" and bench.voted and bench.sent)
 end
 assert(found,"missing full StressTest collision or render inventory")
 local donors,n,r,j={},0,0,0
 local provider=game:GetService("ContentProvider")
 local hybrid=bench.hybrid
 for owner,folder in found do
  local spec=plan[tostring(owner)]
  local sources,batches={},{}
  local nr,ns,nj=0,0,0
  local held=bench.held[owner] or {}
  bench.held[owner]=held
  -- BODY
   if stage=="vote" then
    held[p]={rig=root~=nil,texture=uri,donor=donor,source=src}
    bench.owners[p]=owner
   else
    local old=assert(held[p],"new instance before control")
    assert(old.donor==donor and old.source==src and old.texture==uri and bench.owners[p]==owner)
   end
   n+=1
  end
  assert(not next(sources) and not next(batches) and nr==#spec.raw and ns==#spec.rigs)
  r+=ns j+=nj
  print("BenchStressTestCover",stage,owner,nr,ns,nj)
 end
 assert(n==bench.parts and r==(if hybrid then 36 else 0) and j==(if hybrid then 518 else 0))
 print("BenchStressTestInventory",stage,8,n,n-r,r,j)
 bench.voted=true
end
return bench
