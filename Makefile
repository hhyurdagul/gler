ODIN  ?= odin
# Odin's root (core, vendor): the Nix shell exports it; otherwise ask Odin.
# Always with one trailing slash, whichever way it was given.
ODIN_ROOT ?= $(shell $(ODIN) root)
ODIN_ROOT := $(patsubst %/,%,$(ODIN_ROOT))/
VET   := -vet -strict-style -vet-nil-deref -vet-uninitialized
BUILD := build
# Set by the Nix dev shell: lets built apps find SDL3 and Vulkan without it.
comma := ,
RPATH_LD := $(if $(GLER_RPATH),-Wl$(comma)-rpath$(comma)$(GLER_RPATH))
# Without Nix, on Linux: the static SDL3 tools/setup_odin.sh built.
RPATH_LD += $(if $(wildcard $(ODIN_ROOT)lib/libSDL3.a),-L$(ODIN_ROOT)lib)
RPATH_LD := $(strip $(RPATH_LD))
# And: its wgpu-native takes SPIR-V as it is, so apps leave the shader's text out.
SPIRV := $(if $(GLER_WGPU_SPIRV),-define:GLER_WGPU_SPIRV=true)
RPATH := $(if $(RPATH_LD),-extra-linker-flags:"$(RPATH_LD)") $(SPIRV)
# `make release OPT=size`: about 0.7 MB smaller, 5 to 10% more CPU time.
OPT ?= speed
# Release apps: the linker drops sections nothing references and strips
# symbols and debug info (an assertion still prints its message and place).
# Apple's linker says it as -dead_strip, -S (no debug info) and -x (no local
# symbols); GNU ld and lld as --gc-sections and --strip-all. There they also
# lose the unwinding tables (tools/release.ld, 0.3 MB) and pack the addresses
# the loader fixes up at start (0.5 MB), which takes glibc 2.36 or newer to
# run: `make release RELR=0` for apps that go to older systems.
RELR ?= 1
ifeq ($(OS),Windows_NT)
# In Git Bash, with DIR from tools/setup_odin.sh as ODIN_ROOT. Apps end in
# .exe and find SDL3.dll beside them.
SHELL := bash
EXE := .exe
SDL_DLL := SDL3.dll
.DEFAULT_GOAL := all
$(BUILD)/SDL3.dll $(BUILD)/release/SDL3.dll:
	@mkdir -p $(@D)
	cp "$(ODIN_ROOT)vendor/sdl3/SDL3.dll" $@
RELEASE_LINK := -extra-linker-flags:"/OPT:REF /OPT:ICF" -resource:tools/windows.rc
else ifeq ($(shell uname -s),Darwin)
RELEASE_LINK := -extra-linker-flags:"-Wl$(comma)-dead_strip -Wl$(comma)-S -Wl$(comma)-x $(RPATH_LD)"
else
RELEASE_LINK := -extra-linker-flags:"-Wl$(comma)--gc-sections -Wl$(comma)--strip-all -Wl$(comma)--no-eh-frame-hdr -Wl$(comma)-T$(comma)$(CURDIR)/tools/release.ld $(if $(filter 1,$(RELR)),-Wl$(comma)-z$(comma)pack-relative-relocs )$(RPATH_LD)"
endif

.PHONY: android android-smoke ios ios-smoke all check check-darwin check-android test fuzz fuzz-asan fuzz-repro counter todo widgets music cube release smoke bench bench-app budget budget-update web web-files web-parts web-smoke flags-debug flags-release flags-web flags-wasm-opt shaders clean

APPS := counter todo widgets music cube

# What an app is built from: all of Gler, the app's own directory (of `call`'s
# second argument) and the flags, whose file changes when they do. (Odin builds
# whole programs, so there is nothing finer to say.)
# (With the directories, whose time changes when a file is added, removed or
# renamed; and the sums of what Odin's root has patched, which can stay in place.)
.DEFAULT_GOAL := all
GLER_FILES := $(shell find gler assets) Makefile tools/release.ld tools/windows.rc
FLAGS_FILE := $(BUILD)/flags
app_files = $(GLER_FILES) $(shell find $(1)) $(FLAGS_FILE)
PATCHED := $(shell cksum "$(ODIN_ROOT)vendor/kb_text_shape/src/kb_text_shape.h" "$(ODIN_ROOT)vendor/stb/src/stb_truetype.h" 2>/dev/null | cut -d' ' -f1,2)
ALL_FLAGS = $(ODIN_ROOT) $(PATCHED) $(VET) $(RPATH) $(OPT) $(RELEASE_LINK) $(WASM_FLAGS)
$(FLAGS_FILE): FORCE
	@mkdir -p $(BUILD)
	@printf '%s\n' '$(subst ','\'',$(ALL_FLAGS))' | cmp -s - $@ || printf '%s\n' '$(subst ','\'',$(ALL_FLAGS))' >$@

