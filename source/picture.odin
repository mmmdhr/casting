package game

import "core:c"
import "core:fmt"
import rl "vendor:raylib"

// the picture procedures save the shown render as a png file.
// the pixels come from the shown screen buffer, not from the window.
// so the file holds the render at render size and no gui panels.
// pixel row zero is the top row. the renderer writes row zero with
// the highest screen z value. the png writer writes row zero first.
// so the saved picture is not flipped and needs no vertical flip.

// the folder for native picture files. it sits in the working folder.
PICTURE_DIR :: "pictures"

// picture_counter gives each save a new number, so a repeated save in
// one run never writes over the file of a past save.
picture_counter: int

// the picture file name for one save number.
picture_file_name :: proc(number: int) -> string {
	return fmt.tprintf("casting-%d.png", number)
}

// picture_png_from_pixels encodes pixels as png bytes. the caller
// owns the returned bytes and deletes them.
picture_png_from_pixels :: proc(pixels: []rl.Color, width, height: int) -> ([]byte, bool) {
	if width <= 0 || height <= 0 || len(pixels) != width * height {
		return nil, false
	}

	image := screen_image_for(pixels, width, height)
	png_size: c.int = 0
	png_data := rl.ExportImageToMemory(image, ".png", &png_size)
	if png_data == nil || png_size <= 0 {
		return nil, false
	}
	defer rl.MemFree(png_data)

	data := make([]byte, int(png_size))
	source := ([^]byte)(png_data)
	copy(data, source[:int(png_size)])
	return data, true
}

// picture_take saves the shown full render. a preview stage or an
// active render can still change the shown buffer, so a save then
// only writes a log line. picture_deliver differs per platform. the
// native writer puts the file in the picture folder. the web writer
// keeps the bytes for a browser download.
picture_take :: proc() -> bool {
	width := int(g_screen_tex.width)
	height := int(g_screen_tex.height)
	if g_screen_tex.id == 0 || width <= 0 || height <= 0 || len(g_screen_data) != width * height {
		scene_log(.ERROR, "picture: no finished render to save")
		return false
	}

	if g_render_job.active {
		scene_log(.WARNING, "picture ignored: render in progress")
		return false
	}

	if g_render_preview_width > 0 || g_render_preview_height > 0 {
		scene_log(.WARNING, "picture ignored: a preview stage is shown; wait for the full render")
		return false
	}

	png_data, png_ok := picture_png_from_pixels(g_screen_data, width, height)
	if !png_ok {
		scene_log(.ERROR, "picture: png encode failed")
		return false
	}
	defer delete(png_data)

	saved_path, delivered := picture_deliver(png_data)
	if !delivered {
		scene_log(.ERROR, fmt.tprintf("picture: could not save %s", saved_path))
		return false
	}

	scene_log(.INFO, fmt.tprintf("picture saved: %s (%dx%d)", saved_path, width, height))
	return true
}
