-- Disposable paired test. Both treatments use the same six pre-import cooks, clocks and commit checks.
do
 assert(game.PlaceId==0 and game:GetService("RunService"):IsEdit()
  and workspace:GetAttribute("TestHybridHouses") and not workspace:GetAttribute("TestPacedHouseAssets"))
 local server=game.ServerScriptService.SloppyTanks
 local collapse=server.HouseCollapse
 local function patch(module,key,value)
  local s=module.Source
  local i,j=string.find(s,key,1,true)
  assert(i and not string.find(s,key,j+1,true),key)
  module.Source=s:sub(1,i-1)..value..s:sub(j+1)
 end
 local key="local function templates("
 patch(server.HouseFootings,key,[==[function HouseFootings.benchRetain(info)
 return not packsBody("HouseHybrid",info)
end

]==]..key)
 key="function HouseCollapse.waitForPacked(mapId: string, valid: () -> boolean): boolean"
 patch(collapse,key,"function HouseCollapse.waitForPacked(mapId: string, valid: () -> boolean, service: any): boolean")
 key="while HouseFootings.pending(mapId) and os.clock() < deadline and valid() do"
 patch(collapse,key,key.."\n  if service then service(deadline) end")
 key="-- Stands house `cover`'s bodies in its model"
 patch(collapse,key,[==[
__STAGE_SOURCE__
]==]..key)
 -- Keep the exact same Folder. Its originals already have Shown and ShownShadow.
 key="local staging: Folder?"
 patch(collapse,key,[==[local early = takeRaw(cover,model,group)
 local staging: Folder? = early and early.folder]==])
 key='local folder = Instance.new("Folder")\n\t\tfolder.Name = "Bodies"\n\t\tfor _, mesh in rig.parts do'
 patch(collapse,key,'local folder = staging or Instance.new("Folder")\n  folder.Name = "Bodies"\n  for _, mesh in rig.parts do')
 key="local pieces: { [number]: { BasePart } } = {}"
 patch(collapse,key,"local pieces: { [number]: { BasePart } } = if early then early.pieces else {}")
 key="pieces[body] = cloneBody(group, info.chunks, frame)\n\t\tend\n\telse"
 patch(collapse,key,"pieces[body] = pieces[body] or cloneBody(group, info.chunks, frame)\n  end\n else")
 key="current.pieces = pieces"
 patch(collapse,key,"auditRaw(cover, model, folder, early, pieces)\n "..key)
 key="function HouseCollapse.reset()"
 patch(collapse,key,key.."\n for cover in rawStaging do discardRaw(cover) end\n rawWindow=nil")
 key="function HouseCollapse.clear(cover: any)"
 patch(collapse,key,key.."\n discardRaw(cover)")
 key="local ready = HouseCollapse.waitForPacked(mapId, function()\n\t\t\t\treturn Arena.folder == folder and folder.Parent ~= nil\n\t\t\tend)"
 patch(server.Arena,key,[==[local rawService=HouseCollapse.benchRawService(mapId,folder,houses)
   local ready = HouseCollapse.waitForPacked(mapId, function()
    return Arena.folder == folder and folder.Parent ~= nil
   end,rawService)]==])
 -- Raw c1..c3 on house 63 have exactly the same names as separate cooked skins.
 local client=game.StarterPlayer.StarterPlayerScripts.SloppyTanks.OpeningAssets
 key="local sample=seen[id]"
 patch(client,key,key..[==[
   sample.keys=sample.keys or {}
   local k=(if part:GetAttribute("PackedHouseSkin") then "skin/" else "raw/")..part.Name
   if sample.keys[k] then return false end
   sample.keys[k]=true]==])
end
