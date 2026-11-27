-- Facs: validates FACS poses and correctives against the rules the engine keeps through
-- AssetService:CreateAssetAsync, mirrors Left poses onto Right, and writes poses onto an EditableMesh
-- so that every pose names every posed bone. Expected values follow those rules exactly.
local harness = require(script.Parent.TestHarness)
return function(E)
	local report, test = harness()
	local F = E.Facs
	local function near(a, b, tolerance)
		assert(math.abs(a - b) <= (tolerance or 1e-5), tostring(a) .. " != " .. tostring(b))
	end
	local function has(problems, text)
		for _, p in problems do
			if string.find(p, text, 1, true) then
				return true
			end
		end
		return false
	end
	test(
		"Facs.validate reports unknown units, non-virtual bones, missing base poses and mirror pairs",
		function()
			local poses = {
				JawDrop = { Jaw = CFrame.new(0, -0.1, 0) },
				LeftEyeClosed = { LeftLid = CFrame.new(0, -0.02, 0) },
				RightEyeClosed = { RightLid = CFrame.new(0, -0.02, 0) },
			}
			local virtual = { Jaw = true, LeftLid = true, RightLid = true }
			assert(
				#F.validate(poses, { { aus = { "JawDrop", "LeftEyeClosed" }, bones = {} } }, virtual) == 0,
				"valid"
			)
			local problems = F.validate({
				JawDrop = { Jaw = CFrame.new(0, -0.1, 0), Head = CFrame.new() },
				NotAnActionUnit = { Jaw = CFrame.new() },
				LeftEyeClosed = { LeftLid = CFrame.new() },
				RightEyeClosed = { RightLid = CFrame.new() },
			}, {
				{ aus = { "JawDrop", "Pucker" }, bones = {} },
				{ aus = { "LeftEyeClosed", "RightEyeClosed" }, bones = {} },
			}, virtual)
			assert(has(problems, "unknown action unit NotAnActionUnit"), "unknown unit")
			assert(has(problems, "JawDrop poses non-virtual bone Head"), "non-virtual bone")
			assert(has(problems, "lacks base pose Pucker"), "missing base pose")
			assert(has(problems, "LeftEyeClosed+RightEyeClosed pairs symmetric AUs"), "mirror pair")
			-- without a virtual-bone set, bones are not checked
			assert(not has(F.validate({ JawDrop = { Head = CFrame.new() } }), "non-virtual"), "no bone check")
		end
	)
	test("Facs.mirror swaps Left and Right and reflects across x = 0", function()
		local pose = CFrame.new(1, 2, 3) * CFrame.fromEulerAnglesXYZ(0.1, 0.2, 0.3)
		local mirrored =
			F.mirror({ LeftLid = pose, RightBrow = CFrame.new(-0.5, 0, 0), Jaw = CFrame.new(0, -1, 0) })
		assert(mirrored.RightLid and mirrored.LeftBrow and mirrored.Jaw, "names")
		near((mirrored.RightLid.Position - Vector3.new(-1, 2, 3)).Magnitude, 0)
		local rx, ry, rz = mirrored.RightLid:ToEulerAnglesXYZ()
		near(rx, 0.1)
		near(ry, -0.2)
		near(rz, -0.3)
		near((mirrored.LeftBrow.Position - Vector3.new(0.5, 0, 0)).Magnitude, 0)
		-- mirroring twice gives the pose back
		local back = F.mirror(mirrored).LeftLid
		near((back.Position - pose.Position).Magnitude, 0)
		near((back.LookVector - pose.LookVector).Magnitude, 0, 1e-5)
		-- the filler is a tiny offset, not identity (the engine drops identity poses)
		assert(F.FILLER ~= CFrame.identity and math.abs(F.FILLER.Z - 1e-5) < 1e-9, "filler")
	end)
	test("Facs.write poses every posed bone in every pose and gates correctives on base poses", function()
		local h
		local ok, err = pcall(function()
			-- Head is the root, a real DynamicHead under it, the virtual face bones under that
			local rig = E.Rig.new()
			local head = rig:addBone("Head", nil, CFrame.new(0, 1, 0))
			local dynamic = rig:addBone("DynamicHead", head, CFrame.identity)
			local rigIds = {}
			for _, name in { "Jaw", "LeftLip", "RightLip" } do
				local id = rig:addBone(name, dynamic, CFrame.new(0, -0.2, -0.3))
				rig.bones[id].virtual = true
				rigIds[name] = id
			end
			h = E.Roblox.toEditable(E.Primitives.box(), { rig = rig })
			local boneIds = {}
			for name, id in rigIds do
				boneIds[name] = h.boneIds[id]
			end
			local poses = {
				JawDrop = { Jaw = CFrame.new(0, -0.1, 0) },
				Pucker = { LeftLip = CFrame.new(0.02, 0, -0.03), RightLip = CFrame.new(-0.02, 0, -0.03) },
			}
			local count, accepted, posed, rejected = F.write(h.editable, boneIds, poses, {
				{ aus = { "JawDrop", "Pucker" }, bones = { Jaw = CFrame.new(0, -0.05, 0) } },
				{ aus = { "JawDrop", "LeftEyeClosed" }, bones = {} },
			})
			assert(count == 2 and posed == 3, "two poses over three bones")
			assert(accepted == 1 and #rejected == 1, "one corrective accepted")
			assert(string.find(rejected[1], "JawDrop+LeftEyeClosed: missing base pose", 1, true), rejected[1])
			assert(#h.editable:GetFacsPoses() == 2, "both poses stored")
		end)
		if h then
			h.editable:Destroy()
		end
		assert(ok, err)
	end)
	return report
end
