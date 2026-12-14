package vulkan_backend

import rhi "../rhi"

import "base:intrinsics"
import "core:log"
import "core:math"
import "core:strings"
import vk "vendor:vulkan"

// The backend's half of rhi's explicit contract (rhi/device.odin): PROCS is the conformance
// check, every proc below is one of its fields. Nothing here decides: a barrier is the one the
// caller recorded, a submission waits on what the caller named, and bindless, push constants,
// indirect count and layered rendering are exposed through rhi.Caps as they are.

PROCS :: rhi.Procs(Backend, WindowHandle) {
  init                            = init,
  window_size                     = window_size,
  ready                           = ready,
  shutdown                        = shutdown,
  wait_idle                       = wait_idle,
  tick                            = tick,
  frame_serial                    = frame_serial,
  extent                          = extent,
  resize                          = resize,
  caps                            = rhi_caps,
  memory_stats                    = rhi_memory_stats,
  texture_create                  = texture_create,
  texture_destroy                 = texture_destroy,
  texture_desc                    = texture_desc,
  buffer_create                   = rhi_buffer_create,
  buffer_retire                   = rhi_buffer_retire,
  buffer_write                    = rhi_buffer_write,
  buffer_copy                     = rhi_buffer_copy,
  bindless_write                  = rhi_bindless_write,
  buffer_read                     = rhi_buffer_read,
  bind_layout_create              = rhi_bind_layout_create,
  bind_group_create               = rhi_bind_group_create,
  bind_group_retire               = rhi_bind_group_retire,
  compute_pipeline_create         = rhi_compute_pipeline_create,
  graphics_pipeline_create        = rhi_graphics_pipeline_create,
  pipeline_retire                 = rhi_pipeline_retire,
  frame_wait                      = rhi_frame_wait,
  frame_begin                     = rhi_frame_begin,
  submit                          = rhi_submit,
  frame_present                   = rhi_frame_present,
  frame_timings                   = rhi_frame_timings,
  cmd_begin                       = rhi_cmd_begin,
  cmd_end                         = rhi_cmd_end,
  cmd_flush_uploads               = rhi_cmd_flush_uploads,
  cmd_begin_pass                  = rhi_cmd_begin_pass,
  cmd_end_pass                    = rhi_cmd_end_pass,
  cmd_begin_compute               = rhi_cmd_begin_compute,
  cmd_end_compute                 = rhi_cmd_end_compute,
  cmd_label_begin                 = rhi_cmd_label_begin,
  cmd_label_end                   = rhi_cmd_label_end,
  cmd_bind_pipeline               = rhi_cmd_bind_pipeline,
  cmd_bind_group                  = rhi_cmd_bind_group,
  cmd_bind_bindless               = rhi_cmd_bind_bindless,
  cmd_push                        = rhi_cmd_push,
  cmd_set_scissor                 = rhi_cmd_set_scissor,
  cmd_set_viewport                = rhi_cmd_set_viewport,
  cmd_bind_vertex                 = rhi_cmd_bind_vertex,
  cmd_bind_index                  = rhi_cmd_bind_index,
  cmd_draw                        = rhi_cmd_draw,
  cmd_draw_indexed                = rhi_cmd_draw_indexed,
  cmd_draw_indirect               = rhi_cmd_draw_indirect,
  cmd_draw_indexed_indirect       = rhi_cmd_draw_indexed_indirect,
  cmd_draw_indexed_indirect_count = rhi_cmd_draw_indexed_indirect_count,
  cmd_dispatch                    = rhi_cmd_dispatch,
  cmd_dispatch_indirect           = rhi_cmd_dispatch_indirect,
  cmd_fill_buffer                 = rhi_cmd_fill_buffer,
  cmd_copy_buffer                 = rhi_cmd_copy_buffer,
  cmd_copy_backbuffer             = rhi_cmd_copy_backbuffer,
  cmd_barrier                     = rhi_cmd_barrier,
}

// Sets per pool of bind groups: a full pool chains another of the same size.
@(private = "file")
RHI_POOL_SETS :: 4096

@(private = "file")
PUSH_STAGES :: vk.ShaderStageFlags{.VERTEX, .FRAGMENT, .COMPUTE}

// Sets a pipeline layout may have, the bindless arrays included.
@(private = "file")
MAX_PIPELINE_SETS :: 8

// A pipeline layout is what makes it: pipelines of the same interface share one, so the sets
// bound for one stay bound for the next.
@(private)
PipelineLayoutKey :: struct {
  sets:      [MAX_PIPELINE_SETS]vk.DescriptorSetLayout,
  count:     u32,
  push_size: u32,
}

// Timed label scopes per frame slot; two timestamps each.
@(private = "file")
MAX_TIMED_SCOPES :: 256

// Label scopes open at once in one list.
@(private = "file")
MAX_LABEL_DEPTH :: 16


// A thread's lists of one queue and frame slot; `cursor` of them are taken since the reset.
@(private)
CmdPool :: struct {
  pool:   vk.CommandPool,
  lists:  [dynamic]Cmd,
  cursor: int,
}

@(private)
TimingSlot :: struct {
  queries: vk.QueryPool,
  // scopes begun, in any thread; past MAX_TIMED_SCOPES they are not timed
  count:   u32,
  scopes:  [MAX_TIMED_SCOPES]rhi.Timing,
}

@(private)
Layout :: struct {
  set_layout: vk.DescriptorSetLayout,
  kinds:      []rhi.BindKind,
}

@(private)
Group :: struct {
  set:   vk.DescriptorSet,
  // the pool set came from
  pool:  vk.DescriptorPool,
  views: [dynamic]vk.ImageView,
}

@(private)
Pipeline :: struct {
  pipeline:     vk.Pipeline,
  layout:       vk.PipelineLayout,
  bind_point:   vk.PipelineBindPoint,
  // the set of the bindless arrays, when the layout has them
  bindless_set: u32,
}

// One command list: a command buffer, the pipeline bound on it and the sets bound per bind
// point (graphics, compute), so a set already bound with the same layout is not bound again.
@(private)
Cmd :: struct {
  cb:         vk.CommandBuffer,
  pipeline:   rhi.Pipeline,
  queue:      rhi.Queue,
  // renders into the backbuffer: ends in the present layout
  presenting: bool,
  bound:      [2]BoundSets,
  // the frame slot it was begun in, and its open label scopes (their timed index, or
  // MAX_TIMED_SCOPES when untimed)
  slot:       u32,
  labels:     [MAX_LABEL_DEPTH]u32,
  depth:      u32,
}

// A CommandList packs where its Cmd is: cmd_pools[thread][queue][slot].lists[index].
#assert(rhi.MAX_RECORD_THREADS <= 8 && len(rhi.Queue) <= 2 && FRAMES_IN_FLIGHT <= 16)

@(private = "file")
cmd_get :: proc(b: ^Backend, handle: rhi.CommandList) -> ^Cmd {
  h := u32(handle)
  return &b.cmd_pools[h & 7][rhi.Queue(h >> 3 & 1)][h >> 4 & 15].lists[h >> 8]
}

@(private)
BoundSets :: struct {
  layout: vk.PipelineLayout,
  sets:   [MAX_PIPELINE_SETS]vk.DescriptorSet,
}

// Makes what rhi needs from the start: a timestamp pool per frame slot, when timed.
@(private)
rhi_init :: proc(b: ^Backend) -> vk.Result {
  if !timestamps_supported(&b.gctx) do return .SUCCESS
  info := vk.QueryPoolCreateInfo {
    sType      = .QUERY_POOL_CREATE_INFO,
    queryType  = .TIMESTAMP,
    queryCount = 2 * MAX_TIMED_SCOPES,
  }
  for &t in b.timing {
    vk.CreateQueryPool(b.gctx.device, &info, nil, &t.queries) or_return
    vk.ResetQueryPool(b.gctx.device, t.queries, 0, 2 * MAX_TIMED_SCOPES)
  }
  return .SUCCESS
}

