--!strict
--!native
-- Fast quadric-error edge-collapse decimation (Garland-Heckbert) for closed or open triangle meshes.
-- Keeps manifoldness (link condition), rejects normal flips, and pins open boundaries with
-- perpendicular penalty planes. Positions only; corners are rebuilt by the caller.
local Mesh = require(script.Parent.Mesh)
type Mesh = Mesh.Mesh

type Quadric = { number } -- 10 coefficients of the symmetric 4x4 matrix
type HeapItem = { number } -- cost, a, b, stamp

local function planeQuadric(n: Vector3, d: number, w: number): Quadric
	local a, b, c = n.X, n.Y, n.Z
	return {
		w * a * a,
		w * a * b,
		w * a * c,
		w * a * d,
		w * b * b,
		w * b * c,
		w * b * d,
		w * c * c,
		w * c * d,
		w * d * d,
	}
end
local function addInto(q: Quadric, r: Quadric)
	for i = 1, 10 do
		q[i] += r[i]
	end
end
local function evalQ(q: Quadric, p: Vector3): number
	local x, y, z = p.X, p.Y, p.Z
	return q[1] * x * x
		+ 2 * q[2] * x * y
		+ 2 * q[3] * x * z
		+ 2 * q[4] * x
		+ q[5] * y * y
		+ 2 * q[6] * y * z
		+ 2 * q[7] * y
		+ q[8] * z * z
		+ 2 * q[9] * z
		+ q[10]
end
local function optimal(q: Quadric): Vector3?
	local a11, a12, a13, a22, a23, a33 = q[1], q[2], q[3], q[5], q[6], q[8]
	local det = a11 * (a22 * a33 - a23 * a23) - a12 * (a12 * a33 - a23 * a13) + a13 * (a12 * a23 - a22 * a13)
	if math.abs(det) < 1e-12 then
		return nil
	end
	local b1, b2, b3 = -q[4], -q[7], -q[9]
	local x = (b1 * (a22 * a33 - a23 * a23) - a12 * (b2 * a33 - a23 * b3) + a13 * (b2 * a23 - a22 * b3)) / det
	local y = (a11 * (b2 * a33 - a23 * b3) - b1 * (a12 * a33 - a23 * a13) + a13 * (a12 * b3 - b2 * a13)) / det
	local z = (a11 * (a22 * b3 - b2 * a23) - a12 * (a12 * b3 - b2 * a13) + b1 * (a12 * a23 - a22 * a13)) / det
	return Vector3.new(x, y, z)
end

-- Binary min-heap of {cost, a, b, stamp}
local function push(h: { HeapItem }, item: HeapItem)
	table.insert(h, item)
	local i = #h
	while i > 1 do
		local p = i // 2
		if h[p][1] <= h[i][1] then
			break
		end
		h[p], h[i] = h[i], h[p]
		i = p
	end
end
local function pop(h: { HeapItem }): HeapItem
	local top = h[1]
	local last = table.remove(h)
	if #h > 0 then
		h[1] = last :: HeapItem
		local i, n = 1, #h
		while true do
			local l, r, s = 2 * i, 2 * i + 1, i
			if l <= n and h[l][1] < h[s][1] then
				s = l
			end
			if r <= n and h[r][1] < h[s][1] then
				s = r
			end
			if s == i then
				break
			end
			h[s], h[i] = h[i], h[s]
			i = s
		end
	end
	return top
end

