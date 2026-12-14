//! C ABI endpoint for screenshot composition.

use std::ffi::c_char;

use serde::{Deserialize, Serialize};
use stitch_core::{ComposeConfig, ExportFormat, SeamEntry};

use super::{cstr_arg, run_ffi, write_response};
/// Compose request.
#[derive(Deserialize)]
struct ComposeRequest {
    paths: Vec<String>,
    seams: Vec<SeamEntryJson>,
    top_bars: Vec<u32>,
    bottom_bars: Vec<u32>,
    #[serde(default)]
    last_bottom_whitespace: u32,
    remove_first_status_bar: bool,
    trim_last_bottom_whitespace: bool,
    #[serde(default)]
    retained_bottom_edge: u32,
    format: String, // "png" | "jpeg"
    quality: u8,
    #[serde(default = "default_scale_percent")]
    scale_percent: u32,
    #[serde(default)]
    output_width: Option<u32>,
    out_path: String,
}

fn default_scale_percent() -> u32 {
    100
}

#[derive(Deserialize)]
struct SeamEntryJson {
    dx: i32,
    dy: u32,
}

#[derive(Serialize)]
struct ComposeResultJson {
    width: u32,
    height: u32,
}

/// Export the stitched image. Returns
/// `{"ok":true,"data":{"width":W,"height":H}}`.
#[no_mangle]
pub extern "C" fn stitch_compose(request_json: *const c_char, out_json: *mut *mut c_char) -> i32 {
    if out_json.is_null() {
        return 2;
    }
    let result = run_ffi(|| -> Result<ComposeResultJson, String> {
        let request_json = unsafe { cstr_arg(request_json) }?;
        let req: ComposeRequest =
            serde_json::from_str(&request_json).map_err(|e| format!("请求解析失败: {e}"))?;
        let format = match req.format.as_str() {
            "png" => ExportFormat::Png,
            "jpeg" => ExportFormat::Jpeg {
                quality: req.quality,
            },
            "webp" => ExportFormat::Webp,
            other => return Err(format!("未知格式: {other}")),
        };
        let config = ComposeConfig {
            format,
            scale_percent: req.scale_percent,
            output_width: req.output_width,
            seams: req
                .seams
                .iter()
                .map(|s| SeamEntry { dx: s.dx, dy: s.dy })
                .collect(),
            top_bars: req.top_bars.clone(),
            bottom_bars: req.bottom_bars.clone(),
            last_bottom_whitespace: req.last_bottom_whitespace,
            remove_first_status_bar: req.remove_first_status_bar,
            trim_last_bottom_whitespace: req.trim_last_bottom_whitespace,
            retained_bottom_edge: req.retained_bottom_edge,
        };
        let paths: Vec<std::path::PathBuf> =
            req.paths.iter().map(std::path::PathBuf::from).collect();
        let out = std::path::PathBuf::from(&req.out_path);
        stitch_core::compose_to_file(&paths, &config, &out, |_, _| {})
            .map_err(|e| e.to_string())?;
        // Re-read the plan for output dimensions.
        let infos: Vec<stitch_core::ImageInfo> = paths
            .iter()
            .map(|p| stitch_core::load_info(p))
            .collect::<Result<_, _>>()
            .map_err(|e| e.to_string())?;
        let heights: Vec<u32> = infos.iter().map(|i| i.height).collect();
        let width = infos[0].width;
        let plan = stitch_core::build_plan(width, &heights, &config).map_err(|e| e.to_string())?;
        Ok(ComposeResultJson {
            width: plan.width,
            height: plan.height,
        })
    });
    unsafe { write_response(out_json, result) }
}
