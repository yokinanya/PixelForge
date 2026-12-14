//! C FFI surface for the Stitch app.
//!
//! All functions take/return JSON strings so the boundary stays trivially
//! serializable; pixel buffers never cross the FFI (only file paths, seams
//! and crop settings). Callers must free returned strings with `stitch_free_string`.

// 导出函数按 C ABI 约定解引用裸指针，调用方（Dart FFI）保证有效性。
#![allow(clippy::not_unsafe_ptr_arg_deref)]

use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

use serde::{Deserialize, Serialize};
use stitch_core::{downsample, scale_candidates, FixedOptions, OverlapOptions, Scale};

const MAX_ANALYSIS_PIXELS: u64 = 2_000_000;

/// Generic response envelope: `{"ok": true, "data": ...}` or
/// `{"ok": false, "error": "..."}`.
#[derive(Serialize)]
struct Response<T: Serialize> {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

impl<T: Serialize> Response<T> {
    fn ok(data: T) -> Self {
        Self {
            ok: true,
            data: Some(data),
            error: None,
        }
    }
    fn err(msg: String) -> Self {
        Self {
            ok: false,
            data: None,
            error: Some(msg),
        }
    }
}

/// Convert a non-null C string into a Rust string.
unsafe fn cstr_arg(ptr: *const c_char) -> Result<String, String> {
    if ptr.is_null() {
        return Err("字符串参数不能为空".into());
    }
    Ok(CStr::from_ptr(ptr).to_string_lossy().into_owned())
}

fn run_ffi<T>(operation: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    catch_unwind(AssertUnwindSafe(operation))
        .unwrap_or_else(|_| Err("原生处理发生未捕获异常".into()))
}

/// Serialize and return a response string; caller frees it with stitch_free_string.
unsafe fn write_response<T: Serialize>(
    out_json: *mut *mut c_char,
    result: Result<T, String>,
) -> i32 {
    if out_json.is_null() {
        return 2;
    }
    *out_json = std::ptr::null_mut();
    let (json, ok) = match result {
        Ok(data) => (
            serde_json::to_string(&Response::ok(data))
                .unwrap_or_else(|_| r#"{"ok":false,"error":"响应序列化失败"}"#.into()),
            true,
        ),
        Err(message) => (
            serde_json::to_string(&Response::<serde_json::Value>::err(message))
                .unwrap_or_else(|_| r#"{"ok":false,"error":"错误响应序列化失败"}"#.into()),
            false,
        ),
    };
    let cstr = match CString::new(json) {
        Ok(value) => value,
        Err(_) => return 3,
    };
    *out_json = cstr.into_raw();
    if ok {
        0
    } else {
        1
    }
}

/// Free a string previously returned by this crate.
#[no_mangle]
pub extern "C" fn stitch_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            drop(CString::from_raw(ptr));
        }
    }
}

/// Analysis options (mirrors Flutter-side defaults).
#[derive(Deserialize)]
struct PairOptions {
    #[serde(default = "default_min_overlap")]
    min_overlap_ratio: f32,
    #[serde(default = "default_max_dx")]
    max_dx_tolerance: u32,
}

fn default_min_overlap() -> f32 {
    stitch_core::DEFAULT_MIN_OVERLAP_RATIO
}

fn default_max_dx() -> u32 {
    stitch_core::DEFAULT_MAX_DX_TOLERANCE
}

fn analysis_scale_factor(width: u32, height: u32) -> u32 {
    let pixels = width as u64 * height as u64;
    if pixels <= MAX_ANALYSIS_PIXELS {
        return 1;
    }
    ((pixels as f64 / MAX_ANALYSIS_PIXELS as f64).sqrt().ceil() as u32).max(1)
}

/// Seam + fixed-element analysis for one adjacent pair.
#[derive(Serialize)]
struct PairAnalysis {
    plausible: bool,
    confidence: f32,
    dx: i32,
    dy: u32,
    candidates: Vec<CandidateJson>,
    top_bar: Option<RegionJson>,
    bottom_bar: Option<RegionJson>,
    bottom_whitespace: Option<RegionJson>,
}

