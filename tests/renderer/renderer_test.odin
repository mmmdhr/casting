package renderer_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.

import m "core:math"
import l "core:math/linalg"
import rl "vendor:raylib"
import game "../../source"
import "core:sync"
import "core:testing"

renderer_test_mutex: sync.Mutex

// stage lists are built by hand here. no window call runs in these tests.

expect_stage :: proc(t: ^testing.T, stage: game.Render_Stage, width, height: int, label: string) {
	testing.expectf(t, stage.width == width && stage.height == height, "%s: expected %dx%d, got %dx%d", label, width, height, stage.width, stage.height)
}

// a square job quarters backwards. the first stage is the small halving preview.
@(test)
test_pyramid_stages_square :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	stages: [dynamic]game.Render_Stage
	defer delete(stages)

	game.build_render_stages(&stages, 400, 400, true)
	testing.expect(t, len(stages) == 4, "400x400 pyramid must have four stages")

	expected_sizes := [4]int{13, 25, 100, 400}
	for stage_index in 0 ..< len(stages) {
		testing.expectf(t, stages[stage_index].width == expected_sizes[stage_index], "stage %v width must quarter backwards, got %v", stage_index, stages[stage_index].width)
		testing.expectf(t, stages[stage_index].height == expected_sizes[stage_index], "stage %v height must quarter backwards, got %v", stage_index, stages[stage_index].height)
	}
	testing.expectf(t, max(stages[0].width, stages[0].height) <= game.RENDER_PREVIEW_MAX_DIMENSION, "first stage max size must fit the preview limit")

	// the rectangular example from the measured design.
	game.build_render_stages(&stages, 1024, 768, true)
	testing.expect(t, len(stages) == 4, "1024x768 pyramid must have four stages")
	expect_stage(t, stages[0], 16, 12, "1024x768 first stage")
	expect_stage(t, stages[1], 64, 48, "1024x768 second stage")
	expect_stage(t, stages[2], 256, 192, "1024x768 third stage")
	expect_stage(t, stages[3], 1024, 768, "1024x768 full stage")
}

// odd sizes keep the aspect. later stages quarter with a ceiling per dimension.
// the preview halves the next stage with a ceiling per dimension.
@(test)
test_pyramid_stages_odd_size :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	stages: [dynamic]game.Render_Stage
	defer delete(stages)

	game.build_render_stages(&stages, 401, 17, true)
	testing.expect(t, len(stages) == 4, "401x17 pyramid must have four stages")
	expect_stage(t, stages[0], 13, 1, "first stage")
	expect_stage(t, stages[1], 26, 2, "second stage")
	expect_stage(t, stages[2], 101, 5, "third stage")
	expect_stage(t, stages[3], 401, 17, "full stage")
	testing.expectf(t, stages[0].width == (stages[1].width + 1) / 2 && stages[0].height == (stages[1].height + 1) / 2, "preview must be the ceiling half of the next stage")
	for stage_index in 2 ..< len(stages) {
		previous := stages[stage_index - 1]
		current := stages[stage_index]
		testing.expectf(t, previous.width == (current.width + 3) / 4, "stage %v width must be the ceiling quarter, got %v after %v", stage_index, previous.width, current.width)
		testing.expectf(t, previous.height == (current.height + 3) / 4, "stage %v height must be the ceiling quarter, got %v after %v", stage_index, previous.height, current.height)
		testing.expectf(t, previous.width > 0 && previous.height > 0, "stage %v sizes must stay positive", stage_index)
	}
}

// small sizes stop at once. no stage size drops to zero.
@(test)
test_pyramid_stages_small_sizes :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	stages: [dynamic]game.Render_Stage
	defer delete(stages)

	game.build_render_stages(&stages, 16, 16, true)
	testing.expect(t, len(stages) == 1, "16x16 must have the full stage only")
	expect_stage(t, stages[0], 16, 16, "16x16 stage")

	game.build_render_stages(&stages, 17, 17, true)
	testing.expect(t, len(stages) == 2, "17x17 must have two stages")
	expect_stage(t, stages[0], 9, 9, "17x17 first stage")
	expect_stage(t, stages[1], 17, 17, "17x17 full stage")

	game.build_render_stages(&stages, 1, 1, true)
	testing.expect(t, len(stages) == 1, "1x1 must have the full stage only")
	expect_stage(t, stages[0], 1, 1, "1x1 stage")

	game.build_render_stages(&stages, 4096, 1, true)
	testing.expect(t, len(stages) >= 2, "4096x1 must have preview stages")
	for stage in stages {
		testing.expectf(t, stage.width > 0 && stage.height > 0, "every stage size must stay positive, got %dx%d", stage.width, stage.height)
	}
	testing.expectf(t, max(stages[0].width, stages[0].height) <= game.RENDER_PREVIEW_MAX_DIMENSION, "4096x1 first stage max size must fit the preview limit")
	testing.expectf(t, stages[len(stages) - 1].width == 4096 && stages[len(stages) - 1].height == 1, "4096x1 last stage must be the exact full size")
}

