package game

// this file wraps the upstream raylib-gizmo library for the editor.
// all gizmo manipulation and handle drawing run in that library. see thirdparty/raylib-gizmo.
// this file keeps the editor interfaces and the shown view projection.
// the shown view projection serves the object outline, the light markers, picking, and the axis labels.
// the upstream library is zlib licensed, copyright (c) 2024 claudio z. (@cloudofoz).
// the full license text is in thirdparty/raylib-gizmo/LICENSE.md.
// this wrapper is plainly an altered use of that software. it is not the original software.

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "core:c"

// upstream raylib-gizmo entry points. the native archive sits in thirdparty/raylib-gizmo.
// build_release.sh and build_hot_reload.sh rebuild that archive from the vendored c source.
// the web build compiles the same c source with emcc and links the object before the raylib archive.
when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 {
	@(default_calling_convention = "c")
	foreign {
		DrawGizmo3D          :: proc(flags: c.int, transform: ^rl.Transform) -> bool ---
		SetGizmoSize         :: proc(size: f32) ---
		SetGizmoLineWidth    :: proc(width: f32) ---
		SetGizmoColors       :: proc(x_axis, y_axis, z_axis, center: rl.Color) ---
		SetGizmoGlobalAxis   :: proc(right, up, forward: rl.Vector3) ---
		SetGizmoScreenRect   :: proc(x, y, width, height: f32) ---
		SetGizmoInputEnabled :: proc(enabled: bool) ---
		GizmoIsTransforming  :: proc() -> bool ---
		GizmoActiveAxisMask  :: proc() -> c.int ---
		GizmoCurrentAction   :: proc() -> c.int ---
		GizmoCancelTransform :: proc() ---
	}
} else {
	foreign import raygizmo_lib "../thirdparty/raylib-gizmo/libraygizmo.a"

	@(default_calling_convention = "c")
	foreign raygizmo_lib {
		DrawGizmo3D          :: proc(flags: c.int, transform: ^rl.Transform) -> bool ---
		SetGizmoSize         :: proc(size: f32) ---
		SetGizmoLineWidth    :: proc(width: f32) ---
		SetGizmoColors       :: proc(x_axis, y_axis, z_axis, center: rl.Color) ---
		SetGizmoGlobalAxis   :: proc(right, up, forward: rl.Vector3) ---
		SetGizmoScreenRect   :: proc(x, y, width, height: f32) ---
		SetGizmoInputEnabled :: proc(enabled: bool) ---
		GizmoIsTransforming  :: proc() -> bool ---
		GizmoActiveAxisMask  :: proc() -> c.int ---
		GizmoCurrentAction   :: proc() -> c.int ---
		GizmoCancelTransform :: proc() ---
	}
}

// the gizmo modes. one mode is active at a time.
Gizmo_Mode :: enum {
	TRANSLATE,
	ROTATE,
	SCALE,
}

// the operations that a gizmo target object can support.
Gizmo_Capability :: enum {
	TRANSLATE,
	ROTATE,
	SCALE,
}

Gizmo_Capabilities :: bit_set[Gizmo_Capability]

// a complete transform that the gizmo can change.
// rotation is euler angles in degrees in the same order that the scene code uses.
Gizmo_Transform :: struct {
	translation:      rl.Vector3,
	rotation_degrees: rl.Vector3,
	scale:            rl.Vector3,
}

// the result of one gizmo draw call.
// changed tells if the transform changed in this frame.
// delta values tell the change since the last frame. the object inspector uses delta values for objects that have no transform fields of their own, such as triangles and surfaces.
Gizmo_Result :: struct {
	changed:                bool,
	drag_started:           bool,
	dragging:               bool,
	hovered:                bool,
	drag_axis:              int,
	translation_delta:      rl.Vector3,
	rotation_axis:          rl.Vector3,
	rotation_delta_degrees: f32,
	scale_factor:           rl.Vector3,
	scale_uniform:          bool,
}

// the screen length of a transverse axis handle, in window pixels.
// all three axes share one world length that gives this length for a transverse axis.
// a foreshortened axis then draws shorter, as perspective requires.
GIZMO_HANDLE_LENGTH_PIXELS :: f32(64)
// an axis shorter than this on screen draws as a dot at the pivot, with no line.
// the label still draws at the dot.
GIZMO_DOT_THRESHOLD_PIXELS :: f32(2)
// an axis shorter than this on screen cannot start a drag.
// the center handle keeps those pixels, so a short axis steals nothing.
GIZMO_MIN_HIT_LENGTH_PIXELS :: f32(18)
GIZMO_HANDLE_LINE_WIDTH :: f32(3)

// one camera view for projection and picking.
// origin, rotation, and screen plane come from the render job that made the image on screen.
// viewport is the window rectangle that shows that image.
// every gizmo point uses this one view, so draw and hit geometry cannot drift apart.
Gizmo_View :: struct {
	origin:        rl.Vector3,
	rotation:      l.Matrix3f32,
	screen_plane:  rl.Vector4,
	render_width:  i32,
	render_height: i32,
	viewport:      rl.Rectangle,
}

