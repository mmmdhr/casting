package game

import "core:fmt"
import m "core:math"
import l "core:math/linalg"
import "core:sys/info"
import rl "vendor:raylib"

RENDER_PREVIEW_MAX_DIMENSION :: 16

// the tile list uses the tile size and the render size of the current job.
// it grows and shrinks only when a job starts from the main thread.
tile_masks: [][]Cull_Mask

// one pyramid stage. the last stage is the full size.
Render_Stage :: struct {
	width, height: int,
}

Progressive_Render_Job :: struct {
	pixels:          []rl.Color,
	stages:          [dynamic]Render_Stage,
	screen_plane:    rl.Vector4,
	camera_rotation: l.Matrix3f32,
	screen_x:        []f32,
	screen_z:        []f32,
	width, height:   int,
	tile_size:       int,
	stage_index:     int,
	// the next row to claim. the executor mutex guards it in a stage.
	next_row:        int,
	background:      rl.Color,
	primary_culling: bool,
	target_is_shown: bool,
	active:          bool,
}

g_render_job: Progressive_Render_Job
g_render_restart_requested: bool
g_render_cancelled: bool
g_render_completed: bool
g_render_stage_in_flight: bool

// the size of the preview rect that is valid in the shown texture now.
// zero means the whole shown texture is valid. a preview publish writes
// only its rect. draw scales that rect to the viewport rect.
g_render_preview_width: int
g_render_preview_height: int

// the page calls this before main_start to select the render mode. it
// only writes the one flag, so it needs no context yet.
@(export)
web_set_progressive_render :: proc "c" (enabled: int) {
	render_settings.progressive_render = enabled != 0
}

free_tile_lists :: proc() {
	for tile_row in tile_masks {
		delete(tile_row)
	}

	delete(tile_masks)
	tile_masks = nil
}

ensure_tile_lists :: proc(tile_row_count, tile_column_count: int) {
	if len(tile_masks) == tile_row_count &&
	   tile_row_count > 0 &&
	   len(tile_masks[0]) == tile_column_count {
		return
	}

	if tile_row_count == 0 && len(tile_masks) == 0 {
		return
	}

	free_tile_lists()
	tile_masks = make([][]Cull_Mask, tile_row_count)
	for tile_row_index in 0 ..< tile_row_count {
		tile_masks[tile_row_index] = make([]Cull_Mask, tile_column_count)
	}
}

job_tile_mask :: proc(job: ^Progressive_Render_Job, pixel_x, pixel_y: int) -> ^Cull_Mask {
	tile_size := max(1, job.tile_size)
	tile_column := pixel_x / tile_size
	tile_row := pixel_y / tile_size
	if tile_row < 0 ||
	   tile_row >= len(tile_masks) ||
	   tile_column < 0 ||
	   tile_column >= len(tile_masks[tile_row]) {
		return &no_culling
	}

	return &tile_masks[tile_row][tile_column]
}