// Frees what rhi made that shutdown has not: lists, the set pool and the layouts of groups.
@(private)
rhi_shutdown :: proc(b: ^Backend) {
  device := b.gctx.device
  for &thread in b.cmd_pools do for &queue in thread do for &p in queue {
    delete(p.lists)
    if p.pool != 0 do vk.DestroyCommandPool(device, p.pool, nil)
  }
  for t in b.timing do if t.queries != 0 do vk.DestroyQueryPool(device, t.queries, nil)
  delete(b.timings)
  for &buf in b.buffers.items do if buf.buffer != 0 do buffer_destroy(&b.gctx, &buf)
  for view in b.storage_views do if view != 0 do vk.DestroyImageView(device, view, nil)
  delete(b.storage_views)
  for &g in b.groups.items {
    for v in g.views do vk.DestroyImageView(device, v, nil)
    delete(g.views)
  }
  for pool in b.set_pools do vk.DestroyDescriptorPool(device, pool, nil)
  delete(b.set_pools)
  for &l in b.layouts.items {
    if l.set_layout != 0 do vk.DestroyDescriptorSetLayout(device, l.set_layout, nil)
    delete(l.kinds)
  }
  for &p in b.pipelines.items do if p.pipeline != 0 do vk.DestroyPipeline(device, p.pipeline, nil)
  for _, layout in b.pipeline_layouts do vk.DestroyPipelineLayout(device, layout, nil)
  delete(b.pipeline_layouts)
  rhi.pool_destroy(&b.buffers)
  delete(b.readbacks)
  rhi.pool_destroy(&b.layouts)
  rhi.pool_destroy(&b.groups)
  rhi.pool_destroy(&b.pipelines)
}

// Exact: the blocks vkAllocateMemory gave the allocator, and what resources take of them.
@(private)
rhi_memory_stats :: proc(b: ^Backend) -> rhi.MemoryStats {
  return allocator_stats(&b.gctx.allocator)
}

@(private)
rhi_caps :: proc(b: ^Backend) -> rhi.Caps {
  return {
    multi_draw_indirect_count = b.gctx.draw_indirect_count,
    async_compute = has_async_compute(&b.gctx),
    indirect_first_instance = true,
    timestamps = timestamps_supported(&b.gctx),
    backbuffer_copy = true,
    backbuffer_bgra = b.swapchain.format.format == .B8G8R8A8_SRGB || b.swapchain.format.format == .B8G8R8A8_UNORM,
    max_buffer_size = int(b.gctx.device_properties.limits.maxStorageBufferRange),
  }
}

// Timestamps reset from the CPU, so a slot's scopes are read and reset in frame_wait.
@(private = "file")
timestamps_supported :: proc(gctx: ^GPUContext) -> bool {
  return gctx.host_query_reset && gctx.timestamp_bits[0] > 0 && gctx.device_properties.limits.timestampPeriod > 0
}

// A READBACK buffer is a ring of READBACK_SLOTS copies, `size` bytes apart: frame n copies into
// slot n % READBACK_SLOTS, and the one past the frames in flight keeps a finished copy to read.
@(private)
Readback :: struct {
  size:   int,
  // per slot: the frame that copied into it + 1, 0 for none
  copied: [READBACK_SLOTS]u64,
}

@(private)
READBACK_SLOTS :: FRAMES_IN_FLIGHT + 1

@(private)
rhi_buffer_create :: proc(b: ^Backend, desc: rhi.BufferDesc) -> (rhi.Buffer, bool) {
  // any buffer may be copied from and into (buffer_copy, cmd_copy_buffer)
  usage: vk.BufferUsageFlags = {.TRANSFER_SRC, .TRANSFER_DST}
  for u in desc.usage do usage += {BUFFER_USAGES[u]}
  size := max(desc.size, 16)
  if desc.memory == .READBACK do size *= READBACK_SLOTS
  buffer, res := buffer_create(
    &b.gctx,
    vk.DeviceSize(size),
    usage,
    host_visible = desc.memory != .GPU,
    host_cached = desc.memory == .READBACK,
    prefer_device_local = desc.memory == .UPLOAD,
  )
  if !check(res, "rhi buffer") do return 0, false
  slot := rhi.Buffer(rhi.pool_take(&b.buffers, buffer))
  if desc.memory == .READBACK do b.readbacks[slot] = {size = max(desc.size, 16)}
  return slot, true
}

// Where a copy into dst lands: a READBACK buffer's slot of this frame, which it marks.
@(private = "file")
copy_target :: proc(b: ^Backend, dst: rhi.Buffer, offset: int) -> vk.DeviceSize {
  rb, ok := &b.readbacks[dst]
  if !ok do return vk.DeviceSize(offset)
  slot := int(b.gctx.frame_serial % READBACK_SLOTS)
  rb.copied[slot] = b.gctx.frame_serial + 1
  return vk.DeviceSize(slot * rb.size + offset)
}

// Destroyed RETIRE_GRACE frames on, once no frame in flight reads it.
@(private)
rhi_buffer_retire :: proc(b: ^Backend, handle: rhi.Buffer) {
  if handle == 0 do return
  delete_key(&b.readbacks, handle)
  defer_destroy(&b.gctx, b.buffers.items[handle])
  rhi.pool_release(&b.buffers, u32(handle))
}

// The latest copy a finished frame left in a READBACK buffer (zeros before the first).
@(private)
rhi_buffer_read :: proc(b: ^Backend, handle: rhi.Buffer, offset: int, dst: []u8) -> (frame: u64, ok: bool) {
  rb := b.readbacks[handle] or_return
  mapped := allocation_mapped(&b.gctx, b.buffers.items[handle].memory)
  if mapped == nil do return 0, false
  slot: u64
  for c, i in rb.copied do if c > frame && c <= b.completed do frame, slot = c, u64(i)
  if frame == 0 {
    for &v in dst do v = 0
    return 0, true
  }
  copy(dst, mapped[int(slot) * rb.size + offset:][:len(dst)])
  return frame, true
}

// Registers a resource in one of the bindless arrays; the caller guarantees no submitted work
// still reads the entry it replaces.
@(private)
rhi_bindless_write :: proc(b: ^Backend, array: rhi.BindlessArray, index: u32, resource: rhi.BindResource) {
  set := b.bindless_set
  if index >= bindless_sizes(b)[array] {
    log.errorf("Bindless %v index %d is past the device's %d", array, index, bindless_sizes(b)[array])
    return
  }
  switch array {
  case .STORAGE_IMAGES:
    view_ref, ok := resource.(rhi.TextureView)
    img := texture_image(b, view_ref.texture) if ok else nil
    if img == nil do return
    old := b.storage_views[index]
    if old != 0 do defer_destroy(&b.gctx, old)
    view, res := mip_view_create(b, img, u32(max(view_ref.mip, 0)))
    if !check(res, "rhi storage view") do return
    b.storage_views[index] = view
    write_descriptor(&b.gctx, set, BINDING_STORAGE_IMAGES, index, .STORAGE_IMAGE, vk.DescriptorImageInfo{imageView = view, imageLayout = .GENERAL})
  case .STORAGE_BUFFERS, .EXTRA_BUFFERS:
    range, ok := resource.(rhi.BufferRange)
    if !ok do return
    buffer := &b.buffers.items[range.buffer]
    write_descriptor(&b.gctx, set, BINDLESS_ARRAY_BINDINGS[array], index, .STORAGE_BUFFER, vk.DescriptorBufferInfo{buffer = buffer.buffer, range = buffer.size})
  }
}

