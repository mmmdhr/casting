package game

// the object inspector for the existing scene objects.
// integrator hooks:
// - call inspector_overlay after the screen texture is drawn and before gui_draw.
// - call inspector_draw inside the orui frame in gui_draw.
// - call inspector_captures_input at the start of gui_update_camera and return early when it returns true.
// - when the renderer is idle, call inspector_apply when inspector_pending returns true. the integrator then calls compile_scene and restarts the renderer.
// - call inspector_shutdown from the gui shutdown path. it resets all inspector and gizmo state.
// all edits go to draft copies. live objects and live materials change only inside inspector_apply.

import "core:fmt"
import m "core:math"
import l "core:math/linalg"
import orui "./orui"
import "core:strings"
import rl "vendor:raylib"

Inspector_Kind :: enum {
	SPHERE,
	CUBE,
	CONE,
	TRIANGLE,
	SURFACE,
	MESH,
}

INSPECTOR_OBJECT_COUNT :: 6 * SCENE_MAX_PER_KIND
INSPECTOR_KIND_ORDER :: [6]Inspector_Kind{.SPHERE, .CUBE, .CONE, .TRIANGLE, .SURFACE, .MESH}
INSPECTOR_OBJ_PATH_BUFFER_SIZE :: 512
INSPECTOR_COLLAPSED_HEIGHT :: 88
INSPECTOR_OUTLINE_POINT_COUNT :: 160

// one draft copy of one scene object. triangle_positions holds the draft vertices for a triangle.
// rotation_degrees and the size fields hold the draft values for the kinds that own those fields.
Inspector_Entry :: struct {
	initialized:       bool,
	has_pending:       bool,
	// true after any transform edit, applied or not. the hot reload
	// snapshot uses it to tell edited entries from untouched ones.
	transform_edited:  bool,
	kind:              Inspector_Kind,
	position:          rl.Vector3,
	rotation_degrees:  rl.Vector3,
	sphere_radius:     f32,
	sphere_uv_projection: Sphere_UV_Projection,
	cone_radius:       f32,
	cone_height:       f32,
	cube_size:         rl.Vector3,
	mesh_scale:        rl.Vector3,
	surface_direction: rl.Vector3,
	triangle_positions: [3]rl.Vector3,
	material:          Material,
}

inspector_entries: [INSPECTOR_OBJECT_COUNT]Inspector_Entry
inspector_selected_kind: Inspector_Kind
inspector_selected_index: int
inspector_has_selection: bool
// the selection holds one object or one light. the light fields are
// valid only when inspector_selected_is_light is true. the object
// fields stay untouched then, so object code keeps its old meaning.
inspector_selected_is_light: bool
inspector_selected_light_index: int
inspector_scene_hover_kind: Inspector_Kind
inspector_scene_hover_index: int
inspector_scene_hover_valid: bool
inspector_scene_hover_is_light: bool
inspector_scene_hover_light_index: int
inspector_list_hover_kind: Inspector_Kind
inspector_list_hover_index: int
inspector_list_hover_valid: bool
inspector_list_hover_is_light: bool
inspector_list_hover_light_index: int
inspector_mode: Gizmo_Mode = .TRANSLATE
inspector_local_axes: bool
inspector_collapsed: bool
inspector_collapsed_applied: bool
inspector_expanded_height: i32 = 440
inspector_window_rectangle: rl.Rectangle
inspector_window_state: Gui_Window
inspector_objects_open: bool = true
inspector_transform_open: bool = true
inspector_material_open: bool = true
inspector_first_frame: bool = true
inspector_outline_buffer: [INSPECTOR_OUTLINE_POINT_COUNT]rl.Vector2

// one add or delete request waits here until the renderer is idle.
// the apply path then changes the live scene, like it does for drafts.
inspector_pending_op_valid: bool
inspector_pending_op_add: bool
inspector_pending_op_kind: Inspector_Kind
inspector_pending_op_index: int
inspector_pending_mesh: Mesh
inspector_pending_mesh_valid: bool

// the last obj pick. the picker writes the path here, then
// the load path parses the file on the gui thread.
inspector_obj_path_buffer: [INSPECTOR_OBJ_PATH_BUFFER_SIZE]u8
inspector_obj_path_length: int

// one draft copy of one light source. the color components hold the
// draft color as floats, so each slider keeps its own stable address.
Inspector_Light_Draft :: struct {
	light: Light,
	red:   f32,
	green: f32,
	blue:  f32,
}

// the draft copy of the live light list. controls in the objects
// section edit only this copy. the apply path copies it to the live
// list while no render job runs. the copy syncs from the live list
// on first use and after an inspector shutdown.
inspector_draft_lights: [SCENE_MAX_PER_KIND]Inspector_Light_Draft
inspector_draft_light_count: int
inspector_lights_draft_ready: bool

inspector_kind_name :: proc(kind: Inspector_Kind) -> string {
	switch kind {
	case .SPHERE:
		return "sphere"
	case .CUBE:
		return "cube"
	case .CONE:
		return "cone"
	case .TRIANGLE:
		return "triangle"
	case .SURFACE:
		return "surface"
	case .MESH:
		return "mesh"
	}
	return "object"
}

// capitalized kind names for interface labels. the log form above stays
// lowercase, because log messages are not interface text.
inspector_kind_display_name :: proc(kind: Inspector_Kind) -> string {
	switch kind {
	case .SPHERE:
		return "Sphere"
	case .CUBE:
		return "Cube"
	case .CONE:
		return "Cone"
	case .TRIANGLE:
		return "Triangle"
	case .SURFACE:
		return "Surface"
	case .MESH:
		return "Mesh"
	}
	return "Object"
}

inspector_kind_count :: proc(kind: Inspector_Kind) -> int {
	switch kind {
	case .SPHERE:
		return sphere_count
	case .CUBE:
		return cube_count
	case .CONE:
		return cone_count
	case .TRIANGLE:
		return triangle_count
	case .SURFACE:
		return surface_count
	case .MESH:
		return mesh_count
	}
	return 0
}

inspector_kind_count_pointer :: proc(kind: Inspector_Kind) -> ^int {
	switch kind {
	case .SPHERE:
		return &sphere_count
	case .CUBE:
		return &cube_count
	case .CONE:
		return &cone_count
	case .TRIANGLE:
		return &triangle_count
	case .SURFACE:
		return &surface_count
	case .MESH:
		return &mesh_count
	}
	return nil
}

// entry slots keep one fixed range per kind. the range start does not
// move when a kind gains or loses objects.
inspector_entry_index :: proc(kind: Inspector_Kind, object_index: int) -> int {
	switch kind {
	case .SPHERE:
		return object_index
	case .CUBE:
		return SCENE_MAX_PER_KIND + object_index
	case .CONE:
		return 2 * SCENE_MAX_PER_KIND + object_index
	case .TRIANGLE:
		return 3 * SCENE_MAX_PER_KIND + object_index
	case .SURFACE:
		return 4 * SCENE_MAX_PER_KIND + object_index
	case .MESH:
		return 5 * SCENE_MAX_PER_KIND + object_index
	}
	return 0
}

inspector_kind_and_index_from_entry :: proc(entry_index: int) -> (kind: Inspector_Kind, object_index: int, valid: bool) {
	if entry_index < 0 || entry_index >= INSPECTOR_OBJECT_COUNT {
		return
	}

	kind_order := INSPECTOR_KIND_ORDER
	kind = kind_order[entry_index / SCENE_MAX_PER_KIND]
	object_index = entry_index % SCENE_MAX_PER_KIND
	valid = object_index < inspector_kind_count(kind)
	return
}

inspector_object_at :: proc(kind: Inspector_Kind, object_index: int) -> GameObjectPtr {
	if object_index < 0 || object_index >= inspector_kind_count(kind) {
		return nil
	}
	switch kind {
	case .SPHERE:
		return &spheres[object_index]
	case .CUBE:
		return &cubes[object_index]
	case .CONE:
		return &cones[object_index]
	case .TRIANGLE:
		return &triangles[object_index]
	case .SURFACE:
		return &surfaces[object_index]
	case .MESH:
		return &meshes[object_index]
	}
	return nil
}

inspector_find_object :: proc(object: GameObjectPtr) -> (kind: Inspector_Kind, object_index: int, found: bool) {
	switch value in object {
	case ^Sphere:
		for current_index in 0 ..< sphere_count {
			if &spheres[current_index] == value {
				return .SPHERE, current_index, true
			}
		}
	case ^Cube:
		for current_index in 0 ..< cube_count {
			if &cubes[current_index] == value {
				return .CUBE, current_index, true
			}
		}
	case ^Cone:
		for current_index in 0 ..< cone_count {
			if &cones[current_index] == value {
				return .CONE, current_index, true
			}
		}
	case ^Triangle:
		for current_index in 0 ..< triangle_count {
			if &triangles[current_index] == value {
				return .TRIANGLE, current_index, true
			}
		}
	case ^Surface:
		for current_index in 0 ..< surface_count {
			if &surfaces[current_index] == value {
				return .SURFACE, current_index, true
			}
		}
	case ^Mesh:
		for current_index in 0 ..< mesh_count {
			if &meshes[current_index] == value {
				return .MESH, current_index, true
			}
		}
	}
	return
}

inspector_live_material_pointer :: proc(object: GameObjectPtr) -> ^Material {
	switch value in object {
	case ^Sphere:
		return &value.mat
	case ^Cube:
		return &value.mat
	case ^Cone:
		return &value.mat
	case ^Triangle:
		return &value.mat
	case ^Surface:
		return &value.mat
	case ^Mesh:
		return &value.mat
	}
	return nil
}

inspector_centroid :: proc(positions: [3]rl.Vector3) -> rl.Vector3 {
	return (positions[0] + positions[1] + positions[2]) / 3
}

inspector_capabilities :: proc(kind: Inspector_Kind) -> Gizmo_Capabilities {
	if kind == .SURFACE {
		return {.TRANSLATE, .ROTATE}
	}
	return {.TRANSLATE, .ROTATE, .SCALE}
}

// copy the live values of one object into its draft entry.
inspector_sync_entry :: proc(entry: ^Inspector_Entry, object: GameObjectPtr) {
	if entry == nil || object == nil {
		return
	}
	entry.material = material_of(object)
	switch value in object {
	case ^Sphere:
		entry.kind = .SPHERE
		entry.position = {value.x, value.y, value.z}
		entry.rotation_degrees = value.rotation
		entry.sphere_radius = value.radius
		entry.sphere_uv_projection = value.uv_projection
	case ^Cube:
		entry.kind = .CUBE
		entry.position = {value.x, value.y, value.z}
		entry.rotation_degrees = value.rotation
		entry.cube_size = value.size
	case ^Cone:
		entry.kind = .CONE
		entry.position = {value.x, value.y, value.z}
		entry.rotation_degrees = value.rotation
		entry.cone_radius = value.radius
		entry.cone_height = value.height
	case ^Triangle:
		entry.kind = .TRIANGLE
		entry.triangle_positions = value.pos
		entry.position = inspector_centroid(value.pos)
	case ^Surface:
		entry.kind = .SURFACE
		entry.position = {value.x, value.y, value.z}
		entry.surface_direction = value.dir
	case ^Mesh:
		entry.kind = .MESH
		entry.position = {value.x, value.y, value.z}
		entry.rotation_degrees = value.rotation
		entry.mesh_scale = value.scale
	}
	entry.initialized = true
	entry.has_pending = false
	entry.transform_edited = false
}

// return the draft entry for one object. the entry is copied from the live object on first use.
inspector_entry_for :: proc(kind: Inspector_Kind, object_index: int) -> ^Inspector_Entry {
	object := inspector_object_at(kind, object_index)
	if object == nil {
		return nil
	}
	entry_index := inspector_entry_index(kind, object_index)
	if entry_index < 0 || entry_index >= INSPECTOR_OBJECT_COUNT {
		return nil
	}
	entry := &inspector_entries[entry_index]
	if !entry.initialized {
		inspector_sync_entry(entry, object)
	}
	return entry
}

inspector_selected_entry :: proc() -> ^Inspector_Entry {
	if !inspector_has_selection || inspector_selected_is_light {
		return nil
	}
	return inspector_entry_for(inspector_selected_kind, inspector_selected_index)
}

// return true when the selection holds a scene object, not a light.
inspector_has_object_selection :: proc() -> bool {
	return inspector_has_selection && !inspector_selected_is_light
}

inspector_select :: proc(kind: Inspector_Kind, object_index: int) {
	if inspector_object_at(kind, object_index) == nil {
		return
	}
	inspector_selected_kind = kind
	inspector_selected_index = object_index
	inspector_has_selection = true
	inspector_selected_is_light = false
	_ = inspector_entry_for(kind, object_index)
}

inspector_clear_selection :: proc() {
	inspector_has_selection = false
	inspector_selected_is_light = false
}

// return the draft light for one draft index. the draft list owns the
// index, because the list rows and sliders edit the draft list.
inspector_draft_light_at :: proc(light_index: int) -> ^Inspector_Light_Draft {
	if !inspector_lights_draft_ready {
		inspector_sync_lights_draft()
	}
	if light_index < 0 || light_index >= inspector_draft_light_count {
		return nil
	}
	return &inspector_draft_lights[light_index]
}

// select one draft light. an out of range index changes nothing.
inspector_select_light :: proc(light_index: int) {
	if inspector_draft_light_at(light_index) == nil {
		return
	}
	inspector_has_selection = true
	inspector_selected_is_light = true
	inspector_selected_light_index = light_index
}

