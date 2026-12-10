package render

import "../geometry"

import "rhi"

// Each MaterialType's pipeline is built against the targets of its pass; your shaders
// (material_shader_create) are forward types after the built-in ones.
@(private)
MaterialPass :: enum {
  // writes the G-buffer and depth, lit by the lighting pass
  GBUFFER,
  // alpha-blends into the lit image, depth-tested; only sprites and opaque custom shaders write depth
  FORWARD,
  // the highlighted sprites' colors (HighlightEffect), depth-tested against the forward pass's depth
  HIGHLIGHT,
}

@(private = "file")
MATERIAL_PASS_TARGETS := [MaterialPass][]CameraImage {
  .GBUFFER   = {.NORMAL, .ALBEDO, .METALLIC_ROUGHNESS, .EMISSIVE},
  .FORWARD   = {.FINAL_IMAGE},
  .HIGHLIGHT = {.HIGHLIGHT},
}

@(private = "file")
MATERIAL_PASS_TYPES := [MaterialPass][2]MaterialType {
  .GBUFFER   = {MaterialType(0), FIRST_FORWARD_TYPE},
  .FORWARD   = {FIRST_FORWARD_TYPE, MaterialType(DRAW_LISTS)},
  .HIGHLIGHT = {.SPRITE, MaterialType(DRAW_LISTS)},
}

// How a material shader draws, built-in or yours (material_shader_create): its source, face
// culling and blending, whether it writes depth in the forward pass (`opaque`), and whether it
// draws edges (`wireframe`). The pass is its type's (MATERIAL_PASS_TYPES).
@(private)
MaterialShaderDesc :: struct {
  source:    rhi.ShaderSource,
  cull:      rhi.CullMode,
  blend:     rhi.BlendMode,
  opaque:    bool,
  wireframe: bool,
  // pulls its vertices from the index buffer where there are no line polygons nor primitive
  // indices (WebGPU): its draws are non-indexed
  pulled:    bool,
  // the scene group it reads on a device without bindless (resources.odin SCENE_PASSES)
  scene:     ScenePass,
}

// The built-in material types.
@(private)
material_types :: proc() -> [MaterialType]MaterialShaderDesc {
  return #partial {
    .PBR          = {source = shader_source("gbuffer"), cull = .BACK},
    .TRANSPARENT  = {source = shader_source("transparent"), cull = .BACK, blend = .ALPHA},
    .WIREFRAME    = {source = shader_source("wireframe"), cull = .NONE, blend = .ALPHA, wireframe = true, pulled = true},
    .RANDOM_COLOR = {source = shader_source("random_color"), cull = .BACK, blend = .ALPHA, pulled = true},
    // opaque pixels write depth; semi-transparent ones are drawn again blended (sprite_blend_pipelines)
    .SPRITE       = {source = shader_source("sprite"), cull = .NONE, blend = .ALPHA, opaque = true, scene = .SPRITE},
    .SPRITE_INDEXED = {source = shader_source("sprite_indexed"), cull = .NONE, blend = .ALPHA, opaque = true, scene = .SPRITE},
  }
}

// The pipeline of a material shader drawn in `pass`.
@(private)
material_pipeline_create :: proc(self: ^Renderer, pass: MaterialPass, desc: MaterialShaderDesc) -> (rhi.Pipeline, bool) {
  return dev.graphics_pipeline_create(
    &self.gpu,
    {
      shader = desc.source,
      layout = pipeline_layout(self, desc.scene if desc.scene != .NONE else .MESH, .MATERIAL),
      vertex = mesh_vertex_streams(),
      topology = .LINE_LIST if desc.wireframe && !BINDLESS else .TRIANGLE_LIST,
      cull = desc.cull,
      color_formats = material_pass_formats(pass),
      blend = .NONE if pass == .HIGHLIGHT else desc.blend,
      depth = material_pass_depth(pass, desc.opaque),
      wireframe = desc.wireframe,
    },
  )
}

// The formats a material pass draws into, for the pipelines of anything drawn in it.
@(private)
material_pass_formats :: proc(pass: MaterialPass) -> []TextureFormat {
  targets := MATERIAL_PASS_TARGETS[pass]
  formats := make([]TextureFormat, len(targets), context.temp_allocator)
  images := CAMERA_IMAGES
  for a, i in targets do formats[i] = images[a].format
  return formats
}

