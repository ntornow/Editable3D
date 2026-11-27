--!strict
-- Editable3D.Look: surface appearance helpers for meshes that carry vertex colours.
-- A SurfaceAppearance with only a RoughnessMap keeps the mesh's vertex colours but replaces the
-- glossy SmoothPlastic response (SmoothPlastic + skybox reflections reads as wet plastic on skin).
local AssetService = game:GetService("AssetService")
local Look = {}
local cache: { [string]: Content } = {}

-- A flat-valued map as Content. Durable asset ids can be registered with Look.register so published
-- avatars don't depend on EditableImages (which do not save with the place).
function Look.flat(value: number): Content
	local key = string.format("%.3f", value)
	if cache[key] then
		return cache[key]
	end
	local img = AssetService:CreateEditableImage({ Size = Vector2.new(4, 4) })
	img:DrawRectangle(
		Vector2.zero,
		Vector2.new(4, 4),
		Color3.new(value, value, value),
		0,
		Enum.ImageCombineType.Overwrite
	)
	local c = Content.fromObject(img)
	cache[key] = c
	return c
end

function Look.register(value: number, assetUri: string)
	cache[string.format("%.3f", value)] = Content.fromUri(assetUri)
end

-- roughness 0..1 (1 = matte). Optional metalness. Replaces any existing appearance on the part.
function Look.apply(part: MeshPart, roughness: number, metalness: number?)
	local old = part:FindFirstChildOfClass("SurfaceAppearance")
	if old then
		old:Destroy()
	end
	local sa = Instance.new("SurfaceAppearance")
	sa.Name = "Look"
	sa.RoughnessMapContent = Look.flat(roughness)
	if metalness and metalness > 0 then
		sa.MetalnessMapContent = Look.flat(metalness)
	end
	sa.Parent = part
	return sa
end

-- Uploads a flat map as a durable image asset and registers it. Returns the asset uri.
function Look.publishFlat(value: number, name: string?): string
	local img = AssetService:CreateEditableImage({ Size = Vector2.new(4, 4) })
	img:DrawRectangle(
		Vector2.zero,
		Vector2.new(4, 4),
		Color3.new(value, value, value),
		0,
		Enum.ImageCombineType.Overwrite
	)
	local result, id = AssetService:CreateAssetAsync(
		img,
		Enum.AssetType.Image,
		{ Name = name or ("E3D_Flat_" .. math.floor(value * 1000)), Description = "Editable3D flat map" }
	)
	assert(result == Enum.CreateAssetResult.Success, "upload failed: " .. tostring(result))
	local uri = "rbxassetid://" .. id
	Look.register(value, uri)
	return uri
end

-- Roughness "zones": a 1-pixel-high map with one value per zone. Give every corner of a material
-- the UV (i - 0.5) / #values, 0.5 and one SurfaceAppearance can mix glossy eyes, satin hair and
-- soft skin on a single vertex-coloured mesh.
function Look.zones(part: MeshPart, roughness: { number }, metalness: { number }?)
	local n = #roughness
	local old = part:FindFirstChildOfClass("SurfaceAppearance")
	if old then
		old:Destroy()
	end
	local function map(values: { number }): Content
		local img = AssetService:CreateEditableImage({ Size = Vector2.new(n * 4, 4) })
		for i, v in values do
			img:DrawRectangle(
				Vector2.new((i - 1) * 4, 0),
				Vector2.new(4, 4),
				Color3.new(v, v, v),
				0,
				Enum.ImageCombineType.Overwrite
			)
		end
		return Content.fromObject(img)
	end
	local sa = Instance.new("SurfaceAppearance")
	sa.Name = "Look"
	sa.RoughnessMapContent = map(roughness)
	if metalness then
		sa.MetalnessMapContent = map(metalness)
	end
	sa.Parent = part
	return sa
end

return Look
