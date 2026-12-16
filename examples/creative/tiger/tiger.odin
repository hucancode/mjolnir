package main

PARTS := [?]Part{
  {
    name = "hop",
    joints = {
      {name = "hop", kind = .SLIDE, bare = true, min = {0, 0, 0}, max = {0, 0, 0}},
      {name = "pitch", kind = .BALL, bare = true, min = {-0.3, -0.3, -0.3}, max = {0.3, 0.3, 0.3}},
    },
  },
  {
    name = "torso",
    slots = {
      {name = "shoulder", position = {0.95, 0, 0.2}, normal = {1, 0, 0}, forward = {0, 0, 1}, mirror = .X},
      {name = "neck", position = {0, -0.05, 1}, normal = {0, -0.11971220728891936, 0.9928086358538663}, forward = {1, 0, 0}},
      {name = "belly", position = {0, -0.05, -0.9}, normal = {0, 0, -1}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .CYLINDER, position = {0, -0.05, 0.15}, rotation = {1.5707963267948966, 0, 0}, size = {1.9, 0.5, 1.7}},
      {unit = .CYLINDER, position = {0, -0.05, -0.25}, rotation = {1.5707963267948966, 0, 0}, size = {1.15, 0.4, 1}},
      {unit = .CYLINDER, position = {0, -0.05, -0.7}, rotation = {1.5707963267948966, 0, 0}, size = {0.95, 0.4, 0.85}},
      {unit = .WEDGE, param = 0.5, position = {0.45, 0.175, 0.7}, rotation = {0, 1.5707963267948966, 0}, size = {0.7, 0.65, 0.8}, mirror = .X},
      {unit = .WEDGE, param = 0.5, position = {0.45, -0.375, 0.7}, rotation = {3.141592653589793, 1.5707963267948966, 0}, size = {0.7, 0.65, 0.8}, mirror = .X},
    },
  },
  {
    name = "neck",
    length = 0.1,
    joints = {
      {name = "bend", kind = .BALL, bare = true, min = {-0.35, -0.3, -0.25}, max = {0.35, 0.3, 0.25}},
    },
    slots = {
      {name = "head", position = {0, 0, 0}, normal = {0, -0.11971220728891936, -0.9928086358538663}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .CONE, param = 0.88, position = {0, 0.05, 0}, rotation = {3.141592653589793, 0, 0}, size = {0.9, 0.1, 0.9}},
    },
  },
  {
    name = "head",
    joints = {
      {name = "nod", kind = .BALL, bare = true, min = {-0.5, -0.3, -0.2}, max = {0.5, 0.3, 0.2}},
    },
    slots = {
      {name = "jaw", position = {0, -0.2, 0.8}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, 0, 0.3}, size = {0.8, 0.8, 0.4}},
      {unit = .BOX, position = {0, 0.1, 0.8}, size = {0.8, 0.6, 0.6}},
      {unit = .WEDGE, param = 0.5, position = {0, 0.1, 1.45}, size = {0.8, 0.6, 0.7}},
      {unit = .WEDGE, param = 0.6, position = {0.5, 0.37, 0.38}, rotation = {-0.2, 0, -0.15}, size = {0.2, 0.3, 0.16}, mirror = .X},
      {unit = .WEDGE, param = 0.6, position = {0.31, -0.425, 1.7}, rotation = {1.5708, 0, 0}, size = {0.21, 0.18, 0.75}, mirror = .X},
    },
  },
  {
    name = "jaw",
    joints = {
      {name = "jaw", kind = .HINGE, min = {0, 0, 0}, max = {1, 0, 0}},
    },
    shapes = {
      {unit = .WEDGE, param = 0.6, position = {0, -0.13, 0.42}, rotation = {3.1416, 0, 0}, size = {0.5, 0.3, 0.84}},
    },
  },
  {
    name = "belly1",
    joints = {
      {name = "bend", kind = .BALL, min = {-0.3, -0.3, -0.3}, max = {0.3, 0.3, 0.3}},
    },
    slots = {
      {name = "next", position = {0, -0.34, 0}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .CYLINDER, position = {0, -0.15, 0}, size = {0.7, 0.3, 0.7}},
    },
  },
  {
    name = "belly2",
    joints = {
      {name = "bend", kind = .HINGE, bare = true, min = {-0.4, 0, 0}, max = {0.4, 0, 0}},
    },
    slots = {
      {name = "next", position = {0, -0.3, 0}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .CYLINDER, position = {0, -0.15, 0}, size = {0.95, 0.3, 0.95}},
    },
  },
  {
    name = "pelvis",
    joints = {
      {name = "bend", kind = .BALL, min = {-0.3, -0.3, -0.3}, max = {0.3, 0.3, 0.3}},
    },
    slots = {
      {name = "hip", position = {0.5, -0.4, -0}, normal = {1, 0, 0}, forward = {0, 1, 0}, mirror = .X},
      {name = "tail", position = {0, -0.8, -0.15}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, -0.4, -0.1}, size = {1, 0.8, 0.7}},
      {unit = .BOX, position = {0, -0.4, 0.3}, size = {0.85, 0.7, 0.4}},
    },
  },
  {
    name = "tail",
    length = 0.45,
    joints = {
      {name = "bend", kind = .BALL, bare = true, min = {-0.4, -0.4, -0.3}, max = {0.4, 0.4, 0.3}},
    },
    shapes = {
      {unit = .CONE, param = 0.85, position = {0, 0.225, 0}, rotation = {3.141592653589793, 0, 0}, size = {0.26, 0.45, 0.26}},
    },
  },
  {
    name = "fupper",
    joints = {
      {name = "shrug", kind = .SLIDE, bare = true, twist = 3.1416, min = {0, 0, -0.1}, max = {0, 0, 0.3}},
      {name = "shoulder", kind = .DISC, min = {-0.001, -1.3, -0.001}, max = {0.001, 1.3, 0.001}},
    },
    slots = {
      {name = "elbow", position = {0, -0.85, 0}, normal = {0, -1, 0}, forward = {0, 0, 1}},
    },
    shapes = {
      {unit = .BOX, position = {0, -0.425, 0}, size = {0.5, 0.85, 0.4}},
    },
  },
  {
    name = "flower",
    joints = {
      {name = "elbow", kind = .HINGE, min = {-2.3, 0, 0}, max = {2, 0, 0}},
    },
    slots = {
      {name = "wrist", position = {0, -0.95, 0}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, -0.475, 0}, size = {0.3, 0.95, 0.34}},
    },
  },
  {
    name = "fpalm",
    joints = {
      {name = "wrist", kind = .HINGE, min = {-1.3, 0, 0}, max = {0.9, 0, 0}},
    },
    slots = {
      {name = "hub", position = {0, -0.3, 0}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, -0.15, 0.02}, size = {0.22, 0.3, 0.26}},
    },
  },
  {
    name = "hthigh",
    joints = {
      {name = "shrug", kind = .SLIDE, bare = true, twist = 3.1416, min = {0, 0, -0.1}, max = {0, 0, 0.3}},
      {name = "hip", kind = .DISC, min = {-0.001, -1.4, -0.001}, max = {0.001, 1.2, 0.001}},
    },
    slots = {
      {name = "knee", position = {0, -1.05, 0}, normal = {0, -1, 0}, forward = {0, 0, 1}},
    },
    shapes = {
      {unit = .WEDGE, param = 0.25, position = {0, -0.525, 0}, rotation = {0, -1.5708, 3.1416}, size = {0.58, 1.05, 0.8}},
    },
  },
  {
    name = "hshin",
    joints = {
      {name = "knee", kind = .HINGE, min = {-0.2, 0, 0}, max = {2.5, 0, 0}},
    },
    slots = {
      {name = "hock", position = {0, -0.8, 0}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, -0.4, 0}, size = {0.4, 0.8, 0.4}},
    },
  },
  {
    name = "hpalm",
    joints = {
      {name = "hock", kind = .HINGE, min = {-1.3, 0, 0}, max = {0.8, 0, 0}},
    },
    slots = {
      {name = "hub", position = {0, -0.4, 0}, normal = {0, -1, 0}, forward = {1, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, -0.2, 0}, size = {0.2, 0.4, 0.22}},
    },
  },
  {
    name = "hub",
    length = 0.14,
    joints = {
      {name = "knuckle", kind = .HINGE, min = {-0.8, 0, 0}, max = {0.8, 0, 0}},
    },
    slots = {
      {name = "finger", position = {-0.12, 0.07, 0.32}, normal = {0, 0, 1}, forward = {1, 0, 0}, count = 3, step = {0.12, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, 0.07, -0.1}, size = {0.3, 0.14, 0.2}},
      {unit = .BOX, position = {0, 0.07, 0.16}, size = {0.38, 0.14, 0.32}},
    },
  },
  {
    name = "finger",
    length = 0.22,
    joints = {
      {name = "curl", kind = .PIN, min = {-0.3, 0, 0}, max = {1, 0, 0}},
    },
    shapes = {
      {unit = .BOX, position = {0, 0.11, 0}, size = {0.1, 0.22, 0.08}},
    },
  },
}

