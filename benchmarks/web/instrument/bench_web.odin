package game

import "core:time"

// bench only. this file is copied into a temp copy of the tree by
// benchmarks/web/run.sh. it is never part of the real web build.
//
// instrument.py adds two hooks in the temp copy only. one hook runs
// at the top of game_update. the page sets bench_want_start through
// bench_trigger_render. the game_update hook then starts one warm job
// on the main thread with the normal frame context. the other hook
// runs after each stage publish and stamps the first preview and the
// final frame. the page reads the exports below each poll.
//
// the current executor diagnostics are the production exports
// web_threads_started_count, web_threads_executed_count, and
// web_threads_distinct_workers. this file does not replace them.

bench_want_start: bool
bench_seq: int
bench_running: bool
bench_first_set: bool
bench_full_set: bool
bench_start_tick: time.Tick
bench_first_ms_v: f64
bench_full_ms_v: f64
bench_hash_v: u64
bench_width_v: int
bench_height_v: int
bench_stages_v: int
bench_progressive_v: bool

// start one pending warm job. called at the top of game_update in
// the temp copy. refuses to start while a job is active. leaves the
// pending flag set so the next idle frame starts the job.
bench_pending_start :: proc() {
	if !bench_want_start {
		return
	}
	if g_render_job.active {
		return
	}

	bench_want_start = false
	bench_seq += 1
	bench_running = true
	bench_first_set = false
	bench_full_set = false
	bench_first_ms_v = 0
	bench_full_ms_v = 0
	bench_hash_v = 0
	bench_start_tick = time.tick_now()

	start_progressive_render()

	bench_width_v = g_render_job.width
	bench_height_v = g_render_job.height
	bench_stages_v = len(g_render_job.stages)
	bench_progressive_v = render_settings.progressive_render

	if !g_render_job.active {
		bench_running = false
	}
}

// fnv-1a over the raw rgba bytes in row order.
bench_frame_hash :: proc() -> u64 {
	value: u64 = 14695981039346656037
	for pixel in g_render_job.pixels {
		value ~= u64(pixel.r)
		value *= 1099511628211
		value ~= u64(pixel.g)
		value *= 1099511628211
		value ~= u64(pixel.b)
		value *= 1099511628211
		value ~= u64(pixel.a)
		value *= 1099511628211
	}
	return value
}

// called from the patched update proc after a stage publish. the
// stage index still names the stage that was just published.
bench_note_publish :: proc() {
	if !bench_running {
		return
	}

	if !bench_first_set && g_render_job.stage_index == 0 {
		bench_first_ms_v = time.duration_milliseconds(time.tick_since(bench_start_tick))
		bench_first_set = true
	}

	last_stage := len(g_render_job.stages) - 1
	if last_stage >= 0 && g_render_job.stage_index >= last_stage && !bench_full_set {
		bench_hash_v = bench_frame_hash()
		bench_full_ms_v = time.duration_milliseconds(time.tick_since(bench_start_tick))
		if !bench_first_set {
			bench_first_ms_v = bench_full_ms_v
			bench_first_set = true
		}
		bench_full_set = true
		bench_running = false
	}
}

// the page calls this to start one warm job with the current scene
// and settings. it returns the next job sequence, or -1 when a start
// is already pending. the job starts on the next idle frame update.
@(export)
bench_trigger_render :: proc "c" () -> int {
	if bench_want_start {
		return -1
	}
	bench_want_start = true
	return bench_seq + 1
}

// status bits: 1 running, 2 first preview done, 4 full frame done,
// 8 progressive mode, 16 a job is active in the renderer, 32 pending.
@(export)
bench_status :: proc "c" () -> int {
	status := 0
	if bench_running {
		status |= 1
	}
	if bench_first_set {
		status |= 2
	}
	if bench_full_set {
		status |= 4
	}
	if bench_progressive_v {
		status |= 8
	}
	if g_render_job.active {
		status |= 16
	}
	if bench_want_start {
		status |= 32
	}
	return status
}

@(export)
bench_job_seq :: proc "c" () -> int {
	return bench_seq
}

@(export)
bench_first_ms :: proc "c" () -> f64 {
	return bench_first_ms_v
}

@(export)
bench_full_ms :: proc "c" () -> f64 {
	return bench_full_ms_v
}

@(export)
bench_width :: proc "c" () -> int {
	return bench_width_v
}

@(export)
bench_height :: proc "c" () -> int {
	return bench_height_v
}

@(export)
bench_stages :: proc "c" () -> int {
	return bench_stages_v
}

@(export)
bench_progressive :: proc "c" () -> int {
	return 1 if bench_progressive_v else 0
}

// the 64 bit hash goes out as two signed 32 bit parts. the page
// rebuilds the unsigned value from both parts.
@(export)
bench_hash_lo :: proc "c" () -> int {
	return int(i32(u32(bench_hash_v & 0xffffffff)))
}

@(export)
bench_hash_hi :: proc "c" () -> int {
	return int(i32(u32((bench_hash_v >> 32) & 0xffffffff)))
}