all: check test

check: check-darwin check-android
	@! grep -rnE 'slice\.(sort|stable_sort|reverse_sort)' gler --include='*.odin' || { echo 'gler/: sort with sort_by or sort_by_ctx (gler/sort.odin), not core:slice: each element type would add its own sort, ~40 KB'; exit 1; }
	$(ODIN) check gler -no-entry-point $(VET) -vet-atomic-access
	$(ODIN) check gler -no-entry-point $(VET) -target:js_wasm32
	$(ODIN) check gler -no-entry-point $(VET) -target:windows_amd64
	$(ODIN) check gler/hyphen -no-entry-point $(VET) -target:js_wasm32
	$(ODIN) check gler/words -no-entry-point $(VET) -target:js_wasm32
	for f in $(notdir $(wildcard gler/formats/*)); do for t in "" -target:js_wasm32 -target:windows_amd64; do $(ODIN) check gler/formats/$$f -no-entry-point $(VET) $$t || exit 1; done; done
	$(ODIN) check examples/counter $(VET)
	$(ODIN) check examples/counter $(VET) -define:GLER_TOOLING=false
	$(ODIN) check gler -no-entry-point $(VET) -define:GLER_BOLD_FONTS=false
	$(ODIN) check gler -no-entry-point $(VET) -target:js_wasm32 -define:GLER_TOOLING=false
	$(ODIN) check examples/todo $(VET)
	$(ODIN) check examples/widgets $(VET)
	$(ODIN) check examples/music $(VET)
	$(ODIN) check examples/music $(VET) -target:js_wasm32
	$(ODIN) check examples/cube $(VET)
	$(ODIN) check examples/cube $(VET) -target:js_wasm32
	$(ODIN) check examples/counter $(VET) -target:js_wasm32
	$(ODIN) check examples/todo $(VET) -target:js_wasm32
	$(ODIN) check examples/widgets $(VET) -target:js_wasm32
	$(ODIN) check tests -no-entry-point $(VET)
	$(ODIN) check tests -no-entry-point $(VET) -target:windows_amd64
	$(ODIN) check tests/fuzz -no-entry-point $(VET)
	$(ODIN) check tools/scale $(VET)
	$(ODIN) check tools/doc $(VET)

# The core, the examples and the tests type-checked for macOS (darwin_arm64)
# on any machine. vendor:wgpu stops the compiler when wgpu-native's library
# for the target is missing from Odin's vendor/wgpu/lib, though a check links
# nothing: the check runs with an Odin root made of links into the real one,
# with an empty file standing in for the macOS library when it has none.
DARWIN_ROOT := $(abspath $(BUILD))/odin-root-darwin/
DARWIN_WGPU := $(DARWIN_ROOT)vendor/wgpu/lib/wgpu-macos-aarch64-release/lib/libwgpu_native.a
DARWIN_CHECK := ODIN_ROOT=$(DARWIN_ROOT) $(ODIN) check
check-darwin:
	@rm -rf $(DARWIN_ROOT)
	@mkdir -p $(DARWIN_ROOT)vendor/wgpu/lib
	@for dir in . vendor vendor/wgpu vendor/wgpu/lib; do \
		for f in $(abspath $(ODIN_ROOT))/$$dir/*; do \
			case $$dir/$${f##*/} in ./vendor|vendor/wgpu|vendor/wgpu/lib) ;; *) ln -s "$$f" $(DARWIN_ROOT)$$dir/ ;; esac; \
		done; \
	done
	@[ -e $(DARWIN_WGPU) ] || { mkdir -p $(dir $(DARWIN_WGPU)) && touch $(DARWIN_WGPU); }
	$(DARWIN_CHECK) gler -no-entry-point $(VET) -target:darwin_arm64
	$(DARWIN_CHECK) examples/counter $(VET) -target:darwin_arm64
	$(DARWIN_CHECK) examples/todo $(VET) -target:darwin_arm64
	$(DARWIN_CHECK) examples/widgets $(VET) -target:darwin_arm64
	$(DARWIN_CHECK) examples/music $(VET) -target:darwin_arm64
	$(DARWIN_CHECK) examples/cube $(VET) -target:darwin_arm64
	$(DARWIN_CHECK) tests -no-entry-point $(VET) -target:darwin_arm64
	for s in iphone iphonesimulator; do $(DARWIN_CHECK) gler -no-entry-point $(VET) -target:darwin_arm64 -subtarget:$$s && $(DARWIN_CHECK) examples/music $(VET) -target:darwin_arm64 -subtarget:$$s || exit 1; done

