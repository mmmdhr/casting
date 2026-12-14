package game

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import orui "./orui"
import rl "vendor:raylib"

// this file holds the file picker for the material editor.
// the picker opens the SDL3 file dialog.
// see gui_file_picker_sdl.odin. the dialog writes the selected
// path into the destination buffer and closes the picker.
// this file also holds a small builtin browser. the browser
// draws inside the inspector window and only reads directory
// lists through raylib. it never starts a shell command.
// the web build uses this same SDL3 backend. the dialog block
// is linked from source/main_web/sdl_emscripten_dialog.c.
// the builtin browser stays as the fallback when the SDL init
// fails, and the manual text boxes stay usable in every case.
// a click on a folder goes into that folder. a click on a file
// writes the full path into the destination buffer and closes.
// the cancel button closes the browser without a write.
// the image loader registers png and jpeg only, so the browser
// lists image files with those extensions and no others.
// folder paths are kept absolute, so the up button can move past
// the working directory to its parent and further up.

FILE_PICKER_MAX_ENTRIES :: 512
FILE_PICKER_STATUS_BUFFER_SIZE :: 256

File_Picker_Kind :: enum {
	IMAGE,
	OBJ,
	SCENE,
	SCENE_SAVE,
}

File_Picker_Entry :: struct {
	name:   string,
	is_dir: bool,
}

File_Picker :: struct {
	open:            bool,
	owner_material:  ^Material,
	dest_buffer:     []u8,
	dest_length:     ^int,
	current_dir:     string,
	entries:         [dynamic]File_Picker_Entry,
	needs_refresh:   bool,
	status_buffer:   [FILE_PICKER_STATUS_BUFFER_SIZE]u8,
	status_length:   int,
	status_is_error: bool,

	// the SDL backend writes a dialog result here from the
	// dialog callback. the callback can run on another thread.
	// the gui thread reads the result under the lock and writes
	// the path into dest_buffer. see gui_file_picker_sdl.odin.
	use_builtin:       bool,
	kind:              File_Picker_Kind,
	dialog_pending:    bool,
	default_location:  cstring,
	result_path:       string,
	result_error:      string,
	result_ready:      bool,
	lock:              sync.Mutex,
}

file_picker_state: File_Picker

file_picker_set_status :: proc(is_error: bool, message: string) {
	s := &file_picker_state
	s.status_is_error = is_error
	s.status_length = material_editor_copy_text(s.status_buffer[:], message)
}

file_picker_free_entries :: proc() {
	s := &file_picker_state

	for e in s.entries {
		delete(e.name)
	}

	clear(&s.entries)
}

file_picker_close :: proc() {
	s := &file_picker_state

	if !s.open && s.current_dir == "" && s.entries == nil && !s.result_ready {
		return
	}

	file_picker_free_entries()
	delete(s.entries)
	s.entries = nil

	delete(s.current_dir)
	s.current_dir = ""

	s.open = false
	s.owner_material = nil
	s.dest_buffer = nil
	s.dest_length = nil
	s.needs_refresh = false
	s.status_buffer = {}
	s.status_length = 0
	s.status_is_error = false
	s.use_builtin = false
	s.kind = .IMAGE

	// the backend frees the dialog result strings. they use
	// the default context allocator, not the gui context one.
	// a pending dialog owns default_location until its
	// callback runs. the callback frees it.
	file_picker_backend_clear_result(s)
}

file_picker_is_open :: proc() -> bool {
	return file_picker_state.open
}

file_picker_open_for :: proc(material: ^Material, buffer: []u8) -> bool {
	s := &file_picker_state

	if !s.open || s.owner_material != material {
		return false
	}

	if len(s.dest_buffer) == 0 || len(buffer) == 0 {
		return false
	}

	return &s.dest_buffer[0] == &buffer[0]
}

// the obj picker has no owner material. the buffer address
// and the picker kind tell its result apart from a texture pick.
file_picker_open_for_obj :: proc(buffer: []u8) -> bool {
	s := &file_picker_state

	if !s.open || s.kind != .OBJ {
		return false
	}

	if len(s.dest_buffer) == 0 || len(buffer) == 0 {
		return false
	}

	return &s.dest_buffer[0] == &buffer[0]
}

// dir_of returns the folder part of a typed or selected path.
// it returns a slice of the input and does not allocate.
// a path that ends with a separator is a folder path itself.
// "a/b.png" gives "a". "a/b/" gives "a/b". "b.png" gives ".".
file_picker_dir_of :: proc(path: string) -> string {
	end := len(path)

	for end > 1 && (path[end - 1] == '/' || path[end - 1] == '\\') {
		end -= 1
	}

	trimmed := path[:end]

	if end < len(path) {
		return trimmed
	}

	for i := len(trimmed) - 1; i >= 0; i -= 1 {
		if trimmed[i] == '/' || trimmed[i] == '\\' {
			if i == 0 {
				return trimmed[:1]
			}

			return trimmed[:i]
		}
	}

	return "."
}

