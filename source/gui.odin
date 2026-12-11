package game

import "core:fmt"
import "core:math"
import l "core:math/linalg"
import "core:strconv"
import "core:strings"
import orui "./orui"
import rl "vendor:raylib"

// the gui uses the vendored orui package in source/orui.
// orui reads raylib input itself at orui.begin. this file feeds it no events.
// orui has element, label, container, and text input primitives only.
// buttons, radios, checkboxes, sliders, sections, and windows below build on those primitives.

gui_ctx: ^orui.Context
gui_first_frame: bool
gui_draft_settings: Render_Settings
gui_draft_viewport_mode: Viewport_Mode
gui_text_input_active: bool
gui_font: rl.Font
gui_font_is_custom: bool
gui_font_path: string

gui_render_width_input: strings.Builder
gui_render_height_input: strings.Builder
// the background color sliders edit these float parts. the draw code
// writes them back into the draft settings color each frame.
gui_background_red: f32
gui_background_green: f32
gui_background_blue: f32
gui_background_alpha: f32

// the draft copy of the live light list. sliders and add or delete
// buttons edit only this copy. the apply path copies it to the
// live list while no render job runs.
gui_draft_lights: [SCENE_MAX_PER_KIND]Light
gui_draft_light_count: int
gui_resize_requested: bool
gui_pending_render_width: i32
gui_pending_render_height: i32
gui_inspector_apply_failed: bool
gui_auto_id_counter: int
gui_cursor_current: rl.MouseCursor
gui_window_body_open: bool

GUI_FONT_SIZE :: f32(14)
GUI_SMALL_FONT_SIZE :: f32(13)
// the raster size sits close to the gui text sizes (13 and 14).
// the scale stays near one, so thin strokes stay intact.
GUI_FONT_LOAD_SIZE :: 16
GUI_ROW_HEIGHT :: f32(20)
GUI_SETTINGS_PANEL_WIDTH :: f32(300)
GUI_INSPECTOR_PANEL_WIDTH :: f32(280)
// the smallest width a side panel keeps when the window is wide enough.
GUI_PANEL_MIN_WIDTH :: f32(180)
GUI_PANEL_BG :: rl.Color{28, 28, 34, 255}
GUI_TITLE_BG :: rl.Color{48, 50, 58, 255}
GUI_HEADER_BG :: rl.Color{42, 44, 52, 255}
GUI_BUTTON_BG :: rl.Color{54, 56, 66, 255}
GUI_BUTTON_HOVER_BG :: rl.Color{72, 75, 88, 255}
GUI_BUTTON_ACTIVE_BG :: rl.Color{90, 96, 114, 255}
GUI_ACCENT_BG :: rl.Color{58, 96, 168, 255}
GUI_INPUT_BG :: rl.Color{16, 16, 20, 255}
GUI_TRACK_BG :: rl.Color{40, 40, 46, 255}
GUI_BORDER_COL :: rl.Color{95, 95, 105, 255}
GUI_TEXT_COL :: rl.Color{232, 232, 232, 255}
GUI_DIM_TEXT_COL :: rl.Color{175, 175, 185, 255}
GUI_ERROR_TEXT_COL :: rl.Color{255, 150, 150, 255}

// a movable and resizable window state for orui.
// the window position is fixed on screen. the title bar drags it.
// a bottom right handle resizes it when resizable is true.
Gui_Window :: struct {
	rect:       rl.Rectangle,
	resizable:  bool,
}

gui_settings_window: Gui_Window

// the side panel widths for one window width.
// stored window widths are the requested widths. a stored width under
// the minimum reads as the default width. when both panels together
// leave less than the minimum viewport width, both panels shrink by
// the same share, so the viewport between them keeps its minimum width.
gui_panel_widths :: proc(window_width: i32) -> (left_width: f32, right_width: f32) {
	left_width = gui_settings_window.rect.width
	if left_width < GUI_PANEL_MIN_WIDTH {
		left_width = GUI_SETTINGS_PANEL_WIDTH
	}

	right_width = inspector_window_state.rect.width
	if right_width < GUI_PANEL_MIN_WIDTH {
		right_width = GUI_INSPECTOR_PANEL_WIDTH
	}

	available := f32(window_width - VIEWPORT_MINIMUM_AVAILABLE_WIDTH)
	if available < 0 {
		available = 0
	}

	total := left_width + right_width
	if total > available && total > 0 {
		left_width = available * left_width / total
		right_width = available - left_width
	}

	return
}

// the side panel rects for one window size.
// the settings panel sticks to the top left corner and the inspector
// panel sticks to the top right corner. both panels span the full
// window height. a collapsed inspector panel keeps only its collapsed
// height at the top right corner.
gui_panel_rects :: proc(window_width: i32, window_height: i32) -> (left: rl.Rectangle, right: rl.Rectangle) {
	if window_width <= 0 || window_height <= 0 {
		return
	}

	left_width, right_width := gui_panel_widths(window_width)
	left = {0, 0, left_width, f32(window_height)}
	right = {f32(window_width) - right_width, 0, right_width, f32(window_height)}

	if inspector_collapsed {
		right.height = min(f32(INSPECTOR_COLLAPSED_HEIGHT), f32(window_height))
	}

	return
}

// pin both panel windows to their corners for the current window size.
// the stored widths stay the requested widths for the next frame.
gui_sync_panel_layout :: proc() {
	left, right := gui_panel_rects(rl.GetRenderWidth(), rl.GetRenderHeight())
	gui_settings_window.rect = left
	inspector_window_state.rect = right
}

Inspector_Draft_Signature :: struct {
	position:           rl.Vector3,
	rotation_degrees:   rl.Vector3,
	sphere_radius:      f32,
	sphere_uv_projection: Sphere_UV_Projection,
	cone_radius:        f32,
	cone_height:        f32,
	cube_size:          rl.Vector3,
	surface_direction:  rl.Vector3,
	triangle_positions: [3]rl.Vector3,
}

gui_inspector_failed_signature: [INSPECTOR_OBJECT_COUNT]Inspector_Draft_Signature
gui_inspector_failed_signature_valid: [INSPECTOR_OBJECT_COUNT]bool

// one number box for one slider.
// the number element id is the key. builders live until gui_shutdown.
// an id key stays unique for int sliders, whose float temp lives on the stack.
Gui_Slider_Number :: struct {
	slot_id: orui.Id,
	input:   strings.Builder,
}

GUI_SLIDER_NUMBER_COUNT :: 96
gui_slider_numbers: [GUI_SLIDER_NUMBER_COUNT]Gui_Slider_Number
gui_slider_number_count: int

