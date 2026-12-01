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

import m "core:math"
import l "core:math/linalg"
import "core:mem"
import rl "vendor:raylib"

Game_Memory :: struct {
	run: bool,
}

Intersection :: struct {
	origin, dir, normal: rl.Vector3,
	uv:                  rl.Vector2,
	dist:                f32,
}

NO_INTERSECTION :: Intersection {
	dist = -1,
}

Plain_Color_Shader :: struct {
	color: rl.Color,
}

Checkerboard_Shader :: struct {
	col1, col2: rl.Color,
	size:       f32, // cells per UV unit
}

Shader :: union {
	Plain_Color_Shader,
	Checkerboard_Shader,
}

Material :: struct {
	phong_exp:    f32,
	reflectivity: f32,
	shader:       Shader,
}


GameObject :: rl.Vector3

Surface :: struct {
	using _: GameObject,
	mat:     Material,
	dir:     rl.Vector3,
}

Sphere :: struct {
	using _: GameObject,
	mat:     Material,
	radius:  f32,
}

Light :: struct {
	using _:   GameObject,
	col:       rl.Color,
	intensity: f32,
}

RENDER_WIDTH :: 200
RENDER_HEIGHT :: 200
BACKGROUND_COLOR :: rl.SKYBLUE
WINDOW_WIDTH :: 200
WINDOW_HEIGHT :: 200
TARGET_FPS :: 0

CAMERA_ORIGIN :: rl.Vector3{5, -1, 0}
CAMERA_ROTATION_DEGREES :: -62.0
FIELD_OF_VIEW_DEGREES :: 60.0
SCREEN_PLANE_HALF_WIDTH :: 0.5

FOG_DENSITY :: 0.01
AMBIENT_LIGHT_INTENSITY :: 0.35
SPECULAR_LIGHT_CAP :: 30
SPECULAR_INTENSITY_SCALE :: 0.1
SHADOW_RAY_BIAS :: 0.00001
REFLECTION_RAY_BIAS :: 0.0001
MAX_REFLECTION_BOUNCES :: 2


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

spheres := [?]Sphere {
	{
		{0, 0, 0},
		{phong_exp = 200, reflectivity = 0, shader = Checkerboard_Shader{rl.WHITE, rl.RED, 8}},
		1,
	},
	{
		{0, 2.2, 0},
		{phong_exp = 100, reflectivity = 0, shader = Checkerboard_Shader{rl.GREEN, rl.BLACK, 8}},
		1,
	},
	{
		{0, 4.4, 0},
		{phong_exp = 100, reflectivity = 0, shader = Checkerboard_Shader{rl.BLUE, rl.BLACK, 8}},
		1,
	},
}

lights := [?]Light{{{2.0, -4000.5, 10000}, rl.WHITE, 30000000}}

surfaces := [?]Surface {
	{
		{0, 0, -1},
		{phong_exp = 10, reflectivity = 0.1, shader = Checkerboard_Shader{rl.BLACK, rl.WHITE, 1}},
		{0, 0, 1},
	},
}

// returns the upper-left corner of the XZ-screen plane
// w stores aspect ratio
get_screen_plane :: proc(aspect_ratio: f32, fov_deg: f32) -> rl.Vector4 {
	half_fov := m.to_radians(fov_deg / 2)
	plane_distance := SCREEN_PLANE_HALF_WIDTH / m.tan(half_fov)
	half_screen_height := (1 / aspect_ratio) / 2
	return rl.Vector4{-SCREEN_PLANE_HALF_WIDTH, plane_distance, half_screen_height, aspect_ratio}
}

fog :: proc(distance: f32, color, fog_color: rl.Color) -> (result: rl.Color) {
	fog_visibility := m.pow(m.E, -m.pow((distance * FOG_DENSITY), 2))
	result.r = u8(m.lerp(f32(fog_color.r), f32(color.r), fog_visibility))
	result.g = u8(m.lerp(f32(fog_color.g), f32(color.g), fog_visibility))
	result.b = u8(m.lerp(f32(fog_color.b), f32(color.b), fog_visibility))
	result.a = 255
	return
}

// TODO: textures on spheres
shade_color :: proc(mat, light: rl.Color, intensity: f32) -> rl.Color {
	return rl.Color {
		u8(m.min(255, f32(mat.r) * f32(light.r) / 255 * intensity)),
		u8(m.min(255, f32(mat.g) * f32(light.g) / 255 * intensity)),
		u8(m.min(255, f32(mat.b) * f32(light.b) / 255 * intensity)),
		mat.a,
	}
}

