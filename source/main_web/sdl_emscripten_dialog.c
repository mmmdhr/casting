/*
  adapted from src/dialog/emscripten/SDL_emscriptendialog.c in
  libsdl-org/SDL main at commit 21a8d6aff1f539a4bdd1dea7eccf8b882b599cde.
  the original file is part of SDL3 and keeps the zlib-style license:

  this software is provided 'as-is', without any express or implied
  warranty.  in no event will the authors be held liable for any damages
  arising from the use of this software.

  permission is granted to anyone to use this software for any purpose,
  including commercial applications, and to alter it and redistribute it
  freely, subject to the following restrictions:

  1. the origin of this software must not be misrepresented; you must not
     claim that you wrote the original software. if you use this software
     in a product, an acknowledgment in the product documentation would be
     appreciated but is not required.
  2. altered source versions must be plainly marked as such, and must not be
     misrepresented as being the original software.
  3. this notice may not be removed or altered from any source distribution.

  adaptations for the emscripten SDL3 port 3.4.2, which ships no dialog
  sources at all: the public SDL_ShowOpenFileDialog entry point is
  implemented here directly instead of the internal
  SDL_SYS_ShowFileDialogWithProperties plus properties plumbing, so no
  SDL source tree or SDL_internal.h is needed. the javascript keeps a
  plain counter on Module instead of Module.SDL3, and the dialog list
  memory is allocated and freed by the two keepalive helpers below
  instead of _malloc and _Emscripten_force_free from the page. the
  /tmp directory is created first because a nested mkdir needs it.
*/
#include <SDL3/SDL.h>

#include <emscripten/emscripten.h>
#include <stdlib.h>
#include <string.h>

EMSCRIPTEN_KEEPALIVE void SDL_Emscripten_OnFileDialogComplete(SDL_DialogFileCallback callback, void *userdata, const char *const *filelist, int filter)
{
    callback(userdata, filelist, filter);
}

EMSCRIPTEN_KEEPALIVE void SDL_Emscripten_OnFileDialogCancel(SDL_DialogFileCallback callback, void *userdata, int filter)
{
    const char *const filelist[] = { NULL };
    callback(userdata, filelist, filter);
}

EMSCRIPTEN_KEEPALIVE void SDL_Emscripten_OnFileDialogError(SDL_DialogFileCallback callback, void *userdata, int filter)
{
    callback(userdata, NULL, filter);
}

/* the javascript side allocates the path list through this helper. */
EMSCRIPTEN_KEEPALIVE void *SDL_Casting_AllocDialogList(int count)
{
    return calloc((size_t)count, sizeof(char *));
}

/* the javascript side frees the path list and its strings here. */
EMSCRIPTEN_KEEPALIVE void SDL_Casting_FreeDialogMemory(void *ptr)
{
    free(ptr);
}

