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
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        super().end_headers()


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else "build/web"
    port = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
    handler = functools.partial(Handler, directory=directory)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), handler)
    print(f"serving {directory} at http://127.0.0.1:{port}/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