// the screen geometry of one gizmo at one transform.
// hit tests and drawing both read this struct.
// axis_screen_vectors hold the drawn screen vector per world unit along each axis.
// every handle length equals common_length_world. endpoints are real projections.
Gizmo_Geometry :: struct {
	origin_screen:        rl.Vector2,
	origin_valid:         bool,
	common_length_world:  f32,
	endpoints_screen:     [3]rl.Vector2,
	endpoint_valid:       [3]bool,
	axis_hit_valid:       [3]bool,
	axis_screen_vectors:  [3]rl.Vector2,
	handle_lengths_world: [3]f32,
}

// the wrapper drag state.
// the upstream library owns the drag itself. this state only mirrors the mode and the active flag for the result and for input capture.
Gizmo_Wrapper_State :: struct {
	transforming: bool,
	mode:         Gizmo_Mode,
}

gizmo_wrapper_state: Gizmo_Wrapper_State

// the one upstream transform. the library keeps a pointer to it during a drag, so it must never move.
gizmo_rl_transform_storage: rl.Transform

// the camera values of the image that is on screen now.
// a pending resize renders a new image in the background while the old image stays on screen.
// the game code captures the shown values when a stage publishes to the shown texture,
// and again when a pending image replaces the shown image.
gizmo_shown_valid: bool
gizmo_shown_origin: rl.Vector3
gizmo_shown_rotation: l.Matrix3f32
gizmo_shown_screen_plane: rl.Vector4

// return the size of the texture that is on screen now.
// a pending resize keeps the old texture on screen while the new size renders, so picking and projection must use the shown size in that window.
// zero values fall back to the target render size and then to the compile time size.
gizmo_render_size :: proc() -> (render_width_value, render_height_value: i32) {
	if g_screen_tex.id != 0 && g_screen_tex.width > 0 && g_screen_tex.height > 0 {
		return g_screen_tex.width, g_screen_tex.height
	}
	render_width_value = render_settings.render_width
	render_height_value = render_settings.render_height
	if render_width_value <= 0 {
		render_width_value = RENDER_WIDTH
	}
	if render_height_value <= 0 {
		render_height_value = RENDER_HEIGHT
	}
	return
}

// return the camera rotation matrix for the texture that is on screen.
// the render job holds the exact matrix that the renderer used for that texture. use it when a render has started.
// before the first render, build the same matrix from the render settings.
gizmo_camera_rotation :: proc() -> l.Matrix3f32 {
	zero_rotation_matrix := l.Matrix3f32{0, 0, 0, 0, 0, 0, 0, 0, 0}
	if g_render_job.camera_rotation != zero_rotation_matrix {
		return g_render_job.camera_rotation
	}
	pitch_radians := f32(m.to_radians(render_settings.camera_pitch_degrees))
	yaw_radians := f32(m.to_radians(render_settings.camera_rotation_degrees))
	return l.matrix3_from_euler_angles_xz(pitch_radians, yaw_radians)
}

// build the one view that projection and picking use this frame.
gizmo_current_view :: proc() -> Gizmo_View {
	view: Gizmo_View
	view.render_width, view.render_height = gizmo_render_size()
	view.viewport = viewport_rect()

	if gizmo_shown_valid {
		view.origin = gizmo_shown_origin
		view.rotation = gizmo_shown_rotation
		view.screen_plane = gizmo_shown_screen_plane
	} else {
		zero_rotation_matrix := l.Matrix3f32{0, 0, 0, 0, 0, 0, 0, 0, 0}
		view.origin = render_settings.camera_origin
		if g_render_job.camera_rotation != zero_rotation_matrix {
			view.rotation = g_render_job.camera_rotation
			view.screen_plane = g_render_job.screen_plane
		} else {
			view.rotation = gizmo_camera_rotation()
		}
	}

	if view.screen_plane.y <= 0 || view.render_width <= 0 || view.render_height <= 0 {
		aspect_ratio := f32(RENDER_WIDTH) / f32(RENDER_HEIGHT)
		if view.render_width > 0 && view.render_height > 0 {
			aspect_ratio = f32(view.render_width) / f32(view.render_height)
		}
		view.screen_plane = get_screen_plane(aspect_ratio, render_settings.field_of_view_degrees)
	}

	return view
}

// copy the current render job camera values as the shown image values.
// call this only when the job renders the image that is on screen.
gizmo_capture_shown_view :: proc() {
	gizmo_shown_origin = render_settings.camera_origin
	gizmo_shown_rotation = gizmo_camera_rotation()
	gizmo_shown_screen_plane = g_render_job.screen_plane

	if gizmo_shown_screen_plane.y <= 0 {
		render_width_value, render_height_value := gizmo_render_size()
		aspect_ratio := f32(RENDER_WIDTH) / f32(RENDER_HEIGHT)
		if render_width_value > 0 && render_height_value > 0 {
			aspect_ratio = f32(render_width_value) / f32(render_height_value)
		}
		gizmo_shown_screen_plane = get_screen_plane(aspect_ratio, render_settings.field_of_view_degrees)
	}

	gizmo_shown_valid = true
}

