package game

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

PointLight :: struct {
	using _:   GameObject,
	col:       rl.Color,
	intensity: f32,
}

DirectionalLight :: struct {
	rotation:  rl.Vector3, // euler angles in degrees
	col:       rl.Color,
	intensity: f32,
}

Light :: union {
	PointLight,
	DirectionalLight,
}

shade_color :: proc(mat, light: rl.Color, intensity: f32) -> rl.Color {
	return rl.Color {
		u8(m.min(255, f32(mat.r) * f32(light.r) / 255 * intensity)),
		u8(m.min(255, f32(mat.g) * f32(light.g) / 255 * intensity)),
		u8(m.min(255, f32(mat.b) * f32(light.b) / 255 * intensity)),
		mat.a,
	}
}

get_light_col :: proc(light: Light) -> rl.Color {
	switch light in light {
	case PointLight:
		return light.col
	case DirectionalLight:
		return light.col
	}
	return rl.Color{}
}

calculate_light_intensity :: proc(
	isc: Intersection,
	mat: Material,
	light: Light,
) -> (
	specular_intensity, diffuse_intensity: f32,
) {
	position := isc.origin + isc.dir * isc.dist
	to_view_dir := -isc.dir
	to_light_dir: rl.Vector3
	shadow_limit: f32 = -1
	attenuation: f32 = 1
	light_intensity: f32

	#partial switch light in light {
	case PointLight:
		to_light: rl.Vector3
		to_light = light - position
		to_light_dir = l.normalize(to_light)
		shadow_limit = l.length(to_light)
		attenuation = 1 / m.pow(shadow_limit, 2)
		light_intensity = light.intensity
	case DirectionalLight:
		to_light_dir = euler_to_direction(light.rotation)
		light_intensity = light.intensity
	}

	normal_dot_light := l.dot(isc.normal, to_light_dir)
	if normal_dot_light > 0 {
		halfway_dir := l.normalize(to_light_dir + to_view_dir)
		specular_intensity =
			m.min(light_intensity, SPECULAR_LIGHT_CAP) *
			SPECULAR_INTENSITY_SCALE *
			m.pow(m.max(0, l.dot(isc.normal, halfway_dir)), mat.phong_exp)
	}
	diffuse_intensity = light_intensity * attenuation * m.max(0, normal_dot_light)

	_, shadow_intersection := cast_ray(
		position + SHADOW_RAY_BIAS * to_light_dir,
		to_light_dir,
		shadow_limit,
	)
	if normal_dot_light <= 0 {
		specular_intensity = 0
	}
	if shadow_intersection != NO_INTERSECTION {
		diffuse_intensity = 0
	}
	return specular_intensity, diffuse_intensity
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

	for light in lights {
		specular_intensity, diffuse_intensity := calculate_light_intensity(isc, mat, light)
		lightcol := get_light_col(light)
		diffuse = add_color_saturating(
			diffuse,
			shade_color(base_color, lightcol, diffuse_intensity),
		)
		specular = add_color_saturating(
			specular,
			shade_color(specular_tint, lightcol, specular_intensity),
		)
	}

	return diffuse, specular
}

// TODO: move ambient contribution into the light model.
