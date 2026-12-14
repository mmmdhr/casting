package game

import "core:fmt"
import "core:strings"
import rl "vendor:raylib"

// the binary scene file, version 1. the layout is little endian.
// every field is written alone, so no platform padding enters the file.
//
// header: magic "casting" (7 bytes), version u32
// settings: background mode u32, background color 4 bytes, render size
//   2 i32, camera origin 3 f32, camera yaw/pitch/fov f32, fog f32,
//   ambient f32, specular cap/scale f32, shadow bias f32,
//   reflection bias f32, bounces i32, tile size i32, culling u8,
//   progressive u8
// objects: count u32 per kind, then per kind in the order spheres,
//   cubes, cones, triangles, surfaces, meshes
//   sphere: position 3 f32, material, radius f32, rotation 3 f32,
//     uv projection u32
//   cube: position, material, size 3 f32, rotation 3 f32
//   cone: position, material, radius f32, height f32, rotation 3 f32
//   triangle: three positions (9 f32), material
//   surface: position, material, direction 3 f32
//   mesh: position, material, rotation 3 f32, scale 3 f32,
//     obj path string (u32 length plus bytes). the mesh lists are
//     not stored. a load reads the obj file again.
// material: gloss f32, reflectivity f32, shader kind u32
//   plain: color 4 bytes
//   checkerboard: two colors, size f32, uv offset 2 f32,
//     projection u32, uv scale 2 f32
//   texture: path string, normal path string, uv scale 2 f32,
//     filter u32, normal strength f32. pixels are not stored.
//     a load reads the texture files again.
// lights: count u32. per light: kind u32 (0 point, 1 directional)
//   point: position 3 f32, color 4 bytes, intensity f32
//   directional: rotation 3 f32, color 4 bytes, intensity f32
//
// derived values are not stored. compile_scene rebuilds rotation
// matrices, triangle edges and normals, and surface tangents after
// a load. a load parses into a temporary scene first. the live
// scene changes only when the parse fully succeeds, and then only
// on the idle apply path in gui_apply_pending_settings.

SCENE_FILE_MAGIC :: "CASTING"
SCENE_FILE_VERSION :: u32(1)
SCENE_FILE_EXTENSION :: ".bin"
SCENE_FILE_MAX_STRING :: 8192

// one parsed scene before it goes live. the mesh lists and the
// texture pixels belong to this copy until the apply step moves
// them into the live scene.
Scene_Data :: struct {
	settings:       Render_Settings,
	spheres:        [SCENE_MAX_PER_KIND]Sphere,
	sphere_count:   int,
	cubes:          [SCENE_MAX_PER_KIND]Cube,
	cube_count:     int,
	cones:          [SCENE_MAX_PER_KIND]Cone,
	cone_count:     int,
	triangles:      [SCENE_MAX_PER_KIND]Triangle,
	triangle_count: int,
	surfaces:       [SCENE_MAX_PER_KIND]Surface,
	surface_count:  int,
	meshes:         [SCENE_MAX_PER_KIND]Mesh,
	mesh_count:     int,
	lights:         [SCENE_MAX_PER_KIND]Light,
	light_count:    int,
}

scene_path_buffer: [512]u8
scene_path_length: int

// one loaded scene waits here for the idle apply path.
scene_file_pending: Scene_Data
scene_file_pending_valid: bool

scene_file_name_counter: int

scene_file_name :: proc(number: int) -> string {
	return fmt.tprintf("casting-%d.bin", number)
}

// write helpers. each value goes out byte by byte, low byte first.

scene_write_u8 :: proc(out: ^[dynamic]u8, value: u8) {
	append(out, value)
}

scene_write_u32 :: proc(out: ^[dynamic]u8, value: u32) {
	for shift in 0 ..< 4 {
		append(out, u8(value >> (8 * u32(shift))))
	}
}

scene_write_i32 :: proc(out: ^[dynamic]u8, value: i32) {
	scene_write_u32(out, u32(value))
}

scene_write_f32 :: proc(out: ^[dynamic]u8, value: f32) {
	scene_write_u32(out, transmute(u32)value)
}

scene_write_color :: proc(out: ^[dynamic]u8, col: rl.Color) {
	scene_write_u8(out, col.r)
	scene_write_u8(out, col.g)
	scene_write_u8(out, col.b)
	scene_write_u8(out, col.a)
}

