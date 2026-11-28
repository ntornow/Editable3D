--!strict
-- Rectangular openings (windows, doors, slits) punched through the wall faces
-- of a native EditableMesh, in place. A face that crosses an opening is
-- clipped, not dropped: its parts outside the openings are rebuilt as new
-- triangles whose positions, UVs, normals and colours are interpolated from
-- the face's own corners, so authored normals and texture seams survive. The
-- mesh is never validated, welded or re-normalled: generated meshes, open and
-- non-manifold, are cut as they are. New corners are not shared between
-- neighbouring faces (their positions coincide).
local EditableOpenings = {}

-- A rectangle in a wall's (u, v) frame: u along the wall, v up it
export type Opening = { lo: Vector2, hi: Vector2 }
-- origin is a point on the wall's plane and normal points out of the wall, in
-- the mesh's own coordinates. v is `up` (default +Y) made perpendicular to
-- the normal; u = v x normal. A face belongs to the first wall whose band holds
-- all three of its corners: from `front` (default 0.9) in front of the plane
-- to `behind` (default front) behind it. With facing = true only faces turned
-- along the normal (|n . normal| > 0.5) are cut: a modelled pocket's back and
-- the wall's inner face go, its floor, ceiling and sides stay.
export type Wall = {
	origin: Vector3,
	normal: Vector3,
	up: Vector3?,
	openings: { Opening },
	front: number?,
	behind: number?,
	facing: boolean?,
}
-- minArea: pieces this small (in squared mesh units) are dropped (default 1e-6)
export type PunchOptions = { minArea: number? }
export type PunchReport = {
	faces: number, -- faces looked at
	clipped: number, -- faces cut (each removed and rebuilt from its pieces)
	added: number, -- triangles added
	removed: { number }, -- ids of the faces cut
	created: { number }, -- ids of the triangles added
}

type Frame = {
	origin: Vector3,
	n: Vector3,
	u: Vector3,
	v: Vector3,
	front: number,
	behind: number,
	facing: boolean,
	openings: { Opening },
}

local EPS = 1e-6

local function finite(x: number): boolean
	return x == x and x ~= math.huge and x ~= -math.huge
end

-- Sutherland-Hodgman against one axis-aligned line: the part of a convex
-- polygon with X (or Y) <= value (keepLess) or >= value. Keeps its winding.
local function clipHalf(poly: { Vector2 }, alongX: boolean, value: number, keepLess: boolean): { Vector2 }
	local out = {}
	local n = #poly
	for i = 1, n do
		local a, b = poly[i], poly[i % n + 1]
		local da = (if alongX then a.X else a.Y) - value
		local db = (if alongX then b.X else b.Y) - value
		local ina, inb
		if keepLess then
			ina, inb = da <= EPS, db <= EPS
		else
			ina, inb = da >= -EPS, db >= -EPS
		end
		if ina then
			table.insert(out, a)
		end
		if ina ~= inb then
			table.insert(out, a:Lerp(b, da / (da - db)))
		end
	end
	return out
end

