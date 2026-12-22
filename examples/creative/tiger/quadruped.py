import math
import sys

import bmesh
import bpy
from mathutils import Euler, Matrix, Vector
from mathutils.geometry import interpolate_bezier

OUT = sys.argv[sys.argv.index("--") + 1]

WORKSPACES = {"Layout", "Animation", "Scripting"}
CYCLE = 32
STRIDE = 0.8
STANCE = 22
GROUND = 0.028
CENTER = Vector((0, 0, 0.62))
PELVIS = CENTER + Vector((0, 0.33, 0.1))
# the pelvis bone rises from the back of the rump to the hip socket, where the tail and hind girdle grow from
RUMP = PELVIS + Vector((0, 0.1, -0.12))
WITHERS = CENTER + Vector((0, -0.4, 0.1))
# the spine follows a curve through the hips, belly and shoulders controls: raise the hips or shoulders on their own,
# lift or drop the belly to arch the back
SPINE_CONTROLS = [("hips", PELVIS), ("belly", CENTER), ("shoulders", WITHERS)]
# the head chain runs straight from the neck to the nose and bends to aim the muzzle at the look control, this far
# ahead of the nose, holding its aim while the trunk turns under it. Each joint turns at most this far (pitch, yaw in
# degrees) and this stiffly, so the head turns mostly on the neck and keeps its shape
LOOK_AHEAD = 0.3
HEAD_AIM = {"head": (45, 60, 0.0), "skull": (10, 10, 0.6), "cranium": (10, 10, 0.8), "muzzle": (10, 10, 0.8)}
HEAD_BASE = CENTER + Vector((0, -0.58, 0.24))
# the head's frame: forward along y, up along z, so x points to the animal's right
FACE_FRAME = Matrix.Translation(HEAD_BASE) @ Matrix(((-1, 0, 0), (0, -1, 0), (0, 0, 1))).to_4x4()
# name, parent, tail in the head's frame; each bone starts at its parent's tail. The skull ends at the jaw hinge
HEAD_BONES = [("head", "neck", (0, 0.053, 0)), ("skull", "head", (0, 0.106, 0)), ("cranium", "skull", (0, 0.255, 0)),
              ("muzzle", "cranium", (0, 0.4, 0)), ("jaw", "skull", (0, 0.37, -0.03))]
HIND_Y, FORE_Y, LEG_X = 0.33, -0.36, 0.13
TRUNK_HALF_WIDTH, TRUNK_DEPTH = 0.15, 0.3
# the back dips from the withers into the belly and rises again over the hips: (y, height above the straight back line)
BACK_LINE = [(FORE_Y - 0.13, 0.035), (-0.2, -0.035), (0.2, -0.035), (0.45, 0.01)]
# the pelvis bone hangs from the hips control; the spine bones after it run forward to the withers along the spine
# curve. Each carries a trunk box hung from the back line: the croup and haunch of the pelvis, the loin in two, the ribs
# in two. bone, front joint y, box (front y, back y), cross-section scale
SPINE = [
    ("pelvis", PELVIS.y, (0.3, 0.45), 0.8),
    ("spine1", 0.17, (0.15, 0.32), 0.75),
    ("spine2", 0.0, (-0.01, 0.17), 0.6),
    ("spine3", -0.17, (-0.19, 0.01), 0.6),
    ("spine4", -0.3, (-0.34, -0.17), 0.9),
    ("spine5", WITHERS.y, (FORE_Y - 0.13, -0.32), 1.0),
]

# leg profiles in (forward y, z) relative to the leg's ground anchor; forward is -y
# the foot hangs from the ankle's base: the heel reaches back from it, the feet forward to the ball, the toe on to the tip
HIND = dict(hip=(0.0, 0.6), knee=(-0.1, 0.38), ankle=(0.06, 0.17), base=(0.06, 0.075), heel=(0.11, GROUND),
            ball=(-0.04, GROUND), tip=(-0.11, GROUND))
FORE = dict(hip=(-0.03, 0.52), knee=(0.07, 0.32), ankle=(0.0, 0.13), base=(0.0, 0.07), heel=(0.045, GROUND),
            ball=(-0.06, GROUND), tip=(-0.13, GROUND))

# per-leg key poses and their frames. The planted foot glides back from contact to push, where it stands on the toe
# tip and leaves the ground; up is the paw lifted in the swing
POSE_FRAMES = {"contact": 0, "down": 4, "passing": 12, "push": STANCE, "up": STANCE + 4}
# each channel is keyed only at the poses that shape it, as (pose, value); between them the curve eases. Stride is a
# share of the stride, roll, curl, swing and sink are degrees. The toe curls out reaching for contact, lies flat while
# the paw bears weight, and curls in once the paw is up
LEG_KEYS = {
    "stride": [("contact", -0.5), ("push", 0.5)],
    "roll": [("contact", -15), ("down", 0), ("passing", 0), ("push", 55)],
    "curl": [("contact", -30), ("down", 0), ("push", 0), ("up", 40)],
    "swing": [("contact", -18), ("push", 18)],
    "sink": [("contact", 0), ("down", 7), ("passing", -3), ("push", 0)],
}
# foot roll: below zero tips back on the heel, up to the break peels the heel off the ball, past it rises onto the toe tip
ROLL_BREAK = 30
# foot segments: name, parent, from joint, to joint; each aims at its end riding the rolling foot, given as a bone of the
# reverse foot and how far along it (0 its head, 1 its tail)
FOOT_SEGMENTS = [("ankle", "lower", "ankle", "base"), ("heel", "ankle", "base", "heel"), ("feet", "ankle", "base", "ball"),
                 ("toe", "feet", "ball", "tip")]
