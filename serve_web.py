#!/usr/bin/env python3
"""Serve the web build with cross-origin isolation headers.

sharedarraybuffer and wasm threads need the page to be cross-origin
isolated. the opener policy and the embedder policy below give that
isolation for a page served from localhost. all game files are
same-origin, so require-corp needs no extra resource policy headers.

usage:
    python3 serve_web.py [directory] [port]

the defaults match the build output and the usual local port.
"""

import functools
import http.server
import os
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        super().end_headers()


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else "build/web"

    # fail fast. one clear message is better than a server that only
    # answers 404 for a missing build directory.
    if not os.path.isdir(directory):
        sys.exit(
            f"error: no such directory: {directory}\n"
            "build the web output first, then run this tool again."
        )

    try:
        port = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
    except ValueError:
        sys.exit(f"error: port must be an integer: {sys.argv[2]!r}")

    handler = functools.partial(Handler, directory=directory)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), handler)
    print(f"serving {directory} at http://127.0.0.1:{port}/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