// parent_dir returns the parent folder of dir_text as a slice.
// the root folder is its own parent. "a/b" gives "a".
// "/a" gives "/". "/" gives "/". "." gives ".".
file_picker_parent_dir :: proc(dir_text: string) -> string {
	end := len(dir_text)

	for end > 1 && (dir_text[end - 1] == '/' || dir_text[end - 1] == '\\') {
		end -= 1
	}

	trimmed := dir_text[:end]

	for i := len(trimmed) - 1; i >= 0; i -= 1 {
		if trimmed[i] == '/' || trimmed[i] == '\\' {
			if i == 0 {
				return trimmed[:1]
			}

			return trimmed[:i]
		}
	}

	return "."
}

file_picker_is_separator :: proc(c: u8) -> bool {
	return c == '/' || c == '\\'
}

file_picker_is_absolute :: proc(path: string) -> bool {
	if len(path) == 0 {
		return false
	}

	if file_picker_is_separator(path[0]) {
		return true
	}

	// a windows drive path starts with a letter, a colon, and a separator.
	if len(path) >= 3 && path[1] == ':' && file_picker_is_separator(path[2]) {
		letter := path[0]

		return (letter >= 'a' && letter <= 'z') || (letter >= 'A' && letter <= 'Z')
	}

	return false
}

// clean_absolute returns an owned copy of an absolute path with
// "." segments removed and ".." segments resolved lexically.
// redundant separators are removed. a drive prefix is kept.
file_picker_clean_absolute :: proc(path: string) -> string {
	prefix := "/"
	rest := path

	if len(path) >= 2 && path[1] == ':' {
		prefix = path[:2]
		rest = path[2:]
	}

	parts: [dynamic]string
	parts.allocator = context.temp_allocator
	defer delete(parts)

	start := 0

	for i in 0 ..= len(rest) {
		if i == len(rest) || file_picker_is_separator(rest[i]) {
			seg := rest[start:i]
			start = i + 1

			if seg == ".." {
				if len(parts) > 0 {
					pop(&parts)
				}
			} else if seg != "." && seg != "" {
				append(&parts, seg)
			}
		}
	}

	b := strings.builder_make(context.allocator)
	strings.write_string(&b, prefix)

	for part, i in parts {
		if i > 0 || prefix != "/" {
			strings.write_byte(&b, '/')
		}
		strings.write_string(&b, part)
	}

	return strings.to_string(b)
}

// absolute_dir returns an owned absolute folder path.
// relative input is resolved against the working directory.
// the up button can then move past the working directory.
file_picker_absolute_dir :: proc(dir_text: string) -> string {
	if file_picker_is_absolute(dir_text) {
		return file_picker_clean_absolute(dir_text)
	}

	// raylib returns a pointer to a static buffer. the copy below
	// reads it once, before any other raylib call can overwrite it.
	cwd_text := string(rl.GetWorkingDirectory())

	if len(dir_text) == 0 || dir_text == "." {
		return strings.clone(cwd_text)
	}

	joined := file_picker_join(cwd_text, dir_text)
	cleaned := file_picker_clean_absolute(joined)
	delete(joined)

	return cleaned
}

// join builds dir/name as an owned string. dir is kept as given.
file_picker_join :: proc(dir_text, name: string) -> string {
	b := strings.builder_make(context.allocator)
	strings.write_string(&b, dir_text)

	if len(dir_text) > 0 {
		last := dir_text[len(dir_text) - 1]

		if last != '/' && last != '\\' {
			strings.write_byte(&b, '/')
		}
	}

	strings.write_string(&b, name)

	return strings.to_string(b)
}

// the scene picker has no owner material. the buffer address
// and is_save tell its result apart from other picks.
file_picker_open_for_scene :: proc(buffer: []u8, is_save: bool) -> bool {
	s := &file_picker_state

	want_kind := File_Picker_Kind.SCENE_SAVE if is_save else File_Picker_Kind.SCENE
	if !s.open || s.kind != want_kind {
		return false
	}

	if len(s.dest_buffer) == 0 || len(buffer) == 0 {
		return false
	}

	return &s.dest_buffer[0] == &buffer[0]
}

// open starts the platform picker for one path buffer.
// the native backend opens the SDL3 dialog. the web backend
// opens the builtin browser in this file.
file_picker_open :: proc(material: ^Material, buffer: []u8, length: ^int, initial_path: string) {
	file_picker_backend_open_kind(material, buffer, length, initial_path, .IMAGE)
}

