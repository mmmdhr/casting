package obj_test

// these tests live outside source/ on purpose. core:testing pulls
// core:os, and core:os panics at compile time on js/wasm. the web
// build compiles source/ only.

import game "../../source"
import "core:math"
import l "core:math/linalg"
import "core:testing"
import rl "vendor:raylib"

// one test on purpose. the runner uses threads, and the mesh
// check changes the same global scene. run them in order.
@(test)
test_obj :: proc(t: ^testing.T) {
	defer game.clear_scene_log()

	check_parse_quad_fan(t)
	check_parse_negative_indices(t)
	check_parse_face_forms(t)
	check_parse_bad_input(t)
	check_mesh_intersection_uv_and_face_normal(t)
	check_mesh_intersection_smooth_normal(t)
	check_mesh_accel_matches_linear(t)
	check_mesh_add_gizmo_delete(t)
}

check_close :: proc(t: ^testing.T, got, want: f32, label: string) {
	testing.expectf(t, math.abs(got - want) < 0.001, "%s: got %v want %v", label, got, want)
}

check_parse_quad_fan :: proc(t: ^testing.T) {
	// a quad with uv and normals, plus ignored material lines.
	text := "mtllib teapot.mtl\n# a comment\n" +
		"v -1 -1 0\nv 1 -1 0\nv 1 1 0\nv -1 1 0\n" +
		"vt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\n" +
		"vn 0 0 1\nvn 0 0 1\nvn 0 0 1\nvn 0 0 1\n" +
		"usemtl tea\nf 1/1/1 2/2/2 3/3/3 4/4/4\n"

	mesh, ok := game.obj_parse_text(text)
	testing.expect(t, ok, "quad obj must parse")
	defer game.mesh_free_data(&mesh)

	testing.expect(t, len(mesh.verts) == 4, "quad must keep 4 verts")
	testing.expect(t, len(mesh.faces) == 2, "quad fan must give 2 faces")
	testing.expect(t, mesh.faces[1].vert == [3]int{0, 2, 3}, "fan second face must hold corners 1 3 4")
	testing.expect(t, mesh.faces[0].uv == [3]int{0, 1, 2}, "fan first face must hold uv 1 2 3")
}

check_parse_negative_indices :: proc(t: ^testing.T) {
	text := "v 0 0 0\nv 1 0 0\nv 0 1 0\nf -3 -2 -1\n"

	mesh, ok := game.obj_parse_text(text)
	testing.expect(t, ok, "negative indices must parse")
	defer game.mesh_free_data(&mesh)

	testing.expect(t, len(mesh.faces) == 1, "one face expected")
	testing.expect(t, mesh.faces[0].vert == [3]int{0, 1, 2}, "negative indices must resolve from the end")
	testing.expect(t, mesh.faces[0].uv == [3]int{-1, -1, -1}, "no uv data must give -1 uv indices")
	testing.expect(t, mesh.faces[0].norm == [3]int{-1, -1, -1}, "no normal data must give -1 normal indices")
}

check_parse_face_forms :: proc(t: ^testing.T) {
	forms := [4]string{
		"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n",
		"v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nf 1/1 2/2 3/3\n",
		"v 0 0 0\nv 1 0 0\nv 0 1 0\nvn 0 0 1\nvn 0 0 1\nvn 0 0 1\nf 1//1 2//2 3//3\n",
		"v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nvn 0 0 1\nvn 0 0 1\nvn 0 0 1\nf 1/1/1 2/2/2 3/3/3\n",
	}

	for form_text in forms {
		mesh, ok := game.obj_parse_text(form_text)
		testing.expect(t, ok, "every face form must parse")
		testing.expect(t, len(mesh.faces) == 1, "every form must give one face")
		game.mesh_free_data(&mesh)
	}
}

check_parse_bad_input :: proc(t: ^testing.T) {
	bad_texts := [5]string{
		"",
		"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 9\n",
		"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 0 1 2\n",
		"v 0 0 nope\nv 1 0 0\nv 0 1 0\nf 1 2 3\n",
		"v 0 0 0\nv 1 0 0\n",
	}

	for bad_text in bad_texts {
		mesh, ok := game.obj_parse_text(bad_text)
		testing.expect(t, !ok, "bad obj text must not parse")
		testing.expect(t, len(mesh.faces) == 0, "a failed parse must leave no faces")
		game.mesh_free_data(&mesh)
	}
}

