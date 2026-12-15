package webinput_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.
//
// this file guards the web keyboard path for text fields. the chain is:
// orui reads typed text with raylib GetCharPressed in thirdparty/orui/src/input.odin.
// on the web, raylib gets each character from the emscripten glfw char
// callback. emscripten raises that callback from the window keypress event.
// a browser does not fire keypress for a key whose keydown event was
// canceled with preventDefault. so a canvas keydown handler that always
// calls preventDefault stops every typed character before glfw sees it.
// key presses still arrive, so arrows and backspace work. only the text
// itself is lost. this test reads the real page template and checks that
// the canvas does not cancel keydown or keypress. a live browser check
// still covers the full path. this file covers the template decision point.

import "core:os"
import "core:strings"
import "core:testing"

// read the page template. the test runs from the repo root or from this
// package dir. try both paths and report every path tried on a failure.
web_template_text :: proc(t: ^testing.T) -> (string, bool) {
	paths := [2]string {
		"source/main_web/index_template.html",
		"../../source/main_web/index_template.html",
	}

	for path in paths {
		data, err := os.read_entire_file_from_path(path, context.allocator)

		if err == nil {
			return string(data), true
		}
	}

	testing.expectf(t, false, "web template not found. tried: %v", paths)
	return "", false
}

// return the first canvas tag, from <canvas to the closing >.
web_canvas_tag :: proc(t: ^testing.T, text: string) -> string {
	start := strings.index(text, "<canvas")

	testing.expectf(t, start >= 0, "web template must have a canvas tag")
	if start < 0 {
		return ""
	}

	end := strings.index(text[start:], ">")

	testing.expectf(t, end >= 0, "web canvas tag must end with >")
	if end < 0 {
		return ""
	}

	return text[start:start + end + 1]
}

// the canvas must not cancel keydown or keypress. either cancel stops
// the keypress event that emscripten glfw turns into a typed character.
// the canvas must stay focusable and take focus on a mouse press, so
// key events keep a stable target.
@(test)
test_web_canvas_keeps_typed_characters :: proc(t: ^testing.T) {
	text, ok := web_template_text(t)

	if !ok {
		return
	}

	defer delete(text)

	tag := web_canvas_tag(t, text)

	testing.expectf(t, !strings.contains(tag, "onkeydown"), "web canvas must not cancel keydown. tag: %v", tag)
	testing.expectf(t, !strings.contains(tag, "onkeypress"), "web canvas must not cancel keypress. tag: %v", tag)
	testing.expectf(t, strings.contains(tag, "tabindex="), "web canvas must stay focusable. tag: %v", tag)
	testing.expectf(t, strings.contains(tag, "onmousedown"), "web canvas must take focus on a mouse press. tag: %v", tag)
}
