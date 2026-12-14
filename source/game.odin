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

import "core:fmt"
import "core:log"
import m "core:math"
import "core:thread"
import rl "vendor:raylib"

Game_Memory :: struct {
	run: bool,
	// the editor snapshot holds plain values only. the host keeps this
	// block across a hot reload when the block size does not change.
	// game_cleanup_hot_reload writes it before shutdown of the old
	// module. game_hot_reloaded reads and clears it after init.
	editor_snapshot: Editor_Snapshot,
	editor_snapshot_valid: bool,
}

RENDER_WIDTH :: 400
RENDER_HEIGHT :: 400
MINIMUM_RENDER_DIMENSION :: 1
MAXIMUM_RENDER_DIMENSION :: 4096
MAXIMUM_RENDER_PIXELS :: 8388608
VIEWPORT_MINIMUM_AVAILABLE_WIDTH :: 160
BACKGROUND_COLOR :: rl.BLACK
TRANSPARENCY_CELL_SIZE :: 16
TRANSPARENCY_CELL_LIGHT :: rl.Color{204, 204, 204, 255}
TRANSPARENCY_CELL_DARK :: rl.Color{128, 128, 128, 255}
WINDOW_WIDTH :: 1280
WINDOW_HEIGHT :: 800
TARGET_FPS :: 0

CAMERA_ORIGIN :: rl.Vector3{10, -0.1, 0}
// yaw 90 makes forward point to -x, toward the scene at x near 0.
// yaw -90 pointed to +x, away from the scene.
CAMERA_ROTATION_DEGREES :: 90.0
CAMERA_PITCH_DEGREES :: 0.0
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
PROGRESSIVE_RENDER :: true

// the background mode picks what a ray miss shows. skybox samples the
// cube textures by ray direction. plain color gives one flat color and
// ignores the ray direction.
Background_Mode :: enum {
	SKYBOX,
	PLAIN_COLOR,
}

Render_Settings :: struct {
	background_mode:              Background_Mode,
	background_color:             rl.Color,
	render_width:                 i32,
	render_height:                i32,
	camera_origin:                rl.Vector3,
	camera_rotation_degrees:      f32,
	camera_pitch_degrees:         f32,
	field_of_view_degrees:        f32,
	fog_density:                  f32,
	ambient_light_scale:          f32,
	specular_light_cap:           f32,
	specular_intensity_scale:     f32,
	shadow_ray_bias:              f32,
	reflection_ray_bias:          f32,
	max_reflection_bounces:       i32,
	screen_tile_size:             i32,
	primary_culling:              bool,
	progressive_render:           bool,
}

render_settings := Render_Settings {
	background_mode           = .SKYBOX,
	background_color          = BACKGROUND_COLOR,
	render_width              = RENDER_WIDTH,
	render_height             = RENDER_HEIGHT,
	camera_origin             = CAMERA_ORIGIN,
	camera_rotation_degrees   = CAMERA_ROTATION_DEGREES,
	camera_pitch_degrees      = CAMERA_PITCH_DEGREES,
	field_of_view_degrees     = FIELD_OF_VIEW_DEGREES,
	fog_density               = FOG_DENSITY,
	ambient_light_scale       = AMBIENT_LIGHT_SCALE,
	specular_light_cap        = SPECULAR_LIGHT_CAP,
	specular_intensity_scale  = SPECULAR_INTENSITY_SCALE,
	shadow_ray_bias           = SHADOW_RAY_BIAS,
	reflection_ray_bias       = REFLECTION_RAY_BIAS,
	max_reflection_bounces    = MAX_REFLECTION_BOUNCES,
	screen_tile_size          = SCREEN_TILE_SIZE,
	primary_culling           = PRIMARY_CULLING,
	progressive_render        = PROGRESSIVE_RENDER,
}


g: ^Game_Memory

Viewport_Mode :: enum {
	ONE_TO_ONE,
	FIT_NEAREST,
	FIT_BILINEAR,
}

g_viewport_mode := Viewport_Mode.FIT_NEAREST

// g_screen_data and g_screen_tex hold the image that the window shows now.
// the pending values hold a new size image while its render runs. the
// pending image replaces the shown image only after the render completes.
g_screen_tex: rl.Texture2D
g_screen_data: []rl.Color
g_pending_screen_tex: rl.Texture2D
g_pending_screen_data: []rl.Color

// a settings change that arrives while a render runs waits here. the main
// loop applies it only after the render stops.
g_deferred_render_settings: Render_Settings
g_deferred_render_settings_valid: bool

screen_image_for :: proc(pixel_data: []rl.Color, width, height: int) -> rl.Image {
	return rl.Image {
		data = raw_data(pixel_data),
		width = i32(width),
		height = i32(height),
		mipmaps = 1,
		format = .UNCOMPRESSED_R8G8B8A8,
	}
}

