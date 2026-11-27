--!strict
--!native
-- Editable3D.Materials: seamless (tileable) procedural PBR materials as Editable3D Textures.
-- Every generator returns { ColorMap, RoughnessMap, NormalMap? } ready for Roblox.applyMaterial,
-- built from periodic value noise so the maps repeat without seams when used with UV.box tiling.
local Texture = require(script.Parent.Texture)
local Materials = {}

local function hash(x: number, y: number, seed: number): number
	local n = math.sin(x * 127.1 + y * 311.7 + seed * 74.7) * 43758.5453
	return n - math.floor(n)
end

-- Periodic value noise on a `period` x `period` lattice (u, v in [0, 1)).
function Materials.noise(u: number, v: number, period: number, seed: number): number
	local x, y = u * period, v * period
	local x0, y0 = math.floor(x), math.floor(y)
	local fx, fy = x - x0, y - y0
	fx = fx * fx * (3 - 2 * fx)
	fy = fy * fy * (3 - 2 * fy)
	local function h(i: number, j: number): number
		return hash(i % period, j % period, seed)
	end
	local a = h(x0, y0) + (h(x0 + 1, y0) - h(x0, y0)) * fx
	local b = h(x0, y0 + 1) + (h(x0 + 1, y0 + 1) - h(x0, y0 + 1)) * fx
	return a + (b - a) * fy
end

-- Periodic fractal noise: octaves double the lattice period, so every octave still tiles.
function Materials.fbm(u: number, v: number, period: number, octaves: number, seed: number): number
	local sum, amp, norm = 0, 0.5, 0
	for o = 0, octaves - 1 do
		sum += Materials.noise(u, v, period * 2 ^ o, seed + o * 13) * amp
		norm += amp
		amp *= 0.5
	end
	return sum / norm
end

local function lerpColor(a: Color3, b: Color3, t: number): Color3
	return a:Lerp(b, math.clamp(t, 0, 1))
end

local function grey(v: number): Color3
	v = math.clamp(v, 0, 1)
	return Color3.new(v, v, v)
end

export type MaterialMaps = { ColorMap: any, RoughnessMap: any, NormalMap: any? }

-- Editable3D textures hold linear values and are sRGB-encoded on export; the generators below
-- author colours in sRGB (as picked from references), so colour maps are decoded here.
local function toLinear(c: Color3): Color3
	local function f(x: number): number
		return if x <= 0.04045 then x / 12.92 else ((x + 0.055) / 1.055) ^ 2.4
	end
	return Color3.new(f(c.R), f(c.G), f(c.B))
end
Materials.toLinear = toLinear

-- A normal map from a tileable height map. Texture.normalFromHeight clamps its differences at the
-- image border, which gave every tile edge a line of different relief (twill's border columns tilted a
-- third more than its interior); here they wrap, so the normal map tiles as the other maps do.
local function tiledNormal(height: any, strength: number): any
	local w, h = height.width, height.height
	return Texture.generate(w, h, function(_, x, y)
		local left = height:get((x - 1) % w, y).R
		local right = height:get((x + 1) % w, y).R
		local up = height:get(x, (y - 1) % h).R
		local down = height:get(x, (y + 1) % h).R
		local n = Vector3.new(-(right - left) * strength, (down - up) * strength, 1).Unit
		return Color3.new(n.X * 0.5 + 0.5, n.Y * 0.5 + 0.5, n.Z * 0.5 + 0.5), 1
	end)
end

local function finish(
	size: number,
	color: (number, number) -> Color3,
	rough: (number, number) -> number,
	height: ((number, number) -> number)?,
	strength: number?
): MaterialMaps
	local maps: MaterialMaps = {
		ColorMap = Texture.generate(size, size, function(uv)
			return toLinear(color(uv.X, uv.Y))
		end),
		RoughnessMap = Texture.generate(size, size, function(uv)
			return grey(rough(uv.X, uv.Y))
		end),
	}
	if height then
		local hmap = Texture.generate(size, size, function(uv)
			return grey(height(uv.X, uv.Y))
		end)
		maps.NormalMap = tiledNormal(hmap, strength or 2)
	end
	return maps
end

-- Wood: grain runs along U. `light`/`dark` are the early/late-wood colours; `planks` > 0 adds
-- plank seams across V (that many planks per tile).
export type WoodOptions = {
	size: number?,
	light: Color3?,
	dark: Color3?,
	rings: number?,
	planks: number?,
	seed: number?,
	roughness: number?,
}
function Materials.wood(o: WoodOptions?): MaterialMaps
	local opts: WoodOptions = o or {}
	local size = opts.size or 256
	local light = opts.light or Color3.fromRGB(150, 98, 60)
	local dark = opts.dark or Color3.fromRGB(92, 56, 32)
	local rings = opts.rings or 9
	local planks = opts.planks or 0
	local seed = opts.seed or 1
	local function grain(u: number, v: number): number
		-- fine, mostly straight grain: rings warp gently along U, plus long thin streaks
		local warp = Materials.fbm(u, v, 2, 3, seed)
		local t = (v + (warp - 0.5) * 0.06) * rings
		local ring = 0.5 + 0.5 * math.sin(t * math.pi * 2)
		local streak = Materials.fbm(u, v, 64, 2, seed + 7)
		local figure = Materials.fbm(u, v, 4, 3, seed + 3)
		return ring ^ 4 * 0.35 + streak * 0.35 + figure * 0.3
	end
	local function seam(v: number): number
		if planks <= 0 then
			return 0
		end
		local f = (v * planks) % 1
		local d = math.min(f, 1 - f)
		return 1 - math.clamp(d / 0.012, 0, 1)
	end
	return finish(size, function(u, v)
		local g = grain(u, v)
		local c = lerpColor(light, dark, g)
		local s = seam(v)
		return lerpColor(c, Color3.fromRGB(40, 24, 14), s * 0.8)
	end, function(u, v)
		return (opts.roughness or 0.7) + grain(u, v) * 0.15
	end, function(u, v)
		return 0.5 + grain(u, v) * 0.15 - seam(v) * 0.5
	end, 3)