scene_write_vec2 :: proc(out: ^[dynamic]u8, value: rl.Vector2) {
	scene_write_f32(out, value.x)
	scene_write_f32(out, value.y)
}

scene_write_vec3 :: proc(out: ^[dynamic]u8, value: rl.Vector3) {
	scene_write_f32(out, value.x)
	scene_write_f32(out, value.y)
	scene_write_f32(out, value.z)
}

scene_write_string :: proc(out: ^[dynamic]u8, text: string) {
	scene_write_u32(out, u32(len(text)))
	for i in 0 ..< len(text) {
		append(out, text[i])
	}
}

scene_write_material :: proc(out: ^[dynamic]u8, mat: Material) {
	scene_write_f32(out, mat.phong_exp)
	scene_write_f32(out, mat.reflectivity)

	switch shader in mat.shader {
	case nil:
		scene_write_u32(out, 0)
		scene_write_color(out, {})
	case Plain_Color_Shader:
		scene_write_u32(out, 0)
		scene_write_color(out, shader.color)
	case Checkerboard_Shader:
		scene_write_u32(out, 1)
		scene_write_color(out, shader.col1)
		scene_write_color(out, shader.col2)
		scene_write_f32(out, shader.size)
		scene_write_vec2(out, shader.uv_offset)
		scene_write_u32(out, u32(shader.projection))
		scene_write_vec2(out, shader.uv_scale)
	case Texture_Shader:
		scene_write_u32(out, 2)
		scene_write_string(out, shader.path)
		scene_write_string(out, shader.normal_path)
		scene_write_vec2(out, shader.uv_scale)
		scene_write_u32(out, u32(shader.filter))
		scene_write_f32(out, shader.normal_strength)
	}
}

// a shallow copy of the live scene for the encode path. the
// owned parts (mesh lists, texture pixels) stay with the live
// objects. the encoder reads values and paths only.
scene_file_live_snapshot :: proc() -> Scene_Data {
	return {
		settings = render_settings,
		spheres = spheres,
		sphere_count = sphere_count,
		cubes = cubes,
		cube_count = cube_count,
		cones = cones,
		cone_count = cone_count,
		triangles = triangles,
		triangle_count = triangle_count,
		surfaces = surfaces,
		surface_count = surface_count,
		meshes = meshes,
		mesh_count = mesh_count,
		lights = lights,
		light_count = light_count,
	}
}

// encode the live scene. the caller owns the returned bytes.
scene_file_encode :: proc() -> (data: []byte, message: string, ok: bool) {
	return scene_file_encode_scene(scene_file_live_snapshot())
}

