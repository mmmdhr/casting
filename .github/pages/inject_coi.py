#!/usr/bin/env python3
"""Add the cross-origin isolation service worker to a web build.

github pages cannot send custom headers, but the wasm worker threads
need a cross-origin isolated page for sharedarraybuffer. this script
copies coi-serviceworker.js into the build directory, makes every
application script in index.html inert, and puts a bootstrap script
at the start of the head.

the bootstrap gates application startup: the inert scripts are only
re-created, in their original document order, once the page is
cross-origin isolated. on a first visit that is not the case, so the
bootstrap registers the service worker, waits for the page to be
controlled, shows a message, and reloads exactly once. the reload is
guarded by a sessionStorage marker, with a ?coi=1 url marker as a
fallback when storage is unavailable. if neither guard is usable, or
isolation cannot be set up, it shows a failure message and does not
reload or start the application.

the script is idempotent: running it twice does not inject the
bootstrap twice and does not inert the scripts twice.

usage:
    python3 inject_coi.py [directory]

the default matches the build output. everything the injected script
uses is relative, so the built site works from a subpath such as
https://mmmdhr.github.io/casting/ as well as from a domain root.
"""

import os
import re
import shutil
import sys

# marker comment for the injected bootstrap. the idempotency check
# looks for this string, so keep it unique to the bootstrap script.
MARKER = "<!-- coi-serviceworker registration -->"

BOOTSTRAP_SCRIPT = """<script>
(function () {
	var flag = "casting-coi-reloaded";
	var failureText = "Casting could not set up cross-origin isolation, which its worker threads need. Try a modern browser with service workers enabled, or run the web build locally with serve_web.py.";
	function isolated() {
		return window.crossOriginIsolated === true && typeof SharedArrayBuffer === "function";
	}
	function showMessage(text) {
		var warning = document.getElementById("web-threads-warning");
		if (warning) {
			warning.textContent = text;
			warning.hidden = false;
			return;
		}
		if (document.readyState === "loading") {
			document.addEventListener("DOMContentLoaded", function () {
				var later = document.getElementById("web-threads-warning");
				if (later) {
					later.textContent = text;
					later.hidden = false;
				}
			}, { once: true });
		}
	}
	function fail(message, err) {
		if (err) {
			console.error(message + " " + err);
		} else {
			console.error(message);
		}
		showMessage(message);
	}
	function storageMarker() {
		// throws when sessionStorage is unavailable.
		return sessionStorage.getItem(flag);
	}
	function alreadyReloaded() {
		try {
			return storageMarker() === "1";
		} catch (err) {
			return new URLSearchParams(location.search).get("coi") === "1";
		}
	}
	function clearMarker() {
		try {
			sessionStorage.removeItem(flag);
		} catch (err) {
		}
	}
	function startApp() {
		// re-create the inert application scripts in their original
		// document order. external scripts are awaited one at a time
		// so a following inline script only runs after them. scripts
		// created this way are classic scripts: top-level var and
		// function declarations stay global, as the page expects.
		function runNext(nodes, index) {
			if (index >= nodes.length) {
				return;
			}
			var old = nodes[index];
			var script = document.createElement("script");
			for (var i = 0; i < old.attributes.length; i++) {
				var attr = old.attributes[i];
				if (attr.name === "data-coi-inert" || attr.name === "type") {
					continue;
				}
				script.setAttribute(attr.name, attr.value);
			}
			script.removeAttribute("type");
			if (old.getAttribute("src")) {
				script.async = false;
				script.addEventListener("load", function () {
					runNext(nodes, index + 1);
				}, { once: true });
				script.addEventListener("error", function () {
					fail("Casting could not load a script it needs (" + old.getAttribute("src") + ").");
				}, { once: true });
				old.parentNode.replaceChild(script, old);
			} else {
				script.textContent = old.textContent;
				old.parentNode.replaceChild(script, old);
				runNext(nodes, index + 1);
			}
		}
		function whenReady() {
			var nodes = Array.prototype.slice.call(document.querySelectorAll("script[data-coi-inert]"));
			runNext(nodes, 0);
		}
		if (document.readyState === "loading") {
			document.addEventListener("DOMContentLoaded", whenReady, { once: true });
		} else {
			whenReady();
		}
	}
	function reloadOnce() {
		var useUrl = false;
		try {
			if (sessionStorage.getItem(flag) === "1") {
				fail(failureText);
				return;
			}
			sessionStorage.setItem(flag, "1");
		} catch (err) {
			useUrl = true;
		}
		showMessage("This page needs cross-origin isolation for its worker threads, so it will reload once to set that up.");
		if (useUrl) {
			try {
				var url = new URL(location.href);
				if (url.searchParams.get("coi") === "1") {
					fail(failureText);
					return;
				}
				url.searchParams.set("coi", "1");
				location.href = url.toString();
			} catch (err) {
				fail(failureText, err);
			}
			return;
		}
		location.reload();
	}
	function waitForControl() {
		return new Promise(function (resolve, reject) {
			if (navigator.serviceWorker.controller) {
				resolve();
				return;
			}
			var timer = setTimeout(function () {
				navigator.serviceWorker.removeEventListener("controllerchange", onChange);
				reject(new Error("timed out waiting for the service worker to control this page"));
			}, 5000);
			function onChange() {
				if (navigator.serviceWorker.controller) {
					clearTimeout(timer);
					navigator.serviceWorker.removeEventListener("controllerchange", onChange);
					resolve();
				}
			}
			navigator.serviceWorker.addEventListener("controllerchange", onChange);
			// re-check after attaching the listener, to avoid a race
			// where control arrived between the first check and now.
			if (navigator.serviceWorker.controller) {
				clearTimeout(timer);
				navigator.serviceWorker.removeEventListener("controllerchange", onChange);
				resolve();
			}
		});
	}
	if (isolated()) {
		clearMarker();
		startApp();
		return;
	}
	if (alreadyReloaded()) {
		fail(failureText);
		return;
	}
	if (!window.isSecureContext || !("serviceWorker" in navigator)) {
		fail(failureText + " Service workers need a secure context (https or localhost).");
		return;
	}
	navigator.serviceWorker.register("./coi-serviceworker.js", { scope: "./" }).then(function () {
		return waitForControl();
	}).then(function () {
		reloadOnce();
	}).catch(function (err) {
		fail(failureText, err);
	});
})();
</script>"""

