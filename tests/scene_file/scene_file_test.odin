package scene_file_test

// these tests live outside source/ on purpose. core:testing pulls
// core:os, and core:os panics at compile time on js/wasm. the web
// build compiles source/ only.

import game "../../source"
import "core:os"
import "core:strings"
import "core:testing"
import rl "vendor:raylib"

// one test on purpose. the runner uses threads, and the round trip
// changes the same global scene. run the phases in order.
@(test)
test_scene_file :: proc(t: ^testing.T) {
	defer game.clear_scene_log()

	saved_settings := game.render_settings
	saved_spheres := game.spheres
	saved_sphere_count := game.sphere_count
	saved_cubes := game.cubes
	saved_cube_count := game.cube_count
	saved_cones := game.cones
	saved_cone_count := game.cone_count
	saved_triangles := game.triangles
	saved_triangle_count := game.triangle_count
	saved_surfaces := game.surfaces
	saved_surface_count := game.surface_count
	saved_meshes := game.meshes
	saved_mesh_count := game.mesh_count
	saved_lights := game.lights
	saved_light_count := game.light_count

	defer {
		for &sphere in game.spheres[:game.sphere_count] {
			game.material_unbind_texture(&sphere.mat)
		}
		for &cube in game.cubes[:game.cube_count] {
			game.material_unbind_texture(&cube.mat)
		}
		for &cone in game.cones[:game.cone_count] {
			game.material_unbind_texture(&cone.mat)
		}
		for &triangle in game.triangles[:game.triangle_count] {
			game.material_unbind_texture(&triangle.mat)
		}
		for &surface in game.surfaces[:game.surface_count] {
			game.material_unbind_texture(&surface.mat)
		}
		for &mesh in game.meshes[:game.mesh_count] {
			game.material_unbind_texture(&mesh.mat)
			game.mesh_free_data(&mesh)
		}
		game.render_settings = saved_settings
		game.spheres = saved_spheres
		game.sphere_count = saved_sphere_count
		game.cubes = saved_cubes
		game.cube_count = saved_cube_count
		game.cones = saved_cones
		game.cone_count = saved_cone_count
		game.triangles = saved_triangles
		game.triangle_count = saved_triangle_count
		game.surfaces = saved_surfaces
		game.surface_count = saved_surface_count
		game.meshes = saved_meshes
		game.mesh_count = saved_mesh_count
		game.lights = saved_lights
		game.light_count = saved_light_count
	}

	mesh_path := "scene_file_test_mesh.obj"
	defer os.remove(mesh_path)
	obj_text := "v -1 -1 0\nv 1 -1 0\nv 1 1 0\nv -1 1 0\nf 1 2 3 4\n"
	testing.expect(t, game.write_entire_file(mesh_path, transmute([]u8)obj_text), "the temp obj file must write")

	build_test_scene(t, mesh_path)

	data, encode_message, encoded := game.scene_file_encode()
	testing.expectf(t, encoded, "the scene must encode: %s", encode_message)
	defer delete(data)

	testing.expect(t, len(data) > 11, "the file must hold more than the header")
	testing.expect(t, string(data[:7]) == "CASTING", "the header must hold the magic")
	testing.expect(t, data[7] == 1 && data[8] == 0 && data[9] == 0 && data[10] == 0, "the header must hold version 1")

	// change the live scene. the decode and the apply must bring
	// the saved values back.
	game.spheres[0].radius = 99
	game.light_count = 0
	game.render_settings.fog_density = 99

	decoded, decode_message, decoded_ok := game.scene_file_decode(data)
	testing.expectf(t, decoded_ok, "the scene must decode: %s", decode_message)
	if decoded_ok {
		check_decoded_scene(t, &decoded, mesh_path)
		game.scene_file_apply(decoded)
		check_live_scene(t, mesh_path)
	}

	check_bad_files(t, data, mesh_path)
	check_built_scene(t)
}