// return true when the parameter controls of one draft source may
// show. only the selected source shows controls, like the transform
// and material sections show only for a selected object.
inspector_light_controls_visible :: proc(light_index: int) -> bool {
	return inspector_has_selection && inspector_selected_is_light &&
		inspector_selected_light_index == light_index &&
		inspector_draft_light_at(light_index) != nil
}

// return the selected draft light, or nil for an object selection.
inspector_selected_draft_light :: proc() -> ^Inspector_Light_Draft {
	if inspector_has_selection && inspector_selected_is_light {
		return inspector_draft_light_at(inspector_selected_light_index)
	}
	return nil
}

// place a new object in front of the live camera. the grid offset keeps
// repeated adds apart. a surface keeps the floor height of the first surface.
inspector_new_object_position :: proc(kind: Inspector_Kind) -> rl.Vector3 {
	pitch := f32(m.to_radians(render_settings.camera_pitch_degrees))
	yaw := f32(m.to_radians(render_settings.camera_rotation_degrees))
	camera_rotation := l.matrix3_from_euler_angles_xz(pitch, yaw)
	forward_direction := rl.Vector3{0, 1, 0} * camera_rotation
	right_direction := rl.Vector3{1, 0, 0} * camera_rotation
	up_direction := rl.Vector3{0, 0, 1} * camera_rotation

	count := inspector_kind_count(kind)
	column := count % 5 - 2
	row := (count / 5) % 3 - 1
	position := render_settings.camera_origin + forward_direction * 8
	position += right_direction * f32(column) * 2
	if kind == .SURFACE {
		position.z = -1
	} else {
		position += up_direction * f32(row) * 2
	}
	return position
}

// append one live object of one kind and select it. the caller must not
// run this while a render job reads the scene. the pending op path does that.
inspector_add_object :: proc(kind: Inspector_Kind) -> (object_index: int, ok: bool) {
	count_pointer := inspector_kind_count_pointer(kind)
	if count_pointer == nil || count_pointer^ >= SCENE_MAX_PER_KIND {
		scene_log(.WARNING, fmt.tprintf("scene full: no room for a new %s", inspector_kind_name(kind)))
		return
	}

	object_index = count_pointer^
	position := inspector_new_object_position(kind)
	switch kind {
	case .SPHERE:
		value := &spheres[object_index]
		value^ = {}
		value.x, value.y, value.z = position.x, position.y, position.z
		value.mat = {phong_exp = 100, shader = Plain_Color_Shader{rl.BLUE}}
		value.radius = 1
		value.uv_projection = .ORTHOGRAPHIC
	case .CUBE:
		value := &cubes[object_index]
		value^ = {}
		value.x, value.y, value.z = position.x, position.y, position.z
		value.mat = {phong_exp = 60, shader = Plain_Color_Shader{rl.GREEN}}
		value.size = {1, 1, 1}
	case .CONE:
		value := &cones[object_index]
		value^ = {}
		value.x, value.y, value.z = position.x, position.y, position.z
		value.mat = {
			phong_exp = 60,
			shader    = Checkerboard_Shader{rl.ORANGE, rl.BROWN, 6, {0, 0}, .EQUIRECTANGULAR, {1, 1}},
		}
		value.radius = 0.7
		value.height = 1.5
	case .TRIANGLE:
		value := &triangles[object_index]
		value^ = {}
		value.mat = {phong_exp = 100, shader = Plain_Color_Shader{rl.RED}}
		value.pos = {
			position + rl.Vector3{0, -0.7, -0.7},
			position + rl.Vector3{0, 0.7, -0.7},
			position + rl.Vector3{0, 0, 0.7},
		}
	case .SURFACE:
		value := &surfaces[object_index]
		value^ = {}
		value.x, value.y, value.z = position.x, position.y, position.z
		value.mat = {phong_exp = 200, shader = Plain_Color_Shader{rl.GRAY}}
		value.dir = {0, 0, 1}
	case .MESH:
		value := &meshes[object_index]
		value^ = {}
		value.x, value.y, value.z = position.x, position.y, position.z
		value.mat = {phong_exp = 100, shader = Plain_Color_Shader{rl.PURPLE}}
		value.scale = {1, 1, 1}
	}
	count_pointer^ += 1

	entry_index := inspector_entry_index(kind, object_index)
	inspector_entries[entry_index] = {}
	inspector_sync_entry(&inspector_entries[entry_index], inspector_object_at(kind, object_index))
	inspector_scene_hover_valid = false
	inspector_list_hover_valid = false
	inspector_select(kind, object_index)
	ok = true
	return
}

// append one parsed mesh and select it. the lists move into
// the live object. on failure the lists are freed here.
inspector_add_mesh_object :: proc(data: Mesh) -> (object_index: int, ok: bool) {
	parsed := data
	if mesh_count >= SCENE_MAX_PER_KIND {
		scene_log(.WARNING, "scene full: no room for a new mesh")
		mesh_free_data(&parsed)
		return
	}

	object_index = mesh_count
	position := inspector_new_object_position(.MESH)
	value := &meshes[object_index]
	value^ = {}
	value.x, value.y, value.z = position.x, position.y, position.z
	value.mat = {phong_exp = 100, shader = Plain_Color_Shader{rl.PURPLE}}
	value.scale = {1, 1, 1}
	value.source_path = parsed.source_path
	value.verts = parsed.verts
	value.uvs = parsed.uvs
	value.norms = parsed.norms
	value.faces = parsed.faces
	mesh_count += 1

	entry_index := inspector_entry_index(.MESH, object_index)
	inspector_entries[entry_index] = {}
	inspector_sync_entry(&inspector_entries[entry_index], inspector_object_at(.MESH, object_index))
	inspector_scene_hover_valid = false
	inspector_list_hover_valid = false
	inspector_select(.MESH, object_index)
	ok = true
	return
}

// remove one live object. later objects of the same kind move down one
// index, with their draft entries. the caller must not run this while a
// render job reads the scene. the pending op path does that.
inspector_delete_object :: proc(kind: Inspector_Kind, object_index: int) -> bool {
	count_pointer := inspector_kind_count_pointer(kind)
	if count_pointer == nil || object_index < 0 || object_index >= count_pointer^ {
		return false
	}

	count_before := count_pointer^
	deleted_object := inspector_object_at(kind, object_index)
	if live_material := inspector_live_material_pointer(deleted_object); live_material != nil {
		material_unbind_texture(live_material)
	}

	if kind == .MESH {
		mesh_free_data(&meshes[object_index])
	}

	// material slots point at entry addresses. drop the slots of the
	// deleted entry and of every entry that moves down below.
	for moved_index in object_index ..< count_before {
		moved_entry_index := inspector_entry_index(kind, moved_index)
		material_editor_drop_material(&inspector_entries[moved_entry_index].material)
	}

	switch kind {
	case .SPHERE:
		for move_index in object_index + 1 ..< count_before {
			spheres[move_index - 1] = spheres[move_index]
		}
		spheres[count_before - 1] = {}
	case .CUBE:
		for move_index in object_index + 1 ..< count_before {
			cubes[move_index - 1] = cubes[move_index]
		}
		cubes[count_before - 1] = {}
	case .CONE:
		for move_index in object_index + 1 ..< count_before {
			cones[move_index - 1] = cones[move_index]
		}
		cones[count_before - 1] = {}
	case .TRIANGLE:
		for move_index in object_index + 1 ..< count_before {
			triangles[move_index - 1] = triangles[move_index]
		}
		triangles[count_before - 1] = {}
	case .SURFACE:
		for move_index in object_index + 1 ..< count_before {
			surfaces[move_index - 1] = surfaces[move_index]
		}
		surfaces[count_before - 1] = {}
	case .MESH:
		for move_index in object_index + 1 ..< count_before {
			meshes[move_index - 1] = meshes[move_index]
		}
		meshes[count_before - 1] = {}
	}

	for move_index in object_index + 1 ..< count_before {
		inspector_entries[inspector_entry_index(kind, move_index - 1)] =
			inspector_entries[inspector_entry_index(kind, move_index)]
	}
	inspector_entries[inspector_entry_index(kind, count_before - 1)] = {}
	count_pointer^ -= 1

	inspector_scene_hover_valid = false
	inspector_list_hover_valid = false
	gizmo_reset()
	if inspector_has_object_selection() && inspector_selected_kind == kind {
		// keep the selection on the object that took the deleted place.
		// the last object selects the new last one. an empty kind clears it.
		if count_pointer^ > 0 {
			next_index := min(object_index, count_pointer^ - 1)
			inspector_select(kind, next_index)
		} else {
			inspector_clear_selection()
		}
	}
	return true
}

inspector_queue_add :: proc(kind: Inspector_Kind) -> bool {
	if inspector_pending_op_valid {
		scene_log(.WARNING, "add ignored: a scene change is already pending")
		return false
	}

	inspector_pending_op_valid = true
	inspector_pending_op_add = true
	inspector_pending_op_kind = kind
	inspector_pending_op_index = 0
	inspector_pending_mesh_valid = false
	return true
}

// queue one parsed mesh for the idle apply path. the queue
// takes the lists. on failure the caller lists stay freed here.
inspector_queue_add_mesh :: proc(data: Mesh) -> bool {
	parsed := data
	if inspector_pending_op_valid {
		scene_log(.WARNING, "add ignored: a scene change is already pending")
		mesh_free_data(&parsed)
		return false
	}

	inspector_pending_op_valid = true
	inspector_pending_op_add = true
	inspector_pending_op_kind = .MESH
	inspector_pending_op_index = 0
	inspector_pending_mesh = parsed
	inspector_pending_mesh_valid = true
	return true
}

inspector_queue_delete_selected :: proc() -> bool {
	if !inspector_has_object_selection() || inspector_object_at(inspector_selected_kind, inspector_selected_index) == nil {
		return false
	}
	if inspector_pending_op_valid {
		scene_log(.WARNING, "delete ignored: a scene change is already pending")
		return false
	}

	inspector_pending_op_valid = true
	inspector_pending_op_add = false
	inspector_pending_op_kind = inspector_selected_kind
	inspector_pending_op_index = inspector_selected_index
	return true
}

// run the queued add or delete now. the apply path calls this only
// while the renderer is idle, so no worker reads a changing scene.
inspector_apply_pending_op :: proc() -> bool {
	if !inspector_pending_op_valid {
		return false
	}

	pending_add := inspector_pending_op_add
	pending_kind := inspector_pending_op_kind
	pending_index := inspector_pending_op_index
	pending_mesh := inspector_pending_mesh
	pending_mesh_valid := inspector_pending_mesh_valid
	inspector_pending_op_valid = false
	inspector_pending_mesh = {}
	inspector_pending_mesh_valid = false

	changed := false
	changed_index := pending_index
	if pending_add && pending_kind == .MESH && pending_mesh_valid {
		changed_index, changed = inspector_add_mesh_object(pending_mesh)
	} else if pending_add {
		if pending_mesh_valid {
			mesh_free_data(&pending_mesh)
		}
		changed_index, changed = inspector_add_object(pending_kind)
	} else {
		if pending_mesh_valid {
			mesh_free_data(&pending_mesh)
		}
		changed = inspector_delete_object(pending_kind, pending_index)
	}
	if changed {
		scene_log(
			.INFO,
			fmt.tprintf(
				"%s %s %d",
				pending_add ? "added" : "deleted",
				inspector_kind_name(pending_kind),
				changed_index,
			),
		)
	}
	return changed
}

// make one draft entry from one live source.
inspector_light_draft_from :: proc(light: Light) -> Inspector_Light_Draft {
	col := get_light_col(light)
	return {light = light, red = f32(col.r), green = f32(col.g), blue = f32(col.b)}
}

// make one live source from one draft entry. the alpha byte of the
// stored color stays, because light color has no alpha control.
inspector_light_from_draft :: proc(draft: ^Inspector_Light_Draft) -> Light {
	light := draft.light
	switch &source in light {
	case PointLight:
		source.col.r = u8(clamp(draft.red, 0, 255))
		source.col.g = u8(clamp(draft.green, 0, 255))
		source.col.b = u8(clamp(draft.blue, 0, 255))
	case DirectionalLight:
		source.col.r = u8(clamp(draft.red, 0, 255))
		source.col.g = u8(clamp(draft.green, 0, 255))
		source.col.b = u8(clamp(draft.blue, 0, 255))
	}
	return light
}

// copy the live light list to the draft list. this is the revert
// point for light edits: a shutdown clears the ready flag, so the
// next use copies the live values again.
inspector_sync_lights_draft :: proc() {
	inspector_draft_light_count = clamp(light_count, 0, SCENE_MAX_PER_KIND)
	inspector_draft_lights = {}
	for draft_index in 0 ..< inspector_draft_light_count {
		inspector_draft_lights[draft_index] = inspector_light_draft_from(lights[draft_index])
	}
	inspector_lights_draft_ready = true
}

inspector_lights_differ :: proc() -> bool {
	if !inspector_lights_draft_ready {
		inspector_sync_lights_draft()
	}

	if inspector_draft_light_count != light_count {
		return true
	}

	for draft_index in 0 ..< inspector_draft_light_count {
		if inspector_light_from_draft(&inspector_draft_lights[draft_index]) != lights[draft_index] {
			return true
		}
	}

	return false
}

// copy the draft light list to the live list. the caller runs this
// only while no render job reads the scene.
inspector_apply_lights :: proc() {
	draft_count := clamp(inspector_draft_light_count, 0, SCENE_MAX_PER_KIND)
	for draft_index in 0 ..< draft_count {
		lights[draft_index] = inspector_light_from_draft(&inspector_draft_lights[draft_index])
	}
	for stale_index in draft_count ..< SCENE_MAX_PER_KIND {
		lights[stale_index] = {}
	}
	light_count = draft_count

	// directional sources also feed the ground bounce in the ambient
	// cube. rebuild it now, before the restarted render reads it.
	compile_ambient_cube()
	scene_log(.INFO, fmt.tprintf("lights applied: %d sources", light_count))
}