// The depth the pipelines of a pass test: the G-buffer writes it, the forward pass reads, unless
// the pipeline is opaque (a sprite, whose cut-out pixels are, or a custom shader without
// blending), which writes it too; the highlight pass only reads.
@(private)
material_pass_depth :: proc(pass: MaterialPass, opaque := false) -> rhi.DepthState {
  return {write = pass == .GBUFFER || (pass == .FORWARD && opaque), compare = .LESS_EQUAL}
}

// The vertex stream of mesh draws: the vertex, then on a device that cannot tag draws with a
// first instance (WebGPU) the node index of the draw, one per instance, from a draw list.
@(private)
mesh_vertex_streams :: proc(position_only := false) -> []rhi.VertexBuffer {
  @(static) all := [?]rhi.VertexAttribute {
    {location = 0, format = .F32X3, offset = u32(offset_of(geometry.Vertex, position))},
    {location = 1, format = .F32X3, offset = u32(offset_of(geometry.Vertex, normal))},
    {location = 2, format = .F32X4, offset = u32(offset_of(geometry.Vertex, color))},
    {location = 3, format = .F32X2, offset = u32(offset_of(geometry.Vertex, uv))},
    {location = 4, format = .F32X4, offset = u32(offset_of(geometry.Vertex, tangent))},
  }
  @(static) node := [?]rhi.VertexAttribute{{location = 5, format = .U32, offset = 0}}
  streams := make([dynamic]rhi.VertexBuffer, context.temp_allocator)
  append(&streams, rhi.VertexBuffer{stride = size_of(geometry.Vertex), attributes = all[:1] if position_only else all[:]})
  when !BINDLESS do append(&streams, rhi.VertexBuffer{stride = size_of(u32), step = .INSTANCE, attributes = node[:]})
  return streams[:]
}

@(private)
material_init :: proc(self: ^Renderer) -> bool {
  types := material_types()
  for pass in MaterialPass {
    range := MATERIAL_PASS_TYPES[pass]
    for type in range[0] ..< min(range[1], MaterialType(len(MaterialType))) {
      self.material_pipelines[pass][int(type)] = material_pipeline_create(self, pass, types[type]) or_return
      self.material_blended[type] = types[type].blend != .NONE && !types[type].opaque
    }
  }
  for type, i in SPRITE_TYPES {
    blend := types[type]
    blend.opaque = false
    self.sprite_blend_pipelines[i] = material_pipeline_create(self, .FORWARD, blend) or_return
  }
  return true
}

// The sprite types: each draws its opaque pixels, then (sprite_blend_pipelines) its semi-transparent ones.
@(private = "file")
SPRITE_TYPES :: [2]MaterialType{.SPRITE, .SPRITE_INDEXED}

// Which draw of a pass a mesh shader is in (shader/mesh.slang DRAW_*): the sprite shader's
// cut-out pixels, then its blended ones; the highlight pass's.
@(private)
MeshDraw :: enum u32 {
  COLOR,
  BLENDED,
  HIGHLIGHT,
}

// Matches the push block of the mesh shaders (shader/mesh.slang).
@(private = "file")
MeshPush :: struct {
  camera_index: u32,
  // the sun's light and node (Renderer.sun), light 0 for none
  sun_light:    u32,
  sun_node:     u32,
  draw:         MeshDraw,
}

// The draw list keys and pipelines of the types `filter` draws in `pass`, in type order; a type's
// draw list key (material_list) is the type, and a free shader's has no pipeline.
@(private = "file")
material_draws :: proc(self: ^Renderer, pass: MaterialPass, filter: CameraFilter, keys: ^[DRAW_LISTS]u32, pipelines: ^[DRAW_LISTS]rhi.Pipeline) -> (count: int) {
  types := MATERIAL_PASS_TYPES[pass]
  for blended in ([2]bool{false, true}) {
    for t in types[0] ..< types[1] {
      p := self.material_pipelines[pass][int(t)]
      if p == 0 || int(t) not_in filter.types || self.material_blended[t] != blended do continue
      keys[count], pipelines[count] = u32(t), p
      count += 1
    }
  }
  return
}

// Every mesh draw reads the camera it draws for, and custom materials the sun.
@(private = "file")
mesh_push :: proc(self: ^Renderer, cam: u32, draw: MeshDraw) -> MeshPush {
  push := MeshPush{camera_index = cam, draw = draw}
  if self.sun != 0 {
    p := write_table(self, .LIGHT_PLACEMENTS, LightPlacement)[self.sun - 1]
    push.sun_light, push.sun_node = u32(p.light), p.node
  }
  return push
}

