package game

import m "core:math"
import l "core:math/linalg"
import "core:sys/info"
import "core:thread"
import rl "vendor:raylib"

RENDER_STRIP_SAMPLE_ROWS :: 4
TILE_COLS :: (RENDER_WIDTH + SCREEN_TILE_SIZE - 1) / SCREEN_TILE_SIZE
TILE_ROWS :: (RENDER_HEIGHT + SCREEN_TILE_SIZE - 1) / SCREEN_TILE_SIZE
tile_masks: [TILE_ROWS][TILE_COLS]Cull_Mask
grazing_tiles: [TILE_ROWS][TILE_COLS]bool

Progressive_Render_Job :: struct {
	pixels:                             []rl.Color,
	screen_plane:                       rl.Vector4,
	camera_rotation:                    l.Matrix3f32,
	width, height:                      int,
	background:                         rl.Color,
	sample_x:                           [RENDER_WIDTH]int,
	sample_y:                           [RENDER_HEIGHT]int,
	new_sample_x:                       [RENDER_WIDTH]bool,
	new_sample_y:                       [RENDER_HEIGHT]bool,
	screen_x:                           [RENDER_WIDTH]f32,
	screen_z:                           [RENDER_HEIGHT]f32,
	sample_x_count, sample_y_count:     int,
	stage_task_count, stage_done_count: int,
	active:                             bool,
}

Render_Tile_Task :: struct {
	job:    ^Progressive_Render_Job,
	y0, y1: int,
	ready:  bool,
}

g_render_job: Progressive_Render_Job
g_render_pool: thread.Pool
g_render_pool_started: bool
g_render_grid_index: int
g_render_grids: [dynamic]int
g_render_tasks: [dynamic]Render_Tile_Task

