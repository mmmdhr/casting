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

import "core:mem"
// import "core:fmt"
import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

Game_Memory :: struct {
	run: bool,
}

Ray :: struct {
	origin, dir: rl.Vector3,
}

Material :: struct {
	albedo, ambient: rl.Color,
	phong_exp:       f32,
}

SkeletonObject :: {}

Sphere :: struct {
	using _: rl.Vector4,
	mat:     Material,
}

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

RENDER_WIDTH :: 200
RENDER_HEIGHT :: 200

spheres := [?]Sphere {
	{{0, 0, 0, 1}, {rl.WHITE, rl.WHITE, 100}},
	{{0, 2.5, 0, 1}, {rl.BLUE, rl.WHITE, 100}},
	{{0, 5, 0, 1}, {rl.RED, rl.WHITE, 100}},
}

lights := [?]rl.Vector4{{2.0, -1, 150000, 10000000000}}

// returns the upper-left corner of the XZ-screen plane
// w stores aspect ratio
get_screen_plane :: proc(ar: f32, fov_deg: f32) -> rl.Vector4 {
	HALF_SCREEN_WIDTH :: 0.5
	theta := fov_deg / 2
	adjacent_leg := HALF_SCREEN_WIDTH / m.tan(m.to_radians(theta))
	return rl.Vector4{-HALF_SCREEN_WIDTH, adjacent_leg, (1 / ar) / 2, ar}
}

fog :: proc(x: f32, color, fog_color: rl.Color) -> (res: rl.Color) {
	DENSITY :: 0.2
	f := m.pow(m.E, -m.pow((x * DENSITY), 2))
	res.r = u8(m.lerp(f32(fog_color.r), f32(color.r), f))
	res.g = u8(m.lerp(f32(fog_color.g), f32(color.g), f))
	res.b = u8(m.lerp(f32(fog_color.b), f32(color.b), f))
	res.a = 255
	return
}

// TODO: write a polymorphic ray-trace function with ok-based check contract
// TODO: reflective surfaces
// TODO: textures on spheres

shade_pixel :: proc(ray: Ray, intersection: rl.Vector4, mat: Material) -> rl.Color {
	AMBIENT_LIGHT_INTENSITY :: 0.3
	// Ambient shading
	diffuse, specular: f32
	diffuse += AMBIENT_LIGHT_INTENSITY
	for light in lights {
		col_vec := (ray.origin + ray.dir * intersection.w)
		to_cam_vec := (ray.origin - ray.dir * intersection.w)
		to_light_vec := light.xyz - col_vec
		in_shadow := false
		for sphere in spheres {
			if i := ray_intersects_sphere(
				sphere,
				Ray {
					origin = 0.001 * l.normalize(to_light_vec) + col_vec,
					dir = l.normalize(to_light_vec),
				},
			); i.w > 0 && i.w < l.length(to_light_vec) {
				in_shadow = true
			}
		}
		middle_vec_n := l.normalize(l.normalize(to_light_vec) + l.normalize(to_cam_vec))
		specular +=
			m.min(light.w, 30) *
			0.1 *
			m.pow(m.max(0, l.dot(intersection.xyz, middle_vec_n)), mat.phong_exp)
		if !in_shadow {
			distance := 1 / (m.pow(l.length(to_light_vec), 2) + 2)
			diffuse +=
				light.w * distance * m.max(0, l.dot(intersection.xyz, l.normalize(to_light_vec)))
		}

	}
	return {
		u8(m.min(255, diffuse * f32(mat.albedo.r) + specular * f32(mat.ambient.r))),
		u8(m.min(255, diffuse * f32(mat.albedo.g) + specular * f32(mat.ambient.g))),
		u8(m.min(255, diffuse * f32(mat.albedo.b) + specular * f32(mat.ambient.b))),
		255,
	}

}

