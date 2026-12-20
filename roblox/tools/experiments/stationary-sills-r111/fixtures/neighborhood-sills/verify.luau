local fs,roblox,luau,serde=require("@lune/fs"),require("@lune/roblox"),require("@lune/luau"),require("@lune/serde")
local root="artifacts/performance/neighborhood-sills/"
local function hash(s) return serde.hash("sha256",s) end
local plan=serde.decode("json",fs.readFile(root.."plan.json"))
local function place(file,sha)
 local s=fs.readFile(file)
 assert(hash(s)==sha,file)
 return roblox.deserializePlace(s)
end
local control=place(plan.source,plan.stock)
local candidate=place(root.."B.rbxl",plan.candidate)
local ss=candidate:GetService("ServerStorage")
local index,pages=ss.MeshIndexes,ss.LocalBenchPages
local cook=index.LocalBenchSkinCook.Source
assert(hash(cook)==plan.cook and luau.load(cook))
assert(hash(pages.Metadata.Source)==plan.metadata and #pages:GetChildren()==96)
local catalog=luau.load(pages.Metadata.Source)()
local ruins=luau.load(index.Ruins_Neighborhood.Source)()
local bodies=luau.load(index.Bodies_Neighborhood.Source)()
assert(bodies.hash==catalog.sourceHash and bodies.hash==plan.sourceHash)
local seen,raw,owners,refs,slots,unique,retained={},{},0,0,0,0,0
for owner,batches in catalog.models do
 owners+=1
 local home=ruins[owner]
 local spec=plan.owners[tostring(owner)]
 local covered={}
 local function original(src)
  assert(not bodies.chunks[src].template)
  if not raw[src] then retained+=1 end
  raw[src]=true refs+=1
 end
 for _,b in batches do
  assert(b.owner==owner and #b.sources==#b.bodies and b==catalog.chunks[b.chunk])
  local used={}
  for i,src in b.sources do
   local body=b.bodies[i]
   assert(not covered[src] and not used[body])
   assert(home.bodies[body].stub and table.find(home.bodies[body].chunks,src))
   local c=bodies.chunks[src]
   assert(not c.template and c.material==b.material and not c.image and not c.seeThrough)
   assert((roblox.Vector3.new(table.unpack(b.pivots[i]))-roblox.Vector3.new(c.box[1],c.box[2],c.box[3])).Magnitude<0.001)
   covered[src]=true used[body]=true slots+=1
   if not seen[src] then unique+=1 end
   seen[src]=true
  end
 end
 for _,src in home.ruin do assert(not covered[src]) original(src) end
 local count=0
 for body,entry in home.bodies do
  for _,src in entry.chunks do
   assert(covered[src]==entry.stub)
   if not entry.stub then original(src) end
   count+=1
   assert(spec.original[count][1]==body and spec.original[count][2]==src)
  end
 end
 assert(count==#spec.original)
end
for id in seen do assert(not raw[id]) end
assert(owners==37 and slots==708 and unique==706 and refs==1313 and retained==1311)
-- Exercise the actual decoder inside its original 256-face loop to catch a carry reset.
local begin = assert(cook:find("local previous = 1", 1, true))
local finish = assert(cook:find("local first = positionIds[a]", begin, true))
local decode =
	luau.load("return function(bytes, entry, indexAt)\n local BATCH_FACES=256\n" .. cook:sub(begin, finish - 1) .. [[
 assert(math.min(a,b,c)>0 and math.max(a,b,c)<=entry.vertices)
 buffer.writeu16(bytes,at,a-1)
 buffer.writeu16(bytes,at+2,b-1)
 buffer.writeu16(bytes,at+4,c-1)
 end end end
]])()
local decodedBytes, packed = 0, 0
local seen = {}
for _, row in plan.report do
	local item = catalog.groups[row.group].parts[row.chunk]
	assert(item.owner == row.owner and item.joints == #row.bodies)
	assert(item.vertices == row.vertices and item.triangles == row.triangles and item.prefix == row.prefix)
	assert(item.uvs == row.uvs and not seen[item.prefix])
	seen[item.prefix] = true
	local holder = assert(pages:FindFirstChild(item.prefix))
	assert(holder:IsA("Folder") and #holder:GetChildren() == 0)
	local frame = holder:GetAttribute("Zstd")
	assert(type(frame) == "string" and #frame == row.deltaZstd and hash(frame) == row.deltaSHA)
	local bytes = buffer.fromstring(serde.decompress("zstd", frame))
	local indexAt = item.joints * 14 + item.vertices * (if item.uvs then 36 else 28)
	assert(buffer.len(bytes) == row.bytes and indexAt + item.triangles * 6 == row.bytes)
	decode(bytes, item, indexAt)
	assert(hash(buffer.tostring(bytes)) == row.rawSha256, row.prefix)
	decodedBytes += row.bytes
	packed += #frame
end
assert(decodedBytes==plan.stats.bytes and packed==plan.packedBytes)
pages:Destroy()
index.LocalBenchSkinCook:Destroy()
-- Rojo may recompress the separate StressTest pages during rebuild.
local base={}
local n=0
for _,obj in control:GetDescendants() do
 if obj:GetAttribute("Zstd") then base[obj:GetFullName()]=obj end
 if obj:IsA("LuaSourceContainer") then n+=1 end
end
for _,obj in candidate:GetDescendants() do
 if obj:GetAttribute("Zstd") then
  local source=assert(base[obj:GetFullName()])
  assert(serde.decompress("zstd",source:GetAttribute("Zstd"))==serde.decompress("zstd",obj:GetAttribute("Zstd")))
  source:SetAttribute("Zstd",nil) obj:SetAttribute("Zstd",nil)
  base[obj:GetFullName()]=nil
 end
end
assert(n==271 and not next(base) and roblox.serializePlace(control)==roblox.serializePlace(candidate),"other changes to stock")
print("95 payloads, all 708 joints, all retained originals, all 271 scripts and all other stock data verified")