// return true when one draft source differs from the live source at
// the same index, or when the live list has no such index.
inspector_light_has_pending :: proc(light_index: int) -> bool {
	draft := inspector_draft_light_at(light_index)
	if draft == nil {
		return false
	}
	if light_index >= light_count {
		return true
	}
	return inspector_light_from_draft(draft) != lights[light_index]
}

// return the viewport anchor of one source. a point source uses its
// position. a directional source has no position, so the origin is
// its marker anchor. the anchor only places the marker and gizmo.
// it never feeds directional shading.
inspector_light_anchor :: proc(light: Light) -> rl.Vector3 {
	switch source in light {
	case PointLight:
		return {source.x, source.y, source.z}
	case DirectionalLight:
		return {}
	}
	return {}
}

// return the direction a directional source shines. the stored
// rotation gives the direction to the light, so shining is its
// negation.
inspector_light_shine_direction :: proc(light: Light) -> (direction: rl.Vector3, valid: bool) {
	if source, ok := light.(DirectionalLight); ok {
		return -euler_to_direction(source.rotation), true
	}
	return {}, false
}

// return the gizmo modes one source supports. a point can move. a
// directional can turn. the gizmo draw call ignores other modes.
inspector_light_capabilities :: proc(light: Light) -> Gizmo_Capabilities {
	switch light in light {
	case PointLight:
		return {.TRANSLATE}
	case DirectionalLight:
		return {.ROTATE}
	}
	return {}
}

inspector_light_gizmo_transform :: proc(draft: ^Inspector_Light_Draft) -> Gizmo_Transform {
	transform: Gizmo_Transform
	transform.scale = {1, 1, 1}
	transform.translation = inspector_light_anchor(draft.light)
	if source, ok := draft.light.(DirectionalLight); ok {
		transform.rotation_degrees = source.rotation
	}
	return transform
}

// copy a gizmo result into one draft source. a point stores the new
// position. a directional stores the new rotation. the draft apply
// path then writes the live light list while the renderer is idle.
inspector_apply_light_gizmo_result :: proc(draft: ^Inspector_Light_Draft, transform: Gizmo_Transform, result: Gizmo_Result) {
	if draft == nil || !result.changed {
		return
	}
	switch &source in draft.light {
	case PointLight:
		if inspector_mode == .TRANSLATE {
			source.x = transform.translation.x
			source.y = transform.translation.y
			source.z = transform.translation.z
		}
	case DirectionalLight:
		if inspector_mode == .ROTATE {
			source.rotation = transform.rotation_degrees
		}
	}
}

// append one source to the draft list only.
inspector_add_draft_light :: proc(light: Light) {
	if !inspector_lights_draft_ready {
		inspector_sync_lights_draft()
	}

	if inspector_draft_light_count >= SCENE_MAX_PER_KIND {
		scene_log(
			.WARNING,
			fmt.tprintf("light limit reached: %d sources", SCENE_MAX_PER_KIND),
		)
		return
	}

	inspector_draft_lights[inspector_draft_light_count] = inspector_light_draft_from(light)
	inspector_draft_light_count += 1
	inspector_select_light(inspector_draft_light_count - 1)
}

// remove one source from the draft list only. the selection follows
// the same rule as objects: the source that takes the deleted place,
// else the new last source, else no selection.
inspector_delete_draft_light :: proc(index: int) {
	if index < 0 || index >= inspector_draft_light_count {
		return
	}

	for move_index in index + 1 ..< inspector_draft_light_count {
		inspector_draft_lights[move_index - 1] = inspector_draft_lights[move_index]
	}
	inspector_draft_lights[inspector_draft_light_count - 1] = {}
	inspector_draft_light_count -= 1

	if inspector_has_selection && inspector_selected_is_light {
		gizmo_reset()
		if inspector_selected_light_index > index {
			inspector_selected_light_index -= 1
		} else if inspector_selected_light_index == index {
			if inspector_draft_light_count > 0 {
				inspector_select_light(min(index, inspector_draft_light_count - 1))
			} else {
				inspector_clear_selection()
			}
		}
	}
}

// drop every draft, the selection, and the hover state. the preset
// apply path calls this after the live scene changes, so no draft
// entry points at an object of the old preset. the light drafts
// resync from the live list on next use.
inspector_reset_for_scene :: proc() {
	gizmo_reset()

	for &entry in inspector_entries {
		if entry.initialized {
			material_editor_drop_material(&entry.material)
		}
		entry = {}
	}

	inspector_selected_kind = .SPHERE
	inspector_selected_index = 0
	inspector_has_selection = false
	inspector_selected_is_light = false
	inspector_selected_light_index = 0
	inspector_scene_hover_valid = false
	inspector_scene_hover_is_light = false
	inspector_list_hover_valid = false
	inspector_list_hover_is_light = false

	inspector_pending_op_valid = false
	inspector_pending_op_add = false
	inspector_pending_op_kind = .SPHERE
	inspector_pending_op_index = 0
	if inspector_pending_mesh_valid {
		mesh_free_data(&inspector_pending_mesh)
	}
	inspector_pending_mesh = {}
	inspector_pending_mesh_valid = false

	inspector_draft_lights = {}
	inspector_draft_light_count = 0
	inspector_lights_draft_ready = false
}

// reset all inspector and gizmo state. the integrator calls this from the gui shutdown path, for example beside gui_shutdown.
inspector_shutdown :: proc() {
	gizmo_reset()
	material_editor_shutdown()

	for &entry in inspector_entries {
		entry = {}
	}
	for &point in inspector_outline_buffer {
		point = {}
	}

	inspector_selected_kind = .SPHERE
	inspector_selected_index = 0
	inspector_has_selection = false
	inspector_selected_is_light = false
	inspector_selected_light_index = 0
	inspector_scene_hover_kind = .SPHERE
	inspector_scene_hover_index = 0
	inspector_scene_hover_valid = false
	inspector_scene_hover_is_light = false
	inspector_scene_hover_light_index = 0
	inspector_list_hover_kind = .SPHERE
	inspector_list_hover_index = 0
	inspector_list_hover_valid = false
	inspector_list_hover_is_light = false
	inspector_list_hover_light_index = 0
	inspector_mode = .TRANSLATE
	inspector_local_axes = false
	inspector_collapsed = false
	inspector_collapsed_applied = false
	inspector_expanded_height = 440
	inspector_window_rectangle = {}
	inspector_window_state = {}
	inspector_objects_open = true
	inspector_transform_open = true
	inspector_material_open = true
	inspector_first_frame = true
	inspector_pending_op_valid = false
	inspector_pending_op_add = false
	inspector_pending_op_kind = .SPHERE
	inspector_pending_op_index = 0
	if inspector_pending_mesh_valid {
		mesh_free_data(&inspector_pending_mesh)
	}
	inspector_pending_mesh = {}
	inspector_pending_mesh_valid = false
	inspector_obj_path_buffer = {}
	inspector_obj_path_length = 0
	inspector_draft_lights = {}
	inspector_draft_light_count = 0
	inspector_lights_draft_ready = false
}

inspector_mouse_over_window :: proc() -> bool {
	if inspector_window_rectangle.width <= 0 || inspector_window_rectangle.height <= 0 {
		return false
	}
	mouse_position := rl.GetMousePosition()
	return mouse_position.x >= inspector_window_rectangle.x &&
		mouse_position.x < inspector_window_rectangle.x + inspector_window_rectangle.width &&
		mouse_position.y >= inspector_window_rectangle.y &&
		mouse_position.y < inspector_window_rectangle.y + inspector_window_rectangle.height
}

// return true when the camera must ignore input because the inspector or a gizmo drag owns the mouse or the keyboard focus.
inspector_captures_input :: proc() -> bool {
	if gizmo_captures_input() {
		return true
	}
	if (gui_ctx != nil && gui_ctx.focus_id != 0) || material_editor_typing() {
		return true
	}
	return inspector_mouse_over_window()
}

inspector_project_point :: proc(world_position: rl.Vector3) -> (screen_position: rl.Vector2, in_front: bool) {
	return gizmo_view_project_point(gizmo_current_view(), world_position)
}

// build a draft aware copy of one object and test one ray against it. this uses one ray per object and never traces a full frame.
inspector_intersection_for :: proc(kind: Inspector_Kind, object_index: int, ray_origin: rl.Vector3, ray_direction: rl.Vector3) -> Intersection {
	entry := inspector_entry_for(kind, object_index)
	use_draft := entry != nil && entry.has_pending
	switch kind {
	case .SPHERE:
		value := spheres[object_index]
		if use_draft {
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.radius = entry.sphere_radius
			value.rotation = entry.rotation_degrees
			value.uv_projection = entry.sphere_uv_projection
			value.rotation_matrix = euler_rotation_matrix(entry.rotation_degrees)
		}
		return ray_intersects_sphere(value, ray_origin, ray_direction)
	case .CUBE:
		value := cubes[object_index]
		if use_draft {
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.size = entry.cube_size
			value.rotation = entry.rotation_degrees
			value.rotation_matrix = euler_rotation_matrix(entry.rotation_degrees)
		}
		return ray_intersects_cube(value, ray_origin, ray_direction)
	case .CONE:
		value := cones[object_index]
		if use_draft {
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.radius = entry.cone_radius
			value.height = entry.cone_height
			value.rotation = entry.rotation_degrees
			value.rotation_matrix = euler_rotation_matrix(entry.rotation_degrees)
		}
		return ray_intersects_cone(value, ray_origin, ray_direction)
	case .TRIANGLE:
		value := triangles[object_index]
		if use_draft {
			value.pos = entry.triangle_positions
			value.edge_b = value.pos[1] - value.pos[0]
			value.edge_c = value.pos[2] - value.pos[0]
			value.edge_b_length = l.length(value.edge_b)
			value.edge_c_length = l.length(value.edge_c)
			if value.edge_b_length > 1e-9 && value.edge_c_length > 1e-9 {
				cross_value := l.cross(value.edge_b, value.edge_c)
				if l.length(cross_value) > 1e-9 {
					value.normal = l.normalize(cross_value)
				} else {
					value.normal = {0, 0, 1}
				}
			} else {
				value.normal = {0, 0, 1}
			}
		}
		return ray_intersects_triangle(value, ray_origin, ray_direction)
	case .SURFACE:
		value := surfaces[object_index]
		if use_draft {
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			if l.length(entry.surface_direction) > 1e-9 {
				value.dir = l.normalize(entry.surface_direction)
			}
			normal := l.normalize(value.dir)
			reference_axis := rl.Vector3{0, 0, 1}
			if m.abs(normal.z) > 0.999 {
				reference_axis = {0, 1, 0}
			}
			value.tangent = l.normalize(l.cross(reference_axis, normal))
			value.bitangent = l.cross(normal, value.tangent)
		}
		return ray_intersects_surface(value, ray_origin, ray_direction)
	case .MESH:
		value := meshes[object_index]
		if use_draft {
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.rotation = entry.rotation_degrees
			value.scale = entry.mesh_scale
			value.rotation_matrix = euler_rotation_matrix(entry.rotation_degrees)
		}
		return ray_intersects_mesh(value, ray_origin, ray_direction)
	}
	return NO_INTERSECTION
}

// pick the nearest object for one screen position with one ray.
inspector_pick_at :: proc(screen_position: rl.Vector2) -> (kind: Inspector_Kind, object_index: int, found: bool) {
	viewport_rectangle := viewport_rect()
	if viewport_rectangle.width <= 0 || viewport_rectangle.height <= 0 {
		return
	}
	if screen_position.x < viewport_rectangle.x ||
		screen_position.x >= viewport_rectangle.x + viewport_rectangle.width ||
		screen_position.y < viewport_rectangle.y ||
		screen_position.y >= viewport_rectangle.y + viewport_rectangle.height {
		return
	}
	ray_direction, ray_valid := gizmo_ray_direction(screen_position, viewport_rectangle)
	if !ray_valid {
		return
	}
	best_distance: f32 = 1e30
	for current_kind in INSPECTOR_KIND_ORDER {
		for current_index in 0 ..< inspector_kind_count(current_kind) {
			hit := inspector_intersection_for(current_kind, current_index, render_settings.camera_origin, ray_direction)
			if hit.dist >= 0 && hit.dist < best_distance {
				best_distance = hit.dist
				kind = current_kind
				object_index = current_index
				found = true
			}
		}
	}
	return
}

inspector_cross_value :: proc(first_point: rl.Vector2, second_point: rl.Vector2, third_point: rl.Vector2) -> f32 {
	return (second_point.x - first_point.x) * (third_point.y - first_point.y) -
		(second_point.y - first_point.y) * (third_point.x - first_point.x)
}