// copy the job camera values as the shown values after a stage publishes to the shown texture. a pending target keeps the shown values until the pending image replaces the shown image. a job start, a running job and a cancelled job never change the shown values, so the gizmo stays on the camera of the image that is on screen.
gizmo_capture_shown_after_publish :: proc(target_is_shown: bool) {
	if target_is_shown {
		gizmo_capture_shown_view()
	}
}

// project one world point to window pixels inside the view viewport rectangle.
// the returned flag is false for points behind the camera or for an invalid view.
// plane coordinates map straight to window pixels through the viewport size.
// no render pixel step sits in between, so x and y use one normalization.
gizmo_view_project_point :: proc(
	view: Gizmo_View,
	world_position: rl.Vector3,
) -> (screen_position: rl.Vector2, in_front: bool) {
	if view.viewport.width <= 0 || view.viewport.height <= 0 {
		return
	}
	if view.screen_plane.y <= 0 || view.screen_plane.z <= 0 {
		return
	}

	// the renderer maps a local ray vector to a world ray vector with a vector and matrix product.
	// the inverse map uses the rotation matrix on the world relative position.
	relative_position := world_position - view.origin
	local_position := l.matrix_mul_vector(view.rotation, relative_position)
	if local_position.y <= 1e-6 {
		return
	}

	plane_x := local_position.x / local_position.y * view.screen_plane.y
	plane_z := local_position.z / local_position.y * view.screen_plane.y
	pixel_x := (plane_x - view.screen_plane.x) / (2 * SCREEN_PLANE_HALF_WIDTH) * view.viewport.width
	pixel_y := (view.screen_plane.z - plane_z) / (2 * view.screen_plane.z) * view.viewport.height
	screen_position = rl.Vector2 {
		view.viewport.x + pixel_x,
		view.viewport.y + pixel_y,
	}
	in_front = true
	return
}

// return the one world length shared by all three axes.
// the length gives the target screen length for an axis across the view.
// it grows with the depth to the origin, so the gizmo size stays stable on screen.
// the length never exceeds three quarters of the depth.
// no endpoint can then cross behind the camera.
gizmo_common_handle_length :: proc(
	view: Gizmo_View,
	local_origin: rl.Vector3,
) -> f32 {
	depth := local_origin.y
	if depth <= 1e-6 || view.screen_plane.z <= 0 || view.viewport.height <= 0 {
		return 0
	}

	// focal scale in window pixels per world unit for a transverse step at this depth.
	focal_pixels_per_unit := view.screen_plane.y * view.viewport.height / (2 * view.screen_plane.z * depth)
	if focal_pixels_per_unit <= 1e-9 || focal_pixels_per_unit != focal_pixels_per_unit {
		return 0
	}

	length_world := GIZMO_HANDLE_LENGTH_PIXELS / focal_pixels_per_unit
	max_length := depth * 0.75
	if length_world > max_length {
		length_world = max_length
	}
	if length_world <= 0 || length_world != length_world || length_world > 1e30 {
		return 0
	}
	return length_world
}

// project the endpoint of one axis at the common world length.
// the endpoint is a real world point on the axis. no direction is invented for a short axis.
// an axis along the view ray projects onto the pivot itself.
// the returned screen vector is the drawn vector divided by the length.
// drag math uses that vector, so the pointer at the drawn endpoint means exactly one handle length.
gizmo_axis_endpoint :: proc(
	view: Gizmo_View,
	origin: rl.Vector3,
	axis_direction: rl.Vector3,
	origin_screen: rl.Vector2,
	length_world: f32,
) -> (endpoint_screen: rl.Vector2, screen_vector: rl.Vector2, valid: bool) {
	if l.length(axis_direction) <= 1e-9 || length_world <= 0 {
		return origin_screen, {}, false
	}

	unit_direction := l.normalize(axis_direction)
	endpoint_screen, valid = gizmo_view_project_point(view, origin + unit_direction * length_world)
	if !valid {
		return origin_screen, {}, false
	}
	return endpoint_screen, (endpoint_screen - origin_screen) / length_world, true
}

