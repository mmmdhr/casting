package game

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/info"
import "core:time"
import rl "vendor:raylib"

// bench only. this file is copied into a temp copy of the tree by
// benchmarks/renderer/run.sh. it is never part of the real build.
// it times jobs from just before progressive_render_start.
// it does not call draw or the gui frame loop.
//
// instrument.py adds one call to bench_note_publish after each stage
// publish in the temp copy of renderer.odin. the hook stamps the
// first preview and the final publish. the poll loop below only wakes
// the frame update. stage changes can be seen up to one poll late.

Bench_Screen :: struct {
	width:   int,
	height:  int,
	pixels:  []rl.Color,
	texture: rl.Texture2D,
}

bench_running: bool
bench_first_set: bool
bench_full_set: bool
bench_start_tick: time.Tick
bench_first_tick: time.Tick
bench_full_tick: time.Tick

// called from the patched update proc after a stage publish. the
// stage index still names the stage that was just published.
bench_note_publish :: proc() {
	if !bench_running {
		return
	}

	if !bench_first_set && g_render_job.stage_index == 0 {
		bench_first_tick = time.tick_now()
		bench_first_set = true
	}

	last_stage := len(g_render_job.stages) - 1
	if last_stage >= 0 && g_render_job.stage_index >= last_stage && !bench_full_set {
		bench_full_tick = time.tick_now()
		bench_full_set = true
		if !bench_first_set {
			bench_first_tick = bench_full_tick
			bench_first_set = true
		}
	}
}

bench_arg_int :: proc(args: []string, name: string, fallback: int) -> int {
	prefix := fmt.tprintf("%s=", name)
	for arg in args {
		if strings.has_prefix(arg, prefix) {
			value, ok := strconv.parse_int(arg[len(prefix):])
			if ok {
				return value
			}
		}
	}
	return fallback
}

