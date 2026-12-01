package game

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

get_screen_plane :: proc(aspect_ratio: f32, fov_deg: f32) -> rl.Vector4 {
	half_fov := m.to_radians(fov_deg / 2)
	plane_distance := SCREEN_PLANE_HALF_WIDTH / m.tan(half_fov)
	half_screen_height := (1 / aspect_ratio) / 2
	return rl.Vector4 {
		-SCREEN_PLANE_HALF_WIDTH,
		plane_distance,
		half_screen_height,
		aspect_ratio,
	}
}

fog :: proc(distance: f32, color, fog_color: rl.Color) -> (result: rl.Color) {
	fog_visibility := m.pow(m.E, -m.pow((distance * FOG_DENSITY), 2))
	result.r = u8(m.lerp(f32(fog_color.r), f32(color.r), fog_visibility))
	result.g = u8(m.lerp(f32(fog_color.g), f32(color.g), fog_visibility))
	result.b = u8(m.lerp(f32(fog_color.b), f32(color.b), fog_visibility))
	result.a = 255
	return
}

add_color_saturating :: proc(a, b: rl.Color) -> rl.Color {
	return rl.Color {
		u8(m.min(255, f32(a.r) + f32(b.r))),
		u8(m.min(255, f32(a.g) + f32(b.g))),
		u8(m.min(255, f32(a.b) + f32(b.b))),
		255,
	}
}

add_color_scaled :: proc(base, color: rl.Color, scale: f32) -> rl.Color {
	return rl.Color {
		u8(m.min(255, f32(base.r) + f32(color.r) * scale)),
		u8(m.min(255, f32(base.g) + f32(color.g) * scale)),
		u8(m.min(255, f32(base.b) + f32(color.b) * scale)),
		255,
	}
}

trace_ray :: proc(
	origin, dir: rl.Vector3,
	background: rl.Color,
) -> (
	color: rl.Color,
	first_hit_distance: f32,
) {
	ray_origin := origin
	ray_dir := dir
	color = rl.BLACK
	first_hit_distance = -1
	reflection_weight: f32 = 1

	for bounce in 0 ..< MAX_REFLECTION_BOUNCES {
		go, isc := cast_ray(ray_origin, ray_dir, -1)

		if isc.dist < 0 {
			color = add_color_scaled(color, background, reflection_weight)
			break
		}

		if bounce == 0 {
			first_hit_distance = isc.dist
		}

		mat := material_of(go)
		diffuse, specular := shade_pixel(isc, mat)
		color = add_color_scaled(color, specular, reflection_weight)
		reflectivity := m.max(0, m.min(1, mat.reflectivity))

		if reflectivity == 0 || bounce == MAX_REFLECTION_BOUNCES - 1 {
			color = add_color_scaled(color, diffuse, reflection_weight)
			break
		}

		color = add_color_scaled(color, diffuse, reflection_weight * (1 - reflectivity))
		reflection_weight *= reflectivity
		ray_origin += ray_dir * isc.dist + REFLECTION_RAY_BIAS * isc.normal
		ray_dir -= 2 * l.dot(ray_dir, isc.normal) * isc.normal
	}

	return
}

draw_cast_rays :: proc(
	pixels: []rl.Color,
	screen_plane: rl.Vector4,
	width, height: int,
	background: rl.Color,
) {
	step_x := 1.0 / f32(width)
	step_z := 2 * screen_plane.z / f32(height)
	camera_rotation := l.matrix3_rotate(
		f32(m.to_radians(CAMERA_ROTATION_DEGREES)),
		rl.Vector3{0, 0, 1},
	)

	for sy in 0 ..< height {
		for sx in 0 ..< width {
			ray_dir := l.normalize(
				rl.Vector3 {
					screen_plane.x + step_x * (f32(sx) - 0.5),
					screen_plane.y,
					screen_plane.z - step_z * (f32(sy) + 0.5),
				},
			)
			ray_dir *= camera_rotation

			pixel_color, first_bounce_distance := trace_ray(CAMERA_ORIGIN, ray_dir, background)
			if first_bounce_distance >= 0 {
				pixel_color = fog(first_bounce_distance, pixel_color, background)
			}
			pixels[sy * width + sx] = pixel_color
		}
	}
}

// TODO: cubemapped sky
// TODO: sky ambient lighting
