// This file runs at the top of the generated script in every thread.
// On the main thread it does nothing. The page shell owns the module.
// In a pthread worker the generated script loads the same script file
// and receives the compiled module from the main thread. It then calls
// Module.instantiateWasm if one exists. Workers need the small odin_env
// import set that odin.js gives only to the page. This hook gives the
// worker the same five functions and instantiates the received module.
// The worker still never runs main_start. It only runs thread entries.

(function () {
    var isWorker = typeof window === "undefined" &&
        typeof self !== "undefined" &&
        typeof self.name === "string" &&
        self.name.indexOf("em-pthread") === 0;
    if (!isWorker) {
        return;
    }

    var moduleObject = globalThis.Module || (globalThis.Module = {});
    moduleObject.instantiateWasm = function (imports, successCallback) {
        var memory = imports.env.memory;
        function bytes(ptr, len) {
            return new Uint8Array(memory.buffer, ptr, len);
        }
        function text(ptr, len) {
            return new TextDecoder("utf-8").decode(bytes(ptr, len));
        }
        var workerImports = Object.assign({}, imports, {
            odin_env: {
                write: function (fd, ptr, len) {
                    var str = text(ptr, len);
                    if (fd == 2) {
                        console.error(str);
                    } else {
                        console.log(str);
                    }
                },
                rand_bytes: function (ptr, len) {
                    var target = bytes(ptr, len);
                    if (typeof crypto !== "undefined" && crypto.getRandomValues) {
                        crypto.getRandomValues(target);
                    } else {
                        for (var i = 0; i < target.length; i++) {
                            target[i] = Math.floor(Math.random() * 256);
                        }
                    }
                },
                sin: Math.sin,
                cos: Math.cos,
                pow: Math.pow
            }
        });
        var compiled = globalThis.wasmModule;
        // instantiate with a module resolves with the instance itself.
        // do it synchronously. the worker glue runs the thread runtime
        // right after this hook returns.
        var instance = new WebAssembly.Instance(compiled, workerImports);
        return successCallback(instance, compiled);
    };
})();
