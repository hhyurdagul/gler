#!/usr/bin/env bash
# Builds a Gler app for iPhones and iPads, on a Mac: tools/ios.sh APP_DIR [options]
#
#   --out DIR        the .app (build/ios/<name>.app)
#   --id ID          the bundle identifier (org.gler.<name>)
#   --name NAME      what the home screen shows (<name>, the directory's)
#   --icon PNG       its icon
#   --version V      the version people see (1.0), and
#   --code N         the build's number (1)
#   --device         for a device, not the simulator. It needs
#   --sign IDENTITY  the signing identity (security find-identity -v -p codesigning)
#   --profile FILE   and the provisioning profile that goes with it
#   --debug          not optimized, with stylesheet hot reload's code and symbols; in the
#                    simulator it answers ctl (launch it with --control PATH)
#   -- FLAGS...      more flags for `odin build` (-collection:kit=../kit)
#
# Needs Xcode, Odin prepared by tools/setup_odin.sh (ODIN_ROOT), and what it
# downloads itself into build/ios: SDL's and wgpu-native's iOS libraries.
set -euo pipefail

usage() { sed -n '2,/^set /{s/^# \{0,1\}//;/^set /d;p;}' "$0"; exit "${1:-0}"; }
die() { echo "ios.sh: $*" >&2; exit 1; }

[ $# -gt 0 ] || usage 2
app='' out='' id='' name='' icon='' version=1.0 code=1 device='' sign=- profile='' debug=''
more=()
while [ $# -gt 0 ]; do
	case $1 in
	--out) out=$2; shift ;;
	--id) id=$2; shift ;;
	--name) name=$2; shift ;;
	--icon) icon=$2; shift ;;
	--version) version=$2; shift ;;
	--code) code=$2; shift ;;
	--device) device=1 ;;
	--sign) sign=$2; shift ;;
	--profile) profile=$2; shift ;;
	--debug) debug=1 ;;
	-h | --help) usage ;;
	--) shift; more=("$@"); break ;;
	-*) die "unknown option $1 (--help lists them)" ;;
	*) [ -z "$app" ] || die "one app at a time: $app, $1"; app=$1 ;;
	esac
	shift
