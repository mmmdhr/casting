async () => {
  // browser wasm bench driver. run this function in the page of the
  // warm render jobs through the bench exports, reads the current
  // executor diagnostics, and checks progressive parity and repeated
  // stress jobs. it returns one result object. no value is written
  // to the page or to disk by this file itself.
  //
  // page query options: bench_runs=N, bench_stress=N, bench_timeout=ms.
  // defaults: runs=3, stress=6, timeout=60000 per job.

  const params = new URLSearchParams(window.location.search);
  const runs = Math.max(1, parseInt(params.get("bench_runs") || "3", 10) || 3);
  const stressCount = Math.max(0, parseInt(params.get("bench_stress") || "6", 10) || 0);
  const timeoutMs = Math.max(5000, parseInt(params.get("bench_timeout") || "60000", 10) || 60000);

  const errors = [];
  const fail = (message) => errors.push(String(message));
  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

  function exp(name) {
    const mod = globalThis.Module;
    if (!mod) throw new Error("wasm Module global not found; is the app started?");
    const fn = mod["_" + name] || mod[name];
    if (typeof fn !== "function") throw new Error("wasm export missing: " + name);
    return fn;
  }

  // the executed counter is read with a try lock in odin. a busy try
  // reports zero for that call. retry a few times for a stable read.
  async function readExecuted() {
    const fn = exp("web_threads_executed_count");
    let value = fn();
    for (let i = 0; i < 40 && value === 0; i++) {
      await sleep(5);
      value = fn();
    }
    return value;
  }

  function hashHex() {
    const lo = exp("bench_hash_lo")() >>> 0;
    const hi = exp("bench_hash_hi")() >>> 0;
    return ((BigInt(hi) << 32n) | BigInt(lo)).toString(16).padStart(16, "0");
  }

  async function waitIdle(label) {
    const deadline = performance.now() + timeoutMs;
    while (performance.now() < deadline) {
      if ((exp("bench_status")() & 16) === 0) return true;
      await sleep(10);
    }
    fail("timeout waiting for idle before " + label);
    return false;
  }

  async function runJob(progressive) {
    if (!(await waitIdle(progressive ? "progressive on" : "progressive off"))) return null;
    exp("web_set_progressive_render")(progressive ? 1 : 0);
    const started = exp("web_threads_started_count")();
    const executedBefore = await readExecuted();
    const expectedSeq = exp("bench_trigger_render")();
    if (expectedSeq < 0) {
      fail("bench trigger refused (seq=" + expectedSeq + ")");
      return null;
    }

    let doubleTrigger = null;
    const deadline = performance.now() + timeoutMs;
    let status = 0;
    for (;;) {
      status = exp("bench_status")();
      if (doubleTrigger === null && (status & 16) !== 0) {
        // a second trigger while a job runs must be refused. the
        // pending flag refuses it with -1. record the outcome only.
        doubleTrigger = exp("bench_trigger_render")();
      }
      if ((status & 4) !== 0) break;
      if (performance.now() > deadline) {
        fail("job timeout progressive=" + progressive + " status=" + status);
        return null;
      }
      await sleep(8);
    }

    const stages = exp("bench_stages")();
    const executedAfter = await readExecuted();
    const expectedDelta = (started > 0 ? started : 1) * stages;
    const delta = executedAfter - executedBefore;
    const job = {
      progressive: progressive ? 1 : 0,
      seq: exp("bench_job_seq")(),
      width: exp("bench_width")(),
      height: exp("bench_height")(),
      stages: stages,
      first_ms: exp("bench_first_ms")(),
      full_ms: exp("bench_full_ms")(),
      hash: hashHex(),
      started: started,
      executed_before: executedBefore,
      executed_after: executedAfter,
      executed_delta: delta,
      expected_delta: expectedDelta,
      executed_ok: delta === expectedDelta,
      double_trigger: doubleTrigger,
    };
    if (!job.executed_ok) {
      fail("executed delta mismatch progressive=" + progressive +
        " delta=" + delta + " expected=" + expectedDelta +
        " started=" + started + " stages=" + stages);
    }
    if (job.seq !== expectedSeq) {
      fail("job seq mismatch got=" + job.seq + " expected=" + expectedSeq);
    }
    return job;
  }

  function percentile(values, p) {
    if (!values.length) return null;
    const xs = [...values].sort((a, b) => a - b);
    if (xs.length === 1) return xs[0];
    const rank = p * (xs.length - 1);
    const lo = Math.floor(rank);
    const hi = Math.ceil(rank);
    if (lo === hi) return xs[lo];
    return xs[lo] + (xs[hi] - xs[lo]) * (rank - lo);
  }

  function statsFor(jobs, field) {
    const values = jobs.map((j) => j[field]);
    return {
      n: values.length,
      median_ms: percentile(values, 0.5),
      p95_ms: percentile(values, 0.95),
      min_ms: values.length ? Math.min(...values) : null,
      max_ms: values.length ? Math.max(...values) : null,
    };
  }

  const canvas = document.querySelector("canvas");
  const result = {
    ok: false,
    isolated: window.crossOriginIsolated === true,
    hardware_concurrency: navigator.hardwareConcurrency || 0,
    user_agent: navigator.userAgent,
    canvas: canvas ? { width: canvas.width, height: canvas.height } : null,
    font_ok: !!(window.__webFontStatus && window.__webFontStatus.ok),
    diag_initial: null,
    diag_final: null,
    warmup: null,
    samples_on: [],
    samples_off: [],
    stress: [],
    summary_on: null,
    summary_off: null,
    parity: false,
    errors: errors,
  };

  try {
    if (!result.isolated) fail("page is not cross-origin isolated; serve with COOP/COEP");

    result.diag_initial = {
      started: exp("web_threads_started_count")(),
      executed: await readExecuted(),
      distinct: exp("web_threads_distinct_workers")(),
      hardware: exp("web_threads_hardware_concurrency")(),
    };

    await waitIdle("warmup");
    result.warmup = await runJob(true);

    for (let round = 0; round < runs; round++) {
      const on = await runJob(true);
      if (on) result.samples_on.push(on);
      const off = await runJob(false);
      if (off) result.samples_off.push(off);
    }

    result.stress_count_requested = stressCount;
    for (let i = 0; i < stressCount; i++) {
      const job = await runJob(true);
      if (job) result.stress.push(job);
    }

    result.diag_final = {
      started: exp("web_threads_started_count")(),
      executed: await readExecuted(),
      distinct: exp("web_threads_distinct_workers")(),
      hardware: exp("web_threads_hardware_concurrency")(),
    };

    result.summary_on = {
      full: statsFor(result.samples_on, "full_ms"),
      first: statsFor(result.samples_on, "first_ms"),
    };
    result.summary_off = {
      full: statsFor(result.samples_off, "full_ms"),
      first: statsFor(result.samples_off, "first_ms"),
    };

    const onHashes = [...new Set(result.samples_on.map((j) => j.hash))];
    const offHashes = [...new Set(result.samples_off.map((j) => j.hash))];
    result.parity_on_hashes = onHashes;
    result.parity_off_hashes = offHashes;
    result.parity =
      onHashes.length === 1 && offHashes.length === 1 && onHashes[0] === offHashes[0];
    if (!result.parity) fail("progressive parity failed");
    if (result.stress.length !== stressCount) fail("stress jobs incomplete");
    if (result.diag_final.distinct !== result.diag_initial.distinct) {
      fail("distinct worker count changed");
    }
    if (result.diag_initial.started > 0 &&
        result.diag_final.started !== result.diag_initial.started) {
      fail("started worker count changed");
    }
  } catch (err) {
    fail("driver error: " + ((err && err.stack) || err));
  }

  result.ok = errors.length === 0;
  window.__castingWebBench = result;
  return result;
}
