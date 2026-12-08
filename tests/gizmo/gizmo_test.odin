package gizmo_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"
import game "../../source"
import "core:testing"

// test helpers build views by hand. no window call runs in these tests.

test_view :: proc(origin: rl.Vector3, pitch_degrees: f32, yaw_degrees: f32) -> game.Gizmo_View {
	view: game.Gizmo_View
	view.origin = origin
	view.rotation = l.matrix3_from_euler_angles_xz(f32(m.to_radians(pitch_degrees)), f32(m.to_radians(yaw_degrees)))
	view.screen_plane = game.get_screen_plane(1, 60)
	view.render_width = 400
	view.render_height = 400
	view.viewport = rl.Rectangle{0, 0, 800, 800}
	return view
}

test_approx :: proc(t: ^testing.T, value: f32, expected: f32, tolerance: f32, label: string) {
	diff := m.abs(value - expected)
	testing.expectf(t, diff <= tolerance, "%s: expected %v, got %v", label, expected, value)
}

test_matrix_approx :: proc(t: ^testing.T, got: l.Matrix3f32, expected: l.Matrix3f32, tolerance: f32, label: string) {
	diff_squared: f32 = 0
	for row_index in 0 ..< 3 {
		diff_row := got[row_index] - expected[row_index]
		diff_squared += l.dot(diff_row, diff_row)
	}
	testing.expectf(t, m.sqrt(diff_squared) <= tolerance, "%s: rotation matrices differ by %v", label, m.sqrt(diff_squared))
}

test_vector_approx :: proc(t: ^testing.T, got: rl.Vector3, expected: rl.Vector3, tolerance: f32, label: string) {
	diff := l.length(got - expected)
	testing.expectf(t, diff <= tolerance, "%s: expected %v, got %v", label, expected, got)
}

// check the one common world length and the real projected endpoints.
// no axis is stretched to the target screen length. a foreshortened axis draws short.
@(test)
test_axis_common_length_and_projection :: proc(t: ^testing.T) {
	views := [5]game.Gizmo_View {
		test_view({0, -10, 0}, 0, 0),
		test_view({10, 0, 0}, 0, 90),
		test_view({10, -8, 3}, -15, 90),
		test_view({0, -1000, 0}, 0, 0),
		test_view({5, -8, -3}, 20, 35),
	}
	for view in views {
		geometry := game.gizmo_compute_geometry(view, {0, 0, 0}, game.gizmo_axis_directions({0, 0, 0}, false))
		testing.expect(t, geometry.origin_valid, "gizmo origin must project in front of the camera")
		testing.expect(t, geometry.common_length_world > 0, "common length must be positive")

		for axis_index in 0 ..< 3 {
			testing.expect(t, geometry.endpoint_valid[axis_index], "axis endpoint must be valid")
			test_approx(t, geometry.handle_lengths_world[axis_index], geometry.common_length_world, 0.000001, "handle length must equal common length")

			axis_direction := game.gizmo_axis_directions({0, 0, 0}, false)[axis_index]

			// the drawn endpoint is the projection of the world endpoint at the common length.
			world_endpoint := rl.Vector3{0, 0, 0} + axis_direction * geometry.common_length_world
			projected, projected_valid := game.gizmo_view_project_point(view, world_endpoint)
			testing.expect(t, projected_valid, "world handle endpoint must project in front")
			if projected_valid {
				point_distance := l.length(projected - geometry.endpoints_screen[axis_index])
				testing.expectf(t, point_distance <= 0.75, "drawn endpoint must match projected endpoint, distance %v", point_distance)
			}

			// the screen vector times the length is the drawn vector.
			// drag math relies on this shared geometry.
			vector_from_length := geometry.axis_screen_vectors[axis_index] * geometry.handle_lengths_world[axis_index]
			drawn_vector := geometry.endpoints_screen[axis_index] - geometry.origin_screen
			testing.expectf(t, l.length(vector_from_length - drawn_vector) <= 0.01, "screen vector times length must equal drawn vector")

			// hit eligibility follows the drawn length. short axes cannot start a drag.
			drawn_length := l.length(drawn_vector)
			expect_hit := drawn_length >= game.GIZMO_MIN_HIT_LENGTH_PIXELS
			testing.expectf(t, geometry.axis_hit_valid[axis_index] == expect_hit, "hit valid must follow drawn length %v, got %v", drawn_length, geometry.axis_hit_valid[axis_index])
		}
	}
}

