-- FastDecimate: quadric edge collapse that keeps closed meshes closed and manifold, holds open
-- borders in place, never flips a face, and names the input vertex each output vertex survives from.
-- Expected values are topological (Euler characteristic), analytic (a flat sheet's area) or bounds.
local harness = require(script.Parent.TestHarness)
return function(E)
	local report, test = harness()
	local FD = E.FastDecimate
	local function count(t)
		local n = 0
		for _ in t do
			n += 1
		end
		return n
	end
	local function edges(mesh)
		local set = {}
		for _, f in mesh.faces do
			for i, a in f.vertices do
				local b = f.vertices[i % #f.vertices + 1]
				set[math.min(a, b) .. ":" .. math.max(a, b)] = true
			end
		end
		return count(set)
	end
	local function closedManifold(mesh)
		local v = mesh:validate()
		assert(v.closed and v.nonmanifoldEdges == 0 and v.nonmanifoldVertices == 0, "closed manifold")
		assert(v.windingErrors == 0 and v.degenerateFaces == 0, "consistent winding, no degenerate faces")
	end
	test("FastDecimate reaches its target on closed meshes and keeps their topology", function()
		for _, spec in
			{
				{ E.Topology.triangulate(E.Primitives.sphere(2, 64, 32)), 500, 2 },
				{ E.Topology.triangulate(E.Primitives.torus(2, 0.6, 48, 24)), 400, 0 },
				{
					E.Topology.triangulate(
						E.Subdivision.catmullClark(E.Primitives.box(Vector3.new(4, 2, 3)), 3)
					),
					300,
					2,
				},
			}
		do
			local mesh, target, euler = spec[1], spec[2], spec[3]
			local out, source = FD(mesh, target)
			assert(count(out.faces) == target, "faces " .. count(out.faces))
			closedManifold(out)
			assert(count(out.vertices) - edges(out) + count(out.faces) == euler, "Euler characteristic kept")
			assert(math.abs(out:volume() - mesh:volume()) < 0.05 * mesh:volume(), "volume within 5%")
			-- each output vertex names the input vertex it survives from, and no two share one
			local seen = {}
			for id in out.vertices do
				local origin = source[id]
				assert(origin and mesh.vertices[origin] and not seen[origin], "source vertex")
				seen[origin] = true
			end
		end
	end)
	test("FastDecimate holds an open border and its corners in place", function()
		local grid = E.Topology.triangulate(E.Primitives.grid(30, 30, Vector2.new(10, 10)))
		local lo, hi = grid:bounds()
		local out = FD(grid, 200)
		assert(count(out.faces) <= 200 and count(out.faces) >= 190, "faces " .. count(out.faces))
		local v = out:validate()
		assert(
			v.nonmanifoldEdges == 0 and v.windingErrors == 0 and v.boundaryEdges > 0,
			"an open manifold sheet"
		)
		-- the sheet stays flat and inside its square, keeps its area and its four corners
		local area = 0
		for fid in out.faces do
			local _, a = out:faceNormal(fid)
			area += a
		end
		assert(math.abs(area - (hi.X - lo.X) * (hi.Z - lo.Z)) < 1e-3, "area " .. area)
		for _, p in out.vertices do
			assert(math.abs(p.Y - lo.Y) < 1e-5, "flat")
			assert(
				p.X >= lo.X - 1e-5 and p.X <= hi.X + 1e-5 and p.Z >= lo.Z - 1e-5 and p.Z <= hi.Z + 1e-5,
				"inside"
			)
		end
		for _, corner in
			{
				Vector3.new(lo.X, lo.Y, lo.Z),
				Vector3.new(hi.X, lo.Y, lo.Z),
				Vector3.new(lo.X, lo.Y, hi.Z),
				Vector3.new(hi.X, lo.Y, hi.Z),
			}
		do
			local found = false
			for _, p in out.vertices do
				found = found or (p - corner).Magnitude < 1e-5
			end
			assert(found, "corner " .. tostring(corner) .. " kept")
		end
	end)
	test("FastDecimate stops at maxError, keeps smooth surfaces outward and noisy ones closed", function()
		local sphere = E.Topology.triangulate(E.Primitives.sphere(2, 48, 24))
		local tight = FD(sphere, 10, { maxError = 1e-7 })
		assert(count(tight.faces) > 1000, "maxError stops early: " .. count(tight.faces))
		closedManifold(tight)
		-- on a smooth surface every face keeps facing outward
		local out = FD(sphere, 300)
		assert(count(out.faces) == 300)
		closedManifold(out)
		for fid, f in out.faces do
			local centre = Vector3.zero
			for _, vid in f.vertices do
				centre += out.vertices[vid] / #f.vertices
			end
			assert(out:faceNormal(fid):Dot(centre.Unit) > 0.9, "faces outward")
			-- positions only: corners carry recalculated normals and no UVs
			for _, c in f.corners do
				assert(c.normal and c.uv == nil, "corner data")
			end
		end
		-- on noisy input the result stays closed and consistently wound. (Each collapse may turn a
		-- triangle at most about 78 degrees, so a sliver can still end up folded against its neighbours.)
		local random = Random.new(3)
		local noisy = sphere:clone()
		for id, p in noisy.vertices do
			noisy.vertices[id] = p * (1 + random:NextNumber(-0.02, 0.02))
		end
		local rough = FD(noisy, 300)
		assert(count(rough.faces) == 300)
		closedManifold(rough)
		assert(math.abs(rough:volume() - noisy:volume()) < 0.02 * noisy:volume(), "volume within 2%")
	end)
	return report
end