@(private)
rhi_buffer_write :: proc(b: ^Backend, handle: rhi.Buffer, offset: int, data: []u8) -> bool {
  if len(data) == 0 do return true
  buffer := &b.buffers.items[handle]
  if mapped := allocation_mapped(&b.gctx, buffer.memory); mapped != nil {
    copy(mapped[offset:][:len(data)], data)
    return true
  }
  return check(queue_buffer_write(&b.gctx, buffer, data, offset), "rhi buffer write")
}

// Queued with the staged writes; render retires src after, and RETIRE_GRACE outlasts the frame
// that records the copy.
@(private)
rhi_buffer_copy :: proc(b: ^Backend, src: rhi.Buffer, src_offset: int, dst: rhi.Buffer, dst_offset: int, size: int) {
  if size <= 0 do return
  region := vk.BufferCopy{srcOffset = vk.DeviceSize(src_offset), dstOffset = vk.DeviceSize(dst_offset), size = vk.DeviceSize(size)}
  queue_buffer_copy(&b.gctx, b.buffers.items[src].buffer, b.buffers.items[dst].buffer, region)
}

// A view of one mip: a cube's as its six layers, else one 2D level.
@(private = "file")
mip_view_create :: proc(b: ^Backend, img: ^Image, mip: u32) -> (vk.ImageView, vk.Result) {
  if img.desc.cube do return image_create_view(b.gctx.device, img, .D2_ARRAY, mip, 1, 0, 6)
  return image_create_view(b.gctx.device, img, .D2, base_mip = mip)
}

@(private = "file")
BUFFER_USAGES := [rhi.BufferUsage]vk.BufferUsageFlag {
  .STORAGE  = .STORAGE_BUFFER,
  .VERTEX   = .VERTEX_BUFFER,
  .INDEX    = .INDEX_BUFFER,
  .INDIRECT = .INDIRECT_BUFFER,
  .COPY_SRC = .TRANSFER_SRC,
  .COPY_DST = .TRANSFER_DST,
}

@(private = "file")
SHADER_STAGES := [rhi.ShaderStage]vk.ShaderStageFlag {
  .VERTEX   = .VERTEX,
  .FRAGMENT = .FRAGMENT,
  .COMPUTE  = .COMPUTE,
}

@(private = "file")
shader_stages :: proc(stages: bit_set[rhi.ShaderStage]) -> (flags: vk.ShaderStageFlags) {
  for s in stages do flags += {SHADER_STAGES[s]}
  return
}

@(private = "file")
DESCRIPTOR_TYPES := [rhi.BindKind]vk.DescriptorType {
  .STORAGE_BUFFER        = .STORAGE_BUFFER,
  .STORAGE_BUFFER_READ   = .STORAGE_BUFFER,
  .TEXTURE_FLOAT         = .SAMPLED_IMAGE,
  .TEXTURE_UNFILTERABLE  = .SAMPLED_IMAGE,
  .TEXTURE_DEPTH         = .SAMPLED_IMAGE,
  .TEXTURE_CUBE          = .SAMPLED_IMAGE,
  .TEXTURE_DEPTH_ARRAY   = .SAMPLED_IMAGE,
  .STORAGE_TEXTURE       = .STORAGE_IMAGE,
  .STORAGE_TEXTURE_ARRAY = .STORAGE_IMAGE,
}

@(private)
rhi_bind_layout_create :: proc(b: ^Backend, desc: rhi.BindLayoutDesc) -> (rhi.BindLayout, bool) {
  bindings := make([]DescriptorBinding, len(desc.entries), context.temp_allocator)
  kinds := make([]rhi.BindKind, len(desc.entries))
  for e, i in desc.entries {
    bindings[i] = {DESCRIPTOR_TYPES[e.kind], 1, shader_stages(e.stages)}
    kinds[i] = e.kind
  }
  layout, res := create_descriptor_layout(&b.gctx, ..bindings)
  if !check(res, "rhi bind layout") {
    delete(kinds)
    return 0, false
  }
  slot := rhi.pool_take(&b.layouts, {layout, kinds})
  return rhi.BindLayout(slot), true
}

@(private = "file")
set_pool_create :: proc(b: ^Backend) -> (pool: vk.DescriptorPool, ok: bool) {
  sizes := [?]vk.DescriptorPoolSize {
    {.STORAGE_BUFFER, RHI_POOL_SETS * 4},
    {.SAMPLED_IMAGE, RHI_POOL_SETS * 8},
    {.STORAGE_IMAGE, RHI_POOL_SETS},
  }
  info := vk.DescriptorPoolCreateInfo {
    sType         = .DESCRIPTOR_POOL_CREATE_INFO,
    flags         = {.FREE_DESCRIPTOR_SET},
    maxSets       = RHI_POOL_SETS,
    poolSizeCount = len(sizes),
    pPoolSizes    = raw_data(sizes[:]),
  }
  ok = check(vk.CreateDescriptorPool(b.gctx.device, &info, nil, &pool), "rhi set pool")
  if ok do append(&b.set_pools, pool)
  return
}

// From the newest pool, then the older ones (freed sets return to theirs), then a new pool.
@(private = "file")
set_allocate :: proc(b: ^Backend, layout: vk.DescriptorSetLayout) -> (set: vk.DescriptorSet, pool: vk.DescriptorPool, ok: bool) {
  layout := layout
  for i := len(b.set_pools) - 1; i >= -1; i -= 1 {
    if i >= 0 do pool = b.set_pools[i]
    else do pool = set_pool_create(b) or_return
    info := vk.DescriptorSetAllocateInfo {
      sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
      descriptorPool     = pool,
      descriptorSetCount = 1,
      pSetLayouts        = &layout,
    }
    res := vk.AllocateDescriptorSets(b.gctx.device, &info, &set)
    if res == .SUCCESS do return set, pool, true
    if (res != .ERROR_OUT_OF_POOL_MEMORY && res != .ERROR_FRAGMENTED_POOL) || i < 0 {
      check(res, "rhi bind group")
      return
    }
  }
  return
}

@(private)
rhi_bind_group_create :: proc(b: ^Backend, desc: rhi.BindGroupDesc) -> (rhi.BindGroup, bool) {
  layout := &b.layouts.items[desc.layout]
  set, pool, ok := set_allocate(b, layout.set_layout)
  if !ok do return 0, false
  slot := rhi.pool_take(&b.groups, {})
  group := &b.groups.items[slot]
  group.set, group.pool = set, pool
  for r, i in desc.resources {
    type := DESCRIPTOR_TYPES[layout.kinds[i]]
    switch v in r {
    case rhi.BufferRange:
      buffer := &b.buffers.items[v.buffer]
      range := vk.DeviceSize(v.size) if v.size > 0 else buffer.size - vk.DeviceSize(v.offset)
      write_descriptor(&b.gctx, set, u32(i), 0, type, vk.DescriptorBufferInfo{buffer = buffer.buffer, offset = vk.DeviceSize(v.offset), range = range})
    case rhi.TextureView:
      img := texture_image(b, v.texture)
      if img == nil do continue
      view := img.view
      if v.mip >= 0 {
        made, res := mip_view_create(b, img, u32(v.mip))
        if !check(res, "rhi bind group view") do continue
        append(&group.views, made)
        view = made
      }
      write_descriptor(&b.gctx, set, u32(i), 0, type, vk.DescriptorImageInfo{imageView = view, imageLayout = .GENERAL})
    }
  }
  return rhi.BindGroup(slot), true
}

@(private)
rhi_bind_group_retire :: proc(b: ^Backend, handle: rhi.BindGroup) {
  if handle == 0 do return
  group := &b.groups.items[handle]
  defer_destroy(&b.gctx, RetiredSet{group.pool, group.set})
  for v in group.views do defer_destroy(&b.gctx, v)
  delete(group.views)
  rhi.pool_release(&b.groups, u32(handle))
}

