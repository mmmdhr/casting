package game

import "core:fmt"
import "core:strings"
import orui "./orui"
import rl "vendor:raylib"

// this file holds the messages that the window shows to the user.
// write messages with scene_log from the main thread only. do not call
// scene_log from worker threads, because the entry list has no lock.

Scene_Log_Level :: enum {
	INFO,
	WARNING,
	ERROR,
}

Scene_Log_Entry :: struct {
	level:   Scene_Log_Level,
	message: string,
}

SCENE_LOG_MAXIMUM_ENTRIES :: 200
SCENE_LOG_MAXIMUM_MESSAGE_BYTES :: 512
SCENE_LOG_DEFAULT_WIDTH :: 420
SCENE_LOG_DEFAULT_HEIGHT :: 200
SCENE_LOG_COLLAPSED_HEIGHT :: 64

scene_log_entries: [dynamic]Scene_Log_Entry
scene_log_total_count: int
scene_log_drawn_total_count: int
scene_log_open: bool = true
scene_log_applied_open: bool
scene_log_window: Gui_Window
scene_log_window_rectangle: rl.Rectangle
scene_log_expanded_height: i32 = SCENE_LOG_DEFAULT_HEIGHT
scene_log_text: strings.Builder
scene_log_canonical: strings.Builder
scene_log_text_ready: bool
scene_log_scroll_reset_pending: bool

// scene_log copies the message text. the caller may free or reuse the
// source text after this procedure returns.
scene_log :: proc(level: Scene_Log_Level, message: string) {
	message_text := message
	if len(message_text) > SCENE_LOG_MAXIMUM_MESSAGE_BYTES {
		message_text = message_text[:SCENE_LOG_MAXIMUM_MESSAGE_BYTES]
	}

	copied_message := strings.clone(message_text, context.allocator)

	if len(scene_log_entries) >= SCENE_LOG_MAXIMUM_ENTRIES {
		oldest_message := scene_log_entries[0].message
		ordered_remove(&scene_log_entries, 0)
		delete(oldest_message, context.allocator)
	}

	append(&scene_log_entries, Scene_Log_Entry{level = level, message = copied_message})
	scene_log_total_count += 1
}

scene_log_level_name :: proc(level: Scene_Log_Level) -> string {
	switch level {
	case .INFO:
		return "info"
	case .WARNING:
		return "warning"
	case .ERROR:
		return "error"
	}

	return "info"
}

clear_scene_log :: proc() {
	for entry in scene_log_entries {
		delete(entry.message)
	}

	delete(scene_log_entries)
	scene_log_entries = nil
	scene_log_total_count = 0
	scene_log_drawn_total_count = 0
	scene_log_open = true
	scene_log_applied_open = false
	scene_log_window = {}
	scene_log_window_rectangle = {}
	scene_log_expanded_height = SCENE_LOG_DEFAULT_HEIGHT

	if scene_log_text_ready {
		strings.builder_reset(&scene_log_text)
		strings.builder_reset(&scene_log_canonical)
	}
}

// clear the entries only. keep the window rect, the open state and the
// saved height, so the window stays where the user put it.
// clear_scene_log resets all of that. do not use it for the button.
scene_log_clear_entries :: proc(text_id: orui.Id) {
	for entry in scene_log_entries {
		delete(entry.message)
	}

	clear(&scene_log_entries)
	scene_log_total_count = 0
	scene_log_drawn_total_count = 0
	scene_log_scroll_reset_pending = true

	if scene_log_text_ready {
		strings.builder_reset(&scene_log_text)
		strings.builder_reset(&scene_log_canonical)
	}

	// the old selection and caret point into the old text. reset them
	// with the text. orui clamps a stale range into the placeholder
	// text on the next frame, and that would select part of it.
	ctx := orui.current_context
	if ctx != nil && ctx.focus_id == text_id {
		ctx.text_selection = {}
		ctx.text_selection_anchor = {}
		ctx.text_selection_mode = .Character
		ctx.caret_index = 0
		ctx.selecting = false
	}
}

// build the full log text in a builder. one entry per line.
scene_log_rebuild_text :: proc(builder: ^strings.Builder) {
	strings.builder_reset(builder)

	if len(scene_log_entries) == 0 {
		strings.write_string(builder, "no log entries")
		return
	}

	for entry, entry_index in scene_log_entries {
		if entry_index > 0 {
			strings.write_string(builder, "\n")
		}

		strings.write_string(builder, scene_log_level_name(entry.level))
		strings.write_string(builder, ": ")
		strings.write_string(builder, entry.message)
	}
}