// test bounds against the four inward-facing planes of each screen tile.
// unlike projecting corners, this also handles objects crossing the camera plane.
build_tile_masks :: proc(job: ^Progressive_Render_Job) {
	depth := job.screen_plane.y
	tile_size := max(1, job.tile_size)
	tile_row_count := (job.height + tile_size - 1) / tile_size
	tile_column_count := (job.width + tile_size - 1) / tile_size
	ensure_tile_lists(tile_row_count, tile_column_count)
	for ty in 0 ..< (job.height + tile_size - 1) / tile_size {
		top := job.screen_z[ty * tile_size]
		bottom := job.screen_z[min((ty + 1) * tile_size, job.height) - 1]
		for tx in 0 ..< (job.width + tile_size - 1) / tile_size {
			left := job.screen_x[tx * tile_size]
			right := job.screen_x[min((tx + 1) * tile_size, job.width) - 1]
			mask := &tile_masks[ty][tx]
			mask^ = {}
			planes := [4]rl.Vector3 {
				{depth, -left, 0},
				{-depth, right, 0},
				{0, -bottom, depth},
				{0, top, -depth},
			}

			for plane in planes {
				n := l.normalize(plane * job.camera_rotation)
				for sp, i in spheres[:sphere_count] {
					if l.dot(n, sp - render_settings.camera_origin) < -sp.radius - 1e-5 {
						mask.sphere[i] = true
					}
				}

				for tr, i in triangles[:triangle_count] {
					if l.dot(n, tr.pos[0] - render_settings.camera_origin) < -1e-5 &&
					   l.dot(n, tr.pos[1] - render_settings.camera_origin) < -1e-5 &&
					   l.dot(n, tr.pos[2] - render_settings.camera_origin) < -1e-5 {
						mask.triangle[i] = true
					}
				}

				for cu, i in cubes[:cube_count] {
					local := l.matrix_mul_vector(l.transpose(cu.rotation_matrix), n)
					extent :=
						l.dot(rl.Vector3{abs(local.x), abs(local.y), abs(local.z)}, cu.size) / 2
					if l.dot(n, cu - render_settings.camera_origin) < -extent - 1e-5 {
						mask.cube[i] = true
					}
				}

				for co, i in cones[:cone_count] {
					local := l.matrix_mul_vector(l.transpose(co.rotation_matrix), n)
					base := co.radius * m.sqrt(local.x * local.x + local.y * local.y)
					if l.dot(n, co - render_settings.camera_origin) < -max(base, co.height * local.z) - 1e-5 {
						mask.cone[i] = true
					}
				}
			}

			// a plane is unreachable if all corner rays point away from it.
			for su, i in surfaces[:surface_count] {
				offset := l.dot(su - render_settings.camera_origin, su.dir)
				n := l.matrix_mul_vector(job.camera_rotation, su.dir)
				if offset < 0 {
					n = -n
				}
				best := max(left * n.x, right * n.x) + depth * n.y + max(top * n.z, bottom * n.z)
				mask.surface[i] = best < -1e-5

				// distant checks can alias
			}
		}
	}
}

render_color_at :: proc(
	screen_plane: rl.Vector4,
	screen_x, screen_z: f32,
	camera_rotation: l.Matrix3f32,
	background: rl.Color,
	mask: ^Cull_Mask,
) -> rl.Color {
	ray_dir := l.normalize(rl.Vector3{screen_x, screen_plane.y, screen_z})
	ray_dir *= camera_rotation
	pixel_color, first_hit_distance := trace_ray(render_settings.camera_origin, ray_dir, background, mask)
	if first_hit_distance >= 0 {
		fog_color := sample_background(ray_dir, background)
		pixel_color = fog(first_hit_distance, pixel_color, fog_color)
	}
	return pixel_color
}

// build the stage list from the full size backwards. each step
// quarters both sizes with a ceiling. the chain stops before a
// stage at the preview limit. the first stage is the small preview
// from halving backwards instead. its largest size is at most the
// preview limit. the last stage is the exact full size. for
// example 400 gives 13, 25, 100, 400.
build_render_stages :: proc(stages: ^[dynamic]Render_Stage, width, height: int, progressive: bool) {
	clear(stages)
	if width <= 0 || height <= 0 {
		return
	}

	if !progressive || max(width, height) <= RENDER_PREVIEW_MAX_DIMENSION {
		append(stages, Render_Stage{width = width, height = height})
		return
	}

	backward: [64]Render_Stage
	backward_count := 0
	stage_w, stage_h := width, height
	for {
		backward[backward_count] = {width = stage_w, height = stage_h}
		backward_count += 1
		next_w := (stage_w + 3) / 4
		next_h := (stage_h + 3) / 4
		if max(next_w, next_h) <= RENDER_PREVIEW_MAX_DIMENSION {
			break
		}

		stage_w = next_w
		stage_h = next_h
	}

	preview_w, preview_h := width, height
	for max(preview_w, preview_h) > RENDER_PREVIEW_MAX_DIMENSION {
		preview_w = (preview_w + 1) / 2
		preview_h = (preview_h + 1) / 2
	}

	append(stages, Render_Stage{width = preview_w, height = preview_h})
	for backward_index := backward_count - 1; backward_index >= 0; backward_index -= 1 {
		append(stages, backward[backward_index])
	}
}

