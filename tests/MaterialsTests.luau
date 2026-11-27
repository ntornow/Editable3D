-- Materials: tileable procedural PBR maps built from periodic value noise. Checks periodicity, map
-- sets and sizes, sRGB decoding of authored colours, and that normal maps wrap across tile edges.
local harness = require(script.Parent.TestHarness)
return function(E)
	local report, test = harness()
	local M = E.Materials
	local function near(a, b, tolerance)
		assert(math.abs(a - b) <= (tolerance or 1e-6), tostring(a) .. " != " .. tostring(b))
	end
	test("Materials noise and fbm repeat with period one in u and v", function()
		for i = 1, 300 do
			local u, v = (i * 0.0731) % 1, (i * 0.1937) % 1
			local n = M.noise(u, v, 8, 3)
			assert(n >= 0 and n <= 1, "noise in [0, 1]")
			near(n, M.noise(u + 1, v, 8, 3), 1e-9)
			near(n, M.noise(u, v + 1, 8, 3), 1e-9)
			local f = M.fbm(u, v, 4, 4, 7)
			assert(f >= 0 and f <= 1, "fbm in [0, 1]")
			near(f, M.fbm(u + 1, v + 1, 4, 4, 7), 1e-9)
		end
	end)
	test("Every generator returns its maps at the requested size", function()
		local sets = {
			wood = M.wood({ size = 24, planks = 4 }),
			felt = M.felt(nil, 24),
			leather = M.leather(nil, 24),
			brick = M.brick(8, 24),
			parchment = M.parchment(24),
		}
		for name, maps in sets do
			assert(maps.ColorMap.width == 24 and maps.ColorMap.height == 24, name .. " colour map")
			assert(maps.RoughnessMap.width == 24, name .. " roughness map")
			assert(
				(maps.NormalMap ~= nil) == (name ~= "parchment"),
				name .. " normal map where it has relief"
			)
			for y = 0, 23, 5 do
				for x = 0, 23, 5 do
					local r = maps.RoughnessMap:get(x, y).R
					assert(r >= 0 and r <= 1, "roughness in [0, 1]")
					if maps.NormalMap then
						local c = maps.NormalMap:get(x, y)
						near(Vector3.new(c.R * 2 - 1, c.G * 2 - 1, c.B * 2 - 1).Magnitude, 1, 1e-4)
					end
				end
			end
		end
		for _, kind in { "twill", "plain", "satin" } do
			local maps = M.weave(kind, 16)
			assert(maps.NormalMap.width == 16 and maps.RoughnessMap.width == 16, kind)
			assert((maps :: any).ColorMap == nil, "woven cloth keeps the mesh's vertex colours")
		end
	end)
	test("Authored sRGB colours are decoded to the linear values Textures hold", function()
		local c = M.toLinear(Color3.new(0.5, 0, 1))
		near(c.R, ((0.5 + 0.055) / 1.055) ^ 2.4)
		near(c.G, 0)
		near(c.B, 1)
		near(M.toLinear(Color3.new(0.02, 0.02, 0.02)).R, 0.02 / 12.92)
		-- parchment is authored between sRGB green 165 and 230: decoded, every texel lies below the
		-- linear value of 230 and the mean below even the sRGB value of 165
		local map, sum = M.parchment(32).ColorMap, 0
		for y = 0, 31 do
			for x = 0, 31 do
				local g = map:get(x, y).G
				assert(g <= M.toLinear(Color3.new(0, 230 / 255, 0)).G + 1e-6, "decoded")
				sum += g
			end
		end
		assert(sum / 1024 < 165 / 255, "mean green " .. sum / 1024)
	end)
	test("Normal maps wrap across tile edges, so border texels shade like the interior", function()
		-- twill ribs cross every column and row alike; with differences clamped at the border (as
		-- Texture.normalFromHeight takes them) the border columns and rows tilted a third more than the rest
		local n = M.weave("twill", 64).NormalMap
		local function column(x)
			local s = 0
			for y = 0, 63 do
				s += math.abs(n:get(x, y).R - 0.5)
			end
			return s / 64
		end
		local function row(y)
			local s = 0
			for x = 0, 63 do
				s += math.abs(n:get(x, y).G - 0.5)
			end
			return s / 64
		end
		local columns, rows = 0, 0
		for i = 2, 61 do
			columns += column(i) / 60
			rows += row(i) / 60
		end
		for _, edge in { column(0), column(63) } do
			assert(math.abs(edge / columns - 1) < 0.15, "border column " .. edge .. " vs " .. columns)
		end
		for _, edge in { row(0), row(63) } do
			assert(math.abs(edge / rows - 1) < 0.15, "border row " .. edge .. " vs " .. rows)
		end
	end)
	return report
end