// build the convex hull of screen points. the hull is the silhouette of a convex object.
inspector_convex_hull :: proc(input_points: []rl.Vector2, output_points: []rl.Vector2) -> int {
	if len(input_points) == 0 || len(output_points) == 0 {
		return 0
	}
	sorted_points: [INSPECTOR_OUTLINE_POINT_COUNT]rl.Vector2
	sorted_count := min(len(input_points), INSPECTOR_OUTLINE_POINT_COUNT)
	for point_index in 0 ..< sorted_count {
		sorted_points[point_index] = input_points[point_index]
	}

	// insertion sort by x position and then by y position. the point counts are small.
	for unsorted_index in 1 ..< sorted_count {
		insert_point := sorted_points[unsorted_index]
		move_index := unsorted_index - 1
		for move_index >= 0 &&
			(sorted_points[move_index].x > insert_point.x ||
				(sorted_points[move_index].x == insert_point.x && sorted_points[move_index].y > insert_point.y)) {
			sorted_points[move_index + 1] = sorted_points[move_index]
			move_index -= 1
		}
		sorted_points[move_index + 1] = insert_point
	}

	// remove exact duplicate points.
	unique_count := 0
	for sorted_index in 0 ..< sorted_count {
		if unique_count == 0 || sorted_points[sorted_index] != sorted_points[unique_count - 1] {
			sorted_points[unique_count] = sorted_points[sorted_index]
			unique_count += 1
		}
	}
	if unique_count < 3 {
		copy_count := min(unique_count, len(output_points))
		for point_index in 0 ..< copy_count {
			output_points[point_index] = sorted_points[point_index]
		}
		return copy_count
	}

	hull_points: [2 * INSPECTOR_OUTLINE_POINT_COUNT]rl.Vector2
	hull_count := 0
	for sorted_index in 0 ..< unique_count {
		point := sorted_points[sorted_index]
		for hull_count >= 2 &&
			inspector_cross_value(hull_points[hull_count - 2], hull_points[hull_count - 1], point) <= 0 {
			hull_count -= 1
		}
		hull_points[hull_count] = point
		hull_count += 1
	}
	lower_end := hull_count
	for reverse_index := unique_count - 2; reverse_index >= 0; reverse_index -= 1 {
		point := sorted_points[reverse_index]
		for hull_count > lower_end &&
			inspector_cross_value(hull_points[hull_count - 2], hull_points[hull_count - 1], point) <= 0 {
			hull_count -= 1
		}
		hull_points[hull_count] = point
		hull_count += 1
	}
	result_count := hull_count - 1
	copy_count := min(result_count, len(output_points))
	for point_index in 0 ..< copy_count {
		output_points[point_index] = hull_points[point_index]
	}
	return copy_count
}

// clip a world polygon against one camera side plane. the kept side has a nonnegative plane value.
inspector_clip_polygon_plane :: proc(
	input_points: []rl.Vector3,
	output_points: []rl.Vector3,
	camera_origin: rl.Vector3,
	plane_normal: rl.Vector3,
) -> int {
	if len(input_points) == 0 {
		return 0
	}
	output_count := 0
	for point_index in 0 ..< len(input_points) {
		current_point := input_points[point_index]
		previous_index := point_index - 1
		if previous_index < 0 {
			previous_index = len(input_points) - 1
		}
		previous_point := input_points[previous_index]
		current_value := l.dot(plane_normal, current_point - camera_origin)
		previous_value := l.dot(plane_normal, previous_point - camera_origin)
		current_inside := current_value >= 0
		previous_inside := previous_value >= 0
		if current_inside != previous_inside {
			denominator := previous_value - current_value
			if m.abs(denominator) > 1e-12 && output_count < len(output_points) {
				fraction := previous_value / denominator
				output_points[output_count] = previous_point + (current_point - previous_point) * fraction
				output_count += 1
			}
		}
		if current_inside && output_count < len(output_points) {
			output_points[output_count] = current_point
			output_count += 1
		}
	}
	return output_count
}

// build the screen outline points for a surface from one view. a live camera move cannot change the points. the world polygon is a large square on the plane. camera side planes clip the square to the view frustum.
inspector_surface_outline_points_for_view :: proc(view: Gizmo_View, position: rl.Vector3, surface_direction: rl.Vector3, output_points: []rl.Vector2) -> int {
	if l.length(surface_direction) <= 1e-9 {
		return 0
	}
	normal := l.normalize(surface_direction)
	reference_axis := rl.Vector3{0, 0, 1}
	if m.abs(normal.z) > 0.999 {
		reference_axis = {0, 1, 0}
	}
	tangent := l.normalize(l.cross(reference_axis, normal))
	bitangent := l.cross(normal, tangent)

	screen_plane := view.screen_plane
	horizontal_factor := SCREEN_PLANE_HALF_WIDTH / screen_plane.y
	vertical_factor := screen_plane.z / screen_plane.y

	camera_rotation := view.rotation
	right_direction := rl.Vector3{1, 0, 0} * camera_rotation
	up_direction := rl.Vector3{0, 0, 1} * camera_rotation
	forward_direction := rl.Vector3{0, 1, 0} * camera_rotation

	distance_to_camera := l.length(position - view.origin)
	extent := distance_to_camera * 4 + 100
	current_points: [32]rl.Vector3
	next_points: [32]rl.Vector3
	current_points[0] = position - tangent * extent - bitangent * extent
	current_points[1] = position + tangent * extent - bitangent * extent
	current_points[2] = position + tangent * extent + bitangent * extent
	current_points[3] = position - tangent * extent + bitangent * extent
	current_count := 4

	plane_normals := [5]rl.Vector3 {
		right_direction + forward_direction * horizontal_factor,
		-right_direction + forward_direction * horizontal_factor,
		-up_direction + forward_direction * vertical_factor,
		up_direction + forward_direction * vertical_factor,
		forward_direction,
	}
	for plane_index in 0 ..< len(plane_normals) {
		if current_count == 0 {
			break
		}
		next_count := inspector_clip_polygon_plane(
			current_points[:current_count],
			next_points[:],
			view.origin,
			plane_normals[plane_index],
		)
		for point_index in 0 ..< next_count {
			current_points[point_index] = next_points[point_index]
		}
		current_count = next_count
	}
	if current_count < 3 {
		return 0
	}

	output_count := 0
	for point_index in 0 ..< current_count {
		screen_position, in_front := gizmo_view_project_point(view, current_points[point_index])
		if in_front && output_count < len(output_points) {
			output_points[output_count] = screen_position
			output_count += 1
		}
	}
	if output_count < 3 {
		return 0
	}
	return output_count
}

// build the screen outline points for a surface from the shown view.
inspector_surface_outline_points :: proc(position: rl.Vector3, surface_direction: rl.Vector3, output_points: []rl.Vector2) -> int {
	return inspector_surface_outline_points_for_view(gizmo_current_view(), position, surface_direction, output_points)
}

// build the screen outline points for one object into the outline buffer.
// spheres use the true silhouette circle. cubes and cones use the hull of their projected extreme points. a triangle uses its three projected vertices. a surface uses the clipped plane polygon.
inspector_outline_points :: proc(kind: Inspector_Kind, object_index: int) -> (point_count: int, closed: bool) {
	entry := inspector_entry_for(kind, object_index)
	if entry == nil {
		return
	}
	raw_points: [INSPECTOR_OUTLINE_POINT_COUNT]rl.Vector2
	raw_count := 0
	switch kind {
	case .SPHERE:
		if entry.sphere_radius <= 0 {
			return
		}
		to_camera := gizmo_current_view().origin - entry.position
		if l.length(to_camera) <= 1e-9 {
			return
		}
		view_direction := l.normalize(to_camera)
		basis_first, basis_second := gizmo_perpendicular_basis(view_direction)
		for point_index in 0 ..< 48 {
			angle_radians := 2 * m.PI * f32(point_index) / 48
			circle_direction := basis_first * m.cos(angle_radians) + basis_second * m.sin(angle_radians)
			world_position := entry.position + circle_direction * entry.sphere_radius
			screen_position, in_front := inspector_project_point(world_position)
			if in_front {
				raw_points[raw_count] = screen_position
				raw_count += 1
			}
		}
		if raw_count < 3 {
			return
		}
		for point_index in 0 ..< raw_count {
			inspector_outline_buffer[point_index] = raw_points[point_index]
		}
		return raw_count, true
	case .CUBE:
		rotation_matrix := euler_rotation_matrix(entry.rotation_degrees)
		for corner_index in 0 ..< 8 {
			sign_x: f32 = -1
			sign_y: f32 = -1
			sign_z: f32 = -1
			if corner_index & 1 != 0 {
				sign_x = 1
			}
			if corner_index & 2 != 0 {
				sign_y = 1
			}
			if corner_index & 4 != 0 {
				sign_z = 1
			}
			local_position := rl.Vector3{sign_x * entry.cube_size.x / 2, sign_y * entry.cube_size.y / 2, sign_z * entry.cube_size.z / 2}
			world_position := entry.position + l.matrix_mul_vector(rotation_matrix, local_position)
			screen_position, in_front := inspector_project_point(world_position)
			if in_front {
				raw_points[raw_count] = screen_position
				raw_count += 1
			}
		}
		if raw_count < 3 {
			return
		}
		point_count = inspector_convex_hull(raw_points[:raw_count], inspector_outline_buffer[:])
		return point_count, point_count >= 3
	case .CONE:
		rotation_matrix := euler_rotation_matrix(entry.rotation_degrees)
		apex_local := rl.Vector3{0, 0, entry.cone_height}
		apex_world := entry.position + l.matrix_mul_vector(rotation_matrix, apex_local)
		apex_screen, apex_valid := inspector_project_point(apex_world)
		if apex_valid {
			raw_points[raw_count] = apex_screen
			raw_count += 1
		}
		for point_index in 0 ..< 32 {
			angle_radians := 2 * m.PI * f32(point_index) / 32
			base_local := rl.Vector3{m.cos(angle_radians) * entry.cone_radius, m.sin(angle_radians) * entry.cone_radius, 0}
			world_position := entry.position + l.matrix_mul_vector(rotation_matrix, base_local)
			screen_position, in_front := inspector_project_point(world_position)
			if in_front {
				raw_points[raw_count] = screen_position
				raw_count += 1
			}
		}
		if raw_count < 3 {
			return
		}
		point_count = inspector_convex_hull(raw_points[:raw_count], inspector_outline_buffer[:])
		return point_count, point_count >= 3
	case .TRIANGLE:
		for point_index in 0 ..< 3 {
			screen_position, in_front := inspector_project_point(entry.triangle_positions[point_index])
			if !in_front {
				return
			}
			inspector_outline_buffer[point_index] = screen_position
		}
		return 3, true
	case .MESH:
		live_mesh: Mesh
		if mesh_object, is_mesh := inspector_object_at(.MESH, object_index).(^Mesh); is_mesh {
			live_mesh = mesh_object^
		}
		live_mesh.x = entry.position.x
		live_mesh.y = entry.position.y
		live_mesh.z = entry.position.z
		live_mesh.rotation = entry.rotation_degrees
		live_mesh.scale = entry.mesh_scale
		live_mesh.rotation_matrix = euler_rotation_matrix(entry.rotation_degrees)
		// stride over the vertices, so a large mesh still
		// gives a hull from the whole vertex span.
		step := max(1, len(live_mesh.verts) / INSPECTOR_OUTLINE_POINT_COUNT)
		vert_index := 0
		for vert_index < len(live_mesh.verts) && raw_count < INSPECTOR_OUTLINE_POINT_COUNT {
			world_position := mesh_world_pos(live_mesh, live_mesh.verts[vert_index])
			screen_position, in_front := inspector_project_point(world_position)
			if in_front {
				raw_points[raw_count] = screen_position
				raw_count += 1
			}
			vert_index += step
		}
		if raw_count < 3 {
			return
		}
		point_count = inspector_convex_hull(raw_points[:raw_count], inspector_outline_buffer[:])
		return point_count, point_count >= 3
	case .SURFACE:
		point_count = inspector_surface_outline_points(entry.position, entry.surface_direction, inspector_outline_buffer[:])
		return point_count, point_count >= 3
	}
	return
}

inspector_draw_outline :: proc(kind: Inspector_Kind, object_index: int, outline_color: rl.Color) {
	if inspector_object_at(kind, object_index) == nil {
		return
	}
	point_count, closed := inspector_outline_points(kind, object_index)
	if point_count < 2 {
		return
	}
	segment_count := point_count - 1
	if closed {
		segment_count = point_count
	}
	glow_color := outline_color
	glow_color.a = 70
	for segment_index in 0 ..< segment_count {
		first_point := inspector_outline_buffer[segment_index]
		second_index := segment_index + 1
		if second_index >= point_count {
			second_index = 0
		}
		second_point := inspector_outline_buffer[second_index]
		rl.DrawLineEx(first_point, second_point, 5, glow_color)
	}
	for segment_index in 0 ..< segment_count {
		first_point := inspector_outline_buffer[segment_index]
		second_index := segment_index + 1
		if second_index >= point_count {
			second_index = 0
		}
		second_point := inspector_outline_buffer[second_index]
		rl.DrawLineEx(first_point, second_point, 2, outline_color)
	}
}

inspector_gizmo_transform_for :: proc(entry: ^Inspector_Entry) -> Gizmo_Transform {
	transform: Gizmo_Transform
	transform.scale = {1, 1, 1}
	switch entry.kind {
	case .SPHERE:
		transform.translation = entry.position
		transform.rotation_degrees = entry.rotation_degrees
		transform.scale = {entry.sphere_radius, entry.sphere_radius, entry.sphere_radius}
	case .CUBE:
		transform.translation = entry.position
		transform.rotation_degrees = entry.rotation_degrees
		transform.scale = entry.cube_size
	case .CONE:
		transform.translation = entry.position
		transform.rotation_degrees = entry.rotation_degrees
		transform.scale = {entry.cone_radius, entry.cone_radius, entry.cone_height}
	case .TRIANGLE:
		transform.translation = entry.position
	case .SURFACE:
		transform.translation = entry.position
	case .MESH:
		transform.translation = entry.position
		transform.rotation_degrees = entry.rotation_degrees
		transform.scale = entry.mesh_scale
	}
	return transform
}

