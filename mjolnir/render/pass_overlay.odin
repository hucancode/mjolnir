package render

import "core:math/linalg"
import "core:slice"
import "rhi"

// The overlay draws render's 2D batches (OverlayBatch) into the backbuffer after post-processing,
// with one pipeline and one vertex stream.

@(private = "file")
OverlayPush :: struct {
  projection: matrix[4, 4]f32,
  texture:    TextureHandle,
  sampler:    u32,
}

@(private)
overlay_init :: proc(self: ^Renderer) -> bool {
  self.overlay_batches = make([dynamic]OverlayBatch, 0, 64)
  self.overlay_vertices = make([dynamic]Vertex2D, 0, self.config.overlay_vertices)
  self.overlay_indices = make([dynamic]u32, 0, self.config.overlay_indices)
  attributes := [?]rhi.VertexAttribute {
    {location = 0, format = .F32X2, offset = u32(offset_of(Vertex2D, pos))},
    {location = 1, format = .F32X2, offset = u32(offset_of(Vertex2D, uv))},
    {location = 2, format = .UNORM8X4, offset = u32(offset_of(Vertex2D, color))},
    {location = 3, format = .U32, offset = u32(offset_of(Vertex2D, shape))},
  }
  streams := [?]rhi.VertexBuffer{{stride = size_of(Vertex2D), attributes = attributes[:]}}
  formats := [?]TextureFormat{.BACKBUFFER}
  desc := rhi.GraphicsPipelineDesc {
    shader = shader_source("ui"),
    layout = pipeline_layout(self, .OVERLAY, .SINGLE),
    vertex = streams[:],
    color_formats = formats[:],
    blend = .ALPHA,
  }
  self.pipelines[.OVERLAY] = dev.graphics_pipeline_create(&self.gpu, desc) or_return
  return true
}

// Writes the frame's 2D vertices and indices into its buffers, doubling a buffer they outgrew.
// Once the frame's previous submission is done.
@(private)
overlay_upload :: proc(self: ^Renderer, f: u32) {
  if len(self.overlay_indices) == 0 do return
  vertices, indices := len(self.overlay_vertices) * size_of(Vertex2D), len(self.overlay_indices) * size_of(u32)
  if have := self.buffer_sizes[.OVERLAY_VERTICES][f]; vertices > have {
    if !buffer_replace(self, .OVERLAY_VERTICES, int(f), max(vertices, 2 * have)) do return
  }
  if have := self.buffer_sizes[.OVERLAY_INDICES][f]; indices > have {
    if !buffer_replace(self, .OVERLAY_INDICES, int(f), max(indices, 2 * have)) do return
  }
  dev.buffer_write(&self.gpu, self.buffers[.OVERLAY_VERTICES][f], 0, slice.to_bytes(self.overlay_vertices[:]))
  dev.buffer_write(&self.gpu, self.buffers[.OVERLAY_INDICES][f], 0, slice.to_bytes(self.overlay_indices[:]))
}

// Over the presented image, after everything else that draws it.
@(private)
overlay_declare :: proc(self: ^Renderer) {
  if len(self.overlay_indices) == 0 do return
  declare(self, "overlay", .RASTER, .OVERLAY, 0, texture_use(BACKBUFFER, .COLOR))
}

@(private)
overlay_record :: proc(self: ^Renderer, cmd: rhi.CommandList, f: u32) {
  colors := [1]rhi.ColorTarget{{texture = BACKBUFFER, load = .LOAD}}
  dev.cmd_begin_pass(&self.gpu, cmd, {colors = colors[:]})
  dev.cmd_bind_pipeline(&self.gpu, cmd, self.pipelines[.OVERLAY])
  scene_bind(self, cmd, .OVERLAY, f)
  extent := dev.extent(&self.gpu)
  // pixel y grows down, as clip-space y does
  push := OverlayPush{projection = linalg.matrix_ortho3d_f32(0, f32(extent.x), 0, f32(extent.y), -1, 1)}
  dev.cmd_bind_vertex(&self.gpu, cmd, 0, self.buffers[.OVERLAY_VERTICES][f], 0)
  dev.cmd_bind_index(&self.gpu, cmd, self.buffers[.OVERLAY_INDICES][f], 0)
  for &batch in self.overlay_batches {
    if batch.index_count == 0 do continue
    s := batch.scissor
    if s.z <= 0 || s.w <= 0 do continue
    dev.cmd_set_scissor(&self.gpu, cmd, u32(s.x), u32(s.y), u32(s.z), u32(s.w))
    texture_bind(self, cmd, .SINGLE, batch.texture)
    push.texture, push.sampler = batch.texture, batch.sampler
    dev.cmd_push(&self.gpu, cmd, &push, size_of(push))
    dev.cmd_draw_indexed(&self.gpu, cmd, batch.index_count, 1, batch.first_index, 0, 0)
  }
  dev.cmd_end_pass(&self.gpu, cmd)
}
