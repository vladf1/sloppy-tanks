-- Only allow the remaining sills to be removed after all original observations.
local acknowledged=false
local permit=pulse.OnServerEvent:Connect(function(sender,kind)
 if sender==player and kind=="retireSills" then acknowledged=true end
end)
mark("end",0)
local untilAck=os.clock()+10
while not acknowledged and os.clock()<untilAck do task.wait() end
permit:Disconnect()
assert(acknowledged,"missing retirement request")
require(game.ServerScriptService.SloppyTanks.HouseCollapse).benchRetire(arena)
pulse:FireClient(player,"retiredSills")