// trace one ray for each pixel in the stage rows. the rows are compact
// and row major at the start of the job pixels. uploads finish at the
// stage boundary. so each stage may reuse that one shared buffer.
// a preview stage maps each pixel to the full size tile that holds its
// center. the full stage uses the exact final rays.
render_stage_rows :: proc(job: ^Progressive_Render_Job, y0, y1: int) {
	stage := job.stages[job.stage_index]
	is_full := stage.width == job.width && stage.height == job.height
	plane := job.screen_plane
	step_x := -2 * plane.x / f32(stage.width)
	step_z := 2 * plane.z / f32(stage.height)

	for y in y0 ..< y1 {
		screen_z := plane.z - (f32(y) + 0.5) * step_z
		if is_full {
			screen_z = job.screen_z[y]
		}

		full_y := y
		if job.primary_culling && !is_full {
			full_y = clamp(((2 * y + 1) * job.height) / (2 * stage.height), 0, job.height - 1)
		}
		screen_x := plane.x + 0.5 * step_x
		for x in 0 ..< stage.width {
			if is_full {
				screen_x = job.screen_x[x]
			}

			mask := &no_culling
			if job.primary_culling {
				full_x := x
				if !is_full {
					full_x = clamp(((2 * x + 1) * job.width) / (2 * stage.width), 0, job.width - 1)
				}
				mask = job_tile_mask(job, full_x, full_y)
			}

			color := render_color_at(plane, screen_x, screen_z, job.camera_rotation, job.background, mask)
			job.pixels[y * stage.width + x] = color
			screen_x += step_x
		}
	}
}

// run one stage. workers claim one row at a time under the executor
// mutex. the mutex is not held while a worker traces a row. the row
// counter resets in executor_start before workers wake. a direct
// call must reset the counter first. the executor calls this proc.
render_worker :: proc(id, count: int) {
	if count <= 0 || id < 0 || id >= count || !g_render_job.active {
		return
	}

	if g_render_job.stage_index < 0 || g_render_job.stage_index >= len(g_render_job.stages) {
		return
	}

	stage := g_render_job.stages[g_render_job.stage_index]
	for {
		row, valid := executor_claim_row(stage.height)
		if !valid {
			break
		}

		render_stage_rows(&g_render_job, row, row + 1)
	}
}

// publish one finished stage to the texture. a preview goes to its own
// rect at the top left. its data is compact. the texture filter is point
// for a preview. point stops bilinear sampling from bleeding past the
// rect edge. the full stage restores the viewport filter.
publish_render_stage :: proc(texture: rl.Texture2D) {
	if texture.id == 0 {
		return
	}

	job := &g_render_job
	stage := job.stages[job.stage_index]
	if stage.width == job.width && stage.height == job.height {
		rl.UpdateTexture(texture, rawptr(&job.pixels[0]))
		apply_viewport_filter_to_texture(texture)
		if job.target_is_shown {
			g_render_preview_width = 0
			g_render_preview_height = 0
			gizmo_capture_shown_after_publish(true)
		}
		return
	}

	data := job.pixels[:stage.width * stage.height]
	rl.UpdateTextureRec(texture, rl.Rectangle{0, 0, f32(stage.width), f32(stage.height)}, rawptr(&data[0]))
	rl.SetTextureFilter(texture, rl.TextureFilter.POINT)
	if job.target_is_shown {
		g_render_preview_width = stage.width
		g_render_preview_height = stage.height
		gizmo_capture_shown_after_publish(true)
	}
}

render_worker_count :: proc() -> int {
	_, logical_cores, ok := info.cpu_core_count()
	return 1 if !ok else max(1, logical_cores - 1)
}