// with progressive render off, only the full stage runs.
@(test)
test_pyramid_stages_progressive_off :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	stages: [dynamic]game.Render_Stage
	defer delete(stages)

	game.build_render_stages(&stages, 400, 300, false)
	testing.expect(t, len(stages) == 1, "progressive off must have the full stage only")
	expect_stage(t, stages[0], 400, 300, "progressive off stage")
}

// a pending change must not discard a finished stage. the caller
// publishes the stage first, then cancels, so the user sees the
// finished stage at once and the next job applies the change once.
// a change on the last stage cancels too. a stale last stage must
// not complete the job. without a change, stages advance to the end.
@(test)
test_render_stage_action_after_publish :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	testing.expect(t, game.render_stage_action(false, false) == .NEXT_STAGE, "no change on a middle stage must start the next stage")
	testing.expect(t, game.render_stage_action(false, true) == .COMPLETE, "no change on the last stage must complete the job")
	testing.expect(t, game.render_stage_action(true, false) == .CANCEL_AFTER_PUBLISH, "a change on a middle stage must publish, then cancel for a restart")
	testing.expect(t, game.render_stage_action(true, true) == .CANCEL_AFTER_PUBLISH, "a change on the last stage must publish, then cancel, not complete")

	// a change that lands during a job applies at the next stage
	// boundary only. stages before it advance, the stage that
	// finishes after it publishes and cancels, and later stages of
	// that stale job never run. a fresh job then runs to completion.
	stage_count := 4
	restart_at_stage := 1
	action := game.Render_Stage_Action.NEXT_STAGE
	published_count := 0
	for stage_index in 0 ..< stage_count {
		is_last_stage := stage_index + 1 >= stage_count
		action = game.render_stage_action(stage_index == restart_at_stage, is_last_stage)
		published_count += 1
		if action != .NEXT_STAGE {
			break
		}
	}
	testing.expect(t, action == .CANCEL_AFTER_PUBLISH, "the job must cancel at the first boundary after the change")
	testing.expectf(t, published_count == restart_at_stage + 1, "every finished stage up to the cancel must publish, got %v", published_count)
}

// workers claim one row at a time. a reset starts the claims again.
@(test)
test_render_claim_rows :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	previous_next_row := game.g_render_job.next_row

	heights := [6]int{400, 13, 1, 5, 17, 3}
	for height in heights {
		game.g_render_job.next_row = 0
		for expected_row in 0 ..< height {
			row, valid := game.executor_claim_row(height)
			testing.expectf(t, valid && row == expected_row, "claim must give row %v of height %v, got %v valid %v", expected_row, height, row, valid)
		}
		_, valid := game.executor_claim_row(height)
		testing.expectf(t, !valid, "claims for height %v must stop at the end", height)
		testing.expectf(t, game.g_render_job.next_row == height, "counter for height %v must end at the height, got %v", height, game.g_render_job.next_row)
	}

	_, zero_valid := game.executor_claim_row(0)
	testing.expect(t, !zero_valid, "zero height must not claim a row")
	_, negative_valid := game.executor_claim_row(-3)
	testing.expect(t, !negative_valid, "negative height must not claim a row")

	game.g_render_job.next_row = previous_next_row
}