scene_log_ensure_text :: proc() {
	if scene_log_text_ready {
		return
	}

	scene_log_text = strings.builder_make()
	scene_log_canonical = strings.builder_make()
	scene_log_text_ready = true
}

scene_log_destroy_text :: proc() {
	if !scene_log_text_ready {
		return
	}

	strings.builder_destroy(&scene_log_text)
	strings.builder_destroy(&scene_log_canonical)
	scene_log_text = {}
	scene_log_canonical = {}
	scene_log_text_ready = false
}

// keep the view text equal to the entries. the view is an editable orui
// text element, so the user can select text and copy it with ctrl+c.
// a typed edit in the view is discarded here on the next frame.
scene_log_sync_text :: proc() {
	scene_log_ensure_text()
	scene_log_rebuild_text(&scene_log_canonical)

	if string(scene_log_text.buf[:]) != string(scene_log_canonical.buf[:]) {
		strings.builder_reset(&scene_log_text)
		strings.write_string(&scene_log_text, string(scene_log_canonical.buf[:]))
	}
}

// return true when the two rects share an area.
scene_log_rects_overlap :: proc(first: rl.Rectangle, second: rl.Rectangle) -> bool {
	return first.x < second.x + second.width &&
		second.x < first.x + first.width &&
		first.y < second.y + second.height &&
		second.y < first.y + first.height
}

// place the log window in a free area if one fits.
// the settings window starts at the top left.
// the inspector window starts at the top right.
// the fallback keeps the window on screen at small sizes.
scene_log_place_window :: proc() {
	render_width := f32(rl.GetRenderWidth())
	render_height := f32(rl.GetRenderHeight())
	width := min(f32(SCENE_LOG_DEFAULT_WIDTH), max(f32(180), render_width - 20))
	height := min(f32(scene_log_expanded_height), max(f32(120), render_height - 20))

	settings_width := min(f32(300), max(f32(80), render_width - 20))
	settings_height := min(f32(600), max(f32(80), render_height - 20))
	settings_rect := rl.Rectangle{10, 10, settings_width, settings_height}

	inspector_height := clamp(f32(440), f32(140), max(render_height - 20, f32(140)))
	inspector_rect := rl.Rectangle{max(render_width - 290, 0), 10, 280, inspector_height}

	candidates := [5]rl.Rectangle {
		{(render_width - width) / 2, render_height - height - 10, width, height},
		{render_width - width - 10, inspector_rect.y + inspector_rect.height + 10, width, height},
		{10, settings_rect.y + settings_rect.height + 10, width, height},
		{(render_width - width) / 2, 10, width, height},
		{10, render_height - height - 10, width, height},
	}

	for candidate in candidates {
		fits := candidate.x >= 0 &&
			candidate.y >= 0 &&
			candidate.x + width <= render_width &&
			candidate.y + height <= render_height

		if fits && !scene_log_rects_overlap(candidate, settings_rect) && !scene_log_rects_overlap(candidate, inspector_rect) {
			scene_log_window.rect = candidate
			scene_log_window.resizable = true
			return
		}
	}

	fallback_x := clamp((render_width - width) / 2, f32(0), max(render_width - width, f32(0)))
	fallback_y := clamp(render_height - height - 10, f32(0), max(render_height - height, f32(0)))
	scene_log_window.rect = {fallback_x, fallback_y, width, height}
	scene_log_window.resizable = true
}

scene_log_mouse_over_window :: proc() -> bool {
	if scene_log_window_rectangle.width <= 0 || scene_log_window_rectangle.height <= 0 {
		return false
	}

	mouse_position := rl.GetMousePosition()
	return mouse_position.x >= scene_log_window_rectangle.x &&
		mouse_position.x < scene_log_window_rectangle.x + scene_log_window_rectangle.width &&
		mouse_position.y >= scene_log_window_rectangle.y &&
		mouse_position.y < scene_log_window_rectangle.y + scene_log_window_rectangle.height
}

// return true when the mouse is over the log window.
// the caller then keeps camera and scene input away from this window.
scene_log_captures_input :: proc() -> bool {
	return scene_log_mouse_over_window()
}