INJECTION = MARKER + "\n" + BOOTSTRAP_SCRIPT + "\n"

SCRIPT_RE = re.compile(r"<script\b([^>]*)>(.*?)</script\s*>", re.IGNORECASE | re.DOTALL)
TYPE_ATTR_RE = re.compile(r"\s+type\s*=\s*(\"[^\"]*\"|'[^']*'|[^\s>]+)", re.IGNORECASE)


def inert_scripts(page):
    # replace every application script with an inert placeholder that
    # keeps its position, attributes, and (for inline scripts) text.
    # the placeholder type is text/plain, so the parser stores the
    # text without executing it. a script whose text contains a
    # closing script tag cannot be stored this way, so refuse it.
    placeholders = []

    def replace(match):
        attrs, inner = match.group(1), match.group(2)
        if "</script" in inner.lower():
            raise ValueError("a script contains a closing script tag and cannot be made inert safely")
        index = len(placeholders)
        placeholders.append(attrs.strip())
        kept = TYPE_ATTR_RE.sub("", attrs)
        return f'<script type="text/plain" data-coi-inert="{index}"{kept}>{inner}</script>'

    return SCRIPT_RE.sub(replace, page), placeholders


def main():
    target = sys.argv[1] if len(sys.argv) > 1 else "build/web"

    # fail fast. one clear message is better than a half-done injection.
    if not os.path.isdir(target):
        sys.exit(f"error: no such directory: {target}")
    index_html = os.path.join(target, "index.html")
    if not os.path.isfile(index_html):
        sys.exit(f"error: no index.html in: {target}")

    # copy the service worker from the same directory as this script.
    here = os.path.dirname(os.path.abspath(__file__))
    source = os.path.join(here, "coi-serviceworker.js")
    if not os.path.isfile(source):
        sys.exit(f"error: no coi-serviceworker.js next to this script: {source}")
    destination = os.path.join(target, "coi-serviceworker.js")
    shutil.copyfile(source, destination)
    print(f"copied coi-serviceworker.js to {destination}")

    with open(index_html, encoding="utf-8") as f:
        page = f.read()

    if MARKER in page:
        print(f"coi-serviceworker registration already in {index_html}, skipping injection")
        return

    try:
        page, placeholders = inert_scripts(page)
    except ValueError as exc:
        sys.exit(f"error: {exc}")

    # put the bootstrap at the very start of the head, before any
    # other script in the document. fall back to just before </head>,
    # then to the start of the body, then prepend.
    lowered = page.lower()
    head_start = lowered.find("<head")
    head_open_end = lowered.find(">", head_start) if head_start != -1 else -1
    if head_open_end != -1:
        page = page[: head_open_end + 1] + "\n" + INJECTION + page[head_open_end + 1 :]
    else:
        head_end = lowered.find("</head>")
        if head_end != -1:
            page = page[:head_end] + INJECTION + page[head_end:]
        else:
            body_start = lowered.find("<body")
            body_end = lowered.find(">", body_start) if body_start != -1 else -1
            if body_end != -1:
                page = page[: body_end + 1] + "\n" + INJECTION + page[body_end + 1 :]
            else:
                page = INJECTION + page

    with open(index_html, "w", encoding="utf-8") as f:
        f.write(page)
    print(f"injected coi-serviceworker registration into {index_html}")
    print(f"made {len(placeholders)} application script(s) inert: {', '.join(placeholders) or '(none)'}")


if __name__ == "__main__":
    main()
