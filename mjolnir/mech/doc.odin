// Mechs: bodies bolted together from hundreds of rigid primitive pieces on a tree of joints, moved by
// code rather than skinned. A Rig is the tree (frames, each turning or sliding on its values) and the
// pieces riding it (a unit mesh, a seat, a colour). Each tick: fill the values (your own procedural
// motion, a drag for follow-through, a gait for legs), place the frames (frames_world, a track for a
// chain riding a path), place the pieces (pieces_world, or assemble while one builds itself), and draw
// every mech's pieces at once (mechdraw).
// A mech can be authored in Blender (tools/blender) as a .mech file: model_load it, model_build its Body, and play its hand-keyed
// clips (clip_bind, clip_sample) onto the values.
package mech

// Layer 3: glue

// Internals: the tables and their building (rig.odin); an authored Model, its file and its build into a Body (model.odin, file.odin,
// build.odin, seat.odin, mirror.odin, stance.odin, unit.odin); hand-keyed curves and clips (curve.odin, play.odin); joint hardware (joint.odin); frame placement and
// the rig as an animation pose (pose.odin); the motion blocks, one file each (drag.odin, track.odin, gait.odin); a body flying together out of
// its scattered pieces (assembly.odin).