// limited_render_size puts a requested size into the safe range. it keeps
// the requested shape when the pixel count limit forces a smaller size.
limited_render_size :: proc(requested_width, requested_height: i32) -> (i32, i32) {
	limited_width := clamp(requested_width, i32(MINIMUM_RENDER_DIMENSION), i32(MAXIMUM_RENDER_DIMENSION))
	limited_height := clamp(requested_height, i32(MINIMUM_RENDER_DIMENSION), i32(MAXIMUM_RENDER_DIMENSION))
	pixel_count := i64(limited_width) * i64(limited_height)
	if pixel_count > MAXIMUM_RENDER_PIXELS {
		scale_factor := m.sqrt(f64(MAXIMUM_RENDER_PIXELS) / f64(pixel_count))
		limited_width = max(i32(MINIMUM_RENDER_DIMENSION), i32(f64(limited_width) * scale_factor))
		limited_height = max(i32(MINIMUM_RENDER_DIMENSION), i32(f64(limited_height) * scale_factor))
		for i64(limited_width) * i64(limited_height) > MAXIMUM_RENDER_PIXELS &&
		    (limited_width > MINIMUM_RENDER_DIMENSION || limited_height > MINIMUM_RENDER_DIMENSION) {
			if limited_width >= limited_height && limited_width > MINIMUM_RENDER_DIMENSION {
				limited_width -= 1
			} else if limited_height > MINIMUM_RENDER_DIMENSION {
				limited_height -= 1
			}
		}
	}

	return limited_width, limited_height
}

computed_viewport_rect :: proc(
	area_width, area_height: i32,
	source_width, source_height: i32,
	mode: Viewport_Mode,
) -> rl.Rectangle {
	if area_width <= 0 || area_height <= 0 || source_width <= 0 || source_height <= 0 {
		return rl.Rectangle{}
	}

	destination_width := source_width
	destination_height := source_height
	if mode != .ONE_TO_ONE {
		width_scale := f32(area_width) / f32(source_width)
		height_scale := f32(area_height) / f32(source_height)
		fit_scale := min(width_scale, height_scale)
		destination_width = max(1, i32(m.round(f32(source_width) * fit_scale)))
		destination_height = max(1, i32(m.round(f32(source_height) * fit_scale)))
		destination_width = min(destination_width, area_width)
		destination_height = min(destination_height, area_height)
	}

	// integer division moves toward zero in Odin. this keeps a cropped
	// one to one image off by at most one pixel from the exact center.
	destination_x := (area_width - destination_width) / 2
	destination_y := (area_height - destination_height) / 2
	return rl.Rectangle{f32(destination_x), f32(destination_y), f32(destination_width), f32(destination_height)}
}

// viewport_rect returns the destination rectangle in window pixels. the
// rectangle is centered between the two side panels. the panel rects
// come from gui_panel_rects, so the scene never draws under a panel.
viewport_rect :: proc() -> rl.Rectangle {
	window_width := rl.GetRenderWidth()
	window_height := rl.GetRenderHeight()
	if window_width <= 0 || window_height <= 0 {
		return rl.Rectangle{}
	}

	source_width := g_screen_tex.width
	source_height := g_screen_tex.height
	if source_width <= 0 || source_height <= 0 {
		source_width = render_settings.render_width
		source_height = render_settings.render_height
	}

	left_panel, right_panel := gui_panel_rects(window_width, window_height)
	available_x := i32(left_panel.x + left_panel.width)
	available_width := i32(right_panel.x) - available_x
	rect_in_area := computed_viewport_rect(
		available_width,
		window_height,
		source_width,
		source_height,
		g_viewport_mode,
	)
	rect_in_area.x += f32(available_x)
	return rect_in_area
}

apply_viewport_filter_to_texture :: proc(texture: rl.Texture2D) {
	if texture.id == 0 {
		return
	}

	filter := rl.TextureFilter.POINT
	if g_viewport_mode == .FIT_BILINEAR {
		filter = .BILINEAR
	}

	rl.SetTextureFilter(texture, filter)
}

viewport_mode_name :: proc(mode: Viewport_Mode) -> string {
	switch mode {
	case .ONE_TO_ONE:
		return "one to one"
	case .FIT_NEAREST:
		return "fit nearest"
	case .FIT_BILINEAR:
		return "fit bilinear"
	}

	return "fit nearest"
}

set_viewport_mode :: proc(mode: Viewport_Mode) {
	if mode == g_viewport_mode {
		return
	}

	g_viewport_mode = mode
	apply_viewport_filter_to_texture(g_screen_tex)
	apply_viewport_filter_to_texture(g_pending_screen_tex)
	scene_log(.INFO, fmt.tprintf("viewport mode: %s", viewport_mode_name(mode)))
}

