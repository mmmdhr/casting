package renderer_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.

import l "core:math/linalg"
import rl "vendor:raylib"
import game "../../source"
import "core:testing"

// stage lists are built by hand here. no window call runs in these tests.

expect_stage :: proc(t: ^testing.T, stage: game.Render_Stage, width, height: int, label: string) {
	testing.expectf(t, stage.width == width && stage.height == height, "%s: expected %dx%d, got %dx%d", label, width, height, stage.width, stage.height)
}

// a square job halves backwards. the first stage is the smallest one.
@(test)
test_pyramid_stages_square :: proc(t: ^testing.T) {
	stages: [dynamic]game.Render_Stage
	defer delete(stages)

	game.build_render_stages(&stages, 400, 400, true)
	testing.expect(t, len(stages) == 6, "400x400 pyramid must have six stages")

	expected_sizes := [6]int{13, 25, 50, 100, 200, 400}
	for stage_index in 0 ..< len(stages) {
		testing.expectf(t, stages[stage_index].width == expected_sizes[stage_index], "stage %v width must halve backwards, got %v", stage_index, stages[stage_index].width)
		testing.expectf(t, stages[stage_index].height == expected_sizes[stage_index], "stage %v height must halve backwards, got %v", stage_index, stages[stage_index].height)
	}
	testing.expectf(t, max(stages[0].width, stages[0].height) <= game.RENDER_PREVIEW_MAX_DIMENSION, "first stage max size must fit the preview limit")
}

// odd sizes keep the aspect. each earlier stage is the ceiling half of the next one.
@(test)
test_pyramid_stages_odd_size :: proc(t: ^testing.T) {
	stages: [dynamic]game.Render_Stage
	defer delete(stages)

	game.build_render_stages(&stages, 401, 17, true)
	testing.expect(t, len(stages) == 6, "401x17 pyramid must have six stages")
	expect_stage(t, stages[0], 13, 1, "first stage")
	expect_stage(t, stages[5], 401, 17, "full stage")
	for stage_index in 1 ..< len(stages) {
		previous := stages[stage_index - 1]
		current := stages[stage_index]
		testing.expectf(t, previous.width == (current.width + 1) / 2, "stage %v width must be the ceiling half, got %v after %v", stage_index, previous.width, current.width)
		testing.expectf(t, previous.height == (current.height + 1) / 2, "stage %v height must be the ceiling half, got %v after %v", stage_index, previous.height, current.height)
		testing.expectf(t, previous.width > 0 && previous.height > 0, "stage %v sizes must stay positive", stage_index)
	}
}

// small sizes stop at once. no stage size drops to zero.
@(test)
test_pyramid_stages_small_sizes :: proc(t: ^testing.T) {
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
	stages: [dynamic]game.Render_Stage
	defer delete(stages)

	game.build_render_stages(&stages, 400, 300, false)
	testing.expect(t, len(stages) == 1, "progressive off must have the full stage only")
	expect_stage(t, stages[0], 400, 300, "progressive off stage")
}

// the block is about four rows. tiny stages get a smaller block.
@(test)
test_render_row_block :: proc(t: ^testing.T) {
	testing.expectf(t, game.render_row_block(400, 8) == 4, "tall stage block must cap at four rows, got %v", game.render_row_block(400, 8))
	testing.expectf(t, game.render_row_block(13, 7) == 2, "tiny stage block must shrink, got %v", game.render_row_block(13, 7))
	testing.expectf(t, game.render_row_block(3, 16) == 1, "height below count must use one row blocks, got %v", game.render_row_block(3, 16))
	testing.expectf(t, game.render_row_block(64, 1) == 4, "one worker must still use four row blocks, got %v", game.render_row_block(64, 1))
	testing.expectf(t, game.render_row_block(0, 4) == 1, "empty stage block must be one, got %v", game.render_row_block(0, 4))
}

// all worker blocks together cover each row exactly once. blocks stay contiguous.
@(test)
test_render_partition_coverage :: proc(t: ^testing.T) {
	cases := [7][2]int{{400, 8}, {13, 7}, {1, 4}, {5, 4}, {17, 3}, {64, 1}, {3, 16}}
	for case_value in cases {
		height := case_value[0]
		count := case_value[1]
		block := game.render_row_block(height, count)
		coverage := make([]int, height)
		defer delete(coverage)

		for id in 0 ..< count {
			for cycle := 0; ; cycle += 1 {
				y0, y1, valid := game.render_block_range(height, count, id, cycle)
				if !valid {
					break
				}
				testing.expectf(t, y0 >= 0 && y0 < y1 && y1 <= height, "block %v/%v rows %v..%v must fit height %v", id, cycle, y0, y1, height)
				testing.expectf(t, y1 - y0 <= block, "block %v/%v size %v must fit block limit %v", id, cycle, y1 - y0, block)
				testing.expectf(t, y0 == id * block + cycle * count * block, "block %v/%v must step by count blocks, got start %v", id, cycle, y0)
				for row in y0 ..< y1 {
					coverage[row] += 1
				}
			}
		}

		for row in 0 ..< height {
			testing.expectf(t, coverage[row] == 1, "row %v of height %v with count %v must be covered once, got %v", row, height, count, coverage[row])
		}
	}
}

@(test)
test_render_block_range_invalid :: proc(t: ^testing.T) {
	_, _, valid := game.render_block_range(10, 2, 2, 0)
	testing.expect(t, !valid, "worker id at count must be invalid")
	_, _, valid = game.render_block_range(10, 0, 0, 0)
	testing.expect(t, !valid, "zero count must be invalid")
	_, _, valid = game.render_block_range(0, 2, 0, 0)
	testing.expect(t, !valid, "zero height must be invalid")
	_, y1, last_valid := game.render_block_range(5, 4, 2, 0)
	testing.expectf(t, last_valid && y1 == 5, "last tiny block must end at the height, got %v valid %v", y1, last_valid)
}

// one worker writes only its own preview rows. the full stage writes every pixel once.
@(test)
test_render_worker_owned_rows :: proc(t: ^testing.T) {
	game.compile_scene()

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

	// preview stage 3x2 with two workers. each worker owns one row.
	// the preview is compact at the start of the shared pixels buffer.
	game.render_worker(1, 2)
	for x in 0 ..< 3 {
		testing.expectf(t, pixels[x].a == sentinel.a, "row 0 must stay untouched by worker 1, got %v", pixels[x])
		testing.expectf(t, pixels[3 + x].a == 255, "row 1 must be written by worker 1, got %v", pixels[3 + x])
	}

	game.render_worker(0, 2)
	for index in 0 ..< 6 {
		testing.expectf(t, pixels[index].a == 255, "preview pixel %v must be traced, got %v", index, pixels[index])
	}

	// full stage with two workers. every pixel gets one traced ray.
	game.g_render_job.stage_index = 1
	game.render_worker(0, 2)
	game.render_worker(1, 2)
	for index in 0 ..< len(pixels) {
		testing.expectf(t, pixels[index].a == 255, "full pixel %v must be traced, got %v", index, pixels[index])
	}

	// an out of range worker writes nothing.
	for index in 0 ..< len(pixels) {
		pixels[index] = sentinel
	}
	game.render_worker(2, 2)
	testing.expectf(t, pixels[0].a == sentinel.a, "invalid worker must not write pixels")

	game.g_render_job = previous_job
}