FOOT_AIMS = {"ankle": ("pin.ankle", 1), "heel": ("roll.ball", 1), "feet": ("roll.ball", 0), "toe": ("pin.tip", 0)}
# the toe curls about the ball, under the sole when positive, but never further than its tip reaching the ground from
# the ball's height (the lift, plus what rocking back on the heel or up on the tip raises it), less the tilt the pivots
# already gave the foot
BALL_HEIGHT = "(lift + {toe} * sin(radians(max(roll - brk, 0))) + {heel} * sin(radians(-min(roll, 0))))"
ROLL_PIVOTS = {"heel": "min(roll, 0)", "ball": "max(0, min(roll, brk))", "tip": "max(roll - brk, 0)",
               "curl": f"min(curl, degrees(asin(min({BALL_HEIGHT} / {{toe}}, 1))) - min(roll, 0) - max(0, min(roll, brk))"
                       " - max(roll - brk, 0))"}
SWING_ARC = (0.3, 0.14)
# each leg hangs from its own girdle plate pivoting on the spine: it swings with the stride and sinks under the leg's load,
# so the bounce stays in the plates. The spine bone a pair grows from turns by the pair's swing difference (bend gain),
# which bends the back side to side as the legs alternate; it never bobs. A plate rides its spine end's position but not
# its turn, so one plate moving never drags the other.
# The swing and sink are keyed on a swing bone; its tail, the leg's socket, gives like a real shoulder blade, sliding
# toward the paw once the leg is stretched to this share of its length, and the plate stretches from the spine to it
LEG_REACH = 0.97
# The hips and shoulders controls carry their pair of swing controls and turn by the pair's swing difference.
# name, spine bone it grows from, swing scale, plate half length, bend gain, root control
GIRDLES = {"hind": ("pelvis", "pelvis", 0.6, 0.1, 0.6, "hips"), "fore": ("blade", "spine5", 1.0, 0.09, 0.15, "shoulders")}
# the tail leaves the rump along the spine's slope and arcs down, its bones fitted along a curve through the handles.
# Each handle hangs from the one before on a hidden sway pivot that carries on the spine's bend at the spine's
# curvature, with a side-to-side wave riding on that, growing toward the tip, each handle lagging the one before
TAIL_SEGMENTS = 8
TAIL_LENGTH = 0.8
TAIL_DROOP = 110  # degrees the tail turns down from root to tip
TAIL_HANDLES = ["base", "mid1", "mid2", "tip"]
TAIL_WAVE = (22, 5)  # degrees at the tip handle, frames of lag per handle
# shaped pieces are lofted through cross-sections (y along the bone from its head, x low, x high, z low, z high)
# the head after the tiger: a tall skull behind a square cranium, a long muzzle sloping to the nose, swept ears, a
# slightly open jaw widening to the chin, fangs hanging past it and narrowing to blunt tips. The face is scaled about the
# skull's top front edge so it stays flush with it. name, bone, material, sides, the bone axes the sections run along
# and span, scale, sections in the head's frame
LOFT_ALONG_Y, LOFT_ALONG_Z = (1, 0, 2), (2, 0, 1)
FACE_PIVOT, FACE_SCALE = Vector((0, 0.13, 0.104)), 0.8
HEAD = [
    ("skull", "skull", "fur", ("",), LOFT_ALONG_Y, 1, [(-0.01, -0.104, 0.104, -0.104, 0.104), (0.13, -0.104, 0.104, -0.104, 0.104)]),
    ("cranium", "cranium", "fur", ("",), LOFT_ALONG_Y, FACE_SCALE, [(0.13, -0.104, 0.104, -0.052, 0.104), (0.286, -0.104, 0.104, -0.052, 0.104)]),
    ("muzzle", "muzzle", "cream", ("",), LOFT_ALONG_Y, FACE_SCALE, [(0.286, -0.1, 0.1, -0.052, 0.104), (0.467, -0.09, 0.09, -0.052, 0.026)]),
    ("jaw", "jaw", "cream", ("",), LOFT_ALONG_Y, FACE_SCALE, [(0.1, -0.08, 0.08, -0.17, -0.06),
                                                         (0.43, -0.085, 0.085, -0.15, -0.11)]),
    ("ear", "skull", "dark", (".L", ".R"), LOFT_ALONG_Y, 1, [(0.07, 0.09, 0.16, 0.05, 0.15), (0.127, 0.1, 0.16, 0.05, 0.09)]),
    ("fang", "muzzle", "tooth", (".L", ".R"), LOFT_ALONG_Z, FACE_SCALE, [(-0.03, 0.05, 0.085, 0.415, 0.455), (-0.19, 0.06, 0.075, 0.425, 0.44)]),
]
SIDES = {"": 1, ".L": 1, ".R": -1}
# thigh and upper arm: heavy at the hip, the mass set behind the bone (glutes and hamstring, triceps), lean at the
# knee. Ends as fractions of the bone's length, half width, depth behind the bone (z low, z high)
THIGHS = {"hind": [(-0.35, 0.078, -0.08, 0.115), (1.0, 0.045, -0.045, 0.045)],
          "fore": [(-0.35, 0.064, -0.065, 0.095), (1.0, 0.042, -0.042, 0.042)]}
# a fore foot lands just as the hind foot on its side lifts off behind: that side is stretched to its longest and the
# spine bends hardest away from it; half a cycle later the other side
# control widgets by name prefix: shape, scale of the bone's length, turn (deg). Things moved get a box, things turned
# a ring around the axis they turn about; the root's ring lies on the ground
# the bones the reverse foot, girdle sockets and pins are built from are mechanism, hidden from the animator
CONTROL_SHAPES = {"root": ("ring", 2.0, (0, 0, 0)), "ctrl": ("box", 1.5, (0, 0, 0)), "look": ("box", 1.2, (0, 0, 0)),
                  "swing": ("ring", 0.5, (0, 90, 0)), "hips": ("box", 3.0, (0, 0, 0)), "belly": ("box", 2.5, (0, 0, 0)),
                  "shoulders": ("box", 3.0, (0, 0, 0)), "tail": ("box", 1.5, (0, 0, 0))}