# The core and an example type-checked for Android, the same way: a check needs
# none of the NDK, only its directory to be named.
ANDROID_ROOT := $(abspath $(BUILD))/odin-root-android/
ANDROID_WGPU := $(ANDROID_ROOT)vendor/wgpu/lib/wgpu-linux-aarch64-release/lib/libwgpu_native.a
ANDROID_CHECK := ODIN_ANDROID_SDK=$(ANDROID_ROOT) ODIN_ANDROID_NDK=$(ANDROID_ROOT) ODIN_ROOT=$(ANDROID_ROOT) $(ODIN) check
check-android:
	@rm -rf $(ANDROID_ROOT)
	@mkdir -p $(ANDROID_ROOT)vendor/miniaudio/lib/android/arm64-v8a
	@for f in $(abspath $(ODIN_ROOT))/*; do [ $${f##*/} = vendor ] || ln -s "$$f" $(ANDROID_ROOT); done
	@for f in $(abspath $(ODIN_ROOT))/vendor/*; do case $${f##*/} in wgpu|miniaudio) ;; *) ln -s "$$f" $(ANDROID_ROOT)vendor/ ;; esac; done
	@for d in wgpu miniaudio; do mkdir -p $(ANDROID_ROOT)vendor/$$d; for f in $(abspath $(ODIN_ROOT))/vendor/$$d/*; do [ $${f##*/} = lib ] || ln -s "$$f" $(ANDROID_ROOT)vendor/$$d/; done; done
	@mkdir -p $(dir $(ANDROID_WGPU)) && touch $(ANDROID_WGPU) $(ANDROID_ROOT)vendor/miniaudio/lib/android/arm64-v8a/miniaudio.a
	$(ANDROID_CHECK) gler -no-entry-point $(VET) -target:linux_arm64 -subtarget:android
	$(ANDROID_CHECK) gler -no-entry-point $(VET) -target:linux_arm64 -subtarget:android -debug -define:GLER_WGPU_SPIRV=true
	$(ANDROID_CHECK) examples/music $(VET) -target:linux_arm64 -subtarget:android

# Leaks and bad frees fail a test; hot reload is compiled in (as in -debug
# apps) so its test runs. The GPU parity tests skip (with a warning in the
# log) when the machine has no GPU adapter; GLER_REQUIRE_GPU=1 makes that a
# failure: `GLER_REQUIRE_GPU=1 make test`.
TEST_FLAGS := $(VET) $(RPATH) -define:ODIN_TEST_FANCY=false -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:GLER_HOT_RELOAD=true $(if $(GLER_WGPU_REPORTS_LOSS),-define:GLER_WGPU_REPORTS_LOSS=true)

# (-debug on Windows: a crash prints its stack, tests/crash_windows_test.odin.)
test: # TEST_LOG=1: say which tests start and end (which one hangs)
	$(ODIN) test tests $(TEST_FLAGS) $(if $(EXE),-debug) $(if $(TEST_LOG),-define:ODIN_TEST_LOG_STATE_CHANGES=true) $(if $(TEST_THREADS),-define:ODIN_TEST_THREADS=$(TEST_THREADS))

# Random stylesheets and commands files against a UI with every widget, and
# mutated font, image and SVG files, 22 workers for FUZZ_SECONDS each
# (tests/fuzz). A crash leaves its input in FUZZ_DIR (build/fuzz/, which
# outlives the dev shell and its TMPDIR); replay it with
# `make fuzz-repro FUZZ_REPRO=FILE`.
FUZZ_SECONDS ?= 30
FUZZ_SEED    ?= 1
FUZZ_DIR     ?= $(CURDIR)/$(BUILD)/fuzz
fuzz:
	FUZZ_DIR=$(FUZZ_DIR) $(ODIN) test tests/fuzz $(TEST_FLAGS) -o:speed -define:FUZZ_SECONDS=$(FUZZ_SECONDS) -define:FUZZ_SEED=$(FUZZ_SEED)

# The same under AddressSanitizer: a write past a buffer (C code included)
# stops at the write, not at a heap check much later.
fuzz-asan:
	FUZZ_DIR=$(FUZZ_DIR) $(ODIN) test tests/fuzz $(VET) -define:ODIN_TEST_FANCY=false -define:GLER_HOT_RELOAD=true -sanitize:address -define:FUZZ_SECONDS=$(FUZZ_SECONDS) -define:FUZZ_SEED=$(FUZZ_SEED)

