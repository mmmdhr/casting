#!/usr/bin/env python3
"""Add the bench publish hook to a temp copy of renderer.odin.

The real tree is never edited. This script runs only on the copy that
run.sh made under a temp directory. It fails with a clear message if
the anchor line is not present exactly once, so a renderer change
cannot silently turn the bench into a no-op.

usage: python3 instrument.py TEMP_COPY_DIR
"""

import sys
from pathlib import Path

ANCHOR = "\t\tpublish_render_stage(texture)\n"
HOOK = "\t\tbench_note_publish()\n"


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: instrument.py TEMP_COPY_DIR", file=sys.stderr)
        return 2
    root = Path(sys.argv[1])
    renderer = root / "source" / "renderer.odin"
    harness = root / "source" / "bench_harness.odin"
    if not harness.is_file():
        print(f"error: bench harness missing at {harness}", file=sys.stderr)
        return 1
    if "bench_note_publish" not in harness.read_text():
        print("error: bench harness does not define bench_note_publish", file=sys.stderr)
        return 1
    text = renderer.read_text()
    count = text.count(ANCHOR)
    if count != 1:
        print(
            f"error: publish anchor found {count} times in {renderer}, "
            "expected exactly 1. the renderer changed; update "
            "benchmarks/renderer/instrument.py and the hook call.",
            file=sys.stderr,
        )
        return 1
    renderer.write_text(text.replace(ANCHOR, ANCHOR + HOOK, 1))
    print(f"instrumented {renderer}: added bench_note_publish after publish")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
