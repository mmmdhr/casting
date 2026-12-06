/*
the stage executor for the progressive renderer.

permanent worker threads run the stages of one render job. the main
thread calls executor_start once per stage. it then polls
executor_finished from the frame update. a true return means every
worker has finished the stage and the main thread may read the pixels
and start the next stage. executor_shutdown drains the stage in hand
and joins the workers before the caller frees any job data.

one short mutex guards the scheduler state. one condition variable
sleeps the workers between stages. two reusable barriers separate the
stages among the compute workers only. worker zero also coordinates:
it publishes the finished generation under the mutex after the finish
barrier. a worker that lags behind always adopts and drains the
outstanding generation first. it exits only when it has caught up to
the newest generation and shutdown was requested. workers claim one
row at a time under the same single mutex. the shared row counter
resets once per stage start, before workers wake. no lock is held
while a worker renders. there is no per strip dispatch and no spin
loop in workers.

the page passes the hardware core count on the web before the first
stage. the worker count is that count minus one. on native targets
render_worker_count provides the count.
*/

package game

import "base:runtime"
import "core:sync"
import "core:thread"

EXECUTOR_MAX_WORKERS :: 16
EXECUTOR_STACK_BYTES :: 1024 * 1024

when ODIN_OS == .JS {
	// opaque pthread attr storage. the size comes from the
	// emscripten wasm32 abi.
	Executor_Attr :: struct {
		data: [11]i32,
	}

	@(default_calling_convention = "c")
	foreign {
		pthread_create :: proc(thread: ^rawptr, attr: rawptr, start: rawptr, arg: rawptr) -> int ---
		pthread_join :: proc(thread: rawptr, retval: rawptr) -> int ---
		pthread_attr_init :: proc(attr: rawptr) -> int ---
		pthread_attr_setstacksize :: proc(attr: rawptr, stack_size: int) -> int ---
		pthread_attr_destroy :: proc(attr: rawptr) -> int ---
	}
}

// scheduler state. the fields from generation on are under the mutex.
// counts and contexts are set before the threads start.
Executor_State :: struct {
	mutex: sync.Mutex,
	cond: sync.Cond,
	start_barrier: sync.Barrier,
	finish_barrier: sync.Barrier,
	threads_native: [EXECUTOR_MAX_WORKERS]^thread.Thread,
	threads_js: [EXECUTOR_MAX_WORKERS]rawptr,
	worker_count: int,
	started: bool,
	generation: int,
	finished_generation: int,
	shutdown: bool,
	executed_calls: int,
	registered_count: int,
	// main thread only. a web start that could not take the mutex
	// yet. the next finished poll publishes it. see executor_start.
	start_pending: bool,
	context_saved: runtime.Context,
	hardware_count: i32,
}

executor: Executor_State

// lock for the main thread at shutdown only. shutdown already waits
// in the join, so it may retry the try lock here. it must never sleep
// in a futex on the web main thread. normal runtime paths use try
// lock or a plain lock. workers use the plain lock.
executor_lock_main :: proc() {
	when ODIN_OS == .JS {
		for !sync.mutex_try_lock(&executor.mutex) {
		}
	} else {
		sync.mutex_lock(&executor.mutex)
	}
}

// the common worker loop. the mutex is held at the top of each turn.
// sleep only while caught up and not shutting down. exit only when
// caught up and shutting down. otherwise always run the outstanding
// generation through both barriers, then loop.
executor_loop :: proc(id: int) {
	context = executor.context_saved

	sync.mutex_lock(&executor.mutex)
	executor.registered_count += 1
	gen := 0
	for {
		for gen == executor.generation && !executor.shutdown {
			sync.cond_wait(&executor.cond, &executor.mutex)
		}
		if gen == executor.generation && executor.shutdown {
			sync.mutex_unlock(&executor.mutex)
			return
		}

		gen = executor.generation
		ctx := executor.context_saved
		sync.mutex_unlock(&executor.mutex)

		context = ctx
		_ = sync.barrier_wait(&executor.start_barrier)
		render_worker(id, executor.worker_count)
		_ = sync.barrier_wait(&executor.finish_barrier)

		sync.mutex_lock(&executor.mutex)
		if id == 0 {
			executor.finished_generation = gen
			executor.executed_calls += executor.worker_count
		}
	}
}

executor_worker_native :: proc(t: ^thread.Thread) {
	when ODIN_OS != .JS {
		executor_loop(t.user_index)
	}
}

executor_worker_js :: proc "c" (arg: rawptr) -> rawptr {
	when ODIN_OS == .JS {
		context = executor.context_saved
		executor_loop(int(uintptr(arg)))
	}
	return nil
}

executor_count :: proc() -> int {
	result := clamp(render_worker_count(), 1, EXECUTOR_MAX_WORKERS)
	when ODIN_OS == .JS {
		if executor.hardware_count > 0 {
			result = clamp(int(executor.hardware_count) - 1, 1, EXECUTOR_MAX_WORKERS)
		}
	}
	return result
}