// regression: looking straight along an axis must collapse it to the pivot.
// no artificial diagonal line may appear. transverse axes keep the target length.
@(test)
test_axis_end_on_collapses :: proc(t: ^testing.T) {
	// camera on the -y axis looking along +y. the y axis is end on.
	view_y := test_view({0, -10, 0}, 0, 0)
	geometry_y := game.gizmo_compute_geometry(view_y, {0, 0, 0}, game.gizmo_axis_directions({0, 0, 0}, false))
	drawn_y := l.length(geometry_y.endpoints_screen[1] - geometry_y.origin_screen)
	testing.expectf(t, drawn_y < 0.01, "end on y axis must collapse to the pivot, drawn %v", drawn_y)
	testing.expect(t, !geometry_y.axis_hit_valid[1], "end on axis must not be hit valid")
	testing.expect(t, l.length(geometry_y.axis_screen_vectors[1]) < 0.01, "end on axis screen vector must be near zero")
	test_approx(t, l.length(geometry_y.endpoints_screen[0] - geometry_y.origin_screen), game.GIZMO_HANDLE_LENGTH_PIXELS, 1, "transverse x axis length")
	test_approx(t, l.length(geometry_y.endpoints_screen[2] - geometry_y.origin_screen), game.GIZMO_HANDLE_LENGTH_PIXELS, 1, "transverse z axis length")
	testing.expect(t, geometry_y.axis_hit_valid[0] && geometry_y.axis_hit_valid[2], "transverse axes must be hit valid")

	// camera on the +x axis looking along -x. this is the default scene view. the x axis is end on.
	view_x := test_view({10, 0, 0}, 0, 90)
	geometry_x := game.gizmo_compute_geometry(view_x, {0, 0, 0}, game.gizmo_axis_directions({0, 0, 0}, false))
	drawn_x := l.length(geometry_x.endpoints_screen[0] - geometry_x.origin_screen)
	testing.expectf(t, drawn_x < 0.01, "end on x axis must collapse to the pivot, drawn %v", drawn_x)
	testing.expect(t, !geometry_x.axis_hit_valid[0], "end on x axis must not be hit valid")
	testing.expect(t, l.length(geometry_x.axis_screen_vectors[0]) < 0.01, "end on x axis screen vector must be near zero")
	test_approx(t, l.length(geometry_x.endpoints_screen[1] - geometry_x.origin_screen), game.GIZMO_HANDLE_LENGTH_PIXELS, 1, "transverse y axis length")
	test_approx(t, l.length(geometry_x.endpoints_screen[2] - geometry_x.origin_screen), game.GIZMO_HANDLE_LENGTH_PIXELS, 1, "transverse z axis length")
	testing.expect(t, geometry_x.axis_hit_valid[1] && geometry_x.axis_hit_valid[2], "transverse axes must be hit valid")
}

// near end on axes must shorten smoothly as the tilt goes to zero.
@(test)
test_axis_near_aligned_shortens :: proc(t: ^testing.T) {
	view := test_view({0, -10, 0}, 0, 0)
	tilts := [5]f32{90, 45, 5, 1, 0}
	drawn_lengths: [5]f32
	hit_valids: [5]bool

	for tilt_index in 0 ..< 5 {
		tilt_radians := f32(m.to_radians(tilts[tilt_index]))
		tilted_axis := l.normalize(rl.Vector3{m.sin(tilt_radians), m.cos(tilt_radians), 0})
		axis_set := [3]rl.Vector3{tilted_axis, {0, 0, 1}, {0, 1, 0}}
		geometry := game.gizmo_compute_geometry(view, {0, 0, 0}, axis_set)
		drawn_lengths[tilt_index] = l.length(geometry.endpoints_screen[0] - geometry.origin_screen)
		hit_valids[tilt_index] = geometry.axis_hit_valid[0]
	}

	for tilt_index in 1 ..< 5 {
		testing.expectf(t, drawn_lengths[tilt_index] < drawn_lengths[tilt_index - 1], "drawn length must shorten as tilt shrinks: tilt %v drawn %v after %v", tilts[tilt_index], drawn_lengths[tilt_index], drawn_lengths[tilt_index - 1])
	}
	test_approx(t, drawn_lengths[0], game.GIZMO_HANDLE_LENGTH_PIXELS, 1.5, "transverse tilt length")
	testing.expect(t, drawn_lengths[2] > 2 && drawn_lengths[2] < 12, "five degree tilt must draw a short axis")
	testing.expect(t, drawn_lengths[3] < game.GIZMO_DOT_THRESHOLD_PIXELS, "one degree tilt must be in dot range")
	testing.expect(t, drawn_lengths[4] < 0.01, "zero tilt must collapse")
	testing.expect(t, hit_valids[0] && hit_valids[1], "long axes must be hit valid")
	testing.expect(t, !hit_valids[2] && !hit_valids[3] && !hit_valids[4], "short axes must not be hit valid")
}

