package inspector_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.

import game "../../source"
import l "core:math/linalg"
import rl "vendor:raylib"
import "core:testing"

// the scene and inspector state is global. each test saves it whole
// and puts it back, so the test order cannot matter.
scene_state :: struct {
	spheres:              [game.SCENE_MAX_PER_KIND]game.Sphere,
	sphere_count:         int,
	cubes:                [game.SCENE_MAX_PER_KIND]game.Cube,
	cube_count:           int,
	cones:                [game.SCENE_MAX_PER_KIND]game.Cone,
	cone_count:           int,
	triangles:            [game.SCENE_MAX_PER_KIND]game.Triangle,
	triangle_count:       int,
	surfaces:             [game.SCENE_MAX_PER_KIND]game.Surface,
	surface_count:        int,
	entries:              [game.INSPECTOR_OBJECT_COUNT]game.Inspector_Entry,
	has_selection:        bool,
	selected_kind:        game.Inspector_Kind,
	selected_index:       int,
	pending_op_valid:     bool,
	scene_hover_valid:    bool,
	list_hover_valid:     bool,
}

save_scene_state :: proc() -> scene_state {
	return scene_state {
		spheres          = game.spheres,
		sphere_count     = game.sphere_count,
		cubes            = game.cubes,
		cube_count       = game.cube_count,
		cones            = game.cones,
		cone_count       = game.cone_count,
		triangles        = game.triangles,
		triangle_count   = game.triangle_count,
		surfaces         = game.surfaces,
		surface_count    = game.surface_count,
		entries          = game.inspector_entries,
		has_selection    = game.inspector_has_selection,
		selected_kind    = game.inspector_selected_kind,
		selected_index   = game.inspector_selected_index,
		pending_op_valid = game.inspector_pending_op_valid,
		scene_hover_valid = game.inspector_scene_hover_valid,
		list_hover_valid  = game.inspector_list_hover_valid,
	}
}

restore_scene_state :: proc(saved: scene_state) {
	game.spheres = saved.spheres
	game.sphere_count = saved.sphere_count
	game.cubes = saved.cubes
	game.cube_count = saved.cube_count
	game.cones = saved.cones
	game.cone_count = saved.cone_count
	game.triangles = saved.triangles
	game.triangle_count = saved.triangle_count
	game.surfaces = saved.surfaces
	game.surface_count = saved.surface_count
	game.inspector_entries = saved.entries
	game.inspector_has_selection = saved.has_selection
	game.inspector_selected_kind = saved.selected_kind
	game.inspector_selected_index = saved.selected_index
	game.inspector_pending_op_valid = saved.pending_op_valid
	game.inspector_scene_hover_valid = saved.scene_hover_valid
	game.inspector_list_hover_valid = saved.list_hover_valid
}

check_add_object_each_kind :: proc(t: ^testing.T) {
	game.init_scene_objects()
	saved := save_scene_state()
	defer restore_scene_state(saved)

	for kind in game.INSPECTOR_KIND_ORDER {
		count_before := game.inspector_kind_count(kind)

		index, ok := game.inspector_add_object(kind)
		testing.expectf(t, ok, "add %v must succeed", kind)
		testing.expectf(t, index == count_before, "add %v must append at %v, got %v", kind, count_before, index)
		testing.expectf(t, game.inspector_kind_count(kind) == count_before + 1, "add %v must grow the count", kind)
		testing.expectf(t, game.inspector_object_at(kind, index) != nil, "add %v must be live", kind)
		testing.expectf(
			t,
			game.inspector_has_selection && game.inspector_selected_kind == kind && game.inspector_selected_index == index,
			"add %v must select the new object",
			kind,
		)

		entry := game.inspector_entry_for(kind, index)
		testing.expectf(t, entry != nil && entry.initialized, "add %v must make a draft entry", kind)

		if kind != .SURFACE {
			// a new object sits in front of the camera, not at its origin.
			distance := l.length(entry.position - game.render_settings.camera_origin)
			testing.expectf(t, distance > 5, "add %v must sit in front of the camera, distance %v", kind, distance)
		}
	}
}