// encode any scene value, live or built in code. this is the
// buffer entry point for generators that build a scene once and
// keep it as a binary file. the caller owns the returned bytes.
// a mesh with no obj source path cannot round trip, so the
// encode then fails instead of writing a lossy file. mesh lists
// and texture pixels in the input are not read. a built scene
// needs only transforms, materials with texture paths, and mesh
// source paths.
scene_file_encode_scene :: proc(input: Scene_Data) -> (data: []byte, message: string, ok: bool) {
	scene_data := input
	out: [dynamic]u8

	magic_text := SCENE_FILE_MAGIC
	for i in 0 ..< len(magic_text) {
		append(&out, magic_text[i])
	}
	scene_write_u32(&out, SCENE_FILE_VERSION)

	settings := scene_data.settings
	scene_write_u32(&out, u32(settings.background_mode))
	scene_write_color(&out, settings.background_color)
	scene_write_i32(&out, settings.render_width)
	scene_write_i32(&out, settings.render_height)
	scene_write_vec3(&out, settings.camera_origin)
	scene_write_f32(&out, settings.camera_rotation_degrees)
	scene_write_f32(&out, settings.camera_pitch_degrees)
	scene_write_f32(&out, settings.field_of_view_degrees)
	scene_write_f32(&out, settings.fog_density)
	scene_write_f32(&out, settings.ambient_light_scale)
	scene_write_f32(&out, settings.specular_light_cap)
	scene_write_f32(&out, settings.specular_intensity_scale)
	scene_write_f32(&out, settings.shadow_ray_bias)
	scene_write_f32(&out, settings.reflection_ray_bias)
	scene_write_i32(&out, settings.max_reflection_bounces)
	scene_write_i32(&out, settings.screen_tile_size)
	scene_write_u8(&out, settings.primary_culling ? 1 : 0)
	scene_write_u8(&out, settings.progressive_render ? 1 : 0)

	scene_write_u32(&out, u32(scene_data.sphere_count))
	for i in 0 ..< scene_data.sphere_count {
		sphere := &scene_data.spheres[i]
		scene_write_vec3(&out, {sphere.x, sphere.y, sphere.z})
		scene_write_material(&out, sphere.mat)
		scene_write_f32(&out, sphere.radius)
		scene_write_vec3(&out, sphere.rotation)
		scene_write_u32(&out, u32(sphere.uv_projection))
	}

	scene_write_u32(&out, u32(scene_data.cube_count))
	for i in 0 ..< scene_data.cube_count {
		cube := &scene_data.cubes[i]
		scene_write_vec3(&out, {cube.x, cube.y, cube.z})
		scene_write_material(&out, cube.mat)
		scene_write_vec3(&out, cube.size)
		scene_write_vec3(&out, cube.rotation)
	}

	scene_write_u32(&out, u32(scene_data.cone_count))
	for i in 0 ..< scene_data.cone_count {
		cone := &scene_data.cones[i]
		scene_write_vec3(&out, {cone.x, cone.y, cone.z})
		scene_write_material(&out, cone.mat)
		scene_write_f32(&out, cone.radius)
		scene_write_f32(&out, cone.height)
		scene_write_vec3(&out, cone.rotation)
	}

	scene_write_u32(&out, u32(scene_data.triangle_count))
	for i in 0 ..< scene_data.triangle_count {
		triangle := &scene_data.triangles[i]
		for point in triangle.pos {
			scene_write_vec3(&out, point)
		}
		scene_write_material(&out, triangle.mat)
	}

	scene_write_u32(&out, u32(scene_data.surface_count))
	for i in 0 ..< scene_data.surface_count {
		surface := &scene_data.surfaces[i]
		scene_write_vec3(&out, {surface.x, surface.y, surface.z})
		scene_write_material(&out, surface.mat)
		scene_write_vec3(&out, surface.dir)
	}

	scene_write_u32(&out, u32(scene_data.mesh_count))
	for i in 0 ..< scene_data.mesh_count {
		mesh := &meshes[i]
		if mesh.source_path == "" {
			delete(out)
			return nil, "a mesh has no obj source path", false
		}
		scene_write_vec3(&out, {mesh.x, mesh.y, mesh.z})
		scene_write_material(&out, mesh.mat)
		scene_write_vec3(&out, mesh.rotation)
		scene_write_vec3(&out, mesh.scale)
		scene_write_string(&out, mesh.source_path)
	}

	scene_write_u32(&out, u32(scene_data.light_count))
	for i in 0 ..< scene_data.light_count {
		switch light in scene_data.lights[i] {
		case PointLight:
			scene_write_u32(&out, 0)
			scene_write_vec3(&out, {light.x, light.y, light.z})
			scene_write_color(&out, light.col)
			scene_write_f32(&out, light.intensity)
		case DirectionalLight:
			scene_write_u32(&out, 1)
			scene_write_vec3(&out, light.rotation)
			scene_write_color(&out, light.col)
			scene_write_f32(&out, light.intensity)
		case nil:
			scene_write_u32(&out, 1)
			scene_write_vec3(&out, {})
			scene_write_color(&out, {})
			scene_write_f32(&out, 0)
		}
	}

	return out[:], "", true
}

// read cursor. a short read clears ok and every later read stays zero.

Scene_Reader :: struct {
	data: []byte,
	pos:  int,
	ok:   bool,
}

scene_read_u8 :: proc(reader: ^Scene_Reader) -> u8 {
	if !reader.ok || reader.pos >= len(reader.data) {
		reader.ok = false
		return 0
	}

	value := reader.data[reader.pos]
	reader.pos += 1
	return value
}

scene_read_u32 :: proc(reader: ^Scene_Reader) -> u32 {
	value: u32
	for shift in 0 ..< 4 {
		value |= u32(scene_read_u8(reader)) << (8 * u32(shift))
	}
	return value
}

scene_read_i32 :: proc(reader: ^Scene_Reader) -> i32 {
	return i32(scene_read_u32(reader))
}

scene_read_f32 :: proc(reader: ^Scene_Reader) -> f32 {
	return transmute(f32)scene_read_u32(reader)
}

