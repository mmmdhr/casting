#!/usr/bin/env python3
"""Summarize a browser wasm bench result from bench.js.

The input is the JSON result object returned by benchmarks/web/bench.js.
Save that object to a temp file, then run this script on it. Raw result
files stay in temp directories. They are not committed.

Percentiles use linear interpolation (the common type-7 rule).
Median is the type-7 p50 value.

usage: python3 summarize.py RESULT.json
"""

import json
import math
import sys


def percentile(values, p):
    xs = sorted(values)
    if not xs:
        return float("nan")
    if len(xs) == 1:
        return xs[0]
    rank = p * (len(xs) - 1)
    lo = math.floor(rank)
    hi = math.ceil(rank)
    if lo == hi:
        return xs[int(rank)]
    return xs[lo] + (xs[hi] - xs[lo]) * (rank - lo)


def stats(values):
    if not values:
        return "n=0"
    return (
        f"n={len(values)} median_ms={percentile(values, 0.50):.3f} "
        f"p95_ms={percentile(values, 0.95):.3f} min_ms={min(values):.3f} "
        f"max_ms={max(values):.3f}"
    )


def load(path):
    with open(path) as fh:
        data = json.load(fh)
    # an agent evaluator may save the value under a wrapper key.
    if isinstance(data, dict) and "ok" not in data:
        for key in ("result", "value", "data"):
            if isinstance(data.get(key), dict) and "samples_on" in data[key]:
                return data[key]
    return data


def main():
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 2
    result = load(sys.argv[1])
    print("SUMMARY_METHOD percentile=linear_interpolation_type7 median=p50")
    print(f"SUMMARY ok={result.get('ok')} isolated={result.get('isolated')} "
          f"hardware_concurrency={result.get('hardware_concurrency')} "
          f"canvas={result.get('canvas')} font_ok={result.get('font_ok')}")
    print(f"DIAG initial={result.get('diag_initial')}")
    print(f"DIAG final={result.get('diag_final')}")
    for label, samples in (("on", result.get("samples_on") or []),
                           ("off", result.get("samples_off") or [])):
        full = [float(j["full_ms"]) for j in samples]
        first = [float(j["first_ms"]) for j in samples]
        hashes = sorted({j["hash"] for j in samples})
        print(f"SUMMARY prog={label} full {stats(full)} | first {stats(first)} | hashes={','.join(hashes)}")
    stress = result.get("stress") or []
    stress_full = [float(j["full_ms"]) for j in stress]
    print(f"SUMMARY stress_jobs={len(stress)} full {stats(stress_full)}")
    print(f"PARITY match={result.get('parity')} on={result.get('parity_on_hashes')} off={result.get('parity_off_hashes')}")
    for err in result.get("errors") or []:
        print(f"ERROR {err}")
    if not result.get("ok") or not result.get("parity"):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
