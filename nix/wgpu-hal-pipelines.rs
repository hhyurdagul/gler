
// Appended to wgpu-hal's lib.rs (flake.nix): what the driver compiled for the
// pipelines, to give back to it at the next start. Desktop drivers keep that
// themselves, Android's do not. Nothing is kept unless the app asks with
// `skald_pipelines_load` before the first pipeline (no data: from nothing).
struct Pipelines {
    wanted: bool,
    saved: alloc::vec::Vec<u8>,
    device: Option<ash::Device>, // the one `cache` is of: the process's first
    cache: ash::vk::PipelineCache,
}

static PIPELINES: std::sync::Mutex<Pipelines> = std::sync::Mutex::new(Pipelines {
    wanted: false,
    saved: alloc::vec::Vec::new(),
    device: None,
    cache: ash::vk::PipelineCache::null(),
});

/// The cache `device` makes its pipelines with.
pub(crate) fn pipelines_of(device: &ash::Device) -> ash::vk::PipelineCache {
    let mut p = PIPELINES.lock().unwrap();
    if p.wanted && p.device.is_none() {
        let info = ash::vk::PipelineCacheCreateInfo::default().initial_data(&p.saved);
        if let Ok(cache) = unsafe { device.create_pipeline_cache(&info, None) } {
            p.cache = cache;
            p.device = Some(device.clone());
        }
    }
    match &p.device {
        Some(d) if d.handle() == device.handle() => p.cache,
        _ => ash::vk::PipelineCache::null(),
    }
}

/// `device` goes: another, made after it, begins with what it had.
pub(crate) fn pipelines_forget(device: &ash::Device) {
    let mut p = PIPELINES.lock().unwrap();
    if p.device.as_ref().is_some_and(|d| d.handle() == device.handle()) {
        if let Ok(data) = unsafe { device.get_pipeline_cache_data(p.cache) } {
            p.saved = data;
        }
        unsafe { device.destroy_pipeline_cache(p.cache, None) };
        p.cache = ash::vk::PipelineCache::null();
        p.device = None;
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn skald_pipelines_load(data: *const u8, len: usize) {
    let mut p = PIPELINES.lock().unwrap();
    p.wanted = true;
    p.saved = if len > 0 { unsafe { core::slice::from_raw_parts(data, len) }.to_vec() } else { alloc::vec::Vec::new() };
}

/// Copies the data to `out` when it fits its `room`, and says how long it is.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn skald_pipelines_save(out: *mut u8, room: usize) -> usize {
    let p = PIPELINES.lock().unwrap();
    let data = match &p.device {
        Some(d) => unsafe { d.get_pipeline_cache_data(p.cache) }.unwrap_or_default(),
        None => alloc::vec::Vec::new(),
    };
    if !data.is_empty() && data.len() <= room {
        unsafe { core::ptr::copy_nonoverlapping(data.as_ptr(), out, data.len()) };
    }
    data.len()
}
