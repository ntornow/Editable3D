-- Memory: finds and frees the EditableMeshes and EditableImages an instance tree displays through
-- Content properties. SurfaceAppearance maps are left out (Look shares one map across many parts).
-- Engine-only. A destroyed EditableImage reads as 1x1 and a destroyed EditableMesh as empty.
local harness = require(script.Parent.TestHarness)
return function(E)
	local report, test = harness()
	test("Memory finds a tree's editables outside SurfaceAppearances and frees them", function()
		local folder = Instance.new("Folder")
		local handle, kept
		local ok, err = pcall(function()
			local service = game:GetService("AssetService")
			handle = E.Roblox.toEditable(E.Primitives.box())
			local part = E.Roblox.createPart(handle, { parent = folder })
			local texture = service:CreateEditableImage({ Size = Vector2.new(2, 2) })
			part.TextureContent = Content.fromObject(texture)
			local label = Instance.new("ImageLabel")
			local icon = service:CreateEditableImage({ Size = Vector2.new(2, 2) })
			label.ImageContent = Content.fromObject(icon)
			label.Parent = folder
			kept = service:CreateEditableImage({ Size = Vector2.new(2, 2) })
			local surface = Instance.new("SurfaceAppearance")
			surface.RoughnessMapContent = Content.fromObject(kept)
			surface.Parent = part
			-- the root itself is scanned too
			assert(#E.Memory.editablesUnder(part) == 2, "a part's mesh and texture")
			local found = E.Memory.editablesUnder(folder)
			local set = {}
			for _, object in found do
				set[object] = true
			end
			assert(#found == 3 and set[handle.editable] and set[texture] and set[icon], "mesh, texture, icon")
			assert(not set[kept], "SurfaceAppearance maps are left alone")
			assert(E.Memory.release(folder, true) == 3, "three freed")
			assert(part.Parent == nil and label.Parent == nil, "the tree is destroyed")
			assert(texture.Size == Vector2.one and icon.Size == Vector2.one, "images freed")
			assert(#handle.editable:GetVertices() == 0, "mesh freed")
			assert(kept.Size == Vector2.new(2, 2), "the shared map is kept")
		end)
		folder:Destroy()
		if kept then
			kept:Destroy()
		end
		if handle and not ok then
			handle.editable:Destroy()
		end
		assert(ok, err)
	end)
	return report
end
