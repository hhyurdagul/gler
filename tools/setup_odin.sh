#!/usr/bin/env bash
# Puts the Odin tree Gler builds with into DIR, without Nix, for Linux (x86_64,
# arm64), macOS (arm64) and Windows (x86_64, in Git Bash):
# `tools/setup_odin.sh DIR`. (Linux also needs a C compiler, cmake, clang to
# link, and the display's headers: AGENTS.md, "Building without Nix".) The Odin
# release, wgpu-native's library where vendor:wgpu looks for it, and
# kb_text_shape and stb_truetype built again with nix/*.patch, as flake.nix
# does; on Linux SDL3 too, as a static library in DIR/lib. Then build with
# ODIN_ROOT=DIR and DIR in PATH.
# The versions are flake.nix's: change them together.
set -euo pipefail

ODIN=dev-2026-12
WGPU=29.0.1.1
SDL=3.4.20 # Linux; elsewhere Odin brings it or Homebrew does
sdl_sum=f3bb06f55bed9557227a700af2ea62e49497ebdf58037732a731a5fb3ef8581f

[ $# -eq 1 ] || { echo "usage: tools/setup_odin.sh DIR" >&2; exit 2; }
repo=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
root=$(cd "$1" && pwd)

case $(uname -s)-$(uname -m) in
Darwin-arm64)
	odin=odin-macos-arm64-$ODIN.tar.gz
	odin_sum=bb143e9cfcab34212fe431d40d8b728d75e6d1fd6491d7c0fa91cf97e07ec1fe
	wgpu=wgpu-macos-aarch64-release
	wgpu_sum=a5797a37b1adf720bcd5dcffb291edbbd5b7b14be0a3874c28e6393a655a7a3e ;;
MINGW64*-x86_64)
	odin=odin-windows-amd64-$ODIN.zip
	odin_sum=d2eb99e47200927217e45a7be8de807178bf635111ff43041795290fa2ddaea8
	wgpu=wgpu-windows-x86_64-msvc-release
	wgpu_sum=7e67d7445c42aeb85e30f88930fd8d7d83ee769e3390aeb1ada75ebf3cf78132 ;;
Linux-x86_64)
	odin=odin-linux-amd64-$ODIN.tar.gz
	odin_sum=ba6a84b22abf05827792352b859a573ddca5c25c7fd1743ca9194609b11fec01
	wgpu=wgpu-linux-x86_64-release
	wgpu_sum=95a4d90c071005a98d03eab348beaa6b07e16eb00d1dcdb9f8348f75eb97ec5a ;;
Linux-aarch64)
	odin=odin-linux-arm64-$ODIN.tar.gz
	odin_sum=5355be842234b095c9ba3389f41f269aa8f207046b0027de263fec18f106d935
	wgpu=wgpu-linux-aarch64-release
	wgpu_sum=015fcdf1dbae82e614a783cc38017e5399ae0927a889fe9b69c9b664bc61b47a ;;
*)
	echo "tools/setup_odin.sh: Linux (x86_64, arm64), macOS (arm64) and Windows (x86_64) only" >&2
	exit 2 ;;
esac

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# fetch URL FILE SHA256
fetch() {
	curl -fsSL --retry 3 -o "$tmp/$2" "$1"
	local sum
	sum=$( (sha256sum "$tmp/$2" 2>/dev/null || shasum -a 256 "$tmp/$2") | cut -d' ' -f1)
	[ "$sum" = "$3" ] || { echo "$2: sha256 $sum, expected $3" >&2; exit 1; }
}

# unpack ARCHIVE DIR: bsdtar, which macOS and Windows have, reads .zip too.
unpack() {
	case $(uname -s) in
	Darwin) tar -xf "$1" -C "$2" ;;
	Linux) case $1 in *.zip) unzip -q "$1" -d "$2" ;; *) tar -xf "$1" -C "$2" ;; esac ;;
	*) "$(cygpath -u "$SYSTEMROOT")/System32/tar.exe" -xf "$(cygpath -w "$1")" -C "$(cygpath -w "$2")" ;;
	esac
}