// draw the log in its own movable and resizable window.
// the collapse button keeps the title bar and the button row visible.
// the panel fills the rest of the window and scrolls on its own.
// the panel text is one wrapped text element. the user selects text
// with the mouse and copies it with ctrl+c, copies all entries
// with the copy all button, or clears the entries with clear log.
gui_draw_scene_log :: proc() {
	window_id := orui.to_id("log-window")
	panel_id := orui.to_id("scene-log-panel")
	text_id := orui.to_id("scene-log-text")

	if scene_log_window.rect.width <= 0 {
		scene_log_place_window()
	}

	// apply the open state once. a click toggles scene_log_open in the
	// body below. the next frame sees the change here: a fresh expand
	// restores the saved height, a fresh collapse saves the size first.
	// while expanded, a resize in gui_window_end lands in rect.height
	// and the saved height follows it on the next frame.
	if scene_log_open && !scene_log_applied_open {
		scene_log_window.rect.height = f32(scene_log_expanded_height)
	} else if scene_log_open {
		scene_log_expanded_height = i32(scene_log_window.rect.height)
	} else {
		if scene_log_applied_open && scene_log_window.rect.height > f32(SCENE_LOG_COLLAPSED_HEIGHT) {
			scene_log_expanded_height = i32(scene_log_window.rect.height)
		}

		scene_log_window.rect.height = SCENE_LOG_COLLAPSED_HEIGHT
	}
	scene_log_applied_open = scene_log_open

	body_shown := gui_window_begin(&scene_log_window, window_id, "Log", 30, true)

	if body_shown {
		gui_row_begin(orui.to_id(window_id, 10))

		collapse_label := "collapse"
		if !scene_log_open {
			collapse_label = "expand"
		}

		if gui_button_width(orui.to_id(window_id, 11), collapse_label, 68) {
			scene_log_open = !scene_log_open
		}

		gui_label(orui.to_id(window_id, 12), fmt.tprintf("entries: %d", len(scene_log_entries)))

		if gui_button_width(orui.to_id(window_id, 13), "copy all", 72) {
			scene_log_ensure_text()
			scene_log_rebuild_text(&scene_log_canonical)
			rl.SetClipboardText(strings.clone_to_cstring(string(scene_log_canonical.buf[:]), context.temp_allocator))
		}

		if gui_button_width(orui.to_id(window_id, 14), "clear log", 80) {
			scene_log_clear_entries(text_id)
		}

		gui_row_end()

		if scene_log_open {
			panel_height := max(scene_log_window.rect.height - 68, f32(40))

			orui.element(
				orui.id(panel_id),
				{
					layout = .Flex,
					direction = .TopToBottom,
					position = {.Relative, {}},
					width = orui.grow(),
					height = orui.fixed(panel_height),
					gap = 2,
					padding = {0, 12, 0, 0},
					clip = {.Intersect, {}},
					scroll = orui.scroll(.Vertical),
				},
			)

			// a clear asks for the top once. the panel element exists
			// only here, so the reset runs here and not in the button.
			// a new entry asks for the bottom once, below this reset.
			if scene_log_scroll_reset_pending {
				orui.set_scroll_offset(panel_id, {0, 0})
				scene_log_scroll_reset_pending = false
			}

			// a new entry asks for the bottom once. layout clamps the offset
			// to the true bottom. the user scrolls freely until another entry arrives.
			if scene_log_drawn_total_count != scene_log_total_count {
				orui.set_scroll_offset(panel_id, {0, 1e9})
				scene_log_drawn_total_count = scene_log_total_count
			}

			// the window width gives a definite text width for wrapping.
			// window border is 2, body padding is 16, panel padding right
			// is 12, and 4 more keep text clear of the scrollbar area.
			text_width := scene_log_window.rect.width - 34
			if text_width < 40 {
				text_width = 40
			}

			scene_log_sync_text()

			orui.text_input(
				orui.id(text_id),
				&scene_log_text,
				{
					width = orui.fixed(text_width),
					height = orui.fit(),
					font_size = GUI_SMALL_FONT_SIZE,
					color = GUI_TEXT_COL,
					align = {.Start, .Start},
					overflow = .Wrap,
				},
			)

			orui.scrollbar(
				panel_id,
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
		}
	}

	// the resize handle shows only when the window is expanded.
	scene_log_window.resizable = scene_log_open

	gui_window_end(&scene_log_window, window_id)
	scene_log_window_rectangle = scene_log_window.rect
}
