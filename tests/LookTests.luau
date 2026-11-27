-- Look: SurfaceAppearance helpers for vertex-coloured meshes. A SurfaceAppearance carrying only a
-- RoughnessMap (and optionally a MetalnessMap) keeps the mesh's vertex colours. Engine-only: every
-- helper makes EditableImages or instances. publishFlat uploads an asset and is not run here.
local harness = require(script.Parent.TestHarness)
return function(E)
	local report, test = harness()
	local L = E.Look
	local function grey(image: EditableImage, x: number, y: number): (number, number)
		local pixels = image:ReadPixelsBuffer(Vector2.new(x, y), Vector2.one)
		return buffer.readu8(pixels, 0), buffer.readu8(pixels, 3)
	end
	test("Look.flat shares one 4x4 map per value and Look.register replaces it with an asset", function()
		local a = L.flat(0.25)
		assert(L.flat(0.2500001) == a, "one map per value to three decimals")
		assert(L.flat(0.75) ~= a, "another value, another map")
		local image = a.Object :: EditableImage
		assert(image.Size == Vector2.new(4, 4), "4x4")
		for y = 0, 3 do
			for x = 0, 3 do
				local value, alpha = grey(image, x, y)
				assert(math.abs(value - 0.25 * 255) <= 1 and alpha == 255, "flat value")
			end
		end
		L.register(0.123, "rbxassetid://123")
		local registered = L.flat(0.123)
		assert(registered.SourceType == Enum.ContentSourceType.Uri and registered.Uri == "rbxassetid://123")
	end)
	test("Look.apply replaces a part's appearance with flat roughness and optional metalness", function()
		local part = Instance.new("MeshPart")
		local ok, err = pcall(function()
			local old = Instance.new("SurfaceAppearance")
			old.Parent = part
			local sa = L.apply(part, 0.8)
			assert(sa.Parent == part and sa.Name == "Look" and old.Parent == nil, "the old appearance goes")
			assert(#part:GetChildren() == 1, "one appearance")
			assert(sa.RoughnessMapContent == L.flat(0.8), "roughness map")
			assert(sa.ColorMapContent.SourceType == Enum.ContentSourceType.None, "vertex colours kept")
			assert(sa.MetalnessMapContent.SourceType == Enum.ContentSourceType.None, "no metalness")
			local metal = L.apply(part, 0.4, 0.9)
			assert(metal.MetalnessMapContent == L.flat(0.9) and sa.Parent == nil, "metalness")
		end)
		part:Destroy()
		assert(ok, err)
	end)
	test("Look.zones lays one roughness value per zone along a 4-texel strip", function()
		local part = Instance.new("MeshPart")
		local images = {}
		local ok, err = pcall(function()
			local sa = L.zones(part, { 0.2, 0.9, 0.5 }, { 0, 1, 0 })
			local roughness = sa.RoughnessMapContent.Object :: EditableImage
			local metalness = sa.MetalnessMapContent.Object :: EditableImage
			images = { roughness, metalness }
			assert(
				roughness.Size == Vector2.new(12, 4) and metalness.Size == Vector2.new(12, 4),
				"4 texels a zone"
			)
			for zone, value in { 0.2, 0.9, 0.5 } do
				-- the texel under a zone's UV ((zone - 0.5) / 3, 0.5)
				local x = math.floor((zone - 0.5) / 3 * 12)
				assert(math.abs(grey(roughness, x, 2) - value * 255) <= 1, "zone roughness")
			end
			assert(grey(metalness, 6, 2) == 255 and grey(metalness, 1, 2) == 0, "zone metalness")
		end)
		for _, image in images do
			image:Destroy()
		end
		part:Destroy()
		assert(ok, err)
	end)
	return report
end