// copy a gizmo result into a draft entry. triangle and surface rotation uses the world axis delta because those objects own no euler rotation field.
inspector_apply_gizmo_result :: proc(entry: ^Inspector_Entry, transform: Gizmo_Transform, result: Gizmo_Result) {
	if !result.changed {
		return
	}
	entry.has_pending = true
	entry.transform_edited = true
	switch entry.kind {
	case .SPHERE:
		entry.position = transform.translation
		entry.rotation_degrees = transform.rotation_degrees
		if inspector_mode == .SCALE {
			if result.scale_uniform {
				entry.sphere_radius = clamp(transform.scale.x, 0.01, 1000)
			} else if result.drag_axis >= 0 && result.drag_axis < 3 {
				entry.sphere_radius = clamp(transform.scale[result.drag_axis], 0.01, 1000)
			}
		}
	case .CUBE:
		entry.position = transform.translation
		entry.rotation_degrees = transform.rotation_degrees
		if inspector_mode == .SCALE {
			entry.cube_size = {
				clamp(transform.scale.x, 0.01, 1000),
				clamp(transform.scale.y, 0.01, 1000),
				clamp(transform.scale.z, 0.01, 1000),
			}
		}
	case .CONE:
		entry.position = transform.translation
		entry.rotation_degrees = transform.rotation_degrees
		if inspector_mode == .SCALE {
			if result.scale_uniform {
				entry.cone_radius = clamp(transform.scale.x, 0.01, 1000)
				entry.cone_height = clamp(transform.scale.z, 0.01, 1000)
			} else if result.drag_axis >= 0 && result.drag_axis < 3 {
				if result.drag_axis == 2 {
					entry.cone_height = clamp(transform.scale.z, 0.01, 1000)
				} else {
					entry.cone_radius = clamp(transform.scale[result.drag_axis], 0.01, 1000)
				}
			}
		}
	case .SURFACE:
		entry.position = transform.translation
		if inspector_mode == .ROTATE && result.rotation_delta_degrees != 0 && l.length(result.rotation_axis) > 1e-9 {
			delta_rotation := l.matrix3_rotate(
				f32(m.to_radians(result.rotation_delta_degrees)),
				l.Vector3f32(l.normalize(result.rotation_axis)),
			)
			if l.length(entry.surface_direction) > 1e-9 {
				rotated_direction := l.matrix_mul_vector(delta_rotation, l.normalize(entry.surface_direction))
				entry.surface_direction = l.normalize(rotated_direction)
			}
		}
	case .MESH:
		entry.position = transform.translation
		entry.rotation_degrees = transform.rotation_degrees
		if inspector_mode == .SCALE {
			entry.mesh_scale = {
				clamp(transform.scale.x, 0.01, 1000),
				clamp(transform.scale.y, 0.01, 1000),
				clamp(transform.scale.z, 0.01, 1000),
			}
		}
	case .TRIANGLE:
		centroid_before := inspector_centroid(entry.triangle_positions)
		if inspector_mode == .TRANSLATE {
			for &vertex_position in entry.triangle_positions {
				vertex_position += result.translation_delta
			}
		} else if inspector_mode == .ROTATE && result.rotation_delta_degrees != 0 && l.length(result.rotation_axis) > 1e-9 {
			delta_rotation := l.matrix3_rotate(
				f32(m.to_radians(result.rotation_delta_degrees)),
				l.Vector3f32(l.normalize(result.rotation_axis)),
			)
			for &vertex_position in entry.triangle_positions {
				vertex_position = centroid_before + l.matrix_mul_vector(delta_rotation, vertex_position - centroid_before)
			}
		} else if inspector_mode == .SCALE {
			for &vertex_position in entry.triangle_positions {
				offset := vertex_position - centroid_before
				vertex_position = centroid_before + rl.Vector3 {
					offset.x * result.scale_factor.x,
					offset.y * result.scale_factor.y,
					offset.z * result.scale_factor.z,
				}
			}
		}
		entry.position = inspector_centroid(entry.triangle_positions)
	}
}

LIGHT_MARKER_RADIUS :: f32(10)
LIGHT_MARKER_HIT_RADIUS :: f32(14)

// return the screen position of one draft source marker.
inspector_light_marker_screen :: proc(light_index: int) -> (screen_position: rl.Vector2, valid: bool) {
	draft := inspector_draft_light_at(light_index)
	if draft == nil {
		return {}, false
	}
	return inspector_project_point(inspector_light_anchor(draft.light))
}

// find the draft source whose marker sits nearest to one screen
// position, within the hit radius. a nearer marker wins over a
// farther one, so stacked markers stay unambiguous.
inspector_light_at_screen :: proc(screen_position: rl.Vector2) -> (light_index: int, found: bool) {
	if !inspector_lights_draft_ready {
		inspector_sync_lights_draft()
	}
	best_distance := LIGHT_MARKER_HIT_RADIUS
	for current_index in 0 ..< inspector_draft_light_count {
		marker_screen, marker_valid := inspector_light_marker_screen(current_index)
		if !marker_valid {
			continue
		}
		marker_distance := gizmo_point_distance(screen_position, marker_screen)
		if marker_distance <= best_distance {
			best_distance = marker_distance
			light_index = current_index
			found = true
		}
	}
	return
}

// draw one draft source marker over the screen texture. a point
// draws a filled dot at its position. a directional draws the dot
// at the origin anchor plus an arrow along its shining direction.
inspector_draw_light_marker :: proc(light_index: int) {
	draft := inspector_draft_light_at(light_index)
	if draft == nil {
		return
	}
	anchor := inspector_light_anchor(draft.light)
	anchor_screen, anchor_valid := inspector_project_point(anchor)
	if !anchor_valid {
		return
	}
	is_selected := inspector_has_selection && inspector_selected_is_light &&
		inspector_selected_light_index == light_index
	is_hovered := (inspector_scene_hover_valid && inspector_scene_hover_is_light &&
		inspector_scene_hover_light_index == light_index) ||
		(inspector_list_hover_valid && inspector_list_hover_is_light &&
		inspector_list_hover_light_index == light_index)
	marker_color := rl.Color {
		u8(clamp(draft.red, 0, 255)),
		u8(clamp(draft.green, 0, 255)),
		u8(clamp(draft.blue, 0, 255)),
		255,
	}

	if shine_direction, has_direction := inspector_light_shine_direction(draft.light); has_direction {
		view := gizmo_current_view()
		arrow_length := l.length(anchor - view.origin) * 0.3
		if arrow_length > 1e-6 {
			end_screen, end_valid := inspector_project_point(anchor + shine_direction * arrow_length)
			if end_valid {
				rl.DrawLineEx(anchor_screen, end_screen, 3, marker_color)
				screen_direction := end_screen - anchor_screen
				if l.length(screen_direction) > 1e-6 {
					unit_direction := l.normalize(screen_direction)
					perpendicular := rl.Vector2{-unit_direction.y, unit_direction.x}
					arrow_color := marker_color
					rl.DrawLineEx(end_screen, end_screen - unit_direction * 10 + perpendicular * 5, 3, arrow_color)
					rl.DrawLineEx(end_screen, end_screen - unit_direction * 10 - perpendicular * 5, 3, arrow_color)
				}
			}
		}
	}

	radius := LIGHT_MARKER_RADIUS
	if is_selected {
		radius = LIGHT_MARKER_RADIUS + 3
	}
	rl.DrawCircleV(anchor_screen, radius, marker_color)
	rl.DrawCircleLinesV(anchor_screen, radius, rl.Color{18, 18, 22, 255})
	if is_selected {
		rl.DrawCircleLinesV(anchor_screen, radius + 4, rl.Color{255, 220, 80, 255})
	} else if is_hovered {
		rl.DrawCircleLinesV(anchor_screen, radius + 3, rl.WHITE)
	}
}

inspector_draw_light_markers :: proc() {
	if !inspector_lights_draft_ready {
		inspector_sync_lights_draft()
	}
	for light_index in 0 ..< inspector_draft_light_count {
		inspector_draw_light_marker(light_index)
	}
}

// draw outlines and the gizmo above the screen texture. the integrator calls this before the gui drawing.
inspector_overlay :: proc() {
	mouse_position := rl.GetMousePosition()
	mouse_over_window := inspector_mouse_over_window() || scene_log_mouse_over_window()
	viewport_rectangle := viewport_rect()
	mouse_inside_viewport := viewport_rectangle.width > 0 && viewport_rectangle.height > 0 &&
		mouse_position.x >= viewport_rectangle.x &&
		mouse_position.x < viewport_rectangle.x + viewport_rectangle.width &&
		mouse_position.y >= viewport_rectangle.y &&
		mouse_position.y < viewport_rectangle.y + viewport_rectangle.height

	inspector_scene_hover_valid = false
	inspector_scene_hover_is_light = false
	if !mouse_over_window && mouse_inside_viewport && !gizmo_captures_input() {
		// a marker sits over the scene image, so it wins the hover
		// over an object behind it. the object pick still runs for
		// every other point.
		hover_light_index, hover_light_found := inspector_light_at_screen(mouse_position)
		if hover_light_found {
			inspector_scene_hover_valid = true
			inspector_scene_hover_is_light = true
			inspector_scene_hover_light_index = hover_light_index
		} else {
			hover_kind, hover_index, hover_found := inspector_pick_at(mouse_position)
			if hover_found {
				inspector_scene_hover_kind = hover_kind
				inspector_scene_hover_index = hover_index
				inspector_scene_hover_valid = true
			}
		}
	}

	// mode keys must not fire while the user types in a text box. the digits would otherwise land in the text and change the mode.
	if !gui_text_input_active && !material_editor_typing() {
		if rl.IsKeyPressed(.ONE) {
			inspector_mode = .TRANSLATE
		} else if rl.IsKeyPressed(.TWO) {
			inspector_mode = .ROTATE
		} else if rl.IsKeyPressed(.THREE) {
			inspector_mode = .SCALE
		}
	}

	// light markers draw first. the selected outline and the gizmo
	// draw over them, so a marker never hides the gizmo handles.
	inspector_draw_light_markers()

	gizmo_result: Gizmo_Result
	gizmo_started := false
	if inspector_has_object_selection() {
		entry := inspector_selected_entry()
		if entry != nil {
			transform := inspector_gizmo_transform_for(entry)
			gizmo_result = gizmo_draw(
				&transform,
				inspector_mode,
				inspector_capabilities(entry.kind),
				inspector_local_axes,
				true,
				mouse_over_window,
			)
			gizmo_started = gizmo_result.drag_started
			inspector_apply_gizmo_result(entry, transform, gizmo_result)
		}
	} else if inspector_has_selection && inspector_selected_is_light {
		draft := inspector_selected_draft_light()
		if draft != nil {
			transform := inspector_light_gizmo_transform(draft)
			gizmo_result = gizmo_draw(
				&transform,
				inspector_mode,
				inspector_light_capabilities(draft.light),
				inspector_local_axes,
				true,
				mouse_over_window,
			)
			gizmo_started = gizmo_result.drag_started
			inspector_apply_light_gizmo_result(draft, transform, gizmo_result)
		}
	}

	// a primary mouse press in the viewport selects the hovered
	// marker or object. a press on a gizmo handle starts the gizmo
	// drag instead.
	if rl.IsMouseButtonPressed(.LEFT) && mouse_inside_viewport && !mouse_over_window && !gizmo_started && !gizmo_result.dragging {
		if inspector_scene_hover_valid && inspector_scene_hover_is_light {
			inspector_select_light(inspector_scene_hover_light_index)
		} else if inspector_scene_hover_valid {
			inspector_select(inspector_scene_hover_kind, inspector_scene_hover_index)
		} else {
			inspector_clear_selection()
		}
	}

	selected_color := rl.Color{255, 220, 80, 255}
	hover_color := rl.Color{120, 200, 255, 255}
	hover_valid := false
	hover_is_light := false
	hover_kind: Inspector_Kind
	hover_index: int
	if inspector_scene_hover_valid {
		hover_valid = true
		hover_is_light = inspector_scene_hover_is_light
		hover_kind = inspector_scene_hover_kind
		hover_index = inspector_scene_hover_index
	} else if inspector_list_hover_valid {
		hover_valid = true
		hover_is_light = inspector_list_hover_is_light
		hover_kind = inspector_list_hover_kind
		hover_index = inspector_list_hover_index
	}
	// a hovered light needs no outline. its marker ring shows it.
	if hover_valid && !hover_is_light &&
	   (!inspector_has_selection || inspector_selected_is_light ||
	    hover_kind != inspector_selected_kind || hover_index != inspector_selected_index) {
		inspector_draw_outline(hover_kind, hover_index, hover_color)
	}
	if inspector_has_object_selection() {
		inspector_draw_outline(inspector_selected_kind, inspector_selected_index, selected_color)
	}
}

// return true when any draft entry or the material editor has unapplied edits.
// a queued add or delete counts here, so the idle apply path runs it.
inspector_pending :: proc() -> bool {
	if inspector_pending_op_valid {
		return true
	}
	for entry in inspector_entries {
		if entry.initialized && entry.has_pending {
			return true
		}
	}
	return material_editor_pending()
}

