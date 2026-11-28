# Editing published parts in Studio

A published MeshPart stores its mesh and its SurfaceAppearance maps as uploaded assets. Editing one is a round trip: read the asset back into an authoring `Mesh` or `Texture`, build an editable preview beside or in place of the part, then publish the preview (or revert it) and free the editables. The functions below do that round trip for whole sets of parts: chunked meshes, many parts sharing one colour map, or a model rebuilt from offline data. Everything here runs in Studio's Edit context. Publishing contracts (transactions, verification, resume ledgers) are in [PRODUCTION.md](PRODUCTION.md); the point maps used with `Roblox.reshape` are in [DEFORMATION.md](DEFORMATION.md#point-maps-for-read-back-and-published-meshes).

## Reading parts back

`Roblox.fromPart(part, {space})` returns the part's mesh as an authoring `Mesh`. `space = "world"` (default) applies the part's size scale and CFrame and maps the stored corner normals through the transform; `"mesh"` keeps the stored coordinates. An unpublished part (EditableMesh content) is read in place.

A published mesh comes back with one vertex per triangle corner: its UV and normal seams are split everywhere, and vertex ids do not survive an upload. Weld it (`Topology.weld`) before anything that walks neighbours, and recompute normals over all the parts cut from one surface together (`Normals.unify`), never per part, or chunk boundaries show. `Topology.componentLabels(mesh, {tolerance})` labels the connected pieces of such a soup without rebuilding it.

## Where a part draws its mesh

Measured in Studio (2026-11-26):

1. A MeshPart made from an EditableMesh (`AssetService:CreateMeshPartAsync(Content.fromObject(editable))`) draws the vertices at the mesh's own coordinates relative to the part's CFrame. Nothing is re-centred. Its `Size` is still the size of the bounds, so the part's box is centred on the part's position, not on the drawn mesh. A triangle at x 10 to 12 drew 11 studs from its part.
2. A mesh uploaded with `AssetService:CreateAssetAsync` draws the same way, both as a MeshPart (`CreateMeshPartAsync(Content.fromAssetId(id))`) and as a SpecialMesh FileMesh at Scale 1. Precise collision follows the drawn mesh.
3. Studio's AI texture tool (the MCP `generate_texture`) works differently. It replaces each MeshPart's mesh with a re-UV'd copy re-centred on its bounds, and moves the part by the bounds' centre, so nothing moves on screen. Texturing a Model gives all its MeshParts one shared atlas: one SurfaceAppearance ColorMap, RoughnessMap and MetalnessMap id across the pieces.

Editable3D centres its own meshes. `Roblox.toEditable` writes the vertices relative to their bounds centre, and `Roblox.createPart` puts the part there, so the box is the bounds and published meshes are centred. From 0.123, `Roblox.update` keeps an unrigged mesh centred on its new bounds and moves the part with it. Before, an update that moved the bounds left the drawn mesh displaced by that shift. A mesh built another way is raw: an EditableMesh filled at its own coordinates, or a mesh uploaded from one. It draws in place only when the part is at its build origin.

`Roblox.placement(lo, hi, frame?, {centred?, scale?})` gives the placement for both cases. `lo` and `hi` are the mesh's bounds in the coordinates it was built in, and `frame` is where those coordinates are (default identity). Pass `centred = true` for meshes from `Roblox.toEditable` or `Roblox.publish`, and for meshes the texture tool has re-centred.

| Field | Use |
| --- | --- |
| `meshPart = {CFrame, Size}` | A MeshPart showing the mesh: at `frame` for a raw mesh, at the bounds centre for a centred one. |
| `part = {CFrame, Size}`, `specialMesh = {Offset, Scale}` | A Part whose box is the bounds, holding a SpecialMesh FileMesh. `Offset` is minus the centre for a raw mesh and zero for a centred one. |
| `centre`, `size`, `boxOnBounds` | The bounds centre in built coordinates, the scaled size, and whether the MeshPart's box is the bounds. For a raw mesh it is only when the bounds are centred on the build origin. |

`scale`, a number or a Vector3, scales the built coordinates about the frame's origin. For MeshParts it assumes that the engine multiplies stored coordinates by `Size / MeshSize`, which is how `Roblox.fromPart` reads parts back. The three facts above were measured at scale 1.

```lua
-- a turret built about its ring centre and uploaded raw, then re-centred by the texture tool
local lo, hi = turretMesh:bounds()
local ring = hull.CFrame * CFrame.new(0, deckY, ringZ)
local p = E.Roblox.placement(lo, hi, ring, { centred = true })
turret.CFrame, turret.Size = p.meshPart.CFrame, p.meshPart.Size
-- and back: the build frame of a part the texture tool re-centred
local built = turret.CFrame * CFrame.new(-p.centre)
```

