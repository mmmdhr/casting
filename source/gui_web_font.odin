// the web font data comes from the page script before main_start.
// the page draws each glyph with canvas 2d in the browser system sans font.
// the page writes the atlas pixels and the glyph metrics through the
// exported procedures below. this file then makes a raylib font from them.
// the storage uses the c heap. a later c free or raylib unload frees it safely.
// no font file and no network access are needed on the web.

#+build wasm32, wasm64p32

package game

import "core:c"
import rl "vendor:raylib"

// the c heap procedures come from the emscripten libc.
// the aliased names keep the odin builtin free procedure unchanged.
@(default_calling_convention = "c")
foreign {
	@(link_name = "malloc")
	web_font_malloc :: proc(size: c.size_t) -> rawptr ---
	@(link_name = "calloc")
	web_font_calloc :: proc(count, size: c.size_t) -> rawptr ---
	@(link_name = "free")
	web_font_free :: proc(ptr: rawptr) ---
}

gui_web_font_pixels: rawptr
gui_web_font_glyphs: [^]rl.GlyphInfo
gui_web_font_recs: [^]rl.Rectangle
gui_web_font_count: c.int
gui_web_font_raster: c.int
gui_web_font_atlas_w: c.int
gui_web_font_atlas_h: c.int
gui_web_font_ready: bool

// the page script calls this before main_start.
// the return value is the atlas pixel address. zero means no font.
// the coordinates stay in raster pixels. the raylib scale factor
// map them to the gui font sizes, as with a file font.
@(export)
web_font_begin :: proc "c" (
	count: c.int,
	raster: c.int,
	atlas_w: c.int,
	atlas_h: c.int,
) -> c.int {
	if gui_web_font_ready || count <= 0 || raster <= 0 || atlas_w <= 0 || atlas_h <= 0 {
		return 0
	}

	glyphs := (^rl.GlyphInfo)(web_font_malloc(c.size_t(count) * size_of(rl.GlyphInfo)))
	recs := (^rl.Rectangle)(web_font_malloc(c.size_t(count) * size_of(rl.Rectangle)))
	pixels := web_font_calloc(c.size_t(atlas_w) * c.size_t(atlas_h), 4)

	if glyphs == nil || recs == nil || pixels == nil {
		web_font_free(glyphs)
		web_font_free(recs)
		web_font_free(pixels)
		return 0
	}

	gui_web_font_glyphs = glyphs
	gui_web_font_recs = recs
	gui_web_font_pixels = pixels
	gui_web_font_count = count
	gui_web_font_raster = raster
	gui_web_font_atlas_w = atlas_w
	gui_web_font_atlas_h = atlas_h
	gui_web_font_ready = true
	return c.int(uintptr(pixels))
}

// the page script calls this once per glyph.
// offset_x and offset_y are the atlas rect top left offsets.
// the glyph padding is zero, so the rect holds the full glyph cell.
@(export)
web_font_add_glyph :: proc "c" (
	index: c.int,
	codepoint: c.int,
	advance_x: c.int,
	offset_x: c.int,
	offset_y: c.int,
	rec_x: c.int,
	rec_y: c.int,
	rec_w: c.int,
	rec_h: c.int,
) {
	if !gui_web_font_ready || index < 0 || index >= gui_web_font_count {
		return
	}

	gui_web_font_glyphs[index] = rl.GlyphInfo {
		value    = rune(codepoint),
		offsetX  = offset_x,
		offsetY  = offset_y,
		advanceX = advance_x,
		image    = {},
	}
	gui_web_font_recs[index] = rl.Rectangle{f32(rec_x), f32(rec_y), f32(rec_w), f32(rec_h)}
}

// the page script calls this when a later step fails.
// it drops the partial storage, so the gui keeps the default font.
@(export)
web_font_abort :: proc "c" () {
	if gui_web_font_ready {
		web_font_free(gui_web_font_pixels)
		web_font_free(gui_web_font_glyphs)
		web_font_free(gui_web_font_recs)
		gui_web_font_pixels = nil
		gui_web_font_glyphs = nil
		gui_web_font_recs = nil
		gui_web_font_count = 0
		gui_web_font_ready = false
	}
}

// make the raylib font from the page script storage.
// on success the font owns the glyph and rect storage.
// the pixel storage is free after the texture upload.
// on failure all storage is free and the caller keeps the default font.
gui_web_font_try_load :: proc() -> bool {
	if !gui_web_font_ready || gui_web_font_glyphs == nil || gui_web_font_recs == nil {
		return false
	}

	image := rl.Image {
		data    = gui_web_font_pixels,
		width   = gui_web_font_atlas_w,
		height  = gui_web_font_atlas_h,
		mipmaps = 1,
		format  = .UNCOMPRESSED_R8G8B8A8,
	}
	texture := rl.LoadTextureFromImage(image)

	// the texture holds a gpu copy now. the cpu pixels are free.
	web_font_free(gui_web_font_pixels)
	gui_web_font_pixels = nil

	if texture.id == 0 {
		web_font_free(gui_web_font_glyphs)
		web_font_free(gui_web_font_recs)
		gui_web_font_glyphs = nil
		gui_web_font_recs = nil
		gui_web_font_count = 0
		gui_web_font_ready = false
		return false
	}

	// bilinear sampling keeps scaled glyph edges smooth.
	rl.SetTextureFilter(texture, .BILINEAR)

	gui_font = rl.Font {
		baseSize     = gui_web_font_raster,
		glyphCount   = gui_web_font_count,
		glyphPadding = 0,
		texture      = texture,
		recs         = gui_web_font_recs,
		glyphs       = gui_web_font_glyphs,
	}
	gui_font_is_custom = true
	gui_font_path = "system-ui, sans-serif (browser)"

	// the font owns the arrays now. a later abort must not free them.
	gui_web_font_glyphs = nil
	gui_web_font_recs = nil
	gui_web_font_count = 0
	gui_web_font_ready = false
	return true
}