// a scene built in code, never live, must encode to a buffer and
// to a file, then load back through the buffer entry point.
check_built_scene :: proc(t: ^testing.T) {
	built: game.Scene_Data
	built.settings = game.render_settings
	built.settings.fog_density = 0.09
	built.settings.render_width = 111
	built.spheres[0] = {
		{7, 8, 9},
		{
			phong_exp = 88,
			reflectivity = 0.4,
			shader = game.Texture_Shader{
				path = strings.clone("assets/ball.png"),
				uv_scale = {4, 5},
				filter = .BILINEAR,
			},
		},
		3.5,
		{1, 1, 1},
		.ORTHOGRAPHIC,
		{},
	}
	built.sphere_count = 1
	built.lights[0] = game.PointLight{{1, 1, 1}, {255, 255, 255, 255}, 7}
	built.light_count = 1
	defer {
		game.scene_data_free(&built)
	}

	data, encode_message, encoded := game.scene_file_encode_scene(built)
	testing.expectf(t, encoded, "the built scene must encode: %s", encode_message)
	defer delete(data)

	decoded, decode_message, decoded_ok := game.scene_file_decode(data)
	testing.expectf(t, decoded_ok, "the built scene must decode: %s", decode_message)
	if decoded_ok {
		testing.expect(t, decoded.sphere_count == 1, "decoded built sphere count must match")
		testing.expect(t, decoded.spheres[0].radius == 3.5, "decoded built radius must match")
		testing.expect(t, decoded.settings.fog_density == 0.09, "decoded built fog must match")
		testing.expect(t, decoded.settings.render_width == 111, "decoded built width must match")
		shader, is_texture := decoded.spheres[0].mat.shader.(game.Texture_Shader)
		testing.expect(t, is_texture && shader.path == "assets/ball.png", "decoded built texture path must match")
		testing.expect(t, is_texture && len(shader.data) > 0, "decoded built texture must hold pixels")
		game.scene_data_free(&decoded)
	}

	preset_path := "scene_file_preset_test.bin"
	defer os.remove(preset_path)
	testing.expect(t, game.scene_file_save_scene(built, preset_path), "the built scene must save to a file")

	file_data, read_ok := game.read_entire_file(preset_path)
	testing.expect(t, read_ok, "the saved file must read back")
	defer delete(file_data)

	load_message, loaded := game.scene_file_load_data(file_data)
	testing.expectf(t, loaded, "the saved bytes must load: %s", load_message)
	testing.expect(t, game.scene_file_apply_pending(), "the queued built scene must apply")
	testing.expect(t, game.sphere_count == 1, "live built sphere count must match")
	testing.expect(t, game.spheres[0].radius == 3.5, "live built radius must match")
	testing.expect(t, game.render_settings.fog_density == 0.09, "live built fog must match")
	testing.expect(t, game.light_count == 1, "live built light count must match")
}

build_test_scene :: proc(t: ^testing.T, mesh_path: string) {
	game.spheres = {}
	game.spheres[0] = {
		{1, 2, 3},
		{
			phong_exp = 11,
			reflectivity = 0.25,
			shader = game.Plain_Color_Shader{color = {10, 20, 30, 40}},
		},
		1.5,
		{10, 20, 30},
		.EQUIRECTANGULAR,
		{},
	}
	game.spheres[1] = {
		{-1, -2, -3},
		{
			phong_exp = 22,
			reflectivity = 0.5,
			shader = game.Checkerboard_Shader{
				col1 = {200, 100, 50, 255},
				col2 = {5, 15, 25, 128},
				size = 7,
				uv_offset = {0.25, -0.5},
				projection = .ORTHOGRAPHIC,
				uv_scale = {2, 3},
			},
		},
		2.5,
		{-5, 15, -25},
		.ORTHOGRAPHIC,
		{},
	}
	game.sphere_count = 2

	game.cubes = {}
	game.cubes[0] = {
		{4, 5, 6},
		{
			phong_exp = 33,
			reflectivity = 0.75,
			shader = game.Texture_Shader{
				path = strings.clone("assets/ball.png"),
				normal_path = strings.clone("assets/water_normal.png"),
				uv_scale = {2, 3},
				filter = .BILINEAR,
				normal_strength = 0.6,
			},
		},
		{1, 2, 3},
		{7, 8, 9},
		{},
	}
	game.cube_count = 1

	game.cones = {}
	game.cones[0] = {
		{-4, -5, -6},
		{
			phong_exp = 44,
			reflectivity = 0,
			shader = game.Checkerboard_Shader{
				col1 = {255, 165, 0, 255},
				col2 = {165, 42, 42, 255},
				size = 6,
				uv_offset = {0.1, 0.2},
				projection = .EQUIRECTANGULAR,
				uv_scale = {1, 1},
			},
		},
		0.7,
		1.5,
		{1, 2, 3},
		{},
	}
	game.cone_count = 1

	game.triangles = {}
	game.triangles[0] = {
		pos = {{0, 0, 0}, {1, 0, 0}, {0, 1, 1}},
		mat = {
			phong_exp = 55,
			reflectivity = 0.1,
			shader = game.Plain_Color_Shader{color = {255, 0, 0, 255}},
		},
	}
	game.triangle_count = 1

	game.surfaces = {}
	game.surfaces[0] = {
		{0, 0, -1},
		{
			phong_exp = 66,
			reflectivity = 0.35,
			shader = game.Plain_Color_Shader{color = {128, 128, 128, 255}},
		},
		{0, 0, 1},
		{},
		{},
	}
	game.surface_count = 1

	game.meshes = {}
	mesh := &game.meshes[0]
	mesh.x, mesh.y, mesh.z = 9, 10, 11
	mesh.mat = {
		phong_exp = 77,
		reflectivity = 0.2,
		shader = game.Plain_Color_Shader{color = {160, 32, 160, 255}},
	}
	mesh.rotation = {3, 2, 1}
	mesh.scale = {2, 2, 2}
	mesh.source_path = strings.clone(mesh_path)
	game.mesh_count = 1

	game.lights = {}
	game.lights[0] = game.PointLight{{2, -2, 4}, {255, 128, 64, 255}, 20}
	game.lights[1] = game.DirectionalLight{{30, -60, 120}, {10, 20, 30, 255}, 0.6}
	game.light_count = 2

	game.render_settings = {
		background_mode = .PLAIN_COLOR,
		background_color = {12, 34, 56, 200},
		render_width = 320,
		render_height = 240,
		camera_origin = {1, 2, 3},
		camera_rotation_degrees = 80,
		camera_pitch_degrees = -10,
		field_of_view_degrees = 55,
		fog_density = 0.05,
		ambient_light_scale = 1.25,
		specular_light_cap = 12,
		specular_intensity_scale = 0.7,
		shadow_ray_bias = 0.00002,
		reflection_ray_bias = 0.0002,
		max_reflection_bounces = 5,
		screen_tile_size = 32,
		primary_culling = false,
		progressive_render = false,
	}

	testing.expect(t, game.sphere_count == 2, "the test scene must hold two spheres")
}

