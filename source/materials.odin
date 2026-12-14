package game

import "core:image"
import m "core:math"
import l "core:math/linalg"
import "core:mem"
import "core:strings"
import rl "vendor:raylib"

// the png and jpeg loaders register at package start.
import _ "core:image/jpeg"
import _ "core:image/png"

Plain_Color_Shader :: struct {
	color: rl.Color,
}

Checkerboard_Shader :: struct {
	col1, col2: rl.Color,
	size:       f32, // cells per UV unit
	uv_offset:  rl.Vector2, // added to scaled uv before the size scale
	projection: Sphere_UV_Projection, // unwrap choice for sphere and cone side uv
	uv_scale:   rl.Vector2, // per-axis uv scale. a zero axis keeps 1 for old literals.
}

// the effective checker uv scale. a zero axis comes from an old literal
// that omits uv_scale, so it keeps the old scale of 1 on that axis.
checker_uv_scale :: proc(shader: Checkerboard_Shader) -> rl.Vector2 {
	result := shader.uv_scale

	if result.x == 0 {
		result.x = 1
	}
	if result.y == 0 {
		result.y = 1
	}

	return result
}

// zero value keeps the old nearest-neighbor behavior.
Texture_Filter :: enum {
	NEAREST,
	BILINEAR,
}

Texture_Shader :: struct {
	width, height:               int,
	data:                        []rl.Color,
	normal_width, normal_height: int,
	normal_data:                 []rl.Color,
	normal_strength:             f32,
	uv_scale:                    rl.Vector2,
	filter:                      Texture_Filter,
	// owned source paths. a scene file stores the paths, not the pixels.
	path:                        string,
	normal_path:                 string,
}

Shader :: union {
	Plain_Color_Shader,
	Checkerboard_Shader,
	Texture_Shader,
}

Material :: struct {
	phong_exp:    f32,
	reflectivity: f32,
	shader:       Shader,
}

material_color :: proc(mat: Material, uv: rl.Vector2) -> rl.Color {
	result := rl.BLACK
	#partial switch shader in mat.shader {
	case Plain_Color_Shader:
		result = shader.color
	case Checkerboard_Shader:
		shifted := (uv * checker_uv_scale(shader) + shader.uv_offset) * shader.size
		u_cell := int(m.floor(shifted.x))
		v_cell := int(m.floor(shifted.y))
		if ((u_cell + v_cell) & 1) == 0 {
			result = shader.col1
		} else {
			result = shader.col2
		}
	case Texture_Shader:
		result = texture_sample(shader, uv)
	}
	return result
}

Cube_Face :: enum { PX, NX, PY, NY, PZ, NZ }

// z is up. the top and bottom faces meet +x at their bottom and top edges.
sample_skybox :: proc(d: rl.Vector3, fallback: rl.Color) -> rl.Color {
	ax, ay, az := abs(d.x), abs(d.y), abs(d.z)
	face: Cube_Face
	u, v: f32

	if ax >= ay && ax >= az {
		face = .PX if d.x > 0 else .NX
		u, v = d.y / d.x, -d.z / ax
	} else if ay >= az {
		face = .PY if d.y > 0 else .NY
		u, v = -d.x / d.y, -d.z / ay
	} else {
		face = .PZ if d.z > 0 else .NZ
		u, v = d.y / az, d.x / d.z
	}

	mat := skybox[face]
	#partial switch shader in mat.shader {
	case Texture_Shader:
		if shader.data == nil {
			return fallback
		}
	}
	return material_color(mat, rl.Vector2{(u + 1) * 0.5, (v + 1) * 0.5})
}

// sample the background for one ray direction. plain color mode
// returns the flat color and ignores the direction. skybox mode
// samples the cube textures.
sample_background :: proc(d: rl.Vector3, fallback: rl.Color) -> rl.Color {
	if render_settings.background_mode == .PLAIN_COLOR {
		return render_settings.background_color
	}

	return sample_skybox(d, fallback)
}

