package game

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"

// derived acceleration data for a mesh. everything here is in
// world space and is rebuilt by compile_scene from the local
// verts, norms, faces, and transform. it is owned by the mesh
// and freed with it on the default allocator.

Mesh_AABB :: struct {
	lo, hi: rl.Vector3,
}

Mesh_Face_World :: struct {
	a, eb, ec: rl.Vector3,
	normal:    rl.Vector3,
	det_eps:   f32,
}

Mesh_BVH_Node :: struct {
	box:   Mesh_AABB,
	first: u32,
	count: u32,
	right: u32,
}

Mesh_Accel :: struct {
	valid:        bool,
	bounds:       Mesh_AABB,
	verts_world:  [dynamic]rl.Vector3,
	norms_world:  [dynamic]rl.Vector3,
	faces_world:  [dynamic]Mesh_Face_World,
	face_indices: [dynamic]u32,
	nodes:        [dynamic]Mesh_BVH_Node,
}

MESH_BVH_LEAF :: 8
MESH_INF :: f32(1e30)

// expand an aabb by a small pad so fp rounding at the faces
// cannot push a hit point outside the node box.
mesh_aabb_pad :: proc(box: ^Mesh_AABB) {
	pad := rl.Vector3{1e-6, 1e-6, 1e-6}
	box.lo -= pad
	box.hi += pad
}

mesh_aabb_union :: proc(a, b: Mesh_AABB) -> Mesh_AABB {
	return Mesh_AABB {
		lo = {m.min(a.lo.x, b.lo.x), m.min(a.lo.y, b.lo.y), m.min(a.lo.z, b.lo.z)},
		hi = {m.max(a.hi.x, b.hi.x), m.max(a.hi.y, b.hi.y), m.max(a.hi.z, b.hi.z)},
	}
}

mesh_aabb_of3 :: proc(v0, v1, v2: rl.Vector3) -> Mesh_AABB {
	box := Mesh_AABB {
		lo = {m.min(v0.x, m.min(v1.x, v2.x)), m.min(v0.y, m.min(v1.y, v2.y)), m.min(v0.z, m.min(v1.z, v2.z))},
		hi = {m.max(v0.x, m.max(v1.x, v2.x)), m.max(v0.y, m.max(v1.y, v2.y)), m.max(v0.z, m.max(v1.z, v2.z))},
	}
	mesh_aabb_pad(&box)
	return box
}

// rebuild the world-space cache and bvh for one mesh. the
// caller sets rotation_matrix first. runs on the main thread
// inside compile_scene, before any render job starts.
mesh_compile_accel :: proc(me: ^Mesh) {
	accel := &me.accel
	accel.valid = false
	clear(&accel.verts_world)
	clear(&accel.norms_world)
	clear(&accel.faces_world)
	clear(&accel.face_indices)
	clear(&accel.nodes)
	accel.bounds = Mesh_AABB {
		lo = {MESH_INF, MESH_INF, MESH_INF},
		hi = {-MESH_INF, -MESH_INF, -MESH_INF},
	}

	reserve(&accel.verts_world, len(me.verts))
	for v in me.verts {
		world := mesh_world_pos(me^, v)
		append(&accel.verts_world, world)
		accel.bounds.lo = {m.min(accel.bounds.lo.x, world.x), m.min(accel.bounds.lo.y, world.y), m.min(accel.bounds.lo.z, world.z)}
		accel.bounds.hi = {m.max(accel.bounds.hi.x, world.x), m.max(accel.bounds.hi.y, world.y), m.max(accel.bounds.hi.z, world.z)}
	}
	if len(accel.verts_world) > 0 {
		mesh_aabb_pad(&accel.bounds)
	} else {
		accel.bounds = Mesh_AABB{}
	}

	reserve(&accel.norms_world, len(me.norms))
	for n in me.norms {
		append(&accel.norms_world, mesh_world_normal(me^, n))
	}

	resize(&accel.faces_world, len(me.faces))
	reserve(&accel.face_indices, len(me.faces))
	for face, face_id in me.faces {
		p0 := accel.verts_world[face.vert[0]]
		p1 := accel.verts_world[face.vert[1]]
		p2 := accel.verts_world[face.vert[2]]
		eb := p1 - p0
		ec := p2 - p0
		lb := l.length(eb)
		lc := l.length(ec)
		cross_value := l.cross(eb, ec)
		world := Mesh_Face_World {
			a       = p0,
			eb      = eb,
			ec      = ec,
			det_eps = 1e-8 * lb * lc,
		}
		// the same rejection the linear scan applies per face.
		if lb > 1e-12 && lc > 1e-12 && l.length(cross_value) > 1e-12 {
			world.normal = l.normalize(cross_value)
			append(&accel.face_indices, u32(face_id))
		}
		accel.faces_world[face_id] = world
	}

	if len(accel.face_indices) > 0 {
		mesh_bvh_build(me)
	}
	accel.valid = true
}