// a direct worker claims rows until the stage ends. a reset runs it again.
// the full stage writes every pixel once.
@(test)
test_render_worker_owned_rows :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	previous_settings := game.render_settings
	previous_spheres := game.sphere_count
	previous_surfaces := game.surface_count
	previous_triangles := game.triangle_count
	previous_cubes := game.cube_count
	previous_cones := game.cone_count
	previous_meshes := game.mesh_count
	defer {
		game.render_settings = previous_settings
		game.sphere_count = previous_spheres
		game.surface_count = previous_surfaces
		game.triangle_count = previous_triangles
		game.cube_count = previous_cubes
		game.cone_count = previous_cones
		game.mesh_count = previous_meshes
	}

	// an empty scene makes every ray miss. the test only checks
	// row ownership, so it does not need the loaded scene.
	game.sphere_count = 0
	game.surface_count = 0
	game.triangle_count = 0
	game.cube_count = 0
	game.cone_count = 0
	game.mesh_count = 0
	game.render_settings.background_mode = .PLAIN_COLOR
	game.render_settings.background_color = rl.BLACK
	game.render_settings.max_reflection_bounces = 1

	width := 6
	height := 5
	sentinel := rl.Color{171, 171, 171, 171}
	pixels := make([]rl.Color, width * height)
	defer delete(pixels)
	for index in 0 ..< len(pixels) {
		pixels[index] = sentinel
	}

	screen_x := make([]f32, width)
	screen_z := make([]f32, height)
	defer delete(screen_x)
	defer delete(screen_z)
	plane := game.get_screen_plane(f32(width) / f32(height), 60)
	step_x := 1.0 / f32(width)
	step_z := 2 * plane.z / f32(height)
	for x in 0 ..< width {
		screen_x[x] = plane.x - step_x * 0.5 + step_x * f32(x)
	}
	for y in 0 ..< height {
		screen_z[y] = plane.z - step_z * 0.5 - step_z * f32(y)
	}

	stages: [dynamic]game.Render_Stage
	defer delete(stages)
	append(&stages, game.Render_Stage{width = 3, height = 2})
	append(&stages, game.Render_Stage{width = width, height = height})

	previous_job := game.g_render_job
	defer game.g_render_job = previous_job
	game.g_render_job = game.Progressive_Render_Job {
		pixels          = pixels,
		stages          = stages,
		screen_plane    = plane,
		camera_rotation = l.matrix3_from_euler_angles_xz(f32(0), f32(1.5707963)),
		screen_x        = screen_x,
		screen_z        = screen_z,
		width           = width,
		height          = height,
		tile_size       = 16,
		background      = rl.BLACK,
		primary_culling = false,
		active          = true,
	}

	// preview stage 3x2. the preview is compact at the start of the
	// shared pixels buffer. one direct worker claims every row.
	game.g_render_job.next_row = 0
	game.render_worker(1, 2)
	testing.expectf(t, game.g_render_job.next_row == 2, "preview claims must end at the height, got %v", game.g_render_job.next_row)
	for index in 0 ..< 6 {
		testing.expectf(t, pixels[index].a == 255, "preview pixel %v must be traced, got %v", index, pixels[index])
	}

	// without a reset the next direct run claims no rows.
	for index in 0 ..< len(pixels) {
		pixels[index] = sentinel
	}
	game.render_worker(0, 2)
	testing.expectf(t, pixels[0].a == sentinel.a, "an exhausted counter must write no rows")

	// a reset runs the same stage again on this direct path.
	game.g_render_job.next_row = 0
	game.render_worker(0, 1)
	for index in 0 ..< 6 {
		testing.expectf(t, pixels[index].a == 255, "reset preview pixel %v must be traced, got %v", index, pixels[index])
	}

	// full stage. every pixel gets one traced ray.
	for index in 0 ..< len(pixels) {
		pixels[index] = sentinel
	}
	game.g_render_job.stage_index = 1
	game.g_render_job.next_row = 0
	game.render_worker(0, 2)
	game.render_worker(1, 2)
	for index in 0 ..< len(pixels) {
		testing.expectf(t, pixels[index].a == 255, "full pixel %v must be traced, got %v", index, pixels[index])
	}

	// an out of range worker writes nothing and claims nothing.
	for index in 0 ..< len(pixels) {
		pixels[index] = sentinel
	}
	game.g_render_job.next_row = 0
	game.render_worker(2, 2)
	testing.expectf(t, pixels[0].a == sentinel.a, "invalid worker must not write pixels")
	testing.expectf(t, game.g_render_job.next_row == 0, "invalid worker must not claim rows, got %v", game.g_render_job.next_row)
}

