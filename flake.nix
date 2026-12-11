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
      # look for it under vendor/wgpu/lib/<release name>/.
      wgpuVersion = "v29.0.1.1";
      wgpuReleases = {
        x86_64-linux = { name = "wgpu-linux-x86_64-release"; sha256 = "00vklskbx21996da3gn3aj0mb7k46s9xjp9fkyf3l4ag5p5plhpw"; };
        aarch64-linux = { name = "wgpu-linux-aarch64-release"; sha256 = "044qzizna6myzk8av0riizww91hsba0j9i4607g49dh353w0s4xn"; };
        x86_64-darwin = { name = "wgpu-macos-x86_64-release"; sha256 = "0lrdkzcsav2gqci3xf4536jrqvhy5jhpyylkid55yffqixf47q73"; };
        aarch64-darwin = { name = "wgpu-macos-aarch64-release"; sha256 = "0bryma6xfiszaq1pvw5hiqlhd57wkia62sgv4r0njvg2i7qz2h86"; };
      };
    in
    {
      devShells = forAllSystems (pkgs:
        let
          release = wgpuReleases.${pkgs.stdenv.hostPlatform.system};
          wgpuNative = pkgs.fetchzip {
            url = "https://github.com/gfx-rs/wgpu-native/releases/download/${wgpuVersion}/${release.name}.zip";
            sha256 = release.sha256;
            stripRoot = false;
          };
          # Odin's root (base/core/vendor) with the wgpu-native library added.
          odinRoot = pkgs.runCommand "odin-root-with-wgpu" { nativeBuildInputs = [ pkgs.xorg.lndir ]; } ''
            mkdir -p $out
            lndir -silent ${pkgs.odin}/share $out
            mkdir -p $out/vendor/wgpu/lib
            ln -s ${wgpuNative} $out/vendor/wgpu/lib/${release.name}
          '';
          runtimeLibs = with pkgs; [ sdl3 vulkan-loader ];
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              odin
              ols
              gnumake
              python3 # `python3 -m http.server -d build/web` serves the web build (AGENTS.md)
              sdl3
              vulkan-loader
              # The web build: kb_text_shape (C) compiled to wasm32, and
              # wasm-opt shrinking the linked modules.
              llvmPackages.clang-unwrapped
              lld
              binaryen
            ];
            # SKALD_RPATH is baked into binaries by the Makefile, so apps built
            # here also run from a plain terminal.
            shellHook = ''
              export ODIN_ROOT=${odinRoot}/
              export SKALD_RPATH=${pkgs.lib.makeLibraryPath runtimeLibs}
              export LD_LIBRARY_PATH=$SKALD_RPATH''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
            '';
          };
        });
    };
}