// test bounds against the four inward-facing planes of each screen tile.
// unlike projecting corners, this also handles objects crossing the camera plane.
build_tile_masks :: proc(job: ^Progressive_Render_Job) {
	depth := job.screen_plane.y
	for ty in 0 ..< (job.height + SCREEN_TILE_SIZE - 1) / SCREEN_TILE_SIZE {
		top := job.screen_z[ty * SCREEN_TILE_SIZE]
		bottom := job.screen_z[min((ty + 1) * SCREEN_TILE_SIZE, job.height) - 1]
		for tx in 0 ..< (job.width + SCREEN_TILE_SIZE - 1) / SCREEN_TILE_SIZE {
			left := job.screen_x[tx * SCREEN_TILE_SIZE]
			right := job.screen_x[min((tx + 1) * SCREEN_TILE_SIZE, job.width) - 1]
			mask := &tile_masks[ty][tx]
			mask^ = {}
			grazing_tiles[ty][tx] = false
			planes := [4]rl.Vector3 {
				{depth, -left, 0},
				{-depth, right, 0},
				{0, -bottom, depth},
				{0, top, -depth},
			}

			for plane in planes {
				n := l.normalize(plane * job.camera_rotation)
				for sp, i in spheres {
					if l.dot(n, sp - CAMERA_ORIGIN) < -sp.radius - 1e-5 {
						mask.sphere[i] = true
					}
				}

				for tr, i in triangles {
					if l.dot(n, tr.pos[0] - CAMERA_ORIGIN) < -1e-5 &&
					   l.dot(n, tr.pos[1] - CAMERA_ORIGIN) < -1e-5 &&
					   l.dot(n, tr.pos[2] - CAMERA_ORIGIN) < -1e-5 {
						mask.triangle[i] = true
					}
				}

				for cu, i in cubes {
					local := l.matrix_mul_vector(l.transpose(cu.rotation_matrix), n)
					extent :=
						l.dot(rl.Vector3{abs(local.x), abs(local.y), abs(local.z)}, cu.size) / 2
					if l.dot(n, cu - CAMERA_ORIGIN) < -extent - 1e-5 {
						mask.cube[i] = true
					}
				}

				for co, i in cones {
					local := l.matrix_mul_vector(l.transpose(co.rotation_matrix), n)
					base := co.radius * m.sqrt(local.x * local.x + local.y * local.y)
					if l.dot(n, co - CAMERA_ORIGIN) < -max(base, co.height * local.z) - 1e-5 {
						mask.cone[i] = true
					}
				}
			}

			// a plane is unreachable if all corner rays point away from it.
			for su, i in surfaces {
				offset := l.dot(su - CAMERA_ORIGIN, su.dir)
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
	pixel_color, first_hit_distance := trace_ray(CAMERA_ORIGIN, ray_dir, background, mask)
	if first_hit_distance >= 0 {
		fog_color := sample_skybox(ray_dir, background)
		pixel_color = fog(first_hit_distance, pixel_color, fog_color)
	}
	return pixel_color
}

sample_cell_bounds :: proc(samples: []int, index, extent: int) -> (start, end: int) {
	start = 0
	end = extent
	if index > 0 {
		start = (samples[index - 1] + samples[index] + 1) / 2
	}
	if index + 1 < len(samples) {
		end = (samples[index] + samples[index + 1] + 1) / 2
	}
	return
}

extend_nested_samples :: proc(
	samples: []int,
	is_new: []bool,
	sample_count: ^int,
	target_count, extent: int,
) {
	count := sample_count^
	if count == 0 {
		for i in 0 ..< target_count {
			samples[i] = ((2 * i + 1) * extent) / (2 * target_count)
			is_new[i] = true
		}
		sample_count^ = target_count
		return
	}

	for i in 0 ..< count {
		is_new[i] = false
	}
	for count < target_count {
		best_gap := 0
		best_left := -1
		best_right := extent
		left := -1
		for i in 0 ..< count {
			right := samples[i]
			gap := right - left - 1
			if gap > best_gap {
				best_gap = gap
				best_left = left
				best_right = right
			}
			left = right
		}
		gap := extent - left - 1
		if gap > best_gap {
			best_left = left
			best_right = extent
		}
		sample := (best_left + best_right) / 2
		insert_at := 0
		for insert_at < count && samples[insert_at] < sample {
			insert_at += 1
		}
		for i := count; i > insert_at; i -= 1 {
			samples[i] = samples[i - 1]
			is_new[i] = is_new[i - 1]
		}
		samples[insert_at] = sample
		is_new[insert_at] = true
		count += 1
	}
	sample_count^ = count
}

// only read exact samples from the completed grid. these pixels are never
// written by another strip during the final pass.
reuse_sample :: proc(job: ^Progressive_Render_Job, x, y: int) -> (rl.Color, bool) {
	dx := int(job.new_sample_x[x])
	dy := int(job.new_sample_y[y])
	if x < dx ||
	   y < dy ||
	   x + dx >= job.width ||
	   y + dy >= job.height ||
	   job.new_sample_x[x - dx] ||
	   job.new_sample_x[x + dx] ||
	   job.new_sample_y[y - dy] ||
	   job.new_sample_y[y + dy] {
		return {}, false
	}

	a := job.pixels[(y - dy) * job.width + x - dx]
	b := job.pixels[(y - dy) * job.width + x + dx]
	c := job.pixels[(y + dy) * job.width + x - dx]
	d := job.pixels[(y + dy) * job.width + x + dx]
	result := rl.WHITE
	for i in 0 ..< 3 {
		if max(a[i], b[i], c[i], d[i]) - min(a[i], b[i], c[i], d[i]) > ADAPTIVE_THRESHOLD {
			return {}, false
		}
		result[i] = u8((int(a[i]) + int(b[i]) + int(c[i]) + int(d[i]) + 2) / 4)
	}
	return result, true
}

render_rows :: proc(job: ^Progressive_Render_Job, start, end: int) {
	samples_y := job.sample_y[:job.sample_y_count]
	samples_x := job.sample_x[:job.sample_x_count]
	final := len(samples_x) == job.width && len(samples_y) == job.height
	for sy in start ..< end {
		y0, y1 := sample_cell_bounds(samples_y, sy, job.height)
		pixel_y := samples_y[sy]
		for sx in 0 ..< job.sample_x_count {
			if !job.new_sample_x[sx] && !job.new_sample_y[sy] {
				continue
			}

			if ADAPTIVE_THRESHOLD > 0 &&
			   final &&
			   !grazing_tiles[sy / SCREEN_TILE_SIZE][sx / SCREEN_TILE_SIZE] {
				if color, ok := reuse_sample(job, sx, sy); ok {
					job.pixels[sy * job.width + sx] = color
					continue
				}
			}

			x0, x1 := sample_cell_bounds(samples_x, sx, job.width)
			pixel_x := samples_x[sx]
			mask := &no_culling
			when PRIMARY_CULLING {
				mask = &tile_masks[pixel_y / SCREEN_TILE_SIZE][pixel_x / SCREEN_TILE_SIZE]
			}

			color := render_color_at(
				job.screen_plane,
				job.screen_x[pixel_x],
				job.screen_z[pixel_y],
				job.camera_rotation,
				job.background,
				mask,
			)
			for py in y0 ..< y1 {
				for px in x0 ..< x1 {
					job.pixels[py * job.width + px] = color
				}
			}
		}
	}
}

render_tile_task :: proc(task: thread.Task) {
	tile := cast(^Render_Tile_Task)task.data
	render_rows(tile.job, tile.y0, tile.y1)
}

dispatch_render_grid :: proc(grid: int) {
	grid_x := min(grid, g_render_job.width)
	grid_y := min(grid, g_render_job.height)
	extend_nested_samples(
		g_render_job.sample_x[:],
		g_render_job.new_sample_x[:],
		&g_render_job.sample_x_count,
		grid_x,
		g_render_job.width,
	)
	extend_nested_samples(
		g_render_job.sample_y[:],
		g_render_job.new_sample_y[:],
		&g_render_job.sample_y_count,
		grid_y,
		g_render_job.height,
	)
	when ODIN_OS == .JS {
		render_rows(&g_render_job, 0, grid_y)
		return
	}

	clear(&g_render_tasks)
	for y := 0; y < grid_y; y += RENDER_STRIP_SAMPLE_ROWS {
		append(
			&g_render_tasks,
			Render_Tile_Task {
				job = &g_render_job,
				y0 = y,
				y1 = min(y + RENDER_STRIP_SAMPLE_ROWS, grid_y),
			},
		)
	}
	g_render_job.stage_task_count = len(g_render_tasks)
	g_render_job.stage_done_count = 0
	g_render_next_upload_index = 0
	for &tile, i in g_render_tasks {
		thread.pool_add_task(&g_render_pool, context.allocator, render_tile_task, &tile, i)
	}
}

build_render_grids :: proc(max_resolution: int) {
	clear(&g_render_grids)
	if max_resolution <= 0 {
		return
	}

	grid := min(16, max_resolution)
	append(&g_render_grids, grid)
	for grid < max_resolution {
		grid = min(grid * 2, max_resolution)
		append(&g_render_grids, grid)
	}
}

render_worker_count :: proc() -> int {
	_, logical_cores, ok := info.cpu_core_count()
	return 1 if !ok else max(1, logical_cores - 1)
}

progressive_render_start :: proc(
	pixels: []rl.Color,
	screen_plane: rl.Vector4,
	width, height: int,
	background: rl.Color,
) {
	g_render_job = Progressive_Render_Job {
		pixels          = pixels,
		screen_plane    = screen_plane,
		camera_rotation = l.matrix3_rotate(
			f32(m.to_radians(CAMERA_ROTATION_DEGREES)),
			rl.Vector3{0, 0, 1},
		),
		width           = width,
		height          = height,
		background      = background,
		active          = true,
	}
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
	g_render_grid_index = 0
	when PRIMARY_CULLING || ADAPTIVE_THRESHOLD > 0 {
		build_tile_masks(&g_render_job)
	}

	build_render_grids(max(width, height))
	when ODIN_OS != .JS {
		if !g_render_pool_started {
			thread.pool_init(&g_render_pool, context.allocator, render_worker_count())
			thread.pool_start(&g_render_pool)
			g_render_pool_started = true
		}
		dispatch_render_grid(g_render_grids[g_render_grid_index])
	} else {
		for grid in g_render_grids {
			dispatch_render_grid(grid)
		}
		rl.UpdateTexture(g_screen_tex, rawptr(&pixels[0]))
		g_render_job.active = false
	}
}

g_render_next_upload_index: int

upload_ready_render_strips :: proc(texture: rl.Texture2D) {
	for g_render_next_upload_index < len(g_render_tasks) &&
	    g_render_tasks[g_render_next_upload_index].ready {
		samples_y := g_render_job.sample_y[:g_render_job.sample_y_count]
		start_y, _ := sample_cell_bounds(
			samples_y,
			g_render_tasks[g_render_next_upload_index].y0,
			g_render_job.height,
		)
		end_index := g_render_next_upload_index
		for end_index < len(g_render_tasks) && g_render_tasks[end_index].ready {
			end_index += 1
		}
		last_strip := g_render_tasks[end_index - 1]
		_, end_y := sample_cell_bounds(samples_y, last_strip.y1 - 1, g_render_job.height)
		rl.UpdateTextureRec(
			texture,
			rl.Rectangle{0, f32(start_y), f32(g_render_job.width), f32(end_y - start_y)},
			rawptr(&g_render_job.pixels[start_y * g_render_job.width]),
		)
		g_render_next_upload_index = end_index
	}
}

progressive_render_update :: proc(texture: rl.Texture2D) {
	if !g_render_job.active {
		return
	}
	when ODIN_OS != .JS {
		helped_worker := false
		for _ in 0 ..< 64 {
			done_task, ok := thread.pool_pop_done(&g_render_pool)
			if ok {
				tile := cast(^Render_Tile_Task)done_task.data
				tile.ready = true
				g_render_job.stage_done_count += 1
				continue
			}
			if helped_worker {
				break
			}
			waiting_task, has_waiting_task := thread.pool_pop_waiting(&g_render_pool)
			if !has_waiting_task {
				break
			}
			thread.pool_do_work(&g_render_pool, waiting_task)
			helped_worker = true
		}
		upload_ready_render_strips(texture)
		if g_render_job.stage_done_count == g_render_job.stage_task_count {
			g_render_grid_index += 1
			if g_render_grid_index >= len(g_render_grids) {
				g_render_job.active = false
			} else {
				dispatch_render_grid(g_render_grids[g_render_grid_index])
			}
		}
	}
}

progressive_render_shutdown :: proc() {
	when ODIN_OS != .JS {
		if g_render_pool_started {
			thread.pool_finish(&g_render_pool)
			for _ in 0 ..< thread.pool_num_done(&g_render_pool) {
				thread.pool_pop_done(&g_render_pool)
			}
			thread.pool_destroy(&g_render_pool)
			g_render_pool_started = false
		}
	}
	g_render_job.active = false
	delete(g_render_tasks)
	delete(g_render_grids)
}

get_screen_plane :: proc(aspect_ratio: f32, fov_deg: f32) -> rl.Vector4 {
	half_fov := m.to_radians(fov_deg / 2)
	plane_distance := SCREEN_PLANE_HALF_WIDTH / m.tan(half_fov)
	half_screen_height := (1 / aspect_ratio) / 2
	return rl.Vector4{-SCREEN_PLANE_HALF_WIDTH, plane_distance, half_screen_height, aspect_ratio}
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

	for bounce in 0 ..< MAX_REFLECTION_BOUNCES {
		mask := primary_mask if bounce == 0 else &no_culling
		go, isc := cast_ray(ray_origin, ray_dir, -1, mask = mask)

		if isc.dist < 0 {
			sky_color := sample_skybox(ray_dir, background)
			color = add_color_scaled(color, sky_color, reflection_weight)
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
