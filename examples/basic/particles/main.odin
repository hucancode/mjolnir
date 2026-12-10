// Compute-driven particle system.
package main

import "core:fmt"
import "core:log"
import "core:math/linalg"
import mu "vendor:microui"
import "mjolnir"
import "mjolnir/debugui"
import "mjolnir/input"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/world"

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  debug:    debugui.Context,
  orbit:    render.Orbit,
  emitter:  render.EmitterHandle,
  debris:   render.EmitterHandle,
  flipbook: render.EmitterHandle,
  swirl:    render.EmitterHandle,
  textures: [len(TEXTURE_FILES)]render.TextureHandle,
}

TEXTURE_FILES := [?]struct {
  name: string,
  data: []u8,
}{
  {"circle_01", #load("assets/particles/circle_01.png")},
  {"circle_02", #load("assets/particles/circle_02.png")},
  {"circle_03", #load("assets/particles/circle_03.png")},
  {"circle_04", #load("assets/particles/circle_04.png")},
  {"circle_05", #load("assets/particles/circle_05.png")},
  {"light_01",  #load("assets/particles/light_01.png")},
  {"light_02",  #load("assets/particles/light_02.png")},
  {"light_03",  #load("assets/particles/light_03.png")},
  {"symbol_01", #load("assets/particles/symbol_01.png")},
  {"symbol_02", #load("assets/particles/symbol_02.png")},
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  if !platform.init(&app.platform, 1280, 720, "Particles") do return
  if !render.init(&app.renderer, app.platform.window) do return
  if !world.init(&app.scene) do return
  mjolnir.run(
    mjolnir.Loop(App) {
      app = app,
      setup = setup,
      shutdown = shutdown,
      update = update,
      render = draw,
    },
  )
}

setup :: proc(app: ^App) -> mjolnir.Setup {
  if !render.ready(&app.renderer) do return .WAIT
  sun := render.light_create(&app.renderer, render.make_directional_light())
  mjolnir.spawn(&app.scene, &app.renderer, sun, rotation = linalg.quaternion_from_forward_and_up([3]f32{-0.4, -1, -0.3}, [3]f32{0, 1, 0}))
  if !debugui.init(&app.debug, &app.renderer) do return .FAIL
  app.renderer.skybox_intensity = 0
  app.orbit = render.make_orbit({0, 5, 7}, {0, 2, 0})

  for file, i in TEXTURE_FILES do app.textures[i] = render.texture_create(&app.renderer, file.data)

  app.emitter = render.emitter_create(&app.renderer, render.make_emitter(
    texture           = app.textures[0],
    emission_rate     = 200,
    initial_velocity  = {0, 3, 0},
    velocity_spread   = 1.5,
    color_start       = {1.0, 0.9, 0.4, 1.0},
    color_end         = {1.0, 0.2, 0.0, 0.0},
    particle_lifetime = 2.0,
    position_spread   = 0.3,
    size_start        = 350,
    size_end          = 80,
    weight            = 0.2,
    weight_spread     = 0.1,
  ))
  mjolnir.spawn(&app.scene, &app.renderer, app.emitter, {0, 2, 0})

  cube := render.primitive(&app.renderer, .CUBE, .WHITE)
  app.debris = render.emitter_create(&app.renderer, render.make_emitter(
    mesh              = cube.mesh,
    material          = cube.material,
    first_slot        = 8000,
    capacity          = 64,
    emission_rate     = 20,
    initial_velocity  = {0, 5, 0},
    velocity_spread   = 2,
    color_start       = {1.0, 0.8, 0.2, 1.0},
    color_end         = {0.3, 0.0, 0.6, 1.0},
    particle_lifetime = 3,
    size_start        = 0.25,
    size_end          = 0.05,
    spin              = 4,
  ))
  mjolnir.spawn(&app.scene, &app.renderer, app.debris, {-4, 0.5, 0})

  sheet := render.texture_create(&app.renderer, #load("assets/Warrior_Sheet-Effect.png"))
  frames := render.sprite_frames_create(&app.renderer, render.sprite_frames_grid(6, 17))
  sprite := render.material_create(&app.renderer, render.make_material(.SPRITE, albedo_texture = sheet, sprite_frames = frames))
  app.flipbook = render.emitter_create(&app.renderer, render.make_emitter(
    mesh              = render.primitive(&app.renderer, .QUAD_XY).mesh,
    material          = sprite,
    first_slot        = 8100,
    capacity          = 32,
    emission_rate     = 4,
    initial_velocity  = {0, 0.6, 0},
    velocity_spread   = 0.3,
    color_start       = {1, 1, 1, 1},
    color_end         = {0.4, 0.8, 1.0, 1},
    particle_lifetime = 4,
    size_start        = 1.2,
    size_end          = 1.2,
    weight            = 0,
    frame_rate        = 10,
    frame_count       = 6,
  ))
  mjolnir.spawn(&app.scene, &app.renderer, app.flipbook, {4, 0.5, 0})

  glow := render.material_shader_create(&app.renderer, #load("glow." + render.SHADER_EXT), blend = .ADDITIVE, depth_write = false)
  swirl := render.particle_shader_create(&app.renderer, #load("swirl." + render.SHADER_EXT))
  app.swirl = render.emitter_create(&app.renderer, render.make_emitter(
    mesh              = render.primitive(&app.renderer, .SPHERE).mesh,
    material          = render.material_create(&app.renderer, render.make_material(glow, params = {{2, 0, 0, 0}, {}, {}, {}})),
    first_slot        = 8200,
    capacity          = 256,
    emission_rate     = 60,
    initial_velocity  = {2, 1, 0},
    velocity_spread   = 0.5,
    color_start       = {0.2, 1.0, 0.6, 1},
    color_end         = {0.0, 0.2, 1.0, 1},
    particle_lifetime = 4,
    size_start        = 0.12,
    size_end          = 0.02,
    weight            = 0,
    update            = swirl,
  ))
  mjolnir.spawn(&app.scene, &app.renderer, app.swirl, {1.5, 0.5, -3})
  return .READY
}

shutdown :: proc(app: ^App) {
  world.shutdown(&app.scene)
  debugui.shutdown(&app.debug)
  render.shutdown(&app.renderer)
  platform.shutdown(&app.platform)
  free(app)
}

update :: proc(app: ^App, dt: f32) {
  render.lock(&app.renderer)
  platform.read_input(&app.platform, &app.input)
  debug_ui(app)
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

draw :: proc(app: ^App) -> bool {
  return mjolnir.frame(&app.platform, &app.renderer)
}

debug_ui :: proc(app: ^App) {
  ctx := debugui.begin(&app.debug, &app.input, &app.renderer)
  defer debugui.end(&app.debug, &app.renderer)
  em := render.emitter(&app.renderer, app.emitter)
  if em == nil do return

  if debugui.window(&app.debug, "Particles", {20, 20, 320, 600}) {
    half := (mu.get_current_container(ctx).body.w - 3 * ctx.style.spacing) / 2
    mu.layout_row(ctx, {half, -1}, 0)
    for file, i in TEXTURE_FILES {
      prefix := "> " if em.texture == app.textures[i] else "  "
      if .SUBMIT in mu.button(ctx, fmt.tprintf("%s%s", prefix, file.name)) do em.texture = app.textures[i]
    }
    mu.layout_row(ctx, {-1}, 0)
    additive := em.blend == .ADDITIVE
    if .CHANGE in mu.checkbox(ctx, "Additive", &additive) do em.blend = .ADDITIVE if additive else .ALPHA
    mu.label(ctx, "Emission rate")
    mu.slider(ctx, &em.emission_rate, 1, 300)
    mu.label(ctx, "Lifetime")
    mu.slider(ctx, &em.particle_lifetime, 0.1, 10)
    mu.label(ctx, "Size start / end")
    mu.layout_row(ctx, {half, -1}, 0)
    mu.slider(ctx, &em.size_start, 1, 1000)
    mu.slider(ctx, &em.size_end, 1, 1000)
    mu.layout_row(ctx, {-1}, 0)
    mu.label(ctx, "Weight")
    mu.slider(ctx, &em.weight, -2, 5)
    mu.label(ctx, "Weight spread")
    mu.slider(ctx, &em.weight_spread, 0, 2)
    mu.label(ctx, "Velocity X / Y / Z")
    third := (mu.get_current_container(ctx).body.w - 4 * ctx.style.spacing) / 3
    mu.layout_row(ctx, {third, third, -1}, 0)
    mu.slider(ctx, &em.initial_velocity.x, -8, 8)
    mu.slider(ctx, &em.initial_velocity.y, -8, 12)
    mu.slider(ctx, &em.initial_velocity.z, -8, 8)
    mu.layout_row(ctx, {-1}, 0)
    mu.label(ctx, "Velocity spread")
    mu.slider(ctx, &em.velocity_spread, 0, 8)
    mu.label(ctx, "Position spread")
    mu.slider(ctx, &em.position_spread, 0, 4)
  }
}
