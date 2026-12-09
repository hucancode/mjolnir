// Sprite effects: a fill recolors a sprite, a highlight outlines and glows it. Space toggles the highlight.
package main

import "core:log"
import "core:math"
import "mjolnir"
import "mjolnir/input"
import "mjolnir/platform"
import "mjolnir/render"
import "mjolnir/world"

SHEET_COLUMNS :: 6
SHEET_ROWS :: 17
CELL_ASPECT :: f32(69.0 / 44.0)
SPRITE_HEIGHT :: 3
SPACING :: 5.5
IDLE :: render.SpriteClip{first = 0, count = 6, fps = 8}
HIGHLIGHT :: render.HighlightEffect{outline = 2, glow = 8}

Look :: enum {
  PLAIN,
  SILHOUETTE,
  HIGHLIGHTED,
  FLASH,
  UNIT,
}

App :: struct {
  platform:    platform.Platform,
  scene:       world.World,
  renderer:    render.Renderer,
  input:       input.State,
  orbit:       render.Orbit,
  materials:   [Look]render.MaterialHandle,
  sprites:     [dynamic]world.NodeHandle,
  highlighted: bool,
  elapsed:     f32,
}

main :: proc() {
  context.logger = log.create_console_logger()
  app := new(App)
  if !platform.init(&app.platform, 1280, 720, "Sprite effects") do return
  if !render.init(&app.renderer, app.platform.window) do return
  if !world.init(&app.scene) do return
  mjolnir.run(mjolnir.Loop(App){app = app, setup = setup, shutdown = shutdown, update = update, render = draw})
}

shutdown :: proc(app: ^App) {
  delete(app.sprites)
  world.shutdown(&app.scene)
  render.shutdown(&app.renderer)
  platform.shutdown(&app.platform)
  free(app)
}

setup :: proc(app: ^App) -> mjolnir.Setup {
  r := &app.renderer
  if !render.ready(r) do return .WAIT
  app.orbit = render.make_orbit({0, 1.5, 14}, {0, 1.5, 0})
  sheet := render.texture_create(r, #load("assets/Warrior_Sheet-Effect.png")) or_else 0
  frames := render.sprite_frames_create(r, render.sprite_frames_grid(SHEET_COLUMNS, SHEET_ROWS))
  if sheet == 0 || frames == 0 do return .FAIL
  for &m in app.materials do m = render.material_create(r, render.make_material(.SPRITE, albedo_texture = sheet, sprite_frames = frames))
  render.material(r, app.materials[.SILHOUETTE]).params = render.make_sprite_effect(fill = {1, 0.2, 0.2, 1})
  render.material(r, app.materials[.HIGHLIGHTED]).params = render.make_sprite_effect(highlight = {1, 0.9, 0.2, 1})
  render.material(r, app.materials[.UNIT]).params = render.make_sprite_effect(highlight = {0.3, 1, 0.5, 1})
  size := [3]f32{SPRITE_HEIGHT * CELL_ASPECT, SPRITE_HEIGHT, 1}
  for look in Look {
    x := (f32(look) - 2) * SPACING
    mesh := render.primitive(r, .QUAD_XY, app.materials[look], no_shadow = true)
    append(&app.sprites, mjolnir.spawn(&app.scene, r, mesh, {x, 1.5, 0}, scale = size))
  }
  mesh := render.primitive(r, .QUAD_XY, app.materials[.UNIT], no_shadow = true)
  append(&app.sprites, mjolnir.spawn(&app.scene, r, mesh, {2 * SPACING + 1.5, 1.5, 0.01}, scale = size))
  app.highlighted = true
  render.camera_effect(r, render.MAIN_CAMERA, HIGHLIGHT)
  return .READY
}

update :: proc(app: ^App, dt: f32) {
  r := &app.renderer
  render.lock(r)
  platform.read_input(&app.platform, &app.input)
  mjolnir.orbit_drag(&app.orbit, render.main_camera(r), &app.input, rotate_with = {})
  app.elapsed += dt
  if input.key_pressed(&app.input, .SPACE) {
    app.highlighted = !app.highlighted
    render.camera_effect(r, render.MAIN_CAMERA, HIGHLIGHT, app.highlighted)
  }
  pulse := 0.5 + 0.5 * math.sin(app.elapsed * 6)
  render.material(r, app.materials[.FLASH]).params = render.make_sprite_effect(fill = {1, 1, 1, pulse}, highlight = {0.3, 0.8, 1, 1})
  frame, _ := render.sprite_clip_frame(IDLE, app.elapsed)
  for s in app.sprites do render.sprite_frame(r, s, frame)
  mjolnir.update(&app.scene, r, dt)
}

draw :: proc(app: ^App) -> bool {
  return mjolnir.frame(&app.platform, &app.renderer)
}
