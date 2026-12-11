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
	lights:               [game.SCENE_MAX_PER_KIND]game.Light,
	light_count:          int,
	draft_lights:         [game.SCENE_MAX_PER_KIND]game.Inspector_Light_Draft,
	draft_light_count:    int,
	lights_draft_ready:   bool,
	has_selection:        bool,
	selected_kind:        game.Inspector_Kind,
	selected_index:       int,
	selected_is_light:    bool,
	selected_light_index: int,
	mode:                 game.Gizmo_Mode,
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
		lights           = game.lights,
		light_count      = game.light_count,
		draft_lights     = game.inspector_draft_lights,
		draft_light_count = game.inspector_draft_light_count,
		lights_draft_ready = game.inspector_lights_draft_ready,
		has_selection    = game.inspector_has_selection,
		selected_kind    = game.inspector_selected_kind,
		selected_index   = game.inspector_selected_index,
		selected_is_light = game.inspector_selected_is_light,
		selected_light_index = game.inspector_selected_light_index,
		mode             = game.inspector_mode,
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
	game.lights = saved.lights
	game.light_count = saved.light_count
	game.inspector_draft_lights = saved.draft_lights
	game.inspector_draft_light_count = saved.draft_light_count
	game.inspector_lights_draft_ready = saved.lights_draft_ready
	game.inspector_has_selection = saved.has_selection
	game.inspector_selected_kind = saved.selected_kind
	game.inspector_selected_index = saved.selected_index
	game.inspector_selected_is_light = saved.selected_is_light
	game.inspector_selected_light_index = saved.selected_light_index
	game.inspector_mode = saved.mode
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