// build the gizmo screen geometry for one origin and three axis directions.
// the label overlay reads the endpoints from this geometry. the upstream library draws the handles itself.
gizmo_compute_geometry :: proc(
	view: Gizmo_View,
	origin: rl.Vector3,
	axis_directions: [3]rl.Vector3,
) -> Gizmo_Geometry {
	geometry: Gizmo_Geometry
	geometry.origin_screen, geometry.origin_valid = gizmo_view_project_point(view, origin)
	if !geometry.origin_valid {
		return geometry
	}

	local_origin := l.matrix_mul_vector(view.rotation, origin - view.origin)
	geometry.common_length_world = gizmo_common_handle_length(view, local_origin)

	for axis_index in 0 ..< 3 {
		endpoint_screen, screen_vector, endpoint_valid := gizmo_axis_endpoint(
			view,
			origin,
			axis_directions[axis_index],
			geometry.origin_screen,
			geometry.common_length_world,
		)
		geometry.endpoints_screen[axis_index] = endpoint_screen
		geometry.handle_lengths_world[axis_index] = geometry.common_length_world
		geometry.axis_screen_vectors[axis_index] = screen_vector
		geometry.endpoint_valid[axis_index] = endpoint_valid

		// a short axis stays drawable but cannot start a drag.
		// its pixels belong to the center handle.
		drawn_length: f32 = 0
		if endpoint_valid {
			drawn_length = l.length(endpoint_screen - geometry.origin_screen)
		}
		geometry.axis_hit_valid[axis_index] = endpoint_valid && drawn_length >= GIZMO_MIN_HIT_LENGTH_PIXELS
	}


	return geometry
}

// return two unit vectors that are perpendicular to the given direction and to each other.
gizmo_perpendicular_basis :: proc(direction: rl.Vector3) -> (first: rl.Vector3, second: rl.Vector3) {
	if l.length(direction) <= 1e-9 {
		return {1, 0, 0}, {0, 1, 0}
	}
	normalized_direction := l.normalize(direction)
	reference_direction := rl.Vector3{0, 0, 1}
	if m.abs(normalized_direction.z) > 0.9 {
		reference_direction = {0, 1, 0}
	}
	first = l.normalize(l.cross(reference_direction, normalized_direction))
	second = l.cross(normalized_direction, first)
	return
}

gizmo_point_distance :: proc(first_point: rl.Vector2, second_point: rl.Vector2) -> f32 {
	return l.length(first_point - second_point)
}

// convert one screen position to a world ray direction in the given view. the ray starts at the view origin.
gizmo_view_ray_direction :: proc(
	view: Gizmo_View,
	screen_position: rl.Vector2,
) -> (world_direction: rl.Vector3, valid: bool) {
	if view.viewport.width <= 0 || view.viewport.height <= 0 {
		return
	}
	if view.screen_plane.z <= 0 {
		return
	}

	fraction_x := (screen_position.x - view.viewport.x) / view.viewport.width
	fraction_y := (screen_position.y - view.viewport.y) / view.viewport.height
	plane_x := view.screen_plane.x + fraction_x * 2 * SCREEN_PLANE_HALF_WIDTH
	plane_z := view.screen_plane.z - fraction_y * 2 * view.screen_plane.z

	// build the ray in the same way that the renderer builds primary rays.
	local_direction := l.normalize(rl.Vector3{plane_x, view.screen_plane.y, plane_z})
	world_direction = local_direction * view.rotation
	valid = true
	return
}

// convert a gizmo mode to the matching capability value.
gizmo_mode_capability :: proc(mode: Gizmo_Mode) -> Gizmo_Capability {
	switch mode {
	case .TRANSLATE:
		return .TRANSLATE
	case .ROTATE:
		return .ROTATE
	case .SCALE:
		return .SCALE
	}
	return .TRANSLATE
}

// return the three axis directions for world axes or for local axes of a rotation.
gizmo_axis_directions :: proc(rotation_degrees: rl.Vector3, local_axes: bool) -> [3]rl.Vector3 {
	if !local_axes {
		return { {1, 0, 0}, {0, 1, 0}, {0, 0, 1} }
	}
	rotation_matrix := euler_rotation_matrix(rotation_degrees)
	return {
		l.matrix_mul_vector(rotation_matrix, rl.Vector3{1, 0, 0}),
		l.matrix_mul_vector(rotation_matrix, rl.Vector3{0, 1, 0}),
		l.matrix_mul_vector(rotation_matrix, rl.Vector3{0, 0, 1}),
	}
}

gizmo_axis_color :: proc(axis_index: int, highlighted: bool, dimmed: bool) -> rl.Color {
	color: rl.Color
	switch axis_index {
	case 0:
		color = {229, 72, 91, 255}
	case 1:
		color = {131, 205, 56, 255}
	case 2:
		color = {69, 138, 242, 255}
	case:
		color = rl.WHITE
	}
	if highlighted {
		color = rl.WHITE
	}
	if dimmed {
		color.a = 110
	}
	return color
}

// map one scene vector to the raylib frame.
// the scene frame is x right, y forward, and z up. the raylib frame is x right, y up, and z back.
// the map sends forward to back with a sign flip, so it keeps handedness.
gizmo_map_vector :: proc(vector: rl.Vector3) -> rl.Vector3 {
	return {vector.x, vector.z, -vector.y}
}

