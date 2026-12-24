// ui-spirv ui.wgsl ui.spv ui.min.wgsl ui_spirv.odin
//
// Compiles Skald's shader as wgpu-hal does for Vulkan when it is given WGSL
// (its adapter.rs), less what a shader of our own needs no guard against: a
// loop that never ends, and a texture read past its end (the driver's robust
// access answers those, and naga's check is invalid SPIR-V for unsigned
// coordinates). ui.min.wgsl is the source without comments and indentation,
// for the platforms that take the text. The Odin file holds the hash of the
// source, so that a build with stale ones fails.

use naga::back::spv;
use naga::proc::{BoundsCheckPolicies, BoundsCheckPolicy::Restrict};
use naga::valid::{Capabilities, ValidationFlags, Validator};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let source = std::fs::read_to_string(&args[1]).unwrap();
    let module = naga::front::wgsl::parse_str(&source).unwrap_or_else(|e| panic!("{}", e.emit_to_string(&source)));
    let info = Validator::new(ValidationFlags::all(), Capabilities::SHADER_FLOAT16_IN_FLOAT32).validate(&module).unwrap();
    let options = spv::Options {
        lang_version: (1, 0), // every Vulkan takes it
        flags: spv::WriterFlags::empty(),
        bounds_check_policies: BoundsCheckPolicies { index: Restrict, buffer: Restrict, ..Default::default() },
        force_loop_bounding: false,
        ..Default::default()
    };
    let words = spv::write_vec(&module, &info, &options, None).unwrap();
    std::fs::write(&args[2], words.iter().flat_map(|w| w.to_le_bytes()).collect::<Vec<u8>>()).unwrap();
    let lines = source.lines().map(|l| l.split("//").next().unwrap().trim()).filter(|l| !l.is_empty());
    let small = lines.map(|l| format!("{l}\n")).collect::<String>();
    naga::front::wgsl::parse_str(&small).unwrap();
    std::fs::write(&args[3], small).unwrap();
    let hash = source.bytes().fold(0x811c9dc5u32, |h, b| (h ^ b as u32).wrapping_mul(0x01000193)); // FNV-1a
    std::fs::write(&args[4], format!("package skald\n\n// Made by `make shaders` from shaders/ui.wgsl, with ui.spv and ui.min.wgsl:\n// the hash of it.\n@(private)\nUI_SPIRV_SOURCE :: 0x{hash:08x}\n")).unwrap();
}
