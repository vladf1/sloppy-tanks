--!strict
-- Chunks the exporter draws with Roblox's own materials instead of a shipped image
-- (tools/export-levels `native.rs`: the houses' boards, brick, render and shingles, the
-- walls' stone and concrete, the quarry's sandstone, the lawns, and the harbor's,
-- quarry's and valley's ground). Their index entry names the material
-- (`{ at, size, material = "Brick" }`); their vertex colours carry the colour the image
-- used to multiply in, and their UVs tile the material, one tile per UV unit on a
-- MeshPart. Roblox ships those textures with every client, so they cost no download,
-- no EditableImage and no texture memory.

local NativeMaterials = {}

-- How many of Roblox's tiles one exported UV unit spans, by material: the exporter's
-- UVs repeat the original's texture (a wall's boards, a roof's shingle rows) or, on the
-- ground, span `native.rs` `GROUND_TILE` (4 m). Calibrate in Studio against the web
-- captures; 1 keeps the exported UVs.
NativeMaterials.uvScale = {
	Asphalt = 1,
	Brick = 1,
	Cobblestone = 1,
	Concrete = 1,
	Grass = 1,
	Ground = 1,
	Metal = 1,
	Plaster = 1,
	RoofShingles = 1,
	Sand = 1,
	Sandstone = 1,
	Wood = 1,
	WoodPlanks = 1,
} :: { [string]: number }

-- The `Enum.Material` a chunk draws with: its named material, or the plain one the
-- baked chunks use.
function NativeMaterials.material(name: string?): Enum.Material
	if name then
		local found = (Enum.Material :: any)[name]
		if found then
			return found
		end
		warn(`NativeMaterials: no Enum.Material {name}`)
	end
	return Enum.Material.SmoothPlastic
end

-- Scales `mesh`'s UVs by `name`'s calibration, before it becomes content.
function NativeMaterials.scaleUVs(mesh: EditableMesh, name: string?)
	local scale = if name then NativeMaterials.uvScale[name] else nil
	if not scale or scale == 1 then
		return
	end
	for _, id in mesh:GetUVs() do
		mesh:SetUV(id, mesh:GetUV(id) * scale)
	end
end

return NativeMaterials