## Reshaping geometry

`Roblox.reshape(parts, map?, options?)` reshapes parts as a preview and returns `{entries, publish, revert}`:

1. Each part is read back in world space.
2. Every vertex goes through `map(position, part, piece?)` (a world-space point map; nil keeps positions).
3. Normals are re-derived across all the parts together (`Normals.unify` with `angle` in radians, default `math.rad(75)`, and `tolerance` 1e-3; `unify = false` skips it), so seams between chunks stay smooth. A smaller `angle` keeps sharp edges sharp (a ridge whose faces meet at 40 degrees stays two-toned at `math.rad(30)`).
4. A new bundle with the part's material, colour, DoubleSided and SurfaceAppearance is shown in the part's parent, and the original is hidden.

`:publish(metadata, options)` uploads each bundle and puts it in the original's place (a single-part holder model of the same name is replaced whole). `metadata` is a table, whose `Name` gets `" <part name>"` appended (trimmed to 50 characters), or a function of the part. `:revert()` restores the originals. Report rows are keyed by part name in `published` and `failures`; `parts` lists every entry in order.

Options:

| Option | Effect |
| --- | --- |
| `edit = function(mesh) -> mesh` | All parts are read back, joined and welded (`weld`, default 1e-3) into ONE mesh; `edit` returns it with moved vertices (same ids), and every part's vertices take their welded vertex's new position. Neighbourhood edits (`Sculpt.smooth` with a mask, `Sculpt.fair`, `Sculpt.brush`, `Deform.mapComponents`) then cross part seams without opening cracks. `map` applies on top. |
| `components = true` | `map` receives a third argument: the vertex's connected piece of its part (`Topology.componentLabels`, welded within `weld`, default 1e-4) as `{index, centroid, count, min, max}`. Transform pieces whole by their own piece, never by the nearest axis: pieces whose bases overlap would trade vertices. |
| `keep(centroid, part) -> boolean` | Trims faces: a face whose ORIGINAL centroid fails is removed; surviving faces keep their UVs and textures. A part that loses every face gets no preview, stays hidden (`entry.removed`) and is destroyed when the publish succeeds for every other part. |
| `changedOnly = true` | Parts that no vertex of moved more than `epsilon` (default 1e-5) are left alone: no preview, no publish, `unchanged = true` on their entry and report row. They still join the normal unification, so changed neighbours keep matching seam normals. A local edit of a chunked mesh rebuilds and uploads only the chunks it touches. |
| `maxTriangles`, `collisionFidelity` | Passed to the rebuilt bundles (defaults 18000 and Box). |

