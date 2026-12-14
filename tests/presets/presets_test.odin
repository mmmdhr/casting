package presets_test

// these tests live outside source/ on purpose. core:testing pulls
// core:os, and core:os panics at compile time on js/wasm. the web
// build compiles source/ only.

import game "../../source"
import m "core:math"
import "core:strings"
import "core:testing"
import rl "vendor:raylib"

// decode one preset file. the caller frees the scene.
decode_preset :: proc(t: ^testing.T, path: string) -> (scene: game.Scene_Data, ok: bool) {
	data, loaded := game.read_entire_file(path)
	testing.expectf(t, loaded, "preset file must read: %s", path)
	if !loaded {
		return {}, false
	}
	defer delete(data)

	decoded, message, decoded_ok := game.scene_file_decode(data)
	testing.expectf(t, decoded_ok, "preset file must decode: %s (%s)", path, message)
	return decoded, decoded_ok
}

check_default_settings :: proc(t: ^testing.T, settings: game.Render_Settings) {
	testing.expect(t, settings.background_mode == .SKYBOX, "preset settings must keep skybox mode")
	testing.expect(t, settings.render_width == 400 && settings.render_height == 400, "preset settings must keep the default size")
	testing.expect(t, settings.camera_origin == rl.Vector3{10, -0.1, 0}, "preset settings must keep the default camera origin")
	testing.expect(t, settings.camera_rotation_degrees == 90, "preset settings must keep the default yaw")
	testing.expect(t, settings.field_of_view_degrees == 60, "preset settings must keep the default fov")
}

check_ocean_file :: proc(t: ^testing.T) {
	scene, ok := decode_preset(t, "assets/scenes/ocean.bin")
	if !ok {
		return
	}
	defer game.scene_data_free(&scene)

	check_default_settings(t, scene.settings)
	testing.expect(t, scene.triangle_count == 1, "ocean.bin must hold one triangle")
	testing.expect(t, scene.sphere_count == 3, "ocean.bin must hold three spheres")
	testing.expect(t, scene.cone_count == 1, "ocean.bin must hold one cone")
	testing.expect(t, scene.cube_count == 1, "ocean.bin must hold one cube")
	testing.expect(t, scene.mesh_count == 0, "ocean.bin must hold no mesh")
	testing.expect(t, scene.surface_count == 1, "ocean.bin must hold one surface")
	testing.expect(t, scene.light_count == 1, "ocean.bin must hold one light")

	sphere0 := scene.spheres[0]
	testing.expect(t, sphere0.x == 0 && sphere0.y == 0 && sphere0.z == -0.16, "ocean sphere 0 must keep its position")
	testing.expect(t, sphere0.radius == 1, "ocean sphere 0 must keep its radius")
	testing.expect(t, sphere0.rotation == rl.Vector3{8, -16, -10}, "ocean sphere 0 must keep its rotation")
	testing.expect(t, sphere0.mat.phong_exp == 1000 && sphere0.mat.reflectivity == 0.03, "ocean sphere 0 must keep its material")

	want_texture_paths := [3]string{"assets/billiards_ball.png", "assets/smile.png", "assets/ball.png"}
	for i in 0 ..< scene.sphere_count {
		shader, shader_ok := scene.spheres[i].mat.shader.(game.Texture_Shader)
		testing.expectf(t, shader_ok, "ocean sphere %d must be a texture shader", i)
		testing.expect(t, shader.path == want_texture_paths[i], "ocean sphere textures must keep their paths")
		testing.expect(t, len(shader.data) > 0, "ocean sphere textures must load pixels")
	}

	surface_shader, surface_ok := scene.surfaces[0].mat.shader.(game.Texture_Shader)
	testing.expect(t, surface_ok, "ocean surface must be a texture shader")
	testing.expect(t, surface_shader.path == "assets/water.png", "ocean surface must keep the water path")
	testing.expect(t, surface_shader.normal_path == "assets/water_normal.png", "ocean surface must keep the normal path")

	sun, sun_ok := scene.lights[0].(game.DirectionalLight)
	testing.expect(t, sun_ok, "ocean light must be directional")
	testing.expect(t, sun.rotation == rl.Vector3{0, 46, 145}, "ocean light rotation must keep its default")
	testing.expect(t, sun.col == rl.WHITE && sun.intensity == 0.6, "ocean light must keep its default")
}