scene_read_color :: proc(reader: ^Scene_Reader) -> rl.Color {
	return {scene_read_u8(reader), scene_read_u8(reader), scene_read_u8(reader), scene_read_u8(reader)}
}

scene_read_vec2 :: proc(reader: ^Scene_Reader) -> rl.Vector2 {
	return {scene_read_f32(reader), scene_read_f32(reader)}
}

scene_read_vec3 :: proc(reader: ^Scene_Reader) -> rl.Vector3 {
	return {scene_read_f32(reader), scene_read_f32(reader), scene_read_f32(reader)}
}

scene_read_string :: proc(reader: ^Scene_Reader) -> string {
	length := int(scene_read_u32(reader))
	if !reader.ok || length < 0 || length > SCENE_FILE_MAX_STRING || length > len(reader.data) - reader.pos {
		reader.ok = false
		return ""
	}

	text := string(reader.data[reader.pos:reader.pos + length])
	reader.pos += length
	return strings.clone(text)
}

scene_read_count :: proc(reader: ^Scene_Reader) -> int {
	count := int(scene_read_u32(reader))
	if !reader.ok || count < 0 || count > SCENE_MAX_PER_KIND {
		reader.ok = false
		return 0
	}

	return count
}

// free the owned parts of one temporary material.
scene_free_material :: proc(mat: ^Material) {
	if mat == nil {
		return
	}

	#partial switch &shader in mat.shader {
	case Texture_Shader:
		delete(shader.data)
		delete(shader.normal_data)
		if shader.path != "" {
			delete(shader.path)
		}
		if shader.normal_path != "" {
			delete(shader.normal_path)
		}
		shader.data = nil
		shader.normal_data = nil
		shader.path = ""
		shader.normal_path = ""
	}
}

// free a temporary scene that never went live, or went live and
// was zeroed by the apply step. safe on zero and partial scenes.
scene_data_free :: proc(scene: ^Scene_Data) {
	if scene == nil {
		return
	}

	for i in 0 ..< scene.sphere_count {
		scene_free_material(&scene.spheres[i].mat)
	}
	for i in 0 ..< scene.cube_count {
		scene_free_material(&scene.cubes[i].mat)
	}
	for i in 0 ..< scene.cone_count {
		scene_free_material(&scene.cones[i].mat)
	}
	for i in 0 ..< scene.triangle_count {
		scene_free_material(&scene.triangles[i].mat)
	}
	for i in 0 ..< scene.surface_count {
		scene_free_material(&scene.surfaces[i].mat)
	}
	for i in 0 ..< scene.mesh_count {
		scene_free_material(&scene.meshes[i].mat)
		mesh_free_data(&scene.meshes[i])
	}

	scene^ = {}
}

scene_read_material :: proc(reader: ^Scene_Reader, mat: ^Material) {
	mat.phong_exp = scene_read_f32(reader)
	mat.reflectivity = scene_read_f32(reader)

	kind := scene_read_u32(reader)
	switch kind {
	case 0:
		mat.shader = Plain_Color_Shader{scene_read_color(reader)}
	case 1:
		shader: Checkerboard_Shader
		shader.col1 = scene_read_color(reader)
		shader.col2 = scene_read_color(reader)
		shader.size = scene_read_f32(reader)
		shader.uv_offset = scene_read_vec2(reader)
		projection := scene_read_u32(reader)
		if reader.ok && projection <= u32(Sphere_UV_Projection.EQUIRECTANGULAR) {
			shader.projection = Sphere_UV_Projection(projection)
		} else {
			reader.ok = false
		}
		shader.uv_scale = scene_read_vec2(reader)
		mat.shader = shader
	case 2:
		shader: Texture_Shader
		shader.path = scene_read_string(reader)
		shader.normal_path = scene_read_string(reader)
		shader.uv_scale = scene_read_vec2(reader)
		filter := scene_read_u32(reader)
		if reader.ok && filter <= u32(Texture_Filter.BILINEAR) {
			shader.filter = Texture_Filter(filter)
		} else {
			reader.ok = false
		}
		shader.normal_strength = scene_read_f32(reader)
		mat.shader = shader
	case:
		reader.ok = false
	}
}