// The set layouts of desc, the bindless layout after them when asked, and the push range; made
// once per interface and shared.
@(private = "file")
pipeline_layout_get :: proc(b: ^Backend, desc: rhi.PipelineLayoutDesc) -> (layout: vk.PipelineLayout, bindless_set: u32, ok: bool) {
  key := PipelineLayoutKey{push_size = desc.push_size}
  for l in desc.layouts do if l != rhi.PUSH_GROUP {
    key.sets[key.count] = b.layouts.items[l].set_layout
    key.count += 1
  }
  bindless_set = key.count
  if desc.bindless {
    key.sets[key.count] = b.bindless_layout
    key.count += 1
  }
  if cached, found := b.pipeline_layouts[key]; found do return cached, bindless_set, true
  range := vk.PushConstantRange{stageFlags = PUSH_STAGES, size = max(desc.push_size, 4)}
  info := vk.PipelineLayoutCreateInfo {
    sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
    setLayoutCount         = key.count,
    pSetLayouts            = &key.sets[0],
    pushConstantRangeCount = 1 if desc.push_size > 0 else 0,
    pPushConstantRanges    = &range,
  }
  ok = check(vk.CreatePipelineLayout(b.gctx.device, &info, nil, &layout), "rhi pipeline layout")
  if ok do b.pipeline_layouts[key] = layout
  return
}

@(private)
rhi_compute_pipeline_create :: proc(b: ^Backend, desc: rhi.ComputePipelineDesc) -> (rhi.Pipeline, bool) {
  code := desc.shader
  if len(code) == 0 {
    log.errorf("Compute pipeline without SPIR-V")
    return 0, false
  }
  layout, bindless_set, layout_ok := pipeline_layout_get(b, desc.layout)
  if !layout_ok do return 0, false
  module, module_res := create_shader_module(b.gctx.device, code)
  if !check(module_res, "rhi shader module") do return 0, false
  defer vk.DestroyShaderModule(b.gctx.device, module, nil)
  info := vk.ComputePipelineCreateInfo {
    sType  = .COMPUTE_PIPELINE_CREATE_INFO,
    stage  = {sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.COMPUTE}, module = module, pName = "main"},
    layout = layout,
  }
  pipeline: vk.Pipeline
  if !check(vk.CreateComputePipelines(b.gctx.device, b.gctx.pipeline_cache, 1, &info, nil, &pipeline), "rhi compute pipeline") do return 0, false
  return rhi.Pipeline(rhi.pool_take(&b.pipelines, Pipeline{pipeline, layout, .COMPUTE, bindless_set})), true
}

@(private = "file")
VERTEX_FORMATS := [rhi.VertexFormat]vk.Format {
  .UNORM8X4 = .R8G8B8A8_UNORM,
  .F32X2 = .R32G32_SFLOAT,
  .F32X3 = .R32G32B32_SFLOAT,
  .F32X4 = .R32G32B32A32_SFLOAT,
  .U32   = .R32_UINT,
}

@(private = "file")
TOPOLOGIES := [rhi.Topology]vk.PrimitiveTopology {
  .TRIANGLE_LIST = .TRIANGLE_LIST,
  .LINE_LIST     = .LINE_LIST,
  .POINT_LIST    = .POINT_LIST,
}

@(private = "file")
CULL_MODES := [rhi.CullMode]vk.CullModeFlags {
  .NONE  = {},
  .BACK  = {.BACK},
  .FRONT = {.FRONT},
}

@(private = "file")
COMPARE_OPS := [rhi.CompareOp]vk.CompareOp {
  .LESS_EQUAL    = .LESS_OR_EQUAL,
  .ALWAYS        = .ALWAYS,
  .GREATER       = .GREATER,
  .GREATER_EQUAL = .GREATER_OR_EQUAL,
}

@(private)
rhi_graphics_pipeline_create :: proc(b: ^Backend, desc: rhi.GraphicsPipelineDesc) -> (rhi.Pipeline, bool) {
  if len(desc.shader) == 0 {
    log.errorf("Graphics pipeline without SPIR-V")
    return 0, false
  }
  layout, bindless_set, layout_ok := pipeline_layout_get(b, desc.layout)
  if !layout_ok do return 0, false
  bindings := make([]vk.VertexInputBindingDescription, len(desc.vertex), context.temp_allocator)
  attributes := make([dynamic]vk.VertexInputAttributeDescription, context.temp_allocator)
  for vb, i in desc.vertex {
    bindings[i] = {binding = u32(i), stride = vb.stride, inputRate = .VERTEX if vb.step == .VERTEX else .INSTANCE}
    for a in vb.attributes do append(&attributes, vk.VertexInputAttributeDescription{location = a.location, binding = u32(i), format = VERTEX_FORMATS[a.format], offset = a.offset})
  }
  formats := make([]vk.Format, len(desc.color_formats), context.temp_allocator)
  blends := make([]vk.PipelineColorBlendAttachmentState, len(desc.color_formats), context.temp_allocator)
  for f, i in desc.color_formats {
    formats[i] = b.swapchain.format.format if f == .BACKBUFFER else FORMATS[f]
    blends[i] = BLENDS[desc.blend]
  }
  specialization: vk.SpecializationInfo
  if len(desc.constants) > 0 {
    entries := make([]vk.SpecializationMapEntry, len(desc.constants), context.temp_allocator)
    for _, i in desc.constants do entries[i] = {constantID = u32(i), offset = u32(i * size_of(u32)), size = size_of(u32)}
    specialization = {
      mapEntryCount = u32(len(entries)),
      pMapEntries   = raw_data(entries),
      dataSize      = len(desc.constants) * size_of(u32),
      pData         = raw_data(desc.constants),
    }
  }
  // one SPIR-V module with entry points vs_main and fs_main; the fragment stage may be absent
  stages: [2]vk.PipelineShaderStageCreateInfo
  stage_count: u32
  module, module_res := create_shader_module(b.gctx.device, desc.shader)
  if !check(module_res, "rhi shader module") do return 0, false
  defer vk.DestroyShaderModule(b.gctx.device, module, nil)
  stage_flags := [2]vk.ShaderStageFlags{{.VERTEX}, {.FRAGMENT}}
  entry_points := [2]cstring{desc.vertex_entry if desc.vertex_entry != nil else "vs_main", "fs_main"}
  for i in 0 ..< (2 if len(desc.color_formats) > 0 else 1) {
    stages[stage_count] = {
      sType               = .PIPELINE_SHADER_STAGE_CREATE_INFO,
      stage               = stage_flags[i],
      module              = module,
      pName               = entry_points[i],
      pSpecializationInfo = &specialization if len(desc.constants) > 0 else nil,
    }
    stage_count += 1
  }
  vertex_input := vk.PipelineVertexInputStateCreateInfo {
    sType                           = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
    vertexBindingDescriptionCount   = u32(len(bindings)),
    pVertexBindingDescriptions      = raw_data(bindings),
    vertexAttributeDescriptionCount = u32(len(attributes)),
    pVertexAttributeDescriptions    = raw_data(attributes),
  }
  input_assembly := vk.PipelineInputAssemblyStateCreateInfo {
    sType    = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
    topology = TOPOLOGIES[desc.topology],
  }
  viewport := vk.PipelineViewportStateCreateInfo {
    sType         = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
    viewportCount = 1,
    scissorCount  = 1,
  }
  // front faces wind counter-clockwise
  raster := vk.PipelineRasterizationStateCreateInfo {
    sType       = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
    polygonMode = .LINE if desc.wireframe && b.gctx.fill_mode_non_solid else .FILL,
    cullMode    = CULL_MODES[desc.cull],
    frontFace   = .COUNTER_CLOCKWISE,
    lineWidth   = 1,
  }
  multisample := vk.PipelineMultisampleStateCreateInfo {
    sType                = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
    rasterizationSamples = {._1},
  }
  depth_state := vk.PipelineDepthStencilStateCreateInfo{sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO}
  depth_format: vk.Format
  depth, has_depth := desc.depth.?
  if has_depth {
    depth_state.depthTestEnable = true
    depth_state.depthWriteEnable = b32(depth.write)
    depth_state.depthCompareOp = COMPARE_OPS[depth.compare]
    depth_format = .D32_SFLOAT
    // clamp depth instead of clipping at the near and far planes
    raster.depthClampEnable = b32(depth.clamp && b.gctx.depth_clamp)
    raster.depthBiasEnable = b32(depth.slope_bias != 0)
    raster.depthBiasSlopeFactor = depth.slope_bias
  }
  blend := vk.PipelineColorBlendStateCreateInfo {
    sType           = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
    attachmentCount = u32(len(blends)),
    pAttachments    = raw_data(blends),
  }
  dynamic_states := [?]vk.DynamicState{.VIEWPORT, .SCISSOR}
  dynamic_state := vk.PipelineDynamicStateCreateInfo {
    sType             = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
    dynamicStateCount = len(dynamic_states),
    pDynamicStates    = raw_data(dynamic_states[:]),
  }
  rendering := vk.PipelineRenderingCreateInfo {
    sType                   = .PIPELINE_RENDERING_CREATE_INFO,
    colorAttachmentCount    = u32(len(formats)),
    pColorAttachmentFormats = raw_data(formats),
    depthAttachmentFormat   = depth_format,
  }
  info := vk.GraphicsPipelineCreateInfo {
    sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
    pNext               = &rendering,
    stageCount          = stage_count,
    pStages             = raw_data(stages[:]),
    pVertexInputState   = &vertex_input,
    pInputAssemblyState = &input_assembly,
    pViewportState      = &viewport,
    pRasterizationState = &raster,
    pMultisampleState   = &multisample,
    pDepthStencilState  = &depth_state if has_depth else nil,
    pColorBlendState    = &blend if len(blends) > 0 else nil,
    pDynamicState       = &dynamic_state,
    layout              = layout,
  }
  pipeline: vk.Pipeline
  if !check(vk.CreateGraphicsPipelines(b.gctx.device, b.gctx.pipeline_cache, 1, &info, nil, &pipeline), "rhi graphics pipeline") do return 0, false
  return rhi.Pipeline(rhi.pool_take(&b.pipelines, Pipeline{pipeline, layout, .GRAPHICS, bindless_set})), true
}

