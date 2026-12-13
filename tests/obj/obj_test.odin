package obj_test

// these tests live outside source/ on purpose. core:testing pulls
// core:os, and core:os panics at compile time on js/wasm. the web
// build compiles source/ only.

import game "../../source"
import "core:math"
import "core:testing"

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