// load the texture pixels of one temporary material from its paths.
// a missing file fails the whole decode, so the live scene stays.
scene_load_material_textures :: proc(mat: ^Material) -> (message: string, ok: bool) {
	shader, is_texture := mat.shader.(Texture_Shader)
	if !is_texture {
		return "", true
	}

	if shader.path == "" {
		if shader.normal_path != "" {
			return "a texture has a normal path but no texture path", false
		}
		return "", true
	}

	path_text := strings.clone_to_cstring(shader.path, context.temp_allocator)
	width, height, data, loaded := texture_load_rgba(path_text)
	if !loaded {
		return fmt.tprintf("could not load texture file: %s", shader.path), false
	}
	shader.width = width
	shader.height = height
	shader.data = data

	if shader.normal_path != "" {
		normal_text := strings.clone_to_cstring(shader.normal_path, context.temp_allocator)
		n_width, n_height, n_data, n_loaded := texture_load_rgba(normal_text)
		if !n_loaded {
			delete(shader.data)
			return fmt.tprintf("could not load normal map file: %s", shader.normal_path), false
		}
		shader.normal_width = n_width
		shader.normal_height = n_height
		shader.normal_data = n_data
	}

	mat.shader = shader
	return "", true
}


// free a partial temporary scene and build the failure result.
scene_decode_fail :: proc(scene: ^Scene_Data, reader: ^Scene_Reader, text: string) -> (Scene_Data, string, bool) {
	scene_data_free(scene)
	if !reader.ok {
		return {}, fmt.tprintf("scene file is truncated or corrupt (%s)", text), false
	}
	return {}, text, false
}