@(private)
rhi_pipeline_retire :: proc(b: ^Backend, handle: rhi.Pipeline) {
  if handle == 0 do return
  defer_destroy(&b.gctx, b.pipelines.items[handle].pipeline)
  rhi.pool_release(&b.pipelines, u32(handle))
}

@(private = "file")
timeline :: proc(b: ^Backend, queue: rhi.Queue) -> vk.Semaphore {
  return b.gctx.graphics_timeline if queue == .GRAPHICS else b.gctx.compute_timeline
}

// Blocks until the submissions that last used this frame slot are done: its per-frame buffers
// may be rewritten. Separate from frame_begin so the caller places the wait.
@(private)
rhi_frame_wait :: proc(b: ^Backend) -> bool {
  slot := u32(b.gctx.frame_serial % FRAMES_IN_FLIGHT)
  b.frame_index = slot
  semaphores: [2]vk.Semaphore
  values: [2]u64
  count: u32
  for q in rhi.Queue {
    value := b.slot_value[slot][q]
    if value == 0 do continue
    semaphores[count], values[count] = timeline(b, q), value
    count += 1
  }
  if count > 0 {
    info := vk.SemaphoreWaitInfo {
      sType          = .SEMAPHORE_WAIT_INFO,
      semaphoreCount = count,
      pSemaphores    = &semaphores[0],
      pValues        = &values[0],
    }
    if !check(vk.WaitSemaphores(b.gctx.device, &info, math.max(u64)), "rhi frame wait") do return false
  }
  // the frame that last used the slot is done, and every one before it
  if b.gctx.frame_serial >= FRAMES_IN_FLIGHT do b.completed = max(b.completed, b.gctx.frame_serial - FRAMES_IN_FLIGHT + 1)
  // nothing of the slot is pending: its lists and timestamps start over
  for &thread in b.cmd_pools do for &queue in thread {
    p := &queue[slot]
    if p.cursor == 0 do continue
    vk.ResetCommandPool(b.gctx.device, p.pool, {})
    p.cursor = 0
  }
  timings_collect(b, slot)
  return true
}

// Reads the slot's timestamps into b.timings and resets them.
@(private = "file")
timings_collect :: proc(b: ^Backend, slot: u32) {
  clear(&b.timings)
  if !timestamps_supported(&b.gctx) do return
  device := b.gctx.device
  t := &b.timing[slot]
  if t.queries == 0 do return
  n := min(t.count, MAX_TIMED_SCOPES)
  if n == 0 do return
  t.count = 0
  // per query: the value, then whether it is available
  results := make([][2]u64, 2 * n, context.temp_allocator)
  vk.GetQueryPoolResults(device, t.queries, 0, 2 * n, len(results) * size_of([2]u64), raw_data(results), size_of([2]u64), {._64, .WITH_AVAILABILITY})
  vk.ResetQueryPool(device, t.queries, 0, 2 * n)
  period := f64(b.gctx.device_properties.limits.timestampPeriod)
  for i in 0 ..< n {
    begin, end := results[2 * i], results[2 * i + 1]
    // a tiler may leave a timestamp unsampled (0) or sample a scope's ends out of order
    // (MoltenVK): no time for it
    if begin[1] == 0 || end[1] == 0 || begin[0] == 0 || end[0] < begin[0] do continue
    timing := t.scopes[i]
    timing.ms = f32(f64(end[0] - begin[0]) * period / 1e6)
    append(&b.timings, timing)
  }
}

@(private)
rhi_frame_timings :: proc(b: ^Backend) -> []rhi.Timing {
  return b.timings[:]
}

// A suboptimal image is still acquired: the frame goes on and frame_present asks for the resize.
@(private)
rhi_frame_begin :: proc(b: ^Backend, framebuffer_size: [2]u32) -> rhi.FrameStatus {
  sc := &b.swapchain
  res := vk.AcquireNextImageKHR(b.gctx.device, sc.handle, math.max(u64), sc.image_available_semaphores[b.frame_index], 0, &sc.image_index)
  if res == .ERROR_OUT_OF_DATE_KHR do return .RESIZE
  if res != .SUBOPTIMAL_KHR && !check(res, "rhi acquire") do return .ERROR
  b.acquired = true
  b.backbuffer_in = false
  return .OK
}