BONE_GROUPS = {"Deform": "DEFAULT", "Controls": "THEME09", "Mechanism": "THEME03"}
LEGS = [("hind.L", +1, HIND, 0), ("fore.L", +1, FORE, STANCE % CYCLE), ("hind.R", -1, HIND, CYCLE // 2),
        ("fore.R", -1, FORE, (STANCE + CYCLE // 2) % CYCLE)]

# the pounce, hind paws planted flat throughout: crouch with the pelvis lowest and the back arched up, the fore paws stepped
# back under the chest and the claws sheathed; rear up with the shoulders high and the back dipped, the fore
# paws at full reach at head height and curled in; slam them down with the shoulders and head following through, then
# pull the body back to rest, the fore paws stepping home on its heels one at a time
POUNCE_FRAMES = {"rest": 0, "crouch": 12, "coil": 18, "launch": 22, "reach": 28, "slam": 32, "follow": 41,
                 "settle": 56, "end": 64}
# body controls as (pose, (forward y, z)) offsets from rest; the back arches up where the belly rides above the line
# from the hips to the shoulders, and dips where it rides below. The eyes stay on the prey, looking down only to land
POUNCE_BODY = {
    "hips": [("rest", (0, 0)), ("crouch", (0.06, -0.32)), ("coil", (0.08, -0.34)), ("launch", (-0.08, 0)),
             ("reach", (-0.18, 0.04)), ("slam", (-0.15, -0.02)), ("follow", (-0.14, -0.06)), ("settle", (-0.03, 0))],
    "belly": [("rest", (0, 0)), ("crouch", (0.06, -0.24)), ("coil", (0.08, -0.25)), ("launch", (-0.1, 0.02)),
              ("reach", (-0.22, -0.06)), ("slam", (-0.22, -0.08)), ("follow", (-0.22, -0.12)), ("settle", (-0.05, 0))],
    "shoulders": [("rest", (0, 0)), ("crouch", (0.06, -0.3)), ("coil", (0.08, -0.32)), ("launch", (-0.12, 0.12)),
                  ("reach", (-0.25, 0.28)), ("slam", (-0.3, 0.02)), ("follow", (-0.32, -0.22)), ("settle", (-0.06, 0))],
    "look": [("rest", (0, 0)), ("crouch", (-0.8, 0)), ("reach", (-0.8, 0)), ("slam", (-0.3, -0.75)),
             ("follow", (-0.3, -0.85)), ("settle", (0, 0))],
}
# leg channels as LEG_KEYS
POUNCE_LEGS = {
    "hind": {"swing": [("rest", 0), ("crouch", -10), ("coil", -12), ("launch", 10), ("reach", 15), ("slam", 5),
                       ("settle", 0)],
             "sink": [("rest", 0), ("crouch", 8), ("coil", 10), ("launch", 0), ("follow", 6), ("settle", 0)]},
    "fore": {"roll": [("rest", 0), ("crouch", 10), ("coil", 10), ("launch", 30), ("reach", 0), ("slam", 0)],
             "curl": [("rest", 0), ("crouch", 30), ("coil", 30), ("launch", 20), ("reach", 45), ("slam", 0)],
             "swing": [("rest", 0), ("crouch", 12), ("coil", 12), ("launch", -10), ("reach", -30), ("slam", -20),
                       ("follow", -10), ("settle", 0)],
             "sink": [("rest", 0), ("crouch", 5), ("coil", 5), ("reach", 0), ("slam", 12), ("follow", 4), ("settle", 0)]},
}
# the fore paws' moves as (pose, (forward y, z)); each steps from rest to its first pose and from its last pose back
# home, at its own frames: the right half a step behind the left
POUNCE_PAW = [("crouch", (0.3, 0)), ("coil", (0.3, 0)), ("launch", (-0.2, 0.35)), ("reach", (-1.0, 0.85)),
              ("slam", (-0.6, 0))]
POUNCE_STEPS = {"fore.L": (0, 45), "fore.R": (4, 50)}
# how far each leg's own poses lag the body's, as a share of the strike from launch to slam
POUNCE_LAGS = {"hind.L": 0, "hind.R": 0, "fore.L": 0.15, "fore.R": 0.4}
# poses where the fore paws turn their soles to face the look target, keyed flat at every other pose
PAW_FACES = {"reach"}
STEP = (8, 0.1)  # frames per step, lift


def reset():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.data.batch_remove([w for w in bpy.data.workspaces if w.name not in WORKSPACES])
    views = [a for s in bpy.data.screens for a in s.areas if a.type == "VIEW_3D"]
    for area in views:
        space = area.spaces.active
        space.shading.type, space.shading.light, space.shading.color_type = "SOLID", "MATCAP", "RANDOM"
        space.overlay.show_cursor = False
    animation = sorted((a for a in bpy.data.screens["Animation"].areas if a.type == "VIEW_3D"), key=lambda a: a.x)
    preview, stage = animation[0].spaces.active, animation[-1].spaces.active
    preview.show_region_header = preview.show_region_tool_header = False
    stage.show_gizmo_navigate = False
    scene = bpy.context.scene
    scene.frame_start, scene.frame_end = 0, CYCLE - 1
    scene.render.fps = 24
    return scene


def material(name, rgb):
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = (*rgb, 1)
    return mat


def anchor(leg):
    name, side, _, _ = leg
    return Vector((side * LEG_X, HIND_Y if name.startswith("hind") else FORE_Y, 0))


def point(leg, joint):
    y, z = leg[2][joint]
    return anchor(leg) + Vector((0, y, z))


def tail_arc(count):
    """count + 1 points on an arc leaving the pelvis along the spine's slope and bending down by the droop."""
    step, rise = TAIL_LENGTH / count, math.atan2(PELVIS.z - CENTER.z, PELVIS.y - CENTER.y)
    points = [PELVIS]
    for i in range(count):
        angle = rise - math.radians(TAIL_DROOP) * (i + 0.5) / count
        points.append(points[-1] + Vector((0, step * math.cos(angle), step * math.sin(angle))))
    return points


def build_armature(scene):
    data = bpy.data.armatures.new("Quadruped")
    arm = bpy.data.objects.new("Quadruped", data)
    scene.collection.objects.link(arm)
    data.display_type = "OCTAHEDRAL"
    arm.show_in_front = True
    bpy.context.view_layer.objects.active = arm
    bpy.ops.object.mode_set(mode="EDIT")
    eb = data.edit_bones
    groups = {name: data.collections.new(name) for name in BONE_GROUPS}
    groups["Mechanism"].is_visible = False

    def bone(name, head, tail, parent=None, connect=False, group="Deform"):
        b = eb.new(name)
        b.head, b.tail, b.roll = head, tail, 0
        b.parent = eb.get(parent) if parent else None
        b.use_connect = connect
        b.use_deform = group == "Deform"
        groups[group].assign(b)
        b.color.palette = BONE_GROUPS[group]
        return b

    def pivot(name, head, parent, group="Controls", tail=None):
        return bone(name, head, tail or Vector(head) + Vector((0, 0.06, 0)), parent, group=group)

    bone("root", (0, 0, 0), (0, 0.3, 0), group="Controls")
    for name, at in SPINE_CONTROLS:
        pivot(name, at, "root")
    line = spine_line()
    bone(SPINE[0][0], RUMP, PELVIS, GIRDLES["hind"][5])
    for (parent, back, *_), (name, front, *_) in zip(SPINE, SPINE[1:]):
        bone(name, (0, back, along(line, back)), (0, front, along(line, front)), parent, True)
    bone("neck", WITHERS, HEAD_BASE, SPINE[-1][0], True).inherit_scale = "NONE"
    for name, parent, tail in HEAD_BONES:
        bone(name, eb[parent].tail, FACE_FRAME @ Vector(tail), parent, True)
    eb["head"].inherit_scale = "NONE"
    eb["head"].use_inherit_rotation = False
    pivot("look", eb["muzzle"].tail + LOOK_AHEAD * eb["muzzle"].vector.normalized(), "root")
    for name in ("neck", *(name for name, *_ in HEAD_BONES)):
        eb[name].align_roll((0, 0, 1))
    parent = SPINE[0][0]
    segments = resample(sample(tail_arc(len(TAIL_HANDLES) - 1)), TAIL_SEGMENTS)
    for i, (head, tail) in enumerate(zip(segments, segments[1:])):
        bone(f"tail.{i}", head, tail, parent, True)
        parent = f"tail.{i}"
    arc = tail_arc(len(TAIL_HANDLES) - 1)
    parent = SPINE[0][0]
    for name, at, ahead in zip(TAIL_HANDLES, arc, arc[1:] + [2 * arc[-1] - arc[-2]]):
        tip = at + (ahead - at).normalized() * 0.06
        bone(f"tail.sway.{name}", at, tip, parent, group="Mechanism")
        bone(f"tail.{name}", at, tip, f"tail.sway.{name}", group="Controls")
        parent = f"tail.{name}"
    for leg in LEGS:
        name = leg[0]
        girdle, spine, *_, root = GIRDLES[name.split(".")[0]]
        for plate, parent, group in ((f"swing.{name}", root, "Controls"), (f"{girdle}.{name}", spine, "Deform")):
            b = bone(plate, eb[spine].tail, point(leg, "hip"), parent, group == "Deform", group)
            b.align_roll((0, 1, 0))
            b.use_inherit_rotation = False
            b.inherit_scale = "NONE"
        pivot(f"socket.{name}", point(leg, "hip"), f"swing.{name}", "Mechanism")
        upper = bone(f"upper.{name}", point(leg, "hip"), point(leg, "knee"), f"{girdle}.{name}", True)
        upper.inherit_scale = "NONE"
        bone(f"lower.{name}", point(leg, "knee"), point(leg, "ankle"), f"upper.{name}", True)
        for segment, parent, head, tail in FOOT_SEGMENTS:
            bone(f"{segment}.{name}", point(leg, head), point(leg, tail), f"{parent}.{name}", True)
        pivot(f"ctrl.{name}", point(leg, "ball"), "root")
        pivot(f"roll.heel.{name}", point(leg, "heel"), f"ctrl.{name}", "Mechanism")
        pivot(f"roll.tip.{name}", point(leg, "tip"), f"roll.heel.{name}", "Mechanism")
        pivot(f"roll.ball.{name}", point(leg, "ball"), f"roll.tip.{name}", "Mechanism", point(leg, "heel"))
        pivot(f"pin.ankle.{name}", point(leg, "ankle"), f"roll.ball.{name}", "Mechanism", point(leg, "base"))
        pivot(f"roll.curl.{name}", point(leg, "ball"), f"roll.ball.{name}", "Mechanism")
        pivot(f"pin.tip.{name}", point(leg, "tip"), f"roll.curl.{name}", "Mechanism")
    bpy.ops.object.mode_set(mode="POSE")

    for pb in arm.pose.bones:
        pb.rotation_mode = "XYZ"
    for name, *_ in LEGS:
        ik = arm.pose.bones[f"lower.{name}"].constraints.new("IK")
        ik.target, ik.subtarget, ik.chain_count = arm, f"pin.ankle.{name}", 2
        slide = arm.pose.bones[f"socket.{name}"].constraints.new("LIMIT_DISTANCE")
        slide.target, slide.subtarget = arm, f"pin.ankle.{name}"
        slide.limit_mode = "LIMITDIST_INSIDE"
        slide.distance = LEG_REACH * sum(arm.data.bones[f"{part}.{name}"].length for part in ("upper", "lower"))
        stretch = arm.pose.bones[f"{GIRDLES[name.split('.')[0]][0]}.{name}"].constraints.new("STRETCH_TO")
        stretch.target, stretch.subtarget, stretch.volume = arm, f"socket.{name}", "NO_VOLUME"
        for part, (target, along_target) in FOOT_AIMS.items():
            track = arm.pose.bones[f"{part}.{name}"].constraints.new("DAMPED_TRACK")
            track.target, track.subtarget, track.head_tail = arm, f"{target}.{name}", along_target
        rig_foot_roll(arm, name)
    rig_spine(arm)
    shape_controls(bpy.context.scene, arm)
    bpy.ops.object.mode_set(mode="OBJECT")
    return arm


def widget(scene, name, verts, edges):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(verts, edges, [])
    obj = bpy.data.objects.new(name, mesh)
    scene.collection.children["Widgets"].objects.link(obj)
    return obj


def shape_controls(scene, arm):
    widgets = bpy.data.collections.new("Widgets")
    scene.collection.children.link(widgets)
    widgets.hide_viewport = widgets.hide_render = True
    corners = [(x, y, z) for x in (-0.5, 0.5) for y in (-0.5, 0.5) for z in (-0.5, 0.5)]
    ring = [(math.cos(2 * math.pi * i / 32), math.sin(2 * math.pi * i / 32), 0) for i in range(32)]
    shapes = {"box": widget(scene, "WGT-box", corners, [(a, a | bit) for bit in (1, 2, 4) for a in range(8) if not a & bit]),
              "ring": widget(scene, "WGT-ring", ring, [(i, (i + 1) % 32) for i in range(32)])}
    for bone in arm.data.collections["Controls"].bones:
        shape, scale, turn = CONTROL_SHAPES[bone.name.split(".")[0]]
        pb = arm.pose.bones[bone.name]
        pb.custom_shape = shapes[shape]
        pb.custom_shape_scale_xyz = (scale,) * 3
        pb.custom_shape_rotation_euler = [math.radians(a) for a in turn]


def axis_sign(arm, bone, local, world):
    """+1 or -1: whether a bone's local axis runs along or against an armature axis."""
    return math.copysign(1.0, arm.data.bones[bone].matrix_local.col[local][world])


def turn_about_up(arm, bone, expression, variables):
    """Drive a bone's turn about the armature's up axis, whatever its rest orientation."""
    pb = arm.pose.bones[bone]
    pb.rotation_mode = "AXIS_ANGLE"
    up = arm.data.bones[bone].matrix_local.to_3x3().inverted() @ Vector((0, 0, 1))
    pb.rotation_axis_angle = (0, *up)
    driver = pb.driver_add("rotation_axis_angle", 0).driver
    driver.expression = expression
    for name, path in variables.items():
        var = driver.variables.new()
        var.name, var.type = name, "SINGLE_PROP"
        var.targets[0].id = arm
        var.targets[0].data_path = path


GIRDLE_SWINGS = [f"{kind}_{side}" for kind in GIRDLES for side in "lr"]


def girdle_swings(arm):
    """The driver variables: each girdle plate's keyed swing."""
    return {f"{kind}_{side}": f'pose.bones["swing.{kind}.{side.upper()}"].rotation_euler[0]' for kind in GIRDLES for side in "lr"}


def spine_turn(arm, kind):
    """A spine end's turn about up, as weights of the girdle swings: its pair's swing difference, the side whose leg
    reaches forward leading."""
    gain = GIRDLES[kind][4]
    lead = {f"{kind}_l": gain * axis_sign(arm, f"swing.{kind}.L", 0, 0), f"{kind}_r": -gain * axis_sign(arm, f"swing.{kind}.R", 0, 0)}
    return [lead.get(v, 0.0) for v in GIRDLE_SWINGS]


def weighted(*terms):
    """The sum of (scale, weights) terms, weights over the girdle swings."""
    return [sum(k * w[i] for k, w in terms) for i in range(len(GIRDLE_SWINGS))]


def expression(weights):
    return " + ".join(f"{w:.5f} * {v}" for w, v in zip(weights, GIRDLE_SWINGS))


def rig_spine(arm):
    """The hips and shoulders turn by their girdle pair's swing difference, and the spine follows its curve."""
    for kind, (*_, root) in GIRDLES.items():
        turn_about_up(arm, root, expression(spine_turn(arm, kind)), girdle_swings(arm))
    follow_curve(arm, "spine", SPINE_CONTROLS, SPINE[-1][0], len(SPINE) - 1)
    rig_tail(arm)
    aim = arm.pose.bones["muzzle"].constraints.new("IK")
    aim.target, aim.subtarget, aim.chain_count = arm, "look", len(HEAD_AIM)
    for name, (pitch, yaw, stiffness) in HEAD_AIM.items():
        pb = arm.pose.bones[name]
        pb.lock_ik_y = pb.use_ik_limit_x = pb.use_ik_limit_z = True
        pb.ik_min_x, pb.ik_max_x, pb.ik_min_z, pb.ik_max_z = -math.radians(pitch), math.radians(pitch), -math.radians(yaw), math.radians(yaw)
        pb.ik_stiffness_x = pb.ik_stiffness_z = stiffness


def knots(points):
    """Bezier knots through the points, (point, left handle, right handle), each handle a third of the way along the
    chord across its neighbours."""
    last = len(points) - 1
    tangents = [(points[min(i + 1, last)] - points[max(i - 1, 0)]) / (3 * (min(i + 1, last) - max(i - 1, 0)))
                for i in range(len(points))]
    return [(p, p - t, p + t) for p, t in zip(points, tangents)]


def sample(points):
    """The Bezier through the points as a polyline."""
    spans = zip(knots(points), knots(points)[1:])
    return [p for (a, _, ar), (b, bl, _) in spans for p in interpolate_bezier(a, ar, bl, b, 32)[:-1]] + [points[-1]]


def resample(line, count):
    """count + 1 points evenly spaced along a polyline."""
    reach = [0.0]
    for a, b in zip(line, line[1:]):
        reach.append(reach[-1] + (b - a).length)
    points = []
    for k in range(count + 1):
        d = reach[-1] * k / count
        i = max(j for j in range(len(line) - 1) if reach[j] <= d)
        points.append(line[i].lerp(line[i + 1], (d - reach[i]) / (reach[i + 1] - reach[i])))
    return points


def spine_line():
    """The spine curve at rest as (y, z) stations, ascending in y."""
    return sorted((p.y, p.z) for p in sample([at for _, at in SPINE_CONTROLS]))


def follow_curve(arm, name, handles, last, count):
    """A curve hooked to the handle bones, (bone, point), which the chain of count bones ending at last fits along,
    stretching to its length."""
    curve = bpy.data.curves.new(name, "CURVE")
    curve.dimensions = "3D"
    spline = curve.splines.new("BEZIER")
    spline.bezier_points.add(len(handles) - 1)
    for point, (co, left, right) in zip(spline.bezier_points, knots([at for _, at in handles])):
        point.handle_left_type = point.handle_right_type = "FREE"
        point.co, point.handle_left, point.handle_right = co, left, right
    obj = bpy.data.objects.new(f"{name}.curve", curve)
    bpy.context.scene.collection.objects.link(obj)
    obj.hide_render = True
    for i, (bone, at) in enumerate(handles):
        hook = obj.modifiers.new(bone, "HOOK")
        hook.object, hook.subtarget, hook.center = arm, bone, at
        hook.matrix_inverse = (arm.matrix_world @ arm.data.bones[bone].matrix_local).inverted()
        hook.vertex_indices_set([3 * i, 3 * i + 1, 3 * i + 2])
    fit = arm.pose.bones[last].constraints.new("SPLINE_IK")
    fit.target, fit.chain_count = obj, count
    fit.y_scale_mode, fit.xz_scale_mode, fit.use_curve_radius = "FIT_CURVE", "NONE", False
    obj.hide_set(True)


def properties(pb, specs):
    for prop, value, low, high in specs:
        pb[prop] = value
        pb.id_properties_ui(prop).update(min=low, max=high)
    return {prop: f'pose.bones["{pb.name}"]["{prop}"]' for prop, *_ in specs}


def rig_tail(arm):
    """Each sway pivot turns by the spine's curvature at the rump times its spacing from the pivot before, so the tail
    continues the arc of the back, plus the wave; the handles on them are free to pose."""
    hind, fore = spine_turn(arm, "hind"), spine_turn(arm, "fore")
    arc = tail_arc(len(TAIL_HANDLES) - 1)
    lengths = [arm.data.bones[SPINE[0][0]].length] + [(b - a).length for a, b in zip(arc, arc[1:])] + [0.0]
    reach = sum(arm.data.bones[name].length for name, *_ in SPINE[1:]) / 2
    amplitude, lag = TAIL_WAVE
    tuning = properties(arm.pose.bones["tail.base"], (("follow", 1.0, 0, 2), ("wave", 1.0, 0, 3), ("lag", float(lag), 0, 12)))
    for i, name in enumerate(TAIL_HANDLES):
        spacing = (lengths[i] + lengths[i + 1]) / 2
        bend = weighted((spacing / reach, hind), (-spacing / reach, fore))
        wave = f"wave * radians({amplitude * (i + 1) / len(TAIL_HANDLES):.3f} * cos(2 * pi * (frame - lag * {i}) / {CYCLE}))"
        turn_about_up(arm, f"tail.sway.{name}", f"follow * ({expression(bend)}) + {wave}", girdle_swings(arm) | tuning)
    follow_curve(arm, "tail", [(f"tail.{name}", at) for name, at in zip(TAIL_HANDLES, arc)], f"tail.{TAIL_SEGMENTS - 1}", TAIL_SEGMENTS)
    arm.pose.bones["tail.base"].lock_location = (True, True, True)


def rig_foot_roll(arm, leg):
    properties(arm.pose.bones[f"ctrl.{leg}"], (("roll", 0.0, -90, 90), ("roll_break", float(ROLL_BREAK), 0, 90), ("curl", 0.0, -90, 90)))
    for pivot, expression in ROLL_PIVOTS.items():
        driver = arm.pose.bones[f"roll.{pivot}.{leg}"].driver_add("rotation_euler", 0).driver
        toe, heel = (arm.pose.bones[f"roll.{end}.{leg}"].head - arm.pose.bones[f"roll.ball.{leg}"].head for end in ("tip", "heel"))
        driver.expression = f"radians({expression.format(toe=toe.length, heel=heel.length)})"
        for var_name, prop in (("roll", '["roll"]'), ("brk", '["roll_break"]'), ("curl", '["curl"]'), ("lift", ".location[2]")):
            var = driver.variables.new()
            var.name, var.type = var_name, "SINGLE_PROP"
            var.targets[0].id = arm
            var.targets[0].data_path = f'pose.bones["ctrl.{leg}"]{prop}'


def link(scene, arm, bone_name, bm, mat, name, parent_inverse=Matrix()):
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    mesh.materials.append(mat)
    obj = bpy.data.objects.new(name, mesh)
    scene.collection.objects.link(obj)
    obj.parent, obj.parent_type, obj.parent_bone = arm, "BONE", bone_name
    obj.matrix_parent_inverse = parent_inverse


def cube(size, center):
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1)
    bmesh.ops.scale(bm, vec=size, verts=bm.verts)
    bmesh.ops.translate(bm, vec=center, verts=bm.verts)
    return bm


def loft(scene, arm, bone_name, sections, mat, name, mirror=(1, 1), axes=LOFT_ALONG_Y, scale=1, pivot=Vector(),
         frame=Matrix()):
    """A block through cross-sections (position along, first span low, high, second span low, high) in a frame given in
    bone space measured from the bone's head; `axes` names the frame axes of along and the two spans, the block is
    scaled by `scale` about `pivot`, then x and z by `mirror`."""
    length = arm.data.bones[bone_name].length
    flip = Vector((mirror[0], 1, mirror[1]))

    def corner(*values):
        co = Vector((0, 0, 0))
        for axis, value in zip(axes, values):
            co[axis] = value
        return frame @ (flip * (pivot + scale * (co - pivot))) - Vector((0, length, 0))

    bm = bmesh.new()
    rings = [[bm.verts.new(corner(t, a, b)) for a, b in ((a0, b0), (a1, b0), (a1, b1), (a0, b1))]
             for t, a0, a1, b0, b1 in sections]
    for a, b in zip(rings, rings[1:]):
        for i in range(4):
            bm.faces.new((a[i - 1], a[i], b[i], b[i - 1]))
    bm.faces.new(rings[0])
    bm.faces.new(rings[-1])
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    link(scene, arm, bone_name, bm, mat, name)


def box(scene, arm, bone_name, size, mat, along=(0.0, 1.0), offset=(0.0, 0.0, 0.0), name=None):
    """A box hugging the bone: `along` spans fractions of the bone's length, `offset` shifts it in bone space."""
    length = arm.data.bones[bone_name].length
    (hx, hz), (x, y, z) = (size[0] / 2, size[1] / 2), offset
    loft(scene, arm, bone_name, [(length * a + y, x - hx, x + hx, z - hz, z + hz) for a in along], mat, name or bone_name)


def along(line, y):
    """The height of a polyline of (y, z) stations, ascending in y, at y; held level past its ends."""
    stations = list(zip(line, line[1:]))
    (y0, z0), (y1, z1) = next((a, b) for a, b in stations if y <= b[0]) if y <= line[-1][0] else stations[-1]
    t = min(max((y - y0) / (y1 - y0), 0), 1)
    return z0 + (z1 - z0) * t


def block(scene, arm, bone_name, low, high, mat, name):
    """An armature-space box between two corners, sheared to follow the back line, carried by the bone."""
    bone = arm.data.bones[bone_name]
    low, high = Vector(map(min, low, high)), Vector(map(max, low, high))
    tail = bone.matrix_local @ Matrix.Translation((0, bone.length, 0))
    bm = cube(high - low, (low + high) / 2)
    for v in bm.verts:
        v.co.z += along(BACK_LINE, v.co.y)
    link(scene, arm, bone_name, bm, mat, name, tail.inverted())


def build_body(scene, arm):
    fur = material("fur", (0.75, 0.45, 0.2))
    dark = material("dark", (0.25, 0.15, 0.1))
    mats = {"fur": fur, "dark": dark, "cream": material("cream", (0.92, 0.82, 0.62)),
            "tooth": material("tooth", (0.96, 0.95, 0.9))}
    sides = {+1: material("left", (0.85, 0.6, 0.3)), -1: material("right", (0.55, 0.3, 0.15))}
    top = CENTER.z + 0.15
    for bone, _, (front, back), scale in SPINE:
        half, depth = TRUNK_HALF_WIDTH * scale, TRUNK_DEPTH * scale
        block(scene, arm, bone, (-half, front, top - depth), (half, back, top), fur, bone)
    for name, side, _, _ in LEGS:
        girdle, spine, _, reach, *_ = GIRDLES[name.split(".")[0]]
        scale = {bone: scale for bone, _, _, scale in SPINE}[spine]
        y = anchor((name, side, None, 0)).y
        inner = side * (TRUNK_HALF_WIDTH * scale - 0.03)
        outer = inner + side * 0.07 * scale
        low = top - (TRUNK_DEPTH + 0.01) * scale
        block(scene, arm, f"{girdle}.{name}", (inner, y - reach * scale, low), (outer, y + reach * scale, top), sides[side], f"{girdle}.{name}")
    box(scene, arm, "neck", (0.15, 0.15), fur, (0.0, 1.0))
    left = math.copysign(1.0, FACE_FRAME[0][0])
    for piece, bone, mat, suffixes, axes, scale, sections in HEAD:
        frame = arm.data.bones[bone].matrix_local.inverted() @ FACE_FRAME
        for suffix in suffixes:
            loft(scene, arm, bone, sections, mats[mat], piece + suffix, (left * SIDES[suffix], 1), axes, scale, FACE_PIVOT, frame)
    for i in range(TAIL_SEGMENTS):
        width = 0.07 - 0.035 * i / (TAIL_SEGMENTS - 1)
        box(scene, arm, f"tail.{i}", (width, width), dark, (-0.1, 1.0))
    for name, side, _, _ in LEGS:
        mat = sides[side]
        upper = f"upper.{name}"
        length, behind = arm.data.bones[upper].length, axis_sign(arm, upper, 2, 1)
        sections = [(length * a, -w, w, z0, z1) for a, w, z0, z1 in THIGHS[name.split(".")[0]]]
        loft(scene, arm, upper, sections, mat, upper, (1, behind))
        box(scene, arm, f"lower.{name}", (0.08, 0.08), mat, (0.0, 1.05))
        box(scene, arm, f"ankle.{name}", (0.075, 0.075), mat, (-0.2, 1.2))
        box(scene, arm, f"heel.{name}", (0.08, 0.045), dark, (0.0, 1.0))
        box(scene, arm, f"feet.{name}", (0.09, 0.05), mat, (-0.1, 1.0))
        box(scene, arm, f"toe.{name}", (0.09, 0.04), dark, (-0.1, 1.0))


def channelbag(arm, name, length):
    action = bpy.data.actions.new(name)
    action.use_fake_user = action.use_frame_range = action.use_cyclic = True
    action.frame_start, action.frame_end = 0, length
    arm.animation_data_create().action = action
    slot = arm.animation_data.action_slot or action.slots.new("OBJECT", "Quadruped")
    arm.animation_data.action_slot = slot
    strip = action.layers.new("Layer").strips.new(type="KEYFRAME")
    return strip.channelbag(slot, ensure=True)


def basis(arm, bone, move, turn):
    """Pose values that move and turn a bone by armature-space amounts relative to its parent's frame."""
    rest = arm.data.bones[bone].matrix_local.to_3x3().to_4x4()
    turn = Euler([math.radians(a) for a in turn], "ZYX").to_matrix().to_4x4()
    m = rest.inverted() @ Matrix.Translation(move) @ turn @ rest
    return m.to_translation(), m.to_euler("XYZ")


def animate(bag, arm, bone, keys, group):
    """keys: (frame, move, turn, interpolation), one full cycle, the last key closing the loop."""
    values = [basis(arm, bone, Vector(move), turn) for _, move, turn, _ in keys]
    for path, pick in (("location", 0), ("rotation_euler", 1)):
        for i in range(3):
            series = [v[pick][i] for v in values]
            if max(series) - min(series) < 1e-6:
                continue
            frames = [(frame, value, interp) for (frame, _, _, interp), value in zip(keys, series)]
            curve(bag, f'pose.bones["{bone}"].{path}', i, frames, group)


def curve(bag, path, index, keys, group):
    """keys: (frame, value, interpolation), looping over the span of the first to the last key."""
    fc = bag.fcurves.new(path, index=index, group_name=group)
    fc.keyframe_points.add(len(keys))
    for kp, (frame, value, interp) in zip(fc.keyframe_points, keys):
        kp.co = (frame, value)
        kp.interpolation = interp
        kp.handle_left_type = kp.handle_right_type = "AUTO_CLAMPED"
    fc.modifiers.new("CYCLES")
    fc.update()
    return fc


def loop(keys):
    first = keys[0]
    return keys + [(first[0] + CYCLE, *first[1:])]


def key_leg(bag, arm, leg, keys):
    """Key a leg's channels among foot roll, toe curl, girdle swing and sink, each as (frame, value)."""
    name, side, _, _ = leg
    ctrl, swing = f'pose.bones["ctrl.{name}"]', f"swing.{name}"
    sway = GIRDLES[name.split(".")[0]][2]
    targets = {"roll": (ctrl + '["roll"]', 0, 1), "curl": (ctrl + '["curl"]', 0, 1),
               "swing": (f'pose.bones["{swing}"].rotation_euler', 0, math.radians(axis_sign(arm, swing, 0, 0) * sway)),
               "sink": (f'pose.bones["{swing}"].rotation_euler', 2, math.radians(axis_sign(arm, swing, 2, 1) * side))}
    for channel, frames in keys.items():
        path, index, scale = targets[channel]
        curve(bag, path, index, [(f, scale * v, "BEZIER") for f, v in frames], name)


def animate_pounce(bag, arm):
    """Every channel eases through its poses and back to rest at the end, the fore paws stepping home on the way."""
    end = POUNCE_FRAMES["end"]

    strike = POUNCE_FRAMES["slam"] - POUNCE_FRAMES["launch"]

    def frames(poses, rest, lag=0):
        keys = [(0, rest)] + [(POUNCE_FRAMES[pose] + lag * strike, value) for pose, value in poses] + [(end, rest)]
        return sorted(dict(keys).items())

    def moves(keys):
        return [(f, (0, y, z), (0, 0, 0), "BEZIER") for f, (y, z) in keys]

    for bone, poses in POUNCE_BODY.items():
        animate(bag, arm, bone, moves(frames(poses, (0, 0))), "body")
    for leg in LEGS:
        lag = POUNCE_LAGS[leg[0]]
        key_leg(bag, arm, leg, {channel: frames(poses, 0, lag) for channel, poses in POUNCE_LEGS[leg[0].split(".")[0]].items()})
    count, lift = STEP
    home, first, last = (0, 0), POUNCE_PAW[0][1], POUNCE_PAW[-1][1]

    def step(start, a, b):
        return [(start, a), (start + count / 2, ((a[0] + b[0]) / 2, lift)), (start + count, b)]

    paw_at, look_at, look = dict(POUNCE_PAW), dict(POUNCE_BODY["look"]), arm.data.bones["look"].head_local

    def facing(ball, pose):
        """The pitch turning a sole, facing down at rest, to face the look target."""
        to = look + Vector((0, *look_at[pose])) - ball - Vector((0, *paw_at[pose]))
        return math.degrees(math.atan2(to.y, -to.z))

    for name, (tuck, back) in POUNCE_STEPS.items():
        lag = POUNCE_LAGS[name] * strike
        keys = step(tuck, home, first) + frames(POUNCE_PAW, home, POUNCE_LAGS[name])[:-1] + step(back, last, home) + [(end, home)]
        ball = arm.data.bones[f"ctrl.{name}"].head_local
        pitch = {POUNCE_FRAMES[pose] + lag: facing(ball, pose) for pose in PAW_FACES}
        animate(bag, arm, f"ctrl.{name}", [(f, (0, y, z), (pitch.get(f, 0), 0, 0), "BEZIER")
                                            for f, (y, z) in sorted(dict(keys).items())], name)


def share_channels(bags):
    """Every clip keys every control any clip moves, holding the rest (zero) where it leaves one, so switching clips
    never leaves a control where the last clip put it."""
    def channels(bag):
        return {(fc.data_path, fc.array_index, fc.group.name) for fc in bag.fcurves}

    every = set().union(*map(channels, bags))
    for bag in bags:
        for path, index, group in every - channels(bag):
            curve(bag, path, index, [(0, 0.0, "CONSTANT")], group)


def animate_leg(bag, arm, leg):
    name, _, _, start = leg
    keys = {channel: [(start + POSE_FRAMES[pose], value) for pose, value in poses] for channel, poses in LEG_KEYS.items()}
    animate(bag, arm, f"ctrl.{name}", loop([(f, (0, v * STRIDE, 0), (0, 0, 0), "BEZIER") for f, v in keys["stride"]]), name)
    key_leg(bag, arm, leg, {channel: loop(keys[channel]) for channel in ("roll", "curl", "swing", "sink")})
    push = start + POSE_FRAMES["push"]
    lift = curve(bag, f'pose.bones["ctrl.{name}"].location', 2, loop([(start, 0, "LINEAR"), (push, 0, "BEZIER")]), name)
    _, off, land = lift.keyframe_points
    third = (land.co.x - off.co.x) / 3
    off.handle_right_type = land.handle_left_type = "FREE"
    off.handle_right = (off.co.x + third, SWING_ARC[0])
    land.handle_left = (land.co.x - third, SWING_ARC[1])
    lift.update()

scene = reset()
arm = build_armature(scene)
build_body(scene, arm)
pounce = channelbag(arm, "Pounce", POUNCE_FRAMES["end"])
animate_pounce(pounce, arm)
walk = channelbag(arm, "Walk", CYCLE)
for leg in LEGS:
    animate_leg(walk, arm, leg)
share_channels([walk, pounce])
scene.frame_set(0)
bpy.ops.wm.save_as_mainfile(filepath=OUT)
