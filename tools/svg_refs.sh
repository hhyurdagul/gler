#!/usr/bin/env bash
# Makes the Chromium references of tests/svg_test.odin: each SVG of
# tests/data/svg drawn by headless Chromium as an <img> of the size given,
# on a transparent page at 1 device px per CSS px, into
# tests/data/svg/NAME-WxH.png. Run it in the ci shell (it has Chromium):
#
#	nix develop .#ci -c tools/svg_refs.sh
set -eu
dir=$(cd "$(dirname "$0")/../tests/data/svg" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The cases: name, width, height (svg_test.odin's CASES).
while read -r name w h; do
	cp "$dir/$name.svg" "$work/"
	page="$work/$name-${w}x$h.html"
	printf '<!doctype html><body style="margin:0"><img src="%s.svg" style="display:block;width:%spx;height:%spx">\n' "$name" "$w" "$h" >"$page"
	env -u LD_LIBRARY_PATH chromium --headless=new --disable-gpu --hide-scrollbars \
		--force-device-scale-factor=1 --default-background-color=00000000 \
		--window-size="$w,$h" --screenshot="$dir/$name-${w}x$h.png" "file://$page" >/dev/null 2>&1
	echo "$name-${w}x$h.png"
done <<'EOF'
feather 24 24
feather 48 32
material 24 24
material 64 64
settings 96 96
shapes 96 64
strokes 96 96
gradients 96 96
structure 96 96
EOF
