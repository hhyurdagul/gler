
// Appended to wgpu-hal's lib.rs (flake.nix): naga's way from a shader to
// SPIR-V, reached through pointers that only `use_shader_compiler` sets, so
// that an app whose code never calls it links without naga.
pub struct ShaderCompiler {
    pub write: fn(&naga::Module, &naga::valid::ModuleInfo, &naga::back::spv::Options<'_>, Option<&naga::back::spv::PipelineOptions>) -> Result<alloc::vec::Vec<u32>, naga::back::spv::Error>,
    pub overrides: for<'a> fn(&'a naga::Module, &'a naga::valid::ModuleInfo, Option<(naga::ShaderStage, &str)>, &naga::back::PipelineConstants) -> Result<(alloc::borrow::Cow<'a, naga::Module>, alloc::borrow::Cow<'a, naga::valid::ModuleInfo>), naga::back::pipeline_constants::PipelineConstantError>,
}

static SHADER_COMPILER: std::sync::OnceLock<ShaderCompiler> = std::sync::OnceLock::new();

pub fn use_shader_compiler() {
    SHADER_COMPILER.get_or_init(|| {
        core::hint::black_box(ShaderCompiler {
            write: naga::back::spv::write_vec,
            overrides: naga::back::pipeline_constants::process_overrides,
        })
    });
}

pub(crate) fn shader_compiler() -> &'static ShaderCompiler {
    SHADER_COMPILER.get().expect("no shader compiler")
}