fetch "https://github.com/odin-lang/Odin/releases/download/$ODIN/$odin" "$odin" "$odin_sum"
mkdir "$tmp/odin"
unpack "$tmp/$odin" "$tmp/odin"
# The archives nest differently: the root is where core/ is.
core=$(find "$tmp/odin" -maxdepth 3 -type d -name core | head -n 1)
[ -n "$core" ] || { echo "$odin: no core/ inside" >&2; exit 1; }
cp -R "$(dirname "$core")/." "$root/"

fetch "https://github.com/gfx-rs/wgpu-native/releases/download/v$WGPU/$wgpu.zip" "$wgpu.zip" "$wgpu_sum"
mkdir -p "$root/vendor/wgpu/lib/$wgpu"
unpack "$tmp/$wgpu.zip" "$root/vendor/wgpu/lib/$wgpu"

# build DIR NAME: NAME.c in DIR/src into the library Odin links.
build() {
	cd "$root/vendor/$1/src"
	case $(uname -s) in
	Darwin)
		cc -O2 -fPIC -c "$2.c" -o "$2.o"
		rm -f "../lib/darwin/$2.a"
		ar rcs "../lib/darwin/$2.a" "$2.o"
		rm "$2.o" ;;
	Linux)
		mkdir -p ../lib
		cc -O2 -fPIC -c "$2.c" -o "$2.o"
		rm -f "../lib/$2.a"
		ar rcs "../lib/$2.a" "$2.o"
		rm "$2.o" ;;
	*)
		clang --target=x86_64-pc-windows-msvc -fms-runtime-lib=static -O2 -c "$2.c" -o "$2.obj"
		llvm-lib -nologo "$2.obj" "-out:../lib/$2.lib"
		rm "$2.obj" ;;
	esac
}

# apply DIR HEADER PATCH...
apply() {
	cd "$root/vendor/$1/src"
	tr -d '\r' <"$2" >"$2.lf" && mv "$2.lf" "$2"
	for p in "${@:3}"; do patch -p1 <"$repo/nix/$p"; done
}

apply kb_text_shape kb_text_shape.h kbts-uid-memo.patch kbts-config-script.patch kbts-start-direction.patch kbts-grapheme-zwj.patch kbts-fast-load.patch kbts-shape-faster.patch kbts-null-anchor.patch
build kb_text_shape kb_text_shape
apply stb stb_truetype.h stb-truetype-steep-edge.patch
build stb stb_truetype

# Linux: the vendored libraries Odin does not ship built, and SDL3, which few
# distributions have yet: static, with only what a window needs (as flake.nix).
if [ "$(uname -s)" = Linux ]; then
	for lib in stb_image stb_image_write stb_image_resize2 stb_rect_pack; do build stb $lib; done
	build miniaudio miniaudio
	fetch "https://github.com/libsdl-org/SDL/releases/download/release-$SDL/SDL3-$SDL.tar.gz" sdl.tar.gz "$sdl_sum"
	unpack "$tmp/sdl.tar.gz" "$tmp"
	cmake -S "$tmp/SDL3-$SDL" -B "$tmp/sdl" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$root" -DCMAKE_INSTALL_LIBDIR=lib \
		-DSDL_SHARED=OFF -DSDL_STATIC=ON -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF -DSDL_INSTALL_DOCS=OFF \
		-DSDL_AUDIO=OFF -DSDL_CAMERA=OFF -DSDL_GPU=OFF -DSDL_HAPTIC=OFF -DSDL_HIDAPI=OFF -DSDL_JOYSTICK=OFF -DSDL_POWER=OFF -DSDL_RENDER=OFF -DSDL_SENSOR=OFF \
		-DSDL_OPENGL=OFF -DSDL_OPENGLES=OFF -DSDL_VULKAN=OFF -DSDL_KMSDRM=OFF -DSDL_LIBUDEV=OFF -DSDL_TRAY=OFF >/dev/null
	cmake --build "$tmp/sdl" -j "$(nproc)" >/dev/null
	cmake --install "$tmp/sdl" >/dev/null
fi