done
[ -d "$app" ] || die "no such directory: $app"
[ -z "$device" ] || { [ -n "$profile" ] && [ "$sign" != - ]; } || die "a device takes only signed apps: --sign and --profile"
base=$(basename "$(cd "$app" && pwd)")
name=${name:-$base}
id=${id:-org.gler.$(printf %s "$base" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')}
work=${BUILD:-build}/ios
mkdir -p "$work"
work=$(cd "$work" && pwd)
out=${out:-$work/$base.app}
odin_root=${ODIN_ROOT:-$(odin root)}
odin_root=${odin_root%/}
MIN=17.4 SDL=3.4.20 WGPU=29.0.1.1
sdl_sum=36b7e4cefcf7d55d227b3df5e686f8f33ab34193173a976445d1b57c80009e44 # the downloads' SHA-256: new with each version
if [ -n "$device" ]; then
	sdk=iphoneos subtarget=iphone triple=arm64-apple-ios$MIN slice=ios-arm64 wgpu=wgpu-ios-aarch64-release platform=iPhoneOS
	wgpu_sum=e36c9913b9e5095a530fa9121c50b16a4e3dd020e1eebf601f2f47ce24d56941
else
	sdk=iphonesimulator subtarget=iphonesimulator triple=arm64-apple-ios$MIN-simulator slice=ios-arm64_x86_64-simulator wgpu=wgpu-ios-aarch64-simulator-release platform=iPhoneSimulator
	wgpu_sum=750e706765bef3744313745194774d095c916fc21d2a0e7d4d7b0bc4d0c92789
fi

# What several of these scripts need is made by one at a time, and is there whole
# or not at all: SDL and wgpu-native by the names of their versions, the root by its stamp.
lock=$work/lock
until mkdir "$lock" 2>/dev/null; do
	[ -z "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ] || die "$lock is left from a script that was stopped: remove it"
	sleep 1
done
trap 'rmdir "$lock" 2>/dev/null || true' EXIT
fetch() { # FILE URL SHA256
	curl -fsSL -o "$work/$1" "$2"
	sum=$(shasum -a 256 "$work/$1" | cut -d' ' -f1)
	[ "$sum" = "$3" ] || die "$1: sha256 $sum, expected $3"
}
frameworks=$work/SDL3-$SDL.xcframework
if [ ! -d "$frameworks" ]; then
	fetch sdl.dmg "https://github.com/libsdl-org/SDL/releases/download/release-$SDL/SDL3-$SDL.dmg" $sdl_sum
	mount=$(mktemp -d)
	hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$work/sdl.dmg"
	rm -rf "$work/sdl.new"
	cp -R "$mount/SDL3.xcframework" "$work/sdl.new"
	hdiutil detach -quiet "$mount"
	mv "$work/sdl.new" "$frameworks"
	rm "$work/sdl.dmg"
fi
framework=$frameworks/$slice/SDL3.framework
[ -d "$framework" ] || die "no $slice in SDL's xcframework"
wgpu_dir=$work/$wgpu-$WGPU
if [ ! -d "$wgpu_dir" ]; then
	fetch wgpu.zip "https://github.com/gfx-rs/wgpu-native/releases/download/v$WGPU/$wgpu.zip" $wgpu_sum
	rm -rf "$work/wgpu.new"
	mkdir "$work/wgpu.new"
	unzip -q "$work/wgpu.zip" -d "$work/wgpu.new"
	mv "$work/wgpu.new" "$wgpu_dir"
	rm "$work/wgpu.zip"
fi

# An Odin root for iOS: links into the real one, with the C libraries its vendor
# packages link built for iOS, and wgpu-native's own build in the Mac's place.
root=$work/odin-root-$sdk
stamp="$(cksum <"$0") $(odin version) $odin_root $WGPU $(xcrun --sdk $sdk --show-sdk-version) $(cksum "$odin_root/vendor/kb_text_shape/src/kb_text_shape.h" "$odin_root/vendor/stb/src/stb_truetype.h" | cut -d' ' -f1,2 | tr '\n' ' ')"
if [ "$(cat "$root/stamp" 2>/dev/null)" != "$stamp" ]; then
	rm -rf "$root"
	lib=vendor/wgpu/lib/wgpu-macos-aarch64-release/lib
	mkdir -p "$root/$lib" "$root/vendor/stb/lib/darwin" "$root/vendor/kb_text_shape/lib/darwin" "$root/vendor/miniaudio/lib/darwin"
	# iOS has the library System, not the framework of that name some files ask
	# for, nor the private one stack traces take symbols from: none there.
	mkdir -p "$root/core/debug/trace" "$root/core/thread" "$root/core/sys/posix"
	for f in thread/thread_name_darwin sys/posix/spawn; do
		sed 's/"system:System.framework"/"system:System"/' "$odin_root/core/$f.odin" >"$root/core/$f.odin"
	done
	# SDL's framework as a file: a Mac's own SDL (Homebrew's) would be found before it.
	mkdir -p "$root/vendor/sdl3"
	ln -s "$framework/SDL3" "$root/vendor/sdl3/libSDL3.dylib"
	sed 's/"system:SDL3"/"libSDL3.dylib"/' "$odin_root/vendor/sdl3/sdl3__foreign.odin" >"$root/vendor/sdl3/sdl3__foreign.odin"
	sed '/^#+build/d' "$odin_root/core/debug/trace/trace_other.odin" >"$root/core/debug/trace/trace_darwin.odin"
	for d in . core core/debug core/debug/trace core/thread core/sys core/sys/posix vendor vendor/sdl3 vendor/wgpu vendor/stb vendor/kb_text_shape vendor/miniaudio; do
		for f in "$odin_root/$d"/*; do [ -e "$root/$d/${f##*/}" ] || ln -s "$f" "$root/$d/"; done
	done
	cp "$wgpu_dir/lib/libwgpu_native.a" "$root/$lib/"
	build() { # SOURCE.c LIB.a
		xcrun -sdk $sdk clang -target $triple -O2 -w -c "$1" -o "$root/c.o"
		xcrun -sdk $sdk ar rcs "$2" "$root/c.o"
	}
	for f in truetype rect_pack image; do build "$odin_root/vendor/stb/src/stb_$f.c" "$root/vendor/stb/lib/darwin/stb_$f.a"; done
	build "$odin_root/vendor/kb_text_shape/src/kb_text_shape.c" "$root/vendor/kb_text_shape/lib/darwin/kb_text_shape.a"
	# (Its device code is Objective-C on iOS.)
	xcrun -sdk $sdk clang -target $triple -x objective-c -O2 -w -c "$odin_root/vendor/miniaudio/src/miniaudio.c" -o "$root/c.o"
	xcrun -sdk $sdk ar rcs "$root/vendor/miniaudio/lib/darwin/miniaudio.a" "$root/c.o"
	echo "$stamp" >"$root/stamp"
fi
trap - EXIT # (from here on the lock is another script's)
rmdir "$lock"

rm -rf "$out"
mkdir -p "$out/Frameworks"
flags=(-o:speed -define:GLER_HOT_RELOAD=false)
[ -z "$debug" ] || flags=(-debug)
ODIN_ROOT=$root/ odin build "$app" -target:darwin_arm64 -subtarget:$subtarget -minimum-os-version:$MIN -out:"$out/$base" "${flags[@]}" "${more[@]+"${more[@]}"}" \
	-extra-linker-flags:"-Wl,-dead_strip -Wl,-u,_gler_start -Wl,-rpath,@executable_path/Frameworks -framework UIKit -framework AVFoundation -framework AudioToolbox"
rm -rf "$out/$base.dSYM"
# It begins at gler_start, which starts UIKit (gler/ios.odin), not at `main`
# as the compiler links it: LC_MAIN's entryoff, from the start of __TEXT.
start=$(xcrun nm "$out/$base" | awk '$3 == "_gler_start" { print $1 }')
[ -n "$start" ] || die "no gler_start in $base"
python3 - "$out/$base" "$start" <<'EOF'
import struct, sys
with open(sys.argv[1], 'r+b') as f:
    data = f.read()
    text, at = 0, 32
    for _ in range(struct.unpack_from('<I', data, 16)[0]):
        command, size = struct.unpack_from('<II', data, at)
        if command == 0x19 and data[at + 8:at + 24].rstrip(b'\0') == b'__TEXT':  # LC_SEGMENT_64
            text = struct.unpack_from('<Q', data, at + 24)[0]
        if command == 0x80000028:  # LC_MAIN
            f.seek(at + 8)
            f.write(struct.pack('<Q', int(sys.argv[2], 16) - text))
            break
        at += size
    else:
        sys.exit('ios.sh: no LC_MAIN')
EOF
[ -n "$debug" ] || xcrun strip -x "$out/$base"
cp -R "$framework" "$out/Frameworks/"
rm -rf "$out/Frameworks/SDL3.framework/Headers"

plist=$out/Info.plist
/usr/libexec/PlistBuddy -c "Clear dict" "$plist" >/dev/null
add() { /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$plist"; }
add CFBundleExecutable string "$base"
add CFBundleIdentifier string "$id"
add CFBundleName string "$name"
add CFBundleDisplayName string "$name"
add CFBundlePackageType string APPL
add CFBundleShortVersionString string "$version"
add CFBundleVersion string "$code"
add CFBundleSupportedPlatforms array ''
add CFBundleSupportedPlatforms:0 string $platform
add LSRequiresIPhoneOS bool true
add MinimumOSVersion string $MIN
add UIApplicationSupportsIndirectInputEvents bool true # (a mouse, on an iPad)
add CADisableMinimumFrameDurationOnPhone bool true # (or an iPhone draws no more than 60 frames a second)
add UILaunchScreen dict ''
add UIDeviceFamily array ''
add UIDeviceFamily:0 integer 1
add UIDeviceFamily:1 integer 2
add UISupportedInterfaceOrientations array ''
n=0
for o in Portrait PortraitUpsideDown LandscapeLeft LandscapeRight; do
	add UISupportedInterfaceOrientations:$n string UIInterfaceOrientation$o
	n=$((n + 1))
done
if [ -n "$icon" ]; then
	sips -z 180 180 "$icon" --out "$out/Icon60x60@3x.png" >/dev/null
	sips -z 120 120 "$icon" --out "$out/Icon60x60@2x.png" >/dev/null
	add CFBundleIcons dict ''
	add CFBundleIcons:CFBundlePrimaryIcon dict ''
	add CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconFiles array ''
	add CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconFiles:0 string Icon60x60
fi

codesign --force --sign "$sign" "$out/Frameworks/SDL3.framework" 2>/dev/null
if [ -n "$device" ]; then
	cp "$profile" "$out/embedded.mobileprovision"
	security cms -D -i "$profile" >"$work/profile.plist"
	/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$work/profile.plist" >"$work/entitlements.plist"
	codesign --force --sign "$sign" --entitlements "$work/entitlements.plist" "$out"
else
	codesign --force --sign - "$out" 2>/dev/null
fi
echo "$out ($(du -sk "$out" | cut -f1) KiB)"