// map one raylib vector back to the scene frame. this map is its own kind of inverse.
gizmo_unmap_vector :: proc(vector: rl.Vector3) -> rl.Vector3 {
	return {vector.x, -vector.z, vector.y}
}

// build the rotation matrix of the upstream transform for one scene euler rotation.
// the columns are the images of the raylib basis vectors under the scene rotation, then mapped.
gizmo_rl_rotation_matrix :: proc(rotation_degrees: rl.Vector3) -> l.Matrix3f32 {
	scene_rotation := euler_rotation_matrix(rotation_degrees)
	column_x := gizmo_map_vector(l.matrix_mul_vector(scene_rotation, rl.Vector3{1, 0, 0}))
	column_y := gizmo_map_vector(l.matrix_mul_vector(scene_rotation, rl.Vector3{0, 0, 1}))
	column_z := gizmo_map_vector(-l.matrix_mul_vector(scene_rotation, rl.Vector3{0, 1, 0}))

	// matrix literals fill one row at a time in odin.
	return l.Matrix3f32 {
		column_x.x, column_y.x, column_z.x,
		column_x.y, column_y.y, column_z.y,
		column_x.z, column_y.z, column_z.z,
	}
}

// convert one scene euler rotation to the upstream quaternion.
gizmo_quat_from_euler :: proc(rotation_degrees: rl.Vector3) -> rl.Quaternion {
	return rl.Quaternion(l.quaternion_from_matrix3(gizmo_rl_rotation_matrix(rotation_degrees)))
}

// convert one upstream quaternion back to scene euler angles in degrees.
gizmo_euler_from_quat :: proc(value: rl.Quaternion) -> rl.Vector3 {
	raylib_rotation := l.matrix3_from_quaternion(l.Quaternionf32(value))

	// one matrix index selects one column in odin.
	column_x_raylib := rl.Vector3(raylib_rotation[0])
	column_y_raylib := rl.Vector3(raylib_rotation[1])
	column_z_raylib := rl.Vector3(raylib_rotation[2])
	column_x := gizmo_unmap_vector(column_x_raylib)
	column_y := gizmo_unmap_vector(-column_z_raylib)
	column_z := gizmo_unmap_vector(column_y_raylib)

	// matrix literals fill one row at a time in odin.
	scene_rotation := l.Matrix3f32 {
		column_x.x, column_y.x, column_z.x,
		column_x.y, column_y.y, column_z.y,
		column_x.z, column_y.z, column_z.z,
	}
	angle_z, angle_y, angle_x := l.euler_angles_from_matrix3(scene_rotation, .ZYX)
	return {
		f32(m.to_degrees(angle_x)),
		f32(m.to_degrees(angle_y)),
		f32(m.to_degrees(angle_z)),
	}
}

// wrap one degree angle to the range from -180 to 180.
gizmo_wrap_degrees :: proc(value: f32) -> f32 {
	return value - 360 * f32(m.floor(f64((value + 180) / 360)))
}

// choose the euler triple equivalent to the given one that lies nearest to the reference triple.
// the z-y-x extraction above jumps between equivalent triples when a rotation crosses the middle
// angle branch, so a pure drag about the middle axis suddenly gains large components on the other
// two axes. equivalent triples are generated by the flipped middle angle and by whole turns on any
// component. picking the nearest triple each frame keeps a pure single axis drag on that axis.
gizmo_euler_nearest_alias :: proc(euler: rl.Vector3, reference: rl.Vector3) -> rl.Vector3 {
	candidates := [2]rl.Vector3 {
		{gizmo_wrap_degrees(euler.x), gizmo_wrap_degrees(euler.y), gizmo_wrap_degrees(euler.z)},
		{
			gizmo_wrap_degrees(euler.x + 180),
			gizmo_wrap_degrees(180 - euler.y),
			gizmo_wrap_degrees(euler.z + 180),
		},
	}
	best := candidates[0]
	best_distance := f32(1e30)
	for candidate in candidates {
		adjusted := candidate
		for component_index in 0 ..< 3 {
			turns := m.round(f64((reference[component_index] - adjusted[component_index]) / 360))
			adjusted[component_index] += 360 * f32(turns)
		}
		distance := f32(0)
		for component_index in 0 ..< 3 {
			difference := adjusted[component_index] - reference[component_index]
			distance += difference * difference
		}
		if distance < best_distance {
			best_distance = distance
			best = adjusted
		}
	}
	return best
}

// build the upstream transform for one scene transform.
// scale components swap y and z, because the map swaps the up and forward axes.
gizmo_rl_transform_from :: proc(transform: Gizmo_Transform) -> rl.Transform {
	return rl.Transform {
		translation = gizmo_map_vector(transform.translation),
		rotation = gizmo_quat_from_euler(transform.rotation_degrees),
		scale = {transform.scale.x, transform.scale.z, transform.scale.y},
	}
}

