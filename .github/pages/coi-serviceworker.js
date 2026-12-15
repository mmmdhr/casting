// add the cross-origin isolation headers that github pages cannot send.
//
// the wasm worker threads need sharedarraybuffer, so the page must be
// cross-origin isolated. this worker re-serves every same-origin get
// response with the opener, embedder, and resource policy headers set.
// the original headers are copied, so content-type survives (the wasm
// file must stay application/wasm). nothing is cached. opaque and
// status 0 responses pass through unchanged, as do non-get requests
// and cross-origin requests.

self.addEventListener("install", function (event) {
	self.skipWaiting();
});

self.addEventListener("activate", function (event) {
	event.waitUntil(self.clients.claim());
});

self.addEventListener("fetch", function (event) {
	if (event.request.cache === "only-if-cached" && event.request.mode !== "same-origin") {
		return;
	}
	if (event.request.method !== "GET") {
		return;
	}
	if (new URL(event.request.url).origin !== self.location.origin) {
		return;
	}
	event.respondWith(
		fetch(event.request).then(function (res) {
			if (!res || res.type === "opaque" || res.status === 0) {
				return res;
			}
			var headers = new Headers(res.headers);
			headers.set("Cross-Origin-Opener-Policy", "same-origin");
			headers.set("Cross-Origin-Embedder-Policy", "require-corp");
			headers.set("Cross-Origin-Resource-Policy", "same-origin");
			return new Response(res.body, {
				status: res.status,
				statusText: res.statusText,
				headers: headers,
			});
		})
	);
});
