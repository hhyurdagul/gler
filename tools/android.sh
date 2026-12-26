#!/usr/bin/env bash
# Builds a Gler app for Android: tools/android.sh APP_DIR [options]
#
#   --out FILE       the .apk (build/android/<name>.apk)
#   --id ID          the application id (org.gler.<name>)
#   --name NAME      what the launcher shows (<name>, the directory's)
#   --icon PNG       the launcher's icon
#   --abi LIST       arm64-v8a (phones and tablets), x86_64 (emulators), or both with a comma
#   --version V      the version people see (1.0), and
#   --code N         the number the system compares (1)
#   --permission P   what the app may do: INTERNET, CAMERA, ... (again for each)
#   --manifest FILE  an AndroidManifest.xml of the app's own instead of the one below
#   --keystore FILE  signs with it (ANDROID_KEYSTORE_PASS: its password); without one,
#                    with a debug key made in build/android
#   --debug          not optimized, with stylesheet hot reload's code and symbols
#   --install        installs it on the device or emulator that is connected and starts it
#   -- FLAGS...      more flags for `odin build` (-collection:kit=../kit)
#
# `nix develop .#android` has what it needs; without Nix (docs/ANDROID.md): a JDK,
# zip, and in the environment ANDROID_HOME (the SDK, with build-tools, a platform
# and the NDK), GLER_ANDROID_SDL (SDL's Android package, unpacked) and
# GLER_ANDROID_WGPU (a directory with wgpu-android-<arch>-release/ in it).
set -euo pipefail

usage() { sed -n '2,/^set /{s/^# \{0,1\}//;/^set /d;p;}' "$0"; exit "${1:-0}"; }
die() { echo "android.sh: $*" >&2; exit 1; }

[ $# -gt 0 ] || usage 2
app='' out='' id='' name='' icon='' abis=arm64-v8a version=1.0 code=1 manifest='' permissions='' keystore='' debug='' install=''
more=()
while [ $# -gt 0 ]; do
	case $1 in
	--out) out=$2; shift ;;
	--id) id=$2; shift ;;
	--name) name=$2; shift ;;
	--icon) icon=$2; shift ;;
	--abi) abis=$2; shift ;;
	--version) version=$2; shift ;;
	--code) code=$2; shift ;;
	--permission) permissions+=" $2"; shift ;;
	--manifest) manifest=$2; shift ;;
	--keystore) keystore=$2; shift ;;
	--debug) debug=1 ;;
	--install) install=1 ;;
	-h | --help) usage ;;
	--) shift; more=("$@"); break ;;
	-*) die "unknown option $1 (--help lists them)" ;;
	*) [ -z "$app" ] || die "one app at a time: $app, $1"; app=$1 ;;
	esac
	shift
done
[ -d "$app" ] || die "no such directory: $app"
gler=$(cd "$(dirname "$0")/.." && pwd)
base=$(basename "$(cd "$app" && pwd)")
name=${name:-$base}
if [ -z "$id" ]; then
	id=$(tr 'A-Z' 'a-z' <<<"$base" | tr -cd 'a-z0-9_')
	[ -n "$id" ] || die "no id can be made of the name $base: say one with --id"
	case $id in [a-z]*) ;; *) id=app$id ;; esac # (each part begins with a letter)
	id=org.gler.$id
fi
work=${BUILD:-build}/android
mkdir -p "$work"
work=$(cd "$work" && pwd)
out=${out:-$work/$base.apk}