check_delete_object_shifts_and_selects_neighbor :: proc(t: ^testing.T) {
	game.init_scene_objects()
	saved := save_scene_state()
	defer restore_scene_state(saved)

	// the first spheres have y 0, 2.2, and 4.4 in this order.
	game.inspector_select(.SPHERE, 1)

	ok := game.inspector_delete_object(.SPHERE, 1)
	testing.expect(t, ok, "delete of a live sphere must succeed")
	testing.expect(t, game.sphere_count == 2, "delete must shrink the count")

	shifted, is_sphere := game.inspector_object_at(.SPHERE, 1).(^game.Sphere)
	testing.expect(t, is_sphere && shifted.y == 4.4, "the next sphere must move into the deleted index")

	testing.expectf(
		t,
		game.inspector_has_selection && game.inspector_selected_kind == .SPHERE && game.inspector_selected_index == 1,
		"selection must stay on the object that took the deleted place",
	)

	// delete the last sphere. the selection must move to the new last one.
	game.inspector_select(.SPHERE, 1)
	testing.expect(t, game.inspector_delete_object(.SPHERE, 1), "delete of the last sphere must succeed")
	testing.expectf(
		t,
		game.inspector_has_selection && game.inspector_selected_index == 0,
		"selection must move to the new last sphere, got index %v",
		game.inspector_selected_index,
	)

	// an out of range delete changes nothing.
	testing.expect(t, !game.inspector_delete_object(.SPHERE, 9), "delete out of range must fail")
	testing.expect(t, game.sphere_count == 1, "a failed delete must keep the count")
}

check_delete_last_object_of_kind_clears_selection :: proc(t: ^testing.T) {
	game.init_scene_objects()
	saved := save_scene_state()
	defer restore_scene_state(saved)

	game.inspector_select(.CUBE, 0)
	testing.expect(t, game.inspector_delete_object(.CUBE, 0), "delete of the only cube must succeed")
	testing.expect(t, game.cube_count == 0, "the cube count must be zero")
	testing.expect(t, game.inspector_object_at(.CUBE, 0) == nil, "no cube must stay live")
	testing.expect(t, !game.inspector_has_selection, "an empty kind must clear the selection")
}

// the queued path is the one the buttons use. it must wait for the
// apply call, and only one request may wait at a time.
check_queued_add_then_apply :: proc(t: ^testing.T) {
	game.init_scene_objects()
	saved := save_scene_state()
	defer restore_scene_state(saved)

	count_before := game.sphere_count
	testing.expect(t, game.inspector_queue_add(.SPHERE), "the first add request must queue")
	testing.expect(t, !game.inspector_queue_add(.CUBE), "a second request must not queue")
	testing.expect(t, game.inspector_pending(), "a queued add must count as pending")
	testing.expect(t, game.sphere_count == count_before, "a queued add must not change the scene yet")

	testing.expect(t, game.inspector_apply_pending_op(), "the apply must run the queued add")
	testing.expect(t, game.sphere_count == count_before + 1, "the apply must add the sphere")
	testing.expect(t, !game.inspector_pending_op_valid, "the apply must clear the request")

	testing.expect(t, game.inspector_queue_delete_selected(), "a delete request must queue for the new sphere")
	testing.expect(t, game.inspector_apply_pending_op(), "the apply must run the queued delete")
	testing.expect(t, game.sphere_count == count_before, "the apply must remove the sphere again")
}

// an empty scene must compile and miss every ray, not crash.
check_empty_scene :: proc(t: ^testing.T) {
	game.init_scene_objects()
	saved := save_scene_state()
	defer restore_scene_state(saved)

	for kind in game.INSPECTOR_KIND_ORDER {
		for game.inspector_kind_count(kind) > 0 {
			testing.expect(t, game.inspector_delete_object(kind, 0), "delete must succeed while objects remain")
		}
		testing.expectf(t, game.inspector_kind_count(kind) == 0, "kind %v must be empty", kind)
	}
	testing.expect(t, !game.inspector_has_selection, "an empty scene must have no selection")

	game.compile_scene()
	object, hit := game.cast_ray(game.render_settings.camera_origin, rl.Vector3{-1, 0, 0}, -1)
	testing.expect(t, object == nil && hit.dist < 0, "an empty scene must miss every ray")

	// adding still works from an empty scene.
	index, ok := game.inspector_add_object(.SPHERE)
	testing.expect(t, ok && index == 0, "add from an empty scene must give index 0")
	testing.expect(t, game.inspector_object_at(.SPHERE, 0) != nil, "the new sphere must be live")
}

// one test on purpose. the runner uses threads, and every check here
// changes the same global scene. run them one after another instead.
@(test)
test_add_delete_objects :: proc(t: ^testing.T) {
	defer game.clear_scene_log()

	check_add_object_each_kind(t)
	check_delete_object_shifts_and_selects_neighbor(t)
	check_delete_last_object_of_kind_clears_selection(t)
	check_queued_add_then_apply(t)
	check_empty_scene(t)
}
