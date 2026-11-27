--!strict
-- Editable3D.Memory: Studio caps total EditableMesh/EditableImage memory, and once the budget is
-- exhausted new editable-backed parts silently render nothing. These helpers find and free every
-- editable object an instance tree references through Content properties.
local Memory = {}

local CONTENT_PROPS: { [string]: { string } } = {
	MeshPart = { "MeshContent", "TextureContent" },
	WrapTarget = { "CageMeshContent" },
	WrapLayer = { "CageMeshContent", "ReferenceMeshContent" },
	ImageLabel = { "ImageContent" },
	ImageButton = { "ImageContent" },
	Decal = { "ColorMapContent" },
	Texture = { "ColorMapContent" },
}

-- SurfaceAppearance maps are excluded: Look shares one flat map across many parts.
-- Returns every EditableMesh / EditableImage referenced under `root` (including root).
function Memory.editablesUnder(root: Instance): { Object }
	local found: { [Object]: boolean } = {}
	local list: { Object } = {}
	local function scan(inst: Instance)
		for className, props in CONTENT_PROPS do
			if inst:IsA(className) then
				for _, prop in props do
					local ok, content = pcall(function()
						return (inst :: any)[prop]
					end)
					if ok and typeof(content) == "Content" then
						local obj = content.Object
						if obj and not found[obj] then
							found[obj] = true
							table.insert(list, obj)
						end
					end
				end
			end
		end
	end
	scan(root)
	for _, d in root:GetDescendants() do
		scan(d)
	end
	return list
end

-- Destroys the editables referenced under `root`, then (optionally) the tree itself.
-- Returns the number of editables freed.
-- The tree goes first: freeing a skinned mesh's editable while its part is still live can leave a
-- stale render proxy behind (a "ghost" body that no longer exists in the DataModel).
function Memory.release(root: Instance, destroyTree: boolean?): number
	local list = Memory.editablesUnder(root)
	if destroyTree then
		root:Destroy()
		task.wait()
	end
	for _, obj in list do
		pcall(function()
			(obj :: any):Destroy()
		end)
	end
	return #list
end

return Memory