update :: proc() {
	if rl.IsKeyPressed(.ESCAPE) && !gui_text_input_active {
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
WATER_TEXTURE_PATH :: "assets/water.png"
WATER_NORMAL_PATH :: "assets/water_normal.png"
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

// the scene arrays hold room for objects that the user adds at run time.
// only the first count entries of each array are live objects.
SCENE_MAX_PER_KIND :: 32

triangles: [SCENE_MAX_PER_KIND]Triangle
triangle_count: int

spheres: [SCENE_MAX_PER_KIND]Sphere
sphere_count: int

cones: [SCENE_MAX_PER_KIND]Cone
cone_count: int

cubes: [SCENE_MAX_PER_KIND]Cube
cube_count: int

meshes: [SCENE_MAX_PER_KIND]Mesh
mesh_count: int

// only the first light_count entries of lights are live sources.
// init_scene_objects writes the default source of the first scene.
lights: [SCENE_MAX_PER_KIND]Light
light_count: int

surfaces: [SCENE_MAX_PER_KIND]Surface
surface_count: int

scene_initialized: bool

// the scene presets. the ocean preset is the first scene. the tea
// party preset holds the teapot mesh and a ring of yellow spheres.
// the empty preset holds no objects and keeps the default light.
Scene_Preset :: enum {
	OCEAN,
	TEA_PARTY,
	EMPTY,
}

current_scene_preset: Scene_Preset = .OCEAN

TEAPOT_PATH :: "assets/utah_teapot.obj"
TEA_PARTY_SPHERE_COUNT :: 8
TEA_PARTY_RING_RADIUS :: 3.2
TEA_PARTY_SPHERE_RADIUS :: 0.35
TEA_PARTY_SPHERE_Z :: 0.9
TEA_PARTY_TEAPOT_SCALE :: 0.6

scene_preset_name :: proc(preset: Scene_Preset) -> string {
	switch preset {
	case .OCEAN:
		return "Ocean"
	case .TEA_PARTY:
		return "Tea party"
	case .EMPTY:
		return "Empty"
	}

	return "Ocean"
}

// the binary preset files. the ocean and tea party presets load
// from these paths in the final build. the empty path names the
// same layout for one zero object scene file.
scene_preset_path :: proc(preset: Scene_Preset) -> string {
	switch preset {
	case .OCEAN:
		return "assets/scenes/ocean.bin"
	case .TEA_PARTY:
		return "assets/scenes/teaparty.bin"
	case .EMPTY:
		return "assets/scenes/empty.bin"
	}

	return "assets/scenes/ocean.bin"
}

// free the owned memory of every live object and clear the counts.
// the caller must not run this while a render job reads the scene.
clear_scene_objects :: proc() {
	for i in 0 ..< sphere_count {
		material_unbind_texture(&spheres[i].mat)
		spheres[i] = {}
	}
	for i in 0 ..< surface_count {
		material_unbind_texture(&surfaces[i].mat)
		surfaces[i] = {}
	}
	for i in 0 ..< triangle_count {
		material_unbind_texture(&triangles[i].mat)
		triangles[i] = {}
	}
	for i in 0 ..< cone_count {
		material_unbind_texture(&cones[i].mat)
		cones[i] = {}
	}
	for i in 0 ..< cube_count {
		material_unbind_texture(&cubes[i].mat)
		cubes[i] = {}
	}
	for i in 0 ..< mesh_count {
		material_unbind_texture(&meshes[i].mat)
		mesh_free_data(&meshes[i])
		meshes[i] = {}
	}

	triangles[0] = {}
	triangle_count = 0
	sphere_count = 0
	cone_count = 0
	cube_count = 0
	mesh_count = 0
	surface_count = 0
	lights = {}
	light_count = 0
}

// fill the arrays with the ocean scene. a fixed array literal
// needs every entry, so the defaults live here instead. the caller
// clears the old scene first and binds the textures after the fill.
fill_ocean_scene :: proc() {
	triangles[0] = {}
	triangle_count = 1

	spheres[0] = {
		{0, 0, -0.16},
		{phong_exp = 1000, reflectivity = 0.03, shader = Texture_Shader{}},
		1,
		{8, -16, -10},
		.ORTHOGRAPHIC,
		{},
	}
	spheres[1] = {
		{0, 2.2, -0.34},
		{phong_exp = 100, reflectivity = 0.02, shader = Texture_Shader{}},
		1,
		{-7, 5, 12},
		.ORTHOGRAPHIC,
		{},
	}
	spheres[2] = {
		{0, 4.4, -0.48},
		{phong_exp = 200, reflectivity = 0, shader = Texture_Shader{}},
		1,
		{10, -4, 25},
		.ORTHOGRAPHIC,
		{},
	}
	sphere_count = 3

	cones[0] = {
		{0, -2, -1.22},
		{phong_exp = 60, reflectivity = 0, shader = Checkerboard_Shader{rl.ORANGE, rl.BROWN, 6, {0, 0}, .EQUIRECTANGULAR, {1, 1}}},
		0.7,
		1.5,
		{8, -12, 0},
		{},
	}
	cone_count = 1

	cubes[0] = {
		{0, -4, -0.48},
		{
			phong_exp = 60,
			reflectivity = 0,
			shader = Checkerboard_Shader{rl.GREEN, rl.DARKGREEN, 4, {0, 0}, .ORTHOGRAPHIC, {1, 1}},
		},
		{1.4, 1.4, 1.4},
		{-6, 9, -10},
		{},
	}
	cube_count = 1

	mesh_count = 0

	surfaces[0] = {
		{0, 0, -1},
		{phong_exp = 2000, reflectivity = 0.35, shader = Texture_Shader{}},
		{0, 0, 1},
		{},
		{},
	}
	surface_count = 1

	lights[0] = DirectionalLight{{0, 46, 145}, rl.WHITE, 0.6}
	light_count = 1
}

// fill the arrays with the empty scene. no objects stay live. the
// default directional light stays, so the empty scene is not black
// when an object comes back. the background shows in the empty scene.
fill_empty_scene :: proc() {
	lights[0] = DirectionalLight{{0, 46, 145}, rl.WHITE, 0.6}
	light_count = 1
}

// fill the arrays with the tea party scene. a bad teapot file leaves
// a clear log error and no mesh. the spheres and lights stay live.
fill_tea_party_scene :: proc(teapot_path: string = TEAPOT_PATH) {
	mesh_count = 0

	loaded, loaded_ok := obj_load_file(teapot_path)
	if loaded_ok {
		meshes[0].x, meshes[0].y, meshes[0].z = 0, 0, 0
		meshes[0].mat = {phong_exp = 100, shader = Plain_Color_Shader{rl.RED}}
		// the obj spout points along +x. a quarter turn about z puts
		// the spout to the side of the default camera view.
		meshes[0].rotation = {0, 0, 90}
		meshes[0].scale = {TEA_PARTY_TEAPOT_SCALE, TEA_PARTY_TEAPOT_SCALE, TEA_PARTY_TEAPOT_SCALE}
		meshes[0].verts = loaded.verts
		meshes[0].uvs = loaded.uvs
		meshes[0].norms = loaded.norms
		meshes[0].faces = loaded.faces
		mesh_count = 1
	} else {
		scene_log(.ERROR, fmt.tprintf("teapot load failed: %s (tea party keeps the spheres and lights)", teapot_path))
	}

	// the ring sits at the teapot height. the angles step evenly
	// around the center, in the xy plane at fixed z. the half step
	// offset keeps a sphere off the camera axis through the teapot.
	for i in 0 ..< TEA_PARTY_SPHERE_COUNT {
		angle := 2 * m.PI * (f32(i) + 0.5) / TEA_PARTY_SPHERE_COUNT
		spheres[i].x = TEA_PARTY_RING_RADIUS * m.cos(angle)
		spheres[i].y = TEA_PARTY_RING_RADIUS * m.sin(angle)
		spheres[i].z = TEA_PARTY_SPHERE_Z
		spheres[i].mat = {phong_exp = 100, shader = Plain_Color_Shader{rl.YELLOW}}
		spheres[i].radius = TEA_PARTY_SPHERE_RADIUS
		spheres[i].uv_projection = .ORTHOGRAPHIC
	}
	sphere_count = TEA_PARTY_SPHERE_COUNT

	lights[0] = PointLight{{4, -5, 3}, rl.BLUE, 20}
	lights[1] = PointLight{{4, 5, 3}, rl.RED, 20}
	lights[2] = PointLight{{-5, 0, 4}, rl.GREEN, 20}
	light_count = 3
}

// fill the arrays with the first scene once.
init_scene_objects :: proc() {
	if scene_initialized {
		return
	}

	fill_ocean_scene()
	current_scene_preset = .OCEAN
	scene_initialized = true
}

// load one preset into the cleared live arrays. this proc is the
// single preset load point. it holds the file path for the binary
// scene loader. the binary branch replaces the constructor fills
// below with one loader call for this path, and generates the
// binary files from these fills. the empty preset stays a fill
// here, because a zero object file may not pass the format rules.
load_preset_scene :: proc(preset: Scene_Preset) {
	path := scene_preset_path(preset)
	_ = path

	switch preset {
	case .OCEAN:
		fill_ocean_scene()
	case .TEA_PARTY:
		fill_tea_party_scene()
	case .EMPTY:
		fill_empty_scene()
	}
}

// replace the live scene with one preset. the caller must not run
// this while a render job reads the scene. the gui apply path runs
// it only while the renderer is idle. the camera and the render
// settings stay as they are. the ocean preset binds its textures.
apply_scene_preset :: proc(preset: Scene_Preset) {
	clear_scene_objects()
	load_preset_scene(preset)

	current_scene_preset = preset
	scene_initialized = true

	if preset == .OCEAN {
		bind_all_textures()
	}

	compile_scene()
	scene_log(
		.INFO,
		fmt.tprintf(
			"scene preset applied: %s (%d spheres, %d surfaces, %d triangles, %d cubes, %d cones, %d meshes, %d lights)",
			scene_preset_name(preset),
			sphere_count,
			surface_count,
			triangle_count,
			cube_count,
			cone_count,
			mesh_count,
			light_count,
		),
	)
}

// the checkerboard shows only for a plain color with alpha below full.
background_shows_transparency :: proc() -> bool {
	return render_settings.background_mode == .PLAIN_COLOR && render_settings.background_color.a < 255
}

// draw the transparency checkerboard under the scene texture. the cells
// are screen pixels. the grid starts at the top left corner of the rect.
draw_transparency_checkerboard :: proc(destination: rl.Rectangle) {
	if !background_shows_transparency() {
		return
	}

	if destination.width <= 0 || destination.height <= 0 {
		return
	}

	x0 := i32(destination.x)
	y0 := i32(destination.y)
	x1 := x0 + i32(destination.width)
	y1 := y0 + i32(destination.height)
	cell := i32(TRANSPARENCY_CELL_SIZE)
	column_count := (i32(destination.width) + cell - 1) / cell
	row_count := (i32(destination.height) + cell - 1) / cell

	for row in 0 ..< row_count {
		y := y0 + row * cell
		height := min(cell, y1 - y)
		for column in 0 ..< column_count {
			x := x0 + column * cell
			width := min(cell, x1 - x)
			cell_color := TRANSPARENCY_CELL_LIGHT if (row + column) % 2 == 0 else TRANSPARENCY_CELL_DARK
			rl.DrawRectangle(x, y, width, height, cell_color)
		}
	}
}

draw :: proc() {
	rl.BeginDrawing()
	rl.ClearBackground(rl.BLACK)
	if g_screen_tex.id != 0 {
		destination := viewport_rect()
		show_transparency := background_shows_transparency()

		if show_transparency {
			draw_transparency_checkerboard(destination)
		}

		source := rl.Rectangle{0, 0, f32(g_screen_tex.width), f32(g_screen_tex.height)}
		// a live preview on the shown texture is valid in its rect only.
		// the gpu scales that rect to the same viewport rect.
		if g_render_preview_width > 0 &&
		   g_render_preview_height > 0 &&
		   g_render_preview_width <= int(g_screen_tex.width) &&
		   g_render_preview_height <= int(g_screen_tex.height) {
			source = rl.Rectangle{0, 0, f32(g_render_preview_width), f32(g_render_preview_height)}
		}
		// alpha blending lets a transparent plain color miss show the
		// checkerboard under the texture. opaque pixels keep their color.
		if show_transparency {
			rl.BeginBlendMode(.ALPHA)
		}

		rl.DrawTexturePro(g_screen_tex, source, destination, rl.Vector2{}, 0, rl.WHITE)

		if show_transparency {
			rl.EndBlendMode()
		}
	}
	// gizmo and outline drawing goes over the texture and under the
	// windows. clip it to the viewport rect so long outlines and
	// handles never draw into the black margins. restore the clip
	// before the gui draws. skip it while text entry owns the input.
	if !gui_text_input_active {
		viewport := viewport_rect()
		clip_x0 := max(i32(0), i32(viewport.x))
		clip_y0 := max(i32(0), i32(viewport.y))
		clip_x1 := min(rl.GetRenderWidth(), i32(viewport.x + viewport.width))
		clip_y1 := min(rl.GetRenderHeight(), i32(viewport.y + viewport.height))
		if clip_x1 > clip_x0 && clip_y1 > clip_y0 {
			rl.BeginScissorMode(clip_x0, clip_y0, clip_x1 - clip_x0, clip_y1 - clip_y0)
			inspector_overlay()
			rl.EndScissorMode()
		}
	}
	gui_draw()
	rl.EndDrawing()
}

render_target_texture :: proc() -> rl.Texture2D {
	if g_pending_screen_tex.id != 0 {
		return g_pending_screen_tex
	}

	return g_screen_tex
}

@(export)
game_update :: proc() {
	update()
	gui_update_camera()
	progressive_render_update(render_target_texture())
	finish_pending_screen_resize()
	draw()
	gui_apply_pending_settings()
	finish_pending_screen_resize()

	// Everything on tracking allocator is valid until end-of-frame.
	free_all(context.temp_allocator)
}

@(export)
game_init_window :: proc() {
	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(WINDOW_WIDTH, WINDOW_HEIGHT, "Caster")

	// match the target rate to the monitor refresh rate.
	// keep the old constant value when the rate is not known.
	refresh_rate := rl.GetMonitorRefreshRate(rl.GetCurrentMonitor())
	if refresh_rate > 0 {
		rl.SetTargetFPS(refresh_rate)
	} else {
		rl.SetTargetFPS(TARGET_FPS)
	}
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
	// save the editor state before any shutdown reset runs. a normal
	// shutdown does not save, so a fresh start stays clean.
	if g != nil {
		save_editor_snapshot(&g.editor_snapshot)
		g.editor_snapshot_valid = true
	}
	game_release_module_resources()
}

game_release_module_resources :: proc() {
	gui_shutdown()
	progressive_render_shutdown()
	free_pending_screen()
	if g_screen_tex.id != 0 {
		rl.UnloadTexture(g_screen_tex)
	}
	g_screen_tex = {}
	delete(g_screen_data)
	g_screen_data = nil
	g_deferred_render_settings_valid = false
	for &sphere in spheres[:sphere_count] {
		material_unbind_texture(&sphere.mat)
	}
	for i in 0 ..< surface_count {
		material_unbind_texture(&surfaces[i].mat)
	}
	for &triangle in triangles[:triangle_count] {
		material_unbind_texture(&triangle.mat)
	}
	for &cube in cubes[:cube_count] {
		material_unbind_texture(&cube.mat)
	}
	for &cone in cones[:cone_count] {
		material_unbind_texture(&cone.mat)
	}
	for &mesh in meshes[:mesh_count] {
		material_unbind_texture(&mesh.mat)
		mesh_free_data(&mesh)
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
	scene_log(.INFO, "startup: caster is starting")
	render_settings.render_width, render_settings.render_height = limited_render_size(
		render_settings.render_width,
		render_settings.render_height,
	)

	init_scene_objects()

	// bind the scene textures on startup and after hot reload. decoding is
	// parallel and bounded, and the pool is joined before anything renders.
	// workers do not write log entries. the results are logged below after
	// the pool has stopped, on the main thread.
	bind_all_textures()

	compile_scene()
	compile_ambient_cube()
	scene_log(
		.INFO,
		fmt.tprintf(
			"scene compiled: %d spheres, %d surfaces, %d triangles, %d cubes, %d cones, %d meshes",
			sphere_count,
			surface_count,
			triangle_count,
			cube_count,
			cone_count,
			mesh_count,
		),
	)

	render_width := int(render_settings.render_width)
	render_height := int(render_settings.render_height)
	g_screen_data = make([]rl.Color, render_width * render_height)
	screen_image := screen_image_for(g_screen_data, render_width, render_height)
	g_screen_tex = rl.LoadTextureFromImage(screen_image)
	if g_screen_tex.id == 0 {
		scene_log(
			.ERROR,
			fmt.tprintf("screen texture creation failed: %dx%d", render_width, render_height),
		)
	} else {
		apply_viewport_filter_to_texture(g_screen_tex)
		scene_log(
			.INFO,
			fmt.tprintf("screen texture created: %dx%d", render_width, render_height),
		)
	}
	start_progressive_render()
	gui_init()

	if g != nil && g.editor_snapshot_valid {
		g.editor_snapshot_valid = false
		if g.editor_snapshot.version == EDITOR_SNAPSHOT_VERSION {
			restore_editor_snapshot(&g.editor_snapshot)
		} else {
			scene_log(.WARNING, "editor snapshot ignored: version does not match")
		}
	}

	// Here you can also set your own global variables. A good idea is to make
	// your global variables into pointers that point to something inside `g`.
}

Texture_Load_Task :: struct {
	material:  ^Material,
	path:      cstring,
	floor:     bool,
	ok:        bool,
	normal_ok: bool,
}

bind_texture_task :: proc(task: ^Texture_Load_Task) {
	if task.floor {
		task.ok = material_bind_texture(task.material, task.path)
		if !task.ok {
			return
		}
		task.normal_ok = material_bind_normal_map(task.material, WATER_NORMAL_PATH, 0.55)
		#partial switch &floor_shader in task.material.shader {
		case Texture_Shader:
			floor_shader.uv_scale = {0.05, 0.05}
			floor_shader.filter = .BILINEAR
		}
		return
	}

	task.ok = material_bind_texture(task.material, task.path)
}

decode_texture_task :: proc(task: thread.Task) {
	load := cast(^Texture_Load_Task)task.data
	context.allocator = task.allocator
	bind_texture_task(load)
}

bind_all_textures :: proc() {
	tasks: [10]Texture_Load_Task
	task_count := 0
	// the texture paths belong to the first scene objects by position.
	// a deleted first object keeps its path on the object that takes its place.
	if sphere_count > 0 {
		tasks[task_count] = {material = &spheres[0].mat, path = "assets/billiards_ball.png"}
		task_count += 1
	}
	if sphere_count > 1 {
		tasks[task_count] = {material = &spheres[1].mat, path = "assets/smile.png"}
		task_count += 1
	}
	if sphere_count > 2 {
		tasks[task_count] = {material = &spheres[2].mat, path = "assets/ball.png"}
		task_count += 1
	}
	if surface_count > 0 {
		tasks[task_count] = {material = &surfaces[0].mat, path = WATER_TEXTURE_PATH, floor = true}
		task_count += 1
	}

	// keep any face the scene deliberately left on a non-texture shader
	// (for example Plain_Color_Shader) instead of loading a texture over it.
	// plain color mode needs no skybox files, so it skips the loads.
	if render_settings.background_mode == .SKYBOX {
		for face in Cube_Face {
			#partial switch face_shader in skybox[face].shader {
			case Texture_Shader:
				tasks[task_count] = {material = &skybox[face], path = SKYBOX_PATHS[face]}
				task_count += 1
			}
		}
	}
	task_slice := tasks[:task_count]

	// decode the independent textures in parallel with a bounded pool,
	// sized like the render workers (logical cores minus one) and capped
	// at the number of tasks.
	// stb_image loads are safe to run concurrently here: its failure reason
	// is thread-local, its decode state is per call, and its global load
	// flags are never changed after startup. the default heap allocator and
	// the mutex-guarded tracking allocator are both thread-safe. the pool
	// is finished and destroyed before returning, so no worker can touch a
	// material once rendering starts. web builds bind serially instead.
	when ODIN_OS == .JS {
		for &task in task_slice {
			bind_texture_task(&task)
		}
	} else {
		pool: thread.Pool
		thread.pool_init(&pool, context.allocator, min(render_worker_count(), len(task_slice)))
		thread.pool_start(&pool)
		for &task, i in task_slice {
			thread.pool_add_task(&pool, context.allocator, decode_texture_task, &task, i)
		}
		thread.pool_finish(&pool)
		for _ in 0 ..< thread.pool_num_done(&pool) {
			thread.pool_pop_done(&pool)
		}
		thread.pool_destroy(&pool)
	}

	for &task in task_slice {
		if !task.ok {
			log.errorf("could not load texture %s", task.path)
			scene_log(.ERROR, fmt.tprintf("texture load failed: %s", task.path))
			continue
		}

		texture_width, texture_height := 0, 0
		#partial switch shader in task.material.shader {
		case Texture_Shader:
			texture_width = shader.width
			texture_height = shader.height
		}
		scene_log(
			.INFO,
			fmt.tprintf("texture loaded: %s (%dx%d)", task.path, texture_width, texture_height),
		)

		if task.floor && !task.normal_ok {
			log.errorf("could not load floor normal map %s", WATER_NORMAL_PATH)
			scene_log(.ERROR, fmt.tprintf("texture load failed: %s", WATER_NORMAL_PATH))
		} else if task.floor {
			scene_log(.INFO, fmt.tprintf("texture loaded: %s", WATER_NORMAL_PATH))
		}
	}
}

