#+build wasm32, wasm64p32

package game

import "core:c"
import "core:strings"

// the web picture writer keeps one png for the page script. the
// script reads the bytes and the name from wasm memory each frame
// and starts a browser download. it then calls web_picture_done.
// this mirrors the web font path, which also reads wasm memory.
//
// a second save while one waits for the download fails. the caller
// logs the failure instead of dropping the first picture silently.

picture_pending_data: []byte
picture_pending_name: string

// the c free procedure comes from the emscripten libc. the exported
// procedures below have no odin context, so the builtin free, which
// needs a context, cannot run there. the aliased name keeps the
// builtin free unchanged for the rest of the package.
@(default_calling_convention = "c")
foreign {
	@(link_name = "free")
	web_picture_free :: proc(ptr: rawptr) ---
}

picture_deliver :: proc(png_data: []byte) -> (string, bool) {
	if picture_pending_data != nil {
		return "", false
	}

	picture_counter += 1
	picture_pending_name = strings.clone(picture_file_name(picture_counter))
	picture_pending_data = make([]byte, len(png_data))
	copy(picture_pending_data, png_data)
	return picture_pending_name, true
}

// the png byte count of the waiting picture. zero means no picture.
@(export)
web_picture_length :: proc "c" () -> c.int {
	return c.int(len(picture_pending_data))
}

// the wasm memory address of the waiting png bytes.
@(export)
web_picture_data :: proc "c" () -> c.int {
	if picture_pending_data == nil {
		return 0
	}

	return c.int(uintptr(raw_data(picture_pending_data)))
}

// the wasm memory address of the waiting picture name.
@(export)
web_picture_name :: proc "c" () -> c.int {
	if picture_pending_name == "" {
		return 0
	}

	return c.int(uintptr(raw_data(picture_pending_name)))
}

// the byte count of the waiting picture name.
@(export)
web_picture_name_length :: proc "c" () -> c.int {
	return c.int(len(picture_pending_name))
}

// the page script calls this after it read the picture. it frees
// the waiting bytes and name, so the next save can go through.
@(export)
web_picture_done :: proc "c" () {
	if picture_pending_data != nil {
		web_picture_free(raw_data(picture_pending_data))
		picture_pending_data = nil
	}
	if picture_pending_name != "" {
		web_picture_free(raw_data(picture_pending_name))
		picture_pending_name = ""
	}
}