check_mesh_intersection_uv_and_face_normal :: proc(t: ^testing.T) {
	text := "v -1 -1 0\nv 1 -1 0\nv 1 1 0\nv -1 1 0\n" +
		"vt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\n" +
		"f 1/1 2/2 3/3 4/4\n"

	mesh, ok := game.obj_parse_text(text)
	testing.expect(t, ok, "quad must parse")
	defer game.mesh_free_data(&mesh)

	mesh.rotation_matrix = game.euler_rotation_matrix({})
	mesh.scale = {1, 1, 1}
	hit := game.ray_intersects_mesh(mesh, {0, 0, -5}, {0, 0, 1})

	testing.expect(t, hit.dist >= 0, "the ray must hit the quad")
	check_close(t, hit.dist, 5, "hit distance")
	check_close(t, hit.uv.x, 0.5, "uv x")
	check_close(t, hit.uv.y, 0.5, "uv y")
	check_close(t, hit.normal.z, 1, "face normal z")

	miss := game.ray_intersects_mesh(mesh, {5, 5, -5}, {0, 0, 1})
	testing.expect(t, miss.dist < 0, "a far ray must miss the quad")
}

check_mesh_intersection_smooth_normal :: proc(t: ^testing.T) {
	text := "v 0 0 0\nv 2 0 0\nv 0 2 0\n" +
		"vn 1 0 0\nvn 0 1 0\nvn 0 0 1\n" +
		"f 1//1 2//2 3//3\n"

	mesh, ok := game.obj_parse_text(text)
	testing.expect(t, ok, "triangle must parse")
	defer game.mesh_free_data(&mesh)

	mesh.rotation_matrix = game.euler_rotation_matrix({})
	mesh.scale = {1, 1, 1}
	// the hit point has barycentric weights 0.5, 0.25, 0.25.
	hit := game.ray_intersects_mesh(mesh, {0.5, 0.5, -3}, {0, 0, 1})

	testing.expect(t, hit.dist >= 0, "the ray must hit the triangle")
	// the smoothed normal is normalize(0.5, 0.25, 0.25).
	length := math.sqrt(f32(0.375))
	check_close(t, hit.normal.x, 0.5 / length, "smooth normal x")
	check_close(t, hit.normal.y, 0.25 / length, "smooth normal y")
	check_close(t, hit.normal.z, 0.25 / length, "smooth normal z")
	// no uv data keeps the barycentric uv, like a triangle.
	check_close(t, hit.uv.x, 0.25, "fallback uv x")
	check_close(t, hit.uv.y, 0.25, "fallback uv y")
}

accel_ray_mismatch :: proc(mesh: ^game.Mesh, origin, dir: rl.Vector3) -> bool {
	linear := game.ray_intersects_mesh_linear(mesh^, origin, dir)
	accel := game.ray_intersects_mesh_accel(mesh, origin, dir, -1, false, 1e30)
	if (linear.dist < 0) != (accel.dist < 0) {
		return true
	}
	if linear.dist < 0 {
		return false
	}
	if math.abs(accel.dist - linear.dist) > 1e-4 * max(f32(1), linear.dist) {
		return true
	}
	if math.abs(accel.uv.x - linear.uv.x) > 1e-3 || math.abs(accel.uv.y - linear.uv.y) > 1e-3 {
		return true
	}
	return false
}