// oblique views: the axis closest to the view ray must draw shortest. none is inflated.
@(test)
test_axis_oblique_perspective :: proc(t: ^testing.T) {
	views := [2]game.Gizmo_View{test_view({10, -8, 3}, -15, 90), test_view({5, -8, -3}, 20, 35)}

	for view in views {
		geometry := game.gizmo_compute_geometry(view, {0, 0, 0}, game.gizmo_axis_directions({0, 0, 0}, false))
		testing.expect(t, geometry.origin_valid, "origin must be valid")
		local_origin := l.matrix_mul_vector(view.rotation, rl.Vector3{0, 0, 0} - view.origin)
		ray_direction := l.normalize(local_origin)

		most_aligned_index := 0
		most_aligned_dot: f32 = -1
		drawn_lengths: [3]f32
		for axis_index in 0 ..< 3 {
			axis_direction := game.gizmo_axis_directions({0, 0, 0}, false)[axis_index]
			local_axis := l.matrix_mul_vector(view.rotation, axis_direction)
			alignment := m.abs(l.dot(local_axis, ray_direction))
			if alignment > most_aligned_dot {
				most_aligned_dot = alignment
				most_aligned_index = axis_index
			}
			drawn_lengths[axis_index] = l.length(geometry.endpoints_screen[axis_index] - geometry.origin_screen)
			testing.expectf(t, drawn_lengths[axis_index] <= game.GIZMO_HANDLE_LENGTH_PIXELS + 1.5, "no axis may be inflated past the transverse length, drawn %v", drawn_lengths[axis_index])
		}

		for axis_index in 0 ..< 3 {
			testing.expectf(t, drawn_lengths[most_aligned_index] <= drawn_lengths[axis_index] + 0.01, "most aligned axis must draw shortest")
		}
		testing.expectf(t, drawn_lengths[most_aligned_index] < 60, "most aligned axis must be foreshortened, drawn %v", drawn_lengths[most_aligned_index])
	}
}

// a projected point must lie on the ray that the inverse map builds for its screen point.
@(test)
test_projection_ray_roundtrip :: proc(t: ^testing.T) {
	views := [3]game.Gizmo_View{test_view({10, -8, 3}, -15, 90), test_view({0, -10, 0}, 0, 0), test_view({5, 5, -4}, 30, -60)}
	points := [4]rl.Vector3{{0, 0, 0}, {2, 1, -1}, {-3, 0, 4}, {1, -2, 2}}

	for view in views {
		for point in points {
			screen_position, in_front := game.gizmo_view_project_point(view, point)
			if !in_front {
				continue
			}
			ray_direction, ray_valid := game.gizmo_view_ray_direction(view, screen_position)
			testing.expect(t, ray_valid, "ray direction must be valid")
			relative := point - view.origin
			cross_length := l.length(l.cross(ray_direction, relative))
			scale := l.length(ray_direction) * l.length(relative)
			testing.expectf(t, cross_length <= scale * 0.001 + 1e-6, "ray must pass through the world point")
		}
	}
}

