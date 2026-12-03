package game

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

Intersection :: struct {
	origin, dir, normal: rl.Vector3,
	uv:                  rl.Vector2,
	dist:                f32,
}

NO_INTERSECTION :: Intersection {
	dist = -1,
}

GameObject :: rl.Vector3

Surface :: struct {
	using _: GameObject,
	mat:     Material,
	dir:     rl.Vector3,
}

Triangle :: struct {
	pos: [3]rl.Vector3,
	mat: Material,
}

Sphere :: struct {
	using _:       GameObject,
	mat:           Material,
	radius:        f32,
	rotation:      rl.Vector3, // euler angles in degrees
	uv_projection: Sphere_UV_Projection,
}

Sphere_UV_Projection :: enum {
	ORTHOGRAPHIC,
	EQUIRECTANGULAR,
}

GameObjectPtr :: union {
	^Sphere,
	^Surface,
	^Triangle,
}

euler_to_direction :: proc(rotation_degrees: rl.Vector3) -> rl.Vector3 {
	rotation := rl.Vector3 {
		m.to_radians(rotation_degrees.x),
		m.to_radians(rotation_degrees.y),
		m.to_radians(rotation_degrees.z),
	}
	cos_x, sin_x := m.cos(rotation.x), m.sin(rotation.x)
	cos_y, sin_y := m.cos(rotation.y), m.sin(rotation.y)
	return rl.Vector3{sin_y, -sin_x * cos_y, cos_x * cos_y}
}

euler_rotation_matrix :: proc(rotation_degrees: rl.Vector3) -> l.Matrix3f32 {
	rotation := rl.Vector3 {
		m.to_radians(rotation_degrees.x),
		m.to_radians(rotation_degrees.y),
		m.to_radians(rotation_degrees.z),
	}
	// local-to-world rotation order is z-y-x
	return l.matrix3_from_euler_angles(rotation.z, rotation.y, rotation.x, .ZYX)
}

local_to_world_vector :: proc(rotation_degrees, vector: rl.Vector3) -> rl.Vector3 {
	rotation_mat := euler_rotation_matrix(rotation_degrees)
	return l.matrix_mul_vector(rotation_mat, vector)
}

world_to_local_vector :: proc(rotation_degrees, vector: rl.Vector3) -> rl.Vector3 {
	rotation_mat := euler_rotation_matrix(rotation_degrees)
	// for an orthonormal rotation basis, r^-1 = r^t
	return l.matrix_mul_vector(l.transpose(rotation_mat), vector)
}

ray_intersects_sphere :: proc(sphere: Sphere, origin, dir: rl.Vector3) -> Intersection {
	k := origin - sphere
	b := 2 * l.dot(dir, k)
	c := m.pow(l.length(k), 2) - m.pow(sphere.radius, 2)
	discriminant := m.pow(b, 2) - 4 * c
	result := NO_INTERSECTION
	if discriminant >= 0 {
		root := m.sqrt(discriminant)
		distance := (-b - root) / 2
		if distance >= 0 {
			normal := l.normalize((origin + dir * distance) - sphere)
			local_normal := world_to_local_vector(sphere.rotation, normal)
			uv: rl.Vector2
			switch sphere.uv_projection {
			case .ORTHOGRAPHIC:
				uv = rl.Vector2{0.5 + local_normal.y * 0.5, 0.5 - local_normal.z * 0.5}
			case .EQUIRECTANGULAR:
				// use local y as the pole axis; longitude wraps around the xz plane
				uv = rl.Vector2 {
					0.5 + m.atan2(local_normal.y, local_normal.x) / (m.PI),
					m.acos(m.max(-1, m.min(1, local_normal.z))) / m.PI,
				}
			}
			result = Intersection{origin, dir, normal, uv, distance}
		}
	}

	return result
}

