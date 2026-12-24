{
  description = "Skald: a retained-mode GUI framework for Odin";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # Odin's vendor:wgpu bindings are for this exact wgpu-native release and
      # look for it under vendor/wgpu/lib/<release name>/lib/.
      wgpuVersion = "29.0.1.1";
      wgpuReleaseNames = {
        x86_64-linux = "wgpu-linux-x86_64-release";
        aarch64-linux = "wgpu-linux-aarch64-release";
        x86_64-darwin = "wgpu-macos-x86_64-release";
        aarch64-darwin = "wgpu-macos-aarch64-release";
      };
      # macOS uses the prebuilt release (every backend and shader language).
      wgpuDarwinSha256 = {
        x86_64-darwin = "0lrdkzcsav2gqci3xf4536jrqvhy5jhpyylkid55yffqixf47q73";
        aarch64-darwin = "0bryma6xfiszaq1pvw5hiqlhd57wkia62sgv4r0njvg2i7qz2h86";
      };

      # Linux builds nixpkgs' wgpu-native (the same release) from source as a
      # static library with only what Skald uses: WGSL shaders in, the Vulkan
      # backend and the OpenGL ES fallback (gpu_start's last resort); no SPIR-V
      # or GLSL shader input, no other backends. One link-time optimized
      # codegen unit at opt-level "z", aborting on a panic without unwind
      # tables (a panic cannot unwind into Odin anyway): a release app is about
      # 4.5 MB smaller than with the prebuilt release, at the same frame cost.
      wgpuFromSource = pkgs:
        assert pkgs.lib.assertMsg (pkgs.wgpu-native.version == wgpuVersion)
          "nixpkgs' wgpu-native is ${pkgs.wgpu-native.version}; vendor:wgpu needs ${wgpuVersion}";
        pkgs.wgpu-native.overrideAttrs (old: {
          pname = "wgpu-native-skald";
          outputs = [ "out" ];
          # wgpu-native creates every device with wgpu's default memory hint,
          # Performance, whose Vulkan allocator takes memory in blocks
          # starting at 128 MiB. The C API has no field for the hint, so the
          # line is patched (and the build fails if a new release changes
          # it) to Manual: device memory blocks start at 256 KiB and double
          # with each block of a memory type, to 64 MiB (CPU-mappable memory,
          # all of it on an integrated GPU, at half: the hint's rule). The
          # allocator behind it, gpu-allocator, clamps block sizes to 4 MiB
          # and up (so does wgpu-hal in front of it): both are patched to
          # allow 256 KiB. Then a block cannot hold the upload of a frame
          # of a large tree (tools/scale, 10,000 nodes), and the allocator
          # gave such a request a block of its own and freed it after the
          # frame: a vkAllocateMemory and a free per frame (its encoding
          # stage 140 -> 225 us). Two more patches: a request larger than the block size
          # gets a general block of the next power of two, up to the maximum
          # (only above it a block of its own), and an empty block of up to
          # 2 MiB is kept instead of freed (as the last block of a memory
          # type always was). Measured on an Intel GPU (`memory.gpu_kib`):
          # 1920x34 windows of counter and music 57.6 -> 47.3 and 65.8 ->
          # 47.3 MiB, the 10,000-node tree's 65.8 -> 51.4, the others at
          # their usual size 63.9 -> 57.7; frame times unchanged. (MemoryUsage,
          # 8 MiB blocks with a 4 MiB first block for mappable memory, which
          # this replaced, took 4 MiB less than Performance for a window.)
          # A device lost when the queue is submitted, polled or a surface
          # texture asked for panics (aborting the app) in wgpu-native: those
          # report instead (nothing submitted: index 0; a poll: false; the
          # texture: Lost), and Skald starts the GPU again as it does for
          # every other loss (SKALD_WGPU_REPORTS_LOSS, gpu_wgpu.odin).
          # The GL backend leaves texture bindings to the shaders whenever the
          # driver has compute shaders, but naga writes them only for GLSL
          # 4.20 or ES 3.10 up: on an older GLSL with GL_ARB_compute_shader
          # (NVIDIA's and Mesa's software GL 3.3) every texture read texture
          # unit 0 and the frame came out white (gfx-rs/wgpu#11427). The shell
          # exports SKALD_WGPU_GL_BINDINGS=1 for it: the GL test needs it.
          postPatch = (old.postPatch or "") + ''
            substituteInPlace "$cargoDepsCopy"/source-registry-0/wgpu-hal-29.0.3/src/gles/adapter.rs \
              --replace-fail 'super::PrivateCapabilities::SHADER_BINDING_LAYOUT,' 'super::PrivateCapabilities::SHADER_BINDING_LAYOUT, (shading_language_version >= naga::back::glsl::Version::Desktop(420) || shading_language_version >= naga::back::glsl::Version::new_gles(310)) &&'
            substituteInPlace Cargo.toml \
              --replace-fail 'crate-type = ["cdylib", "staticlib"]' 'crate-type = ["staticlib"]'
            substituteInPlace src/conv.rs \
              --replace-fail 'memory_hints: Default::default(),' 'memory_hints: wgt::MemoryHints::Manual { suballocated_device_memory_block_size: 256 * 1024..64 * 1024 * 1024 },'
            substituteInPlace "$cargoDepsCopy"/source-registry-0/wgpu-hal-29.0.3/src/lib.rs \
              --replace-fail 'device_size.start.clamp(4 * MB, 256 * MB)' 'device_size.start.clamp(MB / 4, 256 * MB)' \
              --replace-fail 'device_size.end.clamp(4 * MB, 256 * MB)' 'device_size.end.clamp(MB / 4, 256 * MB)' \
              --replace-fail 'host_size.start.clamp(4 * MB, 256 * MB)' 'host_size.start.clamp(MB / 4, 256 * MB)' \
              --replace-fail 'host_size.end.clamp(4 * MB, 256 * MB)' 'host_size.end.clamp(MB / 4, 256 * MB)'
            substituteInPlace "$cargoDepsCopy"/source-registry-0/gpu-allocator-0.28.0/src/lib.rs \
              --replace-fail 'size.clamp(4 * MB, 256 * MB)' 'size.clamp(MB / 4, 256 * MB)' \
              --replace-fail 'if size % (4 * MB) == 0' 'if size % (MB / 4) == 0' \
              --replace-fail 'size / (4 * MB) + 1' 'size / (MB / 4) + 1' \
              --replace-fail 'val * 4 * MB' 'val * (MB / 4)'
            substituteInPlace "$cargoDepsCopy"/source-registry-0/gpu-allocator-0.28.0/src/vulkan/mod.rs \
              --replace-fail 'let memblock_size = allocation_sizes.get_memblock_size(is_host, self.active_general_blocks);' 'let memblock_size = allocation_sizes.get_memblock_size(is_host, self.active_general_blocks).max(desc.requirements.size.next_power_of_two()).min(if is_host { allocation_sizes.max_host_memblock_size } else { allocation_sizes.max_device_memblock_size });' \
              --replace-fail '|| self.active_general_blocks > 1;' '|| (self.active_general_blocks > 1 && mem_block.size > 2 * 1024 * 1024);'
            substituteInPlace src/lib.rs \
              --replace-fail 'handle_error_fatal(cause.1, "wgpuQueueSubmit");' 'let _ = cause;' \
              --replace-fail 'Err(cause) => handle_error_fatal(cause.1, "wgpuQueueSubmitForIndex"),' 'Err(_) => 0,' \
              --replace-fail 'handle_error_fatal(cause, "wgpuDevicePoll");' 'let _ = cause; return false;' \
              --replace-fail 'Err(cause) => handle_error_fatal(cause, "wgpuSurfaceGetCurrentTexture"),' 'Err(_) => { surface_texture.status = native::WGPUSurfaceGetCurrentTextureStatus_Lost; surface_texture.texture = std::ptr::null_mut(); }'
          '';
          cargoBuildNoDefaultFeatures = true;
          cargoBuildFeatures = [ "wgsl" "vulkan" "gles" ];
          env = old.env // {
            CARGO_PROFILE_RELEASE_LTO = "fat";
            CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "1";
            CARGO_PROFILE_RELEASE_OPT_LEVEL = "z";
            CARGO_PROFILE_RELEASE_PANIC = "abort";
            RUSTFLAGS = "-C force-unwind-tables=no";
          };
          doCheck = false; # the crate's tests would build it a second time
          postInstall = ""; # nixpkgs' deletes the static library
        });
    in
    {
      devShells = forAllSystems (pkgs:
        let
          system = pkgs.stdenv.hostPlatform.system;
          releaseName = wgpuReleaseNames.${system};
          wgpuNative =
            if pkgs.stdenv.hostPlatform.isLinux then wgpuFromSource pkgs
            else pkgs.fetchzip {
              url = "https://github.com/gfx-rs/wgpu-native/releases/download/v${wgpuVersion}/${releaseName}.zip";
              sha256 = wgpuDarwinSha256.${system};
              stripRoot = false;
            };
          # Odin's root (base/core/vendor) with the wgpu-native library added.
          # On Linux kb_text_shape is built again from its header with
          # nix/kbts-uid-memo.patch: each shaping call ran the whole shape
          # config placement only to get the cached config's key (a quarter
          # of a 10,000-node tree's startup instructions); the patch keeps
          # the last key. nix/kbts-config-script.patch makes its config cache
          # match a script and language, not only the lookups (a UID): a
          # face whose tables are the same for two scripts (Inter for Hebrew
          # and for digits) got the first one's shaper for both, and with it
          # its direction (digits after Hebrew came out right to left).
          # nix/kbts-start-direction.patch: the break at the start of text
          # that was to force the first direction break was dropped, so text
          # whose direction is the paragraph's got none and its run took the
          # shaper's default (left to right but for Arabic and Hebrew):
          # neutrals alone, or Thaana, in a right-to-left paragraph.
          # nix/kbts-grapheme-zwj.patch: its grapheme breaks ended an emoji
          # ZWJ sequence after its first joined pictograph, so a family
          # emoji ("👩‍👩‍👧") was two graphemes (UAX #29 GB11).
          # nix/kbts-fast-load.patch: loading a font swapped its kerning
          # values one record at a time and marked coverage a bit at a time,
          # over half of a small app's start; now in bulk, to the same bytes.
          # The
          # web build compiles the same patched header. stb_truetype is
          # built again (native and wasm32) with
          # nix/stb-truetype-steep-edge.patch: a steep edge ending just right
          # of a pixel's edge inside a scanline rounded its last crossing past
          # its end and failed an assertion, aborting the app (a damaged
          # font's outline found by `make fuzz`).
          odinRoot = pkgs.runCommandCC "odin-root-with-wgpu" { nativeBuildInputs = [ pkgs.lndir pkgs.llvmPackages.clang-unwrapped ]; } (''
            mkdir -p $out
            lndir -silent ${pkgs.odin}/share $out
            mkdir -p $out/vendor/wgpu/lib
            ln -s ${wgpuNative} $out/vendor/wgpu/lib/${releaseName}
          '' + pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
            kb=$out/vendor/kb_text_shape
            rm -rf $kb/src $kb/lib/kb_text_shape.a
            mkdir $kb/src
            cp ${pkgs.odin}/share/vendor/kb_text_shape/src/* $kb/src/
            chmod -R u+w $kb/src
            (cd $kb/src && patch -p1 < ${./nix/kbts-uid-memo.patch} && patch -p1 < ${./nix/kbts-config-script.patch} && patch -p1 < ${./nix/kbts-start-direction.patch} && patch -p1 < ${./nix/kbts-grapheme-zwj.patch} && patch -p1 < ${./nix/kbts-fast-load.patch} && $CC -O2 -fPIC -c kb_text_shape.c && $AR -rcs ../lib/kb_text_shape.a kb_text_shape.o && rm kb_text_shape.o)
            st=$out/vendor/stb
            rm -rf $st/src $st/lib/stb_truetype.a $st/lib/stb_truetype_wasm.o
            mkdir $st/src
            cp ${pkgs.odin}/share/vendor/stb/src/* $st/src/
            chmod -R u+w $st/src
            (cd $st/src && patch -p1 < ${./nix/stb-truetype-steep-edge.patch} && $CC -O2 -Os -fPIC -c stb_truetype.c && $AR rcs ../lib/stb_truetype.a stb_truetype.o && rm stb_truetype.o && clang -c -Os --target=wasm32 --sysroot=$out/vendor/libc-shim stb_truetype.c -o ../lib/stb_truetype_wasm.o)
          '');
          # SDL with what a window needs, as a static library. nixpkgs' links
          # 45 libraries (sound servers, codecs, tray icons, game controllers)
          # that every app would load at its start, over half of a small app's
          # memory. This one loads the display's libraries itself, only the
          # ones the running session has, by name through the app's runpath.
          sdlStatic = (pkgs.sdl3.override {
            alsaSupport = false;
            drmSupport = false;
            jackSupport = false;
            libudevSupport = false;
            libusbSupport = false;
            pipewireSupport = false;
            pulseaudioSupport = false;
            traySupport = false;
            vulkanSupport = false; # wgpu makes its surfaces itself
          }).overrideAttrs (old: {
            pname = "sdl3-skald";
            outputs = [ "out" ];
            # Its table for swapping SDL at run time refers to every function:
            # without it the linker leaves out what Skald does not call.
            postPatch = old.postPatch + ''
              substituteInPlace src/dynapi/SDL_dynapi.h --replace-fail "#define SDL_DYNAMIC_API 1" "#define SDL_DYNAMIC_API 0"
            '';
            cmakeFlags = old.cmakeFlags ++ [
              "-DSDL_SHARED=OFF"
              "-DSDL_STATIC=ON"
              "-DSDL_DEPS_SHARED=ON"
              "-DSDL_TESTS=OFF"
              "-DSDL_TEST_LIBRARY=OFF"
              "-DSDL_INSTALL_TESTS=OFF"
              "-DSDL_AUDIO=OFF"
              "-DSDL_CAMERA=OFF"
              "-DSDL_GPU=OFF"
              "-DSDL_RENDER=OFF"
              "-DSDL_JOYSTICK=OFF"
              "-DSDL_HAPTIC=OFF"
              "-DSDL_HIDAPI=OFF"
              "-DSDL_SENSOR=OFF"
              "-DSDL_POWER=OFF"
              "-DSDL_OFFSCREEN=OFF"
              "-DSDL_LIBURING=OFF"
              "-DSDL_OPENGL=OFF"
              "-DSDL_OPENGLES=OFF"
            ];
            env = (old.env or { }) // { NIX_CFLAGS_COMPILE = "-Os -ffunction-sections -fdata-sections -DSDL_LEAN_AND_MEAN=1"; };
            doCheck = false;
            postInstall = "";
          });
          # What SDL loads, and libglvnd's libEGL for wgpu's OpenGL fallback.
          runtimeLibs =
            if pkgs.stdenv.hostPlatform.isLinux then with pkgs; [
              vulkan-loader
              libglvnd
              wayland
              libxkbcommon
              libdecor
              dbus.lib
              libx11
              libxext
              libxcursor
              libxi
              libxfixes
              libxrandr
              libxscrnsaver
              libxtst
            ] else [ pkgs.sdl3 ];
          default = pkgs.mkShell {
            packages = with pkgs; [
              odin
              ols
              gnumake
              python3 # `python3 -m http.server -d build/web` serves the web build (AGENTS.md)
              (if stdenv.hostPlatform.isLinux then sdlStatic else sdl3)
              # The web build: kb_text_shape (C) compiled to wasm32, and
              # wasm-opt shrinking the linked modules.
              llvmPackages.clang-unwrapped
              lld
              binaryen
              brotli # `make budget` measures the web build as browsers download it
            ] ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.vulkan-loader;
            # SKALD_RPATH is baked into binaries by the Makefile, so apps built
            # here also run from a plain terminal.
            shellHook = ''
              export ODIN_ROOT=${odinRoot}/
              ${pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux "export SKALD_WGPU_REPORTS_LOSS=1 SKALD_WGPU_GL_BINDINGS=1"}
              export SKALD_RPATH=${pkgs.lib.makeLibraryPath runtimeLibs}
              export LD_LIBRARY_PATH=$SKALD_RPATH''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
            '';
          };
        in
        {
          inherit default;
        } // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          # CI on a machine without a GPU (`nix develop .#ci`): Mesa's software
          # Vulkan driver (Lavapipe), so the GPU tests run and must pass
          # (SKALD_REQUIRE_GPU=1), and Chromium for `make web-smoke`.
          # FUZZ_FONTS lists the fonts `make fuzz` mutates besides the
          # bundled Inter, one of each kind of outline or bitmap Skald reads:
          # CFF (Source Code Pro), CFF2 and gvar variable fonts (Source Sans
          # 3 VF, as OpenType and as TrueType) and CBDT color bitmaps (Noto
          # Color Emoji, 10 MB), all OFL and from nixpkgs, so no font
          # is committed.
          ci = pkgs.mkShell {
            inputsFrom = [ default ];
            packages = [ pkgs.chromium ];
            shellHook = default.shellHook + ''
              export VK_ICD_FILENAMES=${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.${pkgs.stdenv.hostPlatform.uname.processor}.json
              export __EGL_VENDOR_LIBRARY_FILENAMES=${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json
              export SKALD_REQUIRE_GPU=1
              export FUZZ_FONTS=${./assets/fonts/Inter-Regular.ttf}:${pkgs.source-code-pro}/share/fonts/opentype/SourceCodePro-Regular.otf:${pkgs.source-sans}/share/fonts/opentype/SourceSans3VF-Italic.otf:${pkgs.source-sans}/share/fonts/truetype/SourceSans3VF-Italic.ttf:${pkgs.noto-fonts-color-emoji}/share/fonts/noto/NotoColorEmoji.ttf
            '';
          };
        });
    };
}