check_tea_party_file :: proc(t: ^testing.T) {
	scene, ok := decode_preset(t, "assets/scenes/teaparty.bin")
	if !ok {
		return
	}
	defer game.scene_data_free(&scene)

	check_default_settings(t, scene.settings)
	testing.expect(t, scene.mesh_count == 1, "teaparty.bin must hold the teapot mesh")
	testing.expect(t, scene.sphere_count == 8, "teaparty.bin must hold eight spheres")
	testing.expect(t, scene.triangle_count == 0, "teaparty.bin must hold no triangle")
	testing.expect(t, scene.cone_count == 0, "teaparty.bin must hold no cone")
	testing.expect(t, scene.cube_count == 0, "teaparty.bin must hold no cube")
	testing.expect(t, scene.surface_count == 0, "teaparty.bin must hold no surface")
	testing.expect(t, scene.light_count == 3, "teaparty.bin must hold three lights")

	if scene.mesh_count == 1 {
		mesh := scene.meshes[0]
		testing.expect(t, mesh.source_path == "assets/utah_teapot.obj", "teapot must reference the obj asset path")
		testing.expect(t, len(mesh.faces) == 3552, "teapot must hold all obj faces")
		testing.expect(t, len(mesh.verts) == 1857, "teapot must hold all obj verts")
		testing.expect(t, mesh.scale == rl.Vector3{0.6, 0.6, 0.6}, "teapot must keep its scale")
		testing.expect(t, mesh.rotation == rl.Vector3{0, 0, 90}, "teapot must keep its profile rotation")
		teapot_shader, shader_ok := mesh.mat.shader.(game.Plain_Color_Shader)
		testing.expect(t, shader_ok && teapot_shader.color == rl.RED, "teapot must be plain red")
	}

	for i in 0 ..< scene.sphere_count {
		sphere := scene.spheres[i]
		ring_radius := m.sqrt(sphere.x * sphere.x + sphere.y * sphere.y)
		testing.expectf(t, m.abs(ring_radius - 3.2) < 1e-4, "sphere %d must sit on the ring", i)
		testing.expect(t, sphere.z == 0.9, "ring spheres must sit at the teapot height")
		testing.expect(t, sphere.radius == 0.35, "ring spheres must keep their radius")
		testing.expect(t, sphere.mat.phong_exp == 100 && sphere.mat.reflectivity == 0, "ring spheres must keep their material values")
		sphere_shader, shader_ok := sphere.mat.shader.(game.Texture_Shader)
		testing.expectf(t, shader_ok, "sphere %d must be a texture shader", i)
		testing.expect(t, sphere_shader.path == "assets/smile.png", "ring spheres must use the smile texture")
		testing.expect(t, len(sphere_shader.data) > 0, "ring sphere textures must load pixels")
	}

	want_cols := [3]rl.Color{rl.BLUE, rl.RED, rl.GREEN}
	want_positions := [3]rl.Vector3{{4, -5, 3}, {4, 5, 3}, {-5, 0, 4}}
	for i in 0 ..< scene.light_count {
		point, point_ok := scene.lights[i].(game.PointLight)
		testing.expectf(t, point_ok, "tea party light %d must be a point light", i)
		testing.expect(t, point.col == want_cols[i], "tea party lights must be blue, red, green")
		testing.expect(t, point.x == want_positions[i].x && point.y == want_positions[i].y && point.z == want_positions[i].z, "tea party point lights must keep their positions")
		testing.expect(t, point.intensity == 20, "tea party point lights must keep the point default intensity")
	}
}