INSTANCES := [?]Instance{
  {name = "hop", part = "hop"},
  {name = "torso", part = "torso", parent = "hop"},
  {name = "neck", part = "neck", parent = "torso", slot = "neck", repeat = 3, taper = 0.93},
  {name = "head", part = "head", parent = "neck", slot = "head"},
  {name = "jaw", part = "jaw", parent = "head", slot = "jaw"},
  {name = "belly1", part = "belly1", parent = "torso", slot = "belly"},
  {name = "belly2", part = "belly2", parent = "belly1", slot = "next"},
  {name = "pelvis", part = "pelvis", parent = "belly2", slot = "next"},
  {name = "tail", part = "tail", parent = "pelvis", slot = "tail", repeat = 9, taper = 0.93},
  {name = "fupper", part = "fupper", parent = "torso", slot = "shoulder", leg = true},
  {name = "flower", part = "flower", parent = "fupper", slot = "elbow", leg = true},
  {name = "fpalm", part = "fpalm", parent = "flower", slot = "wrist", leg = true},
  {name = "fhub", part = "hub", parent = "fpalm", slot = "hub", leg = true},
  {name = "ffinger", part = "finger", parent = "fhub", slot = "finger", leg = true},
  {name = "hthigh", part = "hthigh", parent = "pelvis", slot = "hip", leg = true},
  {name = "hshin", part = "hshin", parent = "hthigh", slot = "knee", leg = true},
  {name = "hpalm", part = "hpalm", parent = "hshin", slot = "hock", leg = true},
  {name = "hhub", part = "hub", parent = "hpalm", slot = "hub", leg = true},
  {name = "hfinger", part = "finger", parent = "hhub", slot = "finger", leg = true},
}

STANCE := [?]Move{
  {ramp = {1, -1.2}, by = {{"tail.bend", {0, 0, -0.25}}}},
  {by = {{"hop.hop", {0, 2.83, 0}}, {"jaw.jaw", {0.05, 0, 0}}}},
  {twin = .WITH, by = {{"l_hshin.knee", {1.1, 0, 0}}, {"l_hpalm.hock", {-1, 0, 0}}, {"l_flower.elbow", {-0.55, 0, 0}}, {"l_fpalm.wrist", {-0.4, 0, 0}}, {"l_hthigh.hip", {0.1, 0, 0}}, {"l_fupper.shoulder", {-0.45, 0, 0}}}},
}

TIGER := Model {
  parts    = PARTS[:],
  assembly = INSTANCES[:],
  pose     = STANCE[:],
  gait     = {pattern = .WALK, stride = 1.1, swing = 0.25, height = 0.6, shrug = 0.5, lean = 1, foot = 0.5, toe = 0.7, period = {0.9, 1.1}},
}