// open_obj starts the picker for one obj path buffer.
file_picker_open_obj :: proc(buffer: []u8, length: ^int, initial_path: string) {
	file_picker_backend_open_kind(nil, buffer, length, initial_path, .OBJ)
}

// open_scene starts the load picker for one scene path buffer.
file_picker_open_scene :: proc(buffer: []u8, length: ^int, initial_path: string) {
	file_picker_backend_open_kind(nil, buffer, length, initial_path, .SCENE)
}

// open_scene_save starts the save picker for one scene path buffer.
file_picker_open_scene_save :: proc(buffer: []u8, length: ^int, initial_path: string) {
	file_picker_backend_open_kind(nil, buffer, length, initial_path, .SCENE_SAVE)
}

file_picker_builtin_open :: proc(material: ^Material, buffer: []u8, length: ^int, initial_path: string) {
	file_picker_builtin_open_kind(material, buffer, length, initial_path, .IMAGE)
}

file_picker_builtin_open_kind :: proc(material: ^Material, buffer: []u8, length: ^int, initial_path: string, kind: File_Picker_Kind) {
	file_picker_close()

	s := &file_picker_state
	s.open = true
	s.owner_material = material
	s.dest_buffer = buffer
	s.dest_length = length
	s.use_builtin = true
	s.kind = kind
	s.needs_refresh = true

	dir_text := "."

	if len(initial_path) > 0 {
		dir_text = file_picker_dir_of(initial_path)
	}

	s.current_dir = file_picker_absolute_dir(dir_text)
}

file_picker_has_suffix :: proc(name: string, suffix: string) -> bool {
	if len(name) <= len(suffix) {
		return false
	}

	tail := name[len(name) - len(suffix):]

	for i in 0 ..< len(suffix) {
		c := tail[i]

		if c >= 'A' && c <= 'Z' {
			c += 32
		}

		if c != suffix[i] {
			return false
		}
	}

	return true
}

file_picker_is_image_name :: proc(name: string) -> bool {
	// keep this list in sync with the registered image formats.
	suffixes := [3]string{".png", ".jpg", ".jpeg"}

	for suffix in suffixes {
		if file_picker_has_suffix(name, suffix) {
			return true
		}
	}

	return false
}

file_picker_is_obj_name :: proc(name: string) -> bool {
	return file_picker_has_suffix(name, ".obj")
}

file_picker_is_scene_name :: proc(name: string) -> bool {
	return file_picker_has_suffix(name, SCENE_FILE_EXTENSION)
}

file_picker_navigate_to :: proc(dir_text: string) {
	s := &file_picker_state
	next := file_picker_absolute_dir(dir_text)
	delete(s.current_dir)
	s.current_dir = next
	s.needs_refresh = true
	s.status_buffer = {}
	s.status_length = 0
	s.status_is_error = false
}

file_picker_refresh :: proc() {
	s := &file_picker_state

	file_picker_free_entries()

	dir_text := strings.clone_to_cstring(s.current_dir)
	defer delete(dir_text)

	if !rl.DirectoryExists(dir_text) {
		message := fmt.tprintf(
			"file picker: could not read directory \"%s\"",
			s.current_dir,
		)
		file_picker_set_status(true, message)
		scene_log(.ERROR, message)

		return
	}

	list := rl.LoadDirectoryFiles(dir_text)
	defer rl.UnloadDirectoryFiles(list)

	for i in 0 ..< int(list.count) {
		full_path := string(list.paths[i])
		name := full_path

		for j := len(full_path) - 1; j >= 0; j -= 1 {
			if file_picker_is_separator(full_path[j]) {
				name = full_path[j + 1:]
				break
			}
		}

		if name == "." || name == ".." || name == "" {
			continue
		}

		is_dir := rl.DirectoryExists(list.paths[i])

		show_name := file_picker_is_image_name(name)
		switch s.kind {
		case .OBJ:
			show_name = file_picker_is_obj_name(name)
		case .SCENE, .SCENE_SAVE:
			show_name = file_picker_is_scene_name(name)
		case .IMAGE:
		}
		if !is_dir && !show_name {
			continue
		}

		append(&s.entries, File_Picker_Entry{name = strings.clone(name), is_dir = is_dir})
	}

	slice.sort_by(s.entries[:], proc(a, b: File_Picker_Entry) -> bool {
		if a.is_dir != b.is_dir {
			return a.is_dir
		}

		return a.name < b.name
	})

	if len(s.entries) > FILE_PICKER_MAX_ENTRIES {
		for e in s.entries[FILE_PICKER_MAX_ENTRIES:] {
			delete(e.name)
		}

		resize(&s.entries, FILE_PICKER_MAX_ENTRIES)
		file_picker_set_status(false, "Directory has many entries; showing the first part")
	}
}

