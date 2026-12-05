/*
This file is the starting point of your game.

Some important procedures are:
- game_init_window: Opens the window
- game_init: Sets up the game state
- game_update: Run once per frame
- game_should_close: For stopping your game when close button is pressed
- game_shutdown: Shuts down game and frees memory
- game_shutdown_window: Closes window

The procs above are used regardless if you compile using the `build_release`
script or the `build_hot_reload` script. However, in the hot reload case, the
contents of this file is compiled as part of `build/hot_reload/game.dll` (or
.dylib/.so on mac/linux). In the hot reload cases some other procedures are
also used in order to facilitate the hot reload functionality:

- game_memory: Run just before a hot reload. That way game_hot_reload.exe has a
	pointer to the game's memory that it can hand to the new game DLL.
- game_hot_reloaded: Run after a hot reload so that the `g` global
	variable can be set to whatever pointer it was in the old DLL.

NOTE: When compiled as part of `build_release`, `build_debug` or `build_web`
then this whole package is just treated as a normal Odin package. No DLL is
created.
*/

package game

import "core:log"
import m "core:math"
import "core:mem"
import rl "vendor:raylib"

Game_Memory :: struct {
	run: bool,
}

RENDER_WIDTH :: 1080
RENDER_HEIGHT :: 1080
BACKGROUND_COLOR :: rl.BLACK
WINDOW_WIDTH :: 200
WINDOW_HEIGHT :: 200
TARGET_FPS :: 0

CAMERA_ORIGIN :: rl.Vector3{10, -0.1, 0}
CAMERA_ROTATION_DEGREES :: -90.0
FIELD_OF_VIEW_DEGREES :: 60.0
SCREEN_PLANE_HALF_WIDTH :: 0.5

FOG_DENSITY :: 0.02
AMBIENT_LIGHT_SCALE :: 0.9
SPECULAR_LIGHT_CAP :: 30
SPECULAR_INTENSITY_SCALE :: 0.3
SHADOW_RAY_BIAS :: 0.00001
REFLECTION_RAY_BIAS :: 0.0001
MAX_REFLECTION_BOUNCES :: 3
SCREEN_TILE_SIZE :: 16
PRIMARY_CULLING :: true
ADAPTIVE_THRESHOLD :: 2 // zero disables approximate sample reuse


g: ^Game_Memory

g_screen_tex: rl.Texture2D
g_screen_data := [RENDER_WIDTH * RENDER_HEIGHT]rl.Color{}
g_screen_img := rl.Image {
	data    = &g_screen_data,
	width   = RENDER_WIDTH,
	height  = RENDER_HEIGHT,
	mipmaps = 1,
	format  = .UNCOMPRESSED_R8G8B8A8,
}


update :: proc() {
	if rl.IsKeyPressed(.ESCAPE) {
		g.run = false
	}
}

SKYBOX_PATHS := [Cube_Face]cstring {
	.PX = "assets/skybox/px.png",
	.NX = "assets/skybox/nx.png",
	.PY = "assets/skybox/py.png",
	.NY = "assets/skybox/ny.png",
	.PZ = "assets/skybox/pz.png",
	.NZ = "assets/skybox/nz.png",
}
WATER_TEXTURE_PATH :: "assets/water.jpg"
WATER_NORMAL_PATH :: "assets/water_normal.jpg"
skybox: [Cube_Face]Material = {
	// Any face can use Plain_Color_Shader instead of Texture_Shader.
	.PX = {shader = Texture_Shader{}},
	.NX = {shader = Texture_Shader{}},
	.PY = {shader = Texture_Shader{}},
	.NY = {shader = Texture_Shader{}},
	.PZ = {shader = Texture_Shader{}},
	.NZ = {shader = Texture_Shader{}},
}
ambient_cube: [Cube_Face]rl.Vector3

triangles := [?]Triangle{{}}

spheres := [?]Sphere {
	{
		{0, 0, -0.16},
		{phong_exp = 1000, reflectivity = 0.02, shader = Texture_Shader{}},
		1,
		{8, -16, -10},
		.ORTHOGRAPHIC,
		{},
	},
	{
		{0, 2.2, -0.34},
		{phong_exp = 100, reflectivity = 0.02, shader = Texture_Shader{}},
		1,
		{-7, 5, 12},
		.ORTHOGRAPHIC,
		{},
	},
	{
		{0, 4.4, -0.48},
		{phong_exp = 200, reflectivity = 0, shader = Texture_Shader{}},
		1,
		{10, -4, 25},
		.ORTHOGRAPHIC,
		{},
	},
}

cones := [?]Cone {
	{
		{0, -2, -1.12},
		{phong_exp = 60, reflectivity = 0, shader = Checkerboard_Shader{rl.ORANGE, rl.BROWN, 6}},
		0.7,
		1.5,
		{8, -12, 0},
		{},
	},
}

cubes := [?]Cube {
	{
		{0, -4, -0.48},
		{
			phong_exp = 60,
			reflectivity = 0,
			shader = Checkerboard_Shader{rl.GREEN, rl.DARKGREEN, 4},
		},
		{1.4, 1.4, 1.4},
		{-6, 9, -10},
		{},
	},
}

