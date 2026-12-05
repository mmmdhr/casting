package main_bench

import "core:os"
import "core:path/filepath"
import game ".."

// make a bench executable. it runs the bench copy harness.
// it is copied into a temp tree by benchmarks/renderer/run.sh.

main :: proc() {
	// set the working directory to the directory of the executable.
	// assets sit next to the executable in the bench build.
	exe_path := os.args[0]
	exe_dir := filepath.dir(string(exe_path))
	os.set_working_directory(exe_dir)

	if !game.bench_run(os.args[1:]) {
		os.exit(1)
	}
}
