-- Only the disposable local packed installer may use this extension.
do
	assert(game.PlaceId == 0 and game:GetService("RunService"):IsEdit() and workspace:GetAttribute("TestHybridHouses"))
	local server = game.ServerScriptService.SloppyTanks
	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks
	local foot = server.HouseFootings
	local function patch(module, key, value)
		local s = module.Source
		local i, j = string.find(s, key, 1, true)
		assert(i and not string.find(s, key, j + 1, true), key)
		module.Source = s:sub(1, i - 1) .. value .. s:sub(j + 1)
	end
	-- Keep the original six-worker queue and worker ownership. Discard late products
	-- even if LoadAsset rejects, validation fails or the assembly window expires mid-yield.
	local worker = "local function runQueue()"
	patch(foot, worker, [==[
local early=__EARLY__
local fault=__FAULT__
local abandoned=false
function HouseFootings.abandonTrial()
 abandoned=true
end
-- Deliberately requires only local metadata. Runs on every shard before LoadAsset in both arms.
local function sourceJobs(name,index,bodies,bakes)
 local group=assert(catalog.groups[name],"no catalog group")
 assert(index.hash==group.hash and index.sourceHash==bodies.hash and ModelAssets[name].hash==index.hash)
 assert(#index.chunks==group.count and #group.parts==group.count)
 local seen,joints={},0
 for owner,batches in index.models do
  for _,batch in batches do
   local id=batch.chunk
   local part=assert(group.parts[id])
   assert(part.chunk==id and part.group==name and part.owner==owner and not seen[id])
   assert(part.uri:match("^rbxassetid://[1-9]%d*$") and catalog.byUri[part.uri]==part)
   assert(part.joints==#batch.sources and part.joints==#batch.bodies and part.joints>0)
   for _,source in batch.sources do assert(bodies.chunks[source]) end
   seen[id]=true
   joints+=part.joints
  end
 end
 assert(joints==group.joints)
 local pending=table.create(group.count)
 for id,part in group.parts do
  assert(seen[id])
  local box=index.chunks[id].box
  for j=1,6 do assert(math.abs(box[j])<math.huge and (j<=3 or box[j]>0)) end
  pending[id]={name=name,chunk=id,center=center(box),uri=part.uri,bakes=bakes}
 end
 return pending
end

]==] .. worker)
	local cook = "local cook = require(game.ServerStorage.MeshIndexes.LocalBenchSkinCook)"
	patch(foot, cook, [==[if abandoned or stats.cancelled then return end
   if not stats.first then
    stats.first=os.clock()
    print("BenchOverlapStart",job.name,math.round((stats.first-stats.anchor)*1000))
   end
   ]==] .. cook)
	patch(
		foot,
		"local partStart = os.clock()",
		[==[if abandoned or stats.cancelled then return end
   local partStart = os.clock()]==]
	)
	patch(
		foot,
		"job.bakes[job.uri] = cooked",
		[==[if abandoned or stats.cancelled then return end
   job.bakes[job.uri] = cooked]==]
	)
	local s = foot.Source
	local first = assert(s:find("local function bakeVariantSkins(", 1, true))
	local last = assert(s:find("local function bindMesh(", first, true))
	local old = s:sub(first, last - 1)
	local stats = assert(old:match("local stats = {decode=[^\n]+"))
	local submit = assert(old:match("(stats.remaining = #pending.-)while stats.remaining > 0"))
	local verify = assert(old:match("(local visited = {}.-)stats.remaining = #pending"))
	local finish = assert(old:match("(while stats.remaining > 0.-return stats\nend)"))
	patch(foot, old, [==[local function submit(name,pending,anchor)
 ]==] .. stats .. [==[
 stats.anchor=anchor
 for _,job in pending do job.stats=stats end
 ]==] .. submit .. [==[
 return stats
end
local function verify(loaded,name,pending)
 local group=catalog.groups[name]
 local maxError=0
 ]==] .. verify .. [==[
 print("BenchOverlapCenter",name,maxError)
end
local function waitCooks(stats)
 ]==] .. finish .. "\n")
	patch(
		foot,
		"table.insert(pending, {stats=stats, bakes=bakes, name=name, chunk=id, center=skin.Position, uri=uri})",
		[==[local job=assert(pending[id])
   local err=(skin.Position-job.center).Magnitude
   assert(job.uri==uri and err<TOLERANCE,"import did not match source")
   maxError=math.max(err,maxError)]==]
	)
	patch(
		foot,
		'assert(#pending == group.count, "incomplete shard")',
		[==[for _,job in pending do assert(visited[job.uri],"incomplete shard") end]==]
	)
	patch(foot, "task.spawn(runQueue)", "task.defer(runQueue)")
	patch(foot, "local bakes: Bakes = {}", "local bakes: Bakes = {}\n local submitted")
	patch(
		foot,
		"local loaded = InsertService:LoadAsset(upload.id)",
		[==[
  if abandoned then return nil end
  local anchor=os.clock()
  local pending=sourceJobs(name,index,bodies,bakes)
  print("BenchOverlapPlan",name,if early then "pre" else "post",#pending)
  if early then submitted=submit(name,pending,anchor) end
  local loaded = InsertService:LoadAsset(upload.id)]==]
	)
	patch(
		foot,
		"local stats = bakeVariantSkins(loaded, name, bakes, index.hash)",
		[==[
  print("BenchOverlapImport",name,math.round((os.clock()-anchor)*1000),if submitted then submitted.remaining else #pending)
  if abandoned then return nil end
  if fault and name=="HouseHybrid_Neighborhood_03" then
   print("BenchOverlapFault",name,"staleName")
   assert(loaded:FindFirstChild("c1",true)).Name="stale_c1"
  end
  verify(loaded,name,pending)
  if not early then submitted=submit(name,pending,anchor) end
  local stats=waitCooks(submitted)
  if abandoned then return nil end]==]
	)
	patch(
		foot,
		"for _, unused in bakes do",
		"if submitted then submitted.cancelled=true end\n for _, unused in bakes do"
	)
	patch(
		foot,
		"if failed then\n\t\t\t\t\tfor _, house in staged do",
		[==[if failed or abandoned then
     for _, house in staged do]==]
	)
	patch(
		server.HouseCollapse,
		"return ready and current",
		"if not ready or not current then HouseFootings.abandonTrial() end\n return ready and current"
	)
	-- Send an explicit pending decision. Keep normal field loading concurrent. No second
	-- remote or timeout extension. Never infer stock from a missing replicated attribute.
	patch(server.Deployment, "then 1061", "then -1")
	local ready = 'if command.kind == "readySolo" and command.round == pending.round then'
	patch(server.Deployment, ready, ready .. [==[
   if reserved and pending.round==1 and pending.plan.mapId=="Neighborhood" then
    local arena=workspace:FindFirstChild("Arena")
    if not arena or arena:GetAttribute("SoloRound")~=pending.round then return end
    local n=arena:GetAttribute("BenchDamageCount")
    if n~=1061 and n~=2021 then return end
    print("BenchOverlapAck",pending.round,n)
   end]==])
	local packed = 'folder:SetAttribute("PackedMeshes", count)'
	patch(server.Arena, packed, packed .. [==[
   if count==125 then folder:SetAttribute("BenchDamageCount",1061) end
   print("BenchAssemblyCommit","packed",count)]==])
	local fallback = 'folder:SetAttribute("PackedMeshes", nil)'
	patch(server.Arena, fallback, fallback .. [==[
    folder:SetAttribute("BenchDamageCount",2021)
    print("BenchAssemblyCommit","fallback","nil")]==])
	patch(
		client.OpeningAssets,
		'local hybrid=workspace:GetAttribute("TestHybridHouses")',
		"local hybrid=expected==1061"
	)
	patch(
		client.OpeningAssets,
		"if expected <= 0 then",
		[==[if expected==-1 then
  while not cancelled() and os.clock()<deadline do
   local count=arena:GetAttribute("BenchDamageCount")
   local marker=arena:GetAttribute("PackedMeshes")
   if (count==1061 and marker==125) or (count==2021 and marker==nil) then
    expected=count
    print("BenchOverlapExpect",arena:GetAttribute("SoloRound"),count)
    break
   end
   view.say("Preparing the battlefield","WAITING FOR HOUSE MODELS",true)
   task.wait(REPLICATION_RETRY)
  end
  if cancelled() then return false end
 end
 if expected <= 0 then]==]
	)
	-- Compare the same launch window even when workers begin before the first import.
	local meshes = game.ReplicatedStorage.Shared.MeshData
	local function after(script, key, extra)
		patch(script, key, key .. "\n" .. extra .. "\n")
	end
	-- A table lookup only after each native load. Include imports already in progress at attachment.
	after(
		meshes,
		"local ok, model = pcall(InsertService.LoadAsset, InsertService, assetId)",
		[==[
  local observe=MeshData.benchLaunchReturned
  if observe then observe(group.script.Name,started,os.clock()) end
 ]==]
	)
	after(
		foot,
		"local jobs, peak, finished = 0, 0, 0",
		[==[
local launchAt,launchConnection,launchRow
local function stamp(t) return math.round((t-launchAt)*10000)/10 end
local function beginLaunch()
 if launchAt then return end
 local gaps={}
 for i=1,6 do gaps[i]={0,0,0,0} end
 local r={loads={},plans={},imports={},cooks={},samples=0,over25=0,over50=0,top=gaps}
 launchRow=r
 local previous,done
 launchAt=os.clock()
 local function record(dt)
  local now=os.clock()
  r.samples+=1
  if previous then
   local ms=(now-previous)*1000
   if ms>25 then r.over25+=1 end
   if ms>50 then r.over50+=1 end
   if ms>gaps[#gaps][1] then
    local i=#gaps
    local gap=gaps[i]
    gap[1],gap[2],gap[3],gap[4]=ms,stamp(previous),done,finished
    while i>1 and gaps[i-1][1]<ms do gaps[i]=gaps[i-1] i-=1 end
    gaps[i]=gap
   end
  else
   r.firstWaitMs=stamp(now)
   r.firstRawMs=math.round(dt*10000)/10
  end
  previous,done=now,finished
 end
 if MeshData then
  MeshData.benchLaunchReturned=function(name,start,stop)
   r.loads[name]={stamp(start),stamp(stop)}
  end
 end
 launchConnection=game:GetService("RunService").Heartbeat:Connect(record)
 r.tail=function(t) return math.round((t-(previous or launchAt))*10000)/10 end
end
local function endLaunch(reason)
 if not launchConnection then return end
 local t=os.clock()
 launchConnection:Disconnect()
 launchConnection=nil
 if MeshData then MeshData.benchLaunchReturned=nil end
 local r=launchRow
 r.reason,r.wallMs,r.tailMs,r.done=reason,stamp(t),r.tail(t),finished
 r.tail=nil
 for _,v in r.top do v[1]=math.round(v[1]*10)/10 end
 task.defer(function()
  print("BenchLaunchClock",game:GetService("HttpService"):JSONEncode(r))
 end)
end
 ]==]
	)
	after(
		foot,
		"local pending=sourceJobs(name,index,bodies,bakes)",
		[==[
  beginLaunch()
  if launchConnection then launchRow.plans[name]=stamp(os.clock()) end]==]
	)
	after(
		foot,
		"local loaded = InsertService:LoadAsset(upload.id)",
		[==[
  if launchConnection then launchRow.imports[name]=stamp(os.clock()) end]==]
	)
	after(foot, "stats.first=os.clock()", "if launchConnection then launchRow.cooks[job.name]=stamp(stats.first) end")
	after(foot, "if finished == 125 then", 'endLaunch("finished")')
	after(foot, "function HouseFootings.abandonTrial()", 'endLaunch("aborted")')
end