// write all draft entries to the live objects. the integrator calls this only when the renderer is idle.
inspector_apply :: proc() -> bool {
	if !inspector_pending() {
		return false
	}
	if g_render_job.active {
		return false
	}

	// a queued add or delete changes the live counts first. drafts of
	// later objects move with their entries, so the loops below stay valid.
	scene_changed := inspector_apply_pending_op()
	if !scene_changed && !inspector_pending() {
		return false
	}

	material_pending_before := material_editor_pending()
	applied_entries: [INSPECTOR_OBJECT_COUNT]bool
	applied_count := 0

	for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
		entry := &inspector_entries[entry_index]
		if !entry.initialized || !entry.has_pending {
			continue
		}
		kind, object_index, valid := inspector_kind_and_index_from_entry(entry_index)
		if !valid {
			continue
		}
		object := inspector_object_at(kind, object_index)
		if object == nil {
			continue
		}
		switch value in object {
		case ^Sphere:
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.radius = clamp(entry.sphere_radius, 0.01, 1000)
			value.rotation = entry.rotation_degrees
			value.uv_projection = entry.sphere_uv_projection
		case ^Cube:
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.size = {
				clamp(entry.cube_size.x, 0.01, 1000),
				clamp(entry.cube_size.y, 0.01, 1000),
				clamp(entry.cube_size.z, 0.01, 1000),
			}
			value.rotation = entry.rotation_degrees
		case ^Cone:
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.radius = clamp(entry.cone_radius, 0.01, 1000)
			value.height = clamp(entry.cone_height, 0.01, 1000)
			value.rotation = entry.rotation_degrees
		case ^Triangle:
			value.pos = entry.triangle_positions
		case ^Mesh:
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			value.rotation = entry.rotation_degrees
			value.scale = {
				clamp(entry.mesh_scale.x, 0.01, 1000),
				clamp(entry.mesh_scale.y, 0.01, 1000),
				clamp(entry.mesh_scale.z, 0.01, 1000),
			}
		case ^Surface:
			value.x = entry.position.x
			value.y = entry.position.y
			value.z = entry.position.z
			if l.length(entry.surface_direction) > 1e-9 {
				value.dir = l.normalize(entry.surface_direction)
			} else {
				scene_log(.WARNING, "surface direction is zero. the live direction is kept.")
			}
		}
		applied_entries[entry_index] = true
		applied_count += 1
	}

	// materials are selective. the transform loop above never writes a material.
	// after the editor apply call, copy a draft material to its live object only when the editor reports that slot as changed.
	// an untouched entry keeps its live material, so a stale shallow draft copy cannot overwrite a changed material.
	material_applied_count := 0
	if material_pending_before {
		if !material_editor_apply() {
			for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
				if applied_entries[entry_index] {
					inspector_entries[entry_index].has_pending = true
				}
			}
			scene_log(.WARNING, "material editor apply failed. pending edits are kept.")
			return false
		}
		for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
			entry := &inspector_entries[entry_index]
			if !entry.initialized {
				continue
			}
			if !material_editor_changed(&entry.material) {
				continue
			}
			kind, object_index, valid := inspector_kind_and_index_from_entry(entry_index)
			if !valid {
				continue
			}
			object := inspector_object_at(kind, object_index)
			live_material := inspector_live_material_pointer(object)
			if live_material != nil {
				live_material^ = entry.material
				material_applied_count += 1
			}
		}
	}

	for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
		if applied_entries[entry_index] {
			inspector_entries[entry_index].has_pending = false
		}
	}

	if applied_count > 0 || material_applied_count > 0 {
		scene_log(
			.INFO,
			fmt.tprintf(
				"inspector applied %d object change groups and %d materials.",
				applied_count,
				material_applied_count,
			),
		)
	}
	return scene_changed || applied_count > 0 || material_applied_count > 0
}

inspector_float_row :: proc(label_text: string, value: ^f32, low_value: f32, high_value: f32) -> bool {
	value_before := value^
	gui_float_slider(label_text, value, low_value, high_value)
	return value^ != value_before
}

inspector_mode_name :: proc() -> string {
	switch inspector_mode {
	case .TRANSLATE:
		return "move"
	case .ROTATE:
		return "rotate"
	case .SCALE:
		return "scale"
	}
	return "move"
}

// capitalized mode names for interface labels. the log form above stays
// lowercase, because log messages are not interface text.
inspector_mode_display_name :: proc() -> string {
	switch inspector_mode {
	case .TRANSLATE:
		return "Move"
	case .ROTATE:
		return "Rotate"
	case .SCALE:
		return "Scale"
	}
	return "Move"
}

// draw the object inspector window. the integrator calls this inside the orui frame in gui_draw.
inspector_draw :: proc() {
	if !inspector_lights_draft_ready {
		inspector_sync_lights_draft()
	}

	entries_snapshot := inspector_entries
	inspector_list_hover_valid = false

	inspector_id := orui.to_id("inspector-window")

	// gui_sync_panel_layout in gui_draw pins this rect to the top right
	// corner each frame. expanded means the full window height.
	// collapsed keeps the collapsed height but still shows the mode row.
	inspector_window_state.resizable = false
	if !inspector_collapsed {
		inspector_expanded_height = i32(inspector_window_state.rect.height)
	}

	body_shown := gui_window_begin(&inspector_window_state, inspector_id, "", 20, true, false)

	if body_shown {
		// one exclusive set of three gizmo modes. radios show the active mode.
		gui_row_begin(orui.to_id(inspector_id, 10))
		collapse_label := "Collapse"
		if inspector_collapsed {
			collapse_label = "Expand"
		}
		if gui_button_width(orui.to_id(inspector_id, 11), collapse_label, 68) {
			inspector_collapsed = !inspector_collapsed
		}
		if gui_radio(orui.to_id(inspector_id, 12), "Move", inspector_mode == .TRANSLATE) {
			inspector_mode = .TRANSLATE
		}
		if gui_radio(orui.to_id(inspector_id, 13), "Rotate", inspector_mode == .ROTATE) {
			inspector_mode = .ROTATE
		}
		if gui_radio(orui.to_id(inspector_id, 14), "Scale", inspector_mode == .SCALE) {
			inspector_mode = .SCALE
		}
		gui_row_end()

		if !inspector_collapsed {
			gui_label_row(orui.to_id(inspector_id, 15), fmt.tprintf("Mode: %s (keys 1, 2, 3)", inspector_mode_display_name()))
		}
		gui_checkbox(orui.to_id(inspector_id, 16), "Local axes", &inspector_local_axes)

		if !inspector_collapsed {
			if gui_section_begin(orui.to_id(inspector_id, 20), "Objects", &inspector_objects_open) {
				for kind in INSPECTOR_KIND_ORDER {
					for object_index in 0 ..< inspector_kind_count(kind) {
						entry_index := inspector_entry_index(kind, object_index)
						entry := &inspector_entries[entry_index]
						is_selected := inspector_has_object_selection() && inspector_selected_kind == kind && inspector_selected_index == object_index
						button_label := fmt.tprintf("%s %d", inspector_kind_display_name(kind), object_index)
						if is_selected && entry.has_pending {
							button_label = fmt.tprintf("> %s %d (pending)", inspector_kind_display_name(kind), object_index)
						} else if is_selected {
							button_label = fmt.tprintf("> %s %d", inspector_kind_display_name(kind), object_index)
						} else if entry.has_pending {
							button_label = fmt.tprintf("%s %d (pending)", inspector_kind_display_name(kind), object_index)
						}
						button_id := orui.to_id(inspector_id, 100 + entry_index)
						if gui_button(button_id, button_label) {
							inspector_select(kind, object_index)
						}
						if orui.hovered(button_id) {
							inspector_list_hover_kind = kind
							inspector_list_hover_index = object_index
							inspector_list_hover_valid = true
							inspector_list_hover_is_light = false
						}
					}
				}

				gui_label_row(orui.to_id(inspector_id, 260), "Add object:")
				gui_row_begin(orui.to_id(inspector_id, 261))
				if gui_button_width(orui.to_id(inspector_id, 262), "Sphere", 80) {
					inspector_queue_add(.SPHERE)
				}
				if gui_button_width(orui.to_id(inspector_id, 263), "Cube", 80) {
					inspector_queue_add(.CUBE)
				}
				if gui_button_width(orui.to_id(inspector_id, 264), "Cone", 80) {
					inspector_queue_add(.CONE)
				}
				gui_row_end()

				gui_row_begin(orui.to_id(inspector_id, 265))
				if gui_button_width(orui.to_id(inspector_id, 266), "Triangle", 80) {
					inspector_queue_add(.TRIANGLE)
				}
				if gui_button_width(orui.to_id(inspector_id, 267), "Surface", 80) {
					inspector_queue_add(.SURFACE)
				}
				gui_row_end()

				// the obj pick writes its path to the obj buffer.
				// a good file parses here and waits as a pending
				// add, so the live scene changes only while idle.
				gui_row_begin(orui.to_id(inspector_id, 273))
				if gui_button_width(orui.to_id(inspector_id, 274), "Add OBJ", 80) {
					if file_picker_open_for_obj(inspector_obj_path_buffer[:]) {
						file_picker_close()
					} else {
						obj_path_text := string(inspector_obj_path_buffer[:inspector_obj_path_length])
						file_picker_open_obj(inspector_obj_path_buffer[:], &inspector_obj_path_length, obj_path_text)
					}
				}
				gui_row_end()

				if file_picker_open_for_obj(inspector_obj_path_buffer[:]) && file_picker_draw() {
					obj_path_text := string(inspector_obj_path_buffer[:inspector_obj_path_length])
					parsed_mesh, parsed_ok := obj_load_file(obj_path_text)
					if parsed_ok {
						parsed_mesh.source_path = strings.clone(obj_path_text)
					}
					if !parsed_ok {
						scene_log(.ERROR, fmt.tprintf("obj load failed: %s", obj_path_text))
					} else if inspector_queue_add_mesh(parsed_mesh) {
						scene_log(.INFO, fmt.tprintf("obj loaded: %s (%d faces)", obj_path_text, len(parsed_mesh.faces)))
					}
				}

				if inspector_has_object_selection() && inspector_object_at(inspector_selected_kind, inspector_selected_index) != nil {
					if gui_button(orui.to_id(inspector_id, 268), "Delete selected") {
						inspector_queue_delete_selected()
					}
				}

				// the light controls edit the draft light list. a changed
				// draft restarts the render, and the apply path copies it
				// to the live list while no render job runs.
				gui_label_row(
					orui.to_id(inspector_id, 269),
					fmt.tprintf("Lights %d", inspector_draft_light_count),
				)
				for light_index in 0 ..< inspector_draft_light_count {
					draft := &inspector_draft_lights[light_index]

					// one compact row selects the source, in the same
					// style as an object row. parameters show only
					// under the selected row, like object sections.
					light_type_name := "Point"
					if _, is_directional := draft.light.(DirectionalLight); is_directional {
						light_type_name = "Directional"
					}
					light_is_selected := inspector_has_selection && inspector_selected_is_light &&
						inspector_selected_light_index == light_index
					light_pending := inspector_light_has_pending(light_index)
					light_button_label := fmt.tprintf("Light %d %s", light_index, light_type_name)
					if light_is_selected && light_pending {
						light_button_label = fmt.tprintf("> Light %d %s (pending)", light_index, light_type_name)
					} else if light_is_selected {
						light_button_label = fmt.tprintf("> Light %d %s", light_index, light_type_name)
					} else if light_pending {
						light_button_label = fmt.tprintf("Light %d %s (pending)", light_index, light_type_name)
					}
					light_button_id := orui.to_id(inspector_id, 400 + light_index)
					if gui_button(light_button_id, light_button_label) {
						inspector_select_light(light_index)
					}
					if orui.hovered(light_button_id) {
						inspector_list_hover_valid = true
						inspector_list_hover_is_light = true
						inspector_list_hover_light_index = light_index
					}

					if inspector_light_controls_visible(light_index) {
						switch &source in draft.light {
						case DirectionalLight:
							gui_label_row(orui.to_id(inspector_id, 700 + light_index * 10), "Rotation")

							gui_float_slider("X", &source.rotation.x, -180, 180)
							gui_float_slider("Y", &source.rotation.y, -180, 180)
							gui_float_slider("Z", &source.rotation.z, -180, 180)
							gui_float_slider("Intensity", &source.intensity, 0, 5)
						case PointLight:
							gui_label_row(orui.to_id(inspector_id, 700 + light_index * 10), "Position")

							gui_float_slider("X", &source.x, -20, 20)
							gui_float_slider("Y", &source.y, -20, 20)
							gui_float_slider("Z", &source.z, -20, 20)
							gui_float_slider("Intensity", &source.intensity, 0, 500)
						}
						gui_label_row(orui.to_id(inspector_id, 701 + light_index * 10), "Color")

						gui_float_slider("R", &draft.red, 0, 255)
						gui_float_slider("G", &draft.green, 0, 255)
						gui_float_slider("B", &draft.blue, 0, 255)

						if gui_button(orui.to_id(inspector_id, 301 + light_index * 10), "Delete light") {
							inspector_delete_draft_light(light_index)
							break
						}
					}
				}

				gui_row_begin(orui.to_id(inspector_id, 270))
				if gui_button_width(orui.to_id(inspector_id, 271), "Add directional", 130) {
					inspector_add_draft_light(DirectionalLight{{30, -60, 120}, rl.WHITE, 0.6})
				}
				if gui_button_width(orui.to_id(inspector_id, 272), "Add point", 130) {
					inspector_add_draft_light(PointLight{{2, -2, 4}, rl.WHITE, 20})
				}
				gui_row_end()
				gui_section_end(true)
			}

			if gui_section_begin(orui.to_id(inspector_id, 21), "Transform", &inspector_transform_open, inspector_has_selection) {
				if inspector_selected_is_light && inspector_has_selection {
					gui_label_row(orui.to_id(inspector_id, 31), fmt.tprintf("Selected: light %d", inspector_selected_light_index))
					if inspector_selected_draft_light() != nil {
						switch selected_light in inspector_selected_draft_light().light {
						case PointLight:
							gui_label_row(orui.to_id(inspector_id, 32), "Gizmo: move only. use the light sliders for the rest.")
						case DirectionalLight:
							gui_label_row(orui.to_id(inspector_id, 32), "Gizmo: rotate only, at the origin anchor. it does not move the light.")
						}
					}
				}
				entry := inspector_selected_entry()
				if entry != nil {
					gui_label_row(orui.to_id(inspector_id, 31), fmt.tprintf("Selected: %s %d", inspector_kind_display_name(entry.kind), inspector_selected_index))

					if entry.kind == .TRIANGLE {
						centroid_before := entry.position
						centroid_changed := false
						gui_label_row(orui.to_id(inspector_id, 320), "Center")

						if inspector_float_row("X", &entry.position.x, -100, 100) {
							centroid_changed = true
						}
						if inspector_float_row("Y", &entry.position.y, -100, 100) {
							centroid_changed = true
						}
						if inspector_float_row("Z", &entry.position.z, -100, 100) {
							centroid_changed = true
						}
						if centroid_changed {
							centroid_delta := entry.position - centroid_before
							for &vertex_position in entry.triangle_positions {
								vertex_position += centroid_delta
							}
							entry.position = inspector_centroid(entry.triangle_positions)
							entry.has_pending = true
						}
					} else {
						gui_label_row(orui.to_id(inspector_id, 321), "Position")

						if inspector_float_row("X", &entry.position.x, -100, 100) {
							entry.has_pending = true
						}
						if inspector_float_row("Y", &entry.position.y, -100, 100) {
							entry.has_pending = true
						}
						if inspector_float_row("Z", &entry.position.z, -100, 100) {
							entry.has_pending = true
						}
					}

					switch entry.kind {
					case .SPHERE, .CUBE, .CONE, .MESH:
						gui_label_row(orui.to_id(inspector_id, 322), "Rotation")

						if inspector_float_row("X", &entry.rotation_degrees.x, -360, 360) {
							entry.has_pending = true
						}
						if inspector_float_row("Y", &entry.rotation_degrees.y, -360, 360) {
							entry.has_pending = true
						}
						if inspector_float_row("Z", &entry.rotation_degrees.z, -360, 360) {
							entry.has_pending = true
						}
					case .SURFACE:
						previous_direction := entry.surface_direction
						direction_changed := false
						gui_label_row(orui.to_id(inspector_id, 323), "Direction")

						if inspector_float_row("X", &entry.surface_direction.x, -2, 2) {
							direction_changed = true
						}
						if inspector_float_row("Y", &entry.surface_direction.y, -2, 2) {
							direction_changed = true
						}
						if inspector_float_row("Z", &entry.surface_direction.z, -2, 2) {
							direction_changed = true
						}
						if direction_changed {
							if l.length(entry.surface_direction) > 1e-9 {
								entry.surface_direction = l.normalize(entry.surface_direction)
								entry.has_pending = true
							} else {
								entry.surface_direction = previous_direction
								scene_log(.WARNING, "surface direction cannot be zero. the change was ignored.")
							}
						}
					case .TRIANGLE:
					}

					switch entry.kind {
					case .SPHERE:
						if inspector_float_row("Radius", &entry.sphere_radius, 0.01, 100) {
							entry.has_pending = true
						}

						gui_label_row(orui.to_id(inspector_id, 36), "UV projection")
						gui_row_begin(orui.to_id(inspector_id, 37))

						if gui_radio(orui.to_id(inspector_id, 38), "Orthographic", entry.sphere_uv_projection == .ORTHOGRAPHIC) {
							if entry.sphere_uv_projection != .ORTHOGRAPHIC {
								entry.sphere_uv_projection = .ORTHOGRAPHIC
								entry.has_pending = true
							}
						}

						if gui_radio(orui.to_id(inspector_id, 39), "Equirectangular", entry.sphere_uv_projection == .EQUIRECTANGULAR) {
							if entry.sphere_uv_projection != .EQUIRECTANGULAR {
								entry.sphere_uv_projection = .EQUIRECTANGULAR
								entry.has_pending = true
							}
						}

						gui_row_end()
					case .CONE:
						if inspector_float_row("Radius", &entry.cone_radius, 0.01, 100) {
							entry.has_pending = true
						}
						if inspector_float_row("Height", &entry.cone_height, 0.01, 100) {
							entry.has_pending = true
						}
					case .CUBE:
						gui_label_row(orui.to_id(inspector_id, 324), "Size")

						if inspector_float_row("X", &entry.cube_size.x, 0.01, 100) {
							entry.has_pending = true
						}
						if inspector_float_row("Y", &entry.cube_size.y, 0.01, 100) {
							entry.has_pending = true
						}
						if inspector_float_row("Z", &entry.cube_size.z, 0.01, 100) {
							entry.has_pending = true
						}
					case .MESH:
						gui_label_row(orui.to_id(inspector_id, 328), "Scale")

						if inspector_float_row("X", &entry.mesh_scale.x, 0.01, 100) {
							entry.has_pending = true
						}
						if inspector_float_row("Y", &entry.mesh_scale.y, 0.01, 100) {
							entry.has_pending = true
						}
						if inspector_float_row("Z", &entry.mesh_scale.z, 0.01, 100) {
							entry.has_pending = true
						}
					case .TRIANGLE:
						for vertex_index in 0 ..< 3 {
							gui_label_row(
								orui.to_id(inspector_id, 325 + vertex_index),
								fmt.tprintf("Vertex %d", vertex_index),
							)

							if inspector_float_row("X", &entry.triangle_positions[vertex_index].x, -100, 100) {
								entry.has_pending = true
							}
							if inspector_float_row("Y", &entry.triangle_positions[vertex_index].y, -100, 100) {
								entry.has_pending = true
							}
							if inspector_float_row("Z", &entry.triangle_positions[vertex_index].z, -100, 100) {
								entry.has_pending = true
							}
						}
						entry.position = inspector_centroid(entry.triangle_positions)
					case .SURFACE:
					}

					if entry.kind == .SURFACE {
						gui_label_row(orui.to_id(inspector_id, 34), "Gizmo: move and rotate. scale is not available.")
					} else {
						gui_label_row(orui.to_id(inspector_id, 34), "Gizmo: move, rotate, and scale.")
					}
					if inspector_mode == .SCALE && entry.kind == .SURFACE {
						gui_label_row(orui.to_id(inspector_id, 35), "Scale mode has no effect on a surface.")
					}
				}
				gui_section_end(true)
			}

			if gui_section_begin(orui.to_id(inspector_id, 22), "Material", &inspector_material_open, inspector_has_object_selection()) {
				entry := inspector_selected_entry()
				if entry != nil {
					selected_object := inspector_object_at(entry.kind, inspector_selected_index)
					material_editor_draw(selected_object, &entry.material)
				}
				gui_section_end(true)
			}
		}
	}
	gui_window_end(&inspector_window_state, inspector_id)

	inspector_window_rectangle = inspector_window_state.rect
	inspector_first_frame = false

	// mark transform edits for the hot reload snapshot. the copy
	// above holds the drafts from the start of this draw call.
	for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
		entry := &inspector_entries[entry_index]
		before := entries_snapshot[entry_index]
		if entry.position != before.position ||
		   entry.rotation_degrees != before.rotation_degrees ||
		   entry.sphere_radius != before.sphere_radius ||
		   entry.sphere_uv_projection != before.sphere_uv_projection ||
		   entry.cone_radius != before.cone_radius ||
		   entry.cone_height != before.cone_height ||
		   entry.cube_size != before.cube_size ||
		   entry.mesh_scale != before.mesh_scale ||
		   entry.surface_direction != before.surface_direction ||
		   entry.triangle_positions != before.triangle_positions {
			entry.transform_edited = true
		}
	}
}

