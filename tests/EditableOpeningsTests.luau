local O = require(script.Parent.EditableOpenings)
local harness = require(script.Parent.TestHarness)

local function polyArea(p)
	local s = 0
	for i = 1, #p do
		local a, b = p[i], p[i % #p + 1]
		s += a.X * b.Y - b.X * a.Y
	end
	return s / 2
end

-- The part of a convex polygon inside [lo, hi], clipped here independently
local function inside(poly, lo, hi)
	local function clip(p, alongX, value, keepLess)
		local out = {}
		for i = 1, #p do
			local a, b = p[i], p[i % #p + 1]
			local da = (if alongX then a.X else a.Y) - value
			local db = (if alongX then b.X else b.Y) - value
			local ina = if keepLess then da <= 0 else da >= 0
			local inb = if keepLess then db <= 0 else db >= 0
			if ina then
				table.insert(out, a)
			end
			if ina ~= inb then
				table.insert(out, a:Lerp(b, da / (da - db)))
			end
		end
		return out
	end
	local p = clip(poly, true, lo.X, false)
	p = clip(p, true, hi.X, true)
	p = clip(p, false, lo.Y, false)
	return clip(p, false, hi.Y, true)
end

-- The EditableMesh methods punch uses, over plain tables
local function fakeEditable()
	local m = { pos = {}, uv = {}, nrm = {}, col = {}, alpha = {}, faces = {}, last = 0 }
	local function nextId()
		m.last += 1
		return m.last
	end
	function m:AddVertex(p)
		local i = nextId()
		self.pos[i] = p
		return i
	end
	function m:AddUV(u)
		local i = nextId()
		self.uv[i] = u
		return i
	end
	function m:AddNormal(n)
		local i = nextId()
		self.nrm[i] = n
		return i
	end
	function m:AddColor(c, a)
		local i = nextId()
		self.col[i], self.alpha[i] = c, a
		return i
	end
	function m:AddTriangle(a, b, c)
		local i = nextId()
		self.faces[i] = { v = { a, b, c }, uv = {}, n = {}, c = {} }
		return i
	end
	function m:SetFaceUVs(f, ids)
		self.faces[f].uv = ids
	end
	function m:SetFaceNormals(f, ids)
		self.faces[f].n = ids
	end
	function m:SetFaceColors(f, ids)
		self.faces[f].c = ids
	end
	function m:GetFaces()
		local out = {}
		for f in self.faces do
			table.insert(out, f)
		end
		table.sort(out)
		return out
	end
	function m:GetFaceVertices(f)
		return self.faces[f].v
	end
	function m:GetFaceUVs(f)
		return self.faces[f].uv
	end
	function m:GetFaceNormals(f)
		return self.faces[f].n
	end
	function m:GetFaceColors(f)
		return self.faces[f].c
	end
	function m:GetPosition(v)
		return self.pos[v]
	end
	function m:GetUV(i)
		return self.uv[i]
	end
	function m:GetNormal(i)
		return self.nrm[i]
	end
	function m:GetColor(i)
		return self.col[i]
	end
	function m:GetColorAlpha(i)
		return self.alpha[i]
	end
	function m:RemoveFace(f)
		self.faces[f] = nil
	end
	return m
end

-- A triangle with each corner's UV its (x, y) / 4 + 0.5, the face's normal, a
-- colour by height; returns its id
local function addTri(m, a, b, c)
	local n = (b - a):Cross(c - a).Unit
	local vs, uvs, ns, cs = {}, {}, {}, {}
	for i, p in { a, b, c } do
		vs[i] = m:AddVertex(p)
		uvs[i] = m:AddUV(Vector2.new(p.X / 4 + 0.5, p.Y / 4 + 0.5))
		ns[i] = m:AddNormal(n)
		cs[i] = m:AddColor(Color3.new(0.5 + p.Y / 8, 0.2, 0.1), 1)
	end
	local f = m:AddTriangle(vs[1], vs[2], vs[3])
	m:SetFaceUVs(f, uvs)
	m:SetFaceNormals(f, ns)
	m:SetFaceColors(f, cs)
	return f
end

-- A 4 x 4 wall in the plane z = z0, facing -Z (wound so its normal is -Z)
local function addWall(m, z0)
	local a, b = Vector3.new(-2, -2, z0), Vector3.new(2, -2, z0)
	local c, d = Vector3.new(2, 2, z0), Vector3.new(-2, 2, z0)
	return { addTri(m, a, c, b), addTri(m, a, d, c) }
end

local function faceArea(m, f)
	local v = m.faces[f].v
	local a, b, c = m.pos[v[1]], m.pos[v[2]], m.pos[v[3]]
	return (b - a):Cross(c - a).Magnitude / 2
end

local FRONT = { origin = Vector3.zero, normal = -Vector3.zAxis }

return function()
	local report, test, rejects = harness()

	test("outsideRectangle keeps exactly the area outside the rectangle", function()
		local seed = 12345
		local function rnd()
			seed = (seed * 1103515245 + 12345) % 2147483648
			return seed / 2147483648 * 8 - 4
		end
		for _ = 1, 200 do
			local tri = { Vector2.new(rnd(), rnd()), Vector2.new(rnd(), rnd()), Vector2.new(rnd(), rnd()) }
			local x0, x1, y0, y1 = rnd(), rnd(), rnd(), rnd()
			local lo = Vector2.new(math.min(x0, x1), math.min(y0, y1))
			local hi = Vector2.new(math.max(x0, x1) + 0.01, math.max(y0, y1) + 0.01)
			local total = math.abs(polyArea(tri))
			local inArea = #inside(tri, lo, hi) >= 3 and math.abs(polyArea(inside(tri, lo, hi))) or 0
			local sum, sign = 0, polyArea(tri) > 0
			for _, piece in O.outsideRectangle(tri, lo, hi, 0) do
				sum += math.abs(polyArea(piece))
				assert(math.abs(polyArea(piece)) < 1e-12 or (polyArea(piece) > 0) == sign, "winding kept")
				local c = Vector2.zero
				for _, p in piece do
					c += p / #piece
				end
				assert(
					not (c.X > lo.X + 1e-9 and c.X < hi.X - 1e-9 and c.Y > lo.Y + 1e-9 and c.Y < hi.Y - 1e-9),
					"a piece's middle is outside the rectangle"
				)
			end
			-- (Vector2 is single precision)
			assert(
				math.abs(total - inArea - sum) < 1e-5 * math.max(1, total),
				"area kept: " .. total .. " vs " .. (inArea + sum)
			)
		end
	end)

	test("A polygon inside the rectangle leaves nothing; one outside comes back whole", function()
		local tri = { Vector2.new(0, 0), Vector2.new(1, 0), Vector2.new(0, 1) }
		assert(#O.outsideRectangle(tri, Vector2.new(-1, -1), Vector2.new(2, 2)) == 0, "inside: nothing")
		local out = O.outsideRectangle(tri, Vector2.new(5, 5), Vector2.new(6, 6))
		assert(#out == 1 and math.abs(math.abs(polyArea(out[1])) - 0.5) < 1e-12, "outside: whole")
	end)

	test("punch cuts a hole through a wall, interpolating UVs, normals and colours", function()
		local m = fakeEditable()
		local wall = addWall(m, 0)
		local behind = addWall(m, 5) -- outside the band: untouched
		local r = O.punch(m :: any, {
			{
				origin = Vector3.zero,
				normal = -Vector3.zAxis,
				openings = {
					{ lo = Vector2.new(-0.5, -1), hi = Vector2.new(0.5, 1) },
				},
			},
		})
		assert(r.clipped == 2 and #r.removed == 2, "both wall triangles cut: " .. r.clipped)
		assert(m.faces[wall[1]] == nil and m.faces[wall[2]] == nil, "and removed")
		assert(m.faces[behind[1]] and m.faces[behind[2]], "the wall behind the band is untouched")
		local cut = 0
		for _, f in r.created do
			cut += faceArea(m, f)
			local face = m.faces[f]
			local c = Vector3.zero
			for k = 1, 3 do
				local p = m.pos[face.v[k]]
				c += p / 3
				local uv = m.uv[face.uv[k]]
				assert((uv - Vector2.new(p.X / 4 + 0.5, p.Y / 4 + 0.5)).Magnitude < 1e-9, "UV interpolated")
				assert((m.nrm[face.n[k]] + Vector3.zAxis).Magnitude < 1e-9, "normal kept")
				assert(math.abs(m.col[face.c[k]].R - (0.5 + p.Y / 8)) < 1e-6, "colour interpolated")
				assert(math.abs(p.Z) < 1e-9, "on the wall")
			end
			assert(not (math.abs(c.X) < 0.5 - 1e-9 and math.abs(c.Y) < 1 - 1e-9), "nothing left in the hole")
			local a, b, cc = m.pos[face.v[1]], m.pos[face.v[2]], m.pos[face.v[3]]
			assert((b - a):Cross(cc - a).Unit:Dot(-Vector3.zAxis) > 0.999, "winding kept")
		end
		assert(math.abs(cut - (16 - 2)) < 1e-6, "the wall less the 1 x 2 hole: " .. cut)
	end)

	test("Openings in the frame: u along the wall (up x normal), v up it", function()
		local m = fakeEditable()
		addWall(m, 0)
		-- an opening off to the side: x in [1, 2] (u = -x on a wall facing -Z)
		local r = O.punch(m :: any, {
			{
				origin = Vector3.zero,
				normal = -Vector3.zAxis,
				openings = {
					{ lo = Vector2.new(-2, -2), hi = Vector2.new(-1, 2) },
				},
			},
		})
		local area = 0
		for _, f in r.created do
			area += faceArea(m, f)
			local v = m.faces[f].v
			for k = 1, 3 do
				assert(m.pos[v[k]].X <= 1 + 1e-9, "the hole is at x > 1")
			end
		end
		assert(math.abs(area - 12) < 1e-6, "a 1 x 4 strip gone: " .. area)
	end)

	test("facing keeps the steep faces of a pocket and cuts its back", function()
		local function build()
			local m = fakeEditable()
			-- a pocket's back 1.2 behind the face, and a steep side of it inside the band
			local back = addTri(m, Vector3.new(-1, -1, 1.2), Vector3.new(0, 1, 1.2), Vector3.new(1, -1, 1.2))
			local side =
				addTri(m, Vector3.new(-0.3, -0.5, 0.1), Vector3.new(-0.2, 0.5, 0.1), Vector3.new(0.3, 0, 1.4))
			return m, back, side
		end
		local wall = {
			origin = Vector3.zero,
			normal = -Vector3.zAxis,
			front = 0.5,
			behind = 1.5,
			openings = { { lo = Vector2.new(-0.6, -0.6), hi = Vector2.new(0.6, 0.6) } },
		}
		local m, back, side = build()
		wall.facing = true
		O.punch(m :: any, { wall })
		assert(m.faces[back] == nil, "facing: the back is cut")
		assert(m.faces[side] ~= nil, "facing: the steep side stays")
		m, back, side = build()
		wall.facing = false
		O.punch(m :: any, { wall })
		assert(m.faces[back] == nil and m.faces[side] == nil, "without facing both are cut")
	end)

	test("A face seen edge-on from the wall is kept", function()
		local m = fakeEditable()
		local floor =
			addTri(m, Vector3.new(-0.4, -0.2, 0), Vector3.new(0.4, -0.2, 0), Vector3.new(0, -0.2, 0.8))
		local r = O.punch(m :: any, {
			{
				origin = Vector3.zero,
				normal = -Vector3.zAxis,
				openings = {
					{ lo = Vector2.new(-1, -1), hi = Vector2.new(1, 1) },
				},
			},
		})
		assert(r.clipped == 0 and m.faces[floor], "kept")
	end)

	test("punch rejects bad walls", function()
		local m = fakeEditable()
		local ok = { { lo = Vector2.new(0, 0), hi = Vector2.new(1, 1) } }
		rejects(function()
			O.punch(m :: any, {})
		end, "needs walls")
		rejects(function()
			O.punch(m :: any, { { origin = Vector3.zero, normal = Vector3.zero, openings = ok } })
		end, "nonzero finite normal")
		rejects(function()
			O.punch(m :: any, { { origin = Vector3.zero, normal = Vector3.yAxis, openings = ok } })
		end, "parallel")
		rejects(function()
			O.punch(m :: any, { { origin = Vector3.zero, normal = Vector3.xAxis, openings = {} } })
		end, "needs openings")
		rejects(function()
			O.punch(m :: any, {
				{
					origin = Vector3.zero,
					normal = Vector3.xAxis,
					openings = { { lo = Vector2.new(1, 0), hi = Vector2.new(0, 1) } },
				},
			})
		end, "lo < hi")
		rejects(function()
			O.punch(
				m :: any,
				{ { origin = Vector3.zero, normal = Vector3.xAxis, front = -1, openings = ok } }
			)
		end, "depth band")
		assert(FRONT.normal.Z == -1)
	end)

	return report
end
