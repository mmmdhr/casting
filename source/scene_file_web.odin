#+build wasm32, wasm64p32

package game

import "core:c"
import "core:strings"

// the web scene writer keeps one scene file for the page script.
// the script reads the bytes and the name from wasm memory each
// frame and starts a browser download. it then calls
// web_scene_done. this mirrors the web picture path.
//
// a second save while one waits for the download fails. the
// caller logs the failure instead of dropping the first file.

scene_pending_data: []byte
scene_pending_name: string

@(default_calling_convention = "c")
foreign {
	@(link_name = "free")
	web_scene_free :: proc(ptr: rawptr) ---
}

scene_file_deliver :: proc(data: []byte, path: string) -> (string, bool) {
	if scene_pending_data != nil {
		return "", false
	}

	scene_file_name_counter += 1
	scene_pending_name = strings.clone(scene_file_name(scene_file_name_counter))
	scene_pending_data = make([]byte, len(data))
	copy(scene_pending_data, data)
	return scene_pending_name, true
}

// the byte count of the waiting scene file. zero means no file.
@(export)
web_scene_length :: proc "c" () -> c.int {
	return c.int(len(scene_pending_data))
}

// the wasm memory address of the waiting scene bytes.
@(export)
web_scene_data :: proc "c" () -> c.int {
	if scene_pending_data == nil {
		return 0
	}

	return c.int(uintptr(raw_data(scene_pending_data)))
}

// the wasm memory address of the waiting scene name.
@(export)
web_scene_name :: proc "c" () -> c.int {
	if scene_pending_name == "" {
		return 0
	}

	return c.int(uintptr(raw_data(scene_pending_name)))
}

// the byte count of the waiting scene name.
@(export)
web_scene_name_length :: proc "c" () -> c.int {
	return c.int(len(scene_pending_name))
}

// the page script calls this after it read the file. it frees
// the waiting bytes and name, so the next save can go through.
@(export)
web_scene_done :: proc "c" () {
	if scene_pending_data != nil {
		web_scene_free(raw_data(scene_pending_data))
		scene_pending_data = nil
	}
	if scene_pending_name != "" {
		web_scene_free(raw_data(scene_pending_name))
		scene_pending_name = ""
	}
}