// Camera g.arg's pass: its uses are its color targets (MATERIAL_PASS_TARGETS) then its depth.
// The forward pass draws the staged draws and the particles last, over everything its material
// lists drew.
@(private)
material_record :: proc(self: ^Renderer, cmd: rhi.CommandList, f: u32, g: GraphPass, pass: MaterialPass) {
  cam := g.arg
  filter := self.camera_targets[cam].filter
  targets := MATERIAL_PASS_TARGETS[pass]
  colors := make([]rhi.ColorTarget, len(targets), context.temp_allocator)
  // without a lighting pass the forward pass starts the image
  load: rhi.LoadOp = .CLEAR if pass == .GBUFFER || !filter_deferred(filter) else .LOAD
  clear := filter.clear if pass == .FORWARD else [4]f32{0, 0, 0, 1}
  for _, i in targets do colors[i] = {texture = pass_texture(self, g, i), load = load, clear = clear}
  depth := rhi.DepthTarget{texture = pass_texture(self, g, len(targets)), load = load, clear = 1, store = true}
  dev.cmd_begin_pass(&self.gpu, cmd, {colors = colors, depth = depth})
  defer dev.cmd_end_pass(&self.gpu, cmd)
  defer if pass == .FORWARD {
    gpu_draws_record(self, cmd, f, cam)
    particles_draw(self, cmd, f, cam)
  }
  keys: [DRAW_LISTS]u32
  pipelines: [DRAW_LISTS]rhi.Pipeline
  count := material_draws(self, pass, filter, &keys, &pipelines)
  if count == 0 do return
  push := mesh_push(self, cam, .COLOR)
  pipeline_bind(self, cmd, pipelines[0], .MESH, f, &push, .MATERIAL)
  // the lists this frame's cull just wrote: the camera's slot
  mesh_buffers_bind(self, cmd)
  draw_list_draw(self, cmd, cam, 0, keys[:count], pipelines[:count], f, transmute(u32)(filter.types))
  if pass == .FORWARD {
    blend_keys: [len(SPRITE_TYPES)]u32
    blend_pipelines: [len(SPRITE_TYPES)]rhi.Pipeline
    n := 0
    for type, i in SPRITE_TYPES {
      if self.sprite_blend_pipelines[i] == 0 || int(type) not_in filter.types do continue
      blend_keys[n], blend_pipelines[n] = u32(type), self.sprite_blend_pipelines[i]
      n += 1
    }
    if n > 0 {
      push.draw = .BLENDED
      pipeline_bind(self, cmd, blend_pipelines[0], .MESH, f, &push, .MATERIAL)
      mesh_buffers_bind(self, cmd)
      draw_list_draw(self, cmd, cam, 0, blend_keys[:n], blend_pipelines[:n], f, transmute(u32)(filter.types))
    }
  }
}

// Camera g.arg's highlight pass: its uses are the mask, then the depth the forward pass wrote.
// The types that take part draw their highlight colors into a cleared mask where they are nearest.
@(private)
highlight_record :: proc(self: ^Renderer, cmd: rhi.CommandList, f: u32, g: GraphPass) {
  cam := g.arg
  filter := self.camera_targets[cam].filter
  colors := [1]rhi.ColorTarget{{texture = pass_texture(self, g, 0), load = .CLEAR}}
  depth := rhi.DepthTarget{texture = pass_texture(self, g, 1), load = .LOAD, read_only = true}
  dev.cmd_begin_pass(&self.gpu, cmd, {colors = colors[:], depth = depth})
  defer dev.cmd_end_pass(&self.gpu, cmd)
  keys: [DRAW_LISTS]u32
  pipelines: [DRAW_LISTS]rhi.Pipeline
  count := material_draws(self, .HIGHLIGHT, filter, &keys, &pipelines)
  if count == 0 do return
  push := mesh_push(self, cam, .HIGHLIGHT)
  pipeline_bind(self, cmd, pipelines[0], .MESH, f, &push, .MATERIAL)
  mesh_buffers_bind(self, cmd)
  draw_list_draw(self, cmd, cam, 0, keys[:count], pipelines[:count], f, transmute(u32)(filter.types))
}
