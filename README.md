# casting 🛋️

![Casting editor with a rendered scene between the settings and inspector panels](screenshot.png)

casting is a small ray tracer written in Odin. Raylib draws the window and the GUI, and the same renderer code runs on the desktop and in the browser. In the GUI you can change the camera, objects, materials, and lights. The picture updates in stages — first a low-resolution preview, then the full image — because worker threads trace the rows while the editor stays usable.

Try it in the browser: <https://mmmdhr.github.io/casting/>

## How it renders

casting doesn't use a rasterizer or a GPU pipeline. It uses the CPU instead. Each pixel sends one ray from the camera, and the program finds where the ray hits a sphere, cube, cone, triangle, or surface by direct math. The pixel is shaded at the exact hit point, so there's no blending of values across a triangle and no depth buffer to worry about. This is ray tracing (Whitted-style, if you want the name): for a reflection the tracer sends a new ray from the hit point and repeats this for each bounce, up to the bounce limit. Not a path-tracing like in Cyberpunk 2077, where rays move in random directions and the picture builds itself from noisy Monte Carlo samples: here the reflections always give the same result, and the progressive stages are stages of resolution, not collecting samples. The renderer is multithreaded: permanent worker threads claim rows one at a time (all cores but one, at most 16; the web build uses browser threads the same way), the main thread draws the window and the GUI, and since each row is independent the result doesn't depend on the order. The cost is speed, because a heavy scene at a large size is slow and there's no hardware acceleration. A part of the goal was also to see how much you can get out of a modern CPU, keeping the code more or less clean and in a normal Odin style.

Meshes use a bounding volume hierarchy (BVH) built when the scene compiles. It is a tree over the model in 3D space, built by splitting the model into two halves again and again and putting a bounding box around each half, so a ray only tests the candidate triangles along its path instead of every face. The same structure serves primary, shadow and reflection rays.

Ambient (indirect) light would need sky rays for each pixel and each bounce if we traced it directly, and that's expensive, so casting uses a simpler method from Valve's Source engine: the *ambient cube* ([SIGGRAPH 2006 chapter](https://advances.realtimerendering.com/s2006/Chapter7-Shading_in_Valve's_Source_Engine.pdf), [Valve wiki](https://developer.valvesoftware.com/wiki/Ambient_light)). The cube holds six colors, one for each cube-face direction, and the program blends them with the squared parts of the surface normal. The cube is rebuilt when the scene compiles or when the background changes. It samples the background on each face, weights the samples by cosine and solid angle, and for the directions that hit the floor it takes one diffuse bounce from the floor instead of the sky color. After this, ambient light costs only a few multiplications per hit.

## The editor

- Objects: spheres, cubes, cones, triangles, and surfaces, which you can add, delete, and select with a click, and move, rotate, or scale with a gizmo; point and directional lights work the same way.
- Materials: plain color, a checkerboard (UV offset and scale, orthographic or equirectangular projection), or a texture with an optional normal map, each with its own Phong exponent and reflectivity.
- Shading: diffuse light plus Blinn–Phong specular, with shadow rays blocking the direct light, fog by first-hit distance, and reflections up to a bounce limit.
- Background: skybox textures or one plain color, where a semi-transparent plain color shows over a checkerboard.
- Settings panel: render size, camera, FOV, fog, ambient, specular, biases, bounces, tile size, culling, progressive on/off, and viewport mode, plus a scene log.
- Take a picture: saves the finished render as a PNG without panels — into `pictures/` on the desktop, or as a download in the browser.

## Build

You need Odin in `PATH`. The web build also needs Emscripten (`emcc`, or set `EMSCRIPTEN_SDK_DIR` to point to the SDK), while the server script needs Python 3.

```sh
./build_release.sh                        # -> build/release/game_release.bin (assets copied alongside)
./build/release/game_release.bin
./build_debug.sh                          # -> build/debug/game_debug.bin
./build_hot_reload.sh                     # -> ./game_hot_reload.bin
./build_web.sh                            # -> build/web/index.html
python3 serve_web.py build/web 8765       # then open http://127.0.0.1:8765/
```

Use `serve_web.py` instead of a plain static server: it sends the COOP and COEP headers that give the page the cross-origin isolation `SharedArrayBuffer` and the wasm worker threads need.

### Deploy

The `Pages` workflow builds the web app and publishes it to GitHub Pages on every push to `main`. The deployment injects a small service worker for cross-origin isolation, since GitHub Pages cannot send those headers itself (see `.github/pages/`).

## Controls

| Input | Action |
| --- | --- |
| hold `RMB`/`MMB`, move mouse · `WASD` | look · fly |
| `1` / `2` / `3` · left click in viewport · `Esc` | gizmo move/rotate/scale · select object or light · quit |
| `F5` / `F6` | reload / restart game code (hot-reload build only) |

## Tests

The tests use the real renderer and executor without opening a window: `for d in tests/*/; do odin test "$d" -strict-style -vet; done`.

## Credits

- [Raylib](https://www.raylib.com/) by Ramon Santamaria (@raysan5)
- Utah Teapot (1976 version) by Jim Blinn (University of Utah)
- Skybox ([kloofendal_48d_partly_cloudy_puresky](https://polyhaven.com/a/kloofendal_48d_partly_cloudy_puresky)) by Poly Haven
- Water textures `assets/water.png` and `assets/water_normal.png` by the uncredited ChatGPT dataset authors
- [orui](source/orui/LICENSE) by andzdroid
- [raylib-gizmo](https://github.com/cloudofoz/raylib-gizmo) by claudio z. (@cloudofoz)
- [Hot Reload game template](https://github.com/karl-zylinski/odin-raylib-hot-reload-game-template) by Karl Zylinski

## License

This project is free software. See LICENSE for details.