add_color_saturating :: proc(a, b: rl.Color) -> rl.Color {
	return rl.Color {
		u8(m.min(255, f32(a.r) + f32(b.r))),
		u8(m.min(255, f32(a.g) + f32(b.g))),
		u8(m.min(255, f32(a.b) + f32(b.b))),
		255,
	}
}

add_color_scaled :: proc(base, color: rl.Color, scale: f32) -> rl.Color {
	return rl.Color {
		u8(m.min(255, f32(base.r) + f32(color.r) * scale)),
		u8(m.min(255, f32(base.g) + f32(color.g) * scale)),
		u8(m.min(255, f32(base.b) + f32(color.b) * scale)),
		255,
	}
}

material_color :: proc(mat: Material, uv: rl.Vector2) -> rl.Color {
	result := rl.BLACK
	switch shader in mat.shader {
	case Plain_Color_Shader:
		result = shader.color
	case Checkerboard_Shader:
		u_cell := int(m.floor(uv.x * shader.size))
		v_cell := int(m.floor(uv.y * shader.size))
		if ((u_cell + v_cell) & 1) == 0 {
			result = shader.col1
		} else {
			result = shader.col2
		}
	}
	return result
}

shade_pixel :: proc(isc: Intersection, mat: Material) -> (diffuse, specular: rl.Color) {
	base_color := material_color(mat, isc.uv)
	diffuse = shade_color(base_color, rl.WHITE, AMBIENT_LIGHT_INTENSITY)
	reflectivity := m.max(0, m.min(1, mat.reflectivity))
	specular_tint := rl.Color {
		u8(m.lerp(f32(base_color.r), 255, reflectivity)),
		u8(m.lerp(f32(base_color.g), 255, reflectivity)),
		u8(m.lerp(f32(base_color.b), 255, reflectivity)),
		255,
	}
	position := isc.origin + isc.dir * isc.dist
	to_view_dir := -isc.dir

	for light in lights {
		to_light := light - position
		to_light_dir := l.normalize(to_light)
		normal_dot_light := l.dot(isc.normal, to_light_dir)
		specular_intensity: f32
		if normal_dot_light > 0 {
			halfway_dir := l.normalize(to_light_dir + to_view_dir)
			specular_intensity =
				m.min(light.intensity, SPECULAR_LIGHT_CAP) *
				SPECULAR_INTENSITY_SCALE *
				m.pow(m.max(0, l.dot(isc.normal, halfway_dir)), mat.phong_exp)
		}

		_, shadow_intersection := cast_ray(
			position + SHADOW_RAY_BIAS * to_light_dir,
			to_light_dir,
			l.length(to_light),
		)
		if shadow_intersection == NO_INTERSECTION {
			distance := 1 / m.pow(l.length(to_light), 2)
			diffuse_intensity := light.intensity * distance * m.max(0, normal_dot_light)
			diffuse = add_color_saturating(
				diffuse,
				shade_color(base_color, light.col, diffuse_intensity),
			)
			specular = add_color_saturating(
				specular,
				shade_color(specular_tint, light.col, specular_intensity),
			)
		}
	}

	return diffuse, specular
}

ray_intersects_sphere :: proc(sphere: Sphere, origin, dir: rl.Vector3) -> Intersection {
	k := origin - sphere
	b := 2 * l.dot(dir, k)
	c := m.pow(l.length(k), 2) - m.pow(sphere.radius, 2)
	discriminant := m.pow(b, 2) - 4 * c
	result := NO_INTERSECTION
	if discriminant >= 0 {
		root := m.sqrt(discriminant)
		distance := (-b - root) / 2
		if distance >= 0 {
			normal := l.normalize((origin + dir * distance) - sphere)
			uv := rl.Vector2 {
				0.5 + m.atan2(normal.y, normal.x) / (m.PI),
				m.acos(m.max(-1, m.min(1, normal.z))) / m.PI,
			}
			result = Intersection{origin, dir, normal, uv, distance}
		}
	}

	return result
}

ray_intersects_surface :: proc(surface: Surface, origin, dir: rl.Vector3) -> Intersection {
	denominator := l.dot(surface.dir, dir)
	result := NO_INTERSECTION
	if denominator != 0 {
		distance := -l.dot(surface.dir, origin - surface) / denominator
		if distance > 0 {
			normal := l.normalize(surface.dir)
			reference_axis := rl.Vector3{0, 0, 1}
			if m.abs(normal.z) > 0.999 {
				reference_axis = rl.Vector3{0, 1, 0}
			}
			tangent := l.normalize(l.cross(reference_axis, normal))
			bitangent := l.cross(normal, tangent)
			point := origin + dir * distance
			relative_point := point - surface
			uv := rl.Vector2{l.dot(relative_point, tangent), l.dot(relative_point, bitangent)}
			result = Intersection{origin, dir, normal, uv, distance}
		}
	}

	return result
}