// parse scene file bytes into a temporary scene. on failure the
// temporary scene is freed here and the message says why. the
// live scene is never touched by this procedure.
scene_file_decode :: proc(data: []byte) -> (scene: Scene_Data, message: string, ok: bool) {
	reader := Scene_Reader{data = data, ok = true}

	magic_text := SCENE_FILE_MAGIC
	for i in 0 ..< len(magic_text) {
		if scene_read_u8(&reader) != magic_text[i] {
			return {}, "not a casting scene file (bad magic)", false
		}
	}

	version := scene_read_u32(&reader)
	if !reader.ok {
		return {}, "scene file is truncated (header)", false
	}
	if version != SCENE_FILE_VERSION {
		return {}, fmt.tprintf(
			"unsupported scene file version %d (this build reads version %d)",
			version,
			SCENE_FILE_VERSION,
		), false
	}

	settings := &scene.settings
	background_mode := scene_read_u32(&reader)
	if reader.ok && background_mode <= u32(Background_Mode.PLAIN_COLOR) {
		settings.background_mode = Background_Mode(background_mode)
	} else {
		reader.ok = false
	}
	settings.background_color = scene_read_color(&reader)
	settings.render_width = scene_read_i32(&reader)
	settings.render_height = scene_read_i32(&reader)
	settings.camera_origin = scene_read_vec3(&reader)
	settings.camera_rotation_degrees = scene_read_f32(&reader)
	settings.camera_pitch_degrees = scene_read_f32(&reader)
	settings.field_of_view_degrees = scene_read_f32(&reader)
	settings.fog_density = scene_read_f32(&reader)
	settings.ambient_light_scale = scene_read_f32(&reader)
	settings.specular_light_cap = scene_read_f32(&reader)
	settings.specular_intensity_scale = scene_read_f32(&reader)
	settings.shadow_ray_bias = scene_read_f32(&reader)
	settings.reflection_ray_bias = scene_read_f32(&reader)
	settings.max_reflection_bounces = scene_read_i32(&reader)
	settings.screen_tile_size = scene_read_i32(&reader)
	settings.primary_culling = scene_read_u8(&reader) != 0
	settings.progressive_render = scene_read_u8(&reader) != 0
	if !reader.ok {
		return scene_decode_fail(&scene, &reader, "settings")
	}

	scene.sphere_count = scene_read_count(&reader)
	for i in 0 ..< scene.sphere_count {
		sphere := &scene.spheres[i]
		position := scene_read_vec3(&reader)
		sphere.x, sphere.y, sphere.z = position.x, position.y, position.z
		scene_read_material(&reader, &sphere.mat)
		sphere.radius = scene_read_f32(&reader)
		sphere.rotation = scene_read_vec3(&reader)
		projection := scene_read_u32(&reader)
		if reader.ok && projection <= u32(Sphere_UV_Projection.EQUIRECTANGULAR) {
			sphere.uv_projection = Sphere_UV_Projection(projection)
		} else {
			reader.ok = false
		}
	}
	if !reader.ok {
		return scene_decode_fail(&scene, &reader, "spheres")
	}

	scene.cube_count = scene_read_count(&reader)
	for i in 0 ..< scene.cube_count {
		cube := &scene.cubes[i]
		position := scene_read_vec3(&reader)
		cube.x, cube.y, cube.z = position.x, position.y, position.z
		scene_read_material(&reader, &cube.mat)
		cube.size = scene_read_vec3(&reader)
		cube.rotation = scene_read_vec3(&reader)
	}
	if !reader.ok {
		return scene_decode_fail(&scene, &reader, "cubes")
	}

	scene.cone_count = scene_read_count(&reader)
	for i in 0 ..< scene.cone_count {
		cone := &scene.cones[i]
		position := scene_read_vec3(&reader)
		cone.x, cone.y, cone.z = position.x, position.y, position.z
		scene_read_material(&reader, &cone.mat)
		cone.radius = scene_read_f32(&reader)
		cone.height = scene_read_f32(&reader)
		cone.rotation = scene_read_vec3(&reader)
	}
	if !reader.ok {
		return scene_decode_fail(&scene, &reader, "cones")
	}

	scene.triangle_count = scene_read_count(&reader)
	for i in 0 ..< scene.triangle_count {
		triangle := &scene.triangles[i]
		for point_index in 0 ..< 3 {
			triangle.pos[point_index] = scene_read_vec3(&reader)
		}
		scene_read_material(&reader, &triangle.mat)
	}
	if !reader.ok {
		return scene_decode_fail(&scene, &reader, "triangles")
	}

	scene.surface_count = scene_read_count(&reader)
	for i in 0 ..< scene.surface_count {
		surface := &scene.surfaces[i]
		position := scene_read_vec3(&reader)
		surface.x, surface.y, surface.z = position.x, position.y, position.z
		scene_read_material(&reader, &surface.mat)
		surface.dir = scene_read_vec3(&reader)
	}
	if !reader.ok {
		return scene_decode_fail(&scene, &reader, "surfaces")
	}

	scene.mesh_count = scene_read_count(&reader)
	for i in 0 ..< scene.mesh_count {
		mesh := &scene.meshes[i]
		position := scene_read_vec3(&reader)
		mesh.x, mesh.y, mesh.z = position.x, position.y, position.z
		scene_read_material(&reader, &mesh.mat)
		mesh.rotation = scene_read_vec3(&reader)
		mesh.scale = scene_read_vec3(&reader)
		mesh.source_path = scene_read_string(&reader)
		if !reader.ok {
			return scene_decode_fail(&scene, &reader, "meshes")
		}
		if mesh.source_path == "" {
			return scene_decode_fail(&scene, &reader, "a mesh entry has no obj source path")
		}
		parsed_mesh, parsed_ok := obj_load_file(mesh.source_path)
		if !parsed_ok {
			return scene_decode_fail(&scene, &reader, fmt.tprintf("could not load obj file: %s", mesh.source_path))
		}
		mesh.verts = parsed_mesh.verts
		mesh.uvs = parsed_mesh.uvs
		mesh.norms = parsed_mesh.norms
		mesh.faces = parsed_mesh.faces
	}

	scene.light_count = scene_read_count(&reader)
	for i in 0 ..< scene.light_count {
		light_kind := scene_read_u32(&reader)
		switch light_kind {
		case 0:
			point: PointLight
			position := scene_read_vec3(&reader)
			point.x, point.y, point.z = position.x, position.y, position.z
			point.col = scene_read_color(&reader)
			point.intensity = scene_read_f32(&reader)
			scene.lights[i] = point
		case 1:
			directional: DirectionalLight
			directional.rotation = scene_read_vec3(&reader)
			directional.col = scene_read_color(&reader)
			directional.intensity = scene_read_f32(&reader)
			scene.lights[i] = directional
		case:
			reader.ok = false
		}
	}
	if !reader.ok {
		return scene_decode_fail(&scene, &reader, "lights")
	}

	if reader.pos != len(reader.data) {
		return scene_decode_fail(&scene, &reader, "trailing bytes after the lights")
	}

	// texture pixels load last, before anything goes live.
	texture_materials: [6 * SCENE_MAX_PER_KIND]^Material
	material_count := 0
	for i in 0 ..< scene.sphere_count {
		texture_materials[material_count] = &scene.spheres[i].mat
		material_count += 1
	}
	for i in 0 ..< scene.cube_count {
		texture_materials[material_count] = &scene.cubes[i].mat
		material_count += 1
	}
	for i in 0 ..< scene.cone_count {
		texture_materials[material_count] = &scene.cones[i].mat
		material_count += 1
	}
	for i in 0 ..< scene.triangle_count {
		texture_materials[material_count] = &scene.triangles[i].mat
		material_count += 1
	}
	for i in 0 ..< scene.surface_count {
		texture_materials[material_count] = &scene.surfaces[i].mat
		material_count += 1
	}
	for i in 0 ..< scene.mesh_count {
		texture_materials[material_count] = &scene.meshes[i].mat
		material_count += 1
	}

	for material_index in 0 ..< material_count {
		texture_message, texture_ok := scene_load_material_textures(texture_materials[material_index])
		if !texture_ok {
			return scene_decode_fail(&scene, &reader, texture_message)
		}
	}

	return scene, "", true
}