// create the permanent workers once. a partial start keeps the
// workers that did start. the barriers take the created count.
executor_init :: proc() {
	if executor.started {
		return
	}

	// no worker exists yet, so no lock guards these writes.
	executor.shutdown = false
	executor.generation = 0
	executor.finished_generation = 0
	executor.executed_calls = 0
	executor.registered_count = 0
	executor.start_pending = false

	requested := executor_count()
	created := 0
	when ODIN_OS == .JS {
		attr: Executor_Attr
		pthread_attr_init(cast(rawptr)&attr.data[0])
		pthread_attr_setstacksize(cast(rawptr)&attr.data[0], EXECUTOR_STACK_BYTES)
		for i in 0 ..< requested {
			rc := pthread_create(&executor.threads_js[i], cast(rawptr)&attr.data[0], cast(rawptr)executor_worker_js, cast(rawptr)uintptr(i))
			if rc != 0 {
				break
			}
			created += 1
		}
		pthread_attr_destroy(cast(rawptr)&attr.data[0])
	} else {
		for i in 0 ..< requested {
			t := thread.create(executor_worker_native)
			t.user_index = i
			executor.threads_native[i] = t
			thread.start(t)
			created += 1
		}
	}

	if created == 0 {
		executor.worker_count = 0
		executor.started = false
		return
	}

	sync.barrier_init(&executor.start_barrier, created)
	sync.barrier_init(&executor.finish_barrier, created)

	executor.worker_count = created
	executor.started = true
}

// claim the next row of the stage. the mutex guards the shared row
// counter only. it is not held while a worker traces the row. the
// counter resets in executor_start before dispatch.
executor_claim_row :: proc(height: int) -> (row: int, valid: bool) {
	if height <= 0 {
		return
	}

	sync.mutex_lock(&executor.mutex)
	row = g_render_job.next_row
	if row < height {
		g_render_job.next_row = row + 1
		valid = true
	}
	sync.mutex_unlock(&executor.mutex)
	return
}

// start one stage on the permanent workers. this only publishes the
// stage under the mutex and wakes the workers. it never waits.
executor_start :: proc() {
	executor.context_saved = context

	if !executor.started {
		executor_init()
	}

	if executor.worker_count == 0 {
		// no worker could start. run the whole stage here so the
		// pixels stay correct, then mark the stage finished. no
		// worker exists, so these writes need no lock.
		g_render_job.next_row = 0
		render_worker(0, 1)
		executor.generation += 1
		executor.finished_generation = executor.generation
		executor.executed_calls += 1
		return
	}

	when ODIN_OS == .JS {
		// never wait for the mutex on the web main thread. if it is
		// busy, remember the stage and let the next finished poll
		// publish it. that poll reports false until it stages done.
		if sync.mutex_try_lock(&executor.mutex) {
			executor.start_pending = false
			executor.generation += 1
			g_render_job.next_row = 0
			sync.cond_broadcast(&executor.cond)
			sync.mutex_unlock(&executor.mutex)
		} else {
			executor.start_pending = true
		}
	} else {
		sync.mutex_lock(&executor.mutex)
		executor.generation += 1
		g_render_job.next_row = 0
		sync.cond_broadcast(&executor.cond)
		sync.mutex_unlock(&executor.mutex)
	}
}

// a true return means a stage published by executor_start has passed
// the finish barrier. the caller may then read the pixels and start
// the next stage. a busy try lock reports false for this call. this
// poll also publishes a start that the busy web main thread deferred.
executor_finished :: proc() -> bool {
	result := false
	if sync.mutex_try_lock(&executor.mutex) {
		if executor.start_pending {
			executor.start_pending = false
			executor.generation += 1
			g_render_job.next_row = 0
			sync.cond_broadcast(&executor.cond)
		}
		result = executor.finished_generation == executor.generation
		sync.mutex_unlock(&executor.mutex)
	}
	return result
}

// request shutdown, then drain and join. a worker behind the newest
// generation still adopts and drains it through both barriers. after
// this returns no worker can touch the job data. safe to call when
// idle and when no stage ever started.
executor_shutdown :: proc() {
	if !executor.started {
		return
	}

	executor_lock_main()
	if executor.start_pending {
		// publish the deferred stage first. the workers drain it
		// through both barriers before they exit.
		executor.start_pending = false
		executor.generation += 1
		g_render_job.next_row = 0
	}
	executor.shutdown = true
	sync.cond_broadcast(&executor.cond)
	sync.mutex_unlock(&executor.mutex)

	when ODIN_OS == .JS {
		for i in 0 ..< executor.worker_count {
			pthread_join(executor.threads_js[i], nil)
		}
	} else {
		for i in 0 ..< executor.worker_count {
			thread.join(executor.threads_native[i])
		}
		for i in 0 ..< executor.worker_count {
			thread.destroy(executor.threads_native[i])
			executor.threads_native[i] = nil
		}
	}

	executor.worker_count = 0
	executor.started = false
	executor.shutdown = false
	executor.generation = 0
	executor.finished_generation = 0
	executor.executed_calls = 0
	executor.registered_count = 0
	executor.start_pending = false
}

// the page calls this before the first stage on the web. the main
// thread writes the core count once, before any worker thread exists.
@(export)
web_threads_set_hardware_concurrency :: proc "c" (cores: int) {
	executor.hardware_count = i32(cores)
}

@(export)
web_threads_hardware_concurrency :: proc "c" () -> int {
	return int(executor.hardware_count)
}

@export
web_threads_started_count :: proc "c" () -> int {
	return executor.worker_count
}

@export
web_threads_executed_count :: proc "c" () -> int {
	result := 0
	if sync.mutex_try_lock(&executor.mutex) {
		result = executor.executed_calls
		sync.mutex_unlock(&executor.mutex)
	}
	return result
}

@export
web_threads_distinct_workers :: proc "c" () -> int {
	result := 0
	if sync.mutex_try_lock(&executor.mutex) {
		result = executor.registered_count
		sync.mutex_unlock(&executor.mutex)
	}
	return result
}
