--!strict
-- Original convex-polyhedron construction, SAT manifolds, and volume integrals.
-- No service access or native physics dependency. See DYNAMICS.md for conventions.
local Mesh = require(script.Parent.Mesh)
local Predicates = require(script.Parent.Predicates)
local Primitives = require(script.Parent.Primitives)
local U = require(script.Parent.Util)
local Types = require(script.Parent.Types)
type Mesh = Types.Mesh
-- Symmetric 3x3 tensor stored by its six unique components.
export type Tensor = { xx: number, yy: number, zz: number, xy: number, xz: number, yz: number }
export type ConvexFace = { vertices: { number }, normal: Vector3, plane: number }
export type ConvexEdge = { a: number, b: number, direction: Vector3 }
export type Shape = {
	vertices: { Vector3 },
	faces: { ConvexFace },
	edges: { ConvexEdge },
	tolerance: number,
	lower: Vector3,
	upper: Vector3,
}
export type MassProperties = {
	volume: number,
	mass: number,
	center: Vector3,
	inertia: Tensor,
	inverseInertia: Tensor,
}
export type ShapeOptions = { tolerance: number? }
export type HullOptions = { tolerance: number?, maxPoints: number?, maxFaces: number? }
export type ContactOptions = {
	tolerance: number?,
	maxAxes: number?,
	maxContacts: number?,
	parallelTolerance: number?,
}
export type ContactPoint = {
	position: Vector3,
	pointA: Vector3,
	pointB: Vector3,
	penetration: number,
	-- Written by Dynamics after solving.
	normalImpulse: number?,
	tangentImpulse: Vector2?,
}
export type SeparatedContact = {
	overlap: false,
	normal: Vector3,
	separation: number,
	axisCount: number,
}
export type OverlapContact = {
	overlap: true,
	normal: Vector3,
	penetration: number,
	contacts: { ContactPoint },
	feature: string,
	axisCount: number,
	-- Set by Dynamics.collisions.
	bodyA: number?,
	bodyB: number?,
}
export type Contact = SeparatedContact | OverlapContact
type PlaneGroup = { normal: Vector3, plane: number, ids: { [number]: boolean } }
type HullPoint = { id: number, x: number, y: number }
type HullFace = { [number]: number, normal: Vector3, plane: number }
type WorldShape = {
	vertices: { Vector3 },
	faces: { { vertices: { number }, normal: Vector3 } },
	edges: { ConvexEdge },
}
type Feature = { kind: string, owner: string?, directionA: Vector3?, directionB: Vector3? }
local C = {}
-- Vector3 coordinates are single precision, so the default tolerance also covers a few units in the
-- last place of the largest coordinate (reach): 2^-20 of it.
local function optionsFor(options: ShapeOptions?, scale: number?, reach: number?): number
	local options: ShapeOptions = options or {}
	local tolerance = options.tolerance or math.max(math.max(scale or 1, 1) * 1e-6, (reach or 0) * 2 ^ -20)
	assert(tolerance > 0 and U.finite(tolerance), "Positive finite tolerance required")
	return tolerance
end
-- Double-precision dot product of a direction with p - origin.
local function along(direction: Vector3, p: Vector3, origin: Vector3): number
	return direction.X * (p.X - origin.X) + direction.Y * (p.Y - origin.Y) + direction.Z * (p.Z - origin.Z)
