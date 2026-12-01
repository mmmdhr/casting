package game

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

Light :: struct {
	using _:   GameObject,
	col:       rl.Color,
	intensity: f32,
}

shade_color :: proc(mat, light: rl.Color, intensity: f32) -> rl.Color {
	return rl.Color {
		u8(m.min(255, f32(mat.r) * f32(light.r) / 255 * intensity)),
		u8(m.min(255, f32(mat.g) * f32(light.g) / 255 * intensity)),
		u8(m.min(255, f32(mat.b) * f32(light.b) / 255 * intensity)),
		mat.a,
	}
}

shade_pixel :: proc(isc: Intersection, mat: Material) -> (diffuse, specular: rl.Color) {
	base_color := material_color(mat, isc.uv)
	diffuse = shade_color(base_color, rl.WHITE, AMBIENT_LIGHT_INTENSITY)
	reflectivity := m.max(0, m.min(1, mat.reflectivity))
	specular_tint := rl.Color {
		u8(m.lerp(f32(base_color.r), 255, reflectivity)),
		u8(m.lerp(f32(base_color.g), 255, reflectivity)),
		u8(m.lerp(f32(base_color.b), 255, reflectivity)),
		255,
	}
	position := isc.origin + isc.dir * isc.dist
	to_view_dir := -isc.dir

	for light in lights {
		to_light := light - position
		to_light_dir := l.normalize(to_light)
		normal_dot_light := l.dot(isc.normal, to_light_dir)
		specular_intensity: f32
		if normal_dot_light > 0 {
			halfway_dir := l.normalize(to_light_dir + to_view_dir)
			specular_intensity =
				m.min(light.intensity, SPECULAR_LIGHT_CAP) *
				SPECULAR_INTENSITY_SCALE *
				m.pow(m.max(0, l.dot(isc.normal, halfway_dir)), mat.phong_exp)
		}

		_, shadow_intersection := cast_ray(
			position + SHADOW_RAY_BIAS * to_light_dir,
			to_light_dir,
			l.length(to_light),
		)

		if shadow_intersection == NO_INTERSECTION {
			distance := 1 / m.pow(l.length(to_light), 2)
			diffuse_intensity := light.intensity * distance * m.max(0, normal_dot_light)
			diffuse = add_color_saturating(
				diffuse,
				shade_color(base_color, light.col, diffuse_intensity),
			)
			specular = add_color_saturating(
				specular,
				shade_color(specular_tint, light.col, specular_intensity),
			)
		}
	}

	return diffuse, specular
}

// TODO: move ambient contribution into the light model.
