-- Original controls, camera and event timings; check visibility eligibility
-- during the two original reveals and the rebuilt house's first damage.
local audit=require(player.PlayerScripts.SloppyTanks.BenchScrap)
audit.verify(arena,"hull")
local painted={[71]={},[72]={}}
local function watchScrap(id,backing)
 local shown=0
 for part,key in audit.held do
  if key:sub(1,3)~=id.."/" then continue end
  local skin=part:GetAttribute("PackedHouseSkin")
  if skin then
   assert(not part.CanTouch and not part.CanCollide and not part.CanQuery)
   assert(part.MeshContent.SourceType==Enum.ContentSourceType.Opaque and part:GetAttribute("BenchDonorTemplate"))
  end
  if part:IsDescendantOf(arena) and part.Transparency<1 and part.LocalTransparencyModifier<1
   and (skin or not audit.hybrid) and not backing[part] then
   painted[id][part]=true
   shown+=1
  end
 end
 return shown
end
local function proof(id,label)
 local n=0
 for _ in painted[id] do n+=1 end
 print("BenchScrapPaint",label,id,n)
 assert(if audit.hybrid then n==5 else n>0,"no unbacked original/rig samples")
end