// build one axis angle quaternion in the raylib frame for the multiturn tests.
test_quat_axis_angle :: proc(axis: rl.Vector3, degrees: f32) -> rl.Quaternion {
	half_radians := f32(m.to_radians(degrees)) / 2
	sine_half := m.sin(half_radians)
	return quaternion(w = m.cos(half_radians), x = axis.x * sine_half, y = axis.y * sine_half, z = axis.z * sine_half)
}

// a scene transform must survive the trip through the upstream frame and back.
// translation maps by components. scale swaps y and z. rotation compares by matrix, because euler angles are not unique.
@(test)
test_transform_roundtrip_through_upstream_frame :: proc(t: ^testing.T) {
	rotations := [6]rl.Vector3 {
		{0, 0, 0},
		{90, 0, 0},
		{30, 45, -60},
		{180, 10, 179},
		{750, -370, 181},
		{-15, 85, 5},
	}
	for rotation in rotations {
		transform := game.Gizmo_Transform {
			translation = {1, -2, 3},
			rotation_degrees = rotation,
			scale = {2, 0.5, 3},
		}
		roundtrip := game.gizmo_transform_from_rl(game.gizmo_rl_transform_from(transform))
		test_vector_approx(t, roundtrip.translation, transform.translation, 0.000001, "roundtrip translation")
		test_vector_approx(t, roundtrip.scale, transform.scale, 0.000001, "roundtrip scale")
		test_matrix_approx(t, game.euler_rotation_matrix(roundtrip.rotation_degrees), game.euler_rotation_matrix(rotation), 0.001, "roundtrip rotation matrix")
	}
}

// incremental quaternion steps around each world axis must compose to the full multiturn rotation.
// this is the form that the upstream rotate drag uses now. no absolute angle is stored.
@(test)
test_rotation_world_multiturn_through_quaternion :: proc(t: ^testing.T) {
	start_euler := rl.Vector3{15, -25, 40}
	start_matrix := game.euler_rotation_matrix(start_euler)

	for axis_index in 0 ..< 3 {
		axis_scene := game.gizmo_axis_directions({0, 0, 0}, false)[axis_index]
		axis_raylib := game.gizmo_map_vector(axis_scene)
		value := l.Quaternionf32(game.gizmo_quat_from_euler(start_euler))

		for _ in 0 ..< 25 {
			step := l.Quaternionf32(test_quat_axis_angle(axis_raylib, 30))
			value = game.gizmo_quat_mul(step, value)
		}

		euler := game.gizmo_euler_from_quat(rl.Quaternion(value))
		expected := l.matrix3_rotate(f32(m.to_radians(f32(750))), l.Vector3f32(axis_scene)) * start_matrix
		test_matrix_approx(t, game.euler_rotation_matrix(euler), expected, 0.001, "world multiturn rotation")
	}
}

// incremental quaternion steps around each local axis must compose to the full local multiturn rotation.
@(test)
test_rotation_local_multiturn_through_quaternion :: proc(t: ^testing.T) {
	start_euler := rl.Vector3{15, -25, 40}
	start_matrix := game.euler_rotation_matrix(start_euler)

	for axis_index in 0 ..< 3 {
		local_axis := game.gizmo_axis_directions({0, 0, 0}, false)[axis_index]
		axis_raylib := game.gizmo_map_vector(local_axis)
		value := l.Quaternionf32(game.gizmo_quat_from_euler(start_euler))

		for _ in 0 ..< 25 {
			step := l.Quaternionf32(test_quat_axis_angle(axis_raylib, 30))
			value = game.gizmo_quat_mul(value, step)
		}

		euler := game.gizmo_euler_from_quat(rl.Quaternion(value))
		expected := start_matrix * l.matrix3_rotate(f32(m.to_radians(f32(750))), l.Vector3f32(local_axis))
		test_matrix_approx(t, game.euler_rotation_matrix(euler), expected, 0.001, "local multiturn rotation")
	}
}