check_empty_file :: proc(t: ^testing.T) {
	scene, ok := decode_preset(t, "assets/scenes/empty.bin")
	if !ok {
		return
	}
	defer game.scene_data_free(&scene)

	check_default_settings(t, scene.settings)
	testing.expect(t, scene.triangle_count == 0, "empty.bin must hold no triangle")
	testing.expect(t, scene.sphere_count == 0, "empty.bin must hold no sphere")
	testing.expect(t, scene.cone_count == 0, "empty.bin must hold no cone")
	testing.expect(t, scene.cube_count == 0, "empty.bin must hold no cube")
	testing.expect(t, scene.mesh_count == 0, "empty.bin must hold no mesh")
	testing.expect(t, scene.surface_count == 0, "empty.bin must hold no surface")
	testing.expect(t, scene.light_count == 1, "empty.bin must keep the default light")

	_, sun_ok := scene.lights[0].(game.DirectionalLight)
	testing.expect(t, sun_ok, "empty light must be the default directional")
}

check_live_apply_ocean :: proc(t: ^testing.T) {
	testing.expect(t, game.scene_file_load_path("assets/scenes/ocean.bin"), "ocean.bin must queue")
	testing.expect(t, game.scene_file_apply_pending(), "the queued ocean scene must apply")

	testing.expect(t, game.sphere_count == 3, "live ocean must hold three spheres")
	testing.expect(t, game.mesh_count == 0, "live ocean must hold no mesh")
	testing.expect(t, game.light_count == 1, "live ocean must hold one light")
	sphere0 := game.spheres[0]
	testing.expect(t, sphere0.x == 0 && sphere0.y == 0 && sphere0.z == -0.16, "live ocean sphere 0 must keep its position")
	testing.expect(t, sphere0.radius == 1, "live ocean sphere 0 must keep its radius")
	shader, shader_ok := sphere0.mat.shader.(game.Texture_Shader)
	testing.expect(t, shader_ok && shader.path == "assets/billiards_ball.png", "live ocean sphere 0 must keep its texture path")
	testing.expect(t, game.render_settings.camera_origin == rl.Vector3{10, -0.1, 0}, "live ocean must keep the default camera")

	game.compile_scene()
	object, hit := game.cast_ray(game.render_settings.camera_origin, rl.Vector3{-1, 0, 0}, -1)
	testing.expect(t, object != nil && hit.dist > 0, "live ocean must hit from the default camera")
}

check_bad_teapot_bytes :: proc(t: ^testing.T) {
	spheres_before := game.sphere_count

	data, loaded := game.read_entire_file("assets/scenes/teaparty.bin")
	testing.expect(t, loaded, "teaparty.bin must read for the bad path patch")
	if !loaded {
		return
	}
	defer delete(data)

	offset := strings.index(string(data), "assets/utah_teapot.obj")
	testing.expect(t, offset >= 0, "teaparty.bin must store the obj path")
	if offset < 0 {
		return
	}
	bad_path := "assets/nope_teapot.obj"
	for i in 0 ..< len(bad_path) {
		data[offset + i] = bad_path[i]
	}

	decoded, message, decoded_ok := game.scene_file_decode(data)
	testing.expect(t, !decoded_ok, "a missing teapot obj must fail the decode")
	testing.expect(t, strings.contains(message, "could not load obj file"), "the decode error must name the obj load")
	testing.expect(t, game.sphere_count == spheres_before, "a failed decode must not touch the live scene")
	_ = decoded
}

// free the owned parts of the live scene after the apply phase.
free_live_scene :: proc() {
	for i in 0 ..< game.sphere_count {
		game.material_unbind_texture(&game.spheres[i].mat)
	}
	for i in 0 ..< game.surface_count {
		game.material_unbind_texture(&game.surfaces[i].mat)
	}
	for i in 0 ..< game.mesh_count {
		game.material_unbind_texture(&game.meshes[i].mat)
		game.mesh_free_data(&game.meshes[i])
	}
	game.sphere_count = 0
	game.surface_count = 0
	game.mesh_count = 0
	game.light_count = 0
}

// one test on purpose. the runner uses threads, and every check here
// changes the same global scene. run them one after another instead.
@(test)
test_scene_presets :: proc(t: ^testing.T) {
	defer game.clear_scene_log()
	defer free_live_scene()

	check_ocean_file(t)
	check_tea_party_file(t)
	check_empty_file(t)
	check_live_apply_ocean(t)
	check_bad_teapot_bytes(t)
}
