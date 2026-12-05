#!/usr/bin/env python3
"""Summarize BENCH_RESULT lines from a native renderer bench log.

Percentiles use linear interpolation (the common type-7 rule).
Median is the type-7 p50 value. Only phase=measured lines count.
Warmup lines stay in the log but do not count.

usage: python3 summarize.py LOG
"""

import math
import re
import statistics
import sys
from collections import defaultdict

LINE = re.compile(
    r"BENCH_RESULT .*phase=(?P<phase>\S+) cfg=(?P<cfg>\S+) round=(?P<round>\d+) "
    r"full_ms=(?P<full>[0-9.]+) first_ms=(?P<first>[0-9.]+) first_valid=(?P<fv>\d+) hash=(?P<hash>[0-9a-f]+)"
)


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
    return {
        "n": len(values),
        "median": percentile(values, 0.50),
        "p95": percentile(values, 0.95),
        "min": min(values),
        "max": max(values),
        "mean": statistics.fmean(values),
    }


def fmt(s):
    return (
        f"n={s['n']} median_ms={s['median']:.3f} p95_ms={s['p95']:.3f} "
        f"min_ms={s['min']:.3f} max_ms={s['max']:.3f} mean_ms={s['mean']:.3f}"
    )


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "bench.log"
    full = defaultdict(list)
    first = defaultdict(list)
    hashes = defaultdict(set)
    warmup_counts = defaultdict(int)

    with open(path) as fh:
        for line in fh:
            m = LINE.search(line)
            if not m:
                continue
            d = m.groupdict()
            if d["phase"] == "warmup":
                warmup_counts[d["cfg"]] += 1
                continue
            if d["phase"] != "measured":
                continue
            if d["fv"] != "1":
                print(f"SUMMARY_WARN first_valid=0 cfg={d['cfg']} round={d['round']}")
            full[d["cfg"]].append(float(d["full"]))
            first[d["cfg"]].append(float(d["first"]))
            hashes[d["cfg"]].add(d["hash"])

    print("SUMMARY_METHOD percentile=linear_interpolation_type7 median=p50")
    for cfg in sorted(full):
        fs = stats(full[cfg])
        ts = stats(first[cfg])
        print(
            f"SUMMARY cfg={cfg} full {fmt(fs)} | "
            f"first {fmt(ts)} | hashes={','.join(sorted(hashes[cfg]))} "
            f"distinct_hashes={len(hashes[cfg])} warmup_excluded={warmup_counts.get(cfg, 0)}"
        )

    sizes = sorted({cfg.split("-prog-")[0] for cfg in full})
    parity_ok = True
    for size in sizes:
        on = f"{size}-prog-on"
        off = f"{size}-prog-off"
        match = hashes.get(on, set()) == hashes.get(off, set()) and len(hashes.get(on, set())) == 1
        parity_ok = parity_ok and match
        print(
            f"PARITY size={size} prog_on_hashes={','.join(sorted(hashes.get(on, [])))} "
            f"prog_off_hashes={','.join(sorted(hashes.get(off, [])))} match={str(match).lower()}"
        )

    if not full:
        print("SUMMARY_ERROR no measured BENCH_RESULT lines found")
        return 1
    if not parity_ok:
        print("SUMMARY_ERROR progressive parity failed")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
