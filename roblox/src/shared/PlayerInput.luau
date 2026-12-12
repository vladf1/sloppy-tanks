--!strict
-- Desktop controls (desktop/src/input.rs) and the per-tick command builder
-- (render/src/presentation/input.rs). One client reads one state each frame.
local Config = require(script.Parent.Config)
local GameData = require(script.Parent.GameData)
local PlayerInput = {}

export type State = {
	keys: { [Enum.KeyCode]: boolean },
	triggers: { [string]: boolean },
	pressed: boolean,
	wheelMs: number?,
}

function PlayerInput.new(): State
	return {
		keys = {},
		triggers = {},
		pressed = false,
		wheelMs = nil,
	}
end

-- A click can begin and end between two heartbeats. Consume a press once,
-- even if it was still held, so releasing a long hold never adds a shot.
function PlayerInput.fire(state: State, button: "mouse" | "space" | "gamepad", down: boolean)
	state.triggers[button] = if down then true else nil
	state.pressed = state.pressed or down
end

function PlayerInput.takeFire(state: State): boolean
	local pressed = state.pressed
	state.pressed = false
	return pressed or next(state.triggers) ~= nil
end

function PlayerInput.wheel(state: State, delta: number, nowMs: number): number
	local last = state.wheelMs
	if delta == 0 or (last and nowMs - last < GameData.ammoScrollIntervalMs) then
		return 0
	end
	state.wheelMs = nowMs
	return -math.sign(delta)
end

-- WASD and arrows are aliases. Keys win independently on each axis,
-- leaving any other axis to the stick. Driving.step caps diagonal speed.
function PlayerInput.move(state: State, stick: Vector2): Vector2
	local keys = state.keys
	local k = Enum.KeyCode
	local x = (if keys[k.Right] or keys[k.D] then 1 else 0)
		- (if keys[k.Left] or keys[k.A] then 1 else 0)
	local y = (if keys[k.Down] or keys[k.S] then 1 else 0)
		- (if keys[k.Up] or keys[k.W] then 1 else 0)
	return Vector2.new(if x ~= 0 then x else stick.X, if y ~= 0 then y else stick.Y)
end

-- camera_rig.rs aim: intersect the pointer ray from the fixed overhead
-- pose with the same plane used for touch tracks. Ratios cancel the ray
-- length, so a normalised direction isn't required.
function PlayerInput.ground(view: CFrame, size: Vector2, point: Vector2): Vector3?
	if size.Y <= 0 then
		return nil
	end
	local slope = math.tan(math.rad(Config.Camera.fieldOfView) / 2)
	local offset = (point - size / 2) * (2 * slope / size.Y)
	local direction = view:VectorToWorldSpace(Vector3.new(offset.X, -offset.Y, -1))
	if math.abs(direction.Y) < 1e-4 then
		return nil
	end
	local t = (Config.Camera.aimPlaneHeight - view.Position.Y) / direction.Y
	return if t >= 0 then view.Position + direction * t else nil
end

return PlayerInput