// free every accel list. empty lists delete as a no-op in the
// guarded style used by mesh_free_data.
mesh_accel_free :: proc(accel: ^Mesh_Accel) {
	if accel.verts_world != nil {
		delete(accel.verts_world)
	}
	if accel.norms_world != nil {
		delete(accel.norms_world)
	}
	if accel.faces_world != nil {
		delete(accel.faces_world)
	}
	if accel.face_indices != nil {
		delete(accel.face_indices)
	}
	if accel.nodes != nil {
		delete(accel.nodes)
	}
	accel^ = Mesh_Accel{}
}

mesh_centroid_less :: proc(centroids: []rl.Vector3, axis: int, a, b: u32) -> bool {
	ca := centroids[a][axis]
	cb := centroids[b][axis]
	if ca != cb {
		return ca < cb
	}
	return a < b
}

// quickselect partition so the count-sized left range holds the
// smallest keys. splits by count even when centroids coincide,
// because the face id tiebreak makes the key a total order.
mesh_bvh_partition :: proc(indices: []u32, centroids: []rl.Vector3, axis: int, mid: int) {
	lo := 0
	hi := len(indices) - 1
	for lo < hi {
		pivot_at := (lo + hi) / 2
		indices[pivot_at], indices[hi] = indices[hi], indices[pivot_at]
		pivot := indices[hi]
		i := lo
		for j in lo ..< hi {
			if mesh_centroid_less(centroids, axis, indices[j], pivot) {
				indices[i], indices[j] = indices[j], indices[i]
				i += 1
			}
		}
		indices[i], indices[hi] = indices[hi], indices[i]
		if mid < i {
			hi = i - 1
		} else if mid > i {
			lo = i + 1
		} else {
			return
		}
	}
}

mesh_bvh_build_range :: proc(
	me: ^Mesh,
	boxes: []Mesh_AABB,
	centroids: []rl.Vector3,
	start, end: int,
	depth: int,
) -> u32 {
	accel := &me.accel
	assert(depth < 64, "mesh bvh depth overflow")

	node_index := u32(len(accel.nodes))
	append(&accel.nodes, Mesh_BVH_Node{})

	box := boxes[accel.face_indices[start]]
	c_lo := centroids[accel.face_indices[start]]
	c_hi := c_lo
	for i in start + 1 ..< end {
		face_id := accel.face_indices[i]
		box = mesh_aabb_union(box, boxes[face_id])
		c := centroids[face_id]
		c_lo = {m.min(c_lo.x, c.x), m.min(c_lo.y, c.y), m.min(c_lo.z, c.z)}
		c_hi = {m.max(c_hi.x, c.x), m.max(c_hi.y, c.y), m.max(c_hi.z, c.z)}
	}

	count := end - start
	if count <= MESH_BVH_LEAF {
		accel.nodes[node_index] = Mesh_BVH_Node {
			box   = box,
			first = u32(start),
			count = u32(count),
		}
		return node_index
	}

	extent := c_hi - c_lo
	axis := 0
	if extent.y > extent[axis] {
		axis = 1
	}
	if extent.z > extent[axis] {
		axis = 2
	}

	mid := start + count / 2
	mesh_bvh_partition(accel.face_indices[start:end], centroids, axis, mid - start)

	left := mesh_bvh_build_range(me, boxes, centroids, start, mid, depth + 1)
	right := mesh_bvh_build_range(me, boxes, centroids, mid, end, depth + 1)
	accel.nodes[node_index] = Mesh_BVH_Node {
		box   = box,
		first = left,
		count = 0,
		right = right,
	}
	return node_index
}

