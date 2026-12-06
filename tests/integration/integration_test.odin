package integration_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.
//
// this file tests the real renderer stages and the real executor together,
// with no window. the job is built by hand here. the texture publish step
// needs a window, so stages advance by stage_index here instead. the
// final stage writes the full frame. progressive on must match
// progressive off pixel for pixel. one case also shuts the executor down
// after the first preview stage. the remaining stages must still finish
// after a restart and match the same reference.
//
// one test proc runs all cases in order. the executor and the render
// job are global state. a threaded test runner must not run cases of
// this file at the same time.

import l "core:math/linalg"
import "core:time"
import rl "vendor:raylib"
import game "../../source"
import "core:testing"

integration_deadline :: 15 * time.Second

// wait for one generation with a bounded time.
integration_wait :: proc() -> bool {
	start_tick := time.tick_now()
	for time.tick_since(start_tick) < integration_deadline {
		if game.executor_finished() {
			return true
		}
		time.sleep(100 * time.Microsecond)
	}
	return game.executor_finished()
}

// count pixels that differ. the exact count is reported on a failure.
integration_mismatches :: proc(first, second: []rl.Color) -> int {
	count := 0
	for index in 0 ..< len(first) {
		a := first[index]
		b := second[index]
		if a.r != b.r || a.g != b.g || a.b != b.b || a.a != b.a {
			count += 1
		}
	}
	return count
}

// build one job by hand for the given stage list. the same setup shape
// as the renderer tests.
integration_make_job :: proc(
	width, height: int,
	pixels: []rl.Color,
	stages: [dynamic]game.Render_Stage,
	screen_x: []f32,
	screen_z: []f32,
	culling: bool,
) -> game.Progressive_Render_Job {
	plane := game.get_screen_plane(f32(width) / f32(height), 60)
	step_x := 1.0 / f32(width)
	step_z := 2 * plane.z / f32(height)
	for x in 0 ..< width {
		screen_x[x] = plane.x - step_x * 0.5 + step_x * f32(x)
	}
	for y in 0 ..< height {
		screen_z[y] = plane.z - step_z * 0.5 - step_z * f32(y)
	}
	return game.Progressive_Render_Job {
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
		primary_culling = culling,
		active          = true,
	}
}

// run one parity case. first run every progressive stage on the real
// executor. then run the single full stage for progressive off with one
// direct worker. the two final frames must match pixel for pixel.
// when restart_midway is set, shut the executor down right after the
// first preview stage publishes. the rest of the stages then run after
// a restart on the same job.
integration_case :: proc(t: ^testing.T, width, height: int, culling, restart_midway: bool, label: string) {
	previous_job := game.g_render_job

	sentinel := rl.Color{171, 171, 171, 171}
	pixels_on := make([]rl.Color, width * height)
	pixels_off := make([]rl.Color, width * height)
	screen_x := make([]f32, width)
	screen_z := make([]f32, height)
	for index in 0 ..< len(pixels_on) {
		pixels_on[index] = sentinel
		pixels_off[index] = sentinel
	}

	stages_on: [dynamic]game.Render_Stage
	game.build_render_stages(&stages_on, width, height, true)
	stages_off: [dynamic]game.Render_Stage
	game.build_render_stages(&stages_off, width, height, false)
	testing.expectf(t, len(stages_off) == 1, "%s: progressive off must have one stage", label)
	testing.expectf(t, len(stages_on) >= 1, "%s: progressive on must have stages", label)

	game.g_render_job = integration_make_job(width, height, pixels_on, stages_on, screen_x, screen_z, culling)
	if culling {
		game.build_tile_masks(&game.g_render_job)
	}

	// run all progressive stages on the executor. advance the stage
	// index on this thread after each finished generation. this is the
	// same order progressive_render_update uses, without the publish.
	for stage_index in 0 ..< len(stages_on) {
		game.g_render_job.stage_index = stage_index
		game.executor_start()
		if restart_midway && stage_index == 0 && len(stages_on) > 1 {
			// drain the preview stage by shutdown. the next start
			// restarts the workers for the remaining stages.
			game.executor_shutdown()
			testing.expect(t, !game.executor.started, "midway shutdown must stop the executor")
		} else {
			testing.expectf(t, integration_wait(), "%s: stage %v of %v must finish in time", label, stage_index, len(stages_on))
		}
	}
	game.executor_shutdown()

	// progressive off reference. one direct worker runs the full stage.
	// a direct call claims rows. it needs a reset first, like a stage start.
	game.g_render_job.pixels = pixels_off
	game.g_render_job.stages = stages_off
	game.g_render_job.stage_index = 0
	game.g_render_job.next_row = 0
	game.render_worker(0, 1)

	mismatches := integration_mismatches(pixels_on, pixels_off)
	testing.expectf(t, mismatches == 0, "%s: progressive on must match progressive off, %v mismatches", label, mismatches)
	for index in 0 ..< len(pixels_on) {
		testing.expectf(t, pixels_on[index].a == 255, "%s: pixel %v must be traced", label, index)
		if pixels_on[index].a != 255 {
			break
		}
	}

	game.executor_shutdown()
	game.g_render_job = previous_job
	if culling {
		game.free_tile_lists()
	}
	delete(pixels_on)
	delete(pixels_off)
	delete(screen_x)
	delete(screen_z)
	delete(stages_on)
	delete(stages_off)
}

// parity cases. even and odd sizes. one case with primary culling on.
// one case with a shutdown and restart after the first preview stage.
@(test)
test_progressive_parity_headless :: proc(t: ^testing.T) {
	game.compile_scene()
	defer game.executor_shutdown()

	integration_case(t, 32, 24, false, false, "32x24")
	integration_case(t, 17, 11, false, false, "17x11")
	integration_case(t, 31, 23, true, false, "31x23 culling")
	integration_case(t, 40, 30, false, true, "40x30 restart midway")
}