ray_intersects :: proc {
	ray_intersects_sphere,
	ray_intersects_surface,
}

GameObjectPtr :: union {
	^Sphere,
	^Surface,
}

material_of :: proc(object: GameObjectPtr) -> Material {
	material: Material = {
		phong_exp    = 100,
		reflectivity = 0,
		shader       = Plain_Color_Shader{rl.BLACK},
	}
	switch v in object {
	case ^Sphere:
		material = v.mat
	case ^Surface:
		material = v.mat
	}
	return material
}

cast_ray :: proc(origin, dir: rl.Vector3, limit: f32) -> (GameObjectPtr, Intersection) {
	nearest_ptr: GameObjectPtr = nil
	nearest := NO_INTERSECTION

	for &sp in spheres {
		i := ray_intersects(sp, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &sp
			nearest = i
		}
	}

	for &su in surfaces {
		i := ray_intersects(su, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &su
			nearest = i
		}
	}

	if limit != -1 && limit < nearest.dist {
		nearest_ptr = nil
		nearest = NO_INTERSECTION
	}

	return nearest_ptr, nearest
}

draw_cast_rays :: proc(
	pixels: []rl.Color,
	screen_plane: rl.Vector4,
	width, height: int,
	background: rl.Color,
) {
	step_x := 1.0 / f32(width)
	step_z := 2 * screen_plane.z / f32(height)
	camera_rotation := l.matrix3_rotate(
		f32(m.to_radians(CAMERA_ROTATION_DEGREES)),
		rl.Vector3{0, 0, 1},
	)

	for sy in 0 ..< height {
		for sx in 0 ..< width {
			ray_origin := CAMERA_ORIGIN
			ray_dir := l.normalize(
				rl.Vector3 {
					screen_plane.x + step_x * (f32(sx) - 0.5),
					screen_plane.y,
					screen_plane.z - step_z * (f32(sy) + 0.5),
				},
			)
			ray_dir *= camera_rotation

			pixel_color := rl.BLACK
			reflection_weight: f32 = 1
			first_bounce_distance: f32 = -1
			for bounce in 0 ..< MAX_REFLECTION_BOUNCES {
				go, isc := cast_ray(ray_origin, ray_dir, -1)
				if isc.dist < 0 {
					pixel_color = add_color_scaled(pixel_color, background, reflection_weight)
					break
				}
				if bounce == 0 {
					first_bounce_distance = isc.dist
				}

				mat := material_of(go)
				diffuse, specular := shade_pixel(isc, mat)
				pixel_color = add_color_scaled(pixel_color, specular, reflection_weight)
				reflectivity := m.max(0, m.min(1, mat.reflectivity))
				is_last_bounce := bounce == MAX_REFLECTION_BOUNCES - 1
				if reflectivity == 0 || is_last_bounce {
					pixel_color = add_color_scaled(pixel_color, diffuse, reflection_weight)
					break
				}

				pixel_color = add_color_scaled(
					pixel_color,
					diffuse,
					reflection_weight * (1 - reflectivity),
				)
				reflection_weight *= reflectivity
				ray_origin += ray_dir * isc.dist + REFLECTION_RAY_BIAS * isc.normal
				ray_dir -= 2 * l.dot(ray_dir, isc.normal) * isc.normal
			}
			if first_bounce_distance >= 0 {
				pixel_color = fog(first_bounce_distance, pixel_color, background)
			}
			pixels[sy * width + sx] = pixel_color
		}
	}
}
// TODO: Move ambient to lights
// TODO: Triangle intersections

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
	rl.UnloadTexture(g_screen_tex)
	free(g)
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
	screen_plane := get_screen_plane(f32(RENDER_WIDTH) / f32(RENDER_HEIGHT), FIELD_OF_VIEW_DEGREES)
	mem.zero_slice(g_screen_data[:])
	draw_cast_rays(g_screen_data[:], screen_plane, RENDER_WIDTH, RENDER_HEIGHT, BACKGROUND_COLOR)
	g_screen_tex = rl.LoadTextureFromImage(g_screen_img)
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
