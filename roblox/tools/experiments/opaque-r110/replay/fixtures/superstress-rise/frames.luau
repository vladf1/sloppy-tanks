-- Relative client clock and reveal ticks, independent of video start latency.
-- Only sample parts still shown and anchored. Released bodies move by design.
local riseTick,openTick,seenBacking=0,nil,false
local function riseFrame(shown,backed)
 riseTick+=1
 local label
 if backed and not seenBacking then
  seenBacking=true
  label="backed"
 elseif not backed and shown>0 and not openTick then
  openTick=riseTick
  label="open"
 elseif openTick and riseTick-openTick==2 then
  label="open2"
 elseif openTick and riseTick-openTick==10 then
  label="open10"
 end
 if not label then return end
 local row={at=math.round((os.clock()-t0)*1000),tick=riseTick,backed=backed,raw=0,rig=0}
 for p,key in audit.held do
  if key:sub(1,3)~="72/" or not p:IsDescendantOf(arena) or not p.Anchored
   or p.Transparency>=1 or p.LocalTransparencyModifier>=1 then continue end
  local kind=if p:GetAttribute("PackedHouseSkin") then "rig" else "raw"
  local k=p:GetAttribute("BenchRaw") or p.Name
  local dy=p.Position.Y-initialPose[72][kind][k].Position.Y
  row[kind]+=1
  row[kind.."Low"]=math.min(row[kind.."Low"] or dy,dy)
  row[kind.."High"]=math.max(row[kind.."High"] or dy,dy)
 end
 print("BenchRiseFrame"..label.." "..poseHttp:JSONEncode(row))
end