lights := [?]Light{DirectionalLight{{0, 46, 145}, rl.WHITE, 0.6}}

surfaces := [?]Surface {
	{
		{0, 0, -1},
		{phong_exp = 64, reflectivity = 0.25, shader = Texture_Shader{}},
		{0, 0, 1},
		{},
		{},
	},
}

draw :: proc() {
	window_size := [2]i32{rl.GetRenderWidth(), rl.GetRenderHeight()}
	fit_scale := f32(m.min(window_size.x, window_size.y)) / m.min(RENDER_WIDTH, RENDER_HEIGHT)

	rl.BeginDrawing()
	rl.ClearBackground(rl.BLACK)
	rl.DrawRectangle(0, 0, i32(RENDER_WIDTH * fit_scale), i32(RENDER_HEIGHT * fit_scale), rl.BLACK)
	rl.DrawTextureEx(g_screen_tex, 0, 0, fit_scale, rl.WHITE)
	rl.EndDrawing()
}

@(export)
game_update :: proc() {
	update()
	progressive_render_update(g_screen_tex)
	draw()

	// Everything on tracking allocator is valid until end-of-frame.
	free_all(context.temp_allocator)
}

@(export)
game_init_window :: proc() {
	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(WINDOW_WIDTH, WINDOW_HEIGHT, "caster")
	rl.SetTargetFPS(TARGET_FPS)
	rl.SetExitKey(nil)
}

@(export)
game_init :: proc() {
	g = new(Game_Memory)

	g^ = Game_Memory {
		run = true,
	}
	game_hot_reloaded(g)
}

@(export)
game_should_run :: proc() -> bool {
	when ODIN_OS != .JS {
		// Never run this proc in browser. It contains a 16 ms sleep on web!
		if rl.WindowShouldClose() {
			return false
		}
	}

	return g.run
}

@(export)
game_shutdown :: proc() {
	game_release_module_resources()
	free(g)
}

@(export)
game_cleanup_hot_reload :: proc() {
	game_release_module_resources()
}

game_release_module_resources :: proc() {
	progressive_render_shutdown()
	rl.UnloadTexture(g_screen_tex)
	g_screen_tex = {}
	for &sphere in spheres {
		material_unbind_texture(&sphere.mat)
	}
	for i in 0 ..< len(surfaces) {
		material_unbind_texture(&surfaces[i].mat)
	}

	for face in Cube_Face {
		material_unbind_texture(&skybox[face])
	}
}

@(export)
game_shutdown_window :: proc() {
	rl.CloseWindow()
}

@(export)
game_memory :: proc() -> rawptr {
	return g
}

@(export)
game_memory_size :: proc() -> int {
	return size_of(Game_Memory)
}

@(export)
game_hot_reloaded :: proc(old: rawptr) {
	g = (^Game_Memory)(old)
	// bind the sphere textures on startup and after hot reload.
	if !material_bind_texture(&spheres[0].mat, "assets/8ball.png") {
		log.error("could not load texture assets/8ball.png")
	}
	if !material_bind_texture(&spheres[1].mat, "assets/smile.png") {
		log.error("could not load texture assets/smile.png")
	}
	if !material_bind_texture(&spheres[2].mat, "assets/ball.png") {
		log.error("could not load texture assets/ball.png")
	}

	if !material_bind_texture(&surfaces[0].mat, WATER_TEXTURE_PATH) {
		log.errorf("could not load floor texture %s", WATER_TEXTURE_PATH)
	} else {
		if !material_bind_normal_map(&surfaces[0].mat, WATER_NORMAL_PATH, 0.55) {
			log.errorf("could not load floor normal map %s", WATER_NORMAL_PATH)
		}
		#partial switch &floor_shader in surfaces[0].mat.shader {
		case Texture_Shader:
			floor_shader.uv_scale = {0.2, 0.1}
			floor_shader.filter = .BILINEAR
		}
	}

	for face in Cube_Face {
		#partial switch face_shader in skybox[face].shader {
		case Texture_Shader:
			if !material_bind_texture(&skybox[face], SKYBOX_PATHS[face]) {
				log.errorf("could not load skybox face %s", SKYBOX_PATHS[face])
			}
		}
	}

	compile_scene()
	compile_ambient_cube()
	screen_plane := get_screen_plane(f32(RENDER_WIDTH) / f32(RENDER_HEIGHT), FIELD_OF_VIEW_DEGREES)
	mem.zero_slice(g_screen_data[:])
	g_screen_tex = rl.LoadTextureFromImage(g_screen_img)
	progressive_render_start(
		g_screen_data[:],
		screen_plane,
		RENDER_WIDTH,
		RENDER_HEIGHT,
		BACKGROUND_COLOR,
	)
	// Here you can also set your own global variables. A good idea is to make
	// your global variables into pointers that point to something inside `g`.
}

@(export)
game_force_reload :: proc() -> bool {
	return rl.IsKeyPressed(.F5)
}

@(export)
game_force_restart :: proc() -> bool {
	return rl.IsKeyPressed(.F6)
}

// In a web build, this is called when browser changes size. Remove the
// `rl.SetWindowSize` call if you don't want a resizable game.
game_parent_window_size_changed :: proc(w, h: int) {
	rl.SetWindowSize(i32(w), i32(h))
}
