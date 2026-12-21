--!strict
-- The top menu owns the left stick. Keep navigation inside it, especially
-- when the timed ballot stays alive behind Solo or the HUD behind Respawn.
local Gui = game:GetService("GuiService")
local Input = game:GetService("UserInputService")

local HudGamepad = {}

local function tankButton(panel: Instance, tank: string)
	local card = panel:FindFirstChild(tank)
	return card and card:FindFirstChildOfClass("TextButton")
end

local function menu(gui: ScreenGui, tank: string, map: string): (GuiObject?, GuiObject?)
	local layer = gui.Layer
	if layer.Settings.Visible then
		return layer.Settings, layer.Settings:FindFirstChild("Save", true)
	elseif layer.Report.Visible then
		return layer.Report, layer.Report:FindFirstChild("PlayAgain", true)
	elseif layer.BattleSheet.Visible then
		local sheet = layer.BattleSheet
		return sheet,
			sheet:FindFirstChild("Resume", true) or sheet:FindFirstChild("BackToBattle", true)
	end
	local host = gui:FindFirstChild("SoloHangar")
		or (gui.Garage.Visible and gui.Garage)
		or (gui.Intermission.Visible and gui.Intermission)
	if host then
		local page = host:FindFirstChild("QuickPlay")
			or host:FindFirstChild("RoundVote")
			or host:FindFirstChild("PickTank")
		if page and page.Visible then
			local picker = page:FindFirstChild("Picker")
			if picker then
				return picker, picker:FindFirstChildWhichIsA("TextButton", true)
			end
			return page,
				page:FindFirstChild("PLAY") or page:FindFirstChild(map) or tankButton(page, tank)
		end
		-- The career panels hide their owner and restore its selection on close.
		return host, host:FindFirstChild("BACK", true) or host:FindFirstChild("EQUIP", true)
	elseif layer.Respawn.Visible then
		return layer.Respawn, tankButton(layer.Respawn, tank)
	end
	return nil, nil
end

function HudGamepad.focus(gui: ScreenGui, tank: string, map: string, waiting: boolean)
	local selected = Gui.SelectedObject
	local panel, button
	if
		not waiting
		and Input.PreferredInput == Enum.PreferredInput.Gamepad
		and not Gui.MenuIsOpen
	then
		panel, button = menu(gui, tank, map)
	end
	if panel and button and button.Visible and button.Interactable and button.Selectable then
		panel.SelectionGroup = true
		panel.SelectionBehaviorUp = Enum.SelectionBehavior.Stop
		panel.SelectionBehaviorDown = Enum.SelectionBehavior.Stop
		panel.SelectionBehaviorLeft = Enum.SelectionBehavior.Stop
		panel.SelectionBehaviorRight = Enum.SelectionBehavior.Stop
		if not selected or not selected:IsDescendantOf(panel) then
			Gui.SelectedObject = button
		end
	elseif selected and selected:IsDescendantOf(gui) then
		Gui.SelectedObject = nil
	end
end

return HudGamepad