// returns normal as xyz and distance as w if ray intersects sphere and {0,0,0,-1} otherwise
ray_intersects_sphere :: proc(sphere: rl.Vector4, ray: Ray) -> rl.Vector4 {
	k := ray.origin - sphere.xyz
	A: f32 = 1.0
	B: f32 = l.dot(2 * ray.dir, k)
	C: f32 = m.pow(l.length(k), 2) - m.pow(sphere.w, 2)

	distance: f32 = -1
	normal: rl.Vector3
	if D := m.pow(B, 2) - 4 * A * C; D >= 0 {
		distance = (-B - m.sqrt(D)) / 2
		normal = l.normalize((ray.origin + ray.dir * distance) - sphere.xyz)
	}
	return rl.Vector4{normal.x, normal.y, normal.z, distance}
}

ray_intersects_floor :: proc(ray: Ray) -> rl.Vector4 {
	FLOOR_POS :: rl.Vector3{0, 0, -1}
	distance: f32 = -1
	normal := rl.Vector3{0, 0, 1}
	if t := -l.dot(normal, ray.origin - FLOOR_POS) / l.dot(normal, ray.dir); t > 0 {
		distance = t
	}
	return rl.Vector4{normal.x, normal.y, normal.z, distance}
}

draw_cast_rays :: proc(pixels: []rl.Color, screen_plane: rl.Vector4, width, height: int) {
	// "real-world" steps
	step_x := 1.0 / f32(width)
	step_z := 2 * screen_plane.z / f32(height)
	for sy in 0 ..< height {
		for sx in 0 ..< width {
			wx, wz := sx, sy
			ray := Ray {
				origin = {3, -4, 0},
				dir    = l.normalize(
					rl.Vector3 {
						screen_plane.x + step_x * (f32(wx) - 0.5),
						screen_plane.y,
						screen_plane.z - step_z * (f32(wz) + 0.5),
					},
				),
			}
			ray.dir *= l.matrix3_rotate(f32(m.to_radians(-25.0)), rl.Vector3{0, 0, 1})
			// consider object ordering
			surface: rl.Vector4 = {0, 0, 0, -1}
			mat: Material = {}
			if i := ray_intersects_floor(ray); i.w > 0 {
				if surface.w == -1 || i.w <= surface.w {
					surface = i
					floor_tile_color := rl.BLACK
					floor_intersection := ray.origin + ray.dir * surface.w
					if (uint(m.floor(floor_intersection.x)) ~
							   uint(m.floor(floor_intersection.y))) &
						   2 ==
					   0 {
						floor_tile_color = rl.WHITE
					}
					mat = {floor_tile_color, rl.WHITE, 100}
				}
			}

			for sphere, ix in spheres {
				if i := ray_intersects_sphere(sphere, ray); i.w > 0 {
					if surface.w == -1 || i.w <= surface.w {
						mat = spheres[ix].mat
						surface = i
					}
				}
			}
			if surface.w == -1 {continue}
			pixels[sy * width + sx] = fog(surface.w, shade_pixel(ray, surface, mat), rl.SKYBLUE)
		}
	}
}
// TODO: Move ambient to lights
// TODO: Reflective surfaces
// TODO: Triangle intersections

draw :: proc() {
	SCLFN :: m.min // min = fit, max = scale
	wsz := [2]i32{rl.GetRenderWidth(), rl.GetRenderHeight()}
	prop := f32(SCLFN(wsz.x, wsz.y)) / SCLFN(RENDER_WIDTH, RENDER_HEIGHT) // window size divided by render size

	rl.BeginDrawing()
	rl.ClearBackground(rl.BLACK)
	rl.DrawRectangle(0, 0, i32(RENDER_WIDTH * prop), i32(RENDER_HEIGHT * prop), rl.SKYBLUE)
	rl.DrawTextureEx(g_screen_tex, 0, 0, prop, rl.WHITE)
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
	rl.InitWindow(200, 200, "caster")
	rl.SetTargetFPS(0)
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
	sp := get_screen_plane(f32(RENDER_WIDTH) / f32(RENDER_HEIGHT), 50)
	mem.zero_slice(g_screen_data[:])
	draw_cast_rays(g_screen_data[:], sp, RENDER_WIDTH, RENDER_HEIGHT)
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