reusable_list :: proc(previous_list: []$Element, needed_length: int) -> []Element {
	if len(previous_list) == needed_length {
		return previous_list
	}

	delete(previous_list)
	return make([]Element, needed_length)
}

progressive_render_start :: proc(
	pixels: []rl.Color,
	screen_plane: rl.Vector4,
	width, height: int,
	background: rl.Color,
	texture: rl.Texture2D,
) {
	if g_render_job.active {
		scene_log(.ERROR, "render start failed: a render is already active")
		return
	}

	if width <= 0 ||
	   height <= 0 ||
	   len(pixels) != width * height ||
	   texture.id == 0 {
		scene_log(
			.ERROR,
			fmt.tprintf(
				"render start failed: %dx%d with %d pixels",
				width,
				height,
				len(pixels),
			),
		)
		g_render_job.active = false
		g_render_completed = false
		return
	}

	previous_stages := g_render_job.stages
	previous_screen_x := g_render_job.screen_x
	previous_screen_z := g_render_job.screen_z

	g_render_completed = false
	g_render_job = Progressive_Render_Job {
		pixels          = pixels,
		screen_plane    = screen_plane,
		width           = width,
		height          = height,
		background      = background,
		tile_size       = max(1, int(render_settings.screen_tile_size)),
		primary_culling = render_settings.primary_culling,
		target_is_shown = texture.id == g_screen_tex.id,
		active          = true,
	}
	g_render_job.stages = previous_stages
	g_render_job.screen_x = reusable_list(previous_screen_x, width)
	g_render_job.screen_z = reusable_list(previous_screen_z, height)
	pitch := f32(m.to_radians(render_settings.camera_pitch_degrees))
	yaw := f32(m.to_radians(render_settings.camera_rotation_degrees))
	g_render_job.camera_rotation = l.matrix3_from_euler_angles_xz(pitch, yaw)
	step_x := 1.0 / f32(width)
	step_z := 2 * screen_plane.z / f32(height)
	ray_x := screen_plane.x - step_x * 0.5
	for x in 0 ..< width {
		g_render_job.screen_x[x] = ray_x
		ray_x += step_x
	}
	ray_origin_z := screen_plane.z - step_z * 0.5
	for y in 0 ..< height {
		g_render_job.screen_z[y] = ray_origin_z - step_z * f32(y)
	}
	build_render_stages(
		&g_render_job.stages,
		width,
		height,
		render_settings.progressive_render,
	)
	if g_render_job.primary_culling {
		build_tile_masks(&g_render_job)
	}
	g_render_stage_in_flight = true
	executor_start()
}

// what the update does after it publishes a finished stage.
Render_Stage_Action :: enum {
	NEXT_STAGE,
	COMPLETE,
	CANCEL_AFTER_PUBLISH,
}

// decide the stage boundary action. a pending change never blocks the
// publish of the stage that just finished. the caller publishes first.
// only then does a pending change cancel the job, so the next job
// starts with the latest settings. a change on the last stage also
// cancels. the last stage is stale then, so it must not complete a
// pending resize or count as the final result for the new settings.
render_stage_action :: proc(restart_requested, is_last_stage: bool) -> Render_Stage_Action {
	if restart_requested {
		return .CANCEL_AFTER_PUBLISH
	}

	if is_last_stage {
		return .COMPLETE
	}

	return .NEXT_STAGE
}

// publish each finished stage once. then start the next stage at once.
// a stage that finishes at once needs no extra frame wait there. a
// pending change still publishes the finished stage first. the job
// cancels only after that publish, at the same stage boundary.
progressive_render_update :: proc(texture: rl.Texture2D) {
	if !g_render_job.active || !g_render_stage_in_flight {
		return
	}

	for executor_finished() {
		is_last_stage := g_render_job.stage_index + 1 >= len(g_render_job.stages)
		action := render_stage_action(g_render_restart_requested, is_last_stage)

		publish_render_stage(texture)

		switch action {
		case .CANCEL_AFTER_PUBLISH:
			g_render_job.active = false
			g_render_stage_in_flight = false
			g_render_cancelled = true
			return
		case .COMPLETE:
			g_render_job.active = false
			g_render_stage_in_flight = false
			g_render_completed = true
			return
		case .NEXT_STAGE:
			g_render_job.stage_index += 1
			executor_start()
		}
	}
}

