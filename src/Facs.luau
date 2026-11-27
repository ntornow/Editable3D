--!strict
-- Editable3D.Facs: writes FACS poses and correctives onto an EditableMesh in the form the engine
-- accepts and preserves through AssetService:CreateAssetAsync. Rules (verified in Studio):
--   * poses accept only virtual bones;
--   * the engine stores an action-unit x bone table, so EVERY pose and corrective must name EVERY
--     posed bone, else upload fails with "unordered_map::at: key not found" and the mesh doesn't render;
--   * identity CFrames are dropped, so unmoved bones get a tiny 1e-5 offset;
--   * a corrective is dropped unless every AU in it has a base pose;
--   * Left/Right symmetric AU pairs cannot form a corrective;
--   * FaceControls expects `Head` to be the ROOT of the head mesh skeleton, with a real DynamicHead
--     bone under it and the virtual face bones under that.
local Facs = {}
Facs.FILLER = CFrame.new(0, 0, 1e-5)

export type Poses = { [string]: { [string]: CFrame } } -- AU name -> bone name -> local CFrame
export type Corrective = { aus: { string }, bones: { [string]: CFrame } }

local function mirrorName(au: string): string?
	if au:sub(1, 4) == "Left" then
		return "Right" .. au:sub(5)
	end
	if au:sub(1, 5) == "Right" then
		return "Left" .. au:sub(6)
	end
	return nil
end

-- Validates poses/correctives without touching the mesh. Returns a list of problems.
function Facs.validate(
	poses: Poses,
	correctives: { Corrective }?,
	virtual: { [string]: boolean }?
): { string }
	local problems = {}
	for au, bones in poses do
		if not pcall(function()
			return (Enum.FacsActionUnit :: any)[au]
		end) then
			table.insert(problems, "unknown action unit " .. au)
		end
		if virtual then
			for bone in bones do
				if not virtual[bone] then
					table.insert(problems, au .. " poses non-virtual bone " .. bone)
				end
			end
		end
	end
	for _, c in correctives or {} :: { Corrective } do
		local set = {}
		for _, au in c.aus do
			set[au] = true
			if not poses[au] then
				table.insert(problems, "corrective " .. table.concat(c.aus, "+") .. " lacks base pose " .. au)
			end
		end
		for _, au in c.aus do
			local m = mirrorName(au)
			if m and set[m] then
				table.insert(problems, "corrective " .. table.concat(c.aus, "+") .. " pairs symmetric AUs")
			end
		end
	end
	return problems
end

-- editable: EditableMesh; boneIds: bone name -> EditableMesh bone id.
-- Returns (poseCount, correctiveCount, posedBoneCount, rejected).
function Facs.write(
	editable: EditableMesh,
	boneIds: { [string]: number },
	poses: Poses,
	correctives: { Corrective }?
)
	local union, order = {}, {}
	for _, bones in poses do
		for name in bones do
			if not union[name] then
				union[name] = true
				table.insert(order, name)
			end
		end
	end
	table.sort(order)
	local count, accepted, rejected = 0, 0, {}
	for au, bones in poses do
		local e = (Enum.FacsActionUnit :: any)[au]
		for _, name in order do
			editable:SetFacsBonePose(e, boneIds[name] :: any, bones[name] or Facs.FILLER)
		end
		count += 1
	end
	for _, c in correctives or {} :: { Corrective } do
		local aus, ids, cfs = {}, {}, {}
		local ok = true
		for _, au in c.aus do
			if not poses[au] then
				ok = false
			end
			table.insert(aus, (Enum.FacsActionUnit :: any)[au])
		end
		for _, name in order do
			table.insert(ids, boneIds[name])
			table.insert(cfs, c.bones[name] or Facs.FILLER)
		end
		local err: any
		if ok then
			ok, err = pcall(editable.SetFacsCorrectivePose, editable, aus, ids, cfs)
		else
			err = "missing base pose"
		end
		if ok then
			accepted += 1
		else
			table.insert(rejected, table.concat(c.aus, "+") .. ": " .. tostring(err))
		end
	end
	return count, accepted, #order, rejected
end

-- Mirrors a Left pose onto Right by negating X (positions) and the Y/Z rotation components.
function Facs.mirror(bones: { [string]: CFrame }): { [string]: CFrame }
	local out = {}
	for name, cf in bones do
		local m = name:gsub("^Left", "Right")
		if m == name then
			m = name:gsub("^Right", "Left")
		end
		local rx, ry, rz = cf:ToEulerAnglesXYZ()
		out[m] = CFrame.new(-cf.X, cf.Y, cf.Z) * CFrame.fromEulerAnglesXYZ(rx, -ry, -rz)
	end
	return out
end

return Facs