// a ray miss shows the plain color in plain color mode. the direction
// does not matter. in skybox mode a miss with no face pixels shows the
// fallback color, as before.
@(test)
test_background_miss_plain_and_skybox :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	previous_mode := game.render_settings.background_mode
	previous_color := game.render_settings.background_color
	previous_spheres := game.sphere_count
	previous_surfaces := game.surface_count
	previous_triangles := game.triangle_count
	previous_cubes := game.cube_count
	previous_cones := game.cone_count
	previous_meshes := game.mesh_count
	defer {
		game.render_settings.background_mode = previous_mode
		game.render_settings.background_color = previous_color
		game.sphere_count = previous_spheres
		game.surface_count = previous_surfaces
		game.triangle_count = previous_triangles
		game.cube_count = previous_cubes
		game.cone_count = previous_cones
		game.mesh_count = previous_meshes
	}

	// an empty scene makes every ray miss.
	game.sphere_count = 0
	game.surface_count = 0
	game.triangle_count = 0
	game.cube_count = 0
	game.cone_count = 0
	game.mesh_count = 0

	plain := rl.Color{10, 20, 30, 255}
	fallback := rl.Color{1, 2, 3, 255}
	game.render_settings.background_color = plain

	game.render_settings.background_mode = .PLAIN_COLOR
	testing.expect(t, game.sample_background(rl.Vector3{1, 0, 0}, fallback) == plain, "plain mode must give the flat color for +x")
	testing.expect(t, game.sample_background(rl.Vector3{0, -1, 0}, fallback) == plain, "plain mode must give the flat color for -y")
	testing.expect(t, game.sample_background(rl.Vector3{0, 0, -1}, fallback) == plain, "plain mode must give the flat color for -z")

	plain_miss, plain_hit := game.trace_ray(rl.Vector3{}, rl.Vector3{1, 0, 0}, fallback, &game.no_culling)
	testing.expect(t, plain_hit < 0, "an empty scene ray must miss")
	testing.expect(t, plain_miss == plain, "a plain color miss must give exactly the selected color")
	testing.expect(t, !game.background_shows_transparency(), "a full alpha plain color must not show transparency")

	// a plain color below full alpha keeps its alpha on a miss. the
	// viewport blends that pixel over the transparency checkerboard.
	transparent := rl.Color{10, 20, 30, 128}
	game.render_settings.background_color = transparent
	testing.expect(t, game.background_shows_transparency(), "a reduced alpha plain color must show transparency")

	transparent_miss, transparent_hit := game.trace_ray(rl.Vector3{}, rl.Vector3{1, 0, 0}, fallback, &game.no_culling)
	testing.expect(t, transparent_hit < 0, "an empty scene ray must miss with a transparent plain color")
	testing.expect(t, transparent_miss == transparent, "a transparent plain color miss must keep its alpha")

	transparent_zero := rl.Color{10, 20, 30, 0}
	game.render_settings.background_color = transparent_zero
	zero_miss, _ := game.trace_ray(rl.Vector3{}, rl.Vector3{1, 0, 0}, fallback, &game.no_culling)
	testing.expect(t, zero_miss == transparent_zero, "a zero alpha plain color miss must keep zero alpha")

	game.render_settings.background_color = transparent
	game.render_settings.background_mode = .SKYBOX
	testing.expect(t, !game.background_shows_transparency(), "skybox mode must not show transparency")
	testing.expect(t, game.sample_background(rl.Vector3{1, 0, 0}, fallback) == fallback, "skybox mode with no face pixels must give the fallback")

	sky_miss, sky_hit := game.trace_ray(rl.Vector3{}, rl.Vector3{1, 0, 0}, fallback, &game.no_culling)
	testing.expect(t, sky_hit < 0, "an empty scene ray must miss in skybox mode too")
	testing.expect(t, sky_miss == fallback, "a skybox miss with no face pixels must give the fallback")
}

