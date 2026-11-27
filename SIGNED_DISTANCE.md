# Signed-distance modelling

`E.SDF` builds solids from signed-distance primitives: round cones (limbs), ellipsoids (masses) and rounded boxes. Each primitive names the bone that owns it, so one set of primitives drives both the surface (a smooth-union field) and the skin weights (influences). `SDF.mesh` turns a field into a clean, smooth-shaded mesh. Distances are in studs; negative is inside.

```lua
local S = E.SDF
local body = {
    S.ellipsoid(Vector3.zero, Vector3.new(1, 1.4, 0.9), { bone = "Torso", k = 0.2 }),
    S.cone(Vector3.new(0, 1.3, 0), Vector3.new(0, 2.1, 0), 0.35, 0.3, { bone = "Neck" }),
    S.ellipsoid(Vector3.new(0, 2.6, 0), Vector3.new(0.6, 0.7, 0.6), { bone = "Head" }),
}
local field = S.field(body, 0.15)
local mesh = S.mesh(field, Vector3.new(-1.5, -1.8, -1.5), Vector3.new(1.5, 3.5, 1.5), 0.08, { targetFaces = 3000 })
for id, p in mesh.vertices do
    mesh.weights[id] = S.influences(body, p, 0.1, 4) -- bone name -> weight
end
```

## Primitives

| Constructor | Shape |
| --- | --- |
| `SDF.cone(a, b, r1, r2, props)` | Round cone from `a` (radius `r1`) to `b` (radius `r2`); equal radii give a capsule. Exact distance. |
| `SDF.ellipsoid(frame or position, radii, props)` | Ellipsoid with semi-axes `radii` in `frame`. |
| `SDF.box(frame or position, half, rounding, props)` | Box with half-extents `half` and edges rounded by `rounding`. Exact distance. |

`props` is copied onto the primitive. The fields the module reads are `bone` (the owner, for influences), `k` (this primitive's smooth-union radius; the field's default otherwise), `soft` (its skin-weight falloff) and `bias` (added to its distance when weighting). Other fields, such as meshing groups, are kept for the caller. Each primitive also records a bounding sphere, `center` and `radius`. `SDF.eval(prim, p)` gives its distance at `p`.

The ellipsoid uses the `k0 (k0 - 1) / k1` estimate. It is exact on the surface and along the axes, and smaller than the true distance far from the surface.

## Fields

- `SDF.field(prims, defaultK)` returns a function of a point: the smooth union of the primitives (polynomial smooth min), folded in order of decreasing radius. It sorts `prims` in place. A primitive whose bounding sphere is farther than the running distance plus its blend radius is skipped. That skip is exact for cones and boxes. Because the ellipsoid estimate can fall below the bounding-sphere distance far from the surface, values far from the surface can exceed the full smooth union. Signs, and values near the zero set, are unaffected: within 0.1 of a body's surface they matched the full union exactly in 1,190 samples.
- `SDF.smin(a, b, k)`, `SDF.smoothSub(d1, d2, k)` (carves `d2` out of `d1` with blend radius `k`) and `SDF.smoothstep(x, a, b)` are the blend helpers. `SDF.gradient(field, p, h?)` takes central differences (step 0.002).
- `SDF.shell(base, thickness, inset?)` makes a layer, such as hair or cloth, from `inset` (default 0.006) under the base surface to `thickness(p)` above it. Where the thickness is zero or less there is no layer.
- `SDF.accelerate(field, coarse, lipschitz?)` caches the field on a coarse lattice, built lazily. A query whose nearest node is farther from the surface than the node spacing allows (with a margin scaled by `lipschitz`, default 1.25) takes the cached value, which has the right sign. Nearer queries call the field. Meshing cost then follows the surface area instead of the volume. The cache is keyed by Vector3. In the engine equal vectors share a key; under Lune they do not, so headless runs give the same values without the speed-up.
- `SDF.lidRims(q, R, upper, lower, tUpper, tLower)` gives the distance to rounded tubes along the front arc of each eyelid margin. The lids are planes through the eye centre tilted by `upper` and `lower` about X, the eye has radius `R`, and the tube radii are `tUpper` and `tLower`, fading toward the corners. The back of the eye (+Z) has no rim.

## Skin influences

`SDF.influences(prims, p, defaultSoft, maxInfluences)` takes a softmax over the primitives' distances at `p`. Each primitive's `soft` (or `defaultSoft`) scales its falloff and `bias` offsets it, and each primitive votes for its owner bone. The function returns up to `maxInfluences` bones as `{[bone] = weight}`. Weights are normalized over those bones and then weights below 0.01 are dropped, so the remainder can sum to a little under 1. `Roblox.toEditable` normalizes skin weights when it writes them.

## Meshing

`SDF.mesh(field, lo, hi, cell, options?)` snaps the bounds to the `cell` grid and meshes the zero set with `Remesh.fromField`. Unless `coarse = false`, the field is first wrapped in `SDF.accelerate` with `coarse = 4 * cell`. The other options are:

- `keep(centroid)` drops faces before decimation.
- `targetFaces` decimates the mesh with [FastDecimate](SIMPLIFICATION.md#fast-decimation-fastdecimate).

The mesh is then projected back onto the zero set (`SDF.conform` with `maxMove = cell`) and cleaned (`SDF.clean`). Budgets default to `maxCells = 4,000,000` and `maxFaces = maxVertices = 1,500,000`. Meshing yields every two layers.

- `SDF.conform(mesh, field, {step, iterations, maxMove})` moves each vertex onto the zero set by Newton steps along the gradient (default 3 iterations, step 0.002). A vertex that would move farther than `maxMove` (default 0.02) stays. Every corner then gets the field's gradient as its normal. It changes and returns the mesh.
- `SDF.clean(mesh, minArea?)` removes faces smaller than `minArea` (default 1e-10), and the vertices only they used.

`Remesh.fromField` can leave small holes and non-manifold edges where the surface passes within about 1e-7 of a lattice sample. A unit sphere meshed at cell 0.1 leaks, while at cell 0.08 it is closed. Check `mesh:validate().closed` before relying on a closed result. A slightly different cell size usually avoids the leak.
