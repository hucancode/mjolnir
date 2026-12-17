// Mechs: bodies bolted together from hundreds of rigid primitives on a tree of bones, moved by keyed clips rather than
// skinned. A Rig is what a .mech file holds and a Blender armature shows one for one: bones, the nodes (unit meshes)
// following them, the channels turning or sliding them, drivers setting channels from others, and clips keyed on them.
// Each tick: mix the clips into the channels, override any channel from code (a control's), rig_drive, bones_world,
// nodes_world (or assemble while one builds itself), and draw every mech's nodes at once (mechdraw).
package mech

// Layer 3: glue

// Internals: the rig and its building (rig.odin), its file (file.odin); unit meshes (unit.odin); keyed curves and clips
// (curve.odin, play.odin) and their mixing (mix.odin); driver expressions (expr.odin); placing bones and nodes (pose.odin); a
// chain riding a path (track.odin); a body flying together out of its scattered nodes (assembly.odin).