// fog blends alpha with the same factor as rgb. the factor is
// exp(-(distance * density)^2). an opaque surface (alpha 255, as
// trace_ray gives for a hit) fogged toward alpha 0 or 128 must
// give rounded lerp(fog alpha, 255, factor). fog alpha 255, as
// skybox mode gives, keeps 255. plain color mode passes the
// selected alpha as the fog alpha (see the miss test above).
@(test)
test_fog_blends_alpha :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	previous_density := game.render_settings.fog_density
	defer game.render_settings.fog_density = previous_density

	density: f32 = 0.05
	dist: f32 = 10
	game.render_settings.fog_density = density
	surface := rl.Color{200, 100, 50, 255}
	visibility := m.pow(m.E, -m.pow(dist * density, 2))

	expected_alpha :: proc(visibility: f32, fog_a, surface_a: u8) -> u8 {
		return u8(m.lerp(f32(fog_a), f32(surface_a), visibility) + 0.5)
	}

	fog_alphas := [3]u8{0, 128, 255}
	for fog_a in fog_alphas {
		fog_color := rl.Color{10, 20, 30, fog_a}
		got := game.fog(dist, surface, fog_color)
		testing.expectf(t, got.a == expected_alpha(visibility, fog_a, surface.a), "fog alpha %v: expected %v, got %v", fog_a, expected_alpha(visibility, fog_a, surface.a), got.a)
		testing.expectf(t, got.r == u8(m.lerp(f32(fog_color.r), f32(surface.r), visibility)), "fog alpha %v: red must blend as before", fog_a)
	}

	// no fog keeps the surface alpha. visibility is 1 at density 0.
	game.render_settings.fog_density = 0
	testing.expect(t, game.fog(dist, surface, rl.Color{10, 20, 30, 0}).a == surface.a, "fog factor zero must keep the surface alpha")
}

// a checkerboard with zero uv offset samples as before the offset existed.
// one cell is 1 / size in uv. size 4 and dyadic uv values keep floors exact.
@(test)
test_checkerboard_uv_offset :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	col1 := rl.Color{255, 0, 0, 255}
	col2 := rl.Color{0, 0, 255, 255}

	make_mat :: proc(col1, col2: rl.Color, offset: rl.Vector2) -> game.Material {
		return game.Material {
			shader = game.Checkerboard_Shader{col1 = col1, col2 = col2, size = 4, uv_offset = offset},
		}
	}

	plain := make_mat(col1, col2, {0, 0})

	testing.expect(t, game.material_color(plain, rl.Vector2{0.125, 0.125}) == col1, "zero offset: cell (0, 0) must be the first color")
	testing.expect(t, game.material_color(plain, rl.Vector2{0.375, 0.125}) == col2, "zero offset: cell (1, 0) must be the second color")
	testing.expect(t, game.material_color(plain, rl.Vector2{0.375, 0.375}) == col1, "zero offset: cell (1, 1) must be the first color")
	testing.expect(t, game.material_color(plain, rl.Vector2{-0.125, 0.125}) == col2, "zero offset: cell (-1, 0) must be the second color")

	// half a cell in u crosses the boundary at uv x 0.25.
	shifted_x := make_mat(col1, col2, {0.125, 0})
	testing.expect(t, game.material_color(shifted_x, rl.Vector2{0.0625, 0.125}) == col1, "offset x half cell: still cell (0, 0)")
	testing.expect(t, game.material_color(shifted_x, rl.Vector2{0.125, 0.125}) == col2, "offset x half cell: boundary moves to cell (1, 0)")

	// one full cell in v flips the color everywhere.
	shifted_y := make_mat(col1, col2, {0, 0.25})
	testing.expect(t, game.material_color(shifted_y, rl.Vector2{0.125, 0.125}) == col2, "offset y one cell: cell (0, 1) must be the second color")

	// two cells in u keep the color. the pattern period is two cells.
	period := make_mat(col1, col2, {0.5, 0})
	testing.expect(t, game.material_color(period, rl.Vector2{0.125, 0.125}) == col1, "offset x two cells: color must match zero offset")

	// a negative offset moves the pattern back across the zero boundary.
	negative := make_mat(col1, col2, {-0.25, 0})
	testing.expect(t, game.material_color(negative, rl.Vector2{0.125, 0.125}) == col2, "negative offset x one cell: cell (-1, 0) must be the second color")
}

expect_uv :: proc(t: ^testing.T, uv: rl.Vector2, x, y: f32, label: string) {
	testing.expectf(t, abs(uv.x - x) < 1e-5 && abs(uv.y - y) < 1e-5, "%s: expected uv (%v, %v), got %v", label, x, y, uv)
}