// The presenting submission waits for the acquired image and signals its presentation.
@(private)
rhi_submit :: proc(b: ^Backend, desc: rhi.SubmitDesc) -> rhi.SyncPoint {
  gctx := &b.gctx
  queue := desc.queue
  waits := make([dynamic]vk.SemaphoreSubmitInfo, 0, len(desc.waits) + 1, context.temp_allocator)
  signals := make([dynamic]vk.SemaphoreSubmitInfo, 0, 2, context.temp_allocator)
  for w in desc.waits {
    mask: vk.PipelineStageFlags2 = {.ALL_COMMANDS}
    if w.stages != {} {
      mask = {}
      for stage in w.stages do mask |= STAGES[stage]
    }
    append(&waits, vk.SemaphoreSubmitInfo{sType = .SEMAPHORE_SUBMIT_INFO, semaphore = timeline(b, w.queue), value = w.value, stageMask = mask})
  }
  assert(!desc.present || (queue == .GRAPHICS && b.acquired), "present: a graphics submission of an acquired frame")
  for c in desc.cmds do assert(desc.present || !cmd_get(b, c).presenting, "a list that renders the backbuffer is in the presenting submission")
  sc := &b.swapchain
  if desc.present {
    append(&waits, vk.SemaphoreSubmitInfo{sType = .SEMAPHORE_SUBMIT_INFO, semaphore = sc.image_available_semaphores[b.frame_index], stageMask = {.COLOR_ATTACHMENT_OUTPUT}})
    append(&signals, vk.SemaphoreSubmitInfo{sType = .SEMAPHORE_SUBMIT_INFO, semaphore = sc.render_finished_semaphores[sc.image_index], stageMask = {.ALL_COMMANDS}})
  }
  b.next_value[queue] += 1
  value := b.next_value[queue]
  append(&signals, vk.SemaphoreSubmitInfo{sType = .SEMAPHORE_SUBMIT_INFO, semaphore = timeline(b, queue), value = value, stageMask = {.ALL_COMMANDS}})
  infos := make([]vk.CommandBufferSubmitInfo, len(desc.cmds), context.temp_allocator)
  for c, i in desc.cmds do infos[i] = {sType = .COMMAND_BUFFER_SUBMIT_INFO, commandBuffer = cmd_get(b, c).cb}
  submit := vk.SubmitInfo2 {
    sType                    = .SUBMIT_INFO_2,
    waitSemaphoreInfoCount   = u32(len(waits)),
    pWaitSemaphoreInfos      = raw_data(waits),
    commandBufferInfoCount   = u32(len(infos)),
    pCommandBufferInfos      = raw_data(infos),
    signalSemaphoreInfoCount = u32(len(signals)),
    pSignalSemaphoreInfos    = raw_data(signals),
  }
  vk_queue := gctx.graphics_queue if queue == .GRAPHICS else gctx.compute_queue
  check(vk.QueueSubmit2(vk_queue, 1, &submit, 0), "rhi submit")
  b.slot_value[b.frame_index][queue] = value
  return {queue = queue, value = value}
}

@(private)
rhi_frame_present :: proc(b: ^Backend) -> rhi.FrameStatus {
  sc := &b.swapchain
  indices := [?]u32{sc.image_index}
  info := vk.PresentInfoKHR {
    sType              = .PRESENT_INFO_KHR,
    waitSemaphoreCount = 1,
    pWaitSemaphores    = &sc.render_finished_semaphores[sc.image_index],
    swapchainCount     = 1,
    pSwapchains        = &sc.handle,
    pImageIndices      = raw_data(indices[:]),
  }
  res := vk.QueuePresentKHR(b.gctx.present_queue, &info)
  b.acquired = false
  b.gctx.frame_serial += 1
  if res == .ERROR_OUT_OF_DATE_KHR || res == .SUBOPTIMAL_KHR do return .RESIZE
  if !check(res, "rhi present") do return .ERROR
  return .OK
}

// Lists are made once per thread, queue and frame slot, from a transient pool frame_wait resets
// whole; a thread touches only its own pools.
@(private)
rhi_cmd_begin :: proc(b: ^Backend, queue: rhi.Queue, thread: u32) -> rhi.CommandList {
  slot := b.frame_index
  p := &b.cmd_pools[thread][queue][slot]
  if p.pool == 0 {
    info := vk.CommandPoolCreateInfo {
      sType            = .COMMAND_POOL_CREATE_INFO,
      flags            = {.TRANSIENT},
      queueFamilyIndex = b.gctx.graphics_family if queue == .GRAPHICS else b.gctx.compute_family,
    }
    check(vk.CreateCommandPool(b.gctx.device, &info, nil, &p.pool), "rhi command pool")
  }
  if p.cursor == len(p.lists) {
    cmd := Cmd{queue = queue}
    info := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = p.pool, level = .PRIMARY, commandBufferCount = 1}
    vk.AllocateCommandBuffers(b.gctx.device, &info, &cmd.cb)
    append(&p.lists, cmd)
  }
  cmd := &p.lists[p.cursor]
  cmd.pipeline, cmd.presenting, cmd.bound, cmd.slot, cmd.depth = 0, false, {}, slot, 0
  begin_record(cmd.cb)
  handle := rhi.CommandList(u32(p.cursor) << 8 | slot << 4 | u32(queue) << 3 | thread)
  p.cursor += 1
  return handle
}

@(private)
rhi_cmd_flush_uploads :: proc(b: ^Backend, handle: rhi.CommandList) {
  record_uploads(&b.gctx, cmd_get(b, handle).cb)
}

@(private)
rhi_cmd_end :: proc(b: ^Backend, handle: rhi.CommandList) {
  cmd := cmd_get(b, handle)
  if cmd.presenting {
    // GENERAL to PRESENT_SRC: the one layout transition unified image layouts do not cover
    barrier := vk.ImageMemoryBarrier2 {
      sType = .IMAGE_MEMORY_BARRIER_2,
      srcStageMask = {.COLOR_ATTACHMENT_OUTPUT},
      srcAccessMask = {.COLOR_ATTACHMENT_WRITE},
      dstStageMask = {.BOTTOM_OF_PIPE},
      oldLayout = .GENERAL,
      newLayout = .PRESENT_SRC_KHR,
      srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
      dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
      image = b.swapchain.images[b.swapchain.image_index],
      subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
    }
    vk.CmdPipelineBarrier2(cmd.cb, &vk.DependencyInfo{sType = .DEPENDENCY_INFO, imageMemoryBarrierCount = 1, pImageMemoryBarriers = &barrier})
  }
  vk.EndCommandBuffer(cmd.cb)
}

@(private = "file")
attachment_view :: proc(b: ^Backend, cmd: ^Cmd, texture: rhi.TextureHandle) -> (view: vk.ImageView, extent: vk.Extent2D) {
  if texture == rhi.BACKBUFFER {
    sc := &b.swapchain
    // the image leaves UNDEFINED the first time it is used
    if !b.backbuffer_in {
      b.backbuffer_in = true
      image_discard_barrier(cmd.cb, {sc.images[sc.image_index], {.COLOR}, {.COLOR_ATTACHMENT_WRITE}, {.COLOR_ATTACHMENT_OUTPUT}})
    }
    cmd.presenting = true
    return sc.views[sc.image_index], sc.extent
  }
  img := texture_image(b, texture)
  return img.view, {img.desc.extent.x, img.desc.extent.y}
}

@(private = "file")
LOAD_OPS := [rhi.LoadOp]vk.AttachmentLoadOp {
  .LOAD      = .LOAD,
  .CLEAR     = .CLEAR,
  .DONT_CARE = .DONT_CARE,
}