// join the workers before any job data is freed. a worker reads the
// job fields and the pixel lists while a stage runs.
progressive_render_shutdown :: proc() {
	executor_shutdown()
	g_render_job.active = false
	g_render_stage_in_flight = false
	g_render_completed = false
	g_render_preview_width = 0
	g_render_preview_height = 0
	delete(g_render_job.stages)
	g_render_job.stages = nil
	free_tile_lists()
	delete(g_render_job.screen_x)
	delete(g_render_job.screen_z)
	g_render_job.screen_x = nil
	g_render_job.screen_z = nil
}

get_screen_plane :: proc(aspect_ratio: f32, fov_deg: f32) -> rl.Vector4 {
	half_fov := m.to_radians(fov_deg / 2)
	plane_distance := SCREEN_PLANE_HALF_WIDTH / m.tan(half_fov)
	half_screen_height := (1 / aspect_ratio) / 2
	return rl.Vector4{-SCREEN_PLANE_HALF_WIDTH, plane_distance, half_screen_height, aspect_ratio}
}

fog :: proc(distance: f32, color, fog_color: rl.Color) -> (result: rl.Color) {
	fog_visibility := m.pow(m.E, -m.pow((distance * render_settings.fog_density), 2))
	result.r = u8(m.lerp(f32(fog_color.r), f32(color.r), fog_visibility))
	result.g = u8(m.lerp(f32(fog_color.g), f32(color.g), fog_visibility))
	result.b = u8(m.lerp(f32(fog_color.b), f32(color.b), fog_visibility))

	// blend alpha with the same factor as rgb. a fog color with
	// alpha 255 keeps the surface alpha. a lower alpha makes a
	// fogged surface partly transparent in plain color mode. round
	// alpha so two full alphas stay at 255 in float math.
	result.a = u8(m.lerp(f32(fog_color.a), f32(color.a), fog_visibility) + 0.5)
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
	primary_mask: ^Cull_Mask,
) -> (
	color: rl.Color,
	first_hit_distance: f32,
) {
	ray_origin := origin
	ray_dir := dir
	color = rl.BLACK
	first_hit_distance = -1
	reflection_weight: f32 = 1

	for bounce in 0 ..< render_settings.max_reflection_bounces {
		mask := primary_mask if bounce == 0 else &no_culling
		go, isc := cast_ray(ray_origin, ray_dir, -1, mask = mask)

		if isc.dist < 0 {
			sky_color := sample_background(ray_dir, background)
			color = add_color_scaled(color, sky_color, reflection_weight)

			// a miss on the first ray shows the background only. keep its
			// alpha in plain color mode. the viewport then shows the miss
			// as transparent. a later miss is a reflection on an opaque
			// surface, so that pixel stays opaque.
			if bounce == 0 && render_settings.background_mode == .PLAIN_COLOR {
				color.a = sky_color.a
			}

			break
		}

		if bounce == 0 {
			first_hit_distance = isc.dist
		}

		mat := material_of(go)
		isc = apply_normal_map(isc, mat)
		diffuse, specular := shade_pixel(isc, mat)
		color = add_color_scaled(color, specular, reflection_weight)
		reflectivity := m.max(0, m.min(1, mat.reflectivity))

		if reflectivity == 0 || bounce == render_settings.max_reflection_bounces - 1 {
			color = add_color_scaled(color, diffuse, reflection_weight)
			break
		}

		color = add_color_scaled(color, diffuse, reflection_weight * (1 - reflectivity))
		reflection_weight *= reflectivity
		ray_origin += ray_dir * isc.dist + render_settings.reflection_ray_bias * isc.normal
		ray_dir -= 2 * l.dot(ray_dir, isc.normal) * isc.normal
	}

	return
}