// editor snapshot for hot reload. the snapshot holds plain values only:
// no pixel slices, no handles, and no addresses. owners are named by
// kind and index and are rebound after the new module loads. texture
// pixels are decoded again from the saved paths on restore.

EDITOR_SNAPSHOT_VERSION :: 6

Editor_Snapshot_Entry :: struct {
	has_record:           bool,
	kind:                 Inspector_Kind,
	object_index:         int,
	transform_edited:     bool,
	has_pending:          bool,
	position:             rl.Vector3,
	rotation_degrees:     rl.Vector3,
	sphere_radius:        f32,
	sphere_uv_projection: Sphere_UV_Projection,
	cone_radius:          f32,
	cone_height:          f32,
	cube_size:            rl.Vector3,
	mesh_scale:           rl.Vector3,
	surface_direction:    rl.Vector3,
	triangle_positions:   [3]rl.Vector3,
}

Editor_Snapshot_Slot :: struct {
	has_slot:                        bool,
	owner_kind:                      Inspector_Kind,
	owner_index:                     int,
	gloss:                           f32,
	reflectivity:                    f32,
	shader_kind:                     Material_Shader_Kind,
	plain_red:                       f32,
	plain_green:                     f32,
	plain_blue:                      f32,
	plain_alpha:                     f32,
	checker_first_red:               f32,
	checker_first_green:             f32,
	checker_first_blue:              f32,
	checker_first_alpha:             f32,
	checker_second_red:              f32,
	checker_second_green:            f32,
	checker_second_blue:             f32,
	checker_second_alpha:            f32,
	checkerboard_size:               f32,
	checkerboard_uv_offset_x:        f32,
	checkerboard_uv_offset_y:        f32,
	checkerboard_projection:         Sphere_UV_Projection,
	checkerboard_uv_scale_x:         f32,
	checkerboard_uv_scale_y:         f32,
	texture_coordinate_scale_x:      f32,
	texture_coordinate_scale_y:      f32,
	texture_filter:                  Texture_Filter,
	normal_map_strength:             f32,
	texture_path_buffer:             [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	texture_path_length:             int,
	normal_map_path_buffer:          [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	normal_map_path_length:          int,
	texture_source_path_buffer:      [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	texture_source_path_length:      int,
	normal_map_source_path_buffer:   [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	normal_map_source_path_length:   int,
	reload_texture:                  bool,
	reload_normal_map:               bool,
	normal_map_cleared:              bool,
	existing_texture_width:          int,
	existing_texture_height:         int,
	status_buffer:                   [MATERIAL_EDITOR_STATUS_BUFFER_SIZE]u8,
	status_length:                   int,
	status_is_error:                 bool,
	has_pending_changes:             bool,
	draft_change_count:              int,
	failed_change_count:             int,
}

Editor_Snapshot :: struct {
	version:          i32,
	entries:          [INSPECTOR_OBJECT_COUNT]Editor_Snapshot_Entry,
	slots:            [MATERIAL_EDITOR_SLOT_COUNT]Editor_Snapshot_Slot,
	has_selection:    bool,
	selected_kind:    Inspector_Kind,
	selected_index:   int,
	selected_is_light: bool,
	selected_light_index: int,
	mode:             Gizmo_Mode,
	local_axes:       bool,
	collapsed:        bool,
	expanded_height:  i32,
}

editor_entry_transform_edited :: proc(entry: ^Inspector_Entry, object: GameObjectPtr) -> bool {
	switch value in object {
	case ^Sphere:
		return entry.position != rl.Vector3{value.x, value.y, value.z} ||
			entry.rotation_degrees != value.rotation ||
			entry.sphere_radius != value.radius ||
			entry.sphere_uv_projection != value.uv_projection
	case ^Cube:
		return entry.position != rl.Vector3{value.x, value.y, value.z} ||
			entry.rotation_degrees != value.rotation ||
			entry.cube_size != value.size
	case ^Cone:
		return entry.position != rl.Vector3{value.x, value.y, value.z} ||
			entry.rotation_degrees != value.rotation ||
			entry.cone_radius != value.radius ||
			entry.cone_height != value.height
	case ^Triangle:
		return entry.triangle_positions != value.pos
	case ^Surface:
		return entry.position != rl.Vector3{value.x, value.y, value.z} ||
			entry.surface_direction != value.dir
	case ^Mesh:
		return entry.position != rl.Vector3{value.x, value.y, value.z} ||
			entry.rotation_degrees != value.rotation ||
			entry.mesh_scale != value.scale
	}

	return false
}

editor_slot_included :: proc(slot: ^Material_Editor_Slot, entry: ^Inspector_Entry) -> bool {
	// a nonzero change count also covers edits that were already
	// applied. the draft then equals the entry material, and only the
	// count tells it apart from a slot that was never edited.
	if slot.has_pending_changes ||
	   slot.draft_change_count > 0 ||
	   slot.failed_change_count >= 0 ||
	   slot.draft.has_loaded_texture ||
	   slot.draft.has_loaded_normal_map {
		return true
	}

	if slot.draft.texture_path_length > 0 || slot.draft.normal_map_path_length > 0 {
		return true
	}

	return !material_editor_draft_matches_material(&slot.draft, entry.material)
}

editor_slot_owner_entry_index :: proc(slot: ^Material_Editor_Slot) -> int {
	for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
		if &inspector_entries[entry_index].material == slot.material {
			return entry_index
		}
	}

	return -1
}

save_editor_snapshot :: proc(snapshot: ^Editor_Snapshot) {
	if snapshot == nil {
		return
	}

	// builders hold the live path text. copy them to the buffers the snapshot stores.
	material_editor_sync_path_buffers()

	snapshot^ = {}
	snapshot.version = EDITOR_SNAPSHOT_VERSION
	snapshot.has_selection = inspector_has_selection
	snapshot.selected_kind = inspector_selected_kind
	snapshot.selected_index = inspector_selected_index
	snapshot.selected_is_light = inspector_selected_is_light
	snapshot.selected_light_index = inspector_selected_light_index
	snapshot.mode = inspector_mode
	snapshot.local_axes = inspector_local_axes
	snapshot.collapsed = inspector_collapsed
	snapshot.expanded_height = inspector_expanded_height

	for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
		entry := &inspector_entries[entry_index]
		if !entry.initialized {
			continue
		}

		kind, object_index, valid := inspector_kind_and_index_from_entry(entry_index)
		if !valid {
			continue
		}

		object := inspector_object_at(kind, object_index)
		stored := &snapshot.entries[entry_index]
		stored.has_record = true
		stored.kind = kind
		stored.object_index = object_index
		stored.transform_edited = entry.transform_edited ||
			(object != nil && editor_entry_transform_edited(entry, object))
		stored.has_pending = entry.has_pending
		stored.position = entry.position
		stored.rotation_degrees = entry.rotation_degrees
		stored.sphere_radius = entry.sphere_radius
		stored.sphere_uv_projection = entry.sphere_uv_projection
		stored.cone_radius = entry.cone_radius
		stored.cone_height = entry.cone_height
		stored.cube_size = entry.cube_size
		stored.mesh_scale = entry.mesh_scale
		stored.surface_direction = entry.surface_direction
		stored.triangle_positions = entry.triangle_positions
	}

	for slot_index in 0 ..< material_editor_slot_count {
		slot := &material_editor_slots[slot_index]
		if slot.material == nil {
			continue
		}

		owner_entry_index := editor_slot_owner_entry_index(slot)
		if owner_entry_index < 0 {
			scene_log(.WARNING, "editor snapshot: one material draft has no owner and was skipped")
			continue
		}

		owner_entry := &inspector_entries[owner_entry_index]
		if !editor_slot_included(slot, owner_entry) {
			continue
		}

		kind, object_index, valid := inspector_kind_and_index_from_entry(owner_entry_index)
		if !valid {
			continue
		}

		draft := &slot.draft
		stored := &snapshot.slots[slot_index]
		stored.has_slot = true
		stored.owner_kind = kind
		stored.owner_index = object_index
		stored.gloss = draft.gloss
		stored.reflectivity = draft.reflectivity
		stored.shader_kind = draft.shader_kind
		stored.plain_red = draft.plain_red
		stored.plain_green = draft.plain_green
		stored.plain_blue = draft.plain_blue
		stored.plain_alpha = draft.plain_alpha
		stored.checker_first_red = draft.checker_first_red
		stored.checker_first_green = draft.checker_first_green
		stored.checker_first_blue = draft.checker_first_blue
		stored.checker_first_alpha = draft.checker_first_alpha
		stored.checker_second_red = draft.checker_second_red
		stored.checker_second_green = draft.checker_second_green
		stored.checker_second_blue = draft.checker_second_blue
		stored.checker_second_alpha = draft.checker_second_alpha
		stored.checkerboard_size = draft.checkerboard_size
		stored.checkerboard_uv_offset_x = draft.checkerboard_uv_offset_x
		stored.checkerboard_uv_offset_y = draft.checkerboard_uv_offset_y
		stored.checkerboard_projection = draft.checkerboard_projection
		stored.checkerboard_uv_scale_x = draft.checkerboard_uv_scale_x
		stored.checkerboard_uv_scale_y = draft.checkerboard_uv_scale_y
		stored.texture_coordinate_scale_x = draft.texture_coordinate_scale_x
		stored.texture_coordinate_scale_y = draft.texture_coordinate_scale_y
		stored.texture_filter = draft.texture_filter
		stored.normal_map_strength = draft.normal_map_strength
		stored.texture_path_buffer = draft.texture_path_buffer
		stored.texture_path_length = min(draft.texture_path_length, MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		stored.normal_map_path_buffer = draft.normal_map_path_buffer
		stored.normal_map_path_length = min(draft.normal_map_path_length, MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		stored.texture_source_path_buffer = draft.texture_source_path_buffer
		stored.texture_source_path_length = min(draft.texture_source_path_length, MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		stored.normal_map_source_path_buffer = draft.normal_map_source_path_buffer
		stored.normal_map_source_path_length = min(draft.normal_map_source_path_length, MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		stored.reload_texture = draft.has_loaded_texture
		stored.reload_normal_map = draft.has_loaded_normal_map
		stored.normal_map_cleared = draft.normal_map_cleared
		stored.existing_texture_width = draft.existing_texture_width
		stored.existing_texture_height = draft.existing_texture_height
		stored.status_buffer = draft.status_buffer
		stored.status_length = min(draft.status_length, MATERIAL_EDITOR_STATUS_BUFFER_SIZE)
		stored.status_is_error = draft.status_is_error
		stored.has_pending_changes = slot.has_pending_changes
		stored.draft_change_count = slot.draft_change_count
		stored.failed_change_count = slot.failed_change_count
	}
}

editor_load_texture_from_buffer :: proc(
	text_buffer: []u8,
	text_length: int,
	label: string,
) -> (data: []rl.Color, width, height: int, ok: bool) {
	clamped_length := min(max(text_length, 0), len(text_buffer))
	if clamped_length <= 0 {
		scene_log(.ERROR, fmt.tprintf("editor snapshot: %s path is empty, texture not reloaded", label))
		return
	}

	path_text := string(text_buffer[:clamped_length])
	path_as_cstring := strings.clone_to_cstring(path_text, context.temp_allocator)
	loaded_width, loaded_height, loaded_data, loaded := texture_load_rgba(path_as_cstring)
	if !loaded {
		scene_log(.ERROR, fmt.tprintf("editor snapshot: could not reload %s texture from path %s", label, path_text))
		return
	}

	return loaded_data, loaded_width, loaded_height, true
}

restore_editor_snapshot :: proc(snapshot: ^Editor_Snapshot) {
	if snapshot == nil || snapshot.version != EDITOR_SNAPSHOT_VERSION {
		if snapshot != nil {
			scene_log(.WARNING, "editor snapshot ignored: version does not match")
		}
		return
	}

	restored_entries := 0
	for stored in snapshot.entries {
		if !stored.has_record {
			continue
		}

		if inspector_object_at(stored.kind, stored.object_index) == nil {
			scene_log(
				.WARNING,
				fmt.tprintf(
					"editor snapshot: %s %d no longer exists and was skipped",
					inspector_kind_name(stored.kind),
					stored.object_index,
				),
			)
			continue
		}

		// unedited entries stay uninitialized. they resync from the new
		// scene defaults, so code changes win over old untouched drafts.
		if !stored.transform_edited && !stored.has_pending {
			continue
		}

		entry := inspector_entry_for(stored.kind, stored.object_index)
		if entry == nil {
			continue
		}

		if stored.transform_edited {
			entry.position = stored.position
			entry.rotation_degrees = stored.rotation_degrees
			entry.sphere_radius = stored.sphere_radius
			entry.sphere_uv_projection = stored.sphere_uv_projection
			entry.cone_radius = stored.cone_radius
			entry.cone_height = stored.cone_height
			entry.cube_size = stored.cube_size
			entry.mesh_scale = stored.mesh_scale
			entry.surface_direction = stored.surface_direction
			entry.triangle_positions = stored.triangle_positions
		}
		entry.has_pending = stored.has_pending
		entry.transform_edited = stored.transform_edited

		// an edit that was already applied before the reload has no
		// pending flag in the snapshot. the new module live object
		// still holds the code default, so mark it pending again when
		// the restored draft differs from live. the integrator then
		// applies it on the first idle frames, like a material draft.
		live_object := inspector_object_at(stored.kind, stored.object_index)
		if stored.transform_edited && live_object != nil && editor_entry_transform_edited(entry, live_object) {
			entry.has_pending = true
		}
		restored_entries += 1
	}

	restored_slots := 0
	for slot_position in 0 ..< len(snapshot.slots) {
		stored := &snapshot.slots[slot_position]
		if !stored.has_slot {
			continue
		}

		entry := inspector_entry_for(stored.owner_kind, stored.owner_index)
		if entry == nil {
			scene_log(
				.WARNING,
				fmt.tprintf(
					"editor snapshot: material for %s %d was skipped",
					inspector_kind_name(stored.owner_kind),
					stored.owner_index,
				),
			)
			continue
		}

		slot_index, _ := material_editor_slot_for_material(&entry.material)
		slot := &material_editor_slots[slot_index]
		draft := &slot.draft
		draft.gloss = stored.gloss
		draft.reflectivity = stored.reflectivity
		draft.shader_kind = stored.shader_kind
		draft.plain_red = stored.plain_red
		draft.plain_green = stored.plain_green
		draft.plain_blue = stored.plain_blue
		draft.plain_alpha = stored.plain_alpha
		draft.checker_first_red = stored.checker_first_red
		draft.checker_first_green = stored.checker_first_green
		draft.checker_first_blue = stored.checker_first_blue
		draft.checker_first_alpha = stored.checker_first_alpha
		draft.checker_second_red = stored.checker_second_red
		draft.checker_second_green = stored.checker_second_green
		draft.checker_second_blue = stored.checker_second_blue
		draft.checker_second_alpha = stored.checker_second_alpha
		draft.checkerboard_size = stored.checkerboard_size
		draft.checkerboard_uv_offset_x = stored.checkerboard_uv_offset_x
		draft.checkerboard_uv_offset_y = stored.checkerboard_uv_offset_y
		draft.checkerboard_projection = stored.checkerboard_projection
		draft.checkerboard_uv_scale_x = stored.checkerboard_uv_scale_x
		draft.checkerboard_uv_scale_y = stored.checkerboard_uv_scale_y
		draft.texture_coordinate_scale_x = stored.texture_coordinate_scale_x
		draft.texture_coordinate_scale_y = stored.texture_coordinate_scale_y
		draft.texture_filter = stored.texture_filter
		draft.normal_map_strength = stored.normal_map_strength
		draft.texture_path_buffer = stored.texture_path_buffer
		draft.texture_path_length = min(max(stored.texture_path_length, 0), MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		draft.normal_map_path_buffer = stored.normal_map_path_buffer
		draft.normal_map_path_length = min(max(stored.normal_map_path_length, 0), MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		draft.texture_source_path_buffer = stored.texture_source_path_buffer
		draft.texture_source_path_length = min(max(stored.texture_source_path_length, 0), MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		draft.normal_map_source_path_buffer = stored.normal_map_source_path_buffer
		draft.normal_map_source_path_length = min(max(stored.normal_map_source_path_length, 0), MATERIAL_EDITOR_PATH_BUFFER_SIZE)
		draft.loaded_texture_data = nil
		draft.loaded_texture_width = 0
		draft.loaded_texture_height = 0
		draft.has_loaded_texture = false
		draft.loaded_normal_map_data = nil
		draft.loaded_normal_map_width = 0
		draft.loaded_normal_map_height = 0
		draft.has_loaded_normal_map = false
		draft.normal_map_cleared = stored.normal_map_cleared
		draft.existing_texture_width = stored.existing_texture_width
		draft.existing_texture_height = stored.existing_texture_height
		draft.status_buffer = stored.status_buffer
		draft.status_length = min(max(stored.status_length, 0), MATERIAL_EDITOR_STATUS_BUFFER_SIZE)
		draft.status_is_error = stored.status_is_error

		if stored.reload_texture {
			loaded_data, loaded_width, loaded_height, loaded_ok := editor_load_texture_from_buffer(
				stored.texture_path_buffer[:],
				stored.texture_path_length,
				"texture",
			)
			if loaded_ok {
				draft.loaded_texture_data = loaded_data
				draft.loaded_texture_width = loaded_width
				draft.loaded_texture_height = loaded_height
				draft.has_loaded_texture = true
			}
		}

		if stored.reload_normal_map {
			loaded_data, loaded_width, loaded_height, loaded_ok := editor_load_texture_from_buffer(
				stored.normal_map_path_buffer[:],
				stored.normal_map_path_length,
				"normal map",
			)
			if loaded_ok {
				draft.loaded_normal_map_data = loaded_data
				draft.loaded_normal_map_width = loaded_width
				draft.loaded_normal_map_height = loaded_height
				draft.has_loaded_normal_map = true
			}
		}

		slot.draft_change_count = stored.draft_change_count
		slot.failed_change_count = stored.failed_change_count
		slot.changed_in_last_apply = false
		slot.last_used_frame_count = material_editor_frame_count
		slot.has_pending_changes = stored.has_pending_changes ||
			!material_editor_draft_matches_material(draft, entry.material)
		restored_slots += 1
	}

	switch snapshot.mode {
	case .TRANSLATE, .ROTATE, .SCALE:
		inspector_mode = snapshot.mode
	case:
		inspector_mode = .TRANSLATE
	}
	inspector_local_axes = snapshot.local_axes
	inspector_collapsed = snapshot.collapsed
	inspector_collapsed_applied = snapshot.collapsed
	if snapshot.expanded_height > 0 {
		inspector_expanded_height = snapshot.expanded_height
	}

	if snapshot.has_selection && snapshot.selected_is_light {
		// the draft list syncs from the new live list here. a saved
		// light index outside it clears the selection, like objects.
		if inspector_draft_light_at(snapshot.selected_light_index) != nil {
			inspector_select_light(snapshot.selected_light_index)
		} else {
			inspector_clear_selection()
			scene_log(.WARNING, "editor snapshot: saved light selection no longer exists")
		}
	} else if snapshot.has_selection {
		if inspector_object_at(snapshot.selected_kind, snapshot.selected_index) != nil {
			inspector_select(snapshot.selected_kind, snapshot.selected_index)
		} else {
			inspector_clear_selection()
			scene_log(.WARNING, "editor snapshot: saved selection no longer exists")
		}
	} else {
		inspector_clear_selection()
	}

	scene_log(
		.INFO,
		fmt.tprintf(
			"editor snapshot restored: %d entries, %d materials, mode %s",
			restored_entries,
			restored_slots,
			inspector_mode_name(),
		),
	)
}

