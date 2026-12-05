package game

import m "core:math"
import l "core:math/linalg"
import "core:c"
import rl "vendor:raylib"
import stbi "vendor:stb/image"

Plain_Color_Shader :: struct {
	color: rl.Color,
}

Checkerboard_Shader :: struct {
	col1, col2: rl.Color,
	size:       f32, // cells per UV unit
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
		u_cell := int(m.floor(uv.x * shader.size))
		v_cell := int(m.floor(uv.y * shader.size))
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

texture_load_rgba :: proc(path: cstring) -> (width, height: int, data: []rl.Color, ok: bool) {
	file_data, loaded := read_entire_file(string(path))
	if !loaded || len(file_data) == 0 {
		return
	}
	defer delete(file_data)

	raw_width, raw_height, channels: c.int
	raw := stbi.load_from_memory(
		&file_data[0],
		c.int(len(file_data)),
		&raw_width,
		&raw_height,
		&channels,
		4,
	)
	if raw == nil {
		return
	}
	defer stbi.image_free(raw)

	width = int(raw_width)
	height = int(raw_height)
	if width <= 0 || height <= 0 {
		return
	}

	data = make([]rl.Color, width * height)
	for y in 0 ..< height {
		for x in 0 ..< width {
			i := (y * width + x) * 4
			data[y * width + x] = rl.Color{raw[i], raw[i + 1], raw[i + 2], raw[i + 3]}
		}
	}
	ok = true
	return
}

// keep an owned rgba copy after releasing the decoded image.
texture_shader_bind :: proc(shader: ^Texture_Shader, path: cstring) -> bool {
	texture_shader_unbind(shader)
	width, height, data, ok := texture_load_rgba(path)
	if !ok {
		return false
	}
	shader.width = width
	shader.height = height
	shader.data = data
	shader.uv_scale = {1, 1}
	return ok
}

// bind a tangent-space normal map after the base color texture.
texture_shader_bind_normal_map :: proc(
	shader: ^Texture_Shader,
	path: cstring,
	strength: f32 = 1,
) -> bool {
	delete(shader.normal_data)
	shader.normal_width = 0
	shader.normal_height = 0
	shader.normal_strength = 0

	width, height, data, ok := texture_load_rgba(path)
	if !ok {
		return false
	}
	shader.normal_width = width
	shader.normal_height = height
	shader.normal_data = data
	shader.normal_strength = m.max(0, strength)
	return true
}

material_bind_texture :: proc(material: ^Material, path: cstring) -> bool {
	shader: Texture_Shader
	if !texture_shader_bind(&shader, path) {
		return false
	}
	material.shader = shader
	return true
}

material_bind_normal_map :: proc(material: ^Material, path: cstring, strength: f32 = 1) -> bool {
	#partial switch &shader in material.shader {
	case Texture_Shader:
		return texture_shader_bind_normal_map(&shader, path, strength)
	}
	return false
}

// detaches the texture from the shader and frees its pixel memory.
texture_shader_unbind :: proc(shader: ^Texture_Shader) {
	delete(shader.data)
	delete(shader.normal_data)
	shader^ = Texture_Shader{}
}

material_unbind_texture :: proc(material: ^Material) {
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
		// interpolate the four texels around the sample point, which sits
		// half a texel off the integer grid; wrap neighbors across edges.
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
