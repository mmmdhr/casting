package presets_test

// these tests live outside source/ on purpose. core:testing pulls
// core:os, and core:os panics at compile time on js/wasm. the web
// build compiles source/ only.

import game "../../source"
import m "core:math"
import rl "vendor:raylib"
import "core:testing"

// the ocean fill must stay byte for byte the first scene defaults.
check_ocean_preset :: proc(t: ^testing.T) {
	game.clear_scene_objects()
	game.fill_ocean_scene()

	testing.expect(t, game.triangle_count == 1, "ocean must hold one triangle")
	testing.expect(t, game.sphere_count == 3, "ocean must hold three spheres")
	testing.expect(t, game.cone_count == 1, "ocean must hold one cone")
	testing.expect(t, game.cube_count == 1, "ocean must hold one cube")
	testing.expect(t, game.mesh_count == 0, "ocean must hold no mesh")
	testing.expect(t, game.surface_count == 1, "ocean must hold one surface")
	testing.expect(t, game.light_count == 1, "ocean must hold one light")

	sphere0 := game.spheres[0]
	testing.expect(t, sphere0.x == 0 && sphere0.y == 0 && sphere0.z == -0.16, "ocean sphere 0 must keep its position")
	testing.expect(t, sphere0.radius == 1, "ocean sphere 0 must keep its radius")
	testing.expect(t, sphere0.rotation == rl.Vector3{8, -16, -10}, "ocean sphere 0 must keep its rotation")
	testing.expect(t, sphere0.mat.phong_exp == 1000 && sphere0.mat.reflectivity == 0.03, "ocean sphere 0 must keep its material")
	_, texture_ok := sphere0.mat.shader.(game.Texture_Shader)
	testing.expect(t, texture_ok, "ocean sphere 0 must keep its texture shader")

	sun, sun_ok := game.lights[0].(game.DirectionalLight)
	testing.expect(t, sun_ok, "ocean light must be directional")
	testing.expect(t, sun.rotation == rl.Vector3{0, 46, 145}, "ocean light rotation must keep its default")
	testing.expect(t, sun.col == rl.WHITE && sun.intensity == 0.6, "ocean light must keep its default")
}

check_empty_preset :: proc(t: ^testing.T) {
	game.clear_scene_objects()
	game.fill_empty_scene()

	testing.expect(t, game.triangle_count == 0, "empty must hold no triangle")
	testing.expect(t, game.sphere_count == 0, "empty must hold no sphere")
	testing.expect(t, game.cone_count == 0, "empty must hold no cone")
	testing.expect(t, game.cube_count == 0, "empty must hold no cube")
	testing.expect(t, game.mesh_count == 0, "empty must hold no mesh")
	testing.expect(t, game.surface_count == 0, "empty must hold no surface")
	testing.expect(t, game.light_count == 1, "empty must keep the default light")

	_, sun_ok := game.lights[0].(game.DirectionalLight)
	testing.expect(t, sun_ok, "empty light must be the default directional")

	game.scene_initialized = true
	game.compile_scene()
	object, hit := game.cast_ray(game.render_settings.camera_origin, rl.Vector3{-1, 0, 0}, -1)
	testing.expect(t, object == nil && hit.dist < 0, "an empty scene must miss every ray")
}

