#+build wasm32, wasm64p32

package game

// the web file picker backend. the SDL3 version in the
// emscripten port (3.4.2) has no dialog backend for wasm32.
// its build list has no dialog sources, so a dialog call is
// an empty stub and the callback never runs. an emscripten
// dialog backend exists only in unreleased SDL main, where
// it writes the chosen browser file into the emscripten
// file system and reports that path. until the port carries
// it, the web build uses the builtin browser here. it lists
// the preloaded assets, and the manual path boxes stay usable.

file_picker_backend_open :: proc(material: ^Material, buffer: []u8, length: ^int, initial_path: string) {
	file_picker_builtin_open(material, buffer, length, initial_path)
}

file_picker_backend_draw :: proc() -> bool {
	return file_picker_builtin_draw()
}

file_picker_backend_pump :: proc() {
}

// the result fields stay empty on the web. nothing to free.
file_picker_backend_clear_result :: proc(s: ^File_Picker) {
}
