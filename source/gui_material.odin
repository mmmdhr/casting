package game

import "core:fmt"
import m "core:math"
import "core:strings"
import orui "../thirdparty/orui/src"
import rl "vendor:raylib"

// this file holds the material editor for the object inspector window.
// the editor writes only to a draft copy while the user edits controls.
// the material that the renderer reads changes only in
// material_editor_apply, and the host calls that procedure when the
// renderer is idle. this rule keeps renderer worker threads safe.

MATERIAL_EDITOR_SLOT_COUNT :: 32
MATERIAL_EDITOR_PATH_BUFFER_SIZE :: 512
MATERIAL_EDITOR_STATUS_BUFFER_SIZE :: 256

Material_Shader_Kind :: enum {
	PLAIN_COLOR,
	CHECKERBOARD,
	TEXTURE,
}

Material_Editor_Draft :: struct {
	gloss:      f32,
	reflectivity: f32,
	shader_kind:  Material_Shader_Kind,

	plain_red:   f32,
	plain_green: f32,
	plain_blue:  f32,
	plain_alpha: f32,

	checker_first_red:   f32,
	checker_first_green: f32,
	checker_first_blue:  f32,
	checker_first_alpha: f32,
	checker_second_red:   f32,
	checker_second_green: f32,
	checker_second_blue:  f32,
	checker_second_alpha: f32,
	checkerboard_size:    f32,
	checkerboard_uv_offset_x: f32,
	checkerboard_uv_offset_y: f32,
	checkerboard_projection: Sphere_UV_Projection,
	checkerboard_uv_scale_x: f32,
	checkerboard_uv_scale_y: f32,

	texture_coordinate_scale_x: f32,
	texture_coordinate_scale_y: f32,
	texture_filter:             Texture_Filter,
	normal_map_strength:        f32,

	texture_path_buffer:   [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	texture_path_length:   int,
	normal_map_path_buffer: [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	normal_map_path_length: int,

	// orui text inputs edit builders. the buffers above mirror the builders.
	// the mirror keeps the snapshot, the file picker, and the loaders unchanged.
	texture_path_input:     strings.Builder,
	normal_map_path_input:  strings.Builder,

	texture_source_path_buffer:   [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	texture_source_path_length:   int,
	normal_map_source_path_buffer: [MATERIAL_EDITOR_PATH_BUFFER_SIZE]u8,
	normal_map_source_path_length: int,

	loaded_texture_data:   []rl.Color,
	loaded_texture_width:  int,
	loaded_texture_height: int,
	has_loaded_texture:    bool,

	loaded_normal_map_data:   []rl.Color,
	loaded_normal_map_width:  int,
	loaded_normal_map_height: int,
	has_loaded_normal_map:    bool,
	normal_map_cleared:       bool,

	existing_texture_width:  int,
	existing_texture_height: int,

	status_buffer:   [MATERIAL_EDITOR_STATUS_BUFFER_SIZE]u8,
	status_length:   int,
	status_is_error: bool,
}

Material_Editor_Slot :: struct {
	material:              ^Material,
	draft:                 Material_Editor_Draft,
	has_pending_changes:   bool,
	changed_in_last_apply: bool,
	draft_change_count:    int,
	failed_change_count:   int,
	last_used_frame_count: int,
}

material_editor_slots: [MATERIAL_EDITOR_SLOT_COUNT]Material_Editor_Slot
material_editor_slot_count: int
material_editor_active_material: ^Material
material_editor_frame_count: int

material_editor_copy_text :: proc(destination: []u8, text: string) -> int {
	count := min(len(text), len(destination))

	for index in 0 ..< count {
		destination[index] = text[index]
	}

	if count < len(destination) {
		destination[count] = 0
	}

	return count
}

// free the path builders of one slot. safe on a zero slot.
material_editor_destroy_path_builders :: proc(slot: ^Material_Editor_Slot) {
	if slot.draft.texture_path_input.buf != nil {
		strings.builder_destroy(&slot.draft.texture_path_input)
	}
	if slot.draft.normal_map_path_input.buf != nil {
		strings.builder_destroy(&slot.draft.normal_map_path_input)
	}
	slot.draft.texture_path_input = {}
	slot.draft.normal_map_path_input = {}
}

// copy every live path builder into its mirror buffer.
// the snapshot save in the inspector calls this before it copies the buffers.
material_editor_sync_path_buffers :: proc() {
	for slot_index in 0 ..< material_editor_slot_count {
		draft := &material_editor_slots[slot_index].draft

		if draft.texture_path_input.buf != nil {
			draft.texture_path_length = material_editor_copy_text(
				draft.texture_path_buffer[:],
				string(draft.texture_path_input.buf[:]),
			)
		}
		if draft.normal_map_path_input.buf != nil {
			draft.normal_map_path_length = material_editor_copy_text(
				draft.normal_map_path_buffer[:],
				string(draft.normal_map_path_input.buf[:]),
			)
		}
	}
}

material_editor_slot_index_of :: proc(slot: ^Material_Editor_Slot) -> int {
	for slot_index in 0 ..< MATERIAL_EDITOR_SLOT_COUNT {
		if &material_editor_slots[slot_index] == slot {
			return slot_index
		}
	}

	return 0
}

// one editable path text input. the builder holds the live text.
// the buffer mirrors the builder after each draw.
// a buffer written by the file picker or the snapshot replaces the builder text when the input is not focused.
// return changed for a builder edit this frame. submitted is true on enter only.
material_editor_path_input :: proc(
	id: orui.Id,
	builder: ^strings.Builder,
	buffer: []u8,
	text_length: ^int,
) -> (changed: bool, submitted: bool) {
	if builder.buf == nil {
		builder^ = strings.builder_make()
	}

	clamped_length := clamp(text_length^, 0, len(buffer))
	text_length^ = clamped_length

	if !orui.focused(id) && string(builder.buf[:]) != string(buffer[:clamped_length]) {
		gui_set_builder_text(builder, string(buffer[:clamped_length]))
	}

	if len(builder.buf) > len(buffer) {
		truncated := strings.clone(string(builder.buf[:len(buffer)]), context.temp_allocator)
		gui_set_builder_text(builder, truncated)
	}

	old_text := strings.clone(string(buffer[:text_length^]), context.temp_allocator)
	submit_raw := orui.text_input(
		orui.id(id),
		builder,
		{
			width = orui.grow(),
			height = orui.fixed(GUI_ROW_HEIGHT),
			padding = orui.padding(6, 3),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			background_color = GUI_INPUT_BG,
			border = orui.border(1),
			border_color = orui.focused() ? GUI_ACCENT_BG : GUI_BORDER_COL,
			corner_radius = orui.corner(3),
			overflow = .Visible,
			clip = {.Intersect, {}},
			scroll = orui.scroll(.Horizontal),
		},
	)

	text_length^ = material_editor_copy_text(buffer, string(builder.buf[:]))
	changed = string(buffer[:text_length^]) != old_text
	submitted = submit_raw && (rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER))
	return changed, submitted
}

material_editor_set_status :: proc(slot: ^Material_Editor_Slot, is_error: bool, message: string) {
	slot.draft.status_is_error = is_error
	slot.draft.status_length = material_editor_copy_text(slot.draft.status_buffer[:], message)
}

material_editor_byte_from_component :: proc(value: f32) -> u8 {
	return u8(m.round(clamp(value, 0, 255)))
}

material_editor_color_from_components :: proc(red, green, blue, alpha: f32) -> rl.Color {
	return rl.Color {
		material_editor_byte_from_component(red),
		material_editor_byte_from_component(green),
		material_editor_byte_from_component(blue),
		material_editor_byte_from_component(alpha),
	}
}

material_editor_free_loaded_pixels :: proc(draft: ^Material_Editor_Draft) {
	delete(draft.loaded_texture_data)
	draft.loaded_texture_data = nil
	draft.loaded_texture_width = 0
	draft.loaded_texture_height = 0
	draft.has_loaded_texture = false

	delete(draft.loaded_normal_map_data)
	draft.loaded_normal_map_data = nil
	draft.loaded_normal_map_width = 0
	draft.loaded_normal_map_height = 0
	draft.has_loaded_normal_map = false
}

material_editor_initialize_draft :: proc(slot: ^Material_Editor_Slot, preserve_paths: bool) {
	draft := &slot.draft

	saved_texture_path_buffer := draft.texture_path_buffer
	saved_texture_path_length := draft.texture_path_length
	saved_normal_map_path_buffer := draft.normal_map_path_buffer
	saved_normal_map_path_length := draft.normal_map_path_length
	saved_status_buffer := draft.status_buffer
	saved_status_length := draft.status_length
	saved_status_is_error := draft.status_is_error

	material_editor_free_loaded_pixels(draft)

	draft.texture_path_buffer = {}
	draft.texture_path_length = 0
	draft.normal_map_path_buffer = {}
	draft.normal_map_path_length = 0
	draft.texture_source_path_buffer = {}
	draft.texture_source_path_length = 0
	draft.normal_map_source_path_buffer = {}
	draft.normal_map_source_path_length = 0
	draft.status_buffer = {}
	draft.status_length = 0
	draft.status_is_error = false
	draft.normal_map_cleared = false
	draft.existing_texture_width = 0
	draft.existing_texture_height = 0

	draft.gloss = slot.material.phong_exp
	draft.reflectivity = clamp(slot.material.reflectivity, 0, 1)

	draft.plain_red = 0
	draft.plain_green = 0
	draft.plain_blue = 0
	draft.plain_alpha = 255

	draft.checker_first_red = 255
	draft.checker_first_green = 255
	draft.checker_first_blue = 255
	draft.checker_first_alpha = 255
	draft.checker_second_red = 0
	draft.checker_second_green = 0
	draft.checker_second_blue = 0
	draft.checker_second_alpha = 255
	draft.checkerboard_size = 4
	draft.checkerboard_uv_offset_x = 0
	draft.checkerboard_uv_offset_y = 0
	draft.checkerboard_projection = .ORTHOGRAPHIC
	draft.checkerboard_uv_scale_x = 1
	draft.checkerboard_uv_scale_y = 1

	draft.texture_coordinate_scale_x = 1
	draft.texture_coordinate_scale_y = 1
	draft.texture_filter = .NEAREST
	draft.normal_map_strength = 1
	draft.shader_kind = .PLAIN_COLOR

	switch shader_value in slot.material.shader {
	case nil:
		// a zero material has no shader value. the renderer reads it
		// as black, so the draft starts from the plain black default.
		draft.shader_kind = .PLAIN_COLOR
	case Plain_Color_Shader:
		draft.shader_kind = .PLAIN_COLOR
		draft.plain_red = f32(shader_value.color.r)
		draft.plain_green = f32(shader_value.color.g)
		draft.plain_blue = f32(shader_value.color.b)
		draft.plain_alpha = f32(shader_value.color.a)
	case Checkerboard_Shader:
		draft.shader_kind = .CHECKERBOARD
		draft.checker_first_red = f32(shader_value.col1.r)
		draft.checker_first_green = f32(shader_value.col1.g)
		draft.checker_first_blue = f32(shader_value.col1.b)
		draft.checker_first_alpha = f32(shader_value.col1.a)
		draft.checker_second_red = f32(shader_value.col2.r)
		draft.checker_second_green = f32(shader_value.col2.g)
		draft.checker_second_blue = f32(shader_value.col2.b)
		draft.checker_second_alpha = f32(shader_value.col2.a)
		draft.checkerboard_size = shader_value.size
		draft.checkerboard_uv_offset_x = shader_value.uv_offset.x
		draft.checkerboard_uv_offset_y = shader_value.uv_offset.y
		draft.checkerboard_projection = shader_value.projection
		effective_scale := checker_uv_scale(shader_value)
		draft.checkerboard_uv_scale_x = effective_scale.x
		draft.checkerboard_uv_scale_y = effective_scale.y
	case Texture_Shader:
		draft.shader_kind = .TEXTURE
		draft.texture_coordinate_scale_x = shader_value.uv_scale.x
		draft.texture_coordinate_scale_y = shader_value.uv_scale.y
		draft.texture_filter = shader_value.filter
		draft.normal_map_strength = shader_value.normal_strength
		draft.existing_texture_width = shader_value.width
		draft.existing_texture_height = shader_value.height
	}

	if preserve_paths {
		draft.texture_path_buffer = saved_texture_path_buffer
		draft.texture_path_length = saved_texture_path_length
		draft.normal_map_path_buffer = saved_normal_map_path_buffer
		draft.normal_map_path_length = saved_normal_map_path_length
		draft.status_buffer = saved_status_buffer
		draft.status_length = saved_status_length
		draft.status_is_error = saved_status_is_error
	}

	slot.has_pending_changes = false
	slot.failed_change_count = -1
}

material_editor_draft_matches_material :: proc(draft: ^Material_Editor_Draft, material: Material) -> bool {
	if draft.gloss != material.phong_exp {
		return false
	}

	if draft.reflectivity != clamp(material.reflectivity, 0, 1) {
		return false
	}

	switch draft.shader_kind {
	case .PLAIN_COLOR:
		switch shader_value in material.shader {
		case nil:
			if material_editor_byte_from_component(draft.plain_red) != 0 {
				return false
			}
			if material_editor_byte_from_component(draft.plain_green) != 0 {
				return false
			}
			if material_editor_byte_from_component(draft.plain_blue) != 0 {
				return false
			}
			if material_editor_byte_from_component(draft.plain_alpha) != 255 {
				return false
			}

			return true
		case Plain_Color_Shader:
			if material_editor_byte_from_component(draft.plain_red) != shader_value.color.r {
				return false
			}
			if material_editor_byte_from_component(draft.plain_green) != shader_value.color.g {
				return false
			}
			if material_editor_byte_from_component(draft.plain_blue) != shader_value.color.b {
				return false
			}
			if material_editor_byte_from_component(draft.plain_alpha) != shader_value.color.a {
				return false
			}

			return true
		case Checkerboard_Shader:
			return false
		case Texture_Shader:
			return false
		}
	case .CHECKERBOARD:
		switch shader_value in material.shader {
		case Plain_Color_Shader:
			return false
		case Checkerboard_Shader:
			if material_editor_byte_from_component(draft.checker_first_red) != shader_value.col1.r {
				return false
			}
			if material_editor_byte_from_component(draft.checker_first_green) != shader_value.col1.g {
				return false
			}
			if material_editor_byte_from_component(draft.checker_first_blue) != shader_value.col1.b {
				return false
			}
			if material_editor_byte_from_component(draft.checker_first_alpha) != shader_value.col1.a {
				return false
			}
			if material_editor_byte_from_component(draft.checker_second_red) != shader_value.col2.r {
				return false
			}
			if material_editor_byte_from_component(draft.checker_second_green) != shader_value.col2.g {
				return false
			}
			if material_editor_byte_from_component(draft.checker_second_blue) != shader_value.col2.b {
				return false
			}
			if material_editor_byte_from_component(draft.checker_second_alpha) != shader_value.col2.a {
				return false
			}
			if draft.checkerboard_size != shader_value.size {
				return false
			}
			if draft.checkerboard_uv_offset_x != shader_value.uv_offset.x {
				return false
			}
			if draft.checkerboard_uv_offset_y != shader_value.uv_offset.y {
				return false
			}
			if draft.checkerboard_projection != shader_value.projection {
				return false
			}

			effective_scale := checker_uv_scale(shader_value)

			if draft.checkerboard_uv_scale_x != effective_scale.x {
				return false
			}
			if draft.checkerboard_uv_scale_y != effective_scale.y {
				return false
			}

			return true
		case Texture_Shader:
			return false
		}
	case .TEXTURE:
		switch shader_value in material.shader {
		case Plain_Color_Shader:
			return false
		case Checkerboard_Shader:
			return false
		case Texture_Shader:
			if draft.has_loaded_texture || draft.has_loaded_normal_map {
				return false
			}
			if draft.texture_coordinate_scale_x != shader_value.uv_scale.x {
				return false
			}
			if draft.texture_coordinate_scale_y != shader_value.uv_scale.y {
				return false
			}
			if draft.texture_filter != shader_value.filter {
				return false
			}
			if draft.normal_map_cleared && shader_value.normal_data != nil {
				return false
			}
			if shader_value.normal_data != nil &&
			   !draft.normal_map_cleared &&
			   draft.normal_map_strength != shader_value.normal_strength {
				return false
			}

			return true
		}
	}

	return false
}

material_editor_slot_for_material :: proc(material: ^Material) -> (slot_index: int, is_new: bool) {
	for index in 0 ..< material_editor_slot_count {
		if material_editor_slots[index].material == material {
			return index, false
		}
	}

	if material_editor_slot_count < len(material_editor_slots) {
		slot_index = material_editor_slot_count
		material_editor_slot_count += 1
	} else {
		slot_index = 0
		oldest_frame_count := material_editor_slots[0].last_used_frame_count

		for index in 1 ..< len(material_editor_slots) {
			if material_editor_slots[index].last_used_frame_count < oldest_frame_count {
				oldest_frame_count = material_editor_slots[index].last_used_frame_count
				slot_index = index
			}
		}

		material_editor_free_loaded_pixels(&material_editor_slots[slot_index].draft)
		scene_log(
			.WARNING,
			"material editor: the pending material storage was full, so pending changes for one material were discarded",
		)
	}

	material_editor_destroy_path_builders(&material_editor_slots[slot_index])
	material_editor_slots[slot_index] = {}
	material_editor_slots[slot_index].material = material
	material_editor_initialize_draft(&material_editor_slots[slot_index], false)

	return slot_index, true
}

material_editor_slider :: proc(label: string, value: ^f32, low, high: f32) -> bool {
	value_before := value^
	gui_float_slider(label, value, low, high)

	return value^ != value_before
}

// the heading names the group once. short labels keep each row in the panel width.
// slider ids come from the value address. a label change keeps the same control state.
material_editor_draw_color_controls :: proc(
	heading_id: orui.Id,
	heading: string,
	red: ^f32,
	green: ^f32,
	blue: ^f32,
	alpha: ^f32,
) -> bool {
	changed := false

	gui_label_row(heading_id, heading)

	if material_editor_slider("R", red, 0, 255) {
		changed = true
	}

	if material_editor_slider("G", green, 0, 255) {
		changed = true
	}

	if material_editor_slider("B", blue, 0, 255) {
		changed = true
	}

	if material_editor_slider("A", alpha, 0, 255) {
		changed = true
	}

	return changed
}

material_editor_load_texture :: proc(slot: ^Material_Editor_Slot) -> bool {
	draft := &slot.draft
	path_text := string(draft.texture_path_buffer[:draft.texture_path_length])

	if len(path_text) == 0 {
		material_editor_set_status(slot, true, "texture path is empty")
		scene_log(.ERROR, "material editor: texture path is empty")

		return false
	}

	path_as_cstring := strings.clone_to_cstring(path_text)
	defer delete(path_as_cstring)

	texture_width, texture_height, texture_data, loaded := texture_load_rgba(path_as_cstring)

	if !loaded {
		message := fmt.tprintf(
			"material editor: could not load texture from path \"%s\"; the original material was kept",
			path_text,
		)
		material_editor_set_status(slot, true, message)
		scene_log(.ERROR, message)

		return false
	}

	delete(draft.loaded_texture_data)
	draft.loaded_texture_data = texture_data
	draft.loaded_texture_width = texture_width
	draft.loaded_texture_height = texture_height
	draft.has_loaded_texture = true
	draft.texture_source_path_length = material_editor_copy_text(
		draft.texture_source_path_buffer[:],
		path_text,
	)
	draft.shader_kind = .TEXTURE

	message := fmt.tprintf(
		"material editor: loaded texture \"%s\" (%d x %d)",
		path_text,
		texture_width,
		texture_height,
	)
	material_editor_set_status(slot, false, message)
	scene_log(.INFO, message)

	return true
}

material_editor_load_normal_map :: proc(slot: ^Material_Editor_Slot) -> bool {
	draft := &slot.draft
	path_text := string(draft.normal_map_path_buffer[:draft.normal_map_path_length])

	if len(path_text) == 0 {
		material_editor_set_status(slot, true, "normal map path is empty")
		scene_log(.ERROR, "material editor: normal map path is empty")

		return false
	}

	path_as_cstring := strings.clone_to_cstring(path_text)
	defer delete(path_as_cstring)

	texture_width, texture_height, texture_data, loaded := texture_load_rgba(path_as_cstring)

	if !loaded {
		message := fmt.tprintf(
			"material editor: could not load normal map from path \"%s\"; the original material was kept",
			path_text,
		)
		material_editor_set_status(slot, true, message)
		scene_log(.ERROR, message)

		return false
	}

	delete(draft.loaded_normal_map_data)
	draft.loaded_normal_map_data = texture_data
	draft.loaded_normal_map_width = texture_width
	draft.loaded_normal_map_height = texture_height
	draft.has_loaded_normal_map = true
	draft.normal_map_cleared = false
	draft.normal_map_source_path_length = material_editor_copy_text(
		draft.normal_map_source_path_buffer[:],
		path_text,
	)

	message := fmt.tprintf(
		"material editor: loaded normal map \"%s\" (%d x %d)",
		path_text,
		texture_width,
		texture_height,
	)
	material_editor_set_status(slot, false, message)
	scene_log(.INFO, message)

	return true
}

material_editor_clear_normal_map :: proc(slot: ^Material_Editor_Slot) {
	draft := &slot.draft

	delete(draft.loaded_normal_map_data)
	draft.loaded_normal_map_data = nil
	draft.loaded_normal_map_width = 0
	draft.loaded_normal_map_height = 0
	draft.has_loaded_normal_map = false
	draft.normal_map_cleared = true
	draft.normal_map_source_path_length = 0

	material_editor_set_status(slot, false, "Normal map cleared")
	scene_log(.INFO, "material editor: normal map cleared")
}

material_editor_draw_texture_path_controls :: proc(slot: ^Material_Editor_Slot) -> bool {
	draft := &slot.draft
	slot_index := material_editor_slot_index_of(slot)
	base_id := orui.to_id("material", slot_index)
	changed := false

	// label, editable path, browse, and load sit in one row.
	// browse opens the file picker for this texture path buffer.
	gui_row_begin(orui.to_id(base_id, 20))

	orui.label(
		orui.id(base_id, 21),
		"Texture",
		{
			width = orui.fixed(56),
			height = orui.fixed(GUI_ROW_HEIGHT),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			align = {.Start, .Center},
			overflow = .Visible,
			disabled = .True,
		},
	)

	path_changed, path_submitted := material_editor_path_input(
		orui.to_id(base_id, 22),
		&draft.texture_path_input,
		draft.texture_path_buffer[:],
		&draft.texture_path_length,
	)
	if path_changed {
		changed = true
	}
	if path_submitted {
		material_editor_load_texture(slot)
		changed = true
	}

	if gui_button_width(orui.to_id(base_id, 23), "Browse", 58) {
		if file_picker_open_for(slot.material, draft.texture_path_buffer[:]) {
			file_picker_close()
		} else {
			path_text := string(draft.texture_path_buffer[:draft.texture_path_length])
			file_picker_open(slot.material, draft.texture_path_buffer[:], &draft.texture_path_length, path_text)
		}
	}

	if gui_button_width(orui.to_id(base_id, 24), "Load", 48) {
		material_editor_load_texture(slot)
		changed = true
	}

	gui_row_end()

	if file_picker_open_for(slot.material, draft.texture_path_buffer[:]) && file_picker_draw() {
		path_text := string(draft.texture_path_buffer[:draft.texture_path_length])
		material_editor_set_status(slot, false, fmt.tprintf("Selected texture path \"%s\"", path_text))
		changed = true
	}

	return changed
}

material_editor_draw_normal_map_controls :: proc(slot: ^Material_Editor_Slot) -> bool {
	draft := &slot.draft
	slot_index := material_editor_slot_index_of(slot)
	base_id := orui.to_id("material", slot_index)
	changed := false

	// label, editable path, browse, and load sit in one row.
	// browse opens the file picker for this normal map path buffer.
	gui_row_begin(orui.to_id(base_id, 30))

	orui.label(
		orui.id(base_id, 31),
		"Normal",
		{
			width = orui.fixed(56),
			height = orui.fixed(GUI_ROW_HEIGHT),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			align = {.Start, .Center},
			overflow = .Visible,
			disabled = .True,
		},
	)

	path_changed, path_submitted := material_editor_path_input(
		orui.to_id(base_id, 32),
		&draft.normal_map_path_input,
		draft.normal_map_path_buffer[:],
		&draft.normal_map_path_length,
	)
	if path_changed {
		changed = true
	}
	if path_submitted {
		material_editor_load_normal_map(slot)
		changed = true
	}

	if gui_button_width(orui.to_id(base_id, 33), "Browse", 58) {
		if file_picker_open_for(slot.material, draft.normal_map_path_buffer[:]) {
			file_picker_close()
		} else {
			path_text := string(draft.normal_map_path_buffer[:draft.normal_map_path_length])
			file_picker_open(slot.material, draft.normal_map_path_buffer[:], &draft.normal_map_path_length, path_text)
		}
	}

	if gui_button_width(orui.to_id(base_id, 34), "Load", 48) {
		material_editor_load_normal_map(slot)
		changed = true
	}

	gui_row_end()

	if gui_button_width(orui.to_id(base_id, 35), "Clear normal map", 110) {
		material_editor_clear_normal_map(slot)
		changed = true
	}

	if file_picker_open_for(slot.material, draft.normal_map_path_buffer[:]) && file_picker_draw() {
		path_text := string(draft.normal_map_path_buffer[:draft.normal_map_path_length])
		material_editor_set_status(slot, false, fmt.tprintf("Selected normal map path \"%s\"", path_text))
		changed = true
	}

	return changed
}

material_editor_draw :: proc(object: GameObjectPtr, material: ^Material) {
	selected_material := material

	if selected_material == nil {
		switch selected_object in object {
		case ^Sphere:
			selected_material = &selected_object.mat
		case ^Surface:
			selected_material = &selected_object.mat
		case ^Triangle:
			selected_material = &selected_object.mat
		case ^Cone:
			selected_material = &selected_object.mat
		case ^Cube:
			selected_material = &selected_object.mat
		case ^Mesh:
			selected_material = &selected_object.mat
		}
	}

	if selected_material == nil {
		gui_label_row(gui_next_auto_id("material-none"), "No material")

		return
	}

	material_editor_frame_count += 1
	material_editor_active_material = selected_material

	slot_index, slot_is_new := material_editor_slot_for_material(selected_material)
	slot := &material_editor_slots[slot_index]
	slot.last_used_frame_count = material_editor_frame_count
	base_id := orui.to_id("material", slot_index)

	if file_picker_is_open() && file_picker_state.kind == .IMAGE && file_picker_state.owner_material != selected_material {
		// the picker writes into the draft of its owner material.
		// a selection change cancels it, so it can never write
		// into the draft of a different material.
		file_picker_close()
	}

	if !slot_is_new && !slot.has_pending_changes {
		material_editor_initialize_draft(slot, true)
	}

	draft := &slot.draft

	changed := false

	// one exclusive set of three shader kinds. radios show the active kind.
	gui_row_begin(orui.to_id(base_id, 1))
	if gui_radio(orui.to_id(base_id, 2), "Plain", draft.shader_kind == .PLAIN_COLOR) {
		if draft.shader_kind != .PLAIN_COLOR {
			draft.shader_kind = .PLAIN_COLOR
			changed = true
		}
	}
	if gui_radio(orui.to_id(base_id, 3), "Checker", draft.shader_kind == .CHECKERBOARD) {
		if draft.shader_kind != .CHECKERBOARD {
			draft.shader_kind = .CHECKERBOARD
			changed = true
		}
	}
	if gui_radio(orui.to_id(base_id, 4), "Texture", draft.shader_kind == .TEXTURE) {
		if draft.shader_kind != .TEXTURE {
			draft.shader_kind = .TEXTURE
			changed = true
		}
	}
	gui_row_end()

	gloss_low := min(f32(0), draft.gloss)
	gloss_high := max(f32(2000), draft.gloss)

	if material_editor_slider("Gloss", &draft.gloss, gloss_low, gloss_high) {
		changed = true
	}
	if material_editor_slider("Reflectivity", &draft.reflectivity, 0, 1) {
		changed = true
	}

	switch draft.shader_kind {
	case .PLAIN_COLOR:
		if material_editor_draw_color_controls(
			orui.to_id(base_id, 55),
			"Plain color",
			&draft.plain_red,
			&draft.plain_green,
			&draft.plain_blue,
			&draft.plain_alpha,
		) {
			changed = true
		}
	case .CHECKERBOARD:
		if material_editor_draw_color_controls(
			orui.to_id(base_id, 56),
			"First color",
			&draft.checker_first_red,
			&draft.checker_first_green,
			&draft.checker_first_blue,
			&draft.checker_first_alpha,
		) {
			changed = true
		}
		if material_editor_draw_color_controls(
			orui.to_id(base_id, 57),
			"Second color",
			&draft.checker_second_red,
			&draft.checker_second_green,
			&draft.checker_second_blue,
			&draft.checker_second_alpha,
		) {
			changed = true
		}

		checker_size_low := min(f32(0), draft.checkerboard_size)
		checker_size_high := max(f32(64), draft.checkerboard_size)

		if material_editor_slider("Size", &draft.checkerboard_size, checker_size_low, checker_size_high) {
			changed = true
		}

		checker_offset_x_low := min(f32(-1), draft.checkerboard_uv_offset_x)
		checker_offset_x_high := max(f32(1), draft.checkerboard_uv_offset_x)

		gui_label_row(orui.to_id(base_id, 58), "UV offset")

		if material_editor_slider("X", &draft.checkerboard_uv_offset_x, checker_offset_x_low, checker_offset_x_high) {
			changed = true
		}

		checker_offset_y_low := min(f32(-1), draft.checkerboard_uv_offset_y)
		checker_offset_y_high := max(f32(1), draft.checkerboard_uv_offset_y)

		if material_editor_slider("Y", &draft.checkerboard_uv_offset_y, checker_offset_y_low, checker_offset_y_high) {
			changed = true
		}

		// one exclusive set of two unwraps. radios show the active unwrap.
		gui_row_begin(orui.to_id(base_id, 52))
		if gui_radio(orui.to_id(base_id, 53), "Orthographic", draft.checkerboard_projection == .ORTHOGRAPHIC) {
			if draft.checkerboard_projection != .ORTHOGRAPHIC {
				draft.checkerboard_projection = .ORTHOGRAPHIC
				changed = true
			}
		}
		if gui_radio(orui.to_id(base_id, 54), "Equirectangular", draft.checkerboard_projection == .EQUIRECTANGULAR) {
			if draft.checkerboard_projection != .EQUIRECTANGULAR {
				draft.checkerboard_projection = .EQUIRECTANGULAR
				changed = true
			}
		}
		gui_row_end()

		checker_scale_x_low := min(f32(-4), draft.checkerboard_uv_scale_x)
		checker_scale_x_high := max(f32(4), draft.checkerboard_uv_scale_x)

		gui_label_row(orui.to_id(base_id, 59), "UV scale")

		if material_editor_slider("X", &draft.checkerboard_uv_scale_x, checker_scale_x_low, checker_scale_x_high) {
			changed = true
		}

		checker_scale_y_low := min(f32(-4), draft.checkerboard_uv_scale_y)
		checker_scale_y_high := max(f32(4), draft.checkerboard_uv_scale_y)

		if material_editor_slider("Y", &draft.checkerboard_uv_scale_y, checker_scale_y_low, checker_scale_y_high) {
			changed = true
		}
	case .TEXTURE:
		if draft.has_loaded_texture {
			gui_label_row(
				orui.to_id(base_id, 40),
				fmt.tprintf(
					"Loaded texture: %d x %d",
					draft.loaded_texture_width,
					draft.loaded_texture_height,
				),
			)
		} else if draft.existing_texture_width > 0 && draft.existing_texture_height > 0 {
			gui_label_row(
				orui.to_id(base_id, 40),
				fmt.tprintf(
					"Current texture: %d x %d",
					draft.existing_texture_width,
					draft.existing_texture_height,
				),
			)
		} else {
			gui_label_row(orui.to_id(base_id, 40), "No texture loaded")
		}

		if material_editor_draw_texture_path_controls(slot) {
			changed = true
		}

		texture_scale_x_low := min(f32(-10), draft.texture_coordinate_scale_x)
		texture_scale_x_high := max(f32(10), draft.texture_coordinate_scale_x)

		gui_label_row(orui.to_id(base_id, 44), "UV scale")

		if material_editor_slider(
			"X",
			&draft.texture_coordinate_scale_x,
			texture_scale_x_low,
			texture_scale_x_high,
		) {
			changed = true
		}

		texture_scale_y_low := min(f32(-10), draft.texture_coordinate_scale_y)
		texture_scale_y_high := max(f32(10), draft.texture_coordinate_scale_y)

		if material_editor_slider(
			"Y",
			&draft.texture_coordinate_scale_y,
			texture_scale_y_low,
			texture_scale_y_high,
		) {
			changed = true
		}

		// one exclusive set of two filters. radios show the active filter.
		gui_row_begin(orui.to_id(base_id, 41))
		if gui_radio(orui.to_id(base_id, 42), "Nearest", draft.texture_filter == .NEAREST) {
			if draft.texture_filter != .NEAREST {
				draft.texture_filter = .NEAREST
				changed = true
			}
		}
		if gui_radio(orui.to_id(base_id, 43), "Bilinear", draft.texture_filter == .BILINEAR) {
			if draft.texture_filter != .BILINEAR {
				draft.texture_filter = .BILINEAR
				changed = true
			}
		}
		gui_row_end()

		if material_editor_draw_normal_map_controls(slot) {
			changed = true
		}

		normal_strength_low := min(f32(0), draft.normal_map_strength)
		normal_strength_high := max(f32(5), draft.normal_map_strength)

		if material_editor_slider(
			"Normal strength",
			&draft.normal_map_strength,
			normal_strength_low,
			normal_strength_high,
		) {
			changed = true
		}
	}

	if draft.shader_kind != .TEXTURE {
		if material_editor_draw_texture_path_controls(slot) {
			changed = true
		}
	}

	if changed {
		slot.draft_change_count += 1
	}

	slot.has_pending_changes = !material_editor_draft_matches_material(draft, selected_material^)

	if draft.status_length > 0 {
		status_text := string(draft.status_buffer[:draft.status_length])

		if draft.status_is_error {
			gui_wrap_label_row(orui.to_id(base_id, 50), fmt.tprintf("Error: %s", status_text), GUI_ERROR_TEXT_COL)
		} else {
			gui_wrap_label_row(orui.to_id(base_id, 50), status_text, GUI_TEXT_COL)
		}
	}

	if slot.has_pending_changes {
		gui_label_row(orui.to_id(base_id, 51), "Unsaved material changes")
	}
}

material_editor_pending :: proc() -> bool {
	for index in 0 ..< material_editor_slot_count {
		slot := &material_editor_slots[index]

		if slot.material == nil {
			continue
		}

		if !material_editor_draft_matches_material(&slot.draft, slot.material^) {
			return true
		}
	}

	return false
}

material_editor_typing :: proc() -> bool {
	// the camera code uses this result to ignore movement keys during
	// text entry and during file browsing. orui keeps one focused
	// text input. slider number boxes are text inputs too.
	if file_picker_is_open() {
		return true
	}

	return gui_ctx != nil && gui_ctx.focus_id != 0
}

material_editor_fail_apply :: proc(slot: ^Material_Editor_Slot, message: string) -> bool {
	slot.failed_change_count = slot.draft_change_count
	slot.has_pending_changes = true
	material_editor_set_status(slot, true, message)
	scene_log(.ERROR, message)

	return false
}

material_editor_unbind_current_texture :: proc(material: ^Material) {
	#partial switch &current_shader in material.shader {
	case Texture_Shader:
		texture_shader_unbind(&current_shader)
	}
}

material_editor_apply_slot :: proc(slot: ^Material_Editor_Slot) -> bool {
	draft := &slot.draft
	material := slot.material

	if material_editor_draft_matches_material(draft, material^) {
		slot.has_pending_changes = false

		return false
	}

	if slot.failed_change_count == slot.draft_change_count {
		slot.has_pending_changes = true

		return false
	}

	switch draft.shader_kind {
	case .PLAIN_COLOR:
		material_editor_unbind_current_texture(material)
		material.phong_exp = draft.gloss
		material.reflectivity = clamp(draft.reflectivity, 0, 1)
		material.shader = Plain_Color_Shader {
			color = material_editor_color_from_components(
				draft.plain_red,
				draft.plain_green,
				draft.plain_blue,
				draft.plain_alpha,
			),
		}
		material_editor_free_loaded_pixels(draft)
		draft.existing_texture_width = 0
		draft.existing_texture_height = 0
		draft.normal_map_cleared = false
	case .CHECKERBOARD:
		material_editor_unbind_current_texture(material)
		material.phong_exp = draft.gloss
		material.reflectivity = clamp(draft.reflectivity, 0, 1)
		material.shader = Checkerboard_Shader {
			col1 = material_editor_color_from_components(
				draft.checker_first_red,
				draft.checker_first_green,
				draft.checker_first_blue,
				draft.checker_first_alpha,
			),
			col2 = material_editor_color_from_components(
				draft.checker_second_red,
				draft.checker_second_green,
				draft.checker_second_blue,
				draft.checker_second_alpha,
			),
			size = draft.checkerboard_size,
			uv_offset = rl.Vector2{draft.checkerboard_uv_offset_x, draft.checkerboard_uv_offset_y},
			projection = draft.checkerboard_projection,
			uv_scale = rl.Vector2{draft.checkerboard_uv_scale_x, draft.checkerboard_uv_scale_y},
		}
		material_editor_free_loaded_pixels(draft)
		draft.existing_texture_width = 0
		draft.existing_texture_height = 0
		draft.normal_map_cleared = false
	case .TEXTURE:
		current_is_texture := false

		#partial switch current_shader in material.shader {
		case Texture_Shader:
			current_is_texture = true
		}

		decoded_texture_data: []rl.Color
		decoded_texture_width := 0
		decoded_texture_height := 0
		has_decoded_texture := false

		if !current_is_texture && !draft.has_loaded_texture {
			path_text := string(draft.texture_path_buffer[:draft.texture_path_length])

			if len(path_text) == 0 {
				return material_editor_fail_apply(
					slot,
					"material editor: shader kind is texture but no texture path is entered; the original material was kept",
				)
			}

			path_as_cstring := strings.clone_to_cstring(path_text)
			defer delete(path_as_cstring)

			texture_width, texture_height, texture_data, loaded := texture_load_rgba(path_as_cstring)

			if !loaded {
				message := fmt.tprintf(
					"material editor: could not load texture from path \"%s\"; the original material was kept",
					path_text,
				)

				return material_editor_fail_apply(slot, message)
			}

			decoded_texture_data = texture_data
			decoded_texture_width = texture_width
			decoded_texture_height = texture_height
			has_decoded_texture = true
		}

		material.phong_exp = draft.gloss
		material.reflectivity = clamp(draft.reflectivity, 0, 1)

		if current_is_texture && !draft.has_loaded_texture && !has_decoded_texture {
			#partial switch &current_shader in material.shader {
			case Texture_Shader:
				current_shader.uv_scale = rl.Vector2 {
					draft.texture_coordinate_scale_x,
					draft.texture_coordinate_scale_y,
				}
				current_shader.filter = draft.texture_filter

				if draft.has_loaded_normal_map {
					delete(current_shader.normal_data)
					current_shader.normal_width = draft.loaded_normal_map_width
					current_shader.normal_height = draft.loaded_normal_map_height
					current_shader.normal_data = draft.loaded_normal_map_data
					current_shader.normal_strength = draft.normal_map_strength
				} else if draft.normal_map_cleared {
					delete(current_shader.normal_data)
					current_shader.normal_data = nil
					current_shader.normal_width = 0
					current_shader.normal_height = 0
					current_shader.normal_strength = 0
				} else if current_shader.normal_data != nil {
					current_shader.normal_strength = draft.normal_map_strength
				}
			}
		} else {
			base_texture_data: []rl.Color
			base_texture_width := 0
			base_texture_height := 0

			if draft.has_loaded_texture {
				base_texture_data = draft.loaded_texture_data
				base_texture_width = draft.loaded_texture_width
				base_texture_height = draft.loaded_texture_height
			} else {
				base_texture_data = decoded_texture_data
				base_texture_width = decoded_texture_width
				base_texture_height = decoded_texture_height
			}

			normal_map_data: []rl.Color
			normal_map_width := 0
			normal_map_height := 0
			normal_map_strength := f32(0)

			if draft.has_loaded_normal_map {
				normal_map_data = draft.loaded_normal_map_data
				normal_map_width = draft.loaded_normal_map_width
				normal_map_height = draft.loaded_normal_map_height
				normal_map_strength = draft.normal_map_strength
			}

			// a scene file stores the source paths, not the pixels.
			texture_path_text: string
			if draft.has_loaded_texture {
				texture_path_text = string(draft.texture_source_path_buffer[:draft.texture_source_path_length])
			} else {
				texture_path_text = string(draft.texture_path_buffer[:draft.texture_path_length])
			}
			normal_path_text: string
			if draft.has_loaded_normal_map {
				normal_path_text = string(draft.normal_map_source_path_buffer[:draft.normal_map_source_path_length])
			}

			material_editor_unbind_current_texture(material)
			material.shader = Texture_Shader {
				width           = base_texture_width,
				height          = base_texture_height,
				data            = base_texture_data,
				normal_width    = normal_map_width,
				normal_height   = normal_map_height,
				normal_data     = normal_map_data,
				normal_strength = normal_map_strength,
				uv_scale        = rl.Vector2 {
					draft.texture_coordinate_scale_x,
					draft.texture_coordinate_scale_y,
				},
				filter          = draft.texture_filter,
				path            = strings.clone(texture_path_text),
				normal_path     = strings.clone(normal_path_text),
			}
		}

		if draft.has_loaded_texture {
			draft.loaded_texture_data = nil
			draft.existing_texture_width = draft.loaded_texture_width
			draft.existing_texture_height = draft.loaded_texture_height
			draft.loaded_texture_width = 0
			draft.loaded_texture_height = 0
			draft.has_loaded_texture = false
		} else if has_decoded_texture {
			draft.existing_texture_width = decoded_texture_width
			draft.existing_texture_height = decoded_texture_height
			path_text := string(draft.texture_path_buffer[:draft.texture_path_length])
			draft.texture_source_path_length = material_editor_copy_text(
				draft.texture_source_path_buffer[:],
				path_text,
			)
		}

		if draft.has_loaded_normal_map {
			draft.loaded_normal_map_data = nil
			draft.loaded_normal_map_width = 0
			draft.loaded_normal_map_height = 0
			draft.has_loaded_normal_map = false
		}

		draft.normal_map_cleared = false
	}

	slot.failed_change_count = -1
	slot.has_pending_changes = !material_editor_draft_matches_material(draft, material^)
	scene_log(.INFO, "material editor: material changes were applied")

	return true
}

