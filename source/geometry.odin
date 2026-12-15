package game

import m "core:math"
import l "core:math/linalg"
import "core:strconv"
import "core:strings"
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

// one mesh face stores zero-based indices. an absent uv or
// normal index is -1. the vertex lists stay in local space.
Mesh_Face :: struct {
	vert: [3]int,
	uv:   [3]int,
	norm: [3]int,
}

// a mesh from an obj file. the lists use the default allocator.
// the inspector owns the lists while the mesh is in the scene.
Mesh :: struct {
	using _:         GameObject,
	mat:             Material,
	rotation:        rl.Vector3,
	scale:           rl.Vector3,
	rotation_matrix: l.Matrix3f32,
	// owned obj source path. a scene file stores the path, not the lists.
	source_path:     string,
	accel:           Mesh_Accel,
	verts:           [dynamic]rl.Vector3,
	uvs:             [dynamic]rl.Vector2,
	norms:           [dynamic]rl.Vector3,
	faces:           [dynamic]Mesh_Face,
}

OBJ_MAX_VERTS :: 65536
OBJ_MAX_UVS :: 65536
OBJ_MAX_NORMS :: 65536
OBJ_MAX_FACES :: 65536
OBJ_MAX_FILE_SIZE :: 16777216

GameObjectPtr :: union {
	^Sphere,
	^Surface,
	^Triangle,
	^Cone,
	^Cube,
	^Mesh,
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
		// the back hemisphere mirrors u, so its u direction flips too.
		if n.x < 0 {
			u_gradient = -u_gradient
		}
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

	for i in 0 ..< mesh_count {
		me := &meshes[i]
		me.rotation_matrix = euler_rotation_matrix(me.rotation)
		mesh_compile_accel(me)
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
				// the back hemisphere is seen from the opposite side, so
				// mirror its u or texture text reads backwards from behind.
				if local_normal.x < 0 {
					uv.x = 1 - uv.x
				}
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

// free the owned lists of one mesh. the mesh value stays usable
// as an empty mesh after the call.
mesh_free_data :: proc(mesh: ^Mesh) {
	if mesh == nil {
		return
	}

	if mesh.verts != nil {
		delete(mesh.verts)
	}
	if mesh.uvs != nil {
		delete(mesh.uvs)
	}
	if mesh.norms != nil {
		delete(mesh.norms)
	}
	if mesh.faces != nil {
		delete(mesh.faces)
	}
	delete(mesh.source_path)
	mesh_accel_free(&mesh.accel)
	mesh.verts = nil
	mesh.uvs = nil
	mesh.norms = nil
	mesh.faces = nil
	mesh.source_path = ""
}

mesh_world_pos :: proc(mesh: Mesh, local: rl.Vector3) -> rl.Vector3 {
	scaled := rl.Vector3{local.x * mesh.scale.x, local.y * mesh.scale.y, local.z * mesh.scale.z}
	return rl.Vector3{mesh.x, mesh.y, mesh.z} + l.matrix_mul_vector(mesh.rotation_matrix, scaled)
}

mesh_world_normal :: proc(mesh: Mesh, local: rl.Vector3) -> rl.Vector3 {
	if mesh.scale.x == 0 || mesh.scale.y == 0 || mesh.scale.z == 0 {
		return l.matrix_mul_vector(mesh.rotation_matrix, local)
	}

	// a nonuniform scale turns a normal by the inverse scale
	// first, then by the rotation.
	unscaled := rl.Vector3{local.x / mesh.scale.x, local.y / mesh.scale.y, local.z / mesh.scale.z}
	return l.matrix_mul_vector(mesh.rotation_matrix, unscaled)
}

// test the mesh faces in order. this is the reference path:
// a large mesh costs one face test per ray, and the nearest
// hit by distance wins. cast_ray uses the bvh in mesh_accel
// for compiled meshes instead.
ray_intersects_mesh_linear :: proc(mesh: Mesh, origin, dir: rl.Vector3) -> Intersection {
	result := NO_INTERSECTION

	for face in mesh.faces {
		pos0 := mesh_world_pos(mesh, mesh.verts[face.vert[0]])
		pos1 := mesh_world_pos(mesh, mesh.verts[face.vert[1]])
		pos2 := mesh_world_pos(mesh, mesh.verts[face.vert[2]])
		triangle := Triangle{pos = {pos0, pos1, pos2}}
		triangle.edge_b = pos1 - pos0
		triangle.edge_c = pos2 - pos0
		triangle.edge_b_length = l.length(triangle.edge_b)
		triangle.edge_c_length = l.length(triangle.edge_c)
		if triangle.edge_b_length <= 1e-12 || triangle.edge_c_length <= 1e-12 {
			continue
		}
		cross_value := l.cross(triangle.edge_b, triangle.edge_c)
		if l.length(cross_value) <= 1e-12 {
			continue
		}
		triangle.normal = l.normalize(cross_value)

		hit := ray_intersects_triangle(triangle, origin, dir)
		if hit.dist < 0 || (result.dist >= 0 && hit.dist >= result.dist) {
			continue
		}

		// the triangle uv holds beta and gamma. alpha follows.
		beta := hit.uv.x
		gamma := hit.uv.y
		alpha := 1 - beta - gamma

		if face.uv[0] >= 0 && face.uv[1] >= 0 && face.uv[2] >= 0 {
			hit.uv = mesh.uvs[face.uv[0]] * alpha + mesh.uvs[face.uv[1]] * beta + mesh.uvs[face.uv[2]] * gamma
		}

		// without a full set of normals, the face normal stays.
		// without uv data, the barycentric uv stays, like the
		// plain triangle object.
		if face.norm[0] >= 0 && face.norm[1] >= 0 && face.norm[2] >= 0 {
			normal_value := mesh_world_normal(mesh, mesh.norms[face.norm[0]]) * alpha +
				mesh_world_normal(mesh, mesh.norms[face.norm[1]]) * beta +
				mesh_world_normal(mesh, mesh.norms[face.norm[2]]) * gamma
			if l.length(normal_value) > 1e-12 {
				hit.normal = l.normalize(normal_value)
			}
		}

		result = hit
	}

	return result
}

// public mesh test for by-value copies (inspector draft
// picking, uncompiled meshes). a copy may carry a different
// transform than the compiled mesh, so this always runs the
// linear scan. the bvh path is only used from cast_ray on
// the live mesh.
ray_intersects_mesh :: proc(mesh: Mesh, origin, dir: rl.Vector3) -> Intersection {
	return ray_intersects_mesh_linear(mesh, origin, dir)
}

obj_resolve_index :: proc(text: string, count: int) -> (index: int, ok: bool) {
	if text == "" {
		return -1, true
	}

	value, parsed := strconv.parse_int(text)
	if !parsed || value == 0 {
		return -1, false
	}

	if value > 0 {
		index = value - 1
	} else {
		index = count + value
	}

	return index, index >= 0 && index < count
}

// parse one face corner. the forms are v, v/vt, v//vn, and
// v/vt/vn. a missing part gives index -1.
obj_parse_corner :: proc(text: string, mesh: Mesh) -> (corner: [3]int, ok: bool) {
	corner = {-1, -1, -1}
	parts: [3]string
	part_count := 0
	start := 0

	for i in 0 ..= len(text) {
		if i == len(text) || text[i] == '/' {
			if part_count >= 3 {
				return corner, false
			}
			parts[part_count] = text[start:i]
			part_count += 1
			start = i + 1
		}
	}

	vert_index, vert_ok := obj_resolve_index(parts[0], len(mesh.verts))
	if !vert_ok || vert_index < 0 {
		return corner, false
	}
	corner[0] = vert_index

	if part_count > 1 {
		uv_index, uv_ok := obj_resolve_index(parts[1], len(mesh.uvs))
		if !uv_ok {
			return corner, false
		}
		corner[1] = uv_index
	}

	if part_count > 2 {
		norm_index, norm_ok := obj_resolve_index(parts[2], len(mesh.norms))
		if !norm_ok {
			return corner, false
		}
		corner[2] = norm_index
	}

	return corner, true
}

obj_parse_floats :: proc(tokens: []string, count: int) -> (values: [3]f32, ok: bool) {
	if len(tokens) < count + 1 {
		return values, false
	}

	for i in 0 ..< count {
		value, parsed := strconv.parse_f32(tokens[i + 1])
		if !parsed {
			return values, false
		}
		values[i] = value
	}

	return values, true
}

// parse obj text into a mesh with local lists. lines for
// materials and groups are ignored, so mtllib and usemtl
// have no effect and illum is never read. a bad line, a bad
// index, or a limit stops the parse with no partial mesh.
// on failure the lists are freed here and the mesh value
// stays empty.
obj_parse_text :: proc(text: string) -> (mesh: Mesh, ok: bool) {
	ok = obj_parse_into(text, &mesh)
	if !ok {
		mesh = {}
	}
	return mesh, ok
}

obj_parse_into :: proc(text: string, mesh: ^Mesh) -> bool {
	line_start := 0
	for line_start <= len(text) {
		line_end := line_start
		for line_end < len(text) && text[line_end] != '\n' {
			line_end += 1
		}
		line := text[line_start:line_end]
		line_start = line_end + 1

		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}

		tokens, tokens_err := strings.fields(line, context.temp_allocator)
		if tokens_err != nil || len(tokens) == 0 {
			continue
		}

		switch tokens[0] {
		case "v":
			if len(mesh.verts) >= OBJ_MAX_VERTS {
				mesh_free_data(mesh)
				return false
			}
			values, parsed := obj_parse_floats(tokens, 3)
			if !parsed {
				mesh_free_data(mesh)
				return false
			}
			append(&mesh.verts, rl.Vector3{values[0], values[1], values[2]})
		case "vt":
			if len(mesh.uvs) >= OBJ_MAX_UVS {
				mesh_free_data(mesh)
				return false
			}
			values, parsed := obj_parse_floats(tokens, 2)
			if !parsed {
				mesh_free_data(mesh)
				return false
			}
			append(&mesh.uvs, rl.Vector2{values[0], values[1]})
		case "vn":
			if len(mesh.norms) >= OBJ_MAX_NORMS {
				mesh_free_data(mesh)
				return false
			}
			values, parsed := obj_parse_floats(tokens, 3)
			if !parsed {
				mesh_free_data(mesh)
				return false
			}
			append(&mesh.norms, rl.Vector3{values[0], values[1], values[2]})
		case "f":
			if len(tokens) < 4 {
				mesh_free_data(mesh)
				return false
			}
			corners: [dynamic][3]int
			corners.allocator = context.temp_allocator
			defer delete(corners)
			for token_index in 1 ..< len(tokens) {
				corner, parsed := obj_parse_corner(tokens[token_index], mesh^)
				if !parsed {
					mesh_free_data(mesh)
					return false
				}
				append(&corners, corner)
			}
			// a fan turns a polygon into triangles.
			for corner_index in 1 ..< len(corners) - 1 {
				if len(mesh.faces) >= OBJ_MAX_FACES {
					mesh_free_data(mesh)
					return false
				}
				face := Mesh_Face{}
				face.vert = {corners[0][0], corners[corner_index][0], corners[corner_index + 1][0]}
				face.uv = {corners[0][1], corners[corner_index][1], corners[corner_index + 1][1]}
				face.norm = {corners[0][2], corners[corner_index][2], corners[corner_index + 1][2]}
				append(&mesh.faces, face)
			}
		case:
			// comments and all other lines are ignored.
		}
	}

	if len(mesh.verts) == 0 || len(mesh.faces) == 0 {
		mesh_free_data(mesh)
		return false
	}

	return true
}

// read one obj file and parse it. the file read uses the
// same wrapper as textures, so a web MEMFS path works too.
obj_load_file :: proc(path: string) -> (mesh: Mesh, ok: bool) {
	data, loaded := read_entire_file(path)
	if !loaded {
		return mesh, false
	}
	defer delete(data)

	if len(data) == 0 || len(data) > OBJ_MAX_FILE_SIZE {
		return mesh, false
	}

	return obj_parse_text(string(data))
}

ray_intersects :: proc {
	ray_intersects_sphere,
	ray_intersects_surface,
	ray_intersects_triangle,
	ray_intersects_cone,
	ray_intersects_cube,
	ray_intersects_mesh,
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
	case ^Mesh:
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
	mesh:     [SCENE_MAX_PER_KIND]bool,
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
	raycast_meshes(origin, dir, limit, any_hit, mask, &nearest_ptr, &nearest)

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
