// 3D math and CPU geometry with no GPU or engine state: build meshes (make_cube, make_lathe,
// mesh_merge), shape them (mesh_ops.odin) or describe them as data (Recipe), test rays and bounds
// against shapes, and query a BVH; pass the results to render, physics or navigation. noise.odin
// gives seeded hashes (the same as render's shader/noise.slang).
package geometry

// Layer 0: core