// load any skybox face that has no pixels yet. the startup path loads
// the faces in skybox mode. a face can still miss its pixels when the
// app starts in plain color mode or a file was absent at startup. one
// attempt is enough. a missing file stays missing and the fallback
// color shows instead.
skybox_load_attempted: bool

ensure_skybox_textures_loaded :: proc() {
	if skybox_load_attempted {
		return
	}
	skybox_load_attempted = true

	for face in Cube_Face {
		needs_load := false

		#partial switch face_shader in skybox[face].shader {
		case Texture_Shader:
			needs_load = face_shader.data == nil
		}
		if !needs_load {
			continue
		}

		if material_bind_texture(&skybox[face], SKYBOX_PATHS[face]) {
			scene_log(.INFO, fmt.tprintf("texture loaded: %s", SKYBOX_PATHS[face]))
		} else {
			scene_log(.ERROR, fmt.tprintf("texture load failed: %s", SKYBOX_PATHS[face]))
		}
	}
}

// free_pending_screen removes the pending image. call it only while no
// render job is active, so no worker can still write into the pixel list.
free_pending_screen :: proc() {
	if g_pending_screen_tex.id != 0 {
		rl.UnloadTexture(g_pending_screen_tex)
	}
	g_pending_screen_tex = {}
	delete(g_pending_screen_data)
	g_pending_screen_data = nil
}