// build one scene transform from the upstream transform after a drag.
// a scale component at or below zero or not a number becomes a small positive value.
gizmo_transform_from_rl :: proc(value: rl.Transform) -> Gizmo_Transform {
	scale := rl.Vector3{value.scale.x, value.scale.z, value.scale.y}
	for component_index in 0 ..< 3 {
		if scale[component_index] <= 0 || scale[component_index] != scale[component_index] {
			scale[component_index] = 0.001
		}
	}
	return Gizmo_Transform {
		translation = gizmo_unmap_vector(value.translation),
		rotation_degrees = gizmo_euler_from_quat(value.rotation),
		scale = scale,
	}
}

// multiply two quaternions in the raylib order. the matrix of the product is the matrix of the first times the matrix of the second.
// the odin quaternion product uses the other order, so this helper states the order that the upstream library uses.
gizmo_quat_mul :: proc(first: l.Quaternionf32, second: l.Quaternionf32) -> l.Quaternionf32 {
	return quaternion(
		w = first.w * second.w - first.x * second.x - first.y * second.y - first.z * second.z,
		x = first.x * second.w + first.w * second.x + first.y * second.z - first.z * second.y,
		y = first.y * second.w - first.x * second.z + first.w * second.y + first.z * second.x,
		z = first.z * second.w + first.x * second.y - first.y * second.x + first.w * second.z,
	)
}

// return the world axis and the angle of the rotation from one quaternion to the next one.
// the axis uses scene coordinates. the angle is in degrees and never exceeds 180.
gizmo_rotation_delta_from_quats :: proc(before: rl.Quaternion, after: rl.Quaternion) -> (axis: rl.Vector3, angle_degrees: f32) {
	before_unit := l.Quaternionf32(before)
	after_unit := l.Quaternionf32(after)
	inverse_before := quaternion(w = before_unit.w, x = -before_unit.x, y = -before_unit.y, z = -before_unit.z)
	delta := gizmo_quat_mul(after_unit, inverse_before)

	if delta.w < 0 {
		delta = -delta
	}

	sine_half := m.sqrt(max(0, 1 - delta.w * delta.w))
	if sine_half <= 1e-6 {
		return {}, 0
	}

	axis_raylib := rl.Vector3{delta.x, delta.y, delta.z} / sine_half
	axis = gizmo_unmap_vector(axis_raylib)
	angle_degrees = f32(m.to_degrees(2 * m.acos(clamp(f64(delta.w), -1, 1))))
	if l.length(axis) <= 1e-9 {
		return {}, 0
	}
	return l.normalize(axis), angle_degrees
}

// return the vertical field of view in degrees for the shown view.
// the scene field of view is the horizontal one. tan of the half vertical angle divides by the render aspect ratio.
gizmo_vertical_fov_degrees :: proc(view: Gizmo_View) -> f32 {
	aspect_ratio := f32(1)
	if view.render_width > 0 && view.render_height > 0 {
		aspect_ratio = f32(view.render_width) / f32(view.render_height)
	}
	if aspect_ratio <= 0 {
		return render_settings.field_of_view_degrees
	}
	tan_half_vertical := m.tan(m.to_radians(f64(render_settings.field_of_view_degrees) / 2)) / f64(aspect_ratio)
	return f32(m.to_degrees(2 * m.atan(tan_half_vertical)))
}

// build the raylib camera for the shown view.
// position, target, and up come from the shown origin and rotation through the frame map.
gizmo_rl_camera :: proc(view: Gizmo_View) -> rl.Camera3D {
	forward := l.normalize(rl.Vector3{0, 1, 0} * view.rotation)
	up := l.normalize(rl.Vector3{0, 0, 1} * view.rotation)
	camera: rl.Camera3D
	camera.position = gizmo_map_vector(view.origin)
	camera.target = camera.position + gizmo_map_vector(forward) * 10
	camera.up = gizmo_map_vector(up)
	camera.fovy = gizmo_vertical_fov_degrees(view)
	camera.projection = .PERSPECTIVE
	return camera
}

// return the upstream size factor that gives the target screen handle length.
// the library scales its size by the camera distance. the screen length formula cancels that distance, so the factor depends on the screen plane and the viewport height only.
gizmo_rl_size_factor :: proc(view: Gizmo_View) -> f32 {
	if view.viewport.height <= 0 || view.screen_plane.y <= 0 || view.screen_plane.z <= 0 {
		return 1.5
	}
	factor := GIZMO_HANDLE_LENGTH_PIXELS * (2 * view.screen_plane.z) / (0.1 * view.viewport.height * view.screen_plane.y)
	if factor <= 0 || factor != factor || factor > 1e30 {
		return 1.5
	}
	return factor
}

