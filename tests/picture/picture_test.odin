package picture_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.

import rl "vendor:raylib"
import game "../../source"
import "core:testing"

// the number in the name keeps repeated saves apart.
@(test)
test_picture_file_name :: proc(t: ^testing.T) {
	testing.expect(t, game.picture_file_name(1) == "casting-1.png", "first picture name must be casting-1.png")
	testing.expect(t, game.picture_file_name(2) == "casting-2.png", "second picture name must be casting-2.png")
	testing.expect(t, game.picture_file_name(1) != game.picture_file_name(2), "picture names must differ per save")
}

// a bad pixel count encodes nothing.
@(test)
test_picture_png_bad_size :: proc(t: ^testing.T) {
	pixels := []rl.Color{{255, 0, 0, 255}}
	data, ok := game.picture_png_from_pixels(pixels, 2, 2)
	defer delete(data)
	testing.expect(t, !ok, "a wrong pixel count must not encode")
}

// the png holds the input size and the input pixels in order. row
// zero of the input is the top row of the png, so no flip is needed.
@(test)
test_picture_png_round_trip :: proc(t: ^testing.T) {
	pixels := []rl.Color {
		{255, 0, 0, 255},
		{0, 255, 0, 255},
		{0, 0, 255, 255},
		{255, 255, 255, 255},
	}

	data, ok := game.picture_png_from_pixels(pixels, 2, 2)
	defer delete(data)
	testing.expect(t, ok, "png encode must succeed")
	testing.expect(t, len(data) > 33, "png data must hold a header")
	if !ok || len(data) <= 33 {
		return
	}

	// the png signature and the ihdr size fields say 2x2.
	testing.expect(t, data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G', "data must start with the png signature")
	width := i32(data[16]) << 24 | i32(data[17]) << 16 | i32(data[18]) << 8 | i32(data[19])
	height := i32(data[20]) << 24 | i32(data[21]) << 16 | i32(data[22]) << 8 | i32(data[23])
	testing.expect(t, width == 2 && height == 2, "png ihdr must say 2x2")

	image := rl.LoadImageFromMemory(".png", raw_data(data), i32(len(data)))
	defer rl.UnloadImage(image)
	testing.expect(t, image.width == 2 && image.height == 2, "decoded png must be 2x2")
	testing.expect(t, image.data != nil, "decoded png must hold pixels")
	if image.data == nil {
		return
	}

	decoded := ([^]rl.Color)(image.data)
	testing.expect(t, decoded[0] == pixels[0], "top left pixel must stay top left")
	testing.expect(t, decoded[1] == pixels[1], "top right pixel must stay top right")
	testing.expect(t, decoded[2] == pixels[2], "bottom left pixel must stay bottom left")
	testing.expect(t, decoded[3] == pixels[3], "bottom right pixel must stay bottom right")
}
