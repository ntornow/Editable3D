-- SDF: signed-distance primitives with owner bones, smooth unions, skin influences, shells, and
-- meshing a field into a clean closed mesh. Expected distances are analytic.
local harness = require(script.Parent.TestHarness)
return function(E)
	local report, test, rejects = harness()
	local S = E.SDF
	local function near(a, b, tolerance)
		assert(math.abs(a - b) <= (tolerance or 1e-5), tostring(a) .. " != " .. tostring(b))
	end
	local function count(t)
		local n = 0
		for _ in t do
			n += 1
		end
		return n
	end
	test("SDF primitives give exact distances and bounding spheres", function()
		-- a capsule (equal radii) and a round cone along +Y
		local capsule = S.cone(Vector3.zero, Vector3.new(0, 2, 0), 0.5, 0.5, { bone = "A" })
		near(S.eval(capsule, Vector3.new(1, 1, 0)), 0.5)
		near(S.eval(capsule, Vector3.new(0, 3, 0)), 0.5)
		near(S.eval(capsule, Vector3.new(0, 1, 0)), -0.5)
		local cone = S.cone(Vector3.zero, Vector3.new(0, 3, 0), 1, 0.5, { bone = "A" })
		near(S.eval(cone, Vector3.new(0, -2, 0)), 1)
		near(S.eval(cone, Vector3.new(0, 4, 0)), 0.5)
		assert(cone.kind == "cone" and cone.bone == "A", "props are kept")
		near((cone.center - Vector3.new(0, 1.5, 0)).Magnitude, 0)
		near(cone.radius, 2.5)
		-- an ellipsoid is exact on its surface and on its axes
		local ellipsoid = S.ellipsoid(Vector3.new(5, 0, 0), Vector3.new(1, 2, 3), { bone = "B" })
		near(S.eval(ellipsoid, Vector3.new(6, 0, 0)), 0)
		near(S.eval(ellipsoid, Vector3.new(5, 2, 0)), 0)
		near(S.eval(ellipsoid, Vector3.new(5, 0, 5)), 2, 1e-4)
		near(S.eval(ellipsoid, Vector3.new(5, 0, 0)), -1)
		near(ellipsoid.radius, 3)
		-- a rounded box in a turned frame
		local frame = CFrame.new(0, 0, 10) * CFrame.Angles(0, math.pi / 2, 0)
		local box = S.box(frame, Vector3.new(1, 1, 2), 0.2, { bone = "C" })
		near(S.eval(box, frame * Vector3.new(2, 0, 0)), 1, 1e-4)
		near(S.eval(box, frame * Vector3.new(0, 0, 3)), 1, 1e-4)
		near(S.eval(box, frame.Position), -1, 1e-4)
		-- the rounded corner: distance from the corner sphere's centre minus its radius
		local corner = frame * (Vector3.new(0.8, 0.8, 1.8) + Vector3.new(1, 1, 1).Unit)
		near(S.eval(box, corner), 0.8, 1e-4)
		near(box.radius, Vector3.new(1, 1, 2).Magnitude)
		-- the cone and box bounds are true lower bounds (SDF.field skips primitives by them)
		local random = Random.new(9)
		for _ = 1, 2000 do
			local p =
				Vector3.new(random:NextNumber(-6, 6), random:NextNumber(-6, 6), random:NextNumber(4, 16))
			for _, prim in { cone, box } do
				assert(S.eval(prim, p) >= (p - prim.center).Magnitude - prim.radius - 1e-4, "bounding sphere")
			end
		end
	end)
	test("smooth min, smooth subtraction and smoothstep", function()
		near(S.smin(0, 0, 1), -0.25)
		near(S.smin(0, 2, 1), 0)
		near(S.smin(0.3, -0.2, 0), -0.2)
		near(S.smin(1, 1.5, 1), 1 - 0.25 * 0.25)
		-- subtracting a far-away d2 leaves d1; deep inside d2 the result is -d2
		near(S.smoothSub(0.4, 5, 0.2), 0.4)
		near(S.smoothSub(-1, -3, 0.2), 3)
		near(S.smoothstep(0.25, 0, 1), 0.15625)
		near(S.smoothstep(-1, 0, 1), 0)
		near(S.smoothstep(2, 0, 1), 1)
	end)
	test("SDF.field is the smooth union of its primitives near their surfaces", function()
		local prims = {
			S.ellipsoid(Vector3.zero, Vector3.new(1, 1.4, 0.9), { bone = "Torso", k = 0.2 }),
			S.cone(Vector3.new(0, 1.3, 0), Vector3.new(0, 2.1, 0), 0.35, 0.3, { bone = "Neck" }),
			S.ellipsoid(Vector3.new(0, 2.6, 0), Vector3.new(0.6, 0.7, 0.6), { bone = "Head" }),
			S.box(CFrame.new(0, -1.5, 0), Vector3.new(0.7, 0.3, 0.5), 0.1, { bone = "Hips" }),
		}
		local field = S.field(prims, 0.15)
		-- field sorts the list by radius, largest first, and folds smin in that order
		for i = 2, #prims do
			assert(prims[i - 1].radius >= prims[i].radius, "sorted by radius")
		end
		local function union(p)
			local d = math.huge
			for _, prim in prims do
				local di = S.eval(prim, p)
				d = if d == math.huge then di else S.smin(d, di, prim.k or 0.15)
			end
			return d
		end
		local random, checked = Random.new(12), 0
		for _ = 1, 20000 do
			local p =
				Vector3.new(random:NextNumber(-2, 2), random:NextNumber(-2.5, 3.5), random:NextNumber(-2, 2))
			local full = union(p)
			assert(math.sign(field(p)) == math.sign(full), "same side of the surface")
			if math.abs(full) < 0.1 then
				near(field(p), full, 1e-9)
				checked += 1
			end
		end
		assert(checked > 200, "near-surface samples " .. checked)
		near(field(Vector3.new(0, 1.4, 0)), union(Vector3.new(0, 1.4, 0)), 1e-9)
	end)
	test("SDF.influences softmaxes distances into at most maxInfluences owner bones", function()
		local prims = {
			S.cone(Vector3.new(0, 0, 0), Vector3.new(0, 1, 0), 0.3, 0.3, { bone = "Upper" }),
			S.cone(Vector3.new(0, 1, 0), Vector3.new(0, 2, 0), 0.3, 0.3, { bone = "Lower" }),
			S.cone(Vector3.new(0, 1, 0), Vector3.new(1, 1, 0), 0.2, 0.2, { bone = "Side", soft = 0.05 }),
		}
		local function total(w)
			local sum = 0
			for _, x in w do
				sum += x
			end
			return sum
		end
		local deep = S.influences(prims, Vector3.new(0.3, 0.2, 0), 0.1, 4)
		assert(deep.Upper > 0.9, "the nearest primitive's bone dominates")
		-- at the joint both segments share the vertex evenly; weights below 0.01 are dropped
		local joint = S.influences(prims, Vector3.new(-0.3, 1, 0), 0.1, 4)
		near(joint.Upper, joint.Lower, 1e-6)
		assert(total(joint) > 0.97 and total(joint) <= 1 + 1e-9, "sums to about one")
		local two = S.influences(prims, Vector3.new(0.1, 1.05, 0.25), 0.3, 2)
		assert(count(two) <= 2, "maxInfluences")
		-- a positive bias pushes a primitive's vote down
		prims[1].bias = 0.3
		local biased = S.influences(prims, Vector3.new(-0.3, 1, 0), 0.1, 4)
		assert(biased.Lower > biased.Upper, "bias")
	end)
	test("SDF.gradient, shell, accelerate, conform and clean", function()
		local unit = function(p: Vector3): number
			return p.Magnitude - 1
		end
		near((S.gradient(unit, Vector3.new(2, 0, 0)) - Vector3.xAxis).Magnitude, 0, 1e-3)
		-- a shell from 0.006 under the surface to `thickness` above it
		local shell = S.shell(unit, function(p)
			return if p.X > 0 then 0.1 else 0
		end)
		near(shell(Vector3.new(1.1, 0, 0)), 0, 1e-6)
		near(shell(Vector3.new(0.994, 0, 0)), 0, 1e-6)
		assert(shell(Vector3.new(1.05, 0, 0)) < 0, "inside the layer")
		assert(shell(Vector3.new(-1, 0, 0)) > 0, "no layer where the thickness is zero")
		-- the cached coarse lattice answers far queries with the right sign; within the margin left by
		-- the node spacing (0.5 * 0.866 * 0.25, about 0.108 here) the field itself answers
		local fast = S.accelerate(unit, 0.5)
		local random = Random.new(4)
		for _ = 1, 2000 do
			local p =
				Vector3.new(random:NextNumber(-3, 3), random:NextNumber(-3, 3), random:NextNumber(-3, 3))
			assert(math.sign(fast(p)) == math.sign(unit(p)), "same sign")
			if math.abs(unit(p)) < 0.1 then
				near(fast(p), unit(p), 1e-9)
			end
		end
		-- vertices within maxMove are projected onto the zero set and take its normals
		local big = E.Primitives.sphere(1.05, 24, 12)
		S.conform(big, unit, { maxMove = 0.1 })
		for _, p in big.vertices do
			near(p.Magnitude, 1, 1e-4)
		end
		for _, f in big.faces do
			for i, c in f.corners do
				near(c.normal:Dot(big.vertices[f.vertices[i]].Unit), 1, 1e-3)
			end
		end
		local far = E.Primitives.sphere(1.5, 12, 6)
		local before = far.vertices[1]
		S.conform(far, unit, { maxMove = 0.1 })
		near((far.vertices[1] - before).Magnitude, 0)
		-- clean drops zero-area triangles and the vertices only they used
		local m = E.Mesh.new()
		local a, b, c = m:addVertex(Vector3.zero), m:addVertex(Vector3.xAxis), m:addVertex(Vector3.yAxis)
		local d = m:addVertex(Vector3.xAxis * 2)
		m:addFace({ a, b, c })
		m:addFace({ a, b, d })
		S.clean(m)
		assert(count(m.faces) == 1 and count(m.vertices) == 3, "degenerate face removed")
	end)
	test("SDF.mesh meshes, decimates and projects a field into a closed mesh on its zero set", function()
		local r = Vector3.new(1, 1.4, 0.9)
		local field = S.field({ S.ellipsoid(Vector3.new(0.03, 0.02, -0.01), r, { bone = "Body" }) }, 0.1)
		local mesh = S.mesh(field, -r - Vector3.one * 0.3, r + Vector3.one * 0.3, 0.12, { targetFaces = 800 })
		assert(count(mesh.faces) == 800, "faces " .. count(mesh.faces))
		local v = mesh:validate()
		assert(v.closed and v.nonmanifoldEdges == 0 and v.degenerateFaces == 0, "closed and clean")
		for _, p in mesh.vertices do
			assert(math.abs(field(p)) < 1e-4, "on the zero set")
		end
		local volume = 4 / 3 * math.pi * r.X * r.Y * r.Z
		assert(math.abs(mesh:volume() - volume) < 0.03 * volume, "volume " .. mesh:volume())
		-- keep(centroid) trims faces before decimation
		local half = S.mesh(field, -r - Vector3.one * 0.3, r + Vector3.one * 0.3, 0.12, {
			keep = function(c)
				return c.Y > 0
			end,
		})
		for _, p in half.vertices do
			assert(p.Y > -0.2, "trimmed half")
		end
		rejects(function()
			S.mesh(field, -r, r, 0.12, { maxCells = 10 })
		end)
	end)
	test("SDF.lidRims puts a round tube along the front of each lid margin", function()
		-- upper lid in the y = 0 plane, radius 1: on the front arc the tube has radius tUpper
		near(S.lidRims(Vector3.new(0, 0.05, -1), 1, 0, math.rad(-30), 0.05, 0.04), 0, 1e-6)
		near(S.lidRims(Vector3.new(0, 0, -1), 1, 0, math.rad(-30), 0.05, 0.04), -0.05, 1e-6)
		-- the back of the eye has no rim
		assert(S.lidRims(Vector3.new(0, 0, 1), 1, 0, math.rad(-30), 0.05, 0.04) == math.huge)
	end)
	test("An SDF mesh converts to a native EditableMesh", function()
		local h
		local ok, err = pcall(function()
			local field =
				S.field({ S.ellipsoid(Vector3.zero, Vector3.new(1, 0.8, 0.6), { bone = "Body" }) }, 0.1)
			local mesh = S.mesh(field, Vector3.new(-1.3, -1.1, -0.9), Vector3.new(1.3, 1.1, 0.9), 0.12, {
				targetFaces = 400,
			})
			h = E.Roblox.toEditable(mesh)
			local back = E.Roblox.fromEditable(h.editable)
			assert(#back:triangles() == #mesh:triangles(), "every triangle converts")
			near(back:volume(), mesh:volume(), 1e-3)
		end)
		if h then
			h.editable:Destroy()
		end
		assert(ok, err)
	end)
	return report
end