// load one png or jpeg file as owned rgba bytes. decode in a local scratch arena.
// free the arena at return, also on bad files. the pixels use the caller allocator.
// each call has its own arena and context. parallel calls share no state.
texture_load_rgba :: proc(path: cstring) -> (width, height: int, data: []rl.Color, ok: bool) {
	if path == nil {
		return
	}

	alloc := context.allocator

	bytes, loaded := read_entire_file(string(path), alloc)
	defer delete(bytes, alloc)

	if !loaded || len(bytes) == 0 {
		return
	}

	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, alloc, alloc)
	defer mem.dynamic_arena_destroy(&arena)
	arena_alloc := mem.dynamic_arena_allocator(&arena)

	saved_alloc := context.allocator
	saved_temp := context.temp_allocator
	defer {
		context.allocator = saved_alloc
		context.temp_allocator = saved_temp
	}

	context.allocator = arena_alloc
	context.temp_allocator = arena_alloc

	// alpha_add_if_missing gives four channels per pixel. alpha is not dropped or blended.
	img, err := image.load_from_bytes(bytes, {.alpha_add_if_missing}, arena_alloc)
	defer image.destroy(img, arena_alloc)

	if err != nil || img == nil {
		return
	}

	src_w := img.width
	src_h := img.height

	if src_w <= 0 || src_h <= 0 {
		return
	}

	if src_w > max(int) / src_h {
		return
	}

	count := src_w * src_h

	chan_bytes := 1

	if img.depth == 16 {
		chan_bytes = 2
	} else if img.depth != 8 {
		return
	}

	// accept four channels only. a four-component jpeg would give five channels with alpha.
	// reject it here. do not copy wrong pixels.
	if img.channels != 4 {
		return
	}

	if count > max(int) / (4 * chan_bytes) {
		return
	}

	byte_count := count * 4 * chan_bytes
	src_all := img.pixels.buf[:]

	if len(src_all) < byte_count {
		return
	}

	src := src_all[:byte_count]

	out, alloc_err := make([]rl.Color, count, alloc)

	if alloc_err != nil {
		return
	}

	if chan_bytes == 1 {
		// the pixel bytes have the same layout as one rl.Color per pixel.
		mem.copy(raw_data(out), raw_data(src), byte_count)
	} else {
		// a 16 bit value keeps its high byte, as the old decoder did.
		vals := mem.slice_data_cast([]u16, src)

		for i in 0 ..< count {
			off := i * 4
			out[i] = rl.Color{
				u8(vals[off] >> 8),
				u8(vals[off + 1] >> 8),
				u8(vals[off + 2] >> 8),
				u8(vals[off + 3] >> 8),
			}
		}
	}

	width = src_w
	height = src_h
	data = out
	ok = true
	return
}

// load first. a good load frees the old pixels and clears the old normal map.
// a bad load keeps the old texture and does not leak the old pixels.
texture_shader_bind :: proc(shader: ^Texture_Shader, path: cstring) -> bool {
	if shader == nil {
		return false
	}

	w, h, data, ok := texture_load_rgba(path)

	if !ok {
		return false
	}

	delete(shader.data)
	delete(shader.normal_data)
	delete(shader.path)
	delete(shader.normal_path)

	shader^ = Texture_Shader{
		width     = w,
		height    = h,
		data      = data,
		uv_scale  = {1, 1},
		filter    = .NEAREST,
		path      = strings.clone(string(path)),
	}
	return true
}

// load first. a good load frees the old normal pixels.
// a bad load keeps the old normal map.
texture_shader_bind_normal_map :: proc(
	shader: ^Texture_Shader,
	path: cstring,
	strength: f32 = 1,
) -> bool {
	if shader == nil {
		return false
	}

	w, h, data, ok := texture_load_rgba(path)

	if !ok {
		return false
	}

	delete(shader.normal_data)
	delete(shader.normal_path)

	shader.normal_width = w
	shader.normal_height = h
	shader.normal_data = data
	shader.normal_strength = m.max(0, strength)
	shader.normal_path = strings.clone(string(path))
	return true
}

material_bind_texture :: proc(material: ^Material, path: cstring) -> bool {
	if material == nil {
		return false
	}

	// bind through a texture shader. a bad load then keeps the old pixels.
	// plain and checkerboard shaders hold no pixels.
	#partial switch &current_shader in material.shader {
	case Texture_Shader:
		return texture_shader_bind(&current_shader, path)
	}

	new_shader: Texture_Shader

	if !texture_shader_bind(&new_shader, path) {
		return false
	}

	material.shader = new_shader
	return true
}

