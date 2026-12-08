package file_picker_test

// they run no window and open no real dialog. the early phases
// call the SDL dialog callback by hand. the later phases run
// the real open and draw code with a recording fake dialog
// injected through game.file_dialog_opener. the fake never
// runs the callback by itself. tests deliver results by hand.
// the SDL init stays real in every phase.
// the real dialog is covered by the manual checklist in
// one test proc runs all phases in order. the picker state is
// global, so phases must not run at the same time.

import game "../../source"
import "core:c"
import "core:os"
import "core:strings"
import "core:testing"
import sdl3 "vendor:sdl3"

// the fake dialog opener. it only records the call.
fake_callback: sdl3.DialogFileCallback
fake_userdata: rawptr
fake_nfilters: c.int
fake_default_location: cstring
fake_allow_many: bool
fake_calls: int

fake_dialog_open :: proc "c" (
	callback: sdl3.DialogFileCallback,
	userdata: rawptr,
	window: ^sdl3.Window,
	filters: [^]sdl3.DialogFileFilter,
	nfilters: c.int,
	default_location: cstring,
	allow_many: bool,
) {
	fake_callback = callback
	fake_userdata = userdata
	fake_nfilters = nfilters
	fake_default_location = default_location
	fake_allow_many = allow_many
	fake_calls += 1
}

// reset_fake clears the recorded dialog call.
reset_fake :: proc() {
	fake_callback = nil
	fake_userdata = nil
	fake_nfilters = 0
	fake_default_location = nil
	fake_allow_many = false
	fake_calls = 0
}

// deliver_dialog_result runs the recorded callback like SDL.
deliver_dialog_result :: proc(filelist: [^]cstring) {
	callback := fake_callback
	userdata := fake_userdata
	fake_callback = nil
	fake_userdata = nil

	if callback != nil {
		callback(userdata, filelist, 0)
	}
}

