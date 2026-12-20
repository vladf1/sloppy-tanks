--!nocheck
-- Scratch: rebuild the same seven rigidly skinned GLB meshes without an asset URI.
local AssetService = game:GetService("AssetService")
local EncodingService = game:GetService("EncodingService")
local data = require(script.Parent.LocalBenchSkinData)
-- Match the mesh-space bind axes of the original Roblox import.
local bindRotation = CFrame.fromMatrix(Vector3.zero, -Vector3.xAxis, Vector3.yAxis, -Vector3.zAxis)

local function turn(x, y, z)
	return Vector3.new(-x, y, -z)
end

return function(id, center)
	local entry = if id == 22
		then require(script.Parent.LocalBench84Main)[id]
		elseif id == 23 or id == 24 then require(script.Parent.LocalBench84Trim)[id]
		else data[id]
	assert(entry)
	local bytes = EncodingService:DecompressBuffer(
		EncodingService:Base64Decode(buffer.fromstring(entry.bytes)),
		Enum.CompressionAlgorithm.Zstd
	)
	local mesh = assert(AssetService:CreateEditableMesh({ FixedSize = true }))
	local success, result = pcall(function()
		local begin = os.clock()
		local slice = begin
		local function yieldIfBusy(index)
			if index % 128 == 0 and os.clock() - slice >= 0.002 then
				task.wait()
				slice = os.clock()
			end
		end
		local positionAt = entry.joints * 14
		local normalAt = positionAt + entry.vertices * 12
		local colorAt = normalAt + entry.vertices * 12
		local uvAt = colorAt + entry.vertices * 4
		local indexAt = uvAt + (if entry.uvs then entry.vertices * 8 else 0)
		assert(buffer.len(bytes) == indexAt + entry.triangles * 6)
		local positions, normals, colors, uvs = {}, {}, {}, {}
		local palette = {}
		for i = 1, entry.vertices do
			local offset = (i - 1) * 12
			local p, n = positionAt + offset, normalAt + offset
			positions[i] = turn(
				buffer.readf32(bytes, p),
				buffer.readf32(bytes, p + 4),
				buffer.readf32(bytes, p + 8)
			) - center
			normals[i] = turn(
				buffer.readf32(bytes, n),
				buffer.readf32(bytes, n + 4),
				buffer.readf32(bytes, n + 8)
			)
			local c = colorAt + (i - 1) * 4
			local key = buffer.readu32(bytes, c)
			if not palette[key] then
				palette[key] = mesh:AddColor(
					Color3.fromRGB(
						buffer.readu8(bytes, c),
						buffer.readu8(bytes, c + 1),
						buffer.readu8(bytes, c + 2)
					),
					1
				)
			end
			colors[i] = palette[key]
			if entry.uvs then
				local uv = uvAt + (i - 1) * 8
				uvs[i] = Vector2.new(buffer.readf32(bytes, uv), buffer.readf32(bytes, uv + 4))
			end
			yieldIfBusy(i)
		end
		-- c22 has 19,771 vertices. Keep each native call below the largest tested V2 call.
		local function batch(kind, values)
			if #values <= 4096 then
				return mesh:BatchAdd(kind, values)
			end
			local out = table.create(#values)
			for at = 1, #values, 4096 do
				local finish = math.min(at + 4095, #values)
				local ids = mesh:BatchAdd(kind, table.move(values, at, finish, 1, {}))
				assert(#ids == finish - at + 1)
				table.move(ids, 1, #ids, at, out)
				yieldIfBusy(0)
			end
			return out
		end
		local positionIds = batch(Enum.MeshAttribute.Vertex, positions)
		local normalIds = batch(Enum.MeshAttribute.Normal, normals)
		local uvIds = if entry.uvs then batch(Enum.MeshAttribute.UV, uvs) else {}
		assert(#positionIds == entry.vertices and #normalIds == entry.vertices)
		assert(not entry.uvs or #uvIds == entry.vertices)
		local root = mesh:AddBone({
			Name = "r" .. id,
			CFrame = CFrame.new(-center) * bindRotation,
			Virtual = false,
		})
		local boneFor = {}
		local weight = { 1 }
		local vertex = 0
		for joint = 1, entry.joints do
			local at = (joint - 1) * 14
			local count = buffer.readu16(bytes, at)
			local pivot = Vector3.new(
				buffer.readf32(bytes, at + 2),
				buffer.readf32(bytes, at + 6),
				buffer.readf32(bytes, at + 10)
			)
			local bone = {
				mesh:AddBone({
					Name = "b" .. id .. "_" .. joint,
					ParentId = root,
					Virtual = false,
					CFrame = CFrame.new(pivot - center) * bindRotation,
				}),
			}
			for _ = 1, count do
				vertex += 1
				boneFor[vertex] = bone
				mesh:SetVertexBones(positionIds[vertex], bone)
				mesh:SetVertexBoneWeights(positionIds[vertex], weight)
				yieldIfBusy(vertex)
			end
		end
		assert(vertex == entry.vertices)

		local function repeated(index)
			local copy = mesh:AddVertex(positions[index])
			mesh:SetVertexBones(copy, boneFor[index])
			mesh:SetVertexBoneWeights(copy, weight)
			return copy
		end
		for face = 1, entry.triangles do
			local at = indexAt + (face - 1) * 6
			local a, b, c =
				buffer.readu16(bytes, at) + 1,
				buffer.readu16(bytes, at + 2) + 1,
				buffer.readu16(bytes, at + 4) + 1
			local first = positionIds[a]
			local second = if b == a then repeated(b) else positionIds[b]
			local third = if c == a or c == b then repeated(c) else positionIds[c]
			local faceId = mesh:AddTriangle(first, second, third)
			mesh:SetFaceNormals(faceId, { normalIds[a], normalIds[b], normalIds[c] })
			mesh:SetFaceColors(faceId, { colors[a], colors[b], colors[c] })
			if entry.uvs then
				mesh:SetFaceUVs(faceId, { uvIds[a], uvIds[b], uvIds[c] })
			end
			yieldIfBusy(face)
		end
		assert(#mesh:GetFaces() == entry.triangles)
		local code, opaque = AssetService:CreateDataModelContentAsync(Content.fromObject(mesh))
		assert(code == Enum.CreateContentResult.Success, tostring(code))
		print(
			"BenchLocalSkinBake",
			id,
			entry.vertices,
			entry.triangles,
			math.round(1000 * (os.clock() - begin))
		)
		return opaque
	end)
	mesh:Destroy()
	if not success then
		error(result)
	end
	return result
end
