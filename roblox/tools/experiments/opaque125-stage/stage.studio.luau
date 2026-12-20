-- Disposable paired test. Both treatments use the same six pre-import cooks, clocks and commit checks.
do
	assert(
		game.PlaceId == 0
			and game:GetService("RunService"):IsEdit()
			and workspace:GetAttribute("TestHybridHouses")
			and not workspace:GetAttribute("TestPacedHouseAssets")
	)
	local server = game.ServerScriptService.SloppyTanks
	local collapse = server.HouseCollapse
	local function patch(module, key, value)
		local s = module.Source
		local i, j = string.find(s, key, 1, true)
		assert(i and not string.find(s, key, j + 1, true), key)
		module.Source = s:sub(1, i - 1) .. value .. s:sub(j + 1)
	end
	local key = "local function templates("
	patch(server.HouseFootings, key, [==[function HouseFootings.benchRetain(info)
 return not packsBody("HouseHybrid",info)
end

]==] .. key)
	key = "function HouseCollapse.waitForPacked(mapId: string, valid: () -> boolean): boolean"
	patch(
		collapse,
		key,
		"function HouseCollapse.waitForPacked(mapId: string, valid: () -> boolean, service: any): boolean"
	)
	key = "while HouseFootings.pending(mapId) and os.clock() < deadline and valid() do"
	patch(collapse, key, key .. "\n  if service then service(deadline) end")
	key = "-- Stands house `cover`'s bodies in its model"
	patch(collapse, key, [==[
-- Only the still-uncommitted retained originals. Never enter standing until standIn has a complete plan.
local rawEnabled=__STAGED__
local RAW_LIMIT=0.002
local rawStaging={}
local rawWindow
local function discardRaw(cover)
 local entry=rawStaging[cover]
 if not entry then return end
 rawStaging[cover]=nil
 entry.folder:Destroy()
end
local function takeRaw(cover,model,group)
 local entry=rawStaging[cover]
 if not entry then return nil end
 if entry.folder.Parent~=model or entry.group~=group or not MeshData.ready(group) then
  discardRaw(cover)
  return nil
 end
 for _,parts in entry.pieces do
  for _,part in parts do
   if part.Parent~=entry.folder then discardRaw(cover) return nil end
  end
 end
 rawStaging[cover]=nil
 return entry
end
local function stageRaw(mapId,cover,arena)
 local model=cover.model
 if not cover.alive or not model.Parent or model.Parent.Parent~=arena
  or not model:GetAttribute("Dressed") or standing[cover] or rawStaging[cover]
  or model:FindFirstChild("Bodies") then return 0,0 end
 local group=bodiesGroup(mapId)
 if not group or not MeshData.ready(group) then return 0,0 end
 local data=houseData(mapId,cover.id)
 local frame=coverFrame(mapId,cover.id)
 if not data or not frame or model~=cover.model or not cover.alive or not model.Parent
  or model.Parent.Parent~=arena or not arena.Parent or standing[cover] or rawStaging[cover]
  or model:FindFirstChild("Bodies") then return 0,0 end
 local folder=Instance.new("Folder")
 folder.Name="Bodies"
 local pieces={}
 local count,bytes=0,0
 for body,info in data.bodies do
  if HouseFootings.benchRetain(info) then
   local parts=cloneBody(group,info.chunks,frame)
   for _,part in parts do stagePart(part,folder) end
   if #parts~=#info.chunks then folder:Destroy() return 0,0 end
   pieces[body]=parts
   for _,id in info.chunks do bytes+=group.chunks[id][2] end
   count+=#parts
  end
 end
 if count==0 then folder:Destroy() return 0,0 end
 rawStaging[cover]={folder=folder,pieces=pieces,originals=table.clone(pieces),group=group,count=count}
 folder.Parent=model
 return count,bytes
end
function HouseCollapse.benchRawService(mapId,arena,houses)
 if mapId~="Neighborhood" or #houses~=37 then return nil end
 local report={enabled=rawEnabled,rows={},made=0,adopted=0,commits=0,over=0,peakUs=0,overlap=0,bytes=0}
 local window={arena=arena,report=report,seen={}}
 rawWindow=window
 if not rawEnabled then return nil end
 local t0=os.clock()
 local nextIndex=1
 return function(deadline)
  local cover=houses[nextIndex]
  if not cover or rawWindow~=window or arena:GetAttribute("PackedMeshes")~=-1 then return end
  local started=os.clock()
  if started+RAW_LIMIT>=deadline then return end
  nextIndex+=1
  local n,bytes=stageRaw(mapId,cover,arena)
  local elapsed=os.clock()-started
  local us=math.round(1e6*elapsed)
  if elapsed>RAW_LIMIT then report.over+=1 end
  report.peakUs=math.max(report.peakUs,us)
  report.made+=n
  report.bytes+=bytes
  table.insert(report.rows,{cover.id,n,bytes,us,math.round(1000*(started-t0))})
 end
end
local function auditRaw(cover,model,folder,early,pieces)
 local window=rawWindow
 if not window or not model.Parent or window.arena~=model.Parent.Parent then return end
 local report=window.report
 assert(not window.seen[cover], "duplicate commit")
 window.seen[cover]=true
 local folders=0
 for _,child in model:GetChildren() do
  if child.Name=="Bodies" then folders+=1 end
 end
 assert(folders==1 and folder.Parent==model,"duplicate or missing Bodies")
 local raw,skins={},{}
 for _,part in folder:GetChildren() do
  local ns=if part:GetAttribute("PackedHouseSkin") then skins else raw
  assert(part:IsA("MeshPart") and part.Name:match("^c%d+$") and not ns[part.Name],"duplicate chunk "..part.Name)
  assert(part.Anchored and not part.CanCollide and not part.CanTouch and not part.CanQuery and
   part.Transparency==1 and part:GetAttribute("Shown")~=nil and not part.CastShadow,"unhidden staged body")
  ns[part.Name]=part
 end
 for name in skins do
  if raw[name] then
   assert(cover.id==63 and name:match("^c[123]$"),"unexpected chunk namespace overlap")
   report.overlap+=1
  end
 end
 if early then
  assert(early.folder==folder and early.pieces==pieces,"changed staged folder")
  -- Validate originally retained parts by their independent body -> chunk table.
  local adopted=0
  local data=houseData("Neighborhood",cover.id)
  for body,info in data.bodies do
   if HouseFootings.benchRetain(info) then
    for i,id in info.chunks do
     local part=early.originals[body][i]
     assert(raw["c"..id]==part and pieces[body][i]==part,"replaced staged part")
     adopted+=1
    end
   end
  end
  assert(adopted==early.count,"lost staged body")
  report.adopted+=adopted
 end
 report.commits+=1
 if report.commits==37 then
  assert(report.adopted==report.made,"unconsumed staged bodies")
  rawWindow=nil
  print("BenchRawStage",game:GetService("HttpService"):JSONEncode(report))
 end
end


]==] .. key)
	-- Keep the exact same Folder. Its originals already have Shown and ShownShadow.
	key = "local staging: Folder?"
	patch(
		collapse,
		key,
		[==[local early = takeRaw(cover,model,group)
 local staging: Folder? = early and early.folder]==]
	)
	key = 'local folder = Instance.new("Folder")\n\t\tfolder.Name = "Bodies"\n\t\tfor _, mesh in rig.parts do'
	patch(
		collapse,
		key,
		'local folder = staging or Instance.new("Folder")\n  folder.Name = "Bodies"\n  for _, mesh in rig.parts do'
	)
	key = "local pieces: { [number]: { BasePart } } = {}"
	patch(collapse, key, "local pieces: { [number]: { BasePart } } = if early then early.pieces else {}")
	key = "pieces[body] = cloneBody(group, info.chunks, frame)\n\t\tend\n\telse"
	patch(collapse, key, "pieces[body] = pieces[body] or cloneBody(group, info.chunks, frame)\n  end\n else")
	key = "current.pieces = pieces"
	patch(collapse, key, "auditRaw(cover, model, folder, early, pieces)\n " .. key)
	key = "function HouseCollapse.reset()"
	patch(collapse, key, key .. "\n for cover in rawStaging do discardRaw(cover) end\n rawWindow=nil")
	key = "function HouseCollapse.clear(cover: any)"
	patch(collapse, key, key .. "\n discardRaw(cover)")
	key =
		"local ready = HouseCollapse.waitForPacked(mapId, function()\n\t\t\t\treturn Arena.folder == folder and folder.Parent ~= nil\n\t\t\tend)"
	patch(
		server.Arena,
		key,
		[==[local rawService=HouseCollapse.benchRawService(mapId,folder,houses)
   local ready = HouseCollapse.waitForPacked(mapId, function()
    return Arena.folder == folder and folder.Parent ~= nil
   end,rawService)]==]
	)
	-- Raw c1..c3 on house 63 have exactly the same names as separate cooked skins.
	local client = game.StarterPlayer.StarterPlayerScripts.SloppyTanks.OpeningAssets
	key = "local sample=seen[id]"
	patch(client, key, key .. [==[
   sample.keys=sample.keys or {}
   local k=(if part:GetAttribute("PackedHouseSkin") then "skin/" else "raw/")..part.Name
   if sample.keys[k] then return false end
   sample.keys[k]=true]==])
end
