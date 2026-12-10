// Ribbons: strips pinned at one end to something that moves (a missile, a blade's tip, a kite) with
// the rest trailing behind. They swing through turns, sag under their weight, flutter, and once
// released fall away and fade out. Unlike geometry.Chain they simulate in fixed substeps and never
// snap back when the head jumps. Create a Ribbon (how one moves and looks), spawn ribbons of it,
// pin each to its head every tick, step, and stage_draw. Each is a camera-facing strip drawn by a
// built-in Style (plain, fire, electric, frost, smoke) or a shader of yours written against
// ribbon.slang.
package ribbon

// Layer 3: glue