// remembers the focus state of one text input row. the blur frame commits
// the builder text once, then the builder follows the value again.
Gui_Text_Input_History :: struct {
	input_id:    orui.Id,
	was_focused: bool,
}

GUI_TEXT_INPUT_HISTORY_COUNT :: 16
gui_text_histories: [GUI_TEXT_INPUT_HISTORY_COUNT]Gui_Text_Input_History
gui_text_history_count: int

gui_next_auto_id :: proc(prefix: string) -> orui.Id {
	gui_auto_id_counter += 1
	return orui.to_id(prefix, gui_auto_id_counter)
}

gui_set_builder_text :: proc(builder: ^strings.Builder, text: string) {
	if string(builder.buf[:]) == text {
		return
	}

	strings.builder_reset(builder)
	strings.write_string(builder, text)
}

gui_slider_number_slot :: proc(slot_id: orui.Id) -> ^Gui_Slider_Number {
	for slot_index in 0 ..< gui_slider_number_count {
		if gui_slider_numbers[slot_index].slot_id == slot_id {
			return &gui_slider_numbers[slot_index]
		}
	}

	if gui_slider_number_count >= len(gui_slider_numbers) {
		return nil
	}

	slot := &gui_slider_numbers[gui_slider_number_count]
	gui_slider_number_count += 1
	slot.slot_id = slot_id
	slot.input = strings.builder_make()
	return slot
}

gui_text_history_slot :: proc(input_id: orui.Id) -> ^Gui_Text_Input_History {
	for slot_index in 0 ..< gui_text_history_count {
		if gui_text_histories[slot_index].input_id == input_id {
			return &gui_text_histories[slot_index]
		}
	}

	if gui_text_history_count >= len(gui_text_histories) {
		return nil
	}

	slot := &gui_text_histories[gui_text_history_count]
	gui_text_history_count += 1
	slot.input_id = input_id
	slot.was_focused = false
	return slot
}

gui_destroy_slider_numbers :: proc() {
	for slot_index in 0 ..< gui_slider_number_count {
		strings.builder_destroy(&gui_slider_numbers[slot_index].input)
		gui_slider_numbers[slot_index] = {}
	}
	gui_slider_number_count = 0
}

// a plain text label. fit width and fit height come from the parent layout.
gui_label :: proc(id: orui.Id, text: string) -> bool {
	return orui.label(
		orui.id(id),
		text,
		{
			font_size = GUI_FONT_SIZE,
			color = GUI_TEXT_COL,
			overflow = .Visible,
		},
	)
}

// a full width one line label in a column.
gui_label_row :: proc(id: orui.Id, text: string) {
	orui.label(
		orui.id(id),
		text,
		{
			width = orui.grow(),
			height = orui.fixed(GUI_ROW_HEIGHT),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			align = {.Start, .Center},
			overflow = .Visible,
		},
	)
}

// a full width label that wraps. its height fits the wrapped lines.
gui_wrap_label_row :: proc(id: orui.Id, text: string, color: rl.Color) {
	orui.label(
		orui.id(id),
		text,
		{
			width = orui.percent(1),
			height = orui.fit(),
			font_size = GUI_SMALL_FONT_SIZE,
			color = color,
			align = {.Start, .Start},
			overflow = .Wrap,
		},
	)
}

// a wrapping label with an explicit width. used when a parent width is not definite in its first layout pass.
gui_wrap_label_width :: proc(id: orui.Id, text: string, color: rl.Color, width: f32) {
	label_width := orui.percent(1)
	if width > 0 {
		label_width = orui.fixed(width)
	}
	orui.label(
		orui.id(id),
		text,
		{
			width = label_width,
			height = orui.fit(),
			font_size = GUI_SMALL_FONT_SIZE,
			color = color,
			align = {.Start, .Start},
			overflow = .Wrap,
		},
	)
}

// a button of the given fixed width. the label primitive reports the click.
gui_button_width :: proc(id: orui.Id, text: string, width: f32) -> bool {
	return orui.label(
		orui.id(id),
		text,
		{
			width = orui.fixed(width),
			height = orui.fixed(GUI_ROW_HEIGHT),
			padding = orui.padding(6, 3),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			background_color = orui.active() ? GUI_BUTTON_ACTIVE_BG : orui.hovered() ? GUI_BUTTON_HOVER_BG : GUI_BUTTON_BG,
			border = orui.border(1),
			border_color = GUI_BORDER_COL,
			corner_radius = orui.corner(4),
			align = {.Center, .Center},
			overflow = .Visible,
			cursor = .Pointing_Hand,
		},
	)
}

// a button that grows to the width of its row or column slot.
gui_button :: proc(id: orui.Id, text: string) -> bool {
	return orui.label(
		orui.id(id),
		text,
		{
			width = orui.grow(),
			height = orui.fixed(GUI_ROW_HEIGHT),
			padding = orui.padding(6, 3),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			background_color = orui.active() ? GUI_BUTTON_ACTIVE_BG : orui.hovered() ? GUI_BUTTON_HOVER_BG : GUI_BUTTON_BG,
			border = orui.border(1),
			border_color = GUI_BORDER_COL,
			corner_radius = orui.corner(4),
			align = {.Center, .Center},
			overflow = .Visible,
			cursor = .Pointing_Hand,
		},
	)
}

// one option of a small exclusive set. the selected option is accented.
// return true when this option was clicked this frame.
gui_radio :: proc(id: orui.Id, text: string, selected: bool) -> bool {
	return orui.label(
		orui.id(id),
		text,
		{
			width = orui.grow(),
			height = orui.fixed(GUI_ROW_HEIGHT),
			padding = orui.padding(6, 3),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			background_color = selected ? GUI_ACCENT_BG : orui.active() ? GUI_BUTTON_ACTIVE_BG : orui.hovered() ? GUI_BUTTON_HOVER_BG : GUI_BUTTON_BG,
			border = orui.border(1),
			border_color = selected ? rl.Color{140, 180, 255, 255} : GUI_BORDER_COL,
			corner_radius = orui.corner(4),
			align = {.Center, .Center},
			overflow = .Visible,
			cursor = .Pointing_Hand,
		},
	)
}