: "${ANDROID_HOME:?the Android SDK (nix develop .#android sets it)}" "${GLER_ANDROID_SDL:?SDL's Android package, unpacked}" "${GLER_ANDROID_WGPU:?wgpu-native's Android libraries}"
newest() { ls -d "$1"/* 2>/dev/null | sort -V | tail -1 || true; }
tools=$(newest "$ANDROID_HOME/build-tools")
platform=$(newest "$ANDROID_HOME/platforms")/android.jar
ndk=${ANDROID_NDK_HOME:-$(newest "$ANDROID_HOME/ndk")}
llvm=$(newest "$ndk/toolchains/llvm/prebuilt")/bin
[ -x "$tools/aapt2" ] || die "no build-tools in $ANDROID_HOME"
[ -f "$platform" ] || die "no platform in $ANDROID_HOME"
[ -d "$llvm" ] || die "no NDK in $ANDROID_HOME"
odin_root=${ODIN_ROOT:-$(odin root)}
odin_root=${odin_root%/}
MIN=29 # Android 10: the oldest Odin links for

dir=$work/$base
rm -rf "$dir"
mkdir -p "$dir/classes" "$dir/dex"

# An Odin root for one ABI, in $root: links into the real one, with the C
# libraries its vendor packages link built by the NDK (from the sources there,
# Gler's patches in them) and wgpu-native's own build. Kept until one of them
# changes; made aside and renamed, by one script at a time.
root_for() { # ABI ARCH
	root=$work/odin-root-$1
	local cc=$llvm/$2-linux-android$MIN-clang new=$root.new lock=$root.lock wgpu=$GLER_ANDROID_WGPU/wgpu-android-$2-release/lib/libwgpu_native.a stamp d f
	[ -f "$wgpu" ] || die "no $wgpu"
	stamp=$(odin version; echo "$odin_root $ndk"; cksum "$wgpu" "$odin_root/vendor/kb_text_shape/src/kb_text_shape.h" "$odin_root/vendor/stb/src/stb_truetype.h" 2>/dev/null || true)
	until mkdir "$lock" 2>/dev/null; do
		[ -z "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ] || die "$lock is left from a script that was stopped: remove it"
		sleep 1
	done
	trap 'rmdir "$root.lock" 2>/dev/null || true' EXIT
	if [ "$(cat "$root/stamp" 2>/dev/null)" != "$stamp" ]; then
		rm -rf "$root" "$new"
		local lib=vendor/wgpu/lib/wgpu-linux-$2-release/lib
		mkdir -p "$new/$lib" "$new/vendor/stb/lib" "$new/vendor/kb_text_shape/lib" "$new/vendor/miniaudio/lib/android/$1"
		for d in . vendor vendor/wgpu vendor/stb vendor/kb_text_shape vendor/miniaudio; do
			for f in "$odin_root/$d"/*; do
				[ -e "$new/$d/${f##*/}" ] || ln -s "$f" "$new/$d/"
			done
		done
		cp "$wgpu" "$new/$lib/"
		for f in truetype rect_pack image; do library "$cc" "$odin_root/vendor/stb/src/stb_$f.c" "$new/vendor/stb/lib/stb_$f.a"; done
		library "$cc" "$odin_root/vendor/kb_text_shape/src/kb_text_shape.c" "$new/vendor/kb_text_shape/lib/kb_text_shape.a"
		library "$cc" "$odin_root/vendor/miniaudio/src/miniaudio.c" "$new/vendor/miniaudio/lib/android/$1/miniaudio.a"
		echo "$stamp" >"$new/stamp"
		mv "$new" "$root"
	fi
	trap - EXIT # (from here on the lock is another script's)
	rmdir "$lock"
}
library() { # CC SOURCE.c LIB.a
	"$1" -O2 -fPIC -ffunction-sections -fdata-sections -w -c "$2" -o "$dir/c.o"
	rm -f "$3"
	"$llvm/llvm-ar" rcs "$3" "$dir/c.o"
}

export ODIN_ANDROID_SDK=$ANDROID_HOME ODIN_ANDROID_NDK=$ndk ODIN_ANDROID_NDK_TOOLCHAIN=${llvm%/bin}
flags=(-o:speed -define:GLER_HOT_RELOAD=false)
[ -z "$debug" ] || flags=(-debug)
[ -z "${GLER_WGPU_SPIRV:-}" ] || flags+=(-define:GLER_WGPU_SPIRV=true) # (as the Makefile)
for abi in ${abis//,/ }; do
	case $abi in
	arm64-v8a) arch=aarch64 target=linux_arm64 ;;
	x86_64) arch=x86_64 target=linux_amd64 ;;
	*) die "unknown ABI $abi: arm64-v8a or x86_64" ;;
	esac
	# SDL in the app's own library (flake.nix), or beside it, as its package has it.
	sdl=$GLER_ANDROID_SDL/static/$abi
	[ -f "$sdl/libSDL3.a" ] || sdl=$GLER_ANDROID_SDL/prefab/modules/SDL3-shared/libs/android.$abi
	[ -f "$sdl/libSDL3.a" ] || [ -f "$sdl/libSDL3.so" ] || die "no SDL for $abi in $GLER_ANDROID_SDL"
	lib=$dir/apk/lib/$abi
	mkdir -p "$lib"
	root_for "$abi" "$arch"
	# What the system calls by name is all the library shows; the rest that nothing
	# uses goes, equal procedures are one, and relocations are packed.
	echo '{ global: SDL_main; JNI_OnLoad; Java_*; local: *; };' >"$dir/exports"
	ODIN_ROOT=$root/ odin build "$app" -target:$target -subtarget:android -minimum-os-version:$MIN -build-mode:shared \
		-out:"$dir/libmain-$abi.so" "${flags[@]}" "${more[@]+"${more[@]}"}" -extra-linker-flags:"-L$sdl -Wl,--version-script=$dir/exports -Wl,--undefined-version -Wl,--gc-sections -Wl,--icf=all -Wl,--pack-dyn-relocs=android -Wl,-z,max-page-size=16384 -llog -landroid"
	"$llvm/llvm-strip" -o "$lib/libmain.so" "$dir/libmain-$abi.so"
	[ ! -f "$sdl/libSDL3.so" ] || "$llvm/llvm-strip" -o "$lib/libSDL3.so" "$sdl/libSDL3.so"
