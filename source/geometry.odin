package game

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

Intersection :: struct {
	origin, dir, normal: rl.Vector3,
	uv:                  rl.Vector2,
	dist:                f32,
	tangent, bitangent:  rl.Vector3,
}

NO_INTERSECTION :: Intersection {
	dist = -1,
}

GameObject :: rl.Vector3

Surface :: struct {
	using _:            GameObject,
	mat:                Material,
	dir:                rl.Vector3,
	tangent, bitangent: rl.Vector3,
}

Triangle :: struct {
	pos:                          [3]rl.Vector3,
	mat:                          Material,
	edge_b, edge_c, normal:       rl.Vector3,
	edge_b_length, edge_c_length: f32,
}

Cone :: struct {
	using _:         GameObject,
	mat:             Material,
	radius, height:  f32,
	rotation:        rl.Vector3,
	rotation_matrix: l.Matrix3f32,
}

Cube :: struct {
	using _:         GameObject,
	mat:             Material,
	size:            rl.Vector3,
	rotation:        rl.Vector3,
	rotation_matrix: l.Matrix3f32,
}

Sphere :: struct {
	using _:         GameObject,
	mat:             Material,
	radius:          f32,
	rotation:        rl.Vector3, // euler angles in degrees.
	uv_projection:   Sphere_UV_Projection,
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
	// the local-to-world rotation order is z-y-x.
	return l.matrix3_from_euler_angles(rotation.z, rotation.y, rotation.x, .ZYX)
}

local_to_world_vector :: proc(rotation_degrees, vector: rl.Vector3) -> rl.Vector3 {
	rotation_mat := euler_rotation_matrix(rotation_degrees)
	return l.matrix_mul_vector(rotation_mat, vector)
}

world_to_local_vector :: proc(rotation_degrees, vector: rl.Vector3) -> rl.Vector3 {
	rotation_mat := euler_rotation_matrix(rotation_degrees)
	// for an orthonormal rotation matrix, the inverse equals the transpose.
	return l.matrix_mul_vector(l.transpose(rotation_mat), vector)
}

// the overlapping two-hemisphere projection of a unit normal.
orthographic_uv :: proc(normal: rl.Vector3) -> rl.Vector2 {
	return rl.Vector2{0.5 + normal.y * 0.5, 0.5 - normal.z * 0.5}
}

// a checkerboard material picks its own unwrap on a sphere.
// other shaders keep the sphere object projection.
sphere_uv_projection_for :: proc(sphere: Sphere) -> Sphere_UV_Projection {
	result := sphere.uv_projection

	#partial switch shader in sphere.mat.shader {
	case Checkerboard_Shader:
		result = shader.projection
	}

	return result
}

// a checkerboard material picks its own unwrap on a cone side.
// other shaders keep the azimuth and height unwrap.
// the cap keeps the flat disc uv for both projections.
cone_side_uv :: proc(
	point, normal: rl.Vector3,
	height: f32,
	projection: Sphere_UV_Projection,
) -> rl.Vector2 {
	result := rl.Vector2{0.5 + m.atan2(point.y, point.x) / (2 * m.PI), point.z / height}

	if projection == .ORTHOGRAPHIC {
		result = orthographic_uv(normal)
	}

	return result
}

cone_uv_projection_for :: proc(cone: Cone) -> Sphere_UV_Projection {
	result := Sphere_UV_Projection.EQUIRECTANGULAR

	#partial switch shader in cone.mat.shader {
	case Checkerboard_Shader:
		result = shader.projection
	}

	return result
}

equirectangular_uv :: proc(direction: rl.Vector3) -> rl.Vector2 {
	normal := l.normalize(direction)
	return rl.Vector2 {
		0.5 + m.atan2(normal.y, normal.x) / (2 * m.PI),
		m.acos(m.max(-1, m.min(1, normal.z))) / m.PI,
	}
}