create_pending_screen :: proc(width, height: i32) -> bool {
	free_pending_screen()

	pixel_count := int(width) * int(height)
	pending_data := make([]rl.Color, pixel_count)
	pending_image := screen_image_for(pending_data, int(width), int(height))
	pending_texture := rl.LoadTextureFromImage(pending_image)
	if pending_texture.id == 0 {
		delete(pending_data)
		scene_log(.ERROR, fmt.tprintf("screen texture creation failed: %dx%d", width, height))
		return false
	}

	apply_viewport_filter_to_texture(pending_texture)
	g_pending_screen_data = pending_data
	g_pending_screen_tex = pending_texture
	scene_log(
		.INFO,
		fmt.tprintf(
			"render size change: %dx%d to %dx%d",
			g_screen_tex.width,
			g_screen_tex.height,
			width,
			height,
		),
	)
	return true
}

finish_pending_screen_resize :: proc() {
	if g_pending_screen_tex.id == 0 || !g_render_completed {
		return
	}

	// the pending image becomes the shown image now. its render job holds the shown camera values.
	gizmo_capture_shown_view()

	previous_texture := g_screen_tex
	previous_data := g_screen_data
	g_screen_tex = g_pending_screen_tex
	g_screen_data = g_pending_screen_data
	g_pending_screen_tex = {}
	g_pending_screen_data = nil
	g_render_completed = false
	// the new shown texture holds the full image. no preview rect applies.
	g_render_preview_width = 0
	g_render_preview_height = 0
	apply_viewport_filter_to_texture(g_screen_tex)

	if previous_texture.id != 0 {
		rl.UnloadTexture(previous_texture)
	}
	delete(previous_data)
	scene_log(
		.INFO,
		fmt.tprintf("render size applied: %dx%d", g_screen_tex.width, g_screen_tex.height),
	)
}