material_bind_normal_map :: proc(material: ^Material, path: cstring, strength: f32 = 1) -> bool {
	if material == nil {
		return false
	}

	#partial switch &shader in material.shader {
	case Texture_Shader:
		return texture_shader_bind_normal_map(&shader, path, strength)
	}
	return false
}

// detach the texture from the shader and free its pixel memory.
texture_shader_unbind :: proc(shader: ^Texture_Shader) {
	if shader == nil {
		return
	}

	delete(shader.data)
	delete(shader.normal_data)
	delete(shader.path)
	delete(shader.normal_path)
	shader^ = Texture_Shader{}
}

material_unbind_texture :: proc(material: ^Material) {
	if material == nil {
		return
	}

	#partial switch &shader in material.shader {
	case Texture_Shader:
		texture_shader_unbind(&shader)
		material.shader = Plain_Color_Shader{rl.BLACK}
	}
}

sample_texture_normal :: proc(mat: Material, uv: rl.Vector2) -> rl.Vector3 {
	result := rl.Vector3{0, 0, 1}
	#partial switch shader in mat.shader {
	case Texture_Shader:
		if shader.normal_data == nil || shader.normal_strength <= 0 {
			return result
		}
		normal := texture_sample_data(
			shader.normal_data,
			shader.normal_width,
			shader.normal_height,
			uv * shader.uv_scale,
			shader.filter,
		)
		result = rl.Vector3{
			(f32(normal.r) / 127.5 - 1) * shader.normal_strength,
			(f32(normal.g) / 127.5 - 1) * shader.normal_strength,
			f32(normal.b) / 127.5 - 1,
		}
		if l.length(result) > 1e-8 {
			result = l.normalize(result)
		} else {
			result = rl.Vector3{0, 0, 1}
		}
	}
	return result
}

apply_normal_map :: proc(isc: Intersection, mat: Material) -> Intersection {
	normal_ts := sample_texture_normal(mat, isc.uv)
	if normal_ts.z == 1 && normal_ts.x == 0 && normal_ts.y == 0 {
		return isc
	}

	result := isc
	world_normal :=
		isc.tangent * normal_ts.x +
		isc.bitangent * normal_ts.y +
		isc.normal * normal_ts.z
	if l.length(world_normal) > 1e-8 {
		result.normal = l.normalize(world_normal)
	}
	return result
}

// texture sampling with uv wrapping, so plane uvs in world
// coordinates can be far from [0, 1].
texture_sample :: proc(shader: Texture_Shader, uv: rl.Vector2) -> rl.Color {
	return texture_sample_data(
		shader.data,
		shader.width,
		shader.height,
		uv * shader.uv_scale,
		shader.filter,
	)
}

texture_sample_data :: proc(
	data: []rl.Color,
	width, height: int,
	uv: rl.Vector2,
	filter: Texture_Filter,
) -> rl.Color {
	if width <= 0 || height <= 0 || data == nil {
		return rl.BLACK
	}
	u := uv.x - m.floor(uv.x)
	v := uv.y - m.floor(uv.y)

	if filter == .BILINEAR {
		// blend the four texels at the sample point. wrap texels at the edges.
		fx := u * f32(width) - 0.5
		fy := v * f32(height) - 0.5
		x0 := int(m.floor(fx))
		y0 := int(m.floor(fy))
		tx := fx - f32(x0)
		ty := fy - f32(y0)
		x1 := (x0 + 1) % width
		y1 := (y0 + 1) % height
		x0 = (x0 % width + width) % width
		y0 = (y0 % height + height) % height

		top := mix_color(data[y0 * width + x0], data[y0 * width + x1], tx)
		bottom := mix_color(data[y1 * width + x0], data[y1 * width + x1], tx)
		return mix_color(top, bottom, ty)
	}

	x := m.min(width - 1, int(u * f32(width)))
	y := m.min(height - 1, int(v * f32(height)))
	return data[y * width + x]
}

// per-channel linear blend of two colors.
mix_color :: proc(a, b: rl.Color, t: f32) -> rl.Color {
	return rl.Color{
		u8(m.round(f32(a.r) + (f32(b.r) - f32(a.r)) * t)),
		u8(m.round(f32(a.g) + (f32(b.g) - f32(a.g)) * t)),
		u8(m.round(f32(a.b) + (f32(b.b) - f32(a.b)) * t)),
		u8(m.round(f32(a.a) + (f32(b.a) - f32(a.a)) * t)),
	}
}