// make a decoded scene live. the caller runs this only while no
// render job reads the scene. the owned parts move into the live
// scene. the caller copy of the scene value must not be freed after.
scene_file_apply :: proc(decoded: Scene_Data) {
	scene := decoded

	for i in 0 ..< sphere_count {
		material_unbind_texture(&spheres[i].mat)
	}
	for i in 0 ..< cube_count {
		material_unbind_texture(&cubes[i].mat)
	}
	for i in 0 ..< cone_count {
		material_unbind_texture(&cones[i].mat)
	}
	for i in 0 ..< triangle_count {
		material_unbind_texture(&triangles[i].mat)
	}
	for i in 0 ..< surface_count {
		material_unbind_texture(&surfaces[i].mat)
	}
	for i in 0 ..< mesh_count {
		material_unbind_texture(&meshes[i].mat)
		mesh_free_data(&meshes[i])
	}

	spheres = scene.spheres
	sphere_count = scene.sphere_count
	cubes = scene.cubes
	cube_count = scene.cube_count
	cones = scene.cones
	cone_count = scene.cone_count
	triangles = scene.triangles
	triangle_count = scene.triangle_count
	surfaces = scene.surfaces
	surface_count = scene.surface_count
	meshes = scene.meshes
	mesh_count = scene.mesh_count
	lights = scene.lights
	light_count = scene.light_count
	render_settings = scene.settings
	scene_initialized = true

	// the owned parts are live now. this copy owns nothing more.
	scene = {}

	compile_scene()

	// drafts and slots pointed at the old live objects. reset the
	// inspector, then select the first live object if there is one.
	inspector_shutdown()
	gui_inspector_apply_failed = false
	for kind in INSPECTOR_KIND_ORDER {
		if inspector_kind_count(kind) > 0 {
			inspector_select(kind, 0)
			break
		}
	}

	scene_log(
		.INFO,
		fmt.tprintf(
			"scene loaded: %d spheres, %d cubes, %d cones, %d triangles, %d surfaces, %d meshes, %d lights",
			sphere_count,
			cube_count,
			cone_count,
			triangle_count,
			surface_count,
			mesh_count,
			light_count,
		),
	)
}

// queue one decoded scene for the idle apply path. a second queue
// while one waits frees the new scene and keeps the first one.
scene_file_queue :: proc(decoded: Scene_Data) -> bool {
	if scene_file_pending_valid {
		scene := decoded
		scene_data_free(&scene)
		scene_log(.WARNING, "scene load ignored: a scene change is already pending")
		return false
	}

	scene_file_pending = decoded
	scene_file_pending_valid = true
	return true
}

// run the queued scene load now. the gui apply path calls this
// only while no render job is active.
scene_file_apply_pending :: proc() -> bool {
	if !scene_file_pending_valid {
		return false
	}

	pending := scene_file_pending
	scene_file_pending = {}
	scene_file_pending_valid = false
	scene_file_apply(pending)
	return true
}

// copy the live settings into the gui draft controls after a load.
scene_file_sync_gui_settings :: proc() {
	gui_draft_settings = render_settings
	gui_background_red = f32(render_settings.background_color.r)
	gui_background_green = f32(render_settings.background_color.g)
	gui_background_blue = f32(render_settings.background_color.b)
	gui_background_alpha = f32(render_settings.background_color.a)

	strings.builder_reset(&gui_render_width_input)
	strings.write_string(&gui_render_width_input, fmt.tprintf("%d", render_settings.render_width))
	strings.builder_reset(&gui_render_height_input)
	strings.write_string(&gui_render_height_input, fmt.tprintf("%d", render_settings.render_height))
}