sphere_uv_basis :: proc(
	n: rl.Vector3,
	projection: Sphere_UV_Projection,
) -> (
	tangent, bitangent: rl.Vector3,
) {
	u_gradient, v_gradient: rl.Vector3
	switch projection {
	case .ORTHOGRAPHIC:
		u_gradient = rl.Vector3{0, 1, 0} - n.y * n
		v_gradient = rl.Vector3{0, 0, -1} + n.z * n
	case .EQUIRECTANGULAR:
		radial := m.sqrt(n.x * n.x + n.y * n.y)
		if radial > 1e-6 {
			u_gradient = rl.Vector3{-n.y, n.x, 0}
			v_gradient = rl.Vector3{n.z * n.x / radial, n.z * n.y / radial, -radial}
		} else {
			u_gradient = rl.Vector3{0, 1, 0}
			v_gradient = rl.Vector3{0, 0, -1}
		}
	}

	if l.length(u_gradient) <= 1e-6 {
		reference := rl.Vector3{1, 0, 0}
		if m.abs(n.x) > 0.9 {
			reference = rl.Vector3{0, 1, 0}
		}
		u_gradient = reference - l.dot(reference, n) * n
	}
	tangent = l.normalize(u_gradient)
	v_gradient -= l.dot(v_gradient, n) * n
	v_gradient -= l.dot(v_gradient, tangent) * tangent
	if l.length(v_gradient) <= 1e-6 {
		v_gradient = l.cross(tangent, n)
	}
	bitangent = l.normalize(v_gradient)
	return
}

