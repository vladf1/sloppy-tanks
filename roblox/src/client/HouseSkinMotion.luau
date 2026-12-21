--!strict
-- Exact packed geometry follows the rendered pose of each original debris collider.
-- Bone.Transform is local. The link and the retired pose replicate separately.
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Config = require(ReplicatedStorage:WaitForChild("Shared").Config)

local HouseSkinMotion = {}
type Pose = {
	bone: Bone?,
	pose: CFrame?,
	bindPose: CFrame?,
	height: number?,
}
local moving: { [ObjectValue]: Pose } = {}
local render: RBXScriptConnection?
local BURIAL_MARGIN = Config.HouseSkinBurialMargin

local function step()
	for link, last in moving do
		local collider, bone, offset = link.Parent, link.Value, link:GetAttribute("Offset")
		if
			collider
			and collider:IsA("BasePart")
			and bone
			and bone:IsA("Bone")
			and typeof(offset) == "CFrame"
		then
			local pose, bindPose = collider:GetRenderCFrame(), bone.WorldCFrame
			if last.bone ~= bone or last.pose ~= pose or last.bindPose ~= bindPose then
				bone.Transform = bindPose:ToObjectSpace(pose * offset)
				last.bone, last.pose, last.bindPose = bone, pose, bindPose
				last.height = collider.Size.Y
			end
		end
	end
end

local function add(instance: Instance)
	if not instance:IsA("ObjectValue") or moving[instance] then
		return
	end
	moving[instance] = {}
	if not render then
		render = RunService.PreRender:Connect(step)
	end
end

local function remove(instance: Instance)
	local link = instance :: ObjectValue
	local last = moving[link]
	if not last then
		return
	end
	moving[link] = nil
	local bone, height = last.bone, last.height
	if bone and bone.Parent and height then
		local cf = bone.CFrame
		if cf.Y <= -BURIAL_MARGIN then
			bone.Transform = CFrame.identity
		else
			-- Link removal and the buried reference frame can replicate separately.
			local buried = CFrame.new(cf.X, -height / 2 - BURIAL_MARGIN, cf.Z) * cf.Rotation
			bone.Transform = cf:ToObjectSpace(buried)
			bone:GetPropertyChangedSignal("CFrame"):Once(function()
				bone.Transform = CFrame.identity
			end)
		end
	end
	if render and not next(moving) then
		render:Disconnect()
		render = nil
	end
end

function HouseSkinMotion.init()
	local tag = Config.PackedHouseMotionTag
	CollectionService:GetInstanceAddedSignal(tag):Connect(add)
	CollectionService:GetInstanceRemovedSignal(tag):Connect(remove)
	for _, instance in CollectionService:GetTagged(tag) do
		add(instance)
	end
end

return HouseSkinMotion