// decode scene bytes and queue the scene for the idle apply
// path. this is the buffer mirror of scene_file_encode_scene.
// a bad input changes nothing and the message says why.
scene_file_load_data :: proc(data: []byte) -> (message: string, ok: bool) {
	decoded, decode_message, decoded_ok := scene_file_decode(data)
	if !decoded_ok {
		return decode_message, false
	}

	if !scene_file_queue(decoded) {
		return "a scene change is already pending", false
	}

	return "", true
}

// read one scene file and queue it. a bad file changes nothing.
scene_file_load_path :: proc(path: string) -> bool {
	data, loaded := read_entire_file(path)
	if !loaded {
		scene_log(.ERROR, fmt.tprintf("scene load failed: could not read %s", path))
		return false
	}
	defer delete(data)

	message, queued := scene_file_load_data(data)
	if !queued {
		scene_log(.ERROR, fmt.tprintf("scene load failed: %s (%s)", path, message))
		return false
	}

	scene_log(.INFO, fmt.tprintf("scene file read: %s", path))
	return true
}

scene_file_ensure_extension :: proc(path: string) -> string {
	if file_picker_has_suffix(path, SCENE_FILE_EXTENSION) {
		return path
	}

	return fmt.tprintf("%s%s", path, SCENE_FILE_EXTENSION)
}

// encode any scene value and write the bytes to one path. this
// is the file mirror of scene_file_encode_scene, for generators
// that build a scene once and keep it as a binary file. the
// write goes through the same file wrapper as the user save,
// so a native path writes a real file.
scene_file_save_scene :: proc(scene_data: Scene_Data, path: string) -> bool {
	target := scene_file_ensure_extension(path)

	data, message, encoded := scene_file_encode_scene(scene_data)
	if !encoded {
		scene_log(.ERROR, fmt.tprintf("scene save failed: %s", message))
		return false
	}
	defer delete(data)

	if !write_entire_file(target, data) {
		scene_log(.ERROR, fmt.tprintf("scene save failed: could not write %s", target))
		return false
	}

	scene_log(.INFO, fmt.tprintf("scene saved: %s", target))
	return true
}

// encode the live scene and deliver the bytes to one path.
scene_file_save_path :: proc(path: string) -> bool {
	target := scene_file_ensure_extension(path)

	data, message, encoded := scene_file_encode()
	if !encoded {
		scene_log(.ERROR, fmt.tprintf("scene save failed: %s", message))
		return false
	}
	defer delete(data)

	delivered_path, delivered := scene_file_deliver(data, target)
	if !delivered {
		scene_log(.ERROR, fmt.tprintf("scene save failed: could not write %s", delivered_path))
		return false
	}

	scene_log(.INFO, fmt.tprintf("scene saved: %s", delivered_path))
	return true
}

// the save button. native opens the save dialog. the web build
// has no save dialog, so it downloads the bytes like a picture.
scene_file_save_clicked :: proc() {
	when ODIN_OS == .JS {
		scene_file_save_path("")
		return
	}

	if file_picker_open_for_scene(scene_path_buffer[:], true) {
		file_picker_close()
		return
	}

	initial_path := string(scene_path_buffer[:scene_path_length])
	if initial_path == "" {
		initial_path = "scene" + SCENE_FILE_EXTENSION
	}
	file_picker_open_scene_save(scene_path_buffer[:], &scene_path_length, initial_path)
}

// the load button. it opens the open dialog in both builds.
scene_file_load_clicked :: proc() {
	if file_picker_open_for_scene(scene_path_buffer[:], false) {
		file_picker_close()
		return
	}

	initial_path := string(scene_path_buffer[:scene_path_length])
	file_picker_open_scene(scene_path_buffer[:], &scene_path_length, initial_path)
}

// draw the scene picker for one frame and act on a finished pick.
scene_file_picker_draw :: proc() {
	if file_picker_open_for_scene(scene_path_buffer[:], false) && file_picker_draw() {
		path_text := string(scene_path_buffer[:scene_path_length])
		scene_file_load_path(path_text)
		return
	}

	if file_picker_open_for_scene(scene_path_buffer[:], true) && file_picker_draw() {
		path_text := string(scene_path_buffer[:scene_path_length])
		scene_file_save_path(path_text)
	}
}