// a checkbox row. only booleans use it. return true when the value changed.
gui_checkbox :: proc(id: orui.Id, text: string, value: ^bool) -> bool {
	changed := false

	orui.element(
		orui.id(id),
		{
			layout = .Flex,
			direction = .LeftToRight,
			width = orui.grow(),
			height = orui.fixed(GUI_ROW_HEIGHT),
			gap = 6,
			align_cross = .Center,
			cursor = .Pointing_Hand,
		},
	)

	if orui.clicked(id) {
		value^ = !value^
		changed = true
	}

	// box and label are disabled, so a click reaches the row element.
	orui.element(
		orui.id(id, 1),
		{
			width = orui.fixed(16),
			height = orui.fixed(16),
			padding = orui.padding(3),
			background_color = value^ ? GUI_ACCENT_BG : GUI_INPUT_BG,
			border = orui.border(1),
			border_color = GUI_BORDER_COL,
			corner_radius = orui.corner(3),
			disabled = .True,
		},
	)
	if value^ {
		orui.element(
			orui.id(id, 2),
			{
				width = orui.grow(),
				height = orui.grow(),
				background_color = rl.Color{200, 220, 255, 255},
				corner_radius = orui.corner(1),
				disabled = .True,
			},
		)
		orui.end_element()
	}
	orui.end_element()

	orui.label(
		orui.id(id, 3),
		text,
		{
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			align = {.Start, .Center},
			overflow = .Visible,
			disabled = .True,
		},
	)

	orui.end_element()
	return changed
}

// open one horizontal row. close it with gui_row_end.
gui_row_begin :: proc(id: orui.Id) {
	orui.element(
		orui.id(id),
		{
			layout = .Flex,
			direction = .LeftToRight,
			width = orui.grow(),
			height = orui.fit(),
			gap = 6,
			align_cross = .Center,
		},
	)
}

gui_row_end :: proc() {
	orui.end_element()
}

// open a collapsible section. close it with gui_section_end when the return is true.
// has_content false draws only the header row and returns false.
gui_section_begin :: proc(id: orui.Id, title: string, expanded: ^bool, has_content := true) -> bool {
	orui.element(
		orui.id(id),
		{
			layout = .Flex,
			direction = .LeftToRight,
			width = orui.grow(),
			height = orui.fixed(22),
			align_cross = .Center,
		},
	)

	toggle_text := fmt.tprintf("%s %s", expanded^ ? "-" : "+", title)
	if orui.label(
		orui.id(id, 1),
		toggle_text,
		{
			width = orui.grow(),
			height = orui.fixed(22),
			padding = orui.padding(6, 3),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			background_color = orui.active() ? GUI_BUTTON_ACTIVE_BG : orui.hovered() ? GUI_BUTTON_HOVER_BG : GUI_HEADER_BG,
			border = orui.border(1),
			border_color = GUI_BORDER_COL,
			corner_radius = orui.corner(4),
			align = {.Start, .Center},
			overflow = .Visible,
			cursor = .Pointing_Hand,
		},
	) {
		expanded^ = !expanded^
	}

	orui.end_element()

	if !expanded^ || !has_content {
		return false
	}

	orui.element(
		orui.id(id, 2),
		{
			layout = .Flex,
			direction = .TopToBottom,
			width = orui.grow(),
			height = orui.fit(),
			gap = 6,
			padding = {0, 0, 4, 0},
		},
	)
	return true
}

gui_section_end :: proc(section_open: bool) {
	if section_open {
		orui.end_element()
	}
}

