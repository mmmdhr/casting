#+build !wasm32
#+build !wasm64p32

package game

// the native scene writer writes the bytes to the selected path.
scene_file_deliver :: proc(data: []byte, path: string) -> (string, bool) {
	if !write_entire_file(path, data) {
		return path, false
	}

	return path, true
}