-- mesh: Editable3D Mesh of triangles. Returns a new Mesh with `targetFaces` faces (or as close as the
-- constraints allow) and a map from output vertex id to the surviving input vertex id.
return function(mesh: Mesh, targetFaces: number, options: { [string]: any }?): (Mesh, { [number]: number })
	local options: { [string]: any } = options or {}
	local maxError = options.maxError or math.huge
	local pos: { Vector3 } = {}
	local idOf: { number } = {}
	local index: { [number]: number } = {}
	for id, p in mesh.vertices do
		table.insert(pos, p)
		idOf[#pos] = id
		index[id] = #pos
	end
	local tris: { { number } } = {}
	for _, t in mesh:triangles() do
		table.insert(tris, { index[t[1]], index[t[2]], index[t[3]] })
	end
	local nv = #pos
	local vt: { { number } } = table.create(nv)
	for i = 1, nv do
		vt[i] = {}
	end
	local alive = table.create(#tris, true)
	for ti, t in tris do
		for _, v in t do
			table.insert(vt[v], ti)
		end
	end
	local Q: { Quadric } = table.create(nv)
	for i = 1, nv do
		Q[i] = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
	end
	local edgeCount: { [number]: number } = {}
	local function ekey(a: number, b: number): number
		if a > b then
			a, b = b, a
		end
		return a * 1048576 + b
	end
	for _, t in tris do
		local p1, p2, p3 = pos[t[1]], pos[t[2]], pos[t[3]]
		local c = (p2 - p1):Cross(p3 - p1)
		local area = c.Magnitude
		if area > 1e-14 then
			local n = c / area
			local q = planeQuadric(n, -n:Dot(p1), area)
			for _, v in t do
				addInto(Q[v], q)
			end
		end
		for i = 1, 3 do
			local k = ekey(t[i], t[i % 3 + 1])
			edgeCount[k] = (edgeCount[k] or 0) + 1
		end
	end
	-- Boundary penalty planes
	local boundaryWeight = options.boundaryWeight or 1000
	local onBoundary: { [number]: boolean } = {}
	for _, t in tris do
		local p1, p2, p3 = pos[t[1]], pos[t[2]], pos[t[3]]
		local n = (p2 - p1):Cross(p3 - p1)
		if n.Magnitude > 1e-14 then
			n = n.Unit
			for i = 1, 3 do
				local a, b = t[i], t[i % 3 + 1]
				if edgeCount[ekey(a, b)] == 1 then
					onBoundary[a], onBoundary[b] = true, true
					local e = pos[b] - pos[a]
					local len = e.Magnitude
					if len > 1e-12 then
						local pn = e:Cross(n).Unit
						local q = planeQuadric(pn, -pn:Dot(pos[a]), boundaryWeight * len * len)
						addInto(Q[a], q)
						addInto(Q[b], q)
					end
				end
			end
		end
	end
	local stamp = table.create(nv, 0)
	local heap = {}
	local function candidate(a: number, b: number): (number, Vector3, Quadric)
		local q = table.clone(Q[a])
		addInto(q, Q[b])
		local best = optimal(q)
		local cost
		if best and (best - (pos[a] + pos[b]) / 2).Magnitude < (pos[a] - pos[b]).Magnitude * 2 then
			cost = evalQ(q, best)
		else
			local mid = (pos[a] + pos[b]) / 2
			best, cost = mid, evalQ(q, mid)
			for _, p in { pos[a], pos[b] } do
				local c = evalQ(q, p)
				if c < cost then
					best, cost = p, c
				end
			end
		end
		return math.max(cost, 0), best :: Vector3, q
	end
	local function schedule(a, b)
		local cost = candidate(a, b)
		push(heap, { cost, a, b, stamp[a] + stamp[b] })
	end
	for k in edgeCount do
		schedule(k // 1048576, k % 1048576)
	end
	local faces = #tris
	local function neighbors(v)
		local set = {}
		for _, ti in vt[v] do
			if alive[ti] then
				for _, w in tris[ti] do
					if w ~= v then
						set[w] = true
					end
				end
			end
		end
		return set
	end
	local function flips(v, other, p)
		for _, ti in vt[v] do
			if alive[ti] then
				local t = tris[ti]
				local hasOther = t[1] == other or t[2] == other or t[3] == other
				if not hasOther then
					local a, b, c = pos[t[1]], pos[t[2]], pos[t[3]]
					local n0 = (b - a):Cross(c - a)
					local q = { a, b, c }
					for i = 1, 3 do
						if t[i] == v then
							q[i] = p
						end
					end
					local n1 = (q[2] - q[1]):Cross(q[3] - q[1])
					if n1.Magnitude < 1e-14 or n0:Dot(n1) <= 0.2 * n0.Magnitude * n1.Magnitude then
						return true
					end
				end
			end
		end
		return false
	end
	while faces > targetFaces and #heap > 0 do
		local item = pop(heap)
		local a, b = item[2], item[3]
		if item[4] ~= stamp[a] + stamp[b] or item[1] > maxError then
			if item[1] > maxError then
				break
			end
			continue
		end
		-- edge still exists?
		local na = neighbors(a)
		if not na[b] then
			continue
		end
		if onBoundary[a] ~= onBoundary[b] and not options.collapseBoundary then
			-- moving a boundary vertex inward would open the border; only allow towards the boundary end
		end
		local nb = neighbors(b)
		local shared = 0
		for w in na do
			if nb[w] then
				shared += 1
			end
		end
		local ek = edgeCount[ekey(a, b)] or 2
		if shared ~= (ek == 1 and 1 or 2) then
			continue
		end
		local cost, p, q = candidate(a, b)
		if onBoundary[a] and not onBoundary[b] then
			p = pos[a]
		elseif onBoundary[b] and not onBoundary[a] then
			p = pos[b]
		end
		if flips(a, b, p) or flips(b, a, p) then
			continue
		end
		-- collapse b into a
		pos[a] = p
		Q[a] = q
		onBoundary[a] = onBoundary[a] or onBoundary[b]
		for _, ti in vt[b] do
			if alive[ti] then
				local t = tris[ti]
				if t[1] == a or t[2] == a or t[3] == a then
					alive[ti] = false
					faces -= 1
				else
					for i = 1, 3 do
						if t[i] == b then
							t[i] = a
						end
					end
					table.insert(vt[a], ti)
				end
			end
		end
		vt[b] = {}
		stamp[a] += 1
		stamp[b] += 1000003
		-- compact a's triangle list
		local list = {}
		for _, ti in vt[a] do
			if alive[ti] then
				table.insert(list, ti)
			end
		end
		vt[a] = list
		for w in neighbors(a) do
			local k = ekey(a, w)
			if not edgeCount[k] then
				edgeCount[k] = 2
			end
			schedule(a, w)
		end
	end
	local out = Mesh.new()
	local map: { [number]: number } = {}
	local source: { [number]: number } = {}
	for ti, t in tris do
		local degenerate = t[1] == t[2]
			or t[2] == t[3]
			or t[1] == t[3]
			or (pos[t[2]] - pos[t[1]]):Cross(pos[t[3]] - pos[t[1]]).Magnitude < 1e-12
		if alive[ti] and not degenerate then
			local ids = {}
			for i, v in t do
				if not map[v] then
					map[v] = out:addVertex(pos[v])
					source[map[v]] = idOf[v]
				end
				ids[i] = map[v]
			end
			out:addFace(ids)
		end
	end
	return out:recalculateNormals(), source
end