check_checker :: proc(t: ^testing.T, mat: game.Material, label: string) {
	testing.expect(t, mat.phong_exp != 0, label)
	shader, is_checker := mat.shader.(game.Checkerboard_Shader)
	testing.expect(t, is_checker, "the shader must be a checkerboard")
	if is_checker {
		testing.expect(t, shader.uv_offset.x != 0 && shader.uv_scale.y != 0, "the checker uv fields must survive")
	}
}

check_decoded_scene :: proc(t: ^testing.T, scene: ^game.Scene_Data, mesh_path: string) {
	testing.expect(t, scene.sphere_count == 2 && scene.cube_count == 1 && scene.cone_count == 1, "decoded counts must match")
	testing.expect(t, scene.triangle_count == 1 && scene.surface_count == 1 && scene.mesh_count == 1, "decoded counts must match")
	testing.expect(t, scene.light_count == 2, "decoded light count must match")

	testing.expect(t, scene.spheres[0].radius == 1.5, "decoded sphere radius must match")
	testing.expect(t, scene.spheres[0].uv_projection == .EQUIRECTANGULAR, "decoded sphere projection must match")
	check_checker(t, scene.spheres[1].mat, "decoded sphere checker")

	cube_shader, cube_is_texture := scene.cubes[0].mat.shader.(game.Texture_Shader)
	testing.expect(t, cube_is_texture, "the decoded cube shader must be a texture")
	if cube_is_texture {
		testing.expect(t, cube_shader.path == "assets/ball.png", "decoded texture path must match")
		testing.expect(t, cube_shader.normal_path == "assets/water_normal.png", "decoded normal path must match")
		testing.expect(t, cube_shader.uv_scale == rl.Vector2{2, 3}, "decoded texture uv scale must match")
		testing.expect(t, cube_shader.filter == .BILINEAR, "decoded texture filter must match")
		testing.expect(t, cube_shader.normal_strength == 0.6, "decoded normal strength must match")
		testing.expect(t, len(cube_shader.data) > 0, "the decoded texture must hold pixels again")
		testing.expect(t, len(cube_shader.normal_data) > 0, "the decoded normal map must hold pixels again")
	}

	testing.expect(t, scene.meshes[0].source_path == mesh_path, "decoded mesh path must match")
	testing.expect(t, len(scene.meshes[0].verts) == 4, "decoded mesh must reload its verts")
	testing.expect(t, len(scene.meshes[0].faces) == 2, "decoded mesh must reload its faces")
	testing.expect(t, scene.meshes[0].scale == rl.Vector3{2, 2, 2}, "decoded mesh scale must match")

	point, point_ok := scene.lights[0].(game.PointLight)
	testing.expect(t, point_ok && point.intensity == 20, "decoded point light must match")
	directional, dir_ok := scene.lights[1].(game.DirectionalLight)
	testing.expect(t, dir_ok && directional.intensity == 0.6, "decoded directional light must match")

	settings := scene.settings
	testing.expect(t, settings.background_mode == .PLAIN_COLOR, "decoded background mode must match")
	testing.expect(t, settings.background_color == rl.Color{12, 34, 56, 200}, "decoded background color must match")
	testing.expect(t, settings.render_width == 320 && settings.render_height == 240, "decoded render size must match")
	testing.expect(t, settings.camera_origin == rl.Vector3{1, 2, 3}, "decoded camera origin must match")
	testing.expect(t, settings.fog_density == 0.05 && settings.max_reflection_bounces == 5, "decoded settings must match")
	testing.expect(t, !settings.primary_culling && !settings.progressive_render, "decoded toggles must match")
}