mesh_bvh_build :: proc(me: ^Mesh) {
	accel := &me.accel
	boxes := make([]Mesh_AABB, len(me.faces))
	centroids := make([]rl.Vector3, len(me.faces))
	defer delete(boxes)
	defer delete(centroids)

	for face, face_id in me.faces {
		p0 := accel.verts_world[face.vert[0]]
		p1 := accel.verts_world[face.vert[1]]
		p2 := accel.verts_world[face.vert[2]]
		boxes[face_id] = mesh_aabb_of3(p0, p1, p2)
		centroids[face_id] = (p0 + p1 + p2) / 3
	}

	reserve(&accel.nodes, len(accel.face_indices) / 4 + 1)
	mesh_bvh_build_range(me, boxes, centroids, 0, len(accel.face_indices), 0)
}

// slab test against [0, bound]. zero dir components reject only
// when the origin is outside that axis slab.
mesh_aabb_slab :: proc(box: Mesh_AABB, origin, dir: rl.Vector3, bound: f32) -> (hit: bool, entry_t: f32) {
	t_min: f32 = -MESH_INF
	t_max: f32 = MESH_INF
	for axis in 0 ..< 3 {
		o := origin[axis]
		d := dir[axis]
		if d == 0 {
			if o < box.lo[axis] || o > box.hi[axis] {
				return false, 0
			}
			continue
		}
		inv := 1 / d
		t1 := (box.lo[axis] - o) * inv
		t2 := (box.hi[axis] - o) * inv
		if t1 > t2 {
			t1, t2 = t2, t1
		}
		t_min = m.max(t_min, t1)
		t_max = m.min(t_max, t2)
		if t_min > t_max {
			return false, 0
		}
	}
	if t_max < 0 || t_min > bound {
		return false, 0
	}
	return true, t_min
}

mesh_accel_finalize :: proc(mesh: ^Mesh, face_id: u32, beta, gamma, t: f32, origin, dir: rl.Vector3) -> Intersection {
	accel := &mesh.accel
	face := mesh.faces[face_id]
	world := accel.faces_world[face_id]
	alpha := 1 - beta - gamma

	uv := rl.Vector2{beta, gamma}
	if face.uv[0] >= 0 && face.uv[1] >= 0 && face.uv[2] >= 0 {
		uv = mesh.uvs[face.uv[0]] * alpha + mesh.uvs[face.uv[1]] * beta + mesh.uvs[face.uv[2]] * gamma
	}

	normal := world.normal
	if face.norm[0] >= 0 && face.norm[1] >= 0 && face.norm[2] >= 0 {
		normal_value := accel.norms_world[face.norm[0]] * alpha +
			accel.norms_world[face.norm[1]] * beta +
			accel.norms_world[face.norm[2]] * gamma
		if l.length(normal_value) > 1e-12 {
			normal = l.normalize(normal_value)
		}
	}

	// the same basis construction ray_intersects_triangle uses.
	tangent := l.normalize(world.eb)
	bitangent := world.ec - l.dot(world.ec, tangent) * tangent
	bitangent = l.normalize(bitangent)
	return Intersection{origin, dir, normal, uv, t, tangent, bitangent}
}

