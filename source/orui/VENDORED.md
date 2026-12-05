# vendored orui

this directory is a vendored copy of the orui immediate mode ui library.

- upstream: https://github.com/andzdroid/orui
- pinned commit: bf7a2cbcdfe9139a5f1bf6560570fa392e46bd73
- the files here are the upstream `src/*.odin` files, copied without source edits.
- the license in `LICENSE` is the upstream mit license.

the game package imports this package with the relative path `./orui`.
that keeps the required build command working without a package collection flag.
upstream requires odin 2026-03 or newer.
