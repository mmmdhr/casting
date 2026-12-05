#!/usr/bin/env python3
"""Add the web bench hooks to a temp copy of the tree.

The real tree is never edited. This script runs only on the copy
that run.sh made under a temp directory. It fails with a clear
message if an anchor line is not present exactly once, so a source
change cannot silently turn the bench into a no-op.

Two hooks are added in the temp copy:
- bench_pending_start at the top of game_update.
- bench_note_publish after each stage publish in the renderer.

usage: python3 instrument.py TEMP_COPY_DIR
"""

import sys
from pathlib import Path

PUBLISH_ANCHOR = "\t\tpublish_render_stage(texture)\n"
PUBLISH_HOOK = "\t\tbench_note_publish()\n"
UPDATE_ANCHOR = "\tprogressive_render_update(render_target_texture())\n"
UPDATE_HOOK = "\tbench_pending_start()\n"


def patch(path: Path, anchor: str, hook: str, label: str, before: bool) -> bool:
    text = path.read_text()
    count = text.count(anchor)
    if count != 1:
        print(
            f"error: {label} anchor found {count} times in {path}, "
            "expected exactly 1. the source changed; update "
            "benchmarks/web/instrument.py and the bench hooks.",
            file=sys.stderr,
        )
        return False
    replacement = hook + anchor if before else anchor + hook
    path.write_text(text.replace(anchor, replacement, 1))
    print(f"instrumented {path}: added {label} hook")
    return True


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: instrument.py TEMP_COPY_DIR", file=sys.stderr)
        return 2
    root = Path(sys.argv[1])
    bench_file = root / "source" / "bench_web.odin"
    if not bench_file.is_file():
        print(f"error: bench file missing at {bench_file}", file=sys.stderr)
        return 1
    bench_text = bench_file.read_text()
    for name in ("bench_pending_start", "bench_note_publish", "bench_trigger_render"):
        if name not in bench_text:
            print(f"error: bench file does not define {name}", file=sys.stderr)
            return 1

    ok = patch(root / "source" / "renderer.odin", PUBLISH_ANCHOR, PUBLISH_HOOK, "publish", before=False)
    ok = patch(root / "source" / "game.odin", UPDATE_ANCHOR, UPDATE_HOOK, "pending start", before=True) and ok
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