// the per frame rotation delta comes from the two quaternions. the axis uses scene coordinates and the angle never exceeds 180 degrees.
@(test)
test_rotation_delta_from_quats :: proc(t: ^testing.T) {
	before_euler := rl.Vector3{10, 20, 30}
	before := game.gizmo_quat_from_euler(before_euler)
	axis_raylib := game.gizmo_map_vector({0, 0, 1})

	step_20 := l.Quaternionf32(test_quat_axis_angle(axis_raylib, 20))
	after_20 := rl.Quaternion(game.gizmo_quat_mul(step_20, l.Quaternionf32(before)))
	axis_20, angle_20 := game.gizmo_rotation_delta_from_quats(before, after_20)
	test_vector_approx(t, axis_20, {0, 0, 1}, 0.001, "delta axis for a plus 20 degree step")
	test_approx(t, angle_20, 20, 0.01, "delta angle for a plus 20 degree step")

	// a plus 350 degree step reads as minus 10 degrees about the flipped axis. the angle stays in range.
	step_350 := l.Quaternionf32(test_quat_axis_angle(axis_raylib, 350))
	after_350 := rl.Quaternion(game.gizmo_quat_mul(step_350, l.Quaternionf32(before)))
	axis_350, angle_350 := game.gizmo_rotation_delta_from_quats(before, after_350)
	test_vector_approx(t, axis_350, {0, 0, -1}, 0.001, "delta axis for a plus 350 degree step")
	test_approx(t, angle_350, 10, 0.01, "delta angle for a plus 350 degree step")
}

// the upstream camera must match the shown view. position and target map the shown origin and forward. up maps the shown up.
// the focal factors must equal the screen plane ratios, so the upstream projection lands on the same pixels.
@(test)
test_upstream_camera_matches_shown_view :: proc(t: ^testing.T) {
	views := [4]game.Gizmo_View {
		test_view({0, -10, 0}, 0, 0),
		test_view({10, 0, 0}, 0, 90),
		test_view({10, -8, 3}, -15, 90),
		test_view({5, 5, -4}, 30, -60),
	}

	for view in views {
		camera := game.gizmo_rl_camera(view)
		test_vector_approx(t, camera.position, game.gizmo_map_vector(view.origin), 0.000001, "camera position")

		forward_scene := l.normalize(rl.Vector3{0, 1, 0} * view.rotation)
		converted_forward := game.gizmo_unmap_vector(camera.target - camera.position)
		test_vector_approx(t, l.normalize(converted_forward), forward_scene, 0.0001, "camera forward")

		up_scene := l.normalize(rl.Vector3{0, 0, 1} * view.rotation)
		test_vector_approx(t, game.gizmo_unmap_vector(camera.up), up_scene, 0.0001, "camera up")

		aspect_ratio := f32(view.render_width) / f32(view.render_height)
		focal_y := f32(1 / m.tan(m.to_radians(f64(camera.fovy) / 2)))
		test_approx(t, focal_y, view.screen_plane.y / view.screen_plane.z, 0.01, "vertical focal factor")
		test_approx(t, focal_y / aspect_ratio, view.screen_plane.y / game.SCREEN_PLANE_HALF_WIDTH, 0.01, "horizontal focal factor")
	}
}

// the upstream size factor must give the target screen handle length at the gizmo distance.
@(test)
test_upstream_size_factor_gives_target_length :: proc(t: ^testing.T) {
	views := [3]game.Gizmo_View {
		test_view({0, -10, 0}, 0, 0),
		test_view({10, -8, 3}, -15, 90),
		test_view({5, 5, -4}, 30, -60),
	}

	for view in views {
		factor := game.gizmo_rl_size_factor(view)
		screen_length := factor * 0.1 * view.viewport.height * view.screen_plane.y / (2 * view.screen_plane.z)
		test_approx(t, screen_length, game.GIZMO_HANDLE_LENGTH_PIXELS, 0.01, "upstream handle screen length")
	}
}

