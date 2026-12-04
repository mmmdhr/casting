package game

import m "core:math"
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

Texture_Shader :: struct {
	width, height: int,
	data:          []rl.Color,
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

// The skydome is camera-centered; rays sample its sphere by direction only.
sample_sky_dome :: proc(direction: rl.Vector3, fallback: rl.Color) -> rl.Color {
	#partial switch shader in sky_dome_material.shader {
	case Texture_Shader:
		if shader.data != nil {
			return material_color(sky_dome_material, equirectangular_uv(direction))
		}
	}
	return fallback
}

// loads an image file with stb image, converts it to rgba pixels and
// binds the result to the shader. any texture previously bound to the
// shader is released first. returns false on a load failure.
texture_shader_bind :: proc(shader: ^Texture_Shader, path: cstring) -> bool {
	texture_shader_unbind(shader)

	width, height, channels: c.int
	raw := stbi.load(path, &width, &height, &channels, 4)
	if raw == nil {
		return false
	}
	defer stbi.image_free(raw)

	w := int(width)
	h := int(height)
	if w <= 0 || h <= 0 {
		return false
	}

	data := make([]rl.Color, w * h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := (y * w + x) * 4
			data[y*w + x] = rl.Color{raw[i], raw[i + 1], raw[i + 2], raw[i + 3]}
		}
	}

	shader.width = w
	shader.height = h
	shader.data = data
	return true
}

// detaches the texture from the shader and frees its pixel memory.
texture_shader_unbind :: proc(shader: ^Texture_Shader) {
	delete(shader.data)
	shader^ = Texture_Shader{}
}

material_unbind_texture :: proc(material: ^Material) {
	#partial switch &shader in material.shader {
	case Texture_Shader:
		texture_shader_unbind(&shader)
		material.shader = Plain_Color_Shader{rl.BLACK}
	}
}

// nearest-neighbor sampling with uv wrapping, so plane uvs in world
// coordinates can be far from [0, 1].
texture_sample :: proc(shader: Texture_Shader, uv: rl.Vector2) -> rl.Color {
	if shader.width <= 0 || shader.height <= 0 || shader.data == nil {
		return rl.BLACK
	}
	u := uv.x - m.floor(uv.x)
	v := uv.y - m.floor(uv.y)
	x := m.min(shader.width - 1, int(u * f32(shader.width)))
	y := m.min(shader.height - 1, int(v * f32(shader.height)))
	return shader.data[y * shader.width + x]
}