#[derive(Serialize)]
struct CandidateJson {
    dx: i32,
    dy: u32,
    cost: f64,
}

#[derive(Serialize, Deserialize, Clone, Copy)]
struct RegionJson {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
}

fn analyze_pair_files(
    top_path: &str,
    bottom_path: &str,
    options: PairOptions,
) -> Result<PairAnalysis, String> {
    let top = stitch_core::load_luma(std::path::Path::new(top_path))
        .map_err(|error| error.to_string())?;
    let bottom = stitch_core::load_luma(std::path::Path::new(bottom_path))
        .map_err(|error| error.to_string())?;
    let factor = analysis_scale_factor(top.width.max(bottom.width), top.height.max(bottom.height));
    let top_analysis = downsample(&top, factor);
    let bottom_analysis = downsample(&bottom, factor);
    let fixed = stitch_core::detect_fixed(&top, &bottom, &FixedOptions::default());
    let fixed_height = fixed
        .top_bar
        .map_or(0, |region| region.h)
        .saturating_add(fixed.bottom_bar.map_or(0, |region| region.h));
    let max_dy = (fixed_height > 0).then(|| top.height.saturating_sub(fixed_height) / factor);
    let scaled_max_dx = options
        .max_dx_tolerance
        .saturating_add(factor.saturating_sub(1))
        / factor;
    let overlap_options = OverlapOptions {
        min_overlap_ratio: options.min_overlap_ratio,
        max_dx_tolerance: scaled_max_dx.max(1),
        max_dy,
        ..OverlapOptions::default()
    };
    let scaled_seam = stitch_core::find_overlap(&top_analysis, &bottom_analysis, &overlap_options)
        .map_err(|error| error.to_string())?;
    let seam = scale_candidates(&scaled_seam, Scale { factor });
    Ok(PairAnalysis {
        plausible: seam.plausible,
        confidence: seam.confidence,
        dx: seam.best.dx,
        dy: seam.best.dy,
        candidates: serialize_candidates(&seam),
        top_bar: serialize_region(fixed.top_bar),
        bottom_bar: serialize_region(fixed.bottom_bar),
        bottom_whitespace: serialize_region(fixed.bottom_whitespace),
    })
}

fn serialize_candidates(seam: &stitch_core::OverlapResult) -> Vec<CandidateJson> {
    seam.candidates
        .iter()
        .take(seam.n_candidates)
        .map(|candidate| CandidateJson {
            dx: candidate.dx,
            dy: candidate.dy,
            cost: candidate.cost,
        })
        .collect()
}

fn serialize_region(region: Option<stitch_core::Region>) -> Option<RegionJson> {
    region.map(|region| RegionJson {
        x: region.x,
        y: region.y,
        w: region.w,
        h: region.h,
    })
}

/// Analyze one adjacent pair of screenshots.
///
/// Returns JSON: `{"ok":true,"data":{...PairAnalysis}}`.
#[no_mangle]
pub extern "C" fn stitch_analyze_pair(
    top_path: *const c_char,
    bottom_path: *const c_char,
    opts_json: *const c_char,
    out_json: *mut *mut c_char,
) -> i32 {
    if out_json.is_null() {
        return 2;
    }
    let result = run_ffi(|| {
        let top_path = unsafe { cstr_arg(top_path) }?;
        let bottom_path = unsafe { cstr_arg(bottom_path) }?;
        let opts_json = unsafe { cstr_arg(opts_json) }?;
        let opts: PairOptions =
            serde_json::from_str(&opts_json).map_err(|e| format!("选项解析失败: {e}"))?;
        analyze_pair_files(&top_path, &bottom_path, opts)
    });
    unsafe { write_response(out_json, result) }
}
mod compose_ffi;
mod redaction_ffi;

pub use compose_ffi::stitch_compose;
pub use redaction_ffi::{stitch_redact, stitch_sample_mask_averages};

#[cfg(test)]
#[path = "bridge_tests.rs"]
mod tests;