// the perpendicular basis stays orthonormal for a direction on an axis.
// a direction parallel to the default reference picks the fallback reference.
@(test)
test_perpendicular_basis_on_axes :: proc(t: ^testing.T) {
	directions := [7]rl.Vector3{{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}, {}}

	for direction in directions {
		first, second := game.gizmo_perpendicular_basis(direction)

		test_approx(t, l.length(first), 1, 0.000001, "first basis vector must be a unit vector")
		test_approx(t, l.length(second), 1, 0.000001, "second basis vector must be a unit vector")
		test_approx(t, l.dot(first, second), 0, 0.000001, "basis vectors must be perpendicular")

		if l.length(direction) > 1e-9 {
			unit_direction := l.normalize(direction)
			test_approx(t, l.dot(first, unit_direction), 0, 0.000001, "first basis vector must be perpendicular to the direction")
			test_approx(t, l.dot(second, unit_direction), 0, 0.000001, "second basis vector must be perpendicular to the direction")
		}

		testing.expect(t, first.x == first.x && first.y == first.y && first.z == first.z, "first basis vector must not be nan")
		testing.expect(t, second.x == second.x && second.y == second.y && second.z == second.z, "second basis vector must not be nan")
	}
}

// an end on axis keeps a valid endpoint for the tip and the label.
// hit validity stays false, so the short axis cannot start a drag.
@(test)
test_axis_end_on_keeps_endpoint :: proc(t: ^testing.T) {
	cases := [4]struct {
		view:       game.Gizmo_View,
		axis_index: int,
	} {
		{test_view({0, -10, 0}, 0, 0), 1},
		{test_view({0, 10, 0}, 0, 180), 1},
		{test_view({10, 0, 0}, 0, 90), 0},
		{test_view({-10, 0, 0}, 0, -90), 0},
	}

	for test_case in cases {
		geometry := game.gizmo_compute_geometry(test_case.view, {0, 0, 0}, game.gizmo_axis_directions({0, 0, 0}, false))
		testing.expect(t, geometry.origin_valid, "gizmo origin must project in front of the camera")
		testing.expect(t, geometry.endpoint_valid[test_case.axis_index], "end on axis endpoint must stay valid for the tip and the label")
		testing.expect(t, !geometry.axis_hit_valid[test_case.axis_index], "end on axis must not be hit valid")

		for axis_index in 0 ..< 3 {
			testing.expect(t, geometry.endpoint_valid[axis_index], "every axis endpoint must stay valid")
		}
	}
}

// the gizmo stays bright while a job runs. the caller passes editable true, so the dimmed value is false.
@(test)
test_gizmo_stays_bright_while_job_runs :: proc(t: ^testing.T) {
	saved_settings := game.render_settings
	saved_active := game.g_render_job.active
	defer game.render_settings = saved_settings
	defer game.g_render_job.active = saved_active

	bools := [2]bool{false, true}

	for progressive in bools {
		for active in bools {
			game.render_settings.progressive_render = progressive
			game.g_render_job.active = active

			// the bright form has full alpha.
			color := game.gizmo_axis_color(0, false, false)
			testing.expectf(t, color.a == 255, "gizmo must draw bright. progressive %v, active %v", progressive, active)
		}
	}
}

// the shown view follows the last published image, not a running job. publish a, start b, and the projection stays on a until b publishes. a publish to a pending target keeps a until the swap. no gpu call runs here. the helper stands in for the capture call inside publish_render_stage.
@(test)
test_shown_view_follows_published_image :: proc(t: ^testing.T) {
	saved_settings := game.render_settings
	saved_job := game.g_render_job
	defer game.render_settings = saved_settings
	defer game.g_render_job = saved_job
	defer game.gizmo_reset()

	view_a := test_view({0, -10, 0}, 0, 0)
	view_b := test_view({5, -8, 3}, -15, 90)
	point := rl.Vector3{0, 0, 0}
	expected_a, valid_a := game.gizmo_view_project_point(view_a, point)
	expected_b, valid_b := game.gizmo_view_project_point(view_b, point)
	testing.expect(t, valid_a && valid_b, "both test cameras must see the point")
	testing.expect(t, l.length(expected_a - expected_b) > 1, "the two cameras must project the point apart")

	set_camera :: proc(view: game.Gizmo_View) {
		game.render_settings.camera_origin = view.origin
		game.render_settings.field_of_view_degrees = 60
		game.g_render_job.camera_rotation = view.rotation
		game.g_render_job.screen_plane = view.screen_plane
	}

	current_point :: proc() -> rl.Vector2 {
		view := game.gizmo_current_view()
		view.viewport = rl.Rectangle{0, 0, 800, 800}
		position, _ := game.gizmo_view_project_point(view, {0, 0, 0})
		return position
	}

	// publish a. the shown view becomes a.
	game.gizmo_reset()
	set_camera(view_a)
	game.gizmo_capture_shown_after_publish(true)
	testing.expect(t, game.gizmo_current_view().origin == view_a.origin, "shown origin must be a after the a publish")
	test_approx(t, l.length(current_point() - expected_a), 0, 0.01, "projection must match a after the a publish")

	// start b and run frames without a publish. the shown view stays on a.
	set_camera(view_b)
	testing.expect(t, game.gizmo_current_view().origin == view_a.origin, "shown origin must stay on a while b runs")
	test_approx(t, l.length(current_point() - expected_a), 0, 0.01, "projection must stay on a while b runs")

	// a publish to a pending target keeps a until the swap.
	game.gizmo_capture_shown_after_publish(false)
	testing.expect(t, game.gizmo_current_view().origin == view_a.origin, "shown origin must stay on a after a pending publish")

	// cancel b. a new job camera alone must not move the shown view.
	set_camera(test_view({-4, -6, 2}, 10, 45))
	testing.expect(t, game.gizmo_current_view().origin == view_a.origin, "shown origin must stay on a after a cancelled job")

	// publish b. the shown view becomes b exactly now.
	set_camera(view_b)
	game.gizmo_capture_shown_after_publish(true)
	testing.expect(t, game.gizmo_current_view().origin == view_b.origin, "shown origin must be b after the b publish")
	test_approx(t, l.length(current_point() - expected_b), 0, 0.01, "projection must match b after the b publish")
}

