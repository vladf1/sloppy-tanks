-- Derive from the source indexes, never use live replicated counts as a denominator.
local fs,luau,serde=require("@lune/fs"),require("@lune/luau"),require("@lune/serde")
local function load(name) return luau.load(fs.readFile("roblox/src/meshes/"..name.."_Village.luau"))() end
local bodies,ruins,sill=load("Bodies"),load("Ruins"),load("Footings")
local plans={A={},B={}}
local owners,all,moves=0,0,0
for _,key in {"01","02"} do
 local hybrid=luau.load(fs.readFile("roblox/src/meshes/HouseHybrid_Village_"..key..".luau"))()
 assert(hybrid.sourceHash==bodies.hash and sill.sourceHash==bodies.hash and bodies.hash=="88a85c1e630f77d4")
 for owner,batches in hybrid.models do
  local id=tostring(owner)
  assert(not plans.B[id])
  owners+=1
  for _,arm in {"A","B"} do
   local p={rigs=if arm=="A" then sill.models[owner] else batches,raw={},motion={},original={}}
   plans[arm][id]=p
   local mapped={}
   for _,batch in p.rigs do
    assert(#batch.bodies==#batch.sources)
    batch.shatterOnly=true
    for n,src in batch.sources do
     assert(not mapped[src])
     local body=batch.bodies[n]
     mapped[src]=body
     if body==0 or not ruins[owner].bodies[body].brick then batch.shatterOnly=false end
    end
   end
   local function source(src,body,info)
    local alias=bodies.chunks[src].template or src
    if body>0 then
     table.insert(p.original,{body,src,alias})
     if arm=="A" then all+=1 end
     if info.roof and (info.sheet or info.floor) then
      p.motion[tostring(src)]={body,alias}
      if arm=="B" then moves+=1 assert(mapped[src]==body) end
     end
    end
    if mapped[src] then
     assert(mapped[src]==body)
     mapped[src]=nil
    else table.insert(p.raw,alias) end
   end
   for _,src in ruins[owner].ruin do source(src,0) end
   for body,info in ruins[owner].bodies do
    for _,src in info.chunks do source(src,body,info) end
   end
   assert(not next(mapped))
  end
 end
end
assert(owners==14 and all==1661 and moves==387)
print(serde.encode("json",plans))