// a light selects like an object, moves only through the draft,
// and a deleted selection never dangles.
check_selectable_lights :: proc(t: ^testing.T) {
	game.init_scene_objects()
	saved := save_scene_state()
	defer restore_scene_state(saved)

	game.inspector_shutdown()
	game.inspector_sync_lights_draft()
	testing.expect(t, game.light_count >= 1, "the default scene must have a light")
	testing.expect(t, !game.inspector_has_selection, "no light is selected after shutdown")

	// a new draft point selects itself, like a new object does.
	point_index := game.inspector_draft_light_count
	game.inspector_add_draft_light(game.PointLight{{1, 2, 3}, rl.WHITE, 20})
	testing.expectf(
		t,
		game.inspector_has_selection && game.inspector_selected_is_light &&
		game.inspector_selected_light_index == point_index,
		"add must select the new light, got selection light %v index %v",
		game.inspector_selected_is_light,
		game.inspector_selected_light_index,
	)
	testing.expect(t, game.inspector_light_controls_visible(point_index), "the new light must show its controls")
	testing.expect(t, !game.inspector_light_controls_visible(0), "an unselected light must hide its controls")
	testing.expect(t, !game.inspector_has_object_selection(), "a light selection is not an object selection")
	testing.expect(t, game.inspector_selected_entry() == nil, "a light selection has no object entry")
	testing.expect(t, game.inspector_selected_draft_light() != nil, "the selected draft light must exist")

	draft := game.inspector_draft_light_at(point_index)
	testing.expect(t, draft != nil, "the point draft must exist")
	testing.expect(t, game.inspector_light_capabilities(draft.light) == game.Gizmo_Capabilities{.TRANSLATE}, "a point moves only")

	// the point anchor is its position, and it has no shine direction.
	testing.expect(t, game.inspector_light_anchor(draft.light) == rl.Vector3{1, 2, 3}, "the point anchor must be its position")
	_, shine_valid := game.inspector_light_shine_direction(draft.light)
	testing.expect(t, !shine_valid, "a point has no shine direction")

	// a translate gizmo result writes the draft position only.
	game.inspector_mode = .TRANSLATE
	transform := game.inspector_light_gizmo_transform(draft)
	transform.translation = {5, 6, 7}
	game.inspector_apply_light_gizmo_result(draft, transform, game.Gizmo_Result{changed = true})
	if point, is_point := draft.light.(game.PointLight); is_point {
		testing.expect(t, rl.Vector3{point.x, point.y, point.z} == rl.Vector3{5, 6, 7}, "the gizmo must move the point draft")
	} else {
		testing.expect(t, false, "the draft must stay a point light")
	}
	testing.expect(t, game.inspector_lights_differ(), "a moved draft must differ from the live list")

	// a rotate result on a point is ignored in rotate mode.
	game.inspector_mode = .ROTATE
	transform.translation = {9, 9, 9}
	game.inspector_apply_light_gizmo_result(draft, transform, game.Gizmo_Result{changed = true})
	if point, is_point := draft.light.(game.PointLight); is_point {
		testing.expect(t, rl.Vector3{point.x, point.y, point.z} == rl.Vector3{5, 6, 7}, "rotate must not move a point")
	}

	// the first default light is directional. it anchors at the
	// origin, shines, rotates by gizmo, and cannot translate.
	game.inspector_select_light(0)
	testing.expect(t, game.inspector_light_controls_visible(0), "the selected light must show its controls")
	testing.expect(t, !game.inspector_light_controls_visible(point_index), "the other light must hide its controls")
	testing.expect(t, game.inspector_selected_light_index == 0, "select must take the directional light")
	sun := game.inspector_selected_draft_light()
	testing.expect(t, sun != nil, "the directional draft must exist")
	testing.expect(t, game.inspector_light_capabilities(sun.light) == game.Gizmo_Capabilities{.ROTATE}, "a directional turns only")
	testing.expect(t, game.inspector_light_anchor(sun.light) == rl.Vector3{}, "the directional anchor must be the origin")
	_, sun_shine := game.inspector_light_shine_direction(sun.light)
	testing.expect(t, sun_shine, "a directional must shine")

	game.inspector_mode = .ROTATE
	sun_transform := game.inspector_light_gizmo_transform(sun)
	sun_transform.rotation_degrees = {10, 20, 30}
	game.inspector_apply_light_gizmo_result(sun, sun_transform, game.Gizmo_Result{changed = true})
	if directional, is_directional := sun.light.(game.DirectionalLight); is_directional {
		testing.expect(t, directional.rotation == rl.Vector3{10, 20, 30}, "the gizmo must turn the directional draft")
	} else {
		testing.expect(t, false, "the first light must be directional")
	}

	// an unchanged gizmo result writes nothing.
	game.inspector_mode = .TRANSLATE
	point_transform := game.inspector_light_gizmo_transform(draft)
	point_transform.translation = {0, 0, 0}
	game.inspector_apply_light_gizmo_result(draft, point_transform, game.Gizmo_Result{})
	if point, is_point := draft.light.(game.PointLight); is_point {
		testing.expect(t, rl.Vector3{point.x, point.y, point.z} == rl.Vector3{5, 6, 7}, "an unchanged result must not write")
	}

	// the snapshot keeps a light selection across a reload shape.
	game.inspector_select_light(point_index)
	snapshot: game.Editor_Snapshot
	game.save_editor_snapshot(&snapshot)
	game.inspector_clear_selection()
	game.restore_editor_snapshot(&snapshot)
	testing.expectf(
		t,
		game.inspector_has_selection && game.inspector_selected_is_light &&
		game.inspector_selected_light_index == point_index,
		"the snapshot must restore the light selection",
	)

	// deleting the selected light takes its neighbor. deleting all
	// clears the selection, and selecting from an empty list is a no-op.
	game.inspector_select_light(point_index)
	game.inspector_delete_draft_light(point_index)
	testing.expectf(
		t,
		game.inspector_has_selection && game.inspector_selected_is_light &&
		game.inspector_selected_light_index == point_index - 1,
		"delete must select the new last light, got %v",
		game.inspector_selected_light_index,
	)
	testing.expect(t, game.inspector_light_controls_visible(point_index - 1), "controls must move to the new selected light")
	for game.inspector_draft_light_count > 0 {
		game.inspector_delete_draft_light(0)
	}
	testing.expect(t, !game.inspector_light_controls_visible(0), "no controls may show for an empty list")
	testing.expect(t, !game.inspector_has_selection, "an empty light list must clear the selection")
	testing.expect(t, game.inspector_selected_draft_light() == nil, "no draft light may stay selected")
	game.inspector_select_light(0)
	testing.expect(t, !game.inspector_has_selection, "select on an empty list must be a no-op")

	// an object selection still clears the light flag.
	game.inspector_sync_lights_draft()
	game.inspector_select(.SPHERE, 0)
	testing.expect(t, game.inspector_has_object_selection() && !game.inspector_selected_is_light, "object select must clear the light flag")
	testing.expect(t, !game.inspector_light_controls_visible(0), "an object selection must hide light controls")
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
	check_selectable_lights(t)
	check_empty_scene(t)
}
