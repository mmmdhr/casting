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
	tangent, bitangent: rl.Vector3,
}

Triangle :: struct {
	pos: [3]rl.Vector3,
	mat: Material,
	edge_b, edge_c, normal: rl.Vector3,
	edge_b_length, edge_c_length: f32,
}

Cone :: struct {
	using _: GameObject,
	mat: Material,
	radius, height: f32,
	rotation: rl.Vector3,
	rotation_matrix: l.Matrix3f32,
}

Cube :: struct {
	using _: GameObject,
	mat: Material,
	size: rl.Vector3,
	rotation: rl.Vector3,
	rotation_matrix: l.Matrix3f32,
}

Sphere :: struct {
	using _:       GameObject,
	mat:           Material,
	radius:        f32,
	rotation:      rl.Vector3, // euler angles in degrees
	uv_projection: Sphere_UV_Projection,
	rotation_matrix: l.Matrix3f32,
}

Sphere_UV_Projection :: enum {
	ORTHOGRAPHIC,
	EQUIRECTANGULAR,
}

GameObjectPtr :: union {
	^Sphere,
	^Surface,
	^Triangle,
	^Cone,
	^Cube,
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

compile_scene :: proc() {
	for &sp in spheres {
		sp.rotation_matrix = euler_rotation_matrix(sp.rotation)
	}
	for &su in surfaces {
		normal := l.normalize(su.dir)
		reference_axis := rl.Vector3{0, 0, 1}
		if m.abs(normal.z) > 0.999 {
			reference_axis = rl.Vector3{0, 1, 0}
		}
		su.tangent = l.normalize(l.cross(reference_axis, normal))
		su.bitangent = l.cross(normal, su.tangent)
	}
	for &tr in triangles {
		tr.edge_b = tr.pos[1] - tr.pos[0]
		tr.edge_c = tr.pos[2] - tr.pos[0]
		tr.edge_b_length = l.length(tr.edge_b)
		tr.edge_c_length = l.length(tr.edge_c)
		tr.normal = l.normalize(l.cross(tr.edge_b, tr.edge_c))
	}
	for &co in cones {
		co.rotation_matrix = euler_rotation_matrix(co.rotation)
	}
	for &cu in cubes {
		cu.rotation_matrix = euler_rotation_matrix(cu.rotation)
	}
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
			local_normal := l.matrix_mul_vector(l.transpose(sphere.rotation_matrix), normal)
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
	relative_point := origin + dir * distance - surface
	uv := rl.Vector2{l.dot(relative_point, surface.tangent), l.dot(relative_point, surface.bitangent)}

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
	a := triangle.pos[0]
	bma := triangle.edge_b
	cma := triangle.edge_c

	// odinfmt: disable
	coef := l.Matrix3f32 {
		dir.x, -bma.x, -cma.x,
		dir.y, -bma.y, -cma.y,
		dir.z, -bma.z, -cma.z,
	}
	rhs := [3]f32{a.x - origin.x, a.y - origin.y, a.z - origin.z}
	det := l.matrix3x3_determinant(coef)
	if m.abs(det) <= 1e-8 * triangle.edge_b_length * triangle.edge_c_length {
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

	normal := triangle.normal
	uv := rl.Vector2{beta, gamma}
	return Intersection{origin, dir, normal, uv, t}
}

ray_intersects_cone :: proc(cone: Cone, origin, dir: rl.Vector3) -> Intersection {
	if cone.radius <= 0 || cone.height <= 0 {
		return NO_INTERSECTION
	}

	local_origin := l.matrix_mul_vector(l.transpose(cone.rotation_matrix), origin-cone)
	local_dir := l.matrix_mul_vector(l.transpose(cone.rotation_matrix), dir)
	slope := cone.radius / cone.height
	slope_squared := slope * slope
	height_from_apex := cone.height - local_origin.z

	a := local_dir.x*local_dir.x + local_dir.y*local_dir.y - slope_squared*local_dir.z*local_dir.z
	b := 2 * (
		local_origin.x*local_dir.x +
		local_origin.y*local_dir.y +
		slope_squared*height_from_apex*local_dir.z
	)
	c := local_origin.x*local_origin.x + local_origin.y*local_origin.y -
	     slope_squared*height_from_apex*height_from_apex

	side_t: f32 = -1
	if m.abs(a) <= 1e-8 {
		if m.abs(b) > 1e-8 {
			t := -c / b
			z := local_origin.z + t*local_dir.z
			if t > 0 && z >= 0 && z <= cone.height {
				side_t = t
			}
		}
	} else {
		discriminant := b*b - 4*a*c
		if discriminant >= 0 {
			sqrt_discriminant := m.sqrt(discriminant)
			roots := [2]f32{(-b - sqrt_discriminant) / (2 * a), (-b + sqrt_discriminant) / (2 * a)}
			for t in roots {
				z := local_origin.z + t*local_dir.z
				if t > 0 && z >= 0 && z <= cone.height && (side_t < 0 || t < side_t) {
					side_t = t
				}
			}
		}
	}

	hit_t := side_t
	local_normal: rl.Vector3
	uv: rl.Vector2
	if side_t > 0 {
		local_point := local_origin + side_t*local_dir
		normal_candidate := rl.Vector3{
			local_point.x,
			local_point.y,
			slope_squared * (cone.height - local_point.z),
		}
		if l.length(normal_candidate) > 1e-8 {
			local_normal = l.normalize(normal_candidate)
		} else {
			local_normal = rl.Vector3{0, 0, 1}
		}
		uv = rl.Vector2{
			0.5 + m.atan2(local_point.y, local_point.x) / (2 * m.PI),
			local_point.z / cone.height,
		}
	}

	if local_dir.z != 0 {
		cap_t := -local_origin.z / local_dir.z
		cap_point := local_origin + cap_t*local_dir
		if cap_t > 0 && cap_point.x*cap_point.x+cap_point.y*cap_point.y <= cone.radius*cone.radius &&
		   (hit_t < 0 || cap_t < hit_t) {
			hit_t = cap_t
			local_normal = rl.Vector3{0, 0, -1}
			uv = rl.Vector2{
				0.5 + cap_point.x/(2*cone.radius),
				0.5 + cap_point.y/(2*cone.radius),
			}
		}
	}

	if hit_t <= 0 {
		return NO_INTERSECTION
	}

	world_normal := l.matrix_mul_vector(cone.rotation_matrix, local_normal)
	return Intersection{origin, dir, world_normal, uv, hit_t}
}

ray_intersects_cube :: proc(cube: Cube, origin, dir: rl.Vector3) -> Intersection {
	if cube.size.x <= 0 || cube.size.y <= 0 || cube.size.z <= 0 {
		return NO_INTERSECTION
	}

	local_origin := l.matrix_mul_vector(l.transpose(cube.rotation_matrix), origin-cube)
	local_dir := l.matrix_mul_vector(l.transpose(cube.rotation_matrix), dir)
	half_size := cube.size / 2
	t_min: f32 = -1e30
	t_max: f32 = 1e30
	near_axis := -1
	near_sign: f32 = 0
	far_axis := -1
	far_sign: f32 = 0
	for axis in 0 ..< 3 {
		o := local_origin[axis]
		d := local_dir[axis]
		h := half_size[axis]
		if m.abs(d) <= 1e-8 {
			if o < -h || o > h {
				return NO_INTERSECTION
			}
			continue
		}
		t1 := (-h - o) / d
		t2 := (h - o) / d
		sign1, sign2: f32 = -1, 1
		if t1 > t2 {
			t1, t2 = t2, t1
			sign1, sign2 = sign2, sign1
		}
		if t1 > t_min {
			t_min, near_axis, near_sign = t1, axis, sign1
		}
		if t2 < t_max {
			t_max, far_axis, far_sign = t2, axis, sign2
		}
		if t_min > t_max {
			return NO_INTERSECTION
		}
	}
	hit_t, hit_axis, hit_sign := t_min, near_axis, near_sign
	if hit_t <= 0 {
		hit_t, hit_axis, hit_sign = t_max, far_axis, far_sign
	}
	if hit_t <= 0 || hit_axis < 0 {
		return NO_INTERSECTION
	}
	local_point := local_origin + local_dir * hit_t
	local_normal := rl.Vector3{}
	local_normal[hit_axis] = hit_sign
	uv := rl.Vector2{local_point.x / cube.size.x + 0.5, local_point.y / cube.size.y + 0.5}
	if hit_axis == 0 {
		uv = rl.Vector2{local_point.y / cube.size.y + 0.5, local_point.z / cube.size.z + 0.5}
	} else if hit_axis == 1 {
		uv = rl.Vector2{local_point.x / cube.size.x + 0.5, local_point.z / cube.size.z + 0.5}
	}
	world_normal := l.matrix_mul_vector(cube.rotation_matrix, local_normal)
	return Intersection{origin, dir, world_normal, uv, hit_t}
}

ray_intersects :: proc {
	ray_intersects_sphere,
	ray_intersects_surface,
	ray_intersects_triangle,
	ray_intersects_cone,
	ray_intersects_cube,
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
	case ^Cone:
		material = v.mat
	case ^Cube:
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

	for &co in cones {
		i := ray_intersects(co, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &co
			nearest = i
		}
	}

	for &cu in cubes {
		i := ray_intersects(cu, origin, dir)
		if i.dist >= 0 && (nearest_ptr == nil || i.dist < nearest.dist) {
			nearest_ptr = &cu
			nearest = i
		}
	}

	if limit != -1 && limit < nearest.dist {
		nearest_ptr = nil
		nearest = NO_INTERSECTION
	}

	return nearest_ptr, nearest
}

ray_occluded :: proc(origin, dir: rl.Vector3, limit: f32) -> bool {
	for sp in spheres {
		i := ray_intersects(sp, origin, dir)
		if i.dist >= 0 && (limit == -1 || i.dist < limit) {
			return true
		}
	}
	for su in surfaces {
		i := ray_intersects(su, origin, dir)
		if i.dist >= 0 && (limit == -1 || i.dist < limit) {
			return true
		}
	}
	for tr in triangles {
		i := ray_intersects(tr, origin, dir)
		if i.dist >= 0 && (limit == -1 || i.dist < limit) {
			return true
		}
	}
	for co in cones {
		i := ray_intersects(co, origin, dir)
		if i.dist >= 0 && (limit == -1 || i.dist < limit) {
			return true
		}
	}
	for cu in cubes {
		i := ray_intersects(cu, origin, dir)
		if i.dist >= 0 && (limit == -1 || i.dist < limit) {
			return true
		}
	}
	return false
}

// TODO: cylinders and cones
// TODO: triangle/polygon support
// TODO: OBJ support