static void casting_show_file_dialog(SDL_FileDialogType type, SDL_DialogFileCallback callback, void *userdata, const SDL_DialogFileFilter *filters, int nfilters, bool allow_many)
{
    if (!callback) {
        return;
    }
    if (type != SDL_FILEDIALOG_OPENFILE) {
        SDL_Unsupported();
        callback(userdata, NULL, -1);
        return;
    }

    /* *INDENT-OFF* */ // clang-format off
    MAIN_THREAD_EM_ASM({
        var callback = $0;
        var userdata = $1;
        var c_filters = $2;
        var nfilters = $3;
        var allow_many = $4;

        var filter = "";
        if (nfilters > 0 && c_filters !== 0) {
            for (var i = 0; i < nfilters; ++i) {
                var filter_ptr = c_filters + i * 8;
                var c_name = HEAP32[filter_ptr >> 2];
                var c_pattern = HEAP32[(filter_ptr + 4) >> 2];
                var name = c_name ? UTF8ToString(c_name) : "";
                var pattern = c_pattern ? UTF8ToString(c_pattern) : "";
                if (pattern && pattern != "*") {
                    var extensions = pattern.split(';');
                    for (var j = 0; j < extensions.length; ++j) {
                        if (filter != "") {
                            filter += ", ";
                        }
                        filter += "." + extensions[j];
                    }
                }
            }
        }

        var input = document.createElement("input");
        input.type = "file";
        input.multiple = !!allow_many;
        input.accept = filter;

        input.oncancel = function() {
            input.oncancel = null;
            input.onchange = null;
            _SDL_Emscripten_OnFileDialogCancel(callback, userdata, -1);
        };
        input.onchange = function() {
            input.oncancel = null;
            input.onchange = null;

            var files = Array.from(input.files);
            if (files.length == 0) {
                _SDL_Emscripten_OnFileDialogCancel(callback, userdata, -1);
                return;
            }

            var c_fs_filepath_arr = _SDL_Casting_AllocDialogList(files.length + 1);
            if (!c_fs_filepath_arr) {
                _SDL_Emscripten_OnFileDialogError(callback, userdata, -1);
                return;
            }
            function releaseFilepaths() {
                for (var i = 0; i < files.length; ++i) {
                    var c_fs_filepath = HEAP32[(c_fs_filepath_arr >> 2) + i];
                    if (c_fs_filepath) {
                        _SDL_Casting_FreeDialogMemory(c_fs_filepath);
                    }
                }
                _SDL_Casting_FreeDialogMemory(c_fs_filepath_arr);
            }

            var fs_tmpdir = "/tmp/filedialog";
            try { FS.mkdir("/tmp"); } catch (e) {}
            try { FS.mkdir(fs_tmpdir); } catch (e) {}

            var file_promises = [];
            for (var i = 0; i < files.length; ++i) {
                file_promises.push(files[i].arrayBuffer());
            }

            Promise.all(file_promises).then(function(file_buffers) {
                for (var i = 0; i < file_buffers.length; ++i) {
                    if (!Module['__casting_dialog_count']) {
                        Module['__casting_dialog_count'] = 0;
                    }
                    var fs_dialogdir = fs_tmpdir + "/" + Module['__casting_dialog_count'];
                    Module['__casting_dialog_count'] += 1;

                    var fs_filepath = fs_dialogdir + "/" + files[i].name;
                    var c_fs_filepath = stringToNewUTF8(fs_filepath);
                    var uint8_array = new Uint8Array(file_buffers[i]);

                    FS.mkdir(fs_dialogdir);
                    var stream = FS.open(fs_filepath, "w");
                    FS.write(stream, uint8_array, 0, uint8_array.length, 0);
                    FS.close(stream);
                    HEAP32[(c_fs_filepath_arr >> 2) + i] = c_fs_filepath;
                }
                _SDL_Emscripten_OnFileDialogComplete(callback, userdata, c_fs_filepath_arr, -1);
                releaseFilepaths();
            }).catch(function() {
                _SDL_Emscripten_OnFileDialogError(callback, userdata, -1);
                releaseFilepaths();
            });
        };

        input.click();
    }, callback, userdata, filters, nfilters, allow_many);
    /* *INDENT-ON* */ // clang-format on
}

void SDL_ShowOpenFileDialog(SDL_DialogFileCallback callback, void *userdata, SDL_Window *window, const SDL_DialogFileFilter *filters, int nfilters, const char *default_location, bool allow_many)
{
    (void)window;
    (void)default_location;
    casting_show_file_dialog(SDL_FILEDIALOG_OPENFILE, callback, userdata, filters, nfilters, allow_many);
}

void SDL_ShowSaveFileDialog(SDL_DialogFileCallback callback, void *userdata, SDL_Window *window, const SDL_DialogFileFilter *filters, int nfilters, const char *default_location)
{
    (void)window;
    (void)filters;
    (void)nfilters;
    (void)default_location;
    casting_show_file_dialog(SDL_FILEDIALOG_SAVEFILE, callback, userdata, NULL, 0, false);
}

void SDL_ShowOpenFolderDialog(SDL_DialogFileCallback callback, void *userdata, SDL_Window *window, const char *default_location, bool allow_many)
{
    (void)window;
    (void)default_location;
    (void)allow_many;
    casting_show_file_dialog(SDL_FILEDIALOG_OPENFOLDER, callback, userdata, NULL, 0, false);
}

void SDL_ShowFileDialogWithProperties(SDL_FileDialogType type, SDL_DialogFileCallback callback, void *userdata, SDL_PropertiesID props)
{
    SDL_DialogFileFilter *filters = (SDL_DialogFileFilter *)SDL_GetPointerProperty(props, SDL_PROP_FILE_DIALOG_FILTERS_POINTER, NULL);
    int nfilters = (int)SDL_GetNumberProperty(props, SDL_PROP_FILE_DIALOG_NFILTERS_NUMBER, 0);
    bool allow_many = SDL_GetBooleanProperty(props, SDL_PROP_FILE_DIALOG_MANY_BOOLEAN, false);

    casting_show_file_dialog(type, callback, userdata, filters, nfilters, allow_many);
}
