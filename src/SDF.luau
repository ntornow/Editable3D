--!strict
--!native
-- Editable3D.SDF: signed-distance modelling.
-- Signed-distance primitives and a smooth-union body field. Each primitive names the bone that owns it,
-- so the same set drives meshing (field) and skin weights (influences).
local Types = require(script.Parent.Types)
type Mesh = Types.Mesh
local SDF = {}

local function roundCone(p: Vector3, a: Vector3, b: Vector3, r1: number, r2: number): number
	local ba = b - a
	local l2 = ba:Dot(ba)
	local rr = r1 - r2
	local a2 = l2 - rr * rr
	local il2 = 1 / l2
	local pa = p - a
	local y = pa:Dot(ba)
	local z = y - l2
	local xv = pa * l2 - ba * y
	local x2 = xv:Dot(xv)
	local y2 = y * y * l2
	local z2 = z * z * l2
	local k = math.sign(rr) * rr * rr * x2
	if math.sign(z) * a2 * z2 > k then
		return math.sqrt(x2 + z2) * il2 - r2
	end
	if math.sign(y) * a2 * y2 < k then
		return math.sqrt(x2 + y2) * il2 - r1
	end
	return (math.sqrt(x2 * a2 * il2) + y * rr) * il2 - r1
end

local function ellipsoid(q: Vector3, r: Vector3): number
	local k0 = (q / r).Magnitude
	local k1 = (q / (r * r)).Magnitude
	if k1 < 1e-9 then
		return -math.min(r.X, r.Y, r.Z)
	end
	return k0 * (k0 - 1) / k1
end

local function roundBox(q: Vector3, half: Vector3, radius: number): number
	local d = Vector3.new(math.abs(q.X), math.abs(q.Y), math.abs(q.Z)) - half + Vector3.one * radius
	local outside = Vector3.new(math.max(d.X, 0), math.max(d.Y, 0), math.max(d.Z, 0)).Magnitude
	return outside + math.min(math.max(d.X, d.Y, d.Z), 0) - radius
end

-- Primitive constructors. `bone` owns the surface; `k` is the smooth-union radius with the rest of the
-- body; `soft` is the skin-weight falloff distance; `groups` selects which meshing regions include it.
function SDF.cone(a: Vector3, b: Vector3, r1: number, r2: number, props: { [string]: any })
	local p = table.clone(props)
	p.kind, p.a, p.b, p.r1, p.r2 = "cone", a, b, r1, r2
	p.center = (a + b) / 2
	p.radius = (b - a).Magnitude / 2 + math.max(r1, r2)
	return p
end
function SDF.ellipsoid(frame: CFrame | Vector3, r: Vector3, props: { [string]: any })
	local p = table.clone(props)
	p.kind = "ellipsoid"
	p.frame = if typeof(frame) == "Vector3" then CFrame.new(frame) else frame
	p.r = r
	p.center = p.frame.Position
	p.radius = math.max(r.X, r.Y, r.Z)
	return p
end
function SDF.box(frame: CFrame | Vector3, half: Vector3, rounding: number, props: { [string]: any })
	local p = table.clone(props)
	p.kind = "box"
	p.frame = if typeof(frame) == "Vector3" then CFrame.new(frame) else frame
	p.half, p.rounding = half, rounding
	p.center = p.frame.Position
	p.radius = half.Magnitude
	return p
end

function SDF.eval(prim, p: Vector3): number
	local kind = prim.kind
	if kind == "cone" then
		return roundCone(p, prim.a, prim.b, prim.r1, prim.r2)
	elseif kind == "ellipsoid" then
		return ellipsoid(prim.frame:PointToObjectSpace(p), prim.r)
	else
		return roundBox(prim.frame:PointToObjectSpace(p), prim.half, prim.rounding)
	end
end

local function smin(a: number, b: number, k: number): number
	if k <= 0 then
		return math.min(a, b)
	end
	local h = math.max(k - math.abs(a - b), 0) / k
	return math.min(a, b) - h * h * k * 0.25
end

-- Smooth union of `prims`. Primitives whose bounding sphere is farther than the running distance plus
-- their blend radius cannot change the result and are skipped.
function SDF.field(prims: { any }, defaultK: number): (Vector3) -> number
	table.sort(prims, function(x, y)
		return x.radius > y.radius
	end)
	return function(p: Vector3): number
		local d = math.huge
		for _, prim in prims do
			local k = prim.k or defaultK
			if (p - prim.center).Magnitude - prim.radius < d + k then
				local di = SDF.eval(prim, p)
				d = if d == math.huge then di else smin(d, di, k)
			end
		end
		return d
	end
