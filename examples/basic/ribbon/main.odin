// Simulated ribbons trailing moving heads, one per built-in style.
package main

import "core:log"
import "core:math"
import "core:math/linalg"
import "mjolnir"
import "mjolnir/input"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/ribbon"
import "mjolnir/world"

App :: struct {
  platform: platform.Platform,
  scene:    world.World,
  renderer: render.Renderer,
  input:    input.State,
  orbit:    render.Orbit,
  ribbons:  ribbon.System,
  strands:  [len(ribbon.Style)]ribbon.StrandHandle,
  time:     f32,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  if !platform.init(&app.platform, 1280, 720, "Ribbon") do return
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
  app.orbit = render.make_orbit({0, 3, 9}, {0, 1.5, 0})
  if !ribbon.init(&app.ribbons, len(ribbon.Style), &app.renderer) do return .FAIL
  for style in ribbon.Style {
    kind := ribbon.ribbon_create(&app.ribbons, ribbon.make_ribbon(
      length      = 3,
      weight      = 2,
      turbulence  = 4,
      width_start = 0.4,
      color_start = {1.0, 0.6, 0.2, 1},
      color_end   = {1.0, 0.1, 0.0, 0},
      style       = style,
      glow        = 2,
      scroll      = 1,
      noise       = 0.5,
    ))
    app.strands[style] = ribbon.spawn(&app.ribbons, kind, head(app, style))
  }
  return .READY
}

shutdown :: proc(app: ^App) {
  ribbon.shutdown(&app.ribbons, &app.renderer)
  world.shutdown(&app.scene)
  render.shutdown(&app.renderer)
  platform.shutdown(&app.platform)
  free(app)
}

head :: proc(app: ^App, style: ribbon.Style) -> [3]f32 {
  lane := f32(style) - f32(len(ribbon.Style) - 1) / 2
  t := app.time + f32(style)
  return {lane * 2.5, 2 + math.sin(t * 1.3) * 1.5, math.cos(t * 0.9) * 1.5}
}

update :: proc(app: ^App, dt: f32) {
  render.lock(&app.renderer)
  platform.read_input(&app.platform, &app.input)
  mjolnir.orbit_drag(&app.orbit, render.main_camera(&app.renderer), &app.input)
  app.time += dt
  for style in ribbon.Style do ribbon.pin(&app.ribbons, app.strands[style], head(app, style))
  ribbon.step(&app.ribbons, dt)
  ribbon.stage_draw(&app.ribbons, &app.renderer)
  mjolnir.update(&app.scene, &app.renderer, dt)
}

draw :: proc(app: ^App) -> bool {
  return mjolnir.frame(&app.platform, &app.renderer)
}