checker_mat :: proc(projection: game.Sphere_UV_Projection, scale: rl.Vector2) -> game.Material {
	return game.Material {
		shader = game.Checkerboard_Shader {
			col1 = rl.Color{255, 0, 0, 255},
			col2 = rl.Color{0, 0, 255, 255},
			size = 4,
			projection = projection,
			uv_scale = scale,
		},
	}
}

// per-axis uv scale stretches the cells on that axis only.
// a zero axis keeps scale 1, so an old literal without uv_scale
// samples as before the scale existed.
@(test)
test_checkerboard_uv_scale :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	col1 := rl.Color{255, 0, 0, 255}
	col2 := rl.Color{0, 0, 255, 255}

	scale_x := checker_mat(.ORTHOGRAPHIC, {2, 1})
	testing.expect(t, game.material_color(scale_x, rl.Vector2{0.0625, 0.125}) == col1, "scale x 2: still cell (0, 0)")
	testing.expect(t, game.material_color(scale_x, rl.Vector2{0.125, 0.125}) == col2, "scale x 2: boundary moves to uv x 0.125")

	scale_y := checker_mat(.ORTHOGRAPHIC, {1, 2})
	testing.expect(t, game.material_color(scale_y, rl.Vector2{0.125, 0.0625}) == col1, "scale y 2: still cell (0, 0)")
	testing.expect(t, game.material_color(scale_y, rl.Vector2{0.125, 0.125}) == col2, "scale y 2: boundary moves to uv y 0.125")

	zero_scale := checker_mat(.ORTHOGRAPHIC, {0, 0})
	testing.expect(t, game.material_color(zero_scale, rl.Vector2{0.125, 0.125}) == col1, "zero scale keeps 1: cell (0, 0)")
	testing.expect(t, game.material_color(zero_scale, rl.Vector2{0.375, 0.125}) == col2, "zero scale keeps 1: cell (1, 0)")

	half_x := checker_mat(.ORTHOGRAPHIC, {0.5, 1})
	testing.expect(t, game.material_color(half_x, rl.Vector2{0.375, 0.125}) == col1, "scale x 0.5: still cell (0, 0)")
}