// a slider with a number box for exact entry.
// dragging the track is captured by orui, so the drag continues outside the track.
// the number box keeps the precise entry behavior.
gui_slider :: proc(id: orui.Id, label_text: string, value: ^f32, low: f32, high: f32) {
	value^ = clamp(value^, low, high)
	track_id := orui.to_id(id, 1)
	number_id := orui.to_id(id, 2)
	mouse_position := rl.GetMousePosition()

	orui.element(
		orui.id(id),
		{
			layout = .Flex,
			direction = .LeftToRight,
			width = orui.grow(),
			height = orui.fixed(GUI_ROW_HEIGHT),
			gap = 6,
			align_cross = .Center,
		},
	)

	orui.label(
		orui.id(id, 3),
		label_text,
		{
			width = orui.fixed(92),
			height = orui.fixed(GUI_ROW_HEIGHT),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			align = {.Start, .Center},
			overflow = .Visible,
			disabled = .True,
		},
	)

	orui.element(
		orui.id(track_id),
		{
			layout = .Flex,
			direction = .LeftToRight,
			width = orui.grow(),
			height = orui.fixed(18),
			background_color = GUI_TRACK_BG,
			border = orui.border(1),
			border_color = GUI_BORDER_COL,
			corner_radius = orui.corner(4),
			clip = {.Intersect, {}},
			position = {.Relative, {}},
			align_cross = .Center,
			capture = .True,
			cursor = .Pointing_Hand,
		},
	)

	// bounding_rect reads the previous frame, which is the rect the capture started on.
	track_rect := orui.bounding_rect(track_id)
	if orui.captured(track_id) && track_rect.width > 0 {
		fraction := clamp((mouse_position.x - track_rect.x) / track_rect.width, 0, 1)
		value^ = low + fraction * (high - low)
	}

	fraction_now: f32 = 0
	if high > low {
		fraction_now = clamp((value^ - low) / (high - low), 0, 1)
	}

	orui.element(
		orui.id(track_id, 1),
		{
			width = orui.percent(fraction_now),
			height = orui.fixed(6),
			background_color = GUI_ACCENT_BG,
			corner_radius = orui.corner(3),
			disabled = .True,
		},
	)
	orui.end_element()

	thumb_x: f32 = 0
	if track_rect.width > 10 {
		thumb_x = fraction_now * (track_rect.width - 10)
	}
	orui.element(
		orui.id(track_id, 2),
		{
			position = {.Absolute, {thumb_x, 1}},
			width = orui.fixed(10),
			height = orui.fixed(14),
			background_color = rl.WHITE,
			border = orui.border(1),
			border_color = rl.Color{60, 60, 66, 255},
			corner_radius = orui.corner(3),
			disabled = .True,
		},
	)
	orui.end_element()

	orui.end_element()

	number_slot := gui_slider_number_slot(number_id)
	if number_slot != nil {
		number_focused := orui.focused(number_id)
		if !number_focused {
			gui_set_builder_text(&number_slot.input, fmt.tprintf("%.6g", value^))
		} else {
			parsed_value, parsed_ok := strconv.parse_f32(string(number_slot.input.buf[:]))
			if parsed_ok {
				value^ = clamp(parsed_value, low, high)
			}
		}

		orui.text_input(
			orui.id(number_id),
			&number_slot.input,
			{
				width = orui.fixed(64),
				height = orui.fixed(GUI_ROW_HEIGHT),
				padding = orui.padding(4, 2),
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
	}

	orui.end_element()
}

gui_float_slider :: proc(label: string, value: ^f32, low: f32, high: f32) {
	id := orui.to_id("float-slider", int(uintptr(value)))
	gui_slider(id, label, value, low, high)
}

gui_int_slider :: proc(label: string, value: ^i32, low: i32, high: i32) {
	id := orui.to_id("int-slider", int(uintptr(value)))
	slider_value := clamp(f32(value^), f32(low), f32(high))
	gui_slider(id, label, &slider_value, f32(low), f32(high))
	value^ = i32(slider_value)
}

// one single line text input. text lives in a builder that the caller owns.
// when the input is not focused, the builder is reset from value.
// while focused, a valid parse writes value each frame.
gui_text_input_row :: proc(
	id: orui.Id,
	label_text: string,
	builder: ^strings.Builder,
	value: ^i32,
) -> bool {
	orui.element(
		orui.id(id),
		{
			layout = .Flex,
			direction = .LeftToRight,
			width = orui.grow(),
			height = orui.fixed(22),
			gap = 6,
			align_cross = .Center,
		},
	)

	orui.label(
		orui.id(id, 1),
		label_text,
		{
			width = orui.fixed(96),
			height = orui.fixed(22),
			font_size = GUI_SMALL_FONT_SIZE,
			color = GUI_TEXT_COL,
			align = {.Start, .Center},
			overflow = .Visible,
			disabled = .True,
		},
	)

	input_id := orui.to_id(id, 2)
	input_focused := orui.focused(input_id)
	history := gui_text_history_slot(input_id)

	if input_focused {
		parsed_value, parsed_ok := strconv.parse_int(string(builder.buf[:]))
		if parsed_ok {
			value^ = i32(parsed_value)
		}

		if history != nil {
			history.was_focused = true
		}
	} else {
		// the blur frame commits once. this keeps text typed in the last
		// focused frame when the click targets the apply button.
		if history != nil && history.was_focused {
			parsed_value, parsed_ok := strconv.parse_int(string(builder.buf[:]))
			if parsed_ok {
				value^ = i32(parsed_value)
			}
			history.was_focused = false
		}

		gui_set_builder_text(builder, fmt.tprintf("%d", value^))
	}

	orui.text_input(
		orui.id(input_id),
		builder,
		{
			width = orui.grow(),
			height = orui.fixed(22),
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

	orui.end_element()
	return orui.focused(input_id)
}

// open a window element with a title bar and, when show_body is true, a scrollable body.
// with has_header false the window is a side panel. it has no title bar
// and no title drag. the caller pins its rect to a screen corner.
// close it with gui_window_end in all cases.
// layers order overlapping windows. a title drag updates the rect for the next frame.
// a non-empty title button label draws a button at the right of the title bar.
// a click on that button toggles the given state. no label means no button.
gui_window_begin :: proc(
	window: ^Gui_Window,
	id: orui.Id,
	title: string,
	layer: int,
	show_body: bool,
	has_header: bool,
	title_button_label: string = "",
	title_button_open: ^bool = nil,
) -> bool {
	window_height := window.rect.height

	// the title bar height plus the window border on both sides.
	if !show_body && has_header {
		window_height = 28
	}
	title_id := orui.to_id(id, 1)
	body_id := orui.to_id(id, 2)

	orui.element(
		orui.id(id),
		{
			layout = .Flex,
			direction = .TopToBottom,
			position = {.Fixed, {window.rect.x, window.rect.y}},
			width = orui.fixed(window.rect.width),
			height = orui.fixed(window_height),
			background_color = GUI_PANEL_BG,
			border = orui.border(1),
			border_color = GUI_BORDER_COL,
			corner_radius = orui.corner(4),
			layer = layer,
			clip = {.Self, {}},
		},
	)

	if has_header {
		orui.element(
			orui.id(title_id),
			{
				layout = .Flex,
				direction = .LeftToRight,
				width = orui.grow(),
				height = orui.fixed(26),
				padding = orui.padding(8, 3),
				gap = 6,
				align_cross = .Center,
				background_color = GUI_TITLE_BG,
				border = {0, 0, 1, 0},
				border_color = GUI_BORDER_COL,
				corner_radius = {4, 4, 0, 0},
				capture = .True,
				cursor = .Resize_All,
			},
		)

		orui.label(
			orui.id(title_id, 1),
			title,
			{
				font_size = GUI_SMALL_FONT_SIZE,
				color = GUI_TEXT_COL,
				align = {.Start, .Center},
				overflow = .Visible,
				disabled = .True,
			},
		)

		if title_button_label != "" {
			// the spacer pushes the button to the right edge.
			// disabled keeps it out of input. a click there still
			// starts a title drag, as before.
			orui.element(
				orui.id(title_id, 2),
				{
					width = orui.grow(),
					height = orui.fixed(1),
					disabled = .True,
				},
			)
			orui.end_element()

			// the button blocks input below it and takes the pointer
			// capture from the title bar. a press on the button
			// toggles the state and does not drag the window.
			if gui_button_width(orui.to_id(title_id, 3), title_button_label, 68) && title_button_open != nil {
				title_button_open^ = !title_button_open^
			}
		}

		orui.end_element()

		if orui.captured(title_id) {
			mouse_delta := rl.GetMouseDelta()
			window.rect.x += mouse_delta.x
			window.rect.y += mouse_delta.y
			render_width := rl.GetRenderWidth()
			render_height := rl.GetRenderHeight()
			max_x := f32(render_width) - 48
			if max_x < -window.rect.width + 48 {
				max_x = -window.rect.width + 48
			}
			max_y := f32(render_height) - 28
			if max_y < 0 {
				max_y = 0
			}
			window.rect.x = clamp(window.rect.x, -window.rect.width + 48, max_x)
			window.rect.y = clamp(window.rect.y, 0, max_y)
		}
	}

	gui_window_body_open = false
	if !show_body {
		return false
	}

	orui.element(
		orui.id(body_id),
		{
			layout = .Flex,
			direction = .TopToBottom,
			position = {.Relative, {}},
			width = orui.grow(),
			height = orui.grow(),
			padding = orui.padding(8),
			gap = 6,
			clip = {.Self, {}},
			scroll = orui.scroll(.Vertical),
		},
	)
	gui_window_body_open = true
	return true
}

// close the body and window elements opened by gui_window_begin.
// the vertical scrollbar belongs to the body. the resize handle belongs to the window.
gui_window_end :: proc(window: ^Gui_Window, id: orui.Id) {
	body_id := orui.to_id(id, 2)

	if gui_window_body_open {
		orui.scrollbar(
			body_id,
			{
				position = {.Absolute, {-5, 0}},
				placement = orui.placement(.Right, .Right),
				width = orui.fixed(8),
				height = orui.grow(),
				margin = orui.margin(2, 8),
				background_color = rl.Color{40, 40, 46, 200},
				corner_radius = orui.corner(4),
			},
			{
				direction = .TopToBottom,
				width = orui.percent(1),
				background_color = rl.Color{130, 135, 150, 255},
				corner_radius = orui.corner(4),
			},
		)

		orui.end_element()
		gui_window_body_open = false
	}

	if window.resizable && window.rect.width > 0 {
		resize_id := orui.to_id(id, 3)
		handle_y := window.rect.height - 18
		if handle_y < 26 {
			handle_y = 26
		}
		orui.element(
			orui.id(resize_id),
			{
				position = {.Absolute, {window.rect.width - 18, handle_y}},
				width = orui.fixed(18),
				height = orui.fixed(18),
				background_color = orui.captured(resize_id) ? rl.Color{90, 96, 114, 255} : orui.hovered() ? rl.Color{72, 75, 88, 255} : rl.Color{0, 0, 0, 0},
				corner_radius = {0, 0, 4, 0},
				capture = .True,
				cursor = .Resize_NWSE,
			},
		)
		orui.end_element()

		if orui.captured(resize_id) {
			mouse_delta := rl.GetMouseDelta()
			max_width := f32(max(rl.GetRenderWidth(), 180))
			max_height := f32(max(rl.GetRenderHeight(), 120))
			window.rect.width = clamp(window.rect.width + mouse_delta.x, 180, max_width)
			window.rect.height = clamp(window.rect.height + mouse_delta.y, 120, max_height)
		}
	}

	orui.end_element()
}

// load a readable standard sans font from a system path.
// the codepoint set covers basic latin, latin-1, common punctuation,
// and cyrillic, so cyrillic text stays readable when the font has it.
// a missing or unreadable file leaves gui_font_is_custom false, and
// the caller keeps the raylib default font as the fallback.
gui_try_load_font_file :: proc(path: string) -> bool {
	path_text := strings.clone_to_cstring(path, context.temp_allocator)

	if !rl.FileExists(path_text) {
		return false
	}

	codepoints: [512]rune
	codepoint_count := 0

	add_codepoint :: proc(codepoints: ^[512]rune, count: ^int, codepoint: rune) {
		for existing_index in 0 ..< count^ {
			if codepoints[existing_index] == codepoint {
				return
			}
		}

		if count^ < len(codepoints^) {
			codepoints[count^] = codepoint
			count^ += 1
		}
	}

	for codepoint in rune(32) ..= rune(126) {
		add_codepoint(&codepoints, &codepoint_count, codepoint)
	}
	for codepoint in rune(160) ..= rune(255) {
		add_codepoint(&codepoints, &codepoint_count, codepoint)
	}
	for codepoint in rune(1040) ..= rune(1103) {
		add_codepoint(&codepoints, &codepoint_count, codepoint)
	}

	extra_codepoints := [?]rune{1025, 1105, 8211, 8212, 8216, 8217, 8220, 8221, 8226, 8230}

	for codepoint in extra_codepoints {
		add_codepoint(&codepoints, &codepoint_count, codepoint)
	}

	loaded_font := rl.LoadFontEx(path_text, GUI_FONT_LOAD_SIZE, raw_data(codepoints[:]), i32(codepoint_count))
	if loaded_font.baseSize != GUI_FONT_LOAD_SIZE || loaded_font.glyphCount <= 0 || loaded_font.texture.id == 0 {
		// a partial load at the requested size owns glyph data. free it.
		// a raylib default copy has a different base size. keep it.
		if loaded_font.baseSize == GUI_FONT_LOAD_SIZE && loaded_font.glyphCount > 0 {
			rl.UnloadFont(loaded_font)
		}

		return false
	}

	// bilinear sampling keeps scaled glyph edges smooth.
	// the raylib default font keeps point sampling.
	rl.SetTextureFilter(loaded_font.texture, .BILINEAR)

	gui_font = loaded_font
	gui_font_is_custom = true
	gui_font_path = path
	return true
}

gui_load_system_font :: proc() -> bool {
	when ODIN_OS == .Windows {
		paths := [?]string {
			"C:\\Windows\\Fonts\\segoeui.ttf",
			"C:\\Windows\\Fonts\\arial.ttf",
			"C:\\Windows\\Fonts\\calibri.ttf",
		}

		for path in paths {
			if gui_try_load_font_file(path) {
				return true
			}
		}
	} else when ODIN_OS == .Darwin {
		paths := [?]string {
			"/System/Library/Fonts/Supplemental/Arial.ttf",
			"/Library/Fonts/Arial.ttf",
			"/System/Library/Fonts/Supplemental/Helvetica Neue.ttf",
		}

		for path in paths {
			if gui_try_load_font_file(path) {
				return true
			}
		}
	} else when ODIN_OS == .JS {
		// the page script rasterizes the browser system sans font.
		// see gui_web_font.odin and buildCastingWebFont in the page shell.
		return gui_web_font_try_load()
	} else {
		paths := [?]string {
			"/usr/share/fonts/TTF/DejaVuSans.ttf",
			"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
			"/usr/share/fonts/liberation/LiberationSans-Regular.ttf",
			"/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
			"/usr/share/fonts/TTF/LiberationSans-Regular.ttf",
			"/usr/share/fonts/noto/NotoSans-Regular.ttf",
			"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
			"/usr/share/fonts/TTF/NotoSans-Regular.ttf",
		}

		for path in paths {
			if gui_try_load_font_file(path) {
				return true
			}
		}
	}

	return false
}

gui_init :: proc() {
	gui_ctx = new(orui.Context)
	orui.init(gui_ctx)

	if gui_font_is_custom {
		rl.UnloadFont(gui_font)
		gui_font = {}
		gui_font_is_custom = false
	}

	if gui_load_system_font() {
		gui_ctx.default_font = gui_font
		scene_log(.INFO, fmt.tprintf("gui font loaded: %s", gui_font_path))
	} else {
		gui_ctx.default_font = rl.GetFontDefault()
		scene_log(.WARNING, "gui font fallback: raylib default font")
	}

	gui_first_frame = true
	gui_draft_settings = render_settings
	gui_background_red = f32(render_settings.background_color.r)
	gui_background_green = f32(render_settings.background_color.g)
	gui_background_blue = f32(render_settings.background_color.b)
	gui_background_alpha = f32(render_settings.background_color.a)
	gui_draft_light_count = clamp(light_count, 0, SCENE_MAX_PER_KIND)
	gui_draft_lights = {}
	for draft_index in 0 ..< gui_draft_light_count {
		gui_draft_lights[draft_index] = lights[draft_index]
	}
	gui_draft_viewport_mode = g_viewport_mode
	gui_text_input_active = false
	gui_resize_requested = false
	gui_inspector_apply_failed = false
	gui_inspector_failed_signature_valid = {}
	gui_auto_id_counter = 0
	gui_cursor_current = rl.MouseCursor.DEFAULT
	gui_window_body_open = false

	render_height := rl.GetRenderHeight()
	gui_settings_window.rect = {0, 0, GUI_SETTINGS_PANEL_WIDTH, f32(render_height)}
	gui_settings_window.resizable = true

	gui_render_width_input = strings.builder_make()
	gui_render_height_input = strings.builder_make()
	strings.write_string(&gui_render_width_input, fmt.tprintf("%d", gui_draft_settings.render_width))
	strings.write_string(&gui_render_height_input, fmt.tprintf("%d", gui_draft_settings.render_height))
}

gui_shutdown :: proc() {
	// inspector_shutdown already calls material_editor_shutdown.
	inspector_shutdown()
	gui_inspector_apply_failed = false
	clear_scene_log()

	gui_destroy_slider_numbers()
	scene_log_destroy_text()
	gui_text_history_count = 0

	for &history in gui_text_histories {
		history = {}
	}

	strings.builder_destroy(&gui_render_width_input)
	strings.builder_destroy(&gui_render_height_input)
	gui_render_width_input = {}
	gui_render_height_input = {}

	if gui_font_is_custom {
		rl.UnloadFont(gui_font)
		gui_font = {}
		gui_font_is_custom = false
		gui_font_path = ""
	}

	if gui_ctx != nil {
		orui.destroy(gui_ctx)
		free(gui_ctx)
		gui_ctx = nil
	}
}

settings_differ_without_render_size :: proc() -> bool {
	draft_without_size := gui_draft_settings
	draft_without_size.render_width = render_settings.render_width
	draft_without_size.render_height = render_settings.render_height
	return draft_without_size != render_settings
}

gui_lights_differ :: proc() -> bool {
	if gui_draft_light_count != light_count {
		return true
	}

	for draft_index in 0 ..< gui_draft_light_count {
		if gui_draft_lights[draft_index] != lights[draft_index] {
			return true
		}
	}

	return false
}

// copy the draft light list to the live list. the caller runs this
// only while no render job reads the scene.
gui_apply_lights :: proc() {
	draft_count := clamp(gui_draft_light_count, 0, SCENE_MAX_PER_KIND)
	for draft_index in 0 ..< draft_count {
		lights[draft_index] = gui_draft_lights[draft_index]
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

// append one source to the draft list only.
gui_add_draft_light :: proc(light: Light) {
	if gui_draft_light_count >= SCENE_MAX_PER_KIND {
		scene_log(
			.WARNING,
			fmt.tprintf("light limit reached: %d sources", SCENE_MAX_PER_KIND),
		)
		return
	}

	gui_draft_lights[gui_draft_light_count] = light
	gui_draft_light_count += 1
}

// remove one source from the draft list only.
gui_delete_draft_light :: proc(index: int) {
	if index < 0 || index >= gui_draft_light_count {
		return
	}

	for move_index in index + 1 ..< gui_draft_light_count {
		gui_draft_lights[move_index - 1] = gui_draft_lights[move_index]
	}
	gui_draft_lights[gui_draft_light_count - 1] = {}
	gui_draft_light_count -= 1
}

// three component sliders for one light color. the slider writes a
// local copy each frame, so this proc writes the bytes back at once.
gui_light_color_sliders :: proc(col: ^rl.Color) {
	red := f32(col.r)
	gui_float_slider("light red", &red, 0, 255)
	col.r = u8(clamp(red, 0, 255))

	green := f32(col.g)
	gui_float_slider("light green", &green, 0, 255)
	col.g = u8(clamp(green, 0, 255))

	blue := f32(col.b)
	gui_float_slider("light blue", &blue, 0, 255)
	col.b = u8(clamp(blue, 0, 255))
}

// orui reads raylib input at orui.begin. only escape focus clearing stays here.
gui_prepare_input :: proc() {
	if rl.IsKeyPressed(.ESCAPE) && gui_text_input_active && gui_ctx != nil {
		gui_ctx.focus = 0
		gui_ctx.focus_id = 0
		gui_ctx.selecting = false
	}
}

gui_update_camera :: proc() {
	// the user types in a text box, or the inspector, the gizmo, or the
	// log window own the input. keep the camera still, so letters in a
	// path or a number cannot move the camera by accident.
	if gui_text_input_active || inspector_captures_input() || material_editor_typing() || scene_log_captures_input() {
		return
	}

	if rl.IsMouseButtonDown(.MIDDLE) || rl.IsMouseButtonDown(.RIGHT) {
		delta := rl.GetMouseDelta()
		if delta.x != 0 || delta.y != 0 {
			yaw := gui_draft_settings.camera_rotation_degrees - delta.x * 0.25
			// the slider clamps its value to its range every frame, so keep yaw
			// wrapped instead of letting look stop at +-180 degrees.
			if yaw > 180 {
				yaw -= 360
			}
			if yaw < -180 {
				yaw += 360
			}
			gui_draft_settings.camera_rotation_degrees = yaw
			gui_draft_settings.camera_pitch_degrees = clamp(
				gui_draft_settings.camera_pitch_degrees - delta.y * 0.25,
				-89,
				89,
			)
			g_render_restart_requested = true
		}
	}

	move := rl.Vector3{}
	pitch := f32(math.to_radians(gui_draft_settings.camera_pitch_degrees))
	yaw := f32(math.to_radians(gui_draft_settings.camera_rotation_degrees))
	camera_rotation := l.matrix3_from_euler_angles_xz(pitch, yaw)
	forward := rl.Vector3{0, 1, 0} * camera_rotation
	right := rl.Vector3{1, 0, 0} * camera_rotation

	if rl.IsKeyDown(.W) {
		move += forward
	}
	if rl.IsKeyDown(.S) {
		move -= forward
	}
	if rl.IsKeyDown(.D) {
		move += right
	}
	if rl.IsKeyDown(.A) {
		move -= right
	}

	if move.x != 0 || move.y != 0 || move.z != 0 {
		delta_time := min(rl.GetFrameTime(), 0.1)
		gui_draft_settings.camera_origin +=
			l.normalize(move) * 8 * delta_time
		g_render_restart_requested = true
	}
}

gui_draw :: proc() {
	if gui_ctx == nil {
		return
	}

	gui_prepare_input()

	// SDL file dialogs need event pumps on some platforms.
	// this call is a no-op until the first dialog opens.
	file_picker_backend_pump()

	gui_auto_id_counter = 0

	frame_width := max(rl.GetRenderWidth(), 1)
	frame_height := max(rl.GetRenderHeight(), 1)
	orui.begin(gui_ctx, frame_width, frame_height)

	cursor_hint := orui.cursor(gui_ctx)
	next_cursor := cursor_hint == .Unspecified ? rl.MouseCursor.DEFAULT : rl.MouseCursor(cursor_hint)
	if next_cursor != gui_cursor_current {
		rl.SetMouseCursor(next_cursor)
		gui_cursor_current = next_cursor
	}

	// the side panels stick to the top corners. pin their rects before
	// the draw calls. the viewport reads the same rects each frame.
	gui_sync_panel_layout()

	settings_id := orui.to_id("settings-window")
	settings_body_shown := gui_window_begin(&gui_settings_window, settings_id, "", 10, true, false)

	if settings_body_shown {
		gui_label_row(orui.to_id("settings-help"), "RMB/MMB: look | WASD: fly")

		// one exclusive set of three. radios show the active mode.
		// the viewport mode changes only how the finished image is drawn.
		// it never starts a new ray render.
		gui_row_begin(orui.to_id("settings-viewport-row"))
		if gui_radio(orui.to_id("viewport-mode-one"), "1:1", g_viewport_mode == .ONE_TO_ONE) {
			gui_draft_viewport_mode = .ONE_TO_ONE
			set_viewport_mode(.ONE_TO_ONE)
		}
		if gui_radio(orui.to_id("viewport-mode-nearest"), "nearest", g_viewport_mode == .FIT_NEAREST) {
			gui_draft_viewport_mode = .FIT_NEAREST
			set_viewport_mode(.FIT_NEAREST)
		}
		if gui_radio(orui.to_id("viewport-mode-bilinear"), "bilinear", g_viewport_mode == .FIT_BILINEAR) {
			gui_draft_viewport_mode = .FIT_BILINEAR
			set_viewport_mode(.FIT_BILINEAR)
		}
		gui_row_end()

		// the background mode picks what a ray miss shows. the color
		// sliders show only in plain color mode.
		gui_row_begin(orui.to_id("settings-background-row"))
		if gui_radio(orui.to_id("background-mode-skybox"), "skybox", gui_draft_settings.background_mode == .SKYBOX) {
			gui_draft_settings.background_mode = .SKYBOX
		}
		if gui_radio(orui.to_id("background-mode-plain"), "plain color", gui_draft_settings.background_mode == .PLAIN_COLOR) {
			gui_draft_settings.background_mode = .PLAIN_COLOR
		}
		gui_row_end()

		if gui_draft_settings.background_mode == .PLAIN_COLOR {
			material_editor_draw_color_controls(
				"background",
				&gui_background_red,
				&gui_background_green,
				&gui_background_blue,
				&gui_background_alpha,
			)
			gui_draft_settings.background_color = material_editor_color_from_components(
				gui_background_red,
				gui_background_green,
				gui_background_blue,
				gui_background_alpha,
			)
		}

		// the size text boxes edit only the draft values. the apply button
		// below is the only path to a real size change, and the change
		// runs only while no render job is active.
		gui_text_input_row(
			orui.to_id("settings-render-width"),
			"render width",
			&gui_render_width_input,
			&gui_draft_settings.render_width,
		)
		gui_text_input_row(
			orui.to_id("settings-render-height"),
			"render height",
			&gui_render_height_input,
			&gui_draft_settings.render_height,
		)
		effective_width, effective_height := limited_render_size(
			gui_draft_settings.render_width,
			gui_draft_settings.render_height,
		)
		if gui_button(orui.to_id("settings-apply-size"), "apply render size") {
			gui_pending_render_width = effective_width
			gui_pending_render_height = effective_height
			gui_draft_settings.render_width = effective_width
			gui_draft_settings.render_height = effective_height
			gui_resize_requested = true
		}

		gui_float_slider("camera x", &gui_draft_settings.camera_origin.x, -20, 20)
		gui_float_slider("camera y", &gui_draft_settings.camera_origin.y, -20, 20)
		gui_float_slider("camera z", &gui_draft_settings.camera_origin.z, -20, 20)
		gui_float_slider("rotation", &gui_draft_settings.camera_rotation_degrees, -180, 180)
		gui_float_slider("camera pitch", &gui_draft_settings.camera_pitch_degrees, -89, 89)
		gui_float_slider("fov", &gui_draft_settings.field_of_view_degrees, 20, 120)
		gui_float_slider("fog", &gui_draft_settings.fog_density, 0, 0.1)
		gui_float_slider("ambient", &gui_draft_settings.ambient_light_scale, 0, 2)
		gui_float_slider("spec cap", &gui_draft_settings.specular_light_cap, 0, 100)
		gui_float_slider("spec scale", &gui_draft_settings.specular_intensity_scale, 0, 2)
		gui_float_slider("shadow bias", &gui_draft_settings.shadow_ray_bias, 0, 0.001)
		gui_float_slider("reflect bias", &gui_draft_settings.reflection_ray_bias, 0, 0.001)
		gui_int_slider("bounces", &gui_draft_settings.max_reflection_bounces, 1, 8)
		gui_int_slider("tile size", &gui_draft_settings.screen_tile_size, 4, 64)
		gui_checkbox(orui.to_id("settings-primary-culling"), "primary culling", &gui_draft_settings.primary_culling)
		gui_checkbox(orui.to_id("settings-progressive"), "progressive render", &gui_draft_settings.progressive_render)

		// the light controls edit the draft list. a changed draft
		// restarts the render, and the apply path copies it to the
		// live list while no render job runs.
		gui_label_row(
			orui.to_id("settings-lights-title"),
			fmt.tprintf("lights %d", gui_draft_light_count),
		)
		for light_index in 0 ..< gui_draft_light_count {
			light := &gui_draft_lights[light_index]
			switch &source in light {
			case DirectionalLight:
				gui_label_row(
					orui.to_id("settings-light", light_index),
					fmt.tprintf("light %d directional", light_index),
				)
				gui_float_slider("light rot x", &source.rotation.x, -180, 180)
				gui_float_slider("light rot y", &source.rotation.y, -180, 180)
				gui_float_slider("light rot z", &source.rotation.z, -180, 180)
				gui_float_slider("light intensity", &source.intensity, 0, 5)
				gui_light_color_sliders(&source.col)
			case PointLight:
				gui_label_row(
					orui.to_id("settings-light", light_index),
					fmt.tprintf("light %d point", light_index),
				)
				gui_float_slider("light pos x", &source.x, -20, 20)
				gui_float_slider("light pos y", &source.y, -20, 20)
				gui_float_slider("light pos z", &source.z, -20, 20)
				gui_float_slider("light intensity", &source.intensity, 0, 500)
				gui_light_color_sliders(&source.col)
			}

			if gui_button(orui.to_id("settings-delete-light", light_index), "delete light") {
				gui_delete_draft_light(light_index)
				break
			}
		}

		gui_row_begin(orui.to_id("settings-add-light-row"))
		if gui_button(orui.to_id("settings-add-directional"), "add directional light") {
			gui_add_draft_light(DirectionalLight{{30, -60, 120}, rl.WHITE, 0.6})
		}
		if gui_button(orui.to_id("settings-add-point"), "add point light") {
			gui_add_draft_light(PointLight{{2, -2, 4}, rl.WHITE, 20})
		}
		gui_row_end()
	}
	gui_window_end(&gui_settings_window, settings_id)

	inspector_draw()
	gui_draw_scene_log()
	gui_first_frame = false

	render_commands := orui.end()
	for render_command in render_commands {
		orui.render_command(render_command)
	}

	// any focused text input in orui counts here. this covers sliders,
	// the size boxes, and path boxes in the inspector window.
	gui_text_input_active = gui_ctx.focus_id != 0

	// a size draft alone must never cancel the active render. only the
	// apply button may start a size change, and only while idle.
	// pending inspector drafts cancel only when an apply attempt is
	// due. while typing, and after a failed material apply with no
	// draft change, the flag stays clear, so the active render can
	// finish and valid edits are not cancelled in a loop.
	g_render_restart_requested =
		settings_differ_without_render_size() || inspector_apply_due() || gui_lights_differ()
}

gui_material_draft_changed_since_failure :: proc() -> bool {
	for slot_index in 0 ..< material_editor_slot_count {
		slot := &material_editor_slots[slot_index]
		if slot.failed_change_count >= 0 && slot.draft_change_count != slot.failed_change_count {
			return true
		}
	}

	return false
}

gui_capture_inspector_failure_signature :: proc() {
	for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
		entry := &inspector_entries[entry_index]
		gui_inspector_failed_signature_valid[entry_index] = entry.initialized && entry.has_pending
		gui_inspector_failed_signature[entry_index] = Inspector_Draft_Signature {
			position           = entry.position,
			rotation_degrees   = entry.rotation_degrees,
			sphere_radius      = entry.sphere_radius,
			sphere_uv_projection = entry.sphere_uv_projection,
			cone_radius        = entry.cone_radius,
			cone_height        = entry.cone_height,
			cube_size          = entry.cube_size,
			surface_direction  = entry.surface_direction,
			triangle_positions = entry.triangle_positions,
		}
	}
}

gui_inspector_draft_changed_since_failure :: proc() -> bool {
	for entry_index in 0 ..< INSPECTOR_OBJECT_COUNT {
		entry := &inspector_entries[entry_index]
		now_valid := entry.initialized && entry.has_pending
		if now_valid != gui_inspector_failed_signature_valid[entry_index] {
			return true
		}

		if !now_valid {
			continue
		}

		saved := gui_inspector_failed_signature[entry_index]
		if entry.position != saved.position ||
		   entry.rotation_degrees != saved.rotation_degrees ||
		   entry.sphere_radius != saved.sphere_radius ||
		   entry.sphere_uv_projection != saved.sphere_uv_projection ||
		   entry.cone_radius != saved.cone_radius ||
		   entry.cone_height != saved.cone_height ||
		   entry.cube_size != saved.cube_size ||
		   entry.surface_direction != saved.surface_direction ||
		   entry.triangle_positions != saved.triangle_positions {
			return true
		}
	}

	return false
}

// retry only on a changed draft. a failed material stays latched until
// its draft counters move, and changed transforms are caught by the
// signature above. this keeps a bad path from cancelling renders in a
// loop while valid edits still apply on the first attempt.
gui_inspector_retry_ready :: proc() -> bool {
	if !gui_inspector_apply_failed {
		return true
	}

	return gui_material_draft_changed_since_failure() ||
		gui_inspector_draft_changed_since_failure()
}

inspector_apply_due :: proc() -> bool {
	return inspector_pending() && !gui_text_input_active && gui_inspector_retry_ready()
}

gui_combined_settings :: proc() -> Render_Settings {
	combined := gui_draft_settings
	combined.render_width = render_settings.render_width
	combined.render_height = render_settings.render_height
	return combined
}

gui_apply_pending_settings :: proc() {
	if g_render_job.active {
		return
	}

	if g_deferred_render_settings_valid {
		deferred_settings := g_deferred_render_settings
		g_deferred_render_settings_valid = false
		apply_render_settings(deferred_settings)
		return
	}

	if gui_resize_requested {
		gui_resize_requested = false
		size_matches_current := gui_pending_render_width == render_settings.render_width &&
			gui_pending_render_height == render_settings.render_height &&
			g_pending_screen_tex.id == 0
		if size_matches_current {
			scene_log(
				.INFO,
				fmt.tprintf(
					"render size unchanged: %dx%d",
					gui_pending_render_width,
					gui_pending_render_height,
				),
			)
		} else {
			settings_to_apply := gui_draft_settings
			settings_to_apply.render_width = gui_pending_render_width
			settings_to_apply.render_height = gui_pending_render_height
			apply_render_settings(settings_to_apply)
			return
		}
	}

	if inspector_apply_due() {
		if inspector_apply() {
			gui_inspector_apply_failed = false
			compile_scene()
			scene_log(.INFO, "inspector changes applied: scene recompiled and render restarted")
			apply_render_settings(gui_combined_settings())
			return
		}

		// the material part failed. live transforms may already be
		// written, so rebuild the matrices now. the drafts stay pending
		// and a retry runs only after a draft change (material counters
		// or the transform signature above). a settings edit this frame
		// still falls through and restarts with fresh matrices. valid
		// transforms and materials in other slots already applied above
		// and render on the next restart independently of the bad one.
		gui_inspector_apply_failed = true
		gui_capture_inspector_failure_signature()
		compile_scene()
	}

	if gui_lights_differ() {
		gui_apply_lights()
		apply_render_settings(gui_combined_settings())
		return
	}

	if settings_differ_without_render_size() {
		apply_render_settings(gui_combined_settings())
	} else if g_render_cancelled {
		apply_render_settings(render_settings)
	}
}
