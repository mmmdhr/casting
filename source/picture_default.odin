#+build !wasm32
#+build !wasm64p32

package game

import "core:fmt"
import "core:os"

// picture_deliver writes the png bytes into the picture folder.
// it skips names that already exist, so a save never replaces a
// file from a past run. the returned path names the written file,
// or the file it could not write.
picture_deliver :: proc(png_data: []byte) -> (string, bool) {
	os.make_directory_all(PICTURE_DIR)

	path := ""
	for {
		picture_counter += 1
		path = fmt.tprintf("%s/%s", PICTURE_DIR, picture_file_name(picture_counter))
		if !os.exists(path) {
			break
		}
	}

	if !write_entire_file(path, png_data) {
		return path, false
	}

	return path, true
}