// the surface outline uses one shown view for clip and projection. a live camera descent must not move its points. the bottom edge stays wider than the top edge.
@(test)
test_surface_outline_uses_shown_view :: proc(t: ^testing.T) {
	saved_settings := game.render_settings
	defer game.render_settings = saved_settings

	view := test_view({0, -10, 10}, -30, 0)
	points_first: [32]rl.Vector2
	points_second: [32]rl.Vector2

	game.render_settings.camera_origin = view.origin
	count_first := game.inspector_surface_outline_points_for_view(view, {0, 0, 0}, {0, 0, 1}, points_first[:])
	testing.expect(t, count_first >= 4, "the surface outline must have at least four points")

	// the live camera descends while the shown view stays at the published view.
	game.render_settings.camera_origin = {0, -4, 4}
	count_second := game.inspector_surface_outline_points_for_view(view, {0, 0, 0}, {0, 0, 1}, points_second[:])
	testing.expect(t, count_second == count_first, "a live descent must not change the outline point count")

	for point_index in 0 ..< count_first {
		testing.expect(t, points_second[point_index] == points_first[point_index], "a live descent must not move an outline point")
	}

	// the near edge is at the bottom. the clipped frustum spans the full width there. it must not shrink below the top edge width.
	top_y := points_first[0].y
	bottom_y := points_first[0].y
	for point_index in 1 ..< count_first {
		top_y = min(top_y, points_first[point_index].y)
		bottom_y = max(bottom_y, points_first[point_index].y)
	}

	top_seen := 0
	bottom_seen := 0

	for point_index in 0 ..< count_first {
		point := points_first[point_index]

		if m.abs(point.y - top_y) < 0.01 {
			top_seen += 1
		}

		if m.abs(point.y - bottom_y) < 0.01 {
			bottom_seen += 1
		}
	}

	// measure each edge width with a plain min and max scan.
	edge_width :: proc(points: []rl.Vector2, edge_y: f32) -> f32 {
		low_x: f32 = 0
		high_x: f32 = 0
		seen := 0

		for point in points {
			if m.abs(point.y - edge_y) < 0.01 {
				if seen == 0 {
					low_x = point.x
					high_x = point.x
				} else {
					low_x = min(low_x, point.x)
					high_x = max(high_x, point.x)
				}
				seen += 1
			}
		}

		return high_x - low_x
	}

	testing.expect(t, top_seen >= 2 && bottom_seen >= 2, "the outline must have a top edge and a bottom edge")
	testing.expect(t, edge_width(points_first[:count_first], bottom_y) >= edge_width(points_first[:count_first], top_y) - 1, "the bottom edge must not shrink below the top edge")
}