done

if [ -z "$manifest" ]; then
	manifest=$dir/AndroidManifest.xml
	xml() { sed 's/&/\&amp;/g;s/</\&lt;/g;s/"/\&quot;/g;s/^[?@]/\\&/' <<<"$1"; } # (? and @ begin a reference)
	asks=''
	for p in $permissions; do
		case $p in *.*) ;; *) p=android.permission.$p ;; esac
		asks+="  <uses-permission android:name=\"$p\"/>"$'\n'
	done
	cat >"$manifest" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$(xml "$id")" android:versionCode="$code" android:versionName="$(xml "$version")">
  <uses-sdk android:minSdkVersion="$MIN" android:targetSdkVersion="36"/>
$asks  <uses-feature android:name="android.hardware.touchscreen" android:required="false"/>
  <application android:label="$(xml "$name")"${icon:+ android:icon=\"@mipmap/icon\"} android:extractNativeLibs="false"${debug:+ android:debuggable=\"true\"} android:theme="@android:style/Theme.DeviceDefault.NoActionBar" android:enableOnBackInvokedCallback="false">
    <activity android:name="org.gler.GlerActivity" android:exported="true" android:launchMode="singleInstance" android:alwaysRetainTaskState="true" android:windowSoftInputMode="adjustResize" android:configChanges="layoutDirection|locale|grammaticalGender|fontScale|fontWeightAdjustment|orientation|uiMode|screenLayout|screenSize|smallestScreenSize|keyboard|keyboardHidden|navigation|density|touchscreen|colorMode|mcc|mnc">
      <intent-filter>
        <action android:name="android.intent.action.MAIN"/>
        <category android:name="android.intent.category.LAUNCHER"/>
      </intent-filter>
    </activity>
  </application>
</manifest>
EOF
fi
resources=()
if [ -n "$icon" ]; then
	mkdir -p "$dir/res/mipmap-xxxhdpi"
	cp "$icon" "$dir/res/mipmap-xxxhdpi/icon.png"
	"$tools/aapt2" compile --dir "$dir/res" -o "$dir/res.zip"
	resources=("$dir/res.zip")
fi
"$tools/aapt2" link --manifest "$manifest" -I "$platform" -o "$dir/app.apk" "${resources[@]+"${resources[@]}"}"

javac -Xlint:-options --release 11 -cp "$platform:$GLER_ANDROID_SDL/classes.jar" -d "$dir/classes" "$gler"/android/*.java
find "$dir/classes" -name '*.class' -print0 | xargs -0 "$tools/d8" --release --min-api $MIN --lib "$platform" --output "$dir/dex" "$GLER_ANDROID_SDL/classes.jar"
(cd "$dir/dex" && zip -q "$dir/app.apk" classes.dex)
# (Libraries stay uncompressed and page-aligned: the system maps them from the package.)
(cd "$dir/apk" && zip -q -0 -r "$dir/app.apk" lib)
"$tools/zipalign" -f -P 16 4 "$dir/app.apk" "$dir/aligned.apk"

pass=${ANDROID_KEYSTORE_PASS:-android}
if [ -z "$keystore" ]; then
	keystore=$work/debug.keystore
	# (Made aside, the first of several scripts' is it.)
	[ -f "$keystore" ] || {
		keytool -genkeypair -keystore "$dir/new.keystore" -storepass android -keypass android -alias debug -keyalg RSA -validity 10000 -dname CN=Debug 2>/dev/null
		ln "$dir/new.keystore" "$keystore" 2>/dev/null || [ -f "$keystore" ]
	}
	pass=android
fi
mkdir -p "$(dirname "$out")"
PASS=$pass "$tools/apksigner" sign --ks "$keystore" --ks-pass env:PASS --v4-signing-enabled false --out "$out" "$dir/aligned.apk"
echo "$out ($(($(wc -c <"$out") / 1024)) KiB)"

if [ -n "$install" ]; then
	adb=$ANDROID_HOME/platform-tools/adb
	"$adb" install -r "$out"
	"$adb" shell am start -n "$id/org.gler.GlerActivity"
fi