compile_scene :: proc() {
	init_scene_objects()

	// use explicit addresses. the debug dynamic library can update copies in reference loops.
	for i in 0 ..< sphere_count {
		sp := &spheres[i]
		sp.rotation_matrix = euler_rotation_matrix(sp.rotation)
	}

	for i in 0 ..< surface_count {
		su := &surfaces[i]
		normal := l.normalize(su.dir)
		reference_axis := rl.Vector3{0, 0, 1}
		if m.abs(normal.z) > 0.999 {
			reference_axis = rl.Vector3{0, 1, 0}
		}
		su.tangent = l.normalize(l.cross(reference_axis, normal))
		su.bitangent = l.cross(normal, su.tangent)
	}

	for i in 0 ..< triangle_count {
		tr := &triangles[i]
		tr.edge_b = tr.pos[1] - tr.pos[0]
		tr.edge_c = tr.pos[2] - tr.pos[0]
		tr.edge_b_length = l.length(tr.edge_b)
		tr.edge_c_length = l.length(tr.edge_c)
		tr.normal = l.normalize(l.cross(tr.edge_b, tr.edge_c))
	}

	for i in 0 ..< cone_count {
		co := &cones[i]
		co.rotation_matrix = euler_rotation_matrix(co.rotation)
	}

	for i in 0 ..< cube_count {
		cu := &cubes[i]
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
			projection := sphere_uv_projection_for(sphere)
			uv: rl.Vector2
			switch projection {
			case .ORTHOGRAPHIC:
				uv = orthographic_uv(local_normal)
			case .EQUIRECTANGULAR:
				uv = equirectangular_uv(local_normal)
			}
			local_tangent, local_bitangent := sphere_uv_basis(local_normal, projection)
			tangent := l.matrix_mul_vector(sphere.rotation_matrix, local_tangent)
			bitangent := l.matrix_mul_vector(sphere.rotation_matrix, local_bitangent)
			result = Intersection{origin, dir, normal, uv, distance, tangent, bitangent}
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
	uv := rl.Vector2 {
		l.dot(relative_point, surface.tangent),
		l.dot(relative_point, surface.bitangent),
	}

	return Intersection{origin, dir, normal, uv, distance, surface.tangent, surface.bitangent}
}

matrix3_replace_column :: proc(base: l.Matrix3f32, column: int, values: [3]f32) -> l.Matrix3f32 {
	result := base
	for row in 0 ..< 3 {
		result[row, column] = values[row]
	}
	return result
}

ray_intersects_triangle :: proc(triangle: Triangle, origin, dir: rl.Vector3) -> Intersection {
	// "fundamentals of computer graphics", chapter 4.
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
	tangent := l.normalize(triangle.edge_b)
	bitangent := triangle.edge_c - l.dot(triangle.edge_c, tangent) * tangent
	bitangent = l.normalize(bitangent)
	return Intersection{origin, dir, normal, uv, t, tangent, bitangent}
}

ray_intersects_cone :: proc(cone: Cone, origin, dir: rl.Vector3) -> Intersection {
	if cone.radius <= 0 || cone.height <= 0 {
		return NO_INTERSECTION
	}

	local_origin := l.matrix_mul_vector(l.transpose(cone.rotation_matrix), origin - cone)
	local_dir := l.matrix_mul_vector(l.transpose(cone.rotation_matrix), dir)
	slope := cone.radius / cone.height
	slope_squared := slope * slope

	// near the apex, cancellation in the discriminant can move the hit inside the cone.
	// the move can be larger than the shadow bias.
	ox, oy := f64(local_origin.x), f64(local_origin.y)
	dx, dy, dz := f64(local_dir.x), f64(local_dir.y), f64(local_dir.z)
	h := f64(cone.height) - f64(local_origin.z)
	k := f64(slope_squared)
	a := dx * dx + dy * dy - k * dz * dz
	b := 2 * (ox * dx + oy * dy + k * h * dz)
	c := ox * ox + oy * oy - k * h * h

	side_t: f32 = -1
	if m.abs(a) <= 1e-8 {
		if m.abs(b) > 1e-8 {
			t := f32(-c / b)
			z := local_origin.z + t * local_dir.z
			if t > 0 && z >= 0 && z <= cone.height {
				side_t = t
			}
		}
	} else {
		discriminant := b * b - 4 * a * c
		if discriminant >= 0 {
			sqrt_discriminant := m.sqrt(discriminant)
			roots := [2]f32 {
				f32((-b - sqrt_discriminant) / (2 * a)),
				f32((-b + sqrt_discriminant) / (2 * a)),
			}
			for t in roots {
				z := local_origin.z + t * local_dir.z
				if t > 0 && z >= 0 && z <= cone.height && (side_t < 0 || t < side_t) {
					side_t = t
				}
			}
		}
	}

	hit_t := side_t
	local_normal: rl.Vector3
	local_tangent, local_bitangent: rl.Vector3
	uv: rl.Vector2
	if side_t > 0 {
		local_point := local_origin + side_t * local_dir
		local_bitangent = rl.Vector3{0, 0, 1}
		local_tangent = rl.Vector3{-local_point.y, local_point.x, 0}
		if l.length(local_tangent) > 1e-8 {
			local_tangent = l.normalize(local_tangent)
		} else {
			local_tangent = rl.Vector3{1, 0, 0}
		}
		normal_candidate := rl.Vector3 {
			local_point.x,
			local_point.y,
			slope_squared * (cone.height - local_point.z),
		}
		if l.length(normal_candidate) > 1e-8 {
			local_normal = l.normalize(normal_candidate)
		} else {
			local_normal = rl.Vector3{0, 0, 1}
		}
		local_bitangent = rl.Vector3{0, 0, 1} - local_normal.z * local_normal
		if l.length(local_bitangent) > 1e-8 {
			local_bitangent = l.normalize(local_bitangent)
		} else {
			local_bitangent = l.normalize(l.cross(local_normal, local_tangent))
		}
		uv = cone_side_uv(local_point, local_normal, cone.height, cone_uv_projection_for(cone))
	}

	if local_dir.z != 0 {
		cap_t := -local_origin.z / local_dir.z
		cap_point := local_origin + cap_t * local_dir
		if cap_t > 0 &&
		   cap_point.x * cap_point.x + cap_point.y * cap_point.y <= cone.radius * cone.radius &&
		   (hit_t < 0 || cap_t < hit_t) {
			hit_t = cap_t
			local_normal = rl.Vector3{0, 0, -1}
			local_tangent = rl.Vector3{1, 0, 0}
			local_bitangent = rl.Vector3{0, 1, 0}
			uv = rl.Vector2 {
				0.5 + cap_point.x / (2 * cone.radius),
				0.5 + cap_point.y / (2 * cone.radius),
			}
		}
	}

	if hit_t <= 0 {
		return NO_INTERSECTION
	}

	world_normal := l.matrix_mul_vector(cone.rotation_matrix, local_normal)
	tangent := l.matrix_mul_vector(cone.rotation_matrix, local_tangent)
	bitangent := l.matrix_mul_vector(cone.rotation_matrix, local_bitangent)
	return Intersection{origin, dir, world_normal, uv, hit_t, tangent, bitangent}
}

ray_intersects_cube :: proc(cube: Cube, origin, dir: rl.Vector3) -> Intersection {
	if cube.size.x <= 0 || cube.size.y <= 0 || cube.size.z <= 0 {
		return NO_INTERSECTION
	}

	local_origin := l.matrix_mul_vector(l.transpose(cube.rotation_matrix), origin - cube)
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
	local_tangent, local_bitangent := rl.Vector3{1, 0, 0}, rl.Vector3{0, 1, 0}
	if hit_axis == 0 {
		uv = rl.Vector2{local_point.y / cube.size.y + 0.5, local_point.z / cube.size.z + 0.5}
		local_tangent, local_bitangent = rl.Vector3{0, 1, 0}, rl.Vector3{0, 0, 1}
	} else if hit_axis == 1 {
		uv = rl.Vector2{local_point.x / cube.size.x + 0.5, local_point.z / cube.size.z + 0.5}
		local_bitangent = rl.Vector3{0, 0, 1}
	}
	world_normal := l.matrix_mul_vector(cube.rotation_matrix, local_normal)
	tangent := l.matrix_mul_vector(cube.rotation_matrix, local_tangent)
	bitangent := l.matrix_mul_vector(cube.rotation_matrix, local_bitangent)
	return Intersection{origin, dir, world_normal, uv, hit_t, tangent, bitangent}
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

// a zero cull mask keeps the full scene for shadows and reflections.
Cull_Mask :: struct {
	sphere:   [SCENE_MAX_PER_KIND]bool,
	surface:  [SCENE_MAX_PER_KIND]bool,
	triangle: [SCENE_MAX_PER_KIND]bool,
	cone:     [SCENE_MAX_PER_KIND]bool,
	cube:     [SCENE_MAX_PER_KIND]bool,
}

no_culling: Cull_Mask

raycast_objects :: proc(
	objects: []$T,
	skip: []bool,
	origin, dir: rl.Vector3,
	limit: f32,
	any_hit: bool,
	nearest_ptr: ^GameObjectPtr,
	nearest: ^Intersection,
) {
	if any_hit && nearest_ptr^ != nil {
		return
	}

	for &object, i in objects {
		if skip[i] {
			continue
		}

		hit := ray_intersects(object, origin, dir)
		if hit.dist < 0 {
			continue
		}

		if any_hit {
			if limit == -1 || hit.dist < limit {
				nearest_ptr^ = &object
				nearest^ = hit
				return
			}
			continue
		}

		if nearest_ptr^ == nil || hit.dist < nearest^.dist {
			nearest_ptr^ = &object
			nearest^ = hit
		}
	}
}

cast_ray :: proc(
	origin, dir: rl.Vector3,
	limit: f32,
	any_hit := false,
	mask: ^Cull_Mask = nil,
) -> (
	GameObjectPtr,
	Intersection,
) {
	nearest_ptr: GameObjectPtr = nil
	nearest := NO_INTERSECTION
	mask := mask if mask != nil else &no_culling

	raycast_objects(
		spheres[:sphere_count],
		mask.sphere[:sphere_count],
		origin,
		dir,
		limit,
		any_hit,
		&nearest_ptr,
		&nearest,
	)
	raycast_objects(
		surfaces[:surface_count],
		mask.surface[:surface_count],
		origin,
		dir,
		limit,
		any_hit,
		&nearest_ptr,
		&nearest,
	)
	raycast_objects(
		triangles[:triangle_count],
		mask.triangle[:triangle_count],
		origin,
		dir,
		limit,
		any_hit,
		&nearest_ptr,
		&nearest,
	)
	raycast_objects(cones[:cone_count], mask.cone[:cone_count], origin, dir, limit, any_hit, &nearest_ptr, &nearest)
	raycast_objects(cubes[:cube_count], mask.cube[:cube_count], origin, dir, limit, any_hit, &nearest_ptr, &nearest)

	if any_hit {
		return nearest_ptr, nearest
	}

	if limit != -1 && limit < nearest.dist {
		nearest_ptr = nil
		nearest = NO_INTERSECTION
	}

	return nearest_ptr, nearest
}

ray_occluded :: proc(origin, dir: rl.Vector3, limit: f32) -> bool {
	object, _ := cast_ray(origin, dir, limit, true)
	return object != nil
}

// todo: add cylinders and cones.
// todo: add triangle and polygon support.
// todo: add obj file support.
