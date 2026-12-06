package executor_test

// these tests live outside source/ on purpose. core:testing pulls core:os,
// and core:os panics at compile time on js/wasm. the web build compiles source/ only.
//
// this file tests the real executor in source/executor.odin with the real
// render_worker in source/renderer.odin. the job is built by hand here.
// no window call runs in these tests. one test proc runs all phases in
// order. the executor and the render job are global state. a threaded
// test runner must not run phases of this file at the same time.
//
// motion: the temporary isolated executor probe drove a stub worker and
// counted calls per worker. this test keeps that shape (exact counts per
// generation, drain on shutdown, restart) but uses the real renderer.
// a direct one worker render is the reference for the pixel output.

import l "core:math/linalg"
import "core:time"
import rl "vendor:raylib"
import game "../../source"
import "core:testing"

executor_deadline :: 15 * time.Second

// wait for one generation with a bounded time. a false return means the
// generation did not finish in time. the test then reports the failure
// and the runner timeout still bounds a full hang in shutdown.
executor_wait :: proc() -> bool {
	start_tick := time.tick_now()
	for time.tick_since(start_tick) < executor_deadline {
		if game.executor_finished() {
			return true
		}
		time.sleep(100 * time.Microsecond)
	}
	return game.executor_finished()
}

executor_fill :: proc(pixels: []rl.Color, value: rl.Color) {
	for index in 0 ..< len(pixels) {
		pixels[index] = value
	}
}

// count pixels that differ. the exact count is reported on a failure.
executor_mismatches :: proc(first, second: []rl.Color) -> int {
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

// build one full stage job by hand. the same setup shape as the
// renderer tests. the executor runs render_worker on this job.
executor_make_job :: proc(
	width, height: int,
	pixels: []rl.Color,
	stages: [dynamic]game.Render_Stage,
	screen_x: []f32,
	screen_z: []f32,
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
		primary_culling = false,
		active          = true,
	}
}

// one lifecycle test. phases run in order on the one global executor.
// phase 1: idle shutdown is safe. repeated generations run exactly once
// per worker per generation and write the reference pixels.
// phase 2: shutdown right after start drains the stage exactly once.
// phase 3: shutdown after one finished stage and one new start drains
// both generations. the executor then restarts and runs more stages.
@(test)
test_executor_lifecycle :: proc(t: ^testing.T) {
	game.compile_scene()

	previous_job := game.g_render_job
	defer game.executor_shutdown()

	width := 96
	height := 72
	sentinel := rl.Color{171, 171, 171, 171}

	pixels := make([]rl.Color, width * height)
	defer delete(pixels)
	reference := make([]rl.Color, width * height)
	defer delete(reference)
	screen_x := make([]f32, width)
	defer delete(screen_x)
	screen_z := make([]f32, height)
	defer delete(screen_z)

	stages: [dynamic]game.Render_Stage
	defer delete(stages)
	append(&stages, game.Render_Stage{width = width, height = height})

	game.g_render_job = executor_make_job(width, height, pixels, stages, screen_x, screen_z)

	// direct one worker render. this is the row and output reference.
	// a direct call claims rows. it needs a reset first, like a stage start.
	game.g_render_job.next_row = 0
	game.render_worker(0, 1)
	for index in 0 ..< len(reference) {
		reference[index] = pixels[index]
	}
	testing.expect(t, executor_mismatches(pixels, reference) == 0, "direct render must match its copy")

	// idle shutdown before any start, twice. no worker exists yet.
	game.executor_shutdown()
	game.executor_shutdown()
	testing.expect(t, !game.executor.started, "executor must stay stopped after idle shutdown")

	// phase 1: repeated generations on the permanent workers.
	workers := 0
	calls_per_stage := 1
	for generation in 1 ..= 25 {
		executor_fill(pixels, sentinel)
		calls_before := game.executor.executed_calls
		game.executor_start()
		testing.expectf(t, executor_wait(), "generation %v must finish in time", generation)
		if generation == 1 {
			workers = game.executor.worker_count
			calls_per_stage = max(1, workers)
			testing.expectf(t, workers >= 1, "native executor must start at least one worker, got %v", workers)
		}
		calls_done := game.executor.executed_calls - calls_before
		testing.expectf(t, calls_done == calls_per_stage, "generation %v must run once per worker, got %v calls for %v workers", generation, calls_done, calls_per_stage)
		mismatches := executor_mismatches(pixels, reference)
		testing.expectf(t, mismatches == 0, "generation %v pixels must match the direct render, %v mismatches", generation, mismatches)
		// each start resets the row counter. each finished stage ends claimed out.
		testing.expectf(t, game.g_render_job.next_row == height, "generation %v must end with all rows claimed, got %v", generation, game.g_render_job.next_row)
	}

	// shutdown while idle between stages, twice. then phase 2 restarts it.
	game.executor_shutdown()
	game.executor_shutdown()
	testing.expect(t, !game.executor.started, "executor must be stopped after idle shutdown")

	// phase 2: shutdown right after start must drain the stage.
	// shutdown joins the workers first. a drained stage writes every
	// row. a partial stage would leave sentinel pixels. the executed
	// counter resets at shutdown, so exact counts are read in phase 1
	// and phase 3 while the workers are still up. here the pixels and
	// the stopped state prove the drain completed before the join.
	for round in 0 ..< 10 {
		executor_fill(pixels, sentinel)
		game.executor_start()
		game.executor_shutdown()
		mismatches := executor_mismatches(pixels, reference)
		testing.expectf(t, mismatches == 0, "drain round %v pixels must match the direct render, %v mismatches", round, mismatches)
		testing.expect(t, !game.executor.started, "executor must be stopped after a drain shutdown")
	}

	// phase 2b: finish one stage, start the next, then shut down at
	// once. the second generation must drain before the join returns.
	executor_fill(pixels, sentinel)
	game.executor_start()
	testing.expect(t, executor_wait(), "restart stage must finish in time")
	workers = game.executor.worker_count
	calls_per_stage = max(1, workers)
	game.executor_start()
	game.executor_shutdown()
	mismatches := executor_mismatches(pixels, reference)
	testing.expectf(t, mismatches == 0, "early next shutdown pixels must match, %v mismatches", mismatches)

	// phase 3: early next generation with counters still valid.
	// finish one stage, start the next, and read the delta after the
	// finished barrier but before shutdown. the wait is bounded.
	for round in 0 ..< 5 {
		executor_fill(pixels, sentinel)
		game.executor_start()
		testing.expectf(t, executor_wait(), "early next round %v first stage must finish", round)
		calls_before := game.executor.executed_calls
		game.executor_start()
		testing.expectf(t, executor_wait(), "early next round %v second stage must finish", round)
		calls_done := game.executor.executed_calls - calls_before
		testing.expectf(t, calls_done == calls_per_stage, "early next round %v delta must be one stage, got %v", round, calls_done)
		mismatches = executor_mismatches(pixels, reference)
		testing.expectf(t, mismatches == 0, "early next round %v pixels must match, %v mismatches", round, mismatches)
	}

	// final restart after all shutdowns. one more stage must finish.
	executor_fill(pixels, sentinel)
	game.executor_start()
	testing.expect(t, executor_wait(), "final restart stage must finish in time")
	mismatches = executor_mismatches(pixels, reference)
	testing.expectf(t, mismatches == 0, "final restart pixels must match, %v mismatches", mismatches)

	game.executor_shutdown()
	game.g_render_job = previous_job
}
