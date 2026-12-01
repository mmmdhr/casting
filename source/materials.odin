package game

import m "core:math"
import rl "vendor:raylib"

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
	}
	return result
}

// TODO: sample Texture_Shader using uv.