end
local function polygonHull(
	ids: { number },
	vertices: { Vector3 },
	normal: Vector3,
	epsilon: number,
	origin: Vector3
): { number }
	local x, y = U.frame(normal)
	local points: { HullPoint } = {}
	for _, id in ids do
		table.insert(
			points,
			{ id = id, x = along(x, vertices[id], origin), y = along(y, vertices[id], origin) }
		)
	end
	table.sort(points, function(a, b)
		return a.x == b.x and (a.y == b.y and a.id < b.id or a.y < b.y) or a.x < b.x
	end)
	local function turn(a: HullPoint, b: HullPoint, c: HullPoint): number
		return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
	end
	local ring: { HullPoint } = {}
	for _, p in points do
		while #ring >= 2 and turn(ring[#ring - 1], ring[#ring], p) <= epsilon * epsilon do
			table.remove(ring)
		end
		table.insert(ring, p)
	end
	local lower = #ring
	for i = #points - 1, 1, -1 do
		local p = points[i]
		while #ring > lower and turn(ring[#ring - 1], ring[#ring], p) <= epsilon * epsilon do
			table.remove(ring)
		end
		table.insert(ring, p)
	end
	table.remove(ring)
	local result: { number } = {}
	for _, p in ring do
		table.insert(result, p.id)
	end
	assert(#result >= 3, "Degenerate planar face")
	return result
end
function C.fromMesh(mesh: Mesh, options: ShapeOptions?): Shape
	local report = mesh:validate()
	assert(report.closed, "Convex shape requires a closed consistently wound manifold")
	local lo, hi = mesh:bounds()
	local reach = math.max(
		math.abs(lo.X),
		math.abs(lo.Y),
		math.abs(lo.Z),
		math.abs(hi.X),
		math.abs(hi.Y),
		math.abs(hi.Z)
	)
	local epsilon = optionsFor(options, (hi - lo).Magnitude, reach)
	local origin = (lo + hi) * 0.5
	local signedVolume = 0
	for _, triangle in mesh:triangles() do
		local a, b, c =
			mesh.vertices[triangle[1]] - origin,
			mesh.vertices[triangle[2]] - origin,
			mesh.vertices[triangle[3]] - origin
		signedVolume += a:Dot(b:Cross(c)) / 6
	end
	local sign = signedVolume >= 0 and 1 or -1
	local vertices: { Vector3 }, map: { [number]: number } = {}, {}
	for _, id in U.keys(mesh.vertices) do
		map[id] = #vertices + 1
		table.insert(vertices, mesh.vertices[id])
	end
	-- Planes are measured in double precision about the bounds centre (Vector3 math is single
	-- precision). A face joins a group whose plane all its corners lie on: comparing unit normals alone
	-- split oblique planes, whose normals differ in the last bits.
	local groups: { PlaneGroup } = {}
	for _, fid in U.keys(mesh.faces) do
		local f = mesh.faces[fid]
		local normal = mesh:faceNormal(fid) * sign
		local plane = along(normal, mesh.vertices[f.vertices[1]], origin)
		for _, p in vertices do
			assert(
				along(normal, p, origin) - plane <= epsilon,
				"Mesh is concave or contains an interior face"
			)
		end
		for _, id in f.vertices do
			assert(
				math.abs(along(normal, mesh.vertices[id], origin) - plane) <= epsilon,
				"Faces must be planar"
			)
		end
		local group: PlaneGroup?
		for _, candidate in groups do
			if normal:Dot(candidate.normal) > 1 - 1e-6 then
				local coplanar = true
				for _, id in f.vertices do
					if
						math.abs(along(candidate.normal, mesh.vertices[id], origin) - candidate.plane)
						> epsilon
					then
						coplanar = false
						break
					end
				end
				if coplanar then
					group = candidate
					break
				end
			end
		end
		if not group then
			group = { normal = normal, plane = plane, ids = {} }
			table.insert(groups, group :: any) -- analyzer keeps the `not group` nil refinement
		end
		for _, id in f.vertices do
			(group :: PlaneGroup).ids[map[id]] = true
		end
	end
	local faces: { ConvexFace }, edgeMap: { [string]: boolean }, edges: { ConvexEdge } = {}, {}, {}
	for _, g in groups do
		local ids = polygonHull(U.keys(g.ids), vertices, g.normal, epsilon, origin)
		local plane = g.plane + g.normal.X * origin.X + g.normal.Y * origin.Y + g.normal.Z * origin.Z
		table.insert(faces, { vertices = ids, normal = g.normal, plane = plane })
		for i, a in ids do
			local b = ids[i % #ids + 1]
			local key = U.edge(a, b)
			if not edgeMap[key] then
				edgeMap[key] = true
				table.insert(edges, { a = a, b = b, direction = (vertices[b] - vertices[a]).Unit })
			end
		end
	end
	local shape: Shape =
		{ vertices = vertices, faces = faces, edges = edges, tolerance = epsilon, lower = lo, upper = hi }
	local volume = C.massProperties(shape, 1).volume
	assert(volume > epsilon ^ 3, "Shape must enclose positive volume")
	return shape
end
function C.box(size: Vector3): Shape
	return C.fromMesh(Primitives.box(size))
end
function C.toMesh(shape: Shape): Mesh
	local mesh = Mesh.new()
	for _, p in shape.vertices do
		mesh:addVertex(p)
	end
	for _, f in shape.faces do
		mesh:addFace(f.vertices)
	end
	mesh:removeUnused()
	return mesh:recalculateNormals(0)
end
-- Hull of a point set (Quickhull). Interior points are discarded and points closer than `tolerance`
-- to an earlier one merge. Which faces a new point sees is decided by exact orientation signs
-- (Predicates.orient3D), so each step replaces a connected disk of faces by a cone and the triangles
-- stay a closed convex manifold. Then triangles whose corners lie within `tolerance` of one plane
-- merge into a convex polygon (so points that close to a face are not corners), and vertices left
-- between two collinear edges are dropped. Distances are double precision about the bounds centre:
-- Vector3 math is single precision, and its rounding put the nearly coplanar points of a tilted ring
-- on both sides of a face, which folded the surface.
type HullTriangle = {
	a: number,
	b: number,
	c: number,
	nx: number,
	ny: number,
	nz: number,
	d: number,
	area: number,
	alive: boolean,
	conflicts: { number },
}
function C.hull(points: { Vector3 }, options: HullOptions?): Shape
	local options: HullOptions = options or {}
	assert(
		#points >= 4 and #points <= (options.maxPoints or 512),
		"Hull point budget exceeded or fewer than four points"
	)
	local lo, hi =
		Vector3.new(math.huge, math.huge, math.huge), Vector3.new(-math.huge, -math.huge, -math.huge)
	local reach = 0
	for _, p in points do
		assert(U.vector(p), "Hull points must be finite")
		lo = lo:Min(p)
		hi = hi:Max(p)
		reach = math.max(reach, math.abs(p.X), math.abs(p.Y), math.abs(p.Z))
	end
	local epsilon = optionsFor(options, (hi - lo).Magnitude, reach)
	local vertices: { Vector3 } = {}
	for _, p in points do
		local duplicate = false
		for _, q in vertices do
			if (p - q).Magnitude <= epsilon then
				duplicate = true
				break
			end
		end
		if not duplicate then
			table.insert(vertices, p)
		end
	end
	assert(#vertices >= 4, "Hull points are degenerate")
	local n = #vertices
	local cx, cy, cz = (lo.X + hi.X) * 0.5, (lo.Y + hi.Y) * 0.5, (lo.Z + hi.Z) * 0.5
	local X: { number }, Y: { number }, Z: { number } = {}, {}, {}
	for i, p in vertices do
		X[i], Y[i], Z[i] = p.X - cx, p.Y - cy, p.Z - cz
	end
	-- The simplex: the farthest pair of axis-extreme points, the point farthest from their line, then
	-- the point farthest from that plane.
	local extremes: { number } = {}
	for _, coordinate in { X, Y, Z } do
		local low, high = 1, 1
		for i = 2, n do
			if coordinate[i] < coordinate[low] then
				low = i
			end
			if coordinate[i] > coordinate[high] then
				high = i
			end
		end
		table.insert(extremes, low)
		table.insert(extremes, high)
	end
	local a, b, best = 1, 1, -1
	for _, i in extremes do
		for _, j in extremes do
			local d2 = (X[i] - X[j]) ^ 2 + (Y[i] - Y[j]) ^ 2 + (Z[i] - Z[j]) ^ 2
			if d2 > best then
				a, b, best = i, j, d2
			end
		end
	end
	assert(math.sqrt(best) > epsilon, "Hull points coincide")
	local length = math.sqrt(best)
	local ux, uy, uz = (X[b] - X[a]) / length, (Y[b] - Y[a]) / length, (Z[b] - Z[a]) / length
	local c: number?, d: number? = nil, nil
	best = 0
	for i = 1, n do
		local wx, wy, wz = X[i] - X[a], Y[i] - Y[a], Z[i] - Z[a]
		local qx, qy, qz = wy * uz - wz * uy, wz * ux - wx * uz, wx * uy - wy * ux
		local distance = math.sqrt(qx * qx + qy * qy + qz * qz)
		if distance > best then
			c, best = i, distance
		end
	end
	assert(c and best > epsilon, "Hull points are collinear")
	local c = c :: number
	local vx, vy, vz = X[c] - X[a], Y[c] - Y[a], Z[c] - Z[a]
	local px, py, pz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
	local pl = math.sqrt(px * px + py * py + pz * pz)
	px, py, pz = px / pl, py / pl, pz / pl
	best = 0
	for i = 1, n do
		local distance = math.abs(px * (X[i] - X[a]) + py * (Y[i] - Y[a]) + pz * (Z[i] - Z[a]))
		if distance > best then
			d, best = i, distance
		end
	end
	assert(d and best > epsilon, "Hull points are coplanar")
	local d = d :: number
	local faces: { HullTriangle } = {}
	-- directed half-edge u -> v to the face that owns it
	local owner: { [number]: number } = {}
	local stride = n + 1
	local live, maxFaces = 0, options.maxFaces or 4096
	local function plane(i: number, j: number, k: number): (number, number, number, number, number)
		local ax, ay, az = X[j] - X[i], Y[j] - Y[i], Z[j] - Z[i]
		local bx, by, bz = X[k] - X[i], Y[k] - Y[i], Z[k] - Z[i]
		local fx, fy, fz = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
		local area = math.sqrt(fx * fx + fy * fy + fz * fz)
		if area <= 0 then
			return 0, 0, 0, 0, 0
		end
		fx, fy, fz = fx / area, fy / area, fz / area
		return fx,
			fy,
			fz,
			(fx * (X[i] + X[j] + X[k]) + fy * (Y[i] + Y[j] + Y[k]) + fz * (Z[i] + Z[j] + Z[k])) / 3,
			area
	end
	local function addFace(i: number, j: number, k: number): number
		local nx, ny, nz, offset, area = plane(i, j, k)
		table.insert(faces, {
			a = i,
			b = j,
			c = k,
			nx = nx,
			ny = ny,
			nz = nz,
			d = offset,
			area = area,
			alive = true,
			conflicts = {},
		})
		local id = #faces
		owner[i * stride + j], owner[j * stride + k], owner[k * stride + i] = id, id, id
		live += 1
		assert(live <= maxFaces, "Hull face budget exceeded")
		return id
	end
	local function above(f: HullTriangle, i: number): number
		return f.nx * X[i] + f.ny * Y[i] + f.nz * Z[i] - f.d
	end
	-- Whether point i is strictly above face f: the rounded distance decides when it is clearly more
	-- than epsilon either way, the exact sign otherwise.
	local function sees(f: HullTriangle, i: number): boolean
		local h = above(f, i)
		if h > epsilon then
			return true
		elseif h < -epsilon then
			return false
		end
		return (Predicates.orient3D(vertices[f.a], vertices[f.b], vertices[f.c], vertices[i])) > 0
	end
	-- the simplex's faces, each turned away from the fourth point
	for _, t in { { a, b, c, d }, { a, b, d, c }, { a, c, d, b }, { b, c, d, a } } do
		if Predicates.orient3D(vertices[t[1]], vertices[t[2]], vertices[t[3]], vertices[t[4]]) > 0 then
			addFace(t[1], t[3], t[2])
		else
			addFace(t[1], t[2], t[3])
		end
	end
	-- A point joins the conflict list of the face it is farthest above, among the faces it sees;
	-- seeing none, it is inside and dropped. (Dropping points within epsilon of every face plane lost
	-- points far outside a flat tetrahedron's knife edges.) With `everywhere`, a point no candidate
	-- takes is tried on every face: a face the last step kept can be the one it is above.
	local function assign(i: number, candidates: { number }, everywhere: boolean?)
		local chosen: number?, distance = nil, -math.huge
		for _, id in candidates do
			local f = faces[id]
			if f.alive and sees(f, i) and above(f, i) > distance then
				chosen, distance = id, above(f, i)
			end
		end
		if not chosen and everywhere then
			for id, f in faces do
				if f.alive and sees(f, i) and above(f, i) > distance then
					chosen, distance = id, above(f, i)
				end
			end
		end
		if chosen then
			table.insert(faces[chosen].conflicts, i)
		end
	end
	local simplex = { [a] = true, [b] = true, [c] = true, [d] = true }
	for i = 1, n do
		if not simplex[i] then
			assign(i, { 1, 2, 3, 4 })
		end
	end
	local deferred: { number } = {}
	local function edgesOf(f: HullTriangle): { { number } }
		return { { f.a, f.b }, { f.b, f.c }, { f.c, f.a } }
	end
	-- The faces the eye point sees, grown from its own face; then any face they enclose (exact signs
	-- make none: the fill is a safeguard). Returns the horizon as one loop of vertices, or nil when it
	-- is not a single loop.
	local function horizon(start: number, eye: number): ({ number }?, { number })
		local visible, order = { [start] = true }, { start }
		local cursor = 1
		while cursor <= #order do
			for _, e in edgesOf(faces[order[cursor]]) do
				local g = owner[e[2] * stride + e[1]]
				if not visible[g] and sees(faces[g], eye) then
					visible[g] = true
					table.insert(order, g)
				end
			end
			cursor += 1
		end
		-- a face surrounded by visible ones (only near-coplanar rounding makes one) is removed with them
		local far, lowest = nil :: number?, math.huge
		for id, f in faces do
			if f.alive and not visible[id] then
				local h = above(f, eye)
				if h < lowest then
					far, lowest = id, h
				end
			end
		end
		if not far then
			return nil, order
		end
		local outside = { [far] = true }
		local queue = { far }
		cursor = 1
		while cursor <= #queue do
			for _, e in edgesOf(faces[queue[cursor]]) do
				local g = owner[e[2] * stride + e[1]]
				if not visible[g] and not outside[g] then
					outside[g] = true
					table.insert(queue, g)
				end
			end
			cursor += 1
		end
		for id, f in faces do
			if f.alive and not visible[id] and not outside[id] then
				visible[id] = true
				table.insert(order, id)
			end
		end
		local nextOf: { [number]: number }, count, first = {}, 0, math.huge
		for _, id in order do
			for _, e in edgesOf(faces[id]) do
				if not visible[owner[e[2] * stride + e[1]]] then
					if nextOf[e[1]] then
						return nil, order
					end
					nextOf[e[1]] = e[2]
					count += 1
					first = math.min(first, e[1])
				end
			end
		end
		local loop, u = {}, first
		repeat
			table.insert(loop, u)
			u = nextOf[u]
		until u == nil or u == first or #loop > count
		if u ~= first or #loop ~= count then
			return nil, order
		end
		return loop, order
	end
	local function grow()
		while true do
			local eyeFace: number?, eye: number?, farthest = nil, nil, -math.huge
			for id, f in faces do
				if f.alive then
					for _, i in f.conflicts do
						local h = above(f, i)
						if h > farthest then
							eyeFace, eye, farthest = id, i, h
						end
					end
				end
			end
			if not eyeFace or not eye then
				return
			end
			local loop, order = horizon(eyeFace, eye)
			local valid = loop ~= nil
			if loop then
				for k, u in loop do
					local _, _, _, _, area = plane(u, loop[k % #loop + 1], eye)
					valid = valid and area > 0
				end
			end
			if not valid or not loop then
				local list = faces[eyeFace].conflicts
				table.remove(list, table.find(list, eye) :: number)
				table.insert(deferred, eye)
				continue
			end
			local orphans: { number } = {}
			for _, id in order do
				local f = faces[id]
				f.alive = false
				live -= 1
				for _, e in edgesOf(f) do
					if owner[e[1] * stride + e[2]] == id then
						owner[e[1] * stride + e[2]] = nil
					end
				end
				for _, i in f.conflicts do
					if i ~= eye then
						table.insert(orphans, i)
					end
				end
				f.conflicts = {}
			end
			local created: { number } = {}
			for k, u in loop do
				table.insert(created, addFace(u, loop[k % #loop + 1], eye))
			end
			for _, i in orphans do
				assign(i, created, true)
			end
		end
	end
	grow()
	if #deferred > 0 then
		-- points set aside when their horizon was not a single loop: retry once against the final surface
		local retry = deferred
		deferred = {}
		local alive: { number } = {}
		for id, f in faces do
			if f.alive then
				table.insert(alive, id)
			end
		end
		for _, i in retry do
			assign(i, alive)
		end
		grow()
		for _, i in deferred do
			for _, f in faces do
				assert(
					not f.alive or above(f, i) <= epsilon,
					"Hull construction is numerically degenerate; pass a larger tolerance"
				)
			end
		end
	end
	-- Merge coplanar triangles: grow each group from the largest unassigned triangle over neighbours
	-- whose corners all lie within epsilon of the seed's plane.
	local alive: { number } = {}
	for id, f in faces do
		if f.alive then
			table.insert(alive, id)
		end
	end
	table.sort(alive, function(i, j)
		return faces[i].area > faces[j].area or faces[i].area == faces[j].area and i < j
	end)
	local groupOf: { [number]: number }, groups: { { number } } = {}, {}
	for _, s in alive do
		if groupOf[s] then
			continue
		end
		local seed = faces[s]
		local function onSeed(i: number): boolean
			return math.abs(above(seed, i)) <= epsilon
		end
		local members = { s }
		table.insert(groups, members)
		groupOf[s] = #groups
		local cursor = 1
		while cursor <= #members do
			for _, e in edgesOf(faces[members[cursor]]) do
				local g = owner[e[2] * stride + e[1]]
				local f = faces[g]
				if
					not groupOf[g]
					and f.nx * seed.nx + f.ny * seed.ny + f.nz * seed.nz > 0
					and onSeed(f.a)
					and onSeed(f.b)
					and onSeed(f.c)
				then
					groupOf[g] = #groups
					table.insert(members, g)
				end
			end
			cursor += 1
		end
	end
	-- Each group's boundary, walked from its lowest vertex; a group whose boundary is not one simple
	-- loop falls back to its triangles.
	local polygons: { { number } } = {}
	for gid, members in groups do
		local nextOf: { [number]: number }, count, first, simple = {}, 0, math.huge, true
		for _, id in members do
			for _, e in edgesOf(faces[id]) do
				if groupOf[owner[e[2] * stride + e[1]]] ~= gid then
					simple = simple and nextOf[e[1]] == nil
					nextOf[e[1]] = e[2]
					count += 1
					first = math.min(first, e[1])
				end
			end
		end
		local loop: { number } = {}
		if simple then
			local u = first
			repeat
				table.insert(loop, u)
				u = nextOf[u]
			until u == nil or u == first or #loop > count
			simple = u == first and #loop == count
		end
		if simple then
			table.insert(polygons, loop)
		else
			for _, id in members do
				local f = faces[id]
				table.insert(polygons, { f.a, f.b, f.c })
			end
		end
	end
	-- A vertex on exactly two polygons sits between two collinear edges of both: drop it.
	local incidence: { [number]: number } = {}
	for _, loop in polygons do
		for _, v in loop do
			incidence[v] = (incidence[v] or 0) + 1
		end
	end
	for v = 1, n do
		if incidence[v] == 2 then
			local holders = {}
			for _, loop in polygons do
				if table.find(loop, v) then
					table.insert(holders, loop)
				end
			end
			if #holders[1] > 3 and #holders[2] > 3 then
				for _, loop in holders do
					table.remove(loop, table.find(loop, v) :: number)
				end
			end
		end
	end
	local index: { [number]: number }, shapeVertices: { Vector3 } = {}, {}
	local used: { [number]: boolean } = {}
	for _, loop in polygons do
		for _, v in loop do
			used[v] = true
		end
	end
	for i = 1, n do
		if used[i] then
			table.insert(shapeVertices, vertices[i])
			index[i] = #shapeVertices
		end
	end
	local shapeFaces: { ConvexFace }, edges: { ConvexEdge }, directed: { [string]: number } = {}, {}, {}
	for _, loop in polygons do
		-- Newell's normal; the plane passes through the polygon's highest corner
		local nx, ny, nz = 0, 0, 0
		for k, i in loop do
			local j = loop[k % #loop + 1]
			nx += (Y[i] - Y[j]) * (Z[i] + Z[j])
			ny += (Z[i] - Z[j]) * (X[i] + X[j])
			nz += (X[i] - X[j]) * (Y[i] + Y[j])
		end
		local scale = math.sqrt(nx * nx + ny * ny + nz * nz)
		assert(scale > 0, "Hull construction produced a degenerate face")
		nx, ny, nz = nx / scale, ny / scale, nz / scale
		local offset, ids = -math.huge, {}
		for _, i in loop do
			offset = math.max(offset, nx * X[i] + ny * Y[i] + nz * Z[i])
			table.insert(ids, index[i])
		end
		table.insert(shapeFaces, {
			vertices = ids,
			normal = Vector3.new(nx, ny, nz),
			plane = offset + nx * cx + ny * cy + nz * cz,
		})
		for k, i in ids do
			local j = ids[k % #ids + 1]
			local key = i .. ">" .. j
			assert(not directed[key], "Hull construction produced inconsistent faces")
			directed[key] = 1
			if i < j then
				table.insert(edges, {
					a = i,
					b = j,
					direction = (shapeVertices[j] - shapeVertices[i]).Unit,
				})
			end
		end
	end
	for key in directed do
		local i, j = string.match(key, "^(%d+)>(%d+)$")
		assert(directed[(j :: string) .. ">" .. (i :: string)], "Hull construction produced an open surface")
	end
	local lower, upper =
		Vector3.new(math.huge, math.huge, math.huge), Vector3.new(-math.huge, -math.huge, -math.huge)
	for _, p in shapeVertices do
		lower = lower:Min(p)
		upper = upper:Max(p)
	end
	local shape: Shape = {
		vertices = shapeVertices,
		faces = shapeFaces,
		edges = edges,
		tolerance = epsilon,
		lower = lower,
		upper = upper,
	}
	assert(C.massProperties(shape, 1).volume > epsilon ^ 3, "Shape must enclose positive volume")
	return shape
end
function C.support(shape: Shape, direction: Vector3, frame: CFrame?): (Vector3, number)
	assert(U.vector(direction) and direction.Magnitude > 0)
	local frame: CFrame = frame or CFrame.identity
	local localDirection = frame:VectorToObjectSpace(direction)
	local best, id: number? = -math.huge, nil
	for i, p in shape.vertices do
		local projection = p:Dot(localDirection)
		if projection > best then
			best, id = projection, i
		end
	end
	return frame:PointToWorldSpace(shape.vertices[id :: number]), id :: number
end
function C.bounds(shape: Shape, frame: CFrame?): (Vector3, Vector3)
	local frame: CFrame = frame or CFrame.identity
	local lo, hi =
		Vector3.new(math.huge, math.huge, math.huge), Vector3.new(-math.huge, -math.huge, -math.huge)
	for _, p in shape.vertices do
		local q = frame:PointToWorldSpace(p)
		lo = lo:Min(q)
		hi = hi:Max(q)
	end
	return lo, hi
end
function C.tensorMultiply(t: Tensor, v: Vector3): Vector3
	return Vector3.new(
		t.xx * v.X + t.xy * v.Y + t.xz * v.Z,
		t.xy * v.X + t.yy * v.Y + t.yz * v.Z,
		t.xz * v.X + t.yz * v.Y + t.zz * v.Z
	)
end
function C.tensorInverse(t: Tensor): Tensor
	for _, key in { "xx", "yy", "zz", "xy", "xz", "yz" } do
		assert(U.finite((t :: any)[key]), "Inertia must be finite")
	end
	assert(t.xx > 0 and t.xx * t.yy - t.xy * t.xy > 0, "Inertia tensor is not positive definite")
	local a, b, c = t.yy * t.zz - t.yz * t.yz, t.xz * t.yz - t.xy * t.zz, t.xy * t.yz - t.xz * t.yy
	local determinant = t.xx * a + t.xy * b + t.xz * c
	assert(determinant > 0 and U.finite(determinant), "Inertia tensor is not positive definite")
	return {
		xx = a / determinant,
		xy = b / determinant,
		xz = c / determinant,
		yy = (t.xx * t.zz - t.xz * t.xz) / determinant,
		yz = (t.xy * t.xz - t.xx * t.yz) / determinant,
		zz = (t.xx * t.yy - t.xy * t.xy) / determinant,
	}
end
function C.massProperties(shape: Shape, mass: number): MassProperties
	assert(mass >= 0 and U.finite(mass), "Finite nonnegative mass required")
	local volume, first = 0, Vector3.zero
	local q: { [string]: number } = { xx = 0, yy = 0, zz = 0, xy = 0, xz = 0, yz = 0 }
	-- Shift the tetrahedron origin near the shape to reduce cancellation after authoring translations.
	local origin = (shape.lower + shape.upper) * 0.5
	for _, f in shape.faces do
		local a = shape.vertices[f.vertices[1]] - origin
		for i = 2, #f.vertices - 1 do
			local b, c = shape.vertices[f.vertices[i]] - origin, shape.vertices[f.vertices[i + 1]] - origin
			local v = a:Dot(b:Cross(c)) / 6
			volume += v
			first += (a + b + c) * (v / 4)
			for _, pair in
				{
					{ "xx", "X", "X" },
					{ "yy", "Y", "Y" },
					{ "zz", "Z", "Z" },
					{ "xy", "X", "Y" },
					{ "xz", "X", "Z" },
					{ "yz", "Y", "Z" },
				}
			do
				local x, y = pair[2], pair[3]
				-- Vector3 components are read by axis name.
				local av: any, bv: any, cv: any = a, b, c
				q[pair[1]] += v / 20 * ((av[x] + bv[x] + cv[x]) * (av[y] + bv[y] + cv[y]) + av[x] * av[y] + bv[x] * bv[y] + cv[x] * cv[y])
			end
		end
	end
	assert(volume > 0, "Positive volume required")
	local center = first / volume
	local density = mass / volume
	local t: Tensor = {
		xx = (q.yy + q.zz) * density - mass * (center.Y ^ 2 + center.Z ^ 2),
		yy = (q.xx + q.zz) * density - mass * (center.X ^ 2 + center.Z ^ 2),
		zz = (q.xx + q.yy) * density - mass * (center.X ^ 2 + center.Y ^ 2),
		xy = -q.xy * density + mass * center.X * center.Y,
		xz = -q.xz * density + mass * center.X * center.Z,
		yz = -q.yz * density + mass * center.Y * center.Z,
	}
	return {
		volume = volume,
		mass = mass,
		center = center + origin,
		inertia = t,
		inverseInertia = mass > 0 and C.tensorInverse(t) or table.clone(t),
	}
end
local function transformed(shape: Shape, frame: CFrame): WorldShape
	local result: WorldShape = { vertices = {}, faces = {}, edges = {} }
	for i, p in shape.vertices do
		result.vertices[i] = frame:PointToWorldSpace(p)
	end
	for i, f in shape.faces do
		result.faces[i] = { vertices = f.vertices, normal = frame:VectorToWorldSpace(f.normal).Unit }
	end
	for i, e in shape.edges do
		result.edges[i] = { a = e.a, b = e.b, direction = frame:VectorToWorldSpace(e.direction).Unit }
	end
	return result
end
local function interval(vertices: { Vector3 }, axis: Vector3): (number, number)
	local lo, hi = math.huge, -math.huge
	for _, p in vertices do
		local v = p:Dot(axis)
		lo, hi = math.min(lo, v), math.max(hi, v)
	end
	return lo, hi
end
local function closestSegments(a: Vector3, b: Vector3, c: Vector3, d: Vector3): (Vector3, Vector3)
	local u, v, w = b - a, d - c, a - c
	local aa, bb, cc, dd, ee = u:Dot(u), u:Dot(v), v:Dot(v), u:Dot(w), v:Dot(w)
	local determinant = aa * cc - bb * bb
	local s = determinant > 1e-15 and math.clamp((bb * ee - cc * dd) / determinant, 0, 1) or 0
	local t = (bb * s + ee) / cc
	if t < 0 then
		t = 0
		s = math.clamp(-dd / aa, 0, 1)
	elseif t > 1 then
		t = 1
		s = math.clamp((bb - dd) / aa, 0, 1)
	end
	return a + u * s, c + v * t
end
local function clipped(polygon: { Vector3 }, origin: Vector3, normal: Vector3, epsilon: number): { Vector3 }
	local out: { Vector3 } = {}
	if #polygon == 0 then
		return out
	end
	local a = polygon[#polygon]
	local da = normal:Dot(a - origin)
	for _, b in polygon do
		local db = normal:Dot(b - origin)
		if (da <= epsilon) ~= (db <= epsilon) then
			local t = (epsilon - da) / (db - da)
			table.insert(out, a + (b - a) * t)
		end
		if db <= epsilon then
			table.insert(out, b)
		end
		a, da = b, db
	end
	return out
end
local function reduceContacts(contacts: { ContactPoint }, maximum: number): { ContactPoint }
	if #contacts <= maximum then
		return contacts
	end
	local selected: { ContactPoint }, used: { [number]: boolean } = {}, {}
	for step = 1, maximum do
		local best: number?, score = nil, -math.huge
		for i, contact in contacts do
			if used[i] then
				continue
			end
			local value = contact.penetration
			if step > 1 then
				value = math.huge
				for _, chosen in selected do
					value = math.min(value, (chosen.position - contact.position).Magnitude ^ 2)
				end
			end
			if value > score then
				best, score = i, value
			end
		end
		used[best :: number] = true
		table.insert(selected, contacts[best :: number])
	end
	return selected
end
function C.contact(
	shapeA: Shape,
	frameA: CFrame?,
	shapeB: Shape,
	frameB: CFrame?,
	options: ContactOptions?
): Contact
	local options: ContactOptions = options or {}
	local epsilon = options.tolerance or math.max(shapeA.tolerance, shapeB.tolerance)
	assert(epsilon > 0 and U.finite(epsilon))
	local maxAxes = U.integer(options.maxAxes or 100000, 1)
	local maxContacts = U.integer(options.maxContacts or 4, 1)
	local parallelTolerance = options.parallelTolerance or 1e-6
	assert(
		U.finite(parallelTolerance) and parallelTolerance > 0 and parallelTolerance < 1,
		"Parallel tolerance must be in (0,1)"
	)
	local a, b =
		transformed(shapeA, frameA or CFrame.identity), transformed(shapeB, frameB or CFrame.identity)
	-- normal and feature are always set by the first passing axis test before use.
	local depth: number, normal: Vector3, feature: Feature, count: number =
		math.huge, nil :: any, nil :: any, 0
	local separated: SeparatedContact = nil :: any
	local function axisTest(axis: Vector3, info: Feature): boolean
		if axis.Magnitude < parallelTolerance then
			return true
		end
		count += 1
		assert(count <= maxAxes, "SAT axis budget exceeded")
		axis = axis.Unit
		local amin, amax = interval(a.vertices, axis)
		local bmin, bmax = interval(b.vertices, axis)
		local positive, negative = amax - bmin, bmax - amin
		if positive < -epsilon or negative < -epsilon then
			separated = {
				overlap = false,
				normal = positive < negative and axis or -axis,
				separation = -math.min(positive, negative),
				axisCount = count,
			}
			return false
		end
		local distance = math.min(positive, negative)
		if distance < depth - epsilon * 0.1 then
			depth, normal, feature = distance, positive <= negative and axis or -axis, info
		end
		return true
	end
	for _, f in a.faces do
		if not axisTest(f.normal, { kind = "face", owner = "a" }) then
			return separated
		end
	end
	for _, f in b.faces do
		if not axisTest(f.normal, { kind = "face", owner = "b" }) then
			return separated
		end
	end
	local function directions(edges: { ConvexEdge }): { Vector3 }
		local out: { Vector3 } = {}
		for _, edge in edges do
			local duplicate = false
			for _, d in out do
				if d:Cross(edge.direction).Magnitude < 1e-6 then
					duplicate = true
					break
				end
			end
			if not duplicate then
				table.insert(out, edge.direction)
			end
		end
		return out
	end
	for _, da in directions(a.edges) do
		for _, db in directions(b.edges) do
			if not axisTest(da:Cross(db), { kind = "edge", directionA = da, directionB = db }) then
				return separated
			end
		end
	end
	local contacts: { ContactPoint } = {}
	local function add(pa: Vector3, pb: Vector3, penetration: number)
		local p = (pa + pb) * 0.5
		for _, existing in contacts do
			if (p - existing.position).Magnitude <= epsilon * 2 then
				return
			end
		end
		table.insert(
			contacts,
			{ position = p, pointA = pa, pointB = pb, penetration = math.max(0, penetration) }
		)
	end
	if feature.kind == "edge" then
		local function supportEdge(shape: WorldShape, direction: Vector3, axis: Vector3): ConvexEdge
			local chosen: ConvexEdge?, best = nil, -math.huge
			for _, e in shape.edges do
				if e.direction:Cross(direction).Magnitude < 1e-5 then
					local score = axis:Dot(shape.vertices[e.a] + shape.vertices[e.b])
					if score > best then
						chosen, best = e, score
					end
				end
			end
			return chosen :: ConvexEdge
		end
		local ea, eb =
			supportEdge(a, feature.directionA :: Vector3, normal),
			supportEdge(b, feature.directionB :: Vector3, -normal)
		local pa, pb = closestSegments(a.vertices[ea.a], a.vertices[ea.b], b.vertices[eb.a], b.vertices[eb.b])
		add(pa, pb, depth)
	else
		local ref, inc, outward = a, b, normal
		if feature.owner == "b" then
			ref, inc, outward = b, a, -normal
		end
		local reference: { vertices: { number }, normal: Vector3 }, incident: { vertices: { number }, normal: Vector3 }, best =
			nil :: any, nil :: any, -math.huge
		for _, f in ref.faces do
			local score = f.normal:Dot(outward)
			if score > best then
				reference, best = f, score
			end
		end
		best = math.huge
		for _, f in inc.faces do
			local score = f.normal:Dot(outward)
			if score < best then
				incident, best = f, score
			end
		end
		local polygon: { Vector3 } = {}
		for _, id in incident.vertices do
			table.insert(polygon, inc.vertices[id])
		end
		for i, id in reference.vertices do
			local p = ref.vertices[id]
			local q = ref.vertices[reference.vertices[i % #reference.vertices + 1]]
			polygon = clipped(polygon, p, (q - p):Cross(outward).Unit, epsilon)
		end
		local plane = ref.vertices[reference.vertices[1]]:Dot(outward)
		for _, p in polygon do
			local distance = plane - p:Dot(outward)
			if distance >= -epsilon then
				local q = p + outward * distance
				if feature.owner == "a" then
					add(q, p, distance)
				else
					add(p, q, distance)
				end
			end
		end
	end
	assert(
		#contacts > 0,
		"SAT overlap found but no manifold; reduce tolerance or inspect near-degenerate geometry"
	)
	return {
		overlap = true,
		normal = normal,
		penetration = math.max(0, depth),
		contacts = reduceContacts(contacts, maxContacts),
		feature = feature.kind,
		axisCount = count,
	}
end
return C
