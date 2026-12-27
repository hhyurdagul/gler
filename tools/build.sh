#!/usr/bin/env bash
# Builds a Gler app: tools/build.sh APP_DIR [options]
#
#   (none)       to work on it: symbols, stylesheets reload when saved (build/<name>)
#   --release    to give away: optimized, small, stripped (build/release/<name>)
#   --web        for a browser: a folder to serve over HTTP (build/web/)
#   --out PATH   the program, or the folder for --web, elsewhere
#   -- FLAGS...  more flags for `odin build` (-collection:kit=../kit)
#
# The app says `import "gler:gler"`. Run it in Gler's dev shell:
# `nix develop ../Gler -c ../Gler/tools/build.sh app --release`; without Nix, with
# ODIN_ROOT and PATH set for what tools/setup_odin.sh made. (Phones: android.sh, ios.sh.)
set -euo pipefail

usage() { sed -n '2,/^set /{s/^# \{0,1\}//;/^set /d;p;}' "$0"; exit "${1:-0}"; }
die() { echo "build.sh: $*" >&2; exit 1; }

[ $# -gt 0 ] || usage 2
app='' out='' kind=debug
more=()
while [ $# -gt 0 ]; do
	case $1 in
	--release) kind=release ;;
	--web) kind=web ;;
	--out) out=${2:?--out takes a path}; shift ;;
	-h | --help) usage ;;
	--) shift; more=("$@"); break ;;
	-*) die "unknown option $1 (--help lists them)" ;;
	*) [ -z "$app" ] || die "one app at a time: $app, $1"; app=$1 ;;
	esac
	shift
done
[ -d "$app" ] || die "no such directory: $app"
gler=$(cd "$(dirname "$0")/.." && pwd)
name=$(basename "$(cd "$app" && pwd)")
odin=${ODIN:-odin}
of_gler() { make -s --no-print-directory -C "$gler" "$@"; } # its Makefile knows how the examples are built
build() { # OUT FLAGS (as the shell reads them)
	eval "local flags=($2)"
	"$odin" build "$app" -out:"$1" -collection:gler="$gler" "${flags[@]}" ${more[@]+"${more[@]}"}
}
flags=$(of_gler "flags-$kind")

if [ "$kind" = web ]; then
	case $name in *[!A-Za-z0-9._-]*) die "'$name' is part of a URL: name the directory with letters, digits, '.', '-' and '_'" ;; esac
	out=${out:-build/web}
	mkdir -p "$out"
	of_gler web-parts WEB="$(cd "$out" && pwd)"
	sed "s/^\([[:space:]]*const APPS = \)\[.*\];/\1[\"$name\"];/" "$gler/web/index.html" >"$out/index.html"
	build "$out/$name.wasm.big" "$flags"
	$(of_gler flags-wasm-opt) "$out/$name.wasm.big" -o "$out/$name.wasm.tmp"
	mv "$out/$name.wasm.tmp" "$out/$name.wasm"
	rm -f "$out/$name.wasm.big"
	echo "$out: python3 -m http.server -d $out"
	exit
fi
exe=''
case $(uname -s) in MINGW* | MSYS* | CYGWIN*) exe=.exe ;; esac
if [ -z "$out" ]; then
	out=build/$name$exe
	[ "$kind" = debug ] || out=build/$kind/$name$exe
fi
mkdir -p "$(dirname "$out")"
[ -z "$exe" ] || cp "${ODIN_ROOT:-$("$odin" root)}/vendor/sdl3/SDL3.dll" "$(dirname "$out")/"
build "$out" "$flags"
echo "$out"