fuzz-repro:
	FUZZ_DIR=$(FUZZ_DIR) FUZZ_REPRO=$(FUZZ_REPRO) $(ODIN) test tests/fuzz $(TEST_FLAGS) -define:ODIN_TEST_NAMES=gler_fuzz.fuzz_repro

$(APPS): %: $(BUILD)/%$(EXE)

.SECONDEXPANSION:
$(APPS:%=$(BUILD)/%$(EXE)): $(BUILD)/%$(EXE): $$(call app_files,examples/$$*) $(SDL_DLL:%=$(BUILD)/%)
	$(ODIN) build examples/$* -out:$@ $(VET) -debug $(RPATH)

# Optimized apps without stylesheet hot reload (GLER_HOT_RELOAD defaults to
# ODIN_DEBUG, so it is off without -debug; stated here too), linked small
# (RELEASE_LINK): build/release/. One rule per app, so `make -j release`
# builds them side by side.
RELEASE_FLAGS := -o:$(OPT) -define:GLER_HOT_RELOAD=false $(SPIRV) $(RELEASE_LINK)
release: $(APPS:%=$(BUILD)/release/%$(EXE))

$(APPS:%=$(BUILD)/release/%$(EXE)): $(BUILD)/release/%$(EXE): $$(call app_files,examples/$$*) $(SDL_DLL:%=$(BUILD)/release/%)
	@mkdir -p $(BUILD)/release
	$(ODIN) build examples/$* -out:$@ $(VET) $(RELEASE_FLAGS)

# The examples for Android, for phones and tablets (arm64) and the emulator:
# build/android/<app>.apk (tools/android.sh; `nix develop .#android` has the SDK).
# ANDROID_FLAGS="--debug --install" for one to try and drive.
ANDROID_ABI ?= arm64-v8a,x86_64
android: $(APPS:%=android-%)
android-%: FORCE
	BUILD=$(BUILD) tools/android.sh examples/$* --abi $(ANDROID_ABI) $(ANDROID_FLAGS)

# Installs the debug packages on the device adb finds, or on an emulator it starts
# (`nix develop .#android-ci`), and tries them (tools/android_smoke.py).
android-smoke:
	python3 tools/phone_screen_test.py
	$(MAKE) android ANDROID_FLAGS=--debug
	python3 tools/android_smoke.py

# The examples for Apple's iOS simulator, on a Mac: build/ios/<app>.app
# (tools/ios.sh, which also builds for a device), and tried there.
ios: $(APPS:%=ios-%)
ios-%: FORCE
	BUILD=$(BUILD) tools/ios.sh examples/$* $(IOS_FLAGS)
ios-smoke:
	$(MAKE) ios IOS_FLAGS=--debug
	python3 tools/ios_smoke.py

# Runs each example's commands file without a window; PNGs and layout JSON land
# in screenshots/. Replies go to stdout (hidden here); failures to stderr.
smoke: counter todo widgets music cube
	$(BUILD)/counter run examples/counter/smoke.txt --out screenshots/counter >/dev/null
	$(BUILD)/todo run examples/todo/smoke.txt --out screenshots/todo >/dev/null
	$(BUILD)/widgets run examples/widgets/smoke.txt --out screenshots/widgets >/dev/null
	$(BUILD)/music run examples/music/smoke.txt --out screenshots/music >/dev/null
	$(BUILD)/cube run examples/cube/smoke.txt --out screenshots/cube >/dev/null

# Compiles gler/shaders/ui.wgsl to the SPIR-V apps on Linux carry; run it
# after a change to the shader (a build fails until then).
shaders:
	nix build .#shaders -o $(BUILD)/shaders
	cp --no-preserve=mode $(BUILD)/shaders/ui.spv $(BUILD)/shaders/ui.min.wgsl gler/shaders/
	cp --no-preserve=mode $(BUILD)/shaders/ui_spirv.odin gler/

# A report, not a gate: the music example, a large tree (tools/scale,
# about 10,000 nodes) and a long document (tools/doc), optimized as in `release`, run their bench files
# without a window, drawing each frame's CPU side as a window would (`perf
# frames on`); tools/bench.py prints the average µs per stage, the counters
# of each scenario and the run's peak memory. Times vary from run to run.
# `tools/bench.py APP FILE --runs N --compare OTHER_APP` compares two builds
# (alternating runs, the minimum of each time); `--json OUT` keeps a result
# to compare with later (`--compare OUT`).
bench: bench-app
	python3 tools/bench.py $(BUILD)/bench/music examples/music/bench.txt
	python3 tools/bench.py $(BUILD)/bench/scale tools/scale/bench.txt
	python3 tools/bench.py $(BUILD)/bench/doc tools/doc/bench.txt

