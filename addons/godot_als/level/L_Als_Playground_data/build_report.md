# Build report: L_Als_Playground

Scene `res://addons/godot_als/level/L_Als_Playground.tscn`, written in 2.6 s: **3.7 MB** (estimated 370.9 MB).

This is the readable version of `build_report.json` next to it. When you report a problem, attach the JSON.

## Godot project adjustments

- Preserved the level’s per-object material parameters and shared identical material resources.
- Added a Marker3D at the Unreal PlayerStart position and facing direction.
- Replaced the five Unreal basic cubes with a one-meter Godot BoxMesh, using the exported transforms, material overrides, and box collision.
- Used UE2GD’s procedural sky for the legacy Unreal sky sphere.
- The counts below describe UE2GD’s export before Godot project adjustments.

## Needs attention

Nothing failed, and there were no warnings.

## Size

| Part | Written | Estimated | Difference |
|---|---|---|---|
| Textures | 999.6 KB | 355.3 MB | -100% |
| Meshes | 377.2 KB | 809.2 KB | -53% |
| Materials | 495.1 KB | 165.4 KB | +199% |
| Scene | 179.2 KB | 46.9 KB | +282% |
| Landscapes | 1.6 MB | 14.6 MB | -89% |
| **Total** | **3.7 MB** | 370.9 MB | -99% |

Sizes are on disk and include reused (unchanged) assets. Godot's import cache isn't counted.

## Exported

- **Materials:** 154 exported, 0 reused; 151 translated into shaders, 1 grid material given prototype textures.
- **Textures:** 3 files (2 WEBP, 1 PNG).
- **Meshes:** 21 exported, 0 reused; 26,852 vertices, 10,501 triangles.
- **Collision:** 14 simple shapes, 7 exact, as they have no simple collision.
- **Landscapes:** 1 (1 mesh chunk).
- **Scene:** 169 nodes, 1 lights.

## Time

| Step | Took |
|---|---|
| Loading textures for the bake | under 0.1 s |
| Material bakes | 1.0 s |
| Meshes and textures | 0.2 s |
| Landscapes | 1.4 s |
| **Whole export** | **2.6 s** |

## Left out

Actor and component types with no Godot counterpart yet (the wiki's Actor support page lists them all): CapsuleComponent x8, Brush x1, NavMeshBoundsVolume x1.

Skipped: skeletal meshes x21.

## Settings

| Setting | Value |
|---|---|
| Mesh compression | Lossless |
| Generate LODs | On |
| Collision | Unreal's simple collision |
| Physics bodies | On |
| Mesh origins | Keep Unreal pivots |
| Max texture size | 2048 |
| Texture quality | 90 |
| Static mesh actor materials | UE2GD shader |
| Water | Realistic |
| World environment | Simulate unreal |
| Sky | Sky++ |
| Camera attributes | Simulate unreal |
| Fog | Exponential height fog |
| Tonemap | AgX |
| Glow | On |
| Ambient occlusion | On |
| Screen-space reflections | On |
| Global illumination | On |
| Contrast and saturation | On |
| Directional light | Simulate unreal |
| Particle systems | Off |
| Niagara template prefabs | Off |
| Placeholders | Off |
| Cables | Static rest mesh |
| Splines | Static rest mesh |
| Reset world origin | Off |
| Skeletal meshes | Off |
| Bone map | UE5 Mannequin |
| Landscapes | Mesh |
| Landscape LODs | Fast |
| Paint feather (m) | 1 |
| Foliage and instanced meshes | On |
| Foliage in unloaded cells | On |
| Sway in the wind | None |
| Sway strength | 0.1 |
| Sway speed | 1 |
| Branch sway | 0.04 |
| Leaf flutter | 0.006 |
| Landscape grass | On |
| Grass density (%) | 100 |
| Max grass instances per mesh | 250000 |
| nanite_meshes | Balanced |