check_tea_party_preset :: proc(t: ^testing.T) {
	game.clear_scene_objects()
	game.fill_tea_party_scene()

	testing.expect(t, game.mesh_count == 1, "tea party must hold the teapot mesh")
	testing.expect(t, game.sphere_count == game.TEA_PARTY_SPHERE_COUNT, "tea party must hold the ring spheres")
	testing.expect(t, game.triangle_count == 0, "tea party must hold no triangle")
	testing.expect(t, game.cone_count == 0, "tea party must hold no cone")
	testing.expect(t, game.cube_count == 0, "tea party must hold no cube")
	testing.expect(t, game.surface_count == 0, "tea party must hold no surface")
	testing.expect(t, game.light_count == 3, "tea party must hold three lights")

	if game.mesh_count == 1 {
		testing.expect(t, len(game.meshes[0].faces) == 3552, "teapot must hold all obj faces")
		testing.expect(t, len(game.meshes[0].verts) == 1857, "teapot must hold all obj verts")
		teapot_shader, shader_ok := game.meshes[0].mat.shader.(game.Plain_Color_Shader)
		testing.expect(t, shader_ok && teapot_shader.color == rl.RED, "teapot must be plain red")
	}

	for i in 0 ..< game.sphere_count {
		sphere := game.spheres[i]
		ring_radius := m.sqrt(sphere.x * sphere.x + sphere.y * sphere.y)
		testing.expectf(t, m.abs(ring_radius - game.TEA_PARTY_RING_RADIUS) < 1e-4, "sphere %d must sit on the ring", i)
		testing.expect(t, sphere.z == game.TEA_PARTY_SPHERE_Z, "ring spheres must sit at the teapot height")
		testing.expect(t, sphere.radius == game.TEA_PARTY_SPHERE_RADIUS, "ring spheres must keep their radius")
		sphere_shader, shader_ok := sphere.mat.shader.(game.Plain_Color_Shader)
		testing.expect(t, shader_ok && sphere_shader.color == rl.YELLOW, "ring spheres must be plain yellow")
	}

	want_cols := [3]rl.Color{rl.BLUE, rl.RED, rl.GREEN}
	for i in 0 ..< game.light_count {
		point, point_ok := game.lights[i].(game.PointLight)
		testing.expectf(t, point_ok, "tea party light %d must be a point light", i)
		testing.expect(t, point.col == want_cols[i], "tea party lights must be blue, red, green")
		testing.expect(t, point.intensity == 20, "tea party point lights must keep the point default intensity")
	}

	game.scene_initialized = true
	game.compile_scene()
	object, hit := game.cast_ray(rl.Vector3{10, 0, 0.9}, rl.Vector3{-1, 0, 0}, -1)
	testing.expect(t, object != nil && hit.dist > 0, "a ray at the teapot must hit the tea party scene")
}

check_tea_party_bad_teapot :: proc(t: ^testing.T) {
	game.clear_scene_objects()
	game.fill_tea_party_scene("assets/no_such_teapot.obj")

	testing.expect(t, game.mesh_count == 0, "a bad teapot path must leave no mesh")
	testing.expect(t, game.sphere_count == game.TEA_PARTY_SPHERE_COUNT, "a bad teapot path must keep the spheres")
	testing.expect(t, game.light_count == 3, "a bad teapot path must keep the lights")
}

check_preset_apply_and_inspector_reset :: proc(t: ^testing.T) {
	game.clear_scene_objects()
	game.fill_ocean_scene()
	game.inspector_select(.SPHERE, 0)
	testing.expect(t, game.inspector_has_selection, "test setup must select a sphere")
	game.inspector_reset_for_scene()
	testing.expect(t, !game.inspector_has_selection, "the reset must clear the selection")
	testing.expect(t, !game.inspector_entries[0].initialized, "the reset must drop the drafts")

	game.apply_scene_preset(.EMPTY)
	testing.expect(t, game.current_scene_preset == .EMPTY, "apply must store the empty preset")
	testing.expect(t, game.sphere_count == 0 && game.light_count == 1, "apply empty must swap the live scene")

	game.apply_scene_preset(.TEA_PARTY)
	testing.expect(t, game.current_scene_preset == .TEA_PARTY, "apply must store the tea party preset")
	testing.expect(t, game.mesh_count == 1 && game.sphere_count == game.TEA_PARTY_SPHERE_COUNT, "apply tea party must swap the live scene")
}

// one test on purpose. the runner uses threads, and every check here
// changes the same global scene. run them one after another instead.
@(test)
test_scene_presets :: proc(t: ^testing.T) {
	defer game.clear_scene_log()
	defer game.clear_scene_objects()

	check_ocean_preset(t)
	check_empty_preset(t)
	check_tea_party_preset(t)
	check_tea_party_bad_teapot(t)
	check_preset_apply_and_inspector_reset(t)
}