// a checkerboard material picks its own sphere unwrap. a texture
// sphere keeps the object unwrap. identity rotation keeps the
// local normal equal to the world normal.
@(test)
test_sphere_checker_projection_uv :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	make_sphere :: proc(mat: game.Material, projection: game.Sphere_UV_Projection) -> game.Sphere {
		sphere := game.Sphere{}
		sphere.mat = mat
		sphere.radius = 1
		sphere.uv_projection = projection
		sphere.rotation_matrix = game.euler_rotation_matrix({0, 0, 0})
		return sphere
	}

	ortho_sphere := make_sphere(checker_mat(.ORTHOGRAPHIC, {1, 1}), .EQUIRECTANGULAR)
	hit := game.ray_intersects_sphere(ortho_sphere, {0, 5, 0}, {0, -1, 0})
	expect_uv(t, hit.uv, 1, 0.5, "sphere equator +y orthographic")

	hit = game.ray_intersects_sphere(ortho_sphere, {0, 0, 5}, {0, 0, -1})
	expect_uv(t, hit.uv, 0.5, 0, "sphere pole +z orthographic")

	hit = game.ray_intersects_sphere(ortho_sphere, {-5, 0, 0}, {1, 0, 0})
	expect_uv(t, hit.uv, 0.5, 0.5, "sphere equator -x orthographic")

	// off-center back/front pair. the ray along +x at y 0.48, z 0.64 hits
	// where x = -sqrt(1 - 0.48^2 - 0.64^2) = -sqrt(0.36) = -0.6, so the
	// normal is (-0.6, 0.48, 0.64). unmirrored u is 0.5 + 0.5*0.48 = 0.74
	// and v is 0.5 - 0.5*0.64 = 0.18. the back hemisphere mirrors u to
	// 1 - 0.74 = 0.26. the front mirror point (same y and z, x +0.6) keeps
	// u 0.74.
	back_hit := game.ray_intersects_sphere(ortho_sphere, {-5, 0.48, 0.64}, {1, 0, 0})
	expect_uv(t, back_hit.uv, 0.26, 0.18, "sphere back off-center orthographic mirrors u")

	front_hit := game.ray_intersects_sphere(ortho_sphere, {5, 0.48, 0.64}, {-1, 0, 0})
	expect_uv(t, front_hit.uv, 0.74, 0.18, "sphere front off-center orthographic keeps u")

	// the front u gradient is (-0.288, 0.7696, -0.3072). the unflipped back
	// gradient is (0.288, 0.7696, -0.3072), so mirroring negates it to
	// (-0.288, -0.7696, 0.3072). magnitudes are equal, so the back tangent
	// shares the front tangent x and opposes its y and z.
	testing.expectf(t, abs(back_hit.tangent.x - front_hit.tangent.x) < 1e-5 && abs(back_hit.tangent.y + front_hit.tangent.y) < 1e-5 && abs(back_hit.tangent.z + front_hit.tangent.z) < 1e-5, "sphere back orthographic tangent flips u: front %v, back %v", front_hit.tangent, back_hit.tangent)

	equirect_sphere := make_sphere(checker_mat(.EQUIRECTANGULAR, {1, 1}), .ORTHOGRAPHIC)
	hit = game.ray_intersects_sphere(equirect_sphere, {0, 5, 0}, {0, -1, 0})
	expect_uv(t, hit.uv, 0.75, 0.5, "sphere equator +y equirectangular")

	hit = game.ray_intersects_sphere(equirect_sphere, {0, 0, 5}, {0, 0, -1})
	expect_uv(t, hit.uv, 0.5, 0, "sphere pole +z equirectangular")

	hit = game.ray_intersects_sphere(equirect_sphere, {-5, 0, 0}, {1, 0, 0})
	expect_uv(t, hit.uv, 1, 0.5, "sphere equator -x equirectangular")

	texture_sphere := make_sphere(game.Material{shader = game.Texture_Shader{}}, .EQUIRECTANGULAR)
	hit = game.ray_intersects_sphere(texture_sphere, {0, 5, 0}, {0, -1, 0})
	expect_uv(t, hit.uv, 0.75, 0.5, "texture sphere keeps object equirectangular")
}

// a checkerboard material picks its own cone side unwrap.
// the cap keeps the flat disc uv for both projections.
@(test)
test_cone_checker_projection_uv :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	make_cone :: proc(mat: game.Material) -> game.Cone {
		cone := game.Cone{}
		cone.mat = mat
		cone.radius = 1
		cone.height = 2
		cone.rotation_matrix = game.euler_rotation_matrix({0, 0, 0})
		return cone
	}

	// side point at height 1 has radius 0.5. azimuth pi gives u 1.
	equirect_cone := make_cone(checker_mat(.EQUIRECTANGULAR, {1, 1}))
	hit := game.ray_intersects_cone(equirect_cone, {-5, 0, 1}, {1, 0, 0})
	expect_uv(t, hit.uv, 1, 0.5, "cone side azimuth height equirectangular")

	hit = game.ray_intersects_cone(equirect_cone, {-5, 0, 0}, {1, 0, 0})
	expect_uv(t, hit.uv, 1, 0, "cone base side equirectangular")

	// the side normal at azimuth pi is normalize(-1, 0, slope squared).
	ortho_cone := make_cone(checker_mat(.ORTHOGRAPHIC, {1, 1}))
	hit = game.ray_intersects_cone(ortho_cone, {-5, 0, 1}, {1, 0, 0})
	expect_uv(t, hit.uv, 0.5, 0.2763932, "cone side normal orthographic")

	plain_cone := make_cone(game.Material{shader = game.Plain_Color_Shader{rl.RED}})
	hit = game.ray_intersects_cone(plain_cone, {-5, 0, 1}, {1, 0, 0})
	expect_uv(t, hit.uv, 1, 0.5, "plain cone keeps azimuth height")

	cones_to_check := [2]game.Cone{equirect_cone, ortho_cone}
	for cone in cones_to_check {
		hit = game.ray_intersects_cone(cone, {0, 0, -5}, {0, 0, 1})
		expect_uv(t, hit.uv, 0.5, 0.5, "cone cap center keeps flat disc uv")
	}
}