// fnv-1a over the raw rgba bytes of the full frame.
bench_frame_hash :: proc(pixels: []rl.Color) -> u64 {
	value: u64 = 14695981039346656037
	for pixel in pixels {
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

bench_one_run :: proc(screen: ^Bench_Screen, progressive: bool, poll_us: int, phase: string, round_index: int, cfg: string) -> bool {
	render_settings.render_width = i32(screen.width)
	render_settings.render_height = i32(screen.height)
	render_settings.progressive_render = progressive
	render_settings.primary_culling = true

	screen_plane := get_screen_plane(f32(screen.width) / f32(screen.height), render_settings.field_of_view_degrees)

	bench_running = true
	bench_first_set = false
	bench_full_set = false
	bench_start_tick = time.tick_now()

	// the timed span starts just before this call.
	progressive_render_start(screen.pixels, screen_plane, screen.width, screen.height, BACKGROUND_COLOR, screen.texture)

	// poll with a short sleep. this avoids a tight mutex spin.
	// the sleep is far below one frame time. it can delay a
	// stage change by at most about one poll interval.
	for g_render_job.active {
		progressive_render_update(screen.texture)
		if !g_render_job.active {
			break
		}
		if time.tick_since(bench_start_tick) > 120 * time.Second {
			fmt.printf("BENCH_ERROR timeout cfg=%s phase=%s round=%d\n", cfg, phase, round_index)
			bench_running = false
			return false
		}
		time.sleep(time.Duration(poll_us * 1000))
	}

	bench_running = false
	if !g_render_completed {
		fmt.printf("BENCH_ERROR not_completed cfg=%s phase=%s round=%d\n", cfg, phase, round_index)
		return false
	}
	if !bench_full_set || !bench_first_set {
		fmt.printf("BENCH_ERROR missing_stamp cfg=%s phase=%s round=%d first=%v full=%v\n", cfg, phase, round_index, bench_first_set, bench_full_set)
		return false
	}

	full_ms := time.duration_milliseconds(time.tick_diff(bench_start_tick, bench_full_tick))
	first_ms := time.duration_milliseconds(time.tick_diff(bench_start_tick, bench_first_tick))
	hash := bench_frame_hash(screen.pixels)
	fmt.printf(
		"BENCH_RESULT phase=%s cfg=%s round=%d full_ms=%.3f first_ms=%.3f first_valid=1 hash=%016x prog=%d culling=1 workers=%d poll_us=%d\n",
		phase,
		cfg,
		round_index,
		full_ms,
		first_ms,
		hash,
		int(progressive),
		executor.worker_count,
		poll_us,
	)
	free_all(context.temp_allocator)
	return true
}

bench_cfg :: proc(cfg_index: int, sizes: [2][2]int) -> (screen_index: int, progressive: bool, cfg: string) {
	screen_index = cfg_index / 2
	progressive = cfg_index % 2 == 0
	mode := "off"
	if progressive {
		mode = "on"
	}
	cfg = fmt.tprintf("%dx%d-prog-%s", sizes[screen_index][0], sizes[screen_index][1], mode)
	return
}

// run the bench. args are name=value pairs. warmups and runs count
// jobs per config. quick=1 runs the 400x400 size only.
bench_run :: proc(args: []string) -> bool {
	warmups := bench_arg_int(args, "warmups", 2)
	runs := bench_arg_int(args, "runs", 10)
	poll_us := bench_arg_int(args, "poll_us", 50)
	quick := bench_arg_int(args, "quick", 0)
	if warmups < 0 {
		warmups = 0
	}
	if runs < 1 {
		runs = 1
	}
	if poll_us < 0 {
		poll_us = 0
	}

	physical, logical, cores_ok := info.cpu_core_count()
	fmt.printf(
		"BENCH_META physical=%d logical=%d cores_ok=%v workers=%d poll_us=%d warmups=%d runs=%d quick=%d target_fps=%d\n",
		physical,
		logical,
		cores_ok,
		render_worker_count(),
		poll_us,
		warmups,
		runs,
		quick,
		TARGET_FPS,
	)
	fmt.printf(
		"BENCH_META camera_origin=%v yaw_deg=%v pitch_deg=%v fov_deg=%v fog=%v ambient=%v bounces=%v tile=%v culling_default=%v prog_default=%v\n",
		render_settings.camera_origin,
		render_settings.camera_rotation_degrees,
		render_settings.camera_pitch_degrees,
		render_settings.field_of_view_degrees,
		render_settings.fog_density,
		render_settings.ambient_light_scale,
		render_settings.max_reflection_bounces,
		render_settings.screen_tile_size,
		render_settings.primary_culling,
		render_settings.progressive_render,
	)

	game_init_window()
	game_init()

	// wait for the startup job from game_init. do not time it.
	startup_tick := time.tick_now()
	for g_render_job.active {
		progressive_render_update(g_screen_tex)
		if !g_render_job.active {
			break
		}
		if time.tick_since(startup_tick) > 120 * time.Second {
			fmt.printf("BENCH_ERROR startup_timeout\n")
			return false
		}
		time.sleep(time.Duration(poll_us * 1000))
	}
	fmt.printf("BENCH_META startup_job_done=1 completed=%v workers=%d\n", g_render_completed, executor.worker_count)
	free_all(context.temp_allocator)

	sizes := [2][2]int{{1024, 768}, {400, 400}}
	screen_count := 2
	if quick != 0 {
		sizes[0] = {400, 400}
		screen_count = 1
	}

	screens: [2]Bench_Screen
	for i in 0 ..< screen_count {
		width := sizes[i][0]
		height := sizes[i][1]
		pixels := make([]rl.Color, width * height)
		image := screen_image_for(pixels, width, height)
		texture := rl.LoadTextureFromImage(image)
		if texture.id == 0 {
			fmt.printf("BENCH_ERROR screen_texture_failed cfg=%dx%d\n", width, height)
			return false
		}
		screens[i] = Bench_Screen{width = width, height = height, pixels = pixels, texture = texture}
		fmt.printf("BENCH_META screen_created=%dx%d texid=%d\n", width, height, texture.id)
	}

	ok := true
	cfg_count := screen_count * 2
	for warm_index in 0 ..< warmups {
		for cfg_index in 0 ..< cfg_count {
			screen_index, progressive, cfg := bench_cfg(cfg_index, sizes)
			if !bench_one_run(&screens[screen_index], progressive, poll_us, "warmup", warm_index, cfg) {
				ok = false
			}
		}
	}

	for round_index in 0 ..< runs {
		for cfg_index in 0 ..< cfg_count {
			screen_index, progressive, cfg := bench_cfg(cfg_index, sizes)
			if !bench_one_run(&screens[screen_index], progressive, poll_us, "measured", round_index, cfg) {
				ok = false
			}
		}
	}

	for &screen in screens {
		if screen.texture.id != 0 {
			rl.UnloadTexture(screen.texture)
		}
		delete(screen.pixels)
	}

	game_shutdown()
	game_shutdown_window()
	return ok
}