// bvh traversal. limit -1 means no limit. prior_dist is the
// distance to beat for nearest queries (MESH_INF when none).
// nearest accepts t <= limit and t < prior_dist, with equal
// distances inside this mesh going to the lower face index.
// any_hit accepts the first t < limit found.
ray_intersects_mesh_accel :: proc(
	mesh: ^Mesh,
	origin, dir: rl.Vector3,
	limit: f32,
	any_hit: bool,
	prior_dist: f32,
) -> Intersection {
	accel := &mesh.accel
	if !accel.valid || len(accel.nodes) == 0 || len(accel.face_indices) == 0 {
		return NO_INTERSECTION
	}

	limit_eff := limit
	if limit_eff < 0 {
		limit_eff = MESH_INF
	}

	best := prior_dist
	best_face: u32 = max(u32)
	has_hit := false
	best_beta: f32 = 0
	best_gamma: f32 = 0

	root_hit, root_entry := mesh_aabb_slab(accel.nodes[0].box, origin, dir, m.min(best, limit_eff))
	if !root_hit {
		return NO_INTERSECTION
	}
	_ = root_entry

	stack_node: [64]u32
	stack_t: [64]f32
	sp := 0
	stack_node[sp] = 0
	stack_t[sp] = root_entry
	sp += 1

	for sp > 0 {
		sp -= 1
		node_index := stack_node[sp]
		entry_t := stack_t[sp]
		bound := m.min(best, limit_eff)
		if entry_t > bound {
			continue
		}
		node := accel.nodes[node_index]
		if node.count == 0 {
			left_hit, left_t := mesh_aabb_slab(accel.nodes[node.first].box, origin, dir, bound)
			right_hit, right_t := mesh_aabb_slab(accel.nodes[node.right].box, origin, dir, bound)
			if !left_hit && !right_hit {
				continue
			}
			// push the farther child first.
			if left_hit && right_hit {
				if left_t <= right_t {
					stack_node[sp] = node.right
					stack_t[sp] = right_t
					sp += 1
					stack_node[sp] = node.first
					stack_t[sp] = left_t
					sp += 1
				} else {
					stack_node[sp] = node.first
					stack_t[sp] = left_t
					sp += 1
					stack_node[sp] = node.right
					stack_t[sp] = right_t
					sp += 1
				}
			} else if left_hit {
				stack_node[sp] = node.first
				stack_t[sp] = left_t
				sp += 1
			} else {
				stack_node[sp] = node.right
				stack_t[sp] = right_t
				sp += 1
			}
			continue
		}

		for k in u32(0) ..< node.count {
			face_id := accel.face_indices[node.first + k]
			f := accel.faces_world[face_id]
			p := l.cross(dir, f.ec)
			det := l.dot(f.eb, p)
			if m.abs(det) <= f.det_eps {
				continue
			}
			inv_det := 1 / det
			s := origin - f.a
			beta := l.dot(s, p) * inv_det
			if beta < 0 || beta > 1 {
				continue
			}
			q := l.cross(s, f.eb)
			gamma := l.dot(dir, q) * inv_det
			alpha := 1 - beta - gamma
			if gamma < 0 || alpha < 0 {
				continue
			}
			t := l.dot(f.ec, q) * inv_det
			if t <= 0 {
				continue
			}
			if any_hit {
				if t >= limit_eff {
					continue
				}
				return mesh_accel_finalize(mesh, face_id, beta, gamma, t, origin, dir)
			}
			if t > limit_eff {
				continue
			}
			accept := false
			if has_hit {
				// ties keep the lower original face index,
				// matching the linear scan order.
				accept = t < best || (t == best && face_id < best_face)
			} else {
				accept = t < best
			}
			if !accept {
				continue
			}
			best = t
			best_face = face_id
			best_beta = beta
			best_gamma = gamma
			has_hit = true
		}
	}

	if !has_hit {
		return NO_INTERSECTION
	}
	return mesh_accel_finalize(mesh, best_face, best_beta, best_gamma, best, origin, dir)
}

// mesh step of cast_ray with limit and any-hit forwarding.
// uncompiled meshes fall back to the linear scan so drafts and
// freshly added meshes stay correct until the next compile.
raycast_meshes :: proc(
	origin, dir: rl.Vector3,
	limit: f32,
	any_hit: bool,
	mask: ^Cull_Mask,
	nearest_ptr: ^GameObjectPtr,
	nearest: ^Intersection,
) {
	if any_hit && nearest_ptr^ != nil {
		return
	}

	for i in 0 ..< mesh_count {
		if mask.mesh[i] {
			continue
		}
		me := &meshes[i]

		if me.accel.valid {
			prior := MESH_INF
			if nearest_ptr^ != nil {
				prior = nearest^.dist
			}
			hit := ray_intersects_mesh_accel(me, origin, dir, limit, any_hit, prior)
			if hit.dist < 0 {
				continue
			}
			nearest_ptr^ = me
			nearest^ = hit
			if any_hit {
				return
			}
			continue
		}

		hit := ray_intersects_mesh_linear(me^, origin, dir)
		if hit.dist < 0 {
			continue
		}
		if any_hit {
			if limit == -1 || hit.dist < limit {
				nearest_ptr^ = me
				nearest^ = hit
				return
			}
			continue
		}
		if limit != -1 && limit < hit.dist {
			continue
		}
		if nearest_ptr^ == nil || hit.dist < nearest^.dist {
			nearest_ptr^ = me
			nearest^ = hit
		}
	}
}