// two front directional sources add diffuse and specular. a back
// source adds nothing. zero sources leave only the ambient term.
@(test)
test_two_light_shading :: proc(t: ^testing.T) {
	sync.mutex_lock(&renderer_test_mutex)
	defer sync.mutex_unlock(&renderer_test_mutex)
	game.init_scene_objects()
	saved_lights := game.lights
	saved_count := game.light_count

	game.init_color_tables()
	game.compile_scene()
	game.compile_ambient_cube()

	// the point on the top of the first sphere. its normal is +z.
	// rotation {0, 0, 0} makes a directional source point to +z too.
	isc := game.Intersection {
		origin = {0, 0, 5},
		dir    = {0, 0, -1},
		normal = {0, 0, 1},
		dist   = 4.16,
	}
	mat := game.Material{phong_exp = 10, shader = game.Plain_Color_Shader{rl.WHITE}}

	game.lights = {}
	game.light_count = 0
	zero_diffuse, zero_specular := game.shade_pixel(isc, mat)
	testing.expect(t, zero_diffuse.r < 40, "zero sources: diffuse must stay at the ambient term")

	_, one_ok := game.add_light(game.DirectionalLight{{0, 0, 0}, rl.WHITE, 0.6})
	testing.expect(t, one_ok && game.light_count == 1, "one source: the add must append one source")
	one_diffuse, one_specular := game.shade_pixel(isc, mat)
	testing.expectf(t, one_diffuse.r > zero_diffuse.r, "one source: diffuse must rise, got %v after %v", one_diffuse, zero_diffuse)
	testing.expectf(t, one_specular.r > zero_specular.r, "one source: specular must rise, got %v after %v", one_specular, zero_specular)

	_, two_ok := game.add_light(game.DirectionalLight{{0, 0, 0}, rl.WHITE, 0.6})
	testing.expect(t, two_ok && game.light_count == 2, "two sources: the add must append a second source")
	two_diffuse, two_specular := game.shade_pixel(isc, mat)
	testing.expectf(t, two_diffuse.r > one_diffuse.r, "two sources: diffuse must add up, got %v after %v", two_diffuse, one_diffuse)
	testing.expectf(t, two_specular.r > one_specular.r, "two sources: specular must add up, got %v after %v", two_specular, one_specular)

	// rotation {180, 0, 0} points the source to -z, away from the normal.
	_, back_ok := game.add_light(game.DirectionalLight{{180, 0, 0}, rl.WHITE, 0.6})
	testing.expect(t, back_ok && game.light_count == 3, "back source: the add must append a third source")
	back_diffuse, back_specular := game.shade_pixel(isc, mat)
	testing.expect(t, back_diffuse == two_diffuse, "back source: diffuse must not change")
	testing.expect(t, back_specular == two_specular, "back source: specular must not change")

	testing.expect(t, game.delete_light(2), "delete: the back source must go")
	testing.expect(t, game.light_count == 2, "delete: the count must drop by one")
	testing.expect(t, !game.delete_light(2), "delete: an out of range index must fail")
	testing.expect(t, !game.delete_light(-1), "delete: a negative index must fail")

	for game.light_count < game.SCENE_MAX_PER_KIND {
		_, filled_ok := game.add_light(game.DirectionalLight{{0, 0, 0}, rl.WHITE, 0.6})
		testing.expect(t, filled_ok, "limit: adds under the limit must pass")
	}
	_, over_ok := game.add_light(game.DirectionalLight{{0, 0, 0}, rl.WHITE, 0.6})
	testing.expect(t, !over_ok, "limit: an add over the limit must fail")
	testing.expect(t, game.light_count == game.SCENE_MAX_PER_KIND, "limit: the count must stay at the limit")

	// the default scene keeps its one source with its old values.
	game.lights = saved_lights
	game.light_count = saved_count
	testing.expect(t, game.light_count == 1, "default scene: one source must stay live")
	default_light, is_directional := game.lights[0].(game.DirectionalLight)
	testing.expect(t, is_directional, "default scene: the source must stay directional")
	testing.expect(t, default_light.rotation == rl.Vector3{0, 46, 145}, "default scene: the rotation must not change")
	testing.expect(t, default_light.col == rl.WHITE, "default scene: the color must not change")
	testing.expect(t, default_light.intensity == 0.6, "default scene: the intensity must not change")
	game.compile_ambient_cube()
	game.clear_scene_log()
}