end

-- Bone weights at p: a softmax over primitive distances, each primitive voting for its owner bone.
function SDF.influences(
	prims: { any },
	p: Vector3,
	defaultSoft: number,
	maxInfluences: number
): { [string]: number }
	local ds = table.create(#prims)
	local dmin = math.huge
	for i, prim in prims do
		local d = SDF.eval(prim, p) + (prim.bias or 0)
		ds[i] = d
		dmin = math.min(dmin, d)
	end
	local scores: { [string]: number } = {}
	for i, prim in prims do
		local s = prim.soft or defaultSoft
		local x = (ds[i] - dmin) / s
		if x < 12 then
			scores[prim.bone] = (scores[prim.bone] or 0) + math.exp(-x)
		end
	end
	local list = {}
	for bone, w in scores do
		table.insert(list, { bone = bone, w = w })
	end
	table.sort(list, function(x, y)
		return x.w > y.w
	end)
	local out, total = {}, 0
	for i = 1, math.min(maxInfluences, #list) do
		total += list[i].w
	end
	for i = 1, math.min(maxInfluences, #list) do
		local w = list[i].w / total
		if w > 0.01 then
			out[list[i].bone] = w
		end
	end
	return out
end

-- Smooth subtraction: carve d2 out of d1 with blend radius k.
function SDF.smoothSub(d1: number, d2: number, k: number): number
	local h = math.clamp(0.5 - 0.5 * (d1 + d2) / k, 0, 1)
	return d1 + (-d2 - d1) * h + k * h * (1 - h)
end
SDF.smin = smin
-- Smooth Hermite step, handy for masks in thickness/colour functions.
function SDF.smoothstep(x: number, a: number, b: number): number
	local t = math.clamp((x - a) / (b - a), 0, 1)
	return t * t * (3 - 2 * t)
end
-- Central-difference gradient of a field.
function SDF.gradient(field: (Vector3) -> number, p: Vector3, h: number?): Vector3
	local e = h or 0.002
	return Vector3.new(
		field(p + Vector3.new(e, 0, 0)) - field(p - Vector3.new(e, 0, 0)),
		field(p + Vector3.new(0, e, 0)) - field(p - Vector3.new(0, e, 0)),
		field(p + Vector3.new(0, 0, e)) - field(p - Vector3.new(0, 0, e))
	) / (2 * e)
end
-- Shell of thickness(p) over a base field: a layer (hair, cloth) whose thickness varies by region.
-- thickness <= 0 means no layer there. Returns a field whose zero set is the shell.
function SDF.shell(
	base: (Vector3) -> number,
	thickness: (Vector3) -> number,
	inset: number?
): (Vector3) -> number
	local under = inset or 0.006
	return function(p: Vector3): number
		local d = base(p)
		local t = thickness(p)
		if t <= 0 then
			return math.max(d, 0) + 0.02 - t
		end
		return math.max(d - t, -(d + under))
	end
end

function SDF.conform(mesh: Mesh, field: (Vector3) -> number, options: { [string]: any }?): Mesh
	local options: { [string]: any } = options or {}
	local h = options.step or 0.002
	local iterations = options.iterations or 3
	local function gradient(p: Vector3): Vector3
		local dx = field(p + Vector3.new(h, 0, 0)) - field(p - Vector3.new(h, 0, 0))
		local dy = field(p + Vector3.new(0, h, 0)) - field(p - Vector3.new(0, h, 0))
		local dz = field(p + Vector3.new(0, 0, h)) - field(p - Vector3.new(0, 0, h))
		return Vector3.new(dx, dy, dz) / (2 * h)
	end
	local maxMove = options.maxMove or 0.02
	for id, p in mesh.vertices do
		local q = p
		for _ = 1, iterations do
			local g = gradient(q)
			local g2 = g:Dot(g)
			if g2 < 1e-10 then
				break
			end
			local step = g * (field(q) / g2)
			q -= step
			if step.Magnitude < 1e-5 then
				break
			end
		end
		if (q - p).Magnitude <= maxMove then
			mesh.vertices[id] = q
		end
	end
	local normals = {}
	for id, p in mesh.vertices do
		local g = gradient(p)
		normals[id] = if g.Magnitude > 1e-8 then g.Unit else nil
	end
	for _, f in mesh.faces do
		for i, v in f.vertices do
			f.corners[i] = f.corners[i] or {}
			f.corners[i].normal = normals[v] or f.corners[i].normal
		end
	end
	return mesh
end

function SDF.clean(mesh: Mesh, minArea: number?): Mesh
	local eps = minArea or 1e-10
	for id, f in mesh.faces do
		local v = f.vertices
		local p1, p2, p3 = mesh.vertices[v[1]], mesh.vertices[v[2]], mesh.vertices[v[3]]
		local area = (p2 - p1):Cross(p3 - p1).Magnitude
		if area < eps or mesh:faceNormal(id).Magnitude == 0 then
			mesh:removeFace(id)
		end
	end
	return mesh:removeUnused()
end

-- Sparse acceleration for meshing: wraps a (roughly 1-Lipschitz) field so that queries far from the
-- surface are answered from a lazily cached coarse lattice. If the nearest coarse node is farther
-- from the surface than the distance to it (plus a safety margin), the coarse value has the right
-- sign and no surface passes nearby, so the expensive field is skipped. Meshing cost then scales
-- with surface area instead of volume. `lipschitz` > 1 widens the margin for fields that stretch
-- distance (thickness-modulated shells).
function SDF.accelerate(field: (Vector3) -> number, coarse: number, lipschitz: number?): (Vector3) -> number
	local cache: { [Vector3]: number } = {}
	local margin = coarse * 0.8661 * (lipschitz or 1.25)
	local inv = 1 / coarse
	return function(p: Vector3): number
		local key = Vector3.new(math.round(p.X * inv), math.round(p.Y * inv), math.round(p.Z * inv))
		local dc = cache[key]
		if dc == nil then
			dc = field(key * coarse)
			cache[key] = dc
		end
		if math.abs(dc) > margin then
			return dc
		end
		return field(p)
	end
end

-- Eyelid rims (Pixar appeal): a rounded tube along the front of each lid margin. The tube's axis
-- lies on the lid plane, so the eye cut removes its lower half and leaves a soft, thick lid edge.
function SDF.lidRims(
	q: Vector3,
	R: number,
	upper: number,
	lower: number,
	tUpper: number,
	tLower: number
): number
	local best = math.huge
	for _, lid in { { upper, tUpper, 1 }, { lower, tLower, -1 } } do
		local a = lid[1]
		local n = Vector3.new(0, math.cos(a), math.sin(a))
		local h = q:Dot(n)
		local qp = q - n * h
		local r = qp.Magnitude
		if r > 1e-6 then
			-- only the front arc of the margin (facing -Z), fading toward the corners
			local front = -qp.Z / r
			local t = lid[2] * math.clamp((front - 0.1) / 0.5, 0, 1)
			if t > 0.002 then
				local d = Vector2.new(r - R, h).Magnitude - t
				best = math.min(best, d)
			end
		end
	end
	return best
end

-- One call from field to clean, smooth-shaded mesh: grid-snapped marching, fast QEM decimation to
-- `targetFaces`, projection back onto the zero set with gradient normals, and degenerate cleanup.
function SDF.mesh(
	field: (Vector3) -> number,
	lo: Vector3,
	hi: Vector3,
	cell: number,
	options: { [string]: any }?
)
	local o: { [string]: any } = options or {}
	local Remesh = require(script.Parent.Remesh)
	local FastDecimate = require(script.Parent.FastDecimate)
	local function f(x: number): number
		return math.floor(x / cell) * cell
	end
	local function c(x: number): number
		return math.ceil(x / cell) * cell
	end
	local glo, ghi = Vector3.new(f(lo.X), f(lo.Y), f(lo.Z)), Vector3.new(c(hi.X), c(hi.Y), c(hi.Z))
	local f0 = if o.coarse ~= false then SDF.accelerate(field, o.coarse or cell * 4, o.lipschitz) else field
	local mesh = Remesh.fromField(f0, glo, ghi, cell, {
		maxCells = o.maxCells or 4000000,
		maxFaces = o.maxFaces or 1500000,
		maxVertices = o.maxVertices or 1500000,
		yieldEvery = 2,
	})
	if o.keep then
		for id, face in mesh.faces do
			local ctr = Vector3.zero
			for _, v in face.vertices do
				ctr += mesh.vertices[v]
			end
			if not o.keep(ctr / #face.vertices) then
				mesh:removeFace(id)
			end
		end
		mesh = mesh:removeUnused()
	end
	if o.targetFaces then
		mesh = FastDecimate(mesh, o.targetFaces)
	end
	SDF.conform(mesh, field, { maxMove = o.maxMove or cell })
	return SDF.clean(mesh)
end

return SDF