start_progressive_render :: proc() {
	render_width := int(render_settings.render_width)
	render_height := int(render_settings.render_height)
	pixel_data := g_screen_data
	texture := g_screen_tex
	if g_pending_screen_tex.id != 0 {
		pixel_data = g_pending_screen_data
		texture = g_pending_screen_tex
		render_width = int(texture.width)
		render_height = int(texture.height)
	}

	if texture.id == 0 || len(pixel_data) != render_width * render_height {
		scene_log(.ERROR, "render start failed: screen image is not ready")
		return
	}

	screen_plane := get_screen_plane(
		f32(render_width) / f32(render_height),
		render_settings.field_of_view_degrees,
	)
	progressive_render_start(
		pixel_data,
		screen_plane,
		render_width,
		render_height,
		BACKGROUND_COLOR,
		texture,
	)
}

apply_render_settings :: proc(requested_settings: Render_Settings) {
	settings := requested_settings
	limited_width, limited_height := limited_render_size(settings.render_width, settings.render_height)
	if limited_width != settings.render_width || limited_height != settings.render_height {
		scene_log(
			.WARNING,
			fmt.tprintf(
				"render size limited: %dx%d to %dx%d",
				settings.render_width,
				settings.render_height,
				limited_width,
				limited_height,
			),
		)
	}
	settings.render_width = limited_width
	settings.render_height = limited_height

	// a size change also changes the pixel buffers and the texture. do
	// such a change only while no render job is active.
	if g_render_job.active {
		g_deferred_render_settings = settings
		g_deferred_render_settings_valid = true
		return
	}

	pending_matches_size := g_pending_screen_tex.id != 0 &&
		g_pending_screen_tex.width == limited_width &&
		g_pending_screen_tex.height == limited_height
	size_differs_from_shown := g_screen_tex.id != 0 &&
		(g_screen_tex.width != limited_width || g_screen_tex.height != limited_height)

	if size_differs_from_shown && !pending_matches_size {
		if !create_pending_screen(limited_width, limited_height) {
			return
		}
	} else if !size_differs_from_shown && g_pending_screen_tex.id != 0 && !pending_matches_size {
		// the request returned to the shown size. drop the pending image
		// so the next render uses the shown image again.
		free_pending_screen()
	}

	// a background change also changes the ambient cube, because the
	// cube is built from background samples. a return to skybox mode
	// loads any face that has no pixels yet.
	background_changed := settings.background_mode != render_settings.background_mode ||
		settings.background_color != render_settings.background_color
	render_settings = settings
	g_render_restart_requested = false
	g_render_cancelled = false
	if render_settings.background_mode == .SKYBOX {
		ensure_skybox_textures_loaded()
	}
	if background_changed {
		compile_ambient_cube()
	}

	// do not clear the buffer or upload a blank texture. a preview stage
	// uploads only its own rect. the full stage traces one ray for each
	// pixel and uploads the whole texture once it is complete. a
	// non-progressive job has the full stage only. a size change renders
	// into the pending texture and the shown texture stays in place
	// until finish_pending_screen_resize runs.
	start_progressive_render()
}

@(export)
game_force_reload :: proc() -> bool {
	return rl.IsKeyPressed(.F5)
}

@(export)
game_force_restart :: proc() -> bool {
	return rl.IsKeyPressed(.F6)
}

// in a web build, this procedure runs when the browser changes size. remove the
// `rl.SetWindowSize` call if you do not want a resizable game.
game_parent_window_size_changed :: proc(w, h: int) {
	rl.SetWindowSize(i32(w), i32(h))
}
