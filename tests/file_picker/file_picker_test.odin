package file_picker_test

// they run no window and open no real dialog. they call the SDL
// dialog callback by hand and check the result mapping. the real
// dialog is covered by manual runs on a desktop.
// one test proc runs all phases in order. the picker state is
// global, so phases must not run at the same time.

import game "../../source"
import "core:testing"

// reset_picker clears the picker state between phases.
reset_picker :: proc() {
	s := &game.file_picker_state

	game.clear_scene_log()
	game.file_picker_close()
	s.open = false
	s.owner_material = nil
	s.dest_buffer = nil
	s.dest_length = nil
	s.dialog_pending = false
	s.result_ready = false
	s.result_path = ""
	s.result_error = ""
}

// arm_picker points the picker at one local path buffer.
arm_picker :: proc(mat: ^game.Material, buffer: []u8, length: ^int) {
	s := &game.file_picker_state
	s.open = true
	s.owner_material = mat
	s.dest_buffer = buffer
	s.dest_length = length
	s.dialog_pending = true
}

@(test)
test_file_picker_phases :: proc(t: ^testing.T) {
	defer reset_picker()

	// phase 1: the SDL events init runs once.
	first := game.file_picker_sdl_ensure_init()
	second := game.file_picker_sdl_ensure_init()

	testing.expect(t, first, "the first SDL events init must pass")
	testing.expect(t, second, "the second SDL events init must pass")
	testing.expectf(
		t,
		game.file_picker_sdl_init_call_count() == 1,
		"SDL init must run once, got %d calls",
		game.file_picker_sdl_init_call_count(),
	)

	// phase 2: a selected path goes to the destination buffer.
	reset_picker()

	mat: game.Material
	buffer: [512]u8
	length := copy(buffer[:], "old.png")
	arm_picker(&mat, buffer[:], &length)

	paths := [2]cstring{"/tmp/picked.png", nil}
	game.file_picker_sdl_callback(&game.file_picker_state, &paths[0], 0)

	// the callback only stores the result. the draw step
	// writes the path into the destination buffer.
	submitted := game.file_picker_backend_draw()

	testing.expect(t, submitted, "a selected path must submit")
	testing.expectf(
		t,
		string(buffer[:length]) == "/tmp/picked.png",
		"the path must go to the destination buffer, got \"%s\"",
		string(buffer[:length]),
	)
	testing.expect(t, !game.file_picker_is_open(), "the picker must close after a select")

	// phase 3: a cancel keeps the old path and closes.
	reset_picker()
	length = copy(buffer[:], "old.png")
	arm_picker(&mat, buffer[:], &length)

	cancel_paths := [1]cstring{nil}
	game.file_picker_sdl_callback(&game.file_picker_state, &cancel_paths[0], 0)
	submitted = game.file_picker_backend_draw()

	testing.expect(t, !submitted, "a cancel must not submit")
	testing.expectf(
		t,
		string(buffer[:length]) == "old.png",
		"a cancel must keep the old path, got \"%s\"",
		string(buffer[:length]),
	)
	testing.expect(t, !game.file_picker_is_open(), "the picker must close after a cancel")

	// phase 4: a null filelist is the SDL error case. it
	// keeps the old path and does not submit.
	reset_picker()
	length = copy(buffer[:], "old.png")
	arm_picker(&mat, buffer[:], &length)

	game.file_picker_sdl_callback(&game.file_picker_state, nil, -1)
	submitted = game.file_picker_backend_draw()

	testing.expect(t, !submitted, "an error must not submit")
	testing.expectf(
		t,
		string(buffer[:length]) == "old.png",
		"an error must keep the old path, got \"%s\"",
		string(buffer[:length]),
	)

	// phase 5: a late result after a close is dropped by
	// the pump and reaches no buffer.
	reset_picker()
	length = copy(buffer[:], "old.png")
	arm_picker(&mat, buffer[:], &length)
	game.file_picker_close()

	late_paths := [2]cstring{"/tmp/late.png", nil}
	game.file_picker_sdl_callback(&game.file_picker_state, &late_paths[0], 0)
	game.file_picker_backend_pump()

	testing.expect(t, !game.file_picker_state.result_ready, "the pump must drop a stale result")
	testing.expectf(
		t,
		string(buffer[:length]) == "old.png",
		"a stale result must keep the old path, got \"%s\"",
		string(buffer[:length]),
	)

	reset_picker()
}