check_mesh_accel_matches_linear :: proc(t: ^testing.T) {
	// synthetic mesh: a uv/norm triangle, an exact duplicate of
	// it with different uv data (tie break), a degenerate
	// collinear face, and a second triangle off-axis.
	text := "v -1 -1 0\nv 1 -1 0\nv 1 1 0\nv 0 2 2\nv 2 2 2\nv 2 0 2\n" +
		"v 0 0 0\nv 1 0 0\nv 2 0 0\n" +
		"vt 0 0\nvt 1 0\nvt 0 1\nvt 10 10\nvt 11 10\nvt 10 11\n" +
		"vn 0 0 1\nvn 0 0 1\nvn 0 0 1\n" +
		"f 1/1/1 2/2/2 3/3/3\n" +
		"f 1/4/1 2/5/2 3/6/3\n" +
		"f 7 8 8\n" +
		"f 4 5 6\n"

	mesh, ok := game.obj_parse_text(text)
	testing.expect(t, ok, "synthetic mesh must parse")
	defer game.mesh_free_data(&mesh)

	mesh.x, mesh.y, mesh.z = 0.5, -0.25, 1
	mesh.rotation = {10, 20, 30}
	mesh.scale = {2, 0.5, 1.5}
	mesh.rotation_matrix = game.euler_rotation_matrix(mesh.rotation)

	// the public proc on an uncompiled mesh is the linear scan.
	testing.expect(t, !mesh.accel.valid, "a fresh mesh must not claim a valid accel")
	testing.expect(t, len(mesh.accel.nodes) == 0, "a fresh mesh must hold no bvh nodes")

	game.mesh_compile_accel(&mesh)
	testing.expect(t, mesh.accel.valid, "the compiled mesh must claim a valid accel")
	testing.expect(t, len(mesh.accel.nodes) > 0, "the compiled mesh must hold bvh nodes")
	testing.expectf(t, len(mesh.accel.face_indices) == 3, "the degenerate face must stay out of the bvh, got %v of %v faces", len(mesh.accel.face_indices), len(mesh.faces))
	if len(mesh.accel.face_indices) != 3 {
		return
	}

	mismatches := 0
	// axis rays, back rays, parallel rays, and inside rays.
	for xi in -3 ..= 3 {
		for yi in -3 ..= 3 {
			origin := rl.Vector3{f32(xi), f32(yi), -5}
			if accel_ray_mismatch(&mesh, origin, {0, 0, 1}) {
				mismatches += 1
			}
			if accel_ray_mismatch(&mesh, origin, {0, 0, -1}) {
				mismatches += 1
			}
			if accel_ray_mismatch(&mesh, origin, {1, 0, 0}) {
				mismatches += 1
			}
			if accel_ray_mismatch(&mesh, {0, 0, 0}, l.normalize(rl.Vector3{f32(xi) * 0.3, f32(yi) * 0.3, 1})) {
				mismatches += 1
			}
			if accel_ray_mismatch(&mesh, origin, l.normalize(rl.Vector3{f32(xi) * 0.2, f32(yi) * 0.2 - 0.1, 1})) {
				mismatches += 1
			}
		}
	}
	testing.expectf(t, mismatches == 0, "synthetic accel must match linear, got %v mismatches", mismatches)

	// the duplicate face ties at equal distance. the lower
	// face index wins, so the accel uv follows the first face.
	centre := game.mesh_world_pos(mesh, {( -1 + 1 + 1) / 3.0, (-1 - 1 + 1) / 3.0, 0})
	centre_origin := centre + rl.Vector3{0, 0, -5}
	linear_hit := game.ray_intersects_mesh_linear(mesh, centre_origin, {0, 0, 1})
	accel_hit := game.ray_intersects_mesh_accel(&mesh, centre_origin, {0, 0, 1}, -1, false, 1e30)
	testing.expect(t, linear_hit.dist >= 0, "the tie ray must hit")
	testing.expect(t, accel_hit.dist >= 0, "the tie ray must hit the accel")
	if linear_hit.dist >= 0 && accel_hit.dist >= 0 {
		check_close(t, accel_hit.dist, linear_hit.dist, "tie distance")
		check_close(t, accel_hit.uv.x, linear_hit.uv.x, "tie uv x keeps the first face")
		check_close(t, accel_hit.uv.y, linear_hit.uv.y, "tie uv y keeps the first face")
	}

	// limit and prior-distance semantics of the accel proc.
	any_hit := game.ray_intersects_mesh_accel(&mesh, centre_origin, {0, 0, 1}, 100, true, 1e30)
	testing.expectf(t, any_hit.dist >= 0, "any-hit within the limit must hit, got %v (nearest %v)", any_hit.dist, accel_hit.dist)
	beyond := game.ray_intersects_mesh_accel(&mesh, centre_origin, {0, 0, 1}, 0.5, true, 1e30)
	testing.expect(t, beyond.dist < 0, "any-hit past the limit must miss")
	if accel_hit.dist >= 0 {
		exact := game.ray_intersects_mesh_accel(&mesh, centre_origin, {0, 0, 1}, accel_hit.dist, false, 1e30)
		testing.expect(t, exact.dist >= 0, "nearest accepts a hit exactly at the limit")
		blocked := game.ray_intersects_mesh_accel(&mesh, centre_origin, {0, 0, 1}, -1, false, accel_hit.dist)
		testing.expect(t, blocked.dist < 0, "nearest must not replace an equal prior distance")
	}

	// a by-value copy with a new transform runs the linear
	// scan against the new transform, not the compiled accel.
	draft := mesh
	draft.x, draft.y, draft.z = 5, 5, 5
	draft.rotation = {0, 0, 45}
	draft.rotation_matrix = game.euler_rotation_matrix(draft.rotation)
	draft_hit := game.ray_intersects_mesh(draft, {5, 5, -5}, {0, 0, 1})
	draft_linear := game.ray_intersects_mesh_linear(draft, {5, 5, -5}, {0, 0, 1})
	testing.expect(t, (draft_hit.dist < 0) == (draft_linear.dist < 0), "the draft copy must follow the linear scan")
	if draft_hit.dist >= 0 && draft_linear.dist >= 0 {
		check_close(t, draft_hit.dist, draft_linear.dist, "draft copy distance")
	}

	// the teapot through the compiled accel, rotated and
	// scaled. a fixed-seed lcg keeps the rays deterministic.
	teapot, loaded := game.obj_load_file("assets/utah_teapot.obj")
	testing.expect(t, loaded, "the teapot obj must load")
	if !loaded {
		return
	}
	defer game.mesh_free_data(&teapot)
	teapot.x, teapot.y, teapot.z = 0, 0, 1
	teapot.rotation = {15, 25, 90}
	teapot.scale = {0.6, 0.6, 0.6}
	teapot.rotation_matrix = game.euler_rotation_matrix(teapot.rotation)
	game.mesh_compile_accel(&teapot)
	testing.expect(t, teapot.accel.valid, "the teapot accel must be valid")
	testing.expect(t, len(teapot.accel.face_indices) == 3552, "all teapot faces must be valid for the bvh")

	seed: u32 = 2166136261
	next_unit := proc(seed: ^u32) -> f32 {
		seed^ = seed^ * 1664525 + 1013904223
		return f32(seed^ >> 8) / f32(1 << 24)
	}
	teapot_mismatches := 0
	teapot_hits := 0
	for i in 0 ..< 400 {
		origin := rl.Vector3{
			(next_unit(&seed) - 0.5) * 6,
			(next_unit(&seed) - 0.5) * 6,
			-4 - next_unit(&seed) * 3,
		}
		dir := l.normalize(rl.Vector3{
			(next_unit(&seed) - 0.5) * 1.2,
			(next_unit(&seed) - 0.5) * 1.2,
			1,
		})
		if i % 3 == 0 {
			dir = l.normalize(rl.Vector3{0.2 - origin.x * 0.1, 0.2 - origin.y * 0.1, 4})
		}
		linear := game.ray_intersects_mesh_linear(teapot, origin, dir)
		if linear.dist >= 0 {
			teapot_hits += 1
		}
		if accel_ray_mismatch(&teapot, origin, dir) {
			teapot_mismatches += 1
		}
	}
	testing.expectf(t, teapot_mismatches == 0, "teapot accel must match linear, got %v mismatches", teapot_mismatches)
	testing.expect(t, teapot_hits > 50, "the teapot rays must actually hit")
}

