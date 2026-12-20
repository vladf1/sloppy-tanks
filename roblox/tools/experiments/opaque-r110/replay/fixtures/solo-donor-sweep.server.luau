-- Additional Play stages start only when the full two-house check completes.
local beginSweep = false
local handshake = pulse.OnServerEvent:Connect(function(sender, request)
 if sender == player and request == "continue" then beginSweep = true end
end)
stage(laterSeconds + settleSeconds, "done")
local untilTime=os.clock()+6
while not beginSweep and os.clock()<untilTime do task.wait() end
handshake:Disconnect()
assert(beginSweep,"missing sweep client")
local list=game:GetService("HttpService"):JSONDecode(script:GetAttribute("Sweep"))
local function mark(phase,id)
 pulse:FireClient(player,"sweep",id,phase)
end
for i,id in list do
 local cover=arena.covers[id]
 assert(cover and cover.id==id and cover.def.kind=="House","missing sweep house "..id)
 assert(storage.Match:GetAttribute("Phase")=="playing" and #game.Players:GetPlayers()==1,"sweep lost driver")
 if not cover.alive or cover.hp~=cover.def.hp then
  print("SweepPreDamaged",id,tostring(cover.alive),cover.hp,cover.def.hp)
  mark("damaged",id)
  task.wait(0.1)
  continue
 end
 -- Do not bring the first replacement into view until it has a chance to
 -- lose its backing. Keep the camera over it during the subsequent collapse.
 mark("reveal",id)
 hit(id, 1, "Standard")
 task.wait(0.46)
 mark("close",id)
 task.wait(0.69)
 mark("collapse",id)
 if cover.alive then
  hit(id, 7, "Rocket")
 else
  print("SweepLethal",id)
  mark("lethal",id)
 end
 task.wait(1.06)
 assert(not cover.alive,"sweep collapse missed "..id)
 mark("ruin",id)
 task.wait(0.28)
 print("SweepClosed",i,id)
end
mark("end",0)
