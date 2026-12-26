# Third-party code and data

Gler itself is under the [Apache License 2.0](LICENSE). What it bundles or
links keeps its own license:

## Bundled in this repository

| What | Where | License |
|---|---|---|
| [Inter](https://github.com/rsms/inter) (Regular, SemiBold, Bold), the default font, embedded in every binary; a subset of Inter Regular (and its WOFF and WOFF2 conversions) is test data | `assets/fonts/`, `tests/data/formats/` | SIL Open Font License 1.1, [`assets/fonts/LICENSE-Inter.txt`](assets/fonts/LICENSE-Inter.txt) |
| US English hyphenation patterns (`hyph-en-us`) from the [hyph-utf8](https://www.hyphenation.org/tex) package, embedded for `hyphens: auto` | `assets/hyphen/` | Gerard D.C. Kuiken's permissive notice (copying and distribution permitted in any medium without royalty, provided the notice is preserved), [`assets/hyphen/LICENSE-hyph-en-us.txt`](assets/hyphen/LICENSE-hyph-en-us.txt) |
| German (reformed spelling, `hyph-de-1996`), French (`hyph-fr`) and Spanish (`hyph-es`) hyphenation patterns from hyph-utf8, unmodified, embedded only into apps that call `gler/hyphen`'s `german`, `french` or `spanish` | `assets/hyphen/` | MIT, [`LICENSE-hyph-de-1996.txt`](assets/hyphen/LICENSE-hyph-de-1996.txt), [`LICENSE-hyph-fr.txt`](assets/hyphen/LICENSE-hyph-fr.txt), [`LICENSE-hyph-es.txt`](assets/hyphen/LICENSE-hyph-es.txt) |
| Turkish hyphenation patterns (`hyph-tr`) from hyph-utf8, unmodified, embedded only into apps that call `gler/hyphen`'s `turkish` | `assets/hyphen/` | LaTeX Project Public License 1.0 or later (an unmodified copy; a modified one must be renamed), [`LICENSE-hyph-tr.txt`](assets/hyphen/LICENSE-hyph-tr.txt) |
| ICU's word lists of Thai, Lao, Khmer and Myanmar, embedded only into apps that call `gler/words`'s `thai`, `lao`, `khmer` or `myanmar` | `assets/words/` | Each its own notice: [`LICENSE-thai.txt`](assets/words/LICENSE-thai.txt), [`LICENSE-lao.txt`](assets/words/LICENSE-lao.txt), [`LICENSE-khmer.txt`](assets/words/LICENSE-khmer.txt), [`LICENSE-myanmar.txt`](assets/words/LICENSE-myanmar.txt) |
| The WebP lossy decoder of `gler/formats/webp` (`vp8.odin`, `vp8_tables.odin`): a port of libwebp's (1.6) VP8 decoding (its boolean decoder, coefficient parsing, prediction, transforms, loop filter, fancy upsampling and YUV to RGB conversion, so it decodes to libwebp's pixels) and VP8's probability tables (RFC 6386) as libwebp has them; only in apps that import `gler/formats/webp` | `gler/formats/webp/` | BSD-3-Clause, Copyright (c) 2010 Google Inc., [`gler/formats/webp/LICENSE-libwebp.txt`](gler/formats/webp/LICENSE-libwebp.txt) |
| Brotli's static dictionary (RFC 7932, appendix A; taken from google/brotli 1.2's `c/common/dictionary_inc.h`, CRC-32 0x5136cb04) and its word transforms (appendix B), embedded only into apps that import `gler/formats/woff2` | `assets/brotli/`, `gler/formats/woff2/brotli_tables.odin` | MIT, Copyright (c) 2009, 2010, 2013-2016 by the Brotli Authors, [`assets/brotli/LICENSE-brotli.txt`](assets/brotli/LICENSE-brotli.txt) |
| Excerpts of the Unicode Character Database's `BidiTest.txt` and `BidiCharacterTest.txt` (Unicode 16), test data only; the bidi class and bracket tables in `gler/bidi_tables.odin` are generated from its `DerivedBidiClass.txt` and `BidiBrackets.txt` | `tests/data/`, `gler/bidi_tables.odin` | Unicode License v3 ([terms of use](https://www.unicode.org/terms_of_use.html)) |

## Linked from Odin's `vendor:` tree (not copied here)

These come with the Odin distribution (`$(odin root)/vendor/`) and are linked
into the binaries; none of their code is in this repository. Each ships its
license next to its sources there. The Nix shell builds three of them from
source with small patches (`nix/*.patch`, `flake.nix`), so what those builds
link is modified: `kb_text_shape` (seven patches: a cache keyed once
a call, script of cached shapers, paragraph direction, emoji sequences, speed
twice, a crash on some marks), `stb_truetype` (one: no abort
on a steep glyph edge) and, on Linux, `wgpu-native` with its crates
`wgpu-hal` and `gpu-allocator` (smaller GPU memory blocks, a lost device
reported instead of aborting, SPIR-V taken as it is). `tools/setup_odin.sh` (without
Nix) patches the first two the same way and takes wgpu-native's release as it is.

| What | Used for | License |
|---|---|---|
| [kb_text_shape](https://github.com/JimmyLefevre/kb) (Jimmy Lefevre's `kb_text_shape.h`; `vendor:kb_text_shape`). Also compiled to wasm32 by `make web` (`web/kb_text_shape_wasm.c`) | Unicode text shaping, bidi, line breaking | zlib (`vendor/kb_text_shape/src/LICENSE`) |
| [stb_truetype](https://github.com/nothings/stb) (`vendor:stb/truetype`) | Glyph outlines and metrics | MIT or public domain (Unlicense), at your option |
| [miniaudio](https://miniaud.io) (`vendor:miniaudio`) | Audio output of `examples/music` only | public domain (Unlicense) or MIT-0, at your option |
| [wgpu-native](https://github.com/gfx-rs/wgpu-native) v29.0.1.1 (`vendor:wgpu`, linked statically; the flake builds it from source with patches on Linux, and downloads the release on macOS) | GPU rendering on the desktop (Vulkan, Metal) | MIT or Apache-2.0, at your option; it bundles [wgpu](https://github.com/gfx-rs/wgpu) and [naga](https://github.com/gfx-rs/wgpu/tree/trunk/naga) under the same terms |
| [SDL3](https://libsdl.org) (`vendor:sdl3`; linked statically on Linux, where the flake builds it from source without its audio, joystick, renderer and other parts Gler does not use; elsewhere the system's or Odin's library) | Window, input, clipboard, IME on the desktop | zlib |

The browser build uses the page's own WebGPU, `odin.js` and `wgpu.js` from
Odin's root (`core/sys/wasm/js/odin.js` and `vendor/wgpu/wgpu.js`, copied to
`build/web/`), under Odin's license (BSD-3-Clause, [odin-lang.org](https://odin-lang.org)).

Verify a license against the copy you actually build with: the versions pinned
by `flake.nix`/`flake.lock` and the Odin release in use decide the exact text.