bench-app: $(BUILD)/bench/music $(BUILD)/bench/scale $(BUILD)/bench/doc

$(BUILD)/bench/music: $$(call app_files,examples/music)
	@mkdir -p $(BUILD)/bench
	$(ODIN) build examples/music -out:$@ $(VET) -o:speed -define:GLER_HOT_RELOAD=false $(RPATH)

$(BUILD)/bench/scale $(BUILD)/bench/doc: $(BUILD)/bench/%: $$(call app_files,tools/$$*)
	@mkdir -p $(BUILD)/bench
	$(ODIN) build tools/$* -out:$@ $(VET) -o:speed -define:GLER_HOT_RELOAD=false $(RPATH)

# The gate: release and web sizes (raw, gzip, brotli), the bench counters and
# gauges, and the bench's peak memory, against tools/budgets.json
# (tools/budget.py; `--times` adds stage times, on a known machine only).
# `make budget-update` writes what was measured, with headroom, as the new
# budgets: review the diff. The builds run side by side (-j).
budget:
	python3 tools/budget_test.py
	bash tools/ci_step_test.sh
	$(MAKE) -j release web bench-app
	python3 tools/budget.py

budget-update:
	$(MAKE) -j release web bench-app
	python3 tools/budget.py --update

# The examples for the browser (WebGPU, else the CPU): build/web/index.html loads counter.wasm
# (?app=todo: todo.wasm, ?app=widgets: widgets.wasm, ?app=music: music.wasm;
# &gpu=off draws on the CPU).
# Serve the folder over HTTP, e.g.
# `python3 -m http.server -d build/web`. kb_text_shape is compiled to wasm32
# with clang, for size as the rest (-Oz: each module 34 KB smaller than with
# -O2, 6-8 KB with brotli); odin.js and wgpu.js come from Odin's root.
WEB := $(BUILD)/web
WASM_FLAGS := -target:js_wasm32 -o:size -extra-linker-flags:"--export-table --import-memory --initial-memory=16777216 --max-memory=1073741824"
# gler/shape_kbts_web.odin links this object by a fixed path (Odin's foreign
# import paths are literal), so it lives in build/web whatever BUILD is.
KBTS_WASM := build/web/kb_text_shape.wasm.o

web: web-files $(APPS:%=$(WEB)/%.wasm)

# Loads each web example in headless Chromium (SwiftShader's WebGPU, then
# the CPU) and drives it with window.gler.run and real pointer input
# (tools/web_smoke.py; Chromium is in the `ci` dev shell).
web-smoke: web
	python3 tools/web_smoke.py $(WEB)

web-files:
	@mkdir -p $(WEB)
	cp web/index.html web/gler.js $(WEB)/
	cp $(ODIN_ROOT)core/sys/wasm/js/odin.js $(ODIN_ROOT)vendor/wgpu/wgpu.js $(WEB)/
	chmod u+w $(WEB)/*.js

# Each app linked, then shrunk by wasm-opt (through a temporary file, so a
# failed run leaves no half-written module).
WASM_OPT := wasm-opt -Oz --strip-debug --strip-producers --strip-target-features
$(WEB)/%.wasm: $(KBTS_WASM) $$(call app_files,examples/$$*)
	@mkdir -p $(WEB)
	$(ODIN) build examples/$* -out:$@.big $(VET) $(WASM_FLAGS)
	$(WASM_OPT) $@.big -o $@.tmp
	mv $@.tmp $@
	rm -f $@.big

$(KBTS_WASM): web/kb_text_shape_wasm.c $(ODIN_ROOT)vendor/kb_text_shape/src/kb_text_shape.h $(FLAGS_FILE) # (a Nix store's file is always as old as any)
	@mkdir -p $(dir $@)
	clang --target=wasm32 -Oz -nostdlib -ffreestanding -I$(ODIN_ROOT)vendor/kb_text_shape/src -c $< -o $@

# How tools/build.sh builds an app of anybody's as the examples are: the flags of
# `odin build`, as the shell reads them.
flags-debug flags-release flags-web flags-wasm-opt:
	@printf '%s\n' '$(subst ','\'',$(FLAGS_$(@:flags-%=%)))'
FLAGS_debug = -debug $(RPATH)
FLAGS_release = $(RELEASE_FLAGS)
FLAGS_web = $(WASM_FLAGS)
FLAGS_wasm-opt = $(WASM_OPT)
# What it puts beside the app's module for the browser, in WEB.
web-parts: web-files $(KBTS_WASM)

clean:
	rm -rf $(BUILD) screenshots

FORCE:
