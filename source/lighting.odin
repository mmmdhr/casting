package game

import "core:fmt"
import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

PointLight :: struct {
	using _:   GameObject,
	col:       rl.Color,
	intensity: f32,
}

DirectionalLight :: struct {
	rotation:  rl.Vector3, // euler angles in degrees.
	col:       rl.Color,
	intensity: f32,
}

Light :: union {
	PointLight,
	DirectionalLight,
}

// append one live source. the caller must not run this while a render
// job reads the scene. the gui apply path writes drafts only while idle.
add_light :: proc(light: Light) -> (index: int, ok: bool) {
	if light_count >= SCENE_MAX_PER_KIND {
		scene_log(
			.WARNING,
			fmt.tprintf("light limit reached: %d sources", SCENE_MAX_PER_KIND),
		)
		return
	}

	index = light_count
	lights[index] = light
	light_count += 1
	ok = true
	return
}

// remove one live source. later sources move down one index.
// the caller must not run this while a render job reads the scene.
delete_light :: proc(index: int) -> bool {
	if index < 0 || index >= light_count {
		return false
	}

	for move_index in index + 1 ..< light_count {
		lights[move_index - 1] = lights[move_index]
	}
	lights[light_count - 1] = {}
	light_count -= 1
	return true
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
			m.min(light_intensity, render_settings.specular_light_cap) *
			render_settings.specular_intensity_scale *
			m.pow(m.max(0, l.dot(isc.normal, halfway_dir)), mat.phong_exp)
	}
	diffuse_intensity = light_intensity * attenuation * m.max(0, normal_dot_light)

	if normal_dot_light <= 0 {
		return
	}

	shadow_origin := position + render_settings.shadow_ray_bias * isc.normal
	if point, ok := light.(PointLight); ok {
		to_light: rl.Vector3 = point - shadow_origin
		shadow_limit = l.length(to_light)
		if shadow_limit == 0 {
			return
		}
		to_light_dir = to_light / shadow_limit
	}

	occluded := ray_occluded(shadow_origin, to_light_dir, shadow_limit)
	if occluded {
		diffuse_intensity = 0
		specular_intensity = 0
	}
	return specular_intensity, diffuse_intensity
}

// build both transfer tables before the render workers start.
srgb_decode: [256]f32
srgb_encode: [4097]u8

init_color_tables :: proc() {
	for i in 0 ..< len(srgb_decode) {
		s := f32(i) / 255
		srgb_decode[i] = s / 12.92 if s <= 0.04045 else m.pow((s + 0.055) / 1.055, 2.4)
	}

	for i in 0 ..< len(srgb_encode) {
		v := f32(i) / (len(srgb_encode) - 1)
		s := 12.92 * v if v <= 0.0031308 else 1.055 * m.pow(v, 1.0 / 2.4) - 0.055
		srgb_encode[i] = u8(s * 255 + 0.5)
	}
}

linear_rgb :: proc(c: rl.Color) -> rl.Vector3 {
	return {srgb_decode[c.r], srgb_decode[c.g], srgb_decode[c.b]}
}

// return the unnormalized direction. the direction is inverse to the cube face orientation in sample_skybox.
cube_direction :: proc(face: Cube_Face, u, v: f32) -> rl.Vector3 {
	switch face {
	case .PX:
		return {1, u, -v}
	case .NX:
		return {-1, -u, -v}
	case .PY:
		return {-u, 1, -v}
	case .NY:
		return {u, -1, -v}
	case .PZ:
		return {v, u, 1}
	case .NZ:
		return {-v, u, -1}
	}
	unreachable()
}

compile_ambient_cube :: proc() {
	init_color_tables()
	floor: ^Surface
	for i in 0 ..< surface_count {
		if surfaces[i].dir.z > 0 {
			floor = &surfaces[i]
			break
		}
	}

	N :: 32
	total, ground: [Cube_Face]f32
	ambient_cube = {}
	for face in Cube_Face {
		for y in 0 ..< N {
			for x in 0 ..< N {
				uv := rl.Vector2{f32(x) + 0.5, f32(y) + 0.5} / N
				d := cube_direction(face, 2 * uv.x - 1, 2 * uv.y - 1)
				inv_length := 1 / l.length(d)
				dir := d * inv_length
				// the texel area is common to all samples. the area cancels in the normalization by total weight.
				solid_angle := inv_length * inv_length * inv_length
				color := linear_rgb(sample_background(dir, BACKGROUND_COLOR))
				hits_floor := floor != nil && l.dot(dir, floor.dir) < 0

				for axis in Cube_Face {
					cosine := max(0, l.dot(dir, cube_direction(axis, 0, 0)))
					weight := cosine * solid_angle
					total[axis] += weight
					if hits_floor {
						ground[axis] += weight
					} else {
						ambient_cube[axis] += color * weight
					}
				}
			}
		}
	}

	for face in Cube_Face {
		ambient_cube[face] /= total[face]
	}

	if floor == nil {
		return
	}

	// add one diffuse bounce from the ground. average the ground color over a unit uv square.
	albedo := rl.Vector3{}
	uv_extent := rl.Vector2{1, 1}
	#partial switch shader in floor.mat.shader {
	case Texture_Shader:
		if shader.uv_scale.x > 0 && shader.uv_scale.y > 0 {
			uv_extent = rl.Vector2{1 / shader.uv_scale.x, 1 / shader.uv_scale.y}
		}
	}
	for y in 0 ..< N {
		for x in 0 ..< N {
			uv := rl.Vector2{f32(x) + 0.5, f32(y) + 0.5} / N * uv_extent
			albedo += linear_rgb(material_color(floor.mat, uv))
		}
	}
	albedo *= (1 - floor.mat.reflectivity) / (N * N)

	normal := l.normalize(floor.dir)
	incident := ambient_color(normal)
	for light in lights[:light_count] {
		if sun, ok := light.(DirectionalLight); ok {
			cosine := max(0, l.dot(normal, euler_to_direction(sun.rotation)))
			incident += linear_rgb(sun.col) * (sun.intensity * cosine / m.PI)
		}
	}

	bounce := albedo * incident
	for face in Cube_Face {
		ambient_cube[face] += bounce * (ground[face] / total[face])
	}
}

ambient_color :: proc(n: rl.Vector3) -> rl.Vector3 {
	x := ambient_cube[.PX if n.x >= 0 else .NX]
	y := ambient_cube[.PY if n.y >= 0 else .NY]
	z := ambient_cube[.PZ if n.z >= 0 else .NZ]
	weights := n * n * 1
	return x * weights.x + y * weights.y + z * weights.z
}

shade_pixel :: proc(isc: Intersection, mat: Material) -> (diffuse, specular: rl.Color) {
	base_color := material_color(mat, isc.uv)
	illumination := ambient_color(isc.normal) * render_settings.ambient_light_scale
	reflectivity := m.max(0, m.min(1, mat.reflectivity))
	specular_tint := rl.Color {
		u8(m.lerp(f32(base_color.r), 255, reflectivity)),
		u8(m.lerp(f32(base_color.g), 255, reflectivity)),
		u8(m.lerp(f32(base_color.b), 255, reflectivity)),
		255,
	}

	for light in lights[:light_count] {
		specular_intensity, diffuse_intensity := calculate_light_intensity(isc, mat, light)
		lightcol := get_light_col(light)
		illumination += linear_rgb(lightcol) * diffuse_intensity
		specular = add_color_saturating(
			specular,
			shade_color(specular_tint, lightcol, specular_intensity),
		)
	}

	rgb := linear_rgb(base_color) * illumination
	diffuse.a = base_color.a
	for i in 0 ..< 3 {
		index := int(clamp(rgb[i], 0, 1) * (len(srgb_encode) - 1) + 0.5)
		diffuse[i] = srgb_encode[index]
	}

	return diffuse, specular
}

// todo: move the ambient contribution into the light model.