ray_intersects_surface :: proc(surface: Surface, origin, dir: rl.Vector3) -> Intersection {
	denominator := l.dot(surface.dir, dir)

	if denominator == 0 {
		return NO_INTERSECTION
	}

	distance := -l.dot(surface.dir, origin - surface) / denominator

	if distance <= 0 {
		return NO_INTERSECTION
	}

	normal := l.normalize(surface.dir)
	reference_axis := rl.Vector3{0, 0, 1}

	if m.abs(normal.z) > 0.999 {
		reference_axis = rl.Vector3{0, 1, 0}
	}

	tangent := l.normalize(l.cross(reference_axis, normal))
	bitangent := l.cross(normal, tangent)
	relative_point := origin + dir * distance - surface
	uv := rl.Vector2{l.dot(relative_point, tangent), l.dot(relative_point, bitangent)}

	return Intersection{origin, dir, normal, uv, distance}
}

matrix3_replace_column :: proc(base: l.Matrix3f32, column: int, values: [3]f32) -> l.Matrix3f32 {
	result := base
	for row in 0 ..< 3 {
		result[row, column] = values[row]
	}
	return result
}

ray_intersects_triangle :: proc(triangle: Triangle, origin, dir: rl.Vector3) -> Intersection {
	// "fundamentals of computer graphics", chapter 4
	a, b, c := triangle.pos[0], triangle.pos[1], triangle.pos[2]
	bma := b - a
	cma := c - a

	// odinfmt: disable
	coef := l.Matrix3f32 {
		dir.x, -bma.x, -cma.x,
		dir.y, -bma.y, -cma.y,
		dir.z, -bma.z, -cma.z,
	}
	rhs := [3]f32{a.x - origin.x, a.y - origin.y, a.z - origin.z}
	det := l.matrix3x3_determinant(coef)
	if m.abs(det) <= 1e-8 * l.length(bma) * l.length(cma) {
		return NO_INTERSECTION
	}

	inv_det := 1 / det
	t_coef := matrix3_replace_column(coef, 0, rhs)
	beta_coef := matrix3_replace_column(coef, 1, rhs)
	gamma_coef := matrix3_replace_column(coef, 2, rhs)
	// odinfmt: enable
	t := l.matrix3x3_determinant(t_coef) * inv_det
	beta := l.matrix3x3_determinant(beta_coef) * inv_det
	gamma := l.matrix3x3_determinant(gamma_coef) * inv_det
	alpha := 1 - beta - gamma

	if t <= 0 {
		return NO_INTERSECTION
	}

	if alpha < 0 || beta < 0 || gamma < 0 {
		return NO_INTERSECTION
	}

	normal := l.normalize(l.cross(bma, cma))
	uv := rl.Vector2{beta, gamma}
	return Intersection{origin, dir, normal, uv, t}
}

ray_intersects :: proc {
	ray_intersects_sphere,
	ray_intersects_surface,
	ray_intersects_triangle,
}

material_of :: proc(object: GameObjectPtr) -> Material {
	material: Material = {
		phong_exp    = 100,
		reflectivity = 0,
		shader       = Plain_Color_Shader{rl.BLACK},
	}

	switch v in object {
	case ^Sphere:
		material = v.mat
	case ^Surface:
		material = v.mat
	case ^Triangle:
		material = v.mat
	}
	return material
}

cast_ray :: proc(origin, dir: rl.Vector3, limit: f32) -> (GameObjectPtr, Intersection) {
	nearest_ptr: GameObjectPtr = nil
	nearest := NO_INTERSECTION

	for &sp in spheres {
		i := ray_intersects(sp, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &sp
			nearest = i
		}
	}

	for &su in surfaces {
		i := ray_intersects(su, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &su
			nearest = i
		}
	}

	for &tr in triangles {
		i := ray_intersects(tr, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &tr
			nearest = i
		}
	}

	if limit != -1 && limit < nearest.dist {
		nearest_ptr = nil
		nearest = NO_INTERSECTION
	}

	return nearest_ptr, nearest
}

// TODO: cylinders and cones
// TODO: triangle/polygon support
// TODO: OBJ support