@(private)
rhi_cmd_begin_pass :: proc(b: ^Backend, handle: rhi.CommandList, desc: rhi.PassDesc) {
  cmd := cmd_get(b, handle)
  info := vk.RenderingInfo{sType = .RENDERING_INFO, layerCount = max(desc.layer_count, 1)}
  colors := make([]vk.RenderingAttachmentInfo, len(desc.colors), context.temp_allocator)
  for c, i in desc.colors {
    view: vk.ImageView
    view, info.renderArea.extent = attachment_view(b, cmd, c.texture)
    colors[i] = {
      sType = .RENDERING_ATTACHMENT_INFO,
      imageView = view,
      imageLayout = .GENERAL,
      loadOp = LOAD_OPS[c.load],
      storeOp = .STORE,
      clearValue = {color = {float32 = c.clear}},
    }
  }
  info.colorAttachmentCount, info.pColorAttachments = u32(len(colors)), raw_data(colors)
  depth: vk.RenderingAttachmentInfo
  if target, ok := desc.depth.?; ok {
    view: vk.ImageView
    view, info.renderArea.extent = attachment_view(b, cmd, target.texture)
    depth = {
      sType = .RENDERING_ATTACHMENT_INFO,
      imageView = view,
      imageLayout = .GENERAL,
      loadOp = .LOAD if target.read_only else LOAD_OPS[target.load],
      storeOp = .STORE if target.store else .NONE if target.read_only else .DONT_CARE,
      clearValue = {depthStencil = {depth = target.clear}},
    }
    info.pDepthAttachment = &depth
  }
  vk.CmdBeginRendering(cmd.cb, &info)
  extent := info.renderArea.extent
  viewport := vk.Viewport{width = f32(extent.width), height = f32(extent.height), maxDepth = 1}
  vk.CmdSetViewport(cmd.cb, 0, 1, &viewport)
  vk.CmdSetScissor(cmd.cb, 0, 1, &info.renderArea)
}

@(private)
rhi_cmd_end_pass :: proc(b: ^Backend, handle: rhi.CommandList) {
  vk.CmdEndRendering(cmd_get(b, handle).cb)
}

// Compute needs no scope on Vulkan.
@(private)
rhi_cmd_begin_compute :: proc(b: ^Backend, handle: rhi.CommandList) {}

@(private)
rhi_cmd_end_compute :: proc(b: ^Backend, handle: rhi.CommandList) {}

// A debug label, and a timestamp at each end when the device has them.
@(private)
rhi_cmd_label_begin :: proc(b: ^Backend, handle: rhi.CommandList, name: string) {
  cmd := cmd_get(b, handle)
  if b.gctx.debug_labels {
    label := vk.DebugUtilsLabelEXT{sType = .DEBUG_UTILS_LABEL_EXT, pLabelName = strings.clone_to_cstring(name, context.temp_allocator)}
    vk.CmdBeginDebugUtilsLabelEXT(cmd.cb, &label)
  }
  index := u32(MAX_TIMED_SCOPES)
  t := &b.timing[cmd.slot]
  if t.queries != 0 && b.gctx.timestamp_bits[0 if cmd.queue == .GRAPHICS else 1] > 0 {
    index = intrinsics.atomic_add(&t.count, 1)
    if index < MAX_TIMED_SCOPES {
      t.scopes[index] = {name = name, queue = cmd.queue, depth = cmd.depth}
      vk.CmdWriteTimestamp2(cmd.cb, {.ALL_COMMANDS}, t.queries, 2 * index)
    } else {
      index = MAX_TIMED_SCOPES
    }
  }
  assert(cmd.depth < MAX_LABEL_DEPTH, "label scopes nest too deep")
  cmd.labels[cmd.depth] = index
  cmd.depth += 1
}

@(private)
rhi_cmd_label_end :: proc(b: ^Backend, handle: rhi.CommandList) {
  cmd := cmd_get(b, handle)
  assert(cmd.depth > 0, "label end without a begin")
  cmd.depth -= 1
  if index := cmd.labels[cmd.depth]; index < MAX_TIMED_SCOPES {
    vk.CmdWriteTimestamp2(cmd.cb, {.ALL_COMMANDS}, b.timing[cmd.slot].queries, 2 * index + 1)
  }
  if b.gctx.debug_labels do vk.CmdEndDebugUtilsLabelEXT(cmd.cb)
}

@(private)
rhi_cmd_bind_pipeline :: proc(b: ^Backend, handle: rhi.CommandList, pipeline: rhi.Pipeline) {
  cmd := cmd_get(b, handle)
  // bound state outlives render passes within a command buffer
  if cmd.pipeline == pipeline do return
  cmd.pipeline = pipeline
  p := &b.pipelines.items[pipeline]
  vk.CmdBindPipeline(cmd.cb, p.bind_point, p.pipeline)
}

// Binds `set` at index for the current pipeline unless it is bound there already with the same
// layout (a set bound with a pipeline layout stays bound across pipelines sharing it).
@(private = "file")
set_bind :: proc(b: ^Backend, cmd: ^Cmd, index: u32, set: vk.DescriptorSet) {
  p := &b.pipelines.items[cmd.pipeline]
  bound := &cmd.bound[0 if p.bind_point == .GRAPHICS else 1]
  if bound.layout != p.layout do bound^ = {layout = p.layout}
  if bound.sets[index] == set do return
  bound.sets[index] = set
  set := set
  vk.CmdBindDescriptorSets(cmd.cb, p.bind_point, p.layout, index, 1, &set, 0, nil)
}

@(private)
rhi_cmd_bind_group :: proc(b: ^Backend, handle: rhi.CommandList, set: u32, group: rhi.BindGroup) {
  set_bind(b, cmd_get(b, handle), set, b.groups.items[group].set)
}

@(private)
rhi_cmd_bind_bindless :: proc(b: ^Backend, handle: rhi.CommandList) {
  cmd := cmd_get(b, handle)
  set_bind(b, cmd, b.pipelines.items[cmd.pipeline].bindless_set, b.bindless_set)
}

@(private)
rhi_cmd_push :: proc(b: ^Backend, handle: rhi.CommandList, data: rawptr, size: u32) {
  cmd := cmd_get(b, handle)
  if size == 0 do return
  vk.CmdPushConstants(cmd.cb, b.pipelines.items[cmd.pipeline].layout, PUSH_STAGES, 0, size, data)
}

@(private)
rhi_cmd_set_scissor :: proc(b: ^Backend, handle: rhi.CommandList, x, y, w, h: u32) {
  scissor := vk.Rect2D{offset = {i32(x), i32(y)}, extent = {w, h}}
  vk.CmdSetScissor(cmd_get(b, handle).cb, 0, 1, &scissor)
}

@(private)
rhi_cmd_set_viewport :: proc(b: ^Backend, handle: rhi.CommandList, x, y, w, h: u32) {
  viewport := vk.Viewport{x = f32(x), y = f32(y), width = f32(w), height = f32(h), maxDepth = 1}
  vk.CmdSetViewport(cmd_get(b, handle).cb, 0, 1, &viewport)
}

@(private)
rhi_cmd_bind_vertex :: proc(b: ^Backend, handle: rhi.CommandList, slot: u32, buffer: rhi.Buffer, offset: int) {
  buffers := [1]vk.Buffer{b.buffers.items[buffer].buffer}
  offsets := [1]vk.DeviceSize{vk.DeviceSize(offset)}
  vk.CmdBindVertexBuffers(cmd_get(b, handle).cb, slot, 1, raw_data(buffers[:]), raw_data(offsets[:]))
}

@(private)
rhi_cmd_bind_index :: proc(b: ^Backend, handle: rhi.CommandList, buffer: rhi.Buffer, offset: int) {
  vk.CmdBindIndexBuffer(cmd_get(b, handle).cb, b.buffers.items[buffer].buffer, vk.DeviceSize(offset), .UINT32)
}

@(private)
rhi_cmd_draw :: proc(b: ^Backend, handle: rhi.CommandList, vertex_count, instance_count, first_vertex, first_instance: u32) {
  vk.CmdDraw(cmd_get(b, handle).cb, vertex_count, instance_count, first_vertex, first_instance)
}

@(private)
rhi_cmd_draw_indexed :: proc(b: ^Backend, handle: rhi.CommandList, index_count, instance_count, first_index: u32, vertex_offset: i32, first_instance: u32) {
  vk.CmdDrawIndexed(cmd_get(b, handle).cb, index_count, instance_count, first_index, vertex_offset, first_instance)
}