Point maps for `map` and `edit` (section scaling, cylindrical remaps, per-piece segment maps, tables of moves computed offline) are described in [DEFORMATION.md](DEFORMATION.md#point-maps-for-read-back-and-published-meshes). A table of per-vertex moves computed outside Luau (a relaxation or fit on exported geometry) applies with `Deform.moveTable` as `map`, together with `changedOnly`.

Moving a part rigidly needs no reshape: set `part.CFrame` (store the previous one, for example in an attribute).

## Cutting openings in a native mesh

`Roblox.punchOpenings(editable, walls, options?)` cuts rectangular openings (windows, doors, firing slits) through the wall faces of a native `EditableMesh`, in place. It is meant for meshes you did not build here, such as generated buildings, so it never validates, welds or re-normals the mesh. Open and non-manifold meshes are cut as they are.

A face that crosses an opening is clipped, not dropped. Its parts outside the openings are rebuilt as new triangles, and their positions, UVs, normals and colours (with alpha) are interpolated from the face's own corners. Authored normals and texture seams survive, and a wall made of a few large triangles still gets a clean rectangular hole. The new corners are not shared with neighbouring faces; their positions coincide.

Each wall is `{origin, normal, up?, openings, front?, behind?, facing?}`, in the mesh's own coordinates:

| Field | Meaning |
| --- | --- |
| `origin`, `normal` | A point on the wall's plane, and the direction out of the wall. |
| `up` | The wall's v axis before it is made perpendicular to the normal (default +Y). u is `v:Cross(normal)`, so on a wall facing -Z, u runs toward -X. |
| `openings` | Rectangles `{lo = Vector2, hi = Vector2}` in (u, v), measured from `origin`. |
| `front`, `behind` | The depth band: a face belongs to the first wall whose band holds all three of its corners, from `front` (default 0.9) in front of the plane to `behind` (default `front`) behind it. Frames and sills that stand proud of the wall stay. |
| `facing` | When true, only faces turned along the normal (abs(n . normal) > 0.5) are cut. Use it for modelled pockets, slits with a closed back: the back and the wall's inner face go, and the pocket's floor, ceiling and sides stay and line the opening. A symmetric band without it also eats those, and anything else steep in the band. |

`options.minArea` (default 1e-6, in squared mesh units) drops slivers. The report gives `faces` (looked at), `clipped`, `added`, and the ids in `removed` and `created`. Faces that are not triangles, and faces seen edge-on from the wall, are left alone.

In-experience `EditableMesh`es are fixed-size and refuse `RemoveFace`. Cut in Studio's Edit mode on `AssetService:CreateEditableMeshAsync(content, {FixedSize = false})`, publish the result with `CreateAssetAsync`, then apply it with `MeshPart:ApplyMesh`. Note that `ApplyMesh` also copies the source part's `TextureID`, which is empty for a fresh part, so set the texture again afterwards.

```lua
local em = AssetService:CreateEditableMeshAsync(Content.fromUri(part.MeshID), { FixedSize = false })
E.Roblox.punchOpenings(em, {
	{ origin = Vector3.new(0, 0, -4.1), normal = -Vector3.zAxis, openings = {
		{ lo = Vector2.new(-0.6, -1.2), hi = Vector2.new(0.6, 1.4) }, -- a door
	} },
	-- a bunker's slit: a pocket with a closed back, 1.5 deep in a 3-stud wall
	{ origin = Vector3.new(0, 0.8, 6.2), normal = Vector3.zAxis, behind = 3.6, facing = true, openings = {
		{ lo = Vector2.new(-1.9, -0.25), hi = Vector2.new(1.9, 0.25) },
	} },
})
```

`EditableOpenings.outsideRectangle(polygon, lo, hi, minArea?)` is the 2D step on its own: the parts of a convex polygon (`{Vector2}`) outside a rectangle, as up to four convex pieces in the polygon's winding.

## Re-texturing

Each of these leaves meshes untouched, writes new EditableImage colour (or normal) maps for the parts, shows them on new SurfaceAppearances, and returns a handle with `images` and `revert()`. Parts that share a colour map are read back, joined and processed together in that map's UV space. Publish the result with `Roblox.publishMaterials(parts, metadata, options)`, which uploads only the editable maps of the parts and keeps their meshes.

| Function | What it writes |
| --- | --- |
| `modulateColor(parts, factor, options)` | `colour × factor(position, normal, current)`, a number or a per-channel `Color3`, rasterized in the map's UV space and padded by `padding` texels (default 6). Texels it does not cover stay byte-identical. Returns `changed`, the texels written. |
| `rebake(parts, shader, options)` | A full re-bake of each part's own UVs from `shader(position, normal, part, ctx, previous) -> (Color3, alpha?)`. `previous` is the part's current colour map read back as a `Texture`, so a shader can modulate it with `previous:sample(ctx.uv)`. Returns a handle whose `:publish(metadata, options)` uploads the maps. |
| `localContrast(parts, options)` | Compresses (`strength > 0`) or expands (`< 0`) baked shading by scale, in world space. Pass 1 averages texel luminance into cells of `cell` studs (0.25) and coarse cells of `coarse` studs (1), bucketed by the normal's dominant axis. Pass 2 multiplies each texel by `(m2/m1)^strength · (m3/m2)^broadStrength`, clamped to `[minFactor, maxFactor]`, with the means interpolated between cell centres. Detail finer than a cell is kept. |
| `fillColor(parts, weight, options)` | Inpaints a region (`weight(position, normal)`: 0 outside, 1 inside, soft between) from its surroundings. The fill is the inverse-distance-squared mean of outside cells (`cell` 0.05) within `reach` (0.6) studs, interpolated between cell centres; region texels become `lerp(colour, fill, weight)`. Use it to remove a painted feature before new shading goes on. |
| `bakeCavity(parts, options)` | Darkens concave creases and lightens ridges from the welded surface's curvature (`strength`, `ridge`, `scale`, `radius`, `smooth`), so folds read under lighting without ambient occlusion. Keep `radius` near the mesh's vertex spacing: a wide one blurs fine grooves away. |
| `bakeNormalMap(parts, normal, options)` | A normal map from a world-space shading normal per texel (`normal(position, meshNormal)`, nil leaves it flat), at the colour map's size or `options.size`. A published colour map paired with an editable normal map renders white, so the preview carries an editable copy of the colour map, and `publishMaterials` uploads both. |

Studio's texture tool gives all the MeshParts of a Model one shared atlas, so these passes read those parts back and process them together. Its maps are 4096 x 4096. To work on one at the 1024 x 1024 size Editable3D bakes at:

1. Read its pixels with `CreateEditableImageAsync` and `ReadPixelsBuffer`.
2. Call `Texture.downsampleRGBA8(4096, 4096, pixels, 4, true)`. Passing `true` averages colour in linear light; average roughness and metalness maps as stored.
3. Write the result into a new 1024 EditableImage, on a fresh SurfaceAppearance that keeps the other maps.
4. Run the passes on that image. `publishMaterials` then uploads the smaller map.

All of them take the common limits (`maxSeconds`, `maxWork`, `maxBytes`, `checkpoint`, `cancelled`, `maxTriangles`; see [PRODUCTION.md](PRODUCTION.md)). Over many parts, pass a long `maxSeconds` and a yielding `checkpoint` (`function() task.wait() end`), or run them in a task, so Studio stays responsive.

Judge the result after publishing. An EditableImage copy of a published map renders brighter than the asset itself, so a preview looks lighter than its published neighbours. A map published moments ago can render white for up to a minute while it loads. Measure statistics (contrast, brightness) on published maps, never while a pass is partly applied.

## New parts from offline data

`Roblox.gridModel(rows, options)` builds textured parts from a grid of points with per-vertex data, the usual output of an offline fit (a height field sampled on rows and columns, a lofted sheet):

- `Topology.gridSectors` cuts the grid into column sectors (`sectors`, 1-based column boundaries), each with its own UV rectangle and map.
- Each sector becomes a `bakedModel` whose `color(ctx, {row, column})` and optional `normal(ctx, {row, column})` shaders receive the texel's fractional grid position. Read per-vertex tables (shade, occlusion, fold normals) there with `Bake.gridSample(values, row, column)`.
- `vertexNormal(r, c, position)` supplies whole-grid normals, so sectors join without seams. `padding` (8) keeps the UV islands inside each map's border; SurfaceAppearance maps wrap, so islands touching the border show thin lines along seams.

It returns one bundle per sector, named `name .. k` (default `"Grid" .. k`).

`Bake.transfer(target, source, texture, width, height, options)` carries a texture onto a rebuilt mesh with a new topology, UV layout or domain. Each target texel goes to its closest point on `source`, whose corner UVs are interpolated and sampled. `options.map` carries target positions into the source's space; `options.factor(ctx, colour, hit)` re-shades a sample; texels farther than `maxDistance` stay uncovered for `padding` to fill.

## Replacing parts: stage, publish, revert

`Roblox.stage(bundles, replaced)` shows new bundles (keyed by name) in place of existing parts, which are hidden. Parent each bundle's model yourself, and list its EditableImages in `bundle.images` so they are released. `:publish(metadata, options)` publishes every bundle with `Roblox.publishInChunks`; only when all of them commit are the replaced parts destroyed (with any Model they leave empty), and the committed bundles' editables released. A failure leaves the previews and the hidden parts as they are; rerun with the same resume ledger to finish. `:revert()` destroys the uncommitted bundles and shows the replaced parts again. `metadata` is a table (its `Name` suffixed with the key, cut to 50 characters) or `function(key, bundle)`.

A resume ledger refuses an object it published earlier whose content has changed since (edited, or destroyed: a destroyed EditableImage reads as 1×1). The error starts `Resume source changed`. Publish a new object, or use a fresh ledger for new content.

## Memory: release and sweep

Editables count against the engine's editable memory budget. Past it, new textures render white although their pixels read back correctly, so free editables as soon as their parts render published assets:

- `Roblox.release(bundle)` frees a published bundle's editables without touching its model. A reshape keeps one bundle per entry (`entries[i].bundle`).
- `Roblox.sweep(value, options)` destroys the editables reachable from `value` (keys and values of nested tables, to `depth` 8) that nothing displays (`Roblox.liveEditables(roots)`). `keep` lists editables, or tables holding them, that a session reuses without displaying them (shared material maps, templates). `dryRun` only counts. The report counts `destroyed`, `kept`, `tables`, and `stale`: editables an earlier sweep destroyed that `value` still references, neither destroyed nor counted again.
- `Roblox.liveEditables(roots?)` lists the editables that instances display: MeshPart mesh and texture, SurfaceAppearance maps, Decal/Texture and image GUI content. Roots default to Workspace, ServerStorage, ReplicatedStorage, Lighting and StarterGui.
- `Memory.editablesUnder(root)` lists the editables a tree references through MeshPart mesh and texture, wrap cage, Decal/Texture colour map and image GUI content, including `root` itself. SurfaceAppearance maps are left out, because `Look` shares one flat map across many parts. `Memory.release(root, destroyTree?)` destroys them and returns how many. With `destroyTree`, the tree goes first: freeing a skinned mesh's editable while its part was still live left a stale render proxy, a "ghost" body that no longer existed in the DataModel.

To check that a place no longer depends on editables, scan its instances for content with `SourceType == Enum.ContentSourceType.Object`, or count `Roblox.liveEditables({game})`: both should be empty once everything is published.