// draw the axis labels and the collapsed axis dots for one translate or scale gizmo.
// the upstream library draws the handles but no labels. an end on axis still gets its dot and its label here.
gizmo_draw_labels_and_dots :: proc(view: Gizmo_View, transform: Gizmo_Transform, local_axes: bool, dimmed: bool, highlight_axis: int) {
	axis_directions := gizmo_axis_directions(transform.rotation_degrees, local_axes)
	geometry := gizmo_compute_geometry(view, transform.translation, axis_directions)
	if !geometry.origin_valid {
		return
	}

	origin_screen := geometry.origin_screen

	// collapsed axes draw as colored dots over the center, so they stay visible.
	for axis_index in 0 ..< 3 {
		if !geometry.endpoint_valid[axis_index] {
			continue
		}
		if l.length(geometry.endpoints_screen[axis_index] - origin_screen) >= GIZMO_DOT_THRESHOLD_PIXELS {
			continue
		}
		dot_color := gizmo_axis_color(axis_index, false, dimmed)
		rl.DrawCircleV(geometry.endpoints_screen[axis_index], 5, dot_color)
		rl.DrawCircleLinesV(geometry.endpoints_screen[axis_index], 5, rl.Color{18, 18, 22, 255})
	}

	labels := [3]cstring{"X", "Y", "Z"}

	// every valid endpoint keeps its label.
	// a short axis has no hit area, but the label still draws at its endpoint.
	for axis_index in 0 ..< 3 {
		if !geometry.endpoint_valid[axis_index] {
			continue
		}
		endpoint := geometry.endpoints_screen[axis_index]
		label_color := gizmo_axis_color(axis_index, highlight_axis == axis_index, dimmed)

		if gui_ctx != nil && gui_ctx.default_font.glyphCount > 0 {
			rl.DrawTextEx(gui_ctx.default_font, labels[axis_index], {endpoint.x + 7, endpoint.y - 6}, 14, 1, label_color)
		} else {
			rl.DrawText(labels[axis_index], i32(endpoint.x + 7), i32(endpoint.y - 6), 14, label_color)
		}
	}
}

