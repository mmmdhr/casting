/*
call these procedures from the javascript in source/main_web/index_template.html.
*/

package main_web

import "base:runtime"
import "core:c"
import "core:mem"
import game ".."

@(private = "file")
web_context: runtime.Context

@export
main_start :: proc "c" () {
	context = runtime.default_context()

	// the wasm allocator does not work correctly with emscripten.
	// the two systems conflict in memory management.
	// use an allocator that uses the emscripten malloc procedure.
	context.allocator = emscripten_allocator()
	runtime.init_global_temporary_allocator(1*mem.Megabyte)

	// the standard console logger produces extra newlines on the web.
	// that behavior is a bug in the core library.
	context.logger = create_emscripten_logger()

	web_context = context

	game.game_init_window()
	game.game_init()
}

@export
main_update :: proc "c" () -> bool {
	context = web_context
	game.game_update()
	return game.game_should_run()
}

@export
main_end :: proc "c" () {
	context = web_context
	game.game_shutdown()
	game.game_shutdown_window()
}

@export
web_window_size_changed :: proc "c" (w: c.int, h: c.int) {
	context = web_context
	game.game_parent_window_size_changed(int(w), int(h))
}