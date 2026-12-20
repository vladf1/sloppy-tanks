-- Final pass only, after all gameplay and frame-time windows. Check all surviving
-- independent blocks using the shipping shell query and retirement helper.
local benchRuin={}
local function rememberBlocks(cover,state,data,ruin,before,turned)
 local count=0
 local frame=assert(coverFrame("Neighborhood",cover.id))
 local record={cover=cover,sills={}}
 assert(not benchRuin[cover.id])
 benchRuin[cover.id]=record
 local boxes={}
 for body,info in data.bodies do
  if not info.stub or before[body] then continue end
  local box=assert(info.box,"missing expected sill box")
  local part
  for _,p in ruin do
   if sills[p] and sills[p].parts==state.pieces[body] then assert(not part) part=p end
  end
  assert(part and part.Name=="Stub" and part.Anchored and part.Transparency==1 and not part.CanTouch)
  assert(part.CanCollide and part.CanQuery and part.CollisionGroup=="Cover" and part:GetAttribute("Ruin"))
  local expected=frame*CFrame.Angles(0,data.plinth.turn,0)*CFrame.new(box[1]*M,box[2]*M,box[3]*M)
  local size=Vector3.new(box[4],box[5],box[6])*M
  assert((part.Size-size).Magnitude<0.001 and (part.Position-expected.Position).Magnitude<0.001)
  assert((part.CFrame.RightVector-expected.RightVector).Magnitude<0.0001 and (part.CFrame.UpVector-expected.UpVector).Magnitude<0.0001)
  table.insert(record.sills,part)
  local fields={body}
  for _,n in {part.Size.X,part.Size.Y,part.Size.Z,part.CFrame:GetComponents()} do table.insert(fields,math.round(n*10000)) end
  table.insert(boxes,fields)
  count+=1
 end
 for _,p in ruin do if p.Name=="Stub" or p:GetAttribute("Ruin") then count-=1 end end
 assert(count==0,"extra or missing blocks")
 game.ServerScriptService.PackedBench:SetAttribute("Boxes_"..cover.id,game:GetService("HttpService"):JSONEncode(boxes))
end
function HouseCollapse.benchRetire(arena)
 local n,total=0,0
 for id,record in benchRuin do
  assert(record.cover==arena.covers[id] and not record.cover.alive)
  n+=1
  local params=RaycastParams.new()
  params.FilterType=Enum.RaycastFilterType.Include
  for _,p in record.sills do
   local old=assert(sills[p],"sill lost before secondary hit")
   assert(p:IsDescendantOf(arena.folder) and old.cover==record.cover and p.CanQuery and p.CanCollide)
   params.FilterDescendantsInstances={p}
   local from=p.Position+Vector3.yAxis*(p.Size.Y/2+1)
   local ray=-Vector3.yAxis*(p.Size.Y+2)
   local hit=assert(workspace:Raycast(from,ray,params),"missing live hit")
   assert(hit.Instance==p and hit.Instance:GetAttribute("Ruin"))
   local owner=HouseCollapse.breakSill(hit.Instance,hit.Position)
   if owner and arena.onFootprintChanged then arena.onFootprintChanged(owner) end
   assert(owner==record.cover and not p.Parent and not sills[p] and not workspace:Raycast(from,ray,params))
   assert(not HouseCollapse.breakSill(p,hit.Position),"retired twice")
   for _,src in old.parts do assert(not src.Parent) end
   for _,joint in old.bones or {} do assert(joint.CFrame.Y<=-BURIAL_MARGIN) end
   total+=1
  end
  task.wait()
 end
 print("BenchSillRetired",n,total)
end
