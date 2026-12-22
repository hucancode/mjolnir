// Mechs: bodies bolted together from hundreds of rigid primitives on a tree of pieces, moved by keyed clips rather than skinned.
// Each tick: mix the clips into the pose values, override any from code, rig_drive, rig_solve (controls), feet_plant (legs that stand), pieces_world, nodes_world, then draw (mechdraw).
package mech

// Layer 2: systems
