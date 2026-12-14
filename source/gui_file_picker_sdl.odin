package game

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import sdl3 "vendor:sdl3"

// the SDL3 file picker backend, on native and on the web. a
// browse click opens the SDL3 file dialog with one image
// filter. SDL owns the dialog window. raylib keeps its own
// window, so this file inits only the SDL events subsystem.
// the init runs once per process. on the web the emscripten
// SDL3 port has no dialog backend, so build_web.sh links the
// dialog from source/main_web/sdl_emscripten_dialog.c, which
// adapts the emscripten dialog from unreleased SDL main.
// the dialog is asynchronous. its callback can run on another
// thread, so the callback only stores the result under the
// picker lock. the gui thread applies the result in
// file_picker_backend_draw. the path then goes into the same
// destination buffer that the builtin browser writes.
// SDL needs event pumps for dialogs on some platforms, for
// example for XDG portals on Linux. gui_draw calls
// file_picker_backend_pump once per frame.
// if the SDL init fails, the backend falls back to the
// builtin browser in gui_file_picker.odin.

// file_dialog_open_proc is the one dialog call this backend
// needs, in the SDL terms the call site already uses. the
// variable below is the dependency. production code never
// changes it. tests point it at a recording fake instead.
// see tests/file_picker.
file_dialog_open_proc :: proc "c" (
	callback: sdl3.DialogFileCallback,
	userdata: rawptr,
	window: ^sdl3.Window,
	filters: [^]sdl3.DialogFileFilter,
	nfilters: c.int,
	default_location: cstring,
	allow_many: bool,
)

// sdl_show_open_dialog is the default opener. it is the only
// place that calls the SDL dialog symbol.
file_picker_sdl_show_open_dialog :: proc "c" (
	callback: sdl3.DialogFileCallback,
	userdata: rawptr,
	window: ^sdl3.Window,
	filters: [^]sdl3.DialogFileFilter,
	nfilters: c.int,
	default_location: cstring,
	allow_many: bool,
) {
	sdl3.ShowOpenFileDialog(callback, userdata, window, filters, nfilters, default_location, allow_many)
}

file_dialog_opener: file_dialog_open_proc = file_picker_sdl_show_open_dialog

// the save dialog call has the same shape minus allow_many.
// a scene save uses it through this variable, like the open dialog.
file_dialog_save_proc :: proc "c" (
	callback: sdl3.DialogFileCallback,
	userdata: rawptr,
	window: ^sdl3.Window,
	filters: [^]sdl3.DialogFileFilter,
	nfilters: c.int,
	default_location: cstring,
)

file_picker_sdl_show_save_dialog :: proc "c" (
	callback: sdl3.DialogFileCallback,
	userdata: rawptr,
	window: ^sdl3.Window,
	filters: [^]sdl3.DialogFileFilter,
	nfilters: c.int,
	default_location: cstring,
) {
	sdl3.ShowSaveFileDialog(callback, userdata, window, filters, nfilters, default_location)
}

file_dialog_save_opener: file_dialog_save_proc = file_picker_sdl_show_save_dialog

// result strings are cloned in the dialog callback. that
// thread has no gui context, so they use the default
// context allocator. all frees of them use it too.
file_picker_sdl_alloc :: proc() -> mem.Allocator {
	return runtime.default_context().allocator
}

file_picker_sdl_tried: bool
file_picker_sdl_inited: bool
file_picker_sdl_init_calls: int

// the filter list must stay valid until the callback runs.
// it lives at file scope for that reason.
file_picker_filters := [3]sdl3.DialogFileFilter{
	{name = "Images", pattern = "png;jpg;jpeg"},
	{name = "OBJ models", pattern = "obj"},
	{name = "Casting scenes", pattern = "casting"},
}

// ensure_init inits only the SDL events subsystem, once.
// video and audio stay untouched. raylib owns the window.
file_picker_sdl_ensure_init :: proc() -> bool {
	if file_picker_sdl_tried {
		return file_picker_sdl_inited
	}

	file_picker_sdl_tried = true
	file_picker_sdl_init_calls += 1
	file_picker_sdl_inited = sdl3.Init(sdl3.INIT_EVENTS)

	return file_picker_sdl_inited
}

// init_calls returns how many times the SDL init ran.
// tests use it to prove the once guard.
file_picker_sdl_init_call_count :: proc() -> int {
	return file_picker_sdl_init_calls
}

// the dialog callback. SDL calls it from the dialog thread
// or the main thread, by platform. it only stores the result.
// a null filelist means an error. a null first entry means
// cancel. the filelist memory belongs to SDL. this proc
// copies the strings before it returns.
file_picker_sdl_callback :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	context = runtime.default_context()

	s := (^File_Picker)(userdata)

	sync.lock(&s.lock)
	s.dialog_pending = false
	delete(s.default_location, file_picker_sdl_alloc())
	s.default_location = nil
	s.result_ready = true

	if filelist == nil {
		s.result_path = ""
		s.result_error = strings.clone(string(sdl3.GetError()), file_picker_sdl_alloc())
	} else if filelist[0] == nil {
		s.result_path = ""
		s.result_error = ""
	} else {
		s.result_path = strings.clone(string(filelist[0]), file_picker_sdl_alloc())
		s.result_error = ""
	}

	sync.unlock(&s.lock)
}