check_live_scene :: proc(t: ^testing.T, mesh_path: string) {
	testing.expect(t, game.sphere_count == 2, "live sphere count must match")
	testing.expect(t, game.spheres[0].radius == 1.5, "live sphere radius must match after apply")
	testing.expect(t, game.spheres[0].x == 1 && game.spheres[1].y == -2, "live sphere positions must match")
	testing.expect(t, game.cube_count == 1 && game.cone_count == 1, "live counts must match")
	testing.expect(t, game.triangle_count == 1 && game.surface_count == 1, "live counts must match")
	testing.expect(t, game.mesh_count == 1, "live mesh count must match")
	testing.expect(t, game.meshes[0].source_path == mesh_path, "live mesh path must match")
	testing.expect(t, len(game.meshes[0].faces) == 2, "live mesh must hold the reloaded faces")
	testing.expect(t, game.light_count == 2, "live light count must match")
	testing.expect(t, game.render_settings.fog_density == 0.05, "live fog must match after apply")
	testing.expect(t, game.render_settings.render_width == 320, "live render width must match after apply")
	testing.expect(
		t,
		game.inspector_has_selection && game.inspector_selected_kind == .SPHERE && game.inspector_selected_index == 0,
		"the first object must be selected after apply",
	)
}

check_bad_files :: proc(t: ^testing.T, data: []byte, mesh_path: string) {
	radius_before := game.spheres[0].radius

	truncated, truncated_message, truncated_ok := game.scene_file_decode(data[:len(data) - 3])
	testing.expect(t, !truncated_ok, "a truncated file must not decode")
	testing.expect(t, strings.contains(truncated_message, "truncated"), "the truncated message must say so")
	game.scene_data_free(&truncated)

	bad_magic := make([]byte, len(data))
	copy(bad_magic, data)
	defer delete(bad_magic)
	bad_magic[0] = 'X'
	_, _, magic_ok := game.scene_file_decode(bad_magic)
	testing.expect(t, !magic_ok, "a foreign file must not decode")

	future := make([]byte, len(data))
	copy(future, data)
	defer delete(future)
	future[7] = 99
	_, future_message, future_ok := game.scene_file_decode(future)
	testing.expect(t, !future_ok, "a future version must not decode")
	testing.expect(t, strings.contains(future_message, "version"), "the future message must name the version")

	trailing := make([]byte, len(data) + 1)
	copy(trailing, data)
	defer delete(trailing)
	trailing[len(data)] = 7
	_, _, trailing_ok := game.scene_file_decode(trailing)
	testing.expect(t, !trailing_ok, "trailing bytes must not decode")

	// a mesh path that does not exist fails the whole decode.
	delete(game.meshes[0].source_path)
	game.meshes[0].source_path = strings.clone("no_such_mesh_file.obj")
	missing_data, _, missing_encoded := game.scene_file_encode()
	testing.expect(t, missing_encoded, "the scene must still encode")
	defer delete(missing_data)
	_, missing_message, missing_ok := game.scene_file_decode(missing_data)
	testing.expect(t, !missing_ok, "a missing mesh file must not decode")
	testing.expect(t, strings.contains(missing_message, "obj"), "the missing message must name the obj file")
	delete(game.meshes[0].source_path)
	game.meshes[0].source_path = strings.clone(mesh_path)

	testing.expect(t, game.spheres[0].radius == radius_before, "the live scene must not change on bad files")
	testing.expect(t, game.sphere_count == 2 && game.mesh_count == 1, "the live counts must not change on bad files")
}