// material_editor_changed reports whether the slot for this material
// changed during the most recent material_editor_apply call. every
// apply call resets the flag for every slot first. the inspector uses
// this result for selective write back: only materials that changed
// in that call are copied to the live objects.
material_editor_changed :: proc(material: ^Material) -> bool {
	if material == nil {
		return false
	}

	for index in 0 ..< material_editor_slot_count {
		slot := &material_editor_slots[index]

		if slot.material == material {
			return slot.changed_in_last_apply
		}
	}

	return false
}

material_editor_apply :: proc() -> bool {
	changed_any := false

	for index in 0 ..< material_editor_slot_count {
		slot := &material_editor_slots[index]
		slot.changed_in_last_apply = false

		if slot.material == nil {
			continue
		}

		if material_editor_apply_slot(slot) {
			slot.changed_in_last_apply = true
			changed_any = true
		}
	}

	return changed_any
}

// remove the slot for one material pointer. the inspector calls this
// when an object entry goes away or moves to a lower entry index.
// a later edit of the moved entry makes a fresh slot from its material.
material_editor_drop_material :: proc(material: ^Material) {
	for slot_index in 0 ..< material_editor_slot_count {
		if material_editor_slots[slot_index].material != material {
			continue
		}

		material_editor_free_loaded_pixels(&material_editor_slots[slot_index].draft)
		material_editor_destroy_path_builders(&material_editor_slots[slot_index])
		for move_index in slot_index + 1 ..< material_editor_slot_count {
			material_editor_slots[move_index - 1] = material_editor_slots[move_index]
		}
		material_editor_slot_count -= 1
		material_editor_slots[material_editor_slot_count] = {}
		if material_editor_active_material == material {
			material_editor_active_material = nil
		}
		return
	}
}

material_editor_shutdown :: proc() {
	file_picker_close()

	for index in 0 ..< material_editor_slot_count {
		material_editor_free_loaded_pixels(&material_editor_slots[index].draft)
		material_editor_destroy_path_builders(&material_editor_slots[index])
		material_editor_slots[index].material = nil
		material_editor_slots[index].has_pending_changes = false
		material_editor_slots[index].changed_in_last_apply = false
	}

	material_editor_slot_count = 0
	material_editor_active_material = nil
}