local function area(poly: { Vector2 }): number
	local s = 0
	for i = 1, #poly do
		local a, b = poly[i], poly[i % #poly + 1]
		s += a.X * b.Y - b.X * a.Y
	end
	return math.abs(s) / 2
end

--- The parts of a convex polygon outside the rectangle [lo, hi]: up to four
--- convex pieces (left of it, right of it, then below and above it between
--- the two), in the polygon's winding. Pieces of area minArea (default 1e-12)
--- or less are dropped.
function EditableOpenings.outsideRectangle(
	poly: { Vector2 },
	lo: Vector2,
	hi: Vector2,
	minArea: number?
): { { Vector2 } }
	local floor = minArea or 1e-12
	local pieces = {}
	local function keep(p: { Vector2 })
		if #p >= 3 and area(p) > floor then
			table.insert(pieces, p)
		end
	end
	keep(clipHalf(poly, true, lo.X, true))
	local rest = clipHalf(poly, true, lo.X, false)
	keep(clipHalf(rest, true, hi.X, false))
	rest = clipHalf(rest, true, hi.X, true)
	keep(clipHalf(rest, false, lo.Y, true))
	rest = clipHalf(rest, false, lo.Y, false)
	keep(clipHalf(rest, false, hi.Y, false))
	return pieces
end

local function overlaps(poly: { Vector2 }, lo: Vector2, hi: Vector2): boolean
	local minU, maxU, minV, maxV = math.huge, -math.huge, math.huge, -math.huge
	for _, p in poly do
		minU, maxU = math.min(minU, p.X), math.max(maxU, p.X)
		minV, maxV = math.min(minV, p.Y), math.max(maxV, p.Y)
	end
	return maxU > lo.X + EPS and minU < hi.X - EPS and maxV > lo.Y + EPS and minV < hi.Y - EPS
end

local function frameOf(wall: Wall, index: number): Frame
	assert(
		typeof(wall.origin) == "Vector3" and typeof(wall.normal) == "Vector3",
		"Wall " .. index .. " needs a Vector3 origin and normal"
	)
	local m = wall.normal.Magnitude
	assert(m > 1e-9 and finite(m), "Wall " .. index .. " needs a nonzero finite normal")
	local n = wall.normal / m
	local up = wall.up or Vector3.yAxis
	local v = up - n * up:Dot(n)
	assert(v.Magnitude > 1e-6, "Wall " .. index .. " up must not be parallel to its normal")
	v = v.Unit
	local front = wall.front or 0.9
	local behind = wall.behind or front
	assert(
		finite(front) and finite(behind) and front >= 0 and behind >= 0,
		"Wall " .. index .. " needs a nonnegative finite depth band"
	)
	assert(type(wall.openings) == "table" and #wall.openings > 0, "Wall " .. index .. " needs openings")
	for i, o in wall.openings do
		assert(
			typeof(o.lo) == "Vector2" and typeof(o.hi) == "Vector2" and o.hi.X > o.lo.X and o.hi.Y > o.lo.Y,
			"Wall " .. index .. " opening " .. i .. " needs Vector2 lo < hi"
		)
	end
	return {
		origin = wall.origin,
		n = n,
		u = v:Cross(n),
		v = v,
		front = front,
		behind = behind,
		facing = wall.facing == true,
		openings = wall.openings,
	}
end

-- The frame whose band (and facing) holds the triangle, or nil
local function wallOf(frames: { Frame }, P: { Vector3 }): Frame?
	local fn = (P[2] - P[1]):Cross(P[3] - P[1])
	for _, f in frames do
		local on = not f.facing or (fn.Magnitude > 1e-12 and math.abs(fn.Unit:Dot(f.n)) > 0.5)
		if on then
			for i = 1, 3 do
				local d = (P[i] - f.origin):Dot(f.n)
				if d > f.front or d < -f.behind then
					on = false
					break
				end
			end
		end
		if on then
			return f
		end
	end
	return nil
end

--- Punch `walls`' openings through `editable` in place. It must not be
--- fixed-size: in-experience EditableMeshes are, so cut in Studio's Edit mode
--- (AssetService:CreateEditableMeshAsync(content, {FixedSize = false})), then
--- publish. Faces that aren't triangles are left alone.
function EditableOpenings.punch(editable: EditableMesh, walls: { Wall }, options: PunchOptions?): PunchReport
	local minArea = (options and options.minArea) or 1e-6
	assert(finite(minArea) and minArea >= 0, "minArea must be nonnegative and finite")
	assert(type(walls) == "table" and #walls > 0, "punch needs walls")
	local frames = {}
	for i, w in walls do
		frames[i] = frameOf(w, i)
	end
	local report: PunchReport = { faces = 0, clipped = 0, added = 0, removed = {}, created = {} }
	for _, fid in editable:GetFaces() do
		report.faces += 1
		local vs = editable:GetFaceVertices(fid)
		if #vs ~= 3 then
			continue
		end
		local P = { editable:GetPosition(vs[1]), editable:GetPosition(vs[2]), editable:GetPosition(vs[3]) }
		local f = wallOf(frames, P)
		if not f then
			continue
		end
		local Q = {}
		for i = 1, 3 do
			local r = P[i] - f.origin
			Q[i] = Vector2.new(r:Dot(f.u), r:Dot(f.v))
		end
		local polys, touched = { Q }, false
		for _, o in f.openings do
			local nextPolys = {}
			for _, poly in polys do
				if overlaps(poly, o.lo, o.hi) then
					touched = true
					for _, piece in EditableOpenings.outsideRectangle(poly, o.lo, o.hi, minArea) do
						table.insert(nextPolys, piece)
					end
				else
					table.insert(nextPolys, poly)
				end
			end
			polys = nextPolys
		end
		-- (a face seen edge-on from the wall has no area in its frame: kept)
		local det = (Q[2].Y - Q[3].Y) * (Q[1].X - Q[3].X) + (Q[3].X - Q[2].X) * (Q[1].Y - Q[3].Y)
		if not touched or math.abs(det) <= 1e-12 then
			continue
		end
		local uvIds, nIds, cIds =
			editable:GetFaceUVs(fid), editable:GetFaceNormals(fid), editable:GetFaceColors(fid)
		local UV: { Vector2 }, NR: { Vector3 }, CL: { Color3 }, AL: { number } = {}, {}, {}, {}
		local coloured = true
		for i = 1, 3 do
			UV[i] = (uvIds[i] and editable:GetUV(uvIds[i])) or Vector2.zero
			NR[i] = (nIds[i] and editable:GetNormal(nIds[i])) or f.n
			local c = cIds[i] and editable:GetColor(cIds[i])
			if c then
				CL[i], AL[i] = c, (cIds[i] and editable:GetColorAlpha(cIds[i])) or 1
			else
				coloured = false
			end
		end
		local function corner(p: Vector2): { number }
			local b1 = ((Q[2].Y - Q[3].Y) * (p.X - Q[3].X) + (Q[3].X - Q[2].X) * (p.Y - Q[3].Y)) / det
			local b2 = ((Q[3].Y - Q[1].Y) * (p.X - Q[3].X) + (Q[1].X - Q[3].X) * (p.Y - Q[3].Y)) / det
			local b3 = 1 - b1 - b2
			local nrm = NR[1] * b1 + NR[2] * b2 + NR[3] * b3
			local ids = {
				editable:AddVertex(P[1] * b1 + P[2] * b2 + P[3] * b3),
				editable:AddUV(UV[1] * b1 + UV[2] * b2 + UV[3] * b3),
				editable:AddNormal(if nrm.Magnitude > 1e-6 then nrm.Unit else NR[1]),
			}
			if coloured then
				local c = Color3.new(
					CL[1].R * b1 + CL[2].R * b2 + CL[3].R * b3,
					CL[1].G * b1 + CL[2].G * b2 + CL[3].G * b3,
					CL[1].B * b1 + CL[2].B * b2 + CL[3].B * b3
				)
				ids[4] = editable:AddColor(c, AL[1] * b1 + AL[2] * b2 + AL[3] * b3)
			end
			return ids
		end
		for _, poly in polys do
			local ids = {}
			for k, p in poly do
				ids[k] = corner(p)
			end
			for k = 2, #poly - 1 do
				local a, b, c = ids[1], ids[k], ids[k + 1]
				local nf = editable:AddTriangle(a[1], b[1], c[1])
				editable:SetFaceUVs(nf, { a[2], b[2], c[2] })
				editable:SetFaceNormals(nf, { a[3], b[3], c[3] })
				if coloured then
					editable:SetFaceColors(nf, { a[4], b[4], c[4] })
				end
				report.added += 1
				table.insert(report.created, nf)
			end
		end
		editable:RemoveFace(fid)
		report.clipped += 1
		table.insert(report.removed, fid)
	end
	return report
end

return EditableOpenings