// apply takes a stored dialog result on the gui thread. it
// writes the path into the destination buffer, or logs an
// error or a cancel. it returns true only for a written path.
file_picker_sdl_apply :: proc() -> bool {
	s := &file_picker_state

	sync.lock(&s.lock)

	if !s.result_ready {
		sync.unlock(&s.lock)

		return false
	}

	path := s.result_path
	err_text := s.result_error
	s.result_path = ""
	s.result_error = ""
	s.result_ready = false
	sync.unlock(&s.lock)

	if err_text != "" {
		message := fmt.tprintf("file picker: SDL dialog failed: %s", err_text)
		file_picker_set_status(true, message)
		scene_log(.ERROR, message)
		delete(err_text, file_picker_sdl_alloc())
		file_picker_close()

		return false
	}

	// an empty path with no error is a cancel.
	if path == "" {
		file_picker_close()

		return false
	}

	if s.dest_length == nil || len(s.dest_buffer) == 0 {
		delete(path, file_picker_sdl_alloc())
		file_picker_close()

		return false
	}

	if len(path) > len(s.dest_buffer) {
		message := fmt.tprintf(
			"file picker: selected path is too long (max %d bytes)",
			len(s.dest_buffer),
		)
		file_picker_set_status(true, message)
		scene_log(.ERROR, message)
		delete(path, file_picker_sdl_alloc())
		file_picker_close()

		return false
	}

	s.dest_length^ = material_editor_copy_text(s.dest_buffer, path)
	scene_log(.INFO, fmt.tprintf("file picker: selected \"%s\"", path))
	delete(path, file_picker_sdl_alloc())
	file_picker_close()

	return true
}

file_picker_backend_open_kind :: proc(material: ^Material, buffer: []u8, length: ^int, initial_path: string, kind: File_Picker_Kind) {
	s := &file_picker_state

	// one dialog at a time. a second browse click only moves
	// the destination. the pending result then goes there.
	sync.lock(&s.lock)
	pending := s.dialog_pending
	sync.unlock(&s.lock)

	if pending {
		s.open = true
		s.owner_material = material
		s.dest_buffer = buffer
		s.dest_length = length
		s.use_builtin = false
		s.kind = kind

		return
	}

	file_picker_close()

	if !file_picker_sdl_ensure_init() {
		file_picker_builtin_open_kind(material, buffer, length, initial_path, kind)

		return
	}

	s.open = true
	s.owner_material = material
	s.dest_buffer = buffer
	s.dest_length = length
	s.use_builtin = false
	s.kind = kind
	s.needs_refresh = false
	s.dialog_pending = true

	if len(initial_path) > 0 {
		s.default_location = strings.clone_to_cstring(file_picker_dir_of(initial_path), file_picker_sdl_alloc())
	}

	filter_index := 0
	switch kind {
	case .IMAGE:
		filter_index = 0
	case .OBJ:
		filter_index = 1
	case .SCENE, .SCENE_SAVE:
		filter_index = 2
	}

	if kind == .SCENE_SAVE {
		file_dialog_save_opener(
			file_picker_sdl_callback,
			&file_picker_state,
			nil,
			&file_picker_filters[filter_index],
			1,
			s.default_location,
		)

		return
	}

	file_dialog_opener(
		file_picker_sdl_callback,
		&file_picker_state,
		nil,
		&file_picker_filters[filter_index],
		1,
		s.default_location,
		false,
	)
}

file_picker_backend_draw :: proc() -> bool {
	s := &file_picker_state

	if !s.open {
		return false
	}

	if s.use_builtin {
		return file_picker_builtin_draw()
	}

	return file_picker_sdl_apply()
}

// pump feeds SDL events once per frame. it also drops a
// stored result while the picker is closed, for example
// after a material change closed the picker mid-dialog.
file_picker_backend_pump :: proc() {
	if !file_picker_sdl_inited {
		return
	}

	sdl3.PumpEvents()

	s := &file_picker_state

	sync.lock(&s.lock)

	if s.result_ready && !s.open {
		delete(s.result_path, file_picker_sdl_alloc())
		s.result_path = ""
		delete(s.result_error, file_picker_sdl_alloc())
		s.result_error = ""
		s.result_ready = false
	}

	sync.unlock(&s.lock)
}

// clear_result frees a stored dialog result. close calls it.
// a pending dialog keeps default_location until its callback.
file_picker_backend_clear_result :: proc(s: ^File_Picker) {
	sync.lock(&s.lock)
	delete(s.result_path, file_picker_sdl_alloc())
	s.result_path = ""
	delete(s.result_error, file_picker_sdl_alloc())
	s.result_error = ""
	s.result_ready = false

	if !s.dialog_pending {
		delete(s.default_location, file_picker_sdl_alloc())
		s.default_location = nil
	}

	sync.unlock(&s.lock)
}