// draw one translation, rotation, or scale gizmo and change the transform in place.
// editable false draws the gizmo in a dim form and accepts no input.
// interface_blocks_input true prevents a new drag from start events. it records that another interface element owns the mouse.
// all manipulation and handle drawing run in the upstream library. this proc converts the frame, the camera, and the viewport, then maps the result back.
gizmo_draw :: proc(
	transform: ^Gizmo_Transform,
	mode: Gizmo_Mode,
	capabilities: Gizmo_Capabilities,
	local_axes: bool,
	editable: bool,
	interface_blocks_input: bool,
) -> Gizmo_Result {
	result: Gizmo_Result
	result.drag_axis = -1
	result.scale_factor = {1, 1, 1}
	if transform == nil {
		return result
	}
	mode_capability := gizmo_mode_capability(mode)
	if mode_capability not_in capabilities {
		return result
	}

	view := gizmo_current_view()
	mouse_position := rl.GetMousePosition()

	translation_before := transform.translation
	rotation_before := transform.rotation_degrees
	scale_before := transform.scale
	quat_before := gizmo_quat_from_euler(rotation_before)

	was_transforming := gizmo_wrapper_state.transforming

	// cancel a drag when the mode changes or when editing becomes locked.
	if was_transforming && (!editable || gizmo_wrapper_state.mode != mode) {
		GizmoCancelTransform()
		was_transforming = false
	}

	mouse_inside_viewport := mouse_position.x >= view.viewport.x &&
		mouse_position.x < view.viewport.x + view.viewport.width &&
		mouse_position.y >= view.viewport.y &&
		mouse_position.y < view.viewport.y + view.viewport.height

	// an active drag keeps running outside the viewport and over a panel. a new drag needs the pointer inside the viewport with no interface block.
	input_enabled := editable && (!interface_blocks_input || was_transforming) && (mouse_inside_viewport || was_transforming)
	SetGizmoInputEnabled(input_enabled)
	SetGizmoScreenRect(view.viewport.x, view.viewport.y, view.viewport.width, view.viewport.height)
	SetGizmoGlobalAxis({1, 0, 0}, {0, 0, -1}, {0, 1, 0})
	SetGizmoLineWidth(GIZMO_HANDLE_LINE_WIDTH)
	SetGizmoSize(gizmo_rl_size_factor(view))

	dimmed := !editable
	center_color := rl.Color{255, 255, 255, 200}
	if dimmed {
		center_color.a = 110
	}
	SetGizmoColors(
		gizmo_axis_color(0, false, dimmed),
		gizmo_axis_color(1, false, dimmed),
		gizmo_axis_color(2, false, dimmed),
		center_color,
	)

	flags: c.int = 0
	switch mode {
	case .TRANSLATE:
		flags = 1
	case .ROTATE:
		flags = 2
	case .SCALE:
		flags = 4
	}
	if local_axes {
		flags |= 8
	}

	axis_directions := gizmo_axis_directions(transform.rotation_degrees, local_axes)
	geometry := gizmo_compute_geometry(view, transform.translation, axis_directions)

	transforming_now := false
	if geometry.origin_valid && view.viewport.width > 0 && view.viewport.height > 0 {
		gizmo_rl_transform_storage = gizmo_rl_transform_from(transform^)

		camera := gizmo_rl_camera(view)
		rl.BeginMode3D(camera)

		// replace the window aspect projection with the shown render aspect projection.
		// begin mode uses the full window size. the shown image uses the render size inside the viewport rectangle.
		aspect_ratio := f32(1)
		if view.render_width > 0 && view.render_height > 0 {
			aspect_ratio = f32(view.render_width) / f32(view.render_height)
		}
		focal := f32(1 / m.tan(m.to_radians(f64(camera.fovy) / 2)))
		near_plane := f32(0.01)
		far_plane := f32(10000)

		// the gl matrix call takes column major data. the depth term sits in row three, the minus one sits in row four of column three.
		projection_data := [16]f32 {
			focal / aspect_ratio, 0, 0, 0,
			0, focal, 0, 0,
			0, 0, (far_plane + near_plane) / (near_plane - far_plane), -1,
			0, 0, 2 * far_plane * near_plane / (near_plane - far_plane), 0,
		}
		rlgl.MatrixMode(rlgl.PROJECTION)
		rlgl.LoadIdentity()
		rlgl.MultMatrixf(&projection_data[0])
		rlgl.MatrixMode(rlgl.MODELVIEW)

		// the gl viewport origin is at the bottom. flip the rectangle y against the window height.
		viewport_y_bottom := rl.GetRenderHeight() - i32(view.viewport.y) - i32(view.viewport.height)
		rlgl.Viewport(i32(view.viewport.x), viewport_y_bottom, i32(view.viewport.width), i32(view.viewport.height))

		transforming_now = DrawGizmo3D(flags, &gizmo_rl_transform_storage)

		rl.EndMode3D()
		rlgl.Viewport(0, 0, rl.GetRenderWidth(), rl.GetRenderHeight())

		// convert back only after a modifying frame. a plain round trip would rewrite the euler triple on every frame.
		if transforming_now {
			transform^ = gizmo_transform_from_rl(gizmo_rl_transform_storage)
			// keep the euler triple on the branch nearest the frame start, so a pure single axis drag stays on that axis.
			transform.rotation_degrees = gizmo_euler_nearest_alias(transform.rotation_degrees, rotation_before)
		}
	} else {
		// no valid origin means no drag can run. cancel any stale upstream drag.
		GizmoCancelTransform()
	}

	gizmo_wrapper_state.transforming = transforming_now
	gizmo_wrapper_state.mode = mode
	result.dragging = transforming_now
	result.drag_started = transforming_now && !was_transforming

	if transforming_now {
		mask := GizmoActiveAxisMask()
		result.drag_axis = -1
		if mask == 7 {
			result.drag_axis = 3
			if mode == .SCALE {
				result.scale_uniform = true
			}
		} else {
			for axis_index in 0 ..< 3 {
				if mask & (1 << uint(axis_index)) != 0 {
					result.drag_axis = axis_index
					break
				}
			}
		}
	}

	// report the change since the last frame.
	result.translation_delta = transform.translation - translation_before
	if transform.rotation_degrees != rotation_before {
		result.changed = true
	}
	if transform.translation != translation_before {
		result.changed = true
	}
	if mode == .ROTATE && transform.rotation_degrees != rotation_before {
		quat_after := gizmo_quat_from_euler(transform.rotation_degrees)
		result.rotation_axis, result.rotation_delta_degrees = gizmo_rotation_delta_from_quats(quat_before, quat_after)
	}
	if transform.scale != scale_before {
		result.changed = true
		for component_index in 0 ..< 3 {
			if scale_before[component_index] != 0 {
				result.scale_factor[component_index] = transform.scale[component_index] / scale_before[component_index]
			}
		}
	}

	// the upstream library draws no labels. draw the dots and labels here for translate and scale.
	if mode != .ROTATE {
		highlight_axis := -1
		if transforming_now {
			highlight_axis = result.drag_axis
		}
		gizmo_draw_labels_and_dots(view, transform^, local_axes, dimmed, highlight_axis)
	}

	return result
}

// convert a screen position to a world ray direction in the current view.
gizmo_ray_direction :: proc(screen_position: rl.Vector2, viewport_rectangle: rl.Rectangle) -> (world_direction: rl.Vector3, valid: bool) {
	view := gizmo_current_view()
	view.viewport = viewport_rectangle
	return gizmo_view_ray_direction(view, screen_position)
}

// return true while a gizmo drag is active.
gizmo_captures_input :: proc() -> bool {
	return gizmo_wrapper_state.transforming
}

// stop any active gizmo drag without a change.
gizmo_reset :: proc() {
	GizmoCancelTransform()
	SetGizmoInputEnabled(true)
	gizmo_wrapper_state = {}
	gizmo_shown_valid = false
	gizmo_shown_origin = {}
	gizmo_shown_rotation = {}
	gizmo_shown_screen_plane = {}
}