file_picker_try_select :: proc(name: string) -> bool {
	s := &file_picker_state

	if s.dest_length == nil || len(s.dest_buffer) == 0 {
		return false
	}

	joined := file_picker_join(s.current_dir, name)
	defer delete(joined)

	if len(joined) > len(s.dest_buffer) {
		message := fmt.tprintf(
			"file picker: selected path is too long (max %d bytes)",
			len(s.dest_buffer),
		)
		file_picker_set_status(true, message)
		scene_log(.ERROR, message)

		return false
	}

	s.dest_length^ = material_editor_copy_text(s.dest_buffer, joined)
	scene_log(.INFO, fmt.tprintf("file picker: selected \"%s\"", joined))

	return true
}

// one left aligned entry button in the file list.
file_picker_entry_button :: proc(id: orui.Id, text: string) -> bool {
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
			align = {.Start, .Center},
			overflow = .Visible,
			cursor = .Pointing_Hand,
		},
	)
}

// draw runs one frame of the platform picker. it returns
// true only when a selected path was just written into the
// destination buffer. the caller then loads that path.
file_picker_draw :: proc() -> bool {
	return file_picker_backend_draw()
}

file_picker_builtin_draw :: proc() -> bool {
	s := &file_picker_state

	if !s.open {
		return false
	}

	if s.needs_refresh {
		s.needs_refresh = false
		file_picker_refresh()
	}

	panel_id := orui.to_id("file-picker-list")

	gui_label_row(orui.to_id("file-picker-title"), "File picker")
	gui_wrap_label_row(orui.to_id("file-picker-dir"), fmt.tprintf("Directory: %s", s.current_dir), GUI_DIM_TEXT_COL)

	gui_row_begin(orui.to_id("file-picker-actions"))

	if gui_button(orui.to_id("file-picker-up"), "Up") {
		file_picker_navigate_to(file_picker_parent_dir(s.current_dir))
		s.needs_refresh = false
		file_picker_refresh()
	}

	if gui_button(orui.to_id("file-picker-refresh"), "Refresh") {
		file_picker_refresh()
	}

	if gui_button(orui.to_id("file-picker-cancel"), "Cancel") {
		file_picker_close()

		return false
	}

	gui_row_end()

	if s.status_length > 0 {
		status_text := string(s.status_buffer[:s.status_length])

		if s.status_is_error {
			gui_wrap_label_row(orui.to_id("file-picker-status"), fmt.tprintf("Error: %s", status_text), GUI_ERROR_TEXT_COL)
		} else {
			gui_wrap_label_row(orui.to_id("file-picker-status"), status_text, GUI_TEXT_COL)
		}
	}

	// the list is a fixed height scroll panel. entries are buttons in entry order.
	// a folder click navigates. a file click writes the path and closes.
	chosen := false
	goto_dir: string

	orui.element(
		orui.id(panel_id),
		{
			layout = .Flex,
			direction = .TopToBottom,
			position = {.Relative, {}},
			width = orui.grow(),
			height = orui.fixed(150),
			gap = 2,
			clip = {.Self, {}},
			scroll = orui.scroll(.Vertical),
		},
	)

	if file_picker_entry_button(orui.to_id(panel_id, 0), "..") {
		goto_dir = strings.clone(file_picker_parent_dir(s.current_dir))
	} else {
		for entry, entry_index in s.entries {
			label := entry.name

			if entry.is_dir {
				label = fmt.tprintf("%s/", entry.name)
			}

			if file_picker_entry_button(orui.to_id(panel_id, entry_index + 1), label) {
				if entry.is_dir {
					goto_dir = file_picker_join(s.current_dir, entry.name)
				} else if file_picker_try_select(entry.name) {
					chosen = true
				}

				break
			}

			if chosen || goto_dir != "" {
				break
			}
		}
	}

	if len(s.entries) == 0 && goto_dir == "" && !chosen {
		empty_text := "No folders or image files"
		switch s.kind {
		case .OBJ:
			empty_text = "No folders or OBJ files"
		case .SCENE, .SCENE_SAVE:
			empty_text = "No folders or scene files"
		case .IMAGE:
		}
		gui_label_row(gui_next_auto_id("file-picker-empty"), empty_text)
	}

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

	if chosen {
		file_picker_close()

		return true
	}

	if goto_dir != "" {
		file_picker_navigate_to(goto_dir)
		delete(goto_dir)
	}

	return false
}