end

-- Felt / baize: fine fibrous noise, very rough.
function Materials.felt(color: Color3?, size: number?): MaterialMaps
	local base = color or Color3.fromRGB(46, 92, 58)
	return finish(size or 256, function(u, v)
		local n = Materials.fbm(u, v, 64, 3, 3)
		return lerpColor(base, Color3.new(0, 0, 0), (0.5 - n) * 0.5):Lerp(
			Color3.new(1, 1, 1),
			math.max(n - 0.6, 0) * 0.25
		)
	end, function()
		return 0.95
	end, function(u, v)
		return Materials.fbm(u, v, 64, 2, 5)
	end, 1)
end

-- Leather (book covers, chair seats): mottled with a pebbled height field.
function Materials.leather(color: Color3?, size: number?): MaterialMaps
	local base = color or Color3.fromRGB(120, 52, 34)
	return finish(size or 256, function(u, v)
		local n = Materials.fbm(u, v, 8, 4, 11)
		return lerpColor(base:Lerp(Color3.new(0, 0, 0), 0.25), base:Lerp(Color3.new(1, 1, 1), 0.08), n)
	end, function(u, v)
		return 0.55 + Materials.fbm(u, v, 16, 2, 12) * 0.2
	end, function(u, v)
		return Materials.fbm(u, v, 48, 2, 13)
	end, 1.5)
end

-- Parchment: warm paper with blotches and fibres.
function Materials.parchment(size: number?): MaterialMaps
	return finish(size or 256, function(u, v)
		local blotch = Materials.fbm(u, v, 4, 4, 21)
		local fibre = Materials.fbm(u, v, 64, 2, 22)
		local c = lerpColor(Color3.fromRGB(246, 230, 190), Color3.fromRGB(214, 180, 120), blotch * 0.9)
		return lerpColor(c, Color3.fromRGB(200, 165, 110), fibre * 0.2)
	end, function()
		return 0.9
	end)
end

-- Brick: running bond, `rows` courses per tile, mortar lines, per-brick tint variation.
function Materials.brick(rows: number?, size: number?): MaterialMaps
	local n = rows or 8
	local function cell(u: number, v: number): (number, number, number)
		local row = math.floor(v * n)
		local uu = u * n / 2 + (row % 2) * 0.5
		local col = math.floor(uu)
		local fu, fv = uu - col, v * n - row
		local mortar = math.min(fu, 1 - fu, fv * 2, (1 - fv) * 2)
		return row, col % (n / 2), mortar
	end
	return finish(size or 256, function(u, v)
		local row, col, mortar = cell(u, v)
		local tint = hash(row, col, 31)
		local c = lerpColor(Color3.fromRGB(150, 64, 44), Color3.fromRGB(188, 98, 66), tint)
		c = lerpColor(c, Color3.fromRGB(110, 50, 36), Materials.fbm(u, v, 16, 2, 32) * 0.4)
		if mortar < 0.06 then
			return Color3.fromRGB(196, 182, 160)
		end
		return c
	end, function(u, v)
		local _, _, mortar = cell(u, v)
		return if mortar < 0.06 then 0.95 else 0.8
	end, function(u, v)
		local _, _, mortar = cell(u, v)
		return math.clamp(mortar / 0.08, 0, 1) * 0.8 + Materials.fbm(u, v, 32, 2, 33) * 0.2
	end, 3)
end

-- Woven cloth (no colour map: garments keep their vertex colours). `kind` "twill" (wool coats,
-- diagonal ribs), "plain" (linen shirts, fine crosshatch) or "satin" (vests, smooth with sheen).
-- Returns { NormalMap, RoughnessMap } for a SurfaceAppearance; tile with UV.box.
function Materials.weave(kind: string?, size: number?)
	local k = kind or "twill"
	local n = size or 128
	local threads = if k == "plain" then 32 else 24
	local function height(u: number, v: number): number
		local fiber = Materials.fbm(u, v, 32, 2, 41) * 0.25
		if k == "twill" then
			local d = ((u + v) * threads) % 1
			return 0.5 + 0.4 * math.sin(d * 2 * math.pi) + fiber
		elseif k == "satin" then
			return 0.5 + 0.1 * math.sin(u * threads * 2 * math.pi) + fiber * 0.5
		end
		local over = (math.floor(u * threads) + math.floor(v * threads)) % 2
		local a = math.sin((u * threads % 1) * math.pi)
		local b = math.sin((v * threads % 1) * math.pi)
		return 0.35 + 0.4 * (if over == 0 then a else b) + fiber
	end
	local hmap = Texture.generate(n, n, function(uv)
		return grey(height(uv.X, uv.Y))
	end)
	local rough = if k == "satin" then 0.45 elseif k == "plain" then 0.85 else 0.8
	return {
		NormalMap = tiledNormal(hmap, if k == "satin" then 0.6 else 1.6),
		RoughnessMap = Texture.generate(n, n, function(uv)
			return grey(rough + (height(uv.X, uv.Y) - 0.5) * 0.12)
		end),
	}
end

return Materials
