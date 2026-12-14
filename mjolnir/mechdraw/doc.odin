// Mech drawing: the pieces of every mech (mjolnir mech) at once. Add each mech's placed pieces to a
// Drawer every tick, then stage it: one instanced draw per unit mesh, into every camera and casting
// shadows, faces lit flat in three tones of their colour.
package mechdraw

// Layer 4: composites

// Internals: the drawer (draw.odin) and its shader (mech.slang).
