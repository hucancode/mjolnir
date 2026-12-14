// Mechs: bodies bolted together from hundreds of rigid primitive pieces on a tree of joints, moved by
// code rather than skinned. A Rig is the tree (frames, each turning or sliding on its values) and the
// pieces riding it (a unit mesh, a seat, a colour). Each tick: fill the values (your own procedural
// motion, a drag for follow-through, a gait for legs), place the frames (frames_world, a track for a
// chain riding a path), place the pieces (pieces_world, or assemble while one builds itself), and draw
// every mech's pieces at once with a Drawer: one instanced draw per unit mesh, casting shadows.
package mech

// Layer 3: glue

// Internals: the tables and their building (rig.odin); joint and frame placement (pose.odin); the
// motion blocks, one file each (drag.odin, track.odin, gait.odin); a body flying together out of
// its scattered pieces (assembly.odin); the instanced draw (draw.odin, mech.slang).