check_mesh_add_gizmo_delete :: proc(t: ^testing.T) {
	game.init_scene_objects()
	saved_meshes := game.meshes
	saved_count := game.mesh_count
	saved_entries := game.inspector_entries
	saved_has_selection := game.inspector_has_selection
	saved_kind := game.inspector_selected_kind
	saved_index := game.inspector_selected_index
	defer {
		for &mesh in game.meshes[:game.mesh_count] {
			game.mesh_free_data(&mesh)
		}
		game.meshes = saved_meshes
		game.mesh_count = saved_count
		game.inspector_entries = saved_entries
		game.inspector_has_selection = saved_has_selection
		game.inspector_selected_kind = saved_kind
		game.inspector_selected_index = saved_index
		game.inspector_pending_op_valid = false
		game.inspector_pending_mesh_valid = false
	}
	game.mesh_count = 0

	text := "v -1 -1 0\nv 1 -1 0\nv 1 1 0\nv -1 1 0\nf 1 2 3 4\n"
	mesh, ok := game.obj_parse_text(text)
	testing.expect(t, ok, "quad must parse")
	testing.expect(t, game.inspector_queue_add_mesh(mesh), "the mesh queue must accept the mesh")
	testing.expect(t, game.mesh_count == 0, "the queue alone must not add the mesh")

	testing.expect(t, game.inspector_apply_pending_op(), "the apply must add the queued mesh")
	testing.expect(t, game.mesh_count == 1, "the mesh must be live after the apply")
	testing.expect(
		t,
		game.inspector_has_selection && game.inspector_selected_kind == .MESH && game.inspector_selected_index == 0,
		"the new mesh must be selected",
	)
	_, found_index, found := game.inspector_find_object(game.inspector_object_at(.MESH, 0))
	testing.expect(t, found && found_index == 0, "the mesh must be in the object list")

	// the gizmo path moves the draft, and the apply writes it live.
	entry := game.inspector_entry_for(.MESH, 0)
	testing.expect(t, entry != nil, "the mesh must have a draft entry")
	transform := game.inspector_gizmo_transform_for(entry)
	transform.translation = {2, 3, 4}
	game.inspector_apply_gizmo_result(entry, transform, game.Gizmo_Result{changed = true})
	testing.expect(t, entry.has_pending, "the gizmo move must mark the draft pending")
	testing.expect(t, game.inspector_apply(), "the draft apply must run")

	live_mesh, is_mesh := game.inspector_object_at(.MESH, 0).(^game.Mesh)
	testing.expect(t, is_mesh, "the live object must be a mesh")
	testing.expect(t, live_mesh.x == 2 && live_mesh.y == 3 && live_mesh.z == 4, "the live mesh must take the gizmo position")

	// the delete path frees the mesh and drops the count.
	testing.expect(t, game.inspector_delete_object(.MESH, 0), "the mesh delete must succeed")
	testing.expect(t, game.mesh_count == 0, "the mesh count must drop to zero")
	testing.expect(t, game.inspector_object_at(.MESH, 0) == nil, "no mesh must stay live")
}