// reset_picker clears the picker state between phases.
reset_picker :: proc() {
	s := &game.file_picker_state

	reset_fake()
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

	// the phases below run the real open and draw code. the
	// fake replaces only the dialog call itself.
	saved_opener := game.file_dialog_opener
	game.file_dialog_opener = fake_dialog_open
	defer game.file_dialog_opener = saved_opener

	// phase 6: open A, draw before the callback, open B while
	// A is pending, then a select lands only in B.
	reset_picker()

	mat_a: game.Material
	mat_b: game.Material
	buf_a: [512]u8
	buf_b: [512]u8
	len_a := copy(buf_a[:], "a_old.png")
	len_b := copy(buf_b[:], "b_old.png")

	game.file_picker_open(&mat_a, buf_a[:], &len_a, "/x/a_old.png")

	testing.expectf(t, fake_calls == 1, "open A must call the dialog once, got %d", fake_calls)
	testing.expect(t, fake_nfilters == 1, "the dialog must get one filter")
	testing.expectf(
		t,
		string(fake_default_location) == "/x",
		"the default location must come from the path, got \"%s\"",
		string(fake_default_location),
	)
	testing.expect(t, game.file_picker_is_open(), "the picker must be open while pending")

	testing.expect(t, !game.file_picker_draw(), "draw before the callback must not submit")
	testing.expectf(t, string(buf_a[:len_a]) == "a_old.png", "draw must keep A, got \"%s\"", string(buf_a[:len_a]))
	testing.expectf(t, string(buf_b[:len_b]) == "b_old.png", "draw must keep B, got \"%s\"", string(buf_b[:len_b]))

	game.file_picker_open(&mat_b, buf_b[:], &len_b, "/y/b_old.png")

	testing.expectf(t, fake_calls == 1, "a second open while pending must reuse the dialog, got %d calls", fake_calls)
	testing.expect(t, game.file_picker_state.owner_material == &mat_b, "the pending result must target B")

	src: [64]u8
	copy(src[:], "/tmp/picked_b.png")
	picked_paths := [2]cstring{cstring(&src[0]), nil}
	deliver_dialog_result(&picked_paths[0])

	// overwrite the source memory. the stored result must
	// stay the original path. it proves a copy, not a alias.
	copy(src[:], "XXXX")

	testing.expect(t, game.file_picker_draw(), "a select must submit at draw")
	testing.expectf(
		t,
		string(buf_b[:len_b]) == "/tmp/picked_b.png",
		"the select must land in B only, got \"%s\"",
		string(buf_b[:len_b]),
	)
	testing.expectf(t, string(buf_a[:len_a]) == "a_old.png", "A must stay unchanged, got \"%s\"", string(buf_a[:len_a]))
	testing.expect(t, !game.file_picker_draw(), "a second draw must not submit again")
	testing.expect(t, !game.file_picker_is_open(), "the picker must close after the select")

	// phase 7: a cancel keeps the old path and closes.
	reset_picker()
	len_a = copy(buf_a[:], "a_old.png")
	game.file_picker_open(&mat_a, buf_a[:], &len_a, "/x/a_old.png")

	cancel_list := [1]cstring{nil}
	deliver_dialog_result(&cancel_list[0])

	testing.expect(t, !game.file_picker_draw(), "a cancel must not submit")
	testing.expectf(t, string(buf_a[:len_a]) == "a_old.png", "a cancel must keep the path, got \"%s\"", string(buf_a[:len_a]))
	testing.expect(t, !game.file_picker_is_open(), "the picker must close after a cancel")

	// phase 8: an error with a real SDL error text. the
	// callback reads it with SDL_GetError in this thread.
	reset_picker()
	len_a = copy(buf_a[:], "a_old.png")
	game.file_picker_open(&mat_a, buf_a[:], &len_a, "/x/a_old.png")

	_ = sdl3.SetError("fake dialog error")
	deliver_dialog_result(nil)
	testing.expectf(
		t,
		game.file_picker_state.result_error == "fake dialog error",
		"the error text must be stored, got \"%s\"",
		game.file_picker_state.result_error,
	)
	_ = sdl3.SetError("")

	testing.expect(t, !game.file_picker_draw(), "an error must not submit")
	testing.expectf(t, string(buf_a[:len_a]) == "a_old.png", "an error must keep the path, got \"%s\"", string(buf_a[:len_a]))
	testing.expect(t, !game.file_picker_is_open(), "the picker must close after an error")

	// phase 9: close first, then a late callback. the pump
	// drops the result. no buffer changes.
	reset_picker()
	len_a = copy(buf_a[:], "a_old.png")
	game.file_picker_open(&mat_a, buf_a[:], &len_a, "/x/a_old.png")
	game.file_picker_close()

	late_list := [2]cstring{"/tmp/late.png", nil}
	deliver_dialog_result(&late_list[0])
	game.file_picker_backend_pump()

	testing.expect(t, !game.file_picker_state.result_ready, "the pump must drop the late result")
	testing.expectf(t, string(buf_a[:len_a]) == "a_old.png", "a late result must keep the path, got \"%s\"", string(buf_a[:len_a]))
	testing.expect(t, !game.file_picker_draw(), "draw after a late drop must not submit")

	// phase 10: a path that does not fit is rejected. the
	// buffer keeps the old path. no truncation.
	reset_picker()

	mat_s: game.Material
	buf_s: [16]u8
	len_s := copy(buf_s[:], "old.png")
	game.file_picker_open(&mat_s, buf_s[:], &len_s, "old.png")

	long_list := [2]cstring{"/tmp/way_too_long_name.png", nil}
	deliver_dialog_result(&long_list[0])

	testing.expect(t, !game.file_picker_draw(), "a long path must not submit")
	testing.expectf(t, string(buf_s[:len_s]) == "old.png", "a long path must keep the old path, got \"%s\"", string(buf_s[:len_s]))
	testing.expect(t, !game.file_picker_is_open(), "the picker must close after a long path")

	// phase 11: after a completed pick, a new open calls the
	// dialog again. the SDL init still ran only once.
	reset_picker()
	len_a = copy(buf_a[:], "a_old.png")
	game.file_picker_open(&mat_a, buf_a[:], &len_a, "/x/a_old.png")

	first_list := [2]cstring{"/tmp/first.png", nil}
	deliver_dialog_result(&first_list[0])
	testing.expect(t, game.file_picker_draw(), "the first pick must submit")

	game.file_picker_open(&mat_a, buf_a[:], &len_a, "/x/a_old.png")
	testing.expectf(t, fake_calls == 2, "a new open must call the dialog again, got %d calls", fake_calls)
	testing.expectf(
		t,
		game.file_picker_sdl_init_call_count() == 1,
		"the SDL init must still run once, got %d calls",
		game.file_picker_sdl_init_call_count(),
	)

	second_list := [2]cstring{"/tmp/second.png", nil}
	deliver_dialog_result(&second_list[0])
	testing.expect(t, game.file_picker_draw(), "the second pick must submit")
	testing.expectf(
		t,
		string(buf_a[:len_a]) == "/tmp/second.png",
		"the second pick must land in the buffer, got \"%s\"",
		string(buf_a[:len_a]),
	)

	// phase 12: the web build script compiles the vendored
	// dialog object before the final link. this phase reads
	// the script from the repo root, like the documented
	// test command does.
	script_data, script_err := os.read_entire_file_from_path("build_web.sh", context.allocator)
	testing.expect(t, script_err == nil, "build_web.sh must be readable from the repo root")

	if script_err == nil {
		defer delete(script_data)
		script := string(script_data)
		compile_at := strings.index(script, "emcc -c source/main_web/sdl_emscripten_dialog.c")
		link_at := strings.index(script, "emcc -o $OUT_DIR/index.html")

		testing.expectf(
			t,
			compile_at >= 0 && link_at > compile_at,
			"the dialog object must compile before the final link",
		)
		testing.expect(t, strings.contains(script, "-sUSE_SDL=3"), "the web link must use the SDL3 port")
	}

	reset_picker()
}