@(private)
rhi_cmd_draw_indirect :: proc(b: ^Backend, handle: rhi.CommandList, buffer: rhi.Buffer, offset: int, draw_count, stride: u32) {
  vk.CmdDrawIndirect(cmd_get(b, handle).cb, b.buffers.items[buffer].buffer, vk.DeviceSize(offset), draw_count, stride)
}

@(private)
rhi_cmd_draw_indexed_indirect :: proc(b: ^Backend, handle: rhi.CommandList, buffer: rhi.Buffer, offset: int, draw_count, stride: u32) {
  vk.CmdDrawIndexedIndirect(cmd_get(b, handle).cb, b.buffers.items[buffer].buffer, vk.DeviceSize(offset), draw_count, stride)
}

@(private)
rhi_cmd_draw_indexed_indirect_count :: proc(
  b: ^Backend,
  handle: rhi.CommandList,
  buffer: rhi.Buffer,
  offset: int,
  count_buffer: rhi.Buffer,
  count_offset: int,
  max_count, stride: u32,
) {
  vk.CmdDrawIndexedIndirectCount(
    cmd_get(b, handle).cb,
    b.buffers.items[buffer].buffer,
    vk.DeviceSize(offset),
    b.buffers.items[count_buffer].buffer,
    vk.DeviceSize(count_offset),
    max_count,
    stride,
  )
}

@(private)
rhi_cmd_dispatch :: proc(b: ^Backend, handle: rhi.CommandList, x, y, z: u32) {
  vk.CmdDispatch(cmd_get(b, handle).cb, x, y, z)
}

@(private)
rhi_cmd_dispatch_indirect :: proc(b: ^Backend, handle: rhi.CommandList, buffer: rhi.Buffer, offset: int) {
  vk.CmdDispatchIndirect(cmd_get(b, handle).cb, b.buffers.items[buffer].buffer, vk.DeviceSize(offset))
}

@(private)
rhi_cmd_fill_buffer :: proc(b: ^Backend, handle: rhi.CommandList, buffer: rhi.Buffer, offset, size: int) {
  vk.CmdFillBuffer(cmd_get(b, handle).cb, b.buffers.items[buffer].buffer, vk.DeviceSize(offset), vk.DeviceSize(size), 0)
}

@(private)
rhi_cmd_copy_buffer :: proc(b: ^Backend, handle: rhi.CommandList, src: rhi.Buffer, src_offset: int, dst: rhi.Buffer, dst_offset, size: int) {
  region := vk.BufferCopy{srcOffset = vk.DeviceSize(src_offset), dstOffset = copy_target(b, dst, dst_offset), size = vk.DeviceSize(size)}
  vk.CmdCopyBuffer(cmd_get(b, handle).cb, b.buffers.items[src].buffer, b.buffers.items[dst].buffer, 1, &region)
}

@(private)
rhi_cmd_copy_backbuffer :: proc(b: ^Backend, handle: rhi.CommandList, dst: rhi.Buffer) {
  cmd := cmd_get(b, handle)
  sc := &b.swapchain
  image := sc.images[sc.image_index]
  // the backbuffer stays in GENERAL: only its color writes must land before the copy reads
  barrier := vk.ImageMemoryBarrier2 {
    sType = .IMAGE_MEMORY_BARRIER_2,
    srcStageMask = {.COLOR_ATTACHMENT_OUTPUT},
    srcAccessMask = {.COLOR_ATTACHMENT_WRITE},
    dstStageMask = {.COPY},
    dstAccessMask = {.TRANSFER_READ},
    oldLayout = .GENERAL,
    newLayout = .GENERAL,
    srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
    dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
    image = image,
    subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
  }
  dep := vk.DependencyInfo {
    sType                   = .DEPENDENCY_INFO,
    imageMemoryBarrierCount = 1,
    pImageMemoryBarriers    = &barrier,
  }
  vk.CmdPipelineBarrier2(cmd.cb, &dep)
  pitch := rhi.backbuffer_pitch(sc.extent.width)
  region := vk.BufferImageCopy {
    bufferOffset = copy_target(b, dst, 0),
    bufferRowLength = pitch / 4,
    imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
    imageExtent = {sc.extent.width, sc.extent.height, 1},
  }
  vk.CmdCopyImageToBuffer(cmd.cb, image, .GENERAL, b.buffers.items[dst].buffer, 1, &region)
}

@(private = "file")
STAGES := [rhi.Stage]vk.PipelineStageFlags2 {
  .DRAW_INDIRECT           = {.DRAW_INDIRECT},
  .VERTEX_SHADER           = {.VERTEX_SHADER},
  .FRAGMENT_SHADER         = {.FRAGMENT_SHADER},
  .COMPUTE_SHADER          = {.COMPUTE_SHADER},
  .EARLY_FRAGMENT_TESTS    = {.EARLY_FRAGMENT_TESTS},
  .LATE_FRAGMENT_TESTS     = {.LATE_FRAGMENT_TESTS},
  .COLOR_ATTACHMENT_OUTPUT = {.COLOR_ATTACHMENT_OUTPUT},
  .TRANSFER                = {.TRANSFER},
}

@(private = "file")
ACCESSES := [rhi.Access]vk.AccessFlags2 {
  .INDIRECT_READ          = {.INDIRECT_COMMAND_READ},
  .SHADER_READ            = {.SHADER_READ},
  .SHADER_WRITE           = {.SHADER_WRITE},
  .COLOR_ATTACHMENT_READ  = {.COLOR_ATTACHMENT_READ},
  .COLOR_ATTACHMENT_WRITE = {.COLOR_ATTACHMENT_WRITE},
  .DEPTH_ATTACHMENT_READ  = {.DEPTH_STENCIL_ATTACHMENT_READ},
  .DEPTH_ATTACHMENT_WRITE = {.DEPTH_STENCIL_ATTACHMENT_WRITE},
  .TRANSFER_READ          = {.TRANSFER_READ},
  .TRANSFER_WRITE         = {.TRANSFER_WRITE},
}

// Every barrier and discard in one vkCmdPipelineBarrier2.
@(private)
rhi_cmd_barrier :: proc(b: ^Backend, handle: rhi.CommandList, barriers: []rhi.Barrier, discards: []rhi.TextureHandle) {
  if len(barriers) == 0 && len(discards) == 0 do return
  memory := make([]vk.MemoryBarrier2, len(barriers), context.temp_allocator)
  for barrier, i in barriers {
    m := &memory[i]
    m.sType = .MEMORY_BARRIER_2
    for s in barrier.src_stage do m.srcStageMask |= STAGES[s]
    for s in barrier.dst_stage do m.dstStageMask |= STAGES[s]
    for a in barrier.src_access do m.srcAccessMask |= ACCESSES[a]
    for a in barrier.dst_access do m.dstAccessMask |= ACCESSES[a]
  }
  dep := vk.DependencyInfo {
    sType              = .DEPENDENCY_INFO,
    memoryBarrierCount = u32(len(memory)),
    pMemoryBarriers    = raw_data(memory),
  }
  images := make([]ImageDiscard, len(discards), context.temp_allocator)
  // written whole: a color image as an attachment or a storage image (compute), a depth one as
  // an attachment
  for t, i in discards {
    img := texture_image(b, t)
    aspect := infer_aspect_mask(FORMATS[img.desc.format])
    images[i] = {img.image, aspect, {.COLOR_ATTACHMENT_WRITE, .SHADER_STORAGE_WRITE}, {.COLOR_ATTACHMENT_OUTPUT, .COMPUTE_SHADER}} if .COLOR in aspect else {img.image, aspect, {.DEPTH_STENCIL_ATTACHMENT_WRITE}, {.EARLY_FRAGMENT_TESTS}}
  }
  image_discards_fill(&dep, images)
  vk.CmdPipelineBarrier2(cmd_get(b, handle).cb, &dep)
}
