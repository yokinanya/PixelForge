//! C ABI endpoints for redaction and adaptive mask color sampling.

use std::ffi::c_char;

use serde::{Deserialize, Serialize};
use stitch_core::{ExportFormat, RedactionRect, RedactionStyle};

use super::{cstr_arg, run_ffi, write_response};
/// Redaction request.
#[derive(Deserialize)]
struct RedactionRequest {
    source_path: String,
    masks: Vec<RedactionMaskJson>,
    format: String,
    quality: u8,
    out_path: String,
}

#[derive(Deserialize)]
struct RedactionMaskJson {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
    #[serde(default = "default_mask_color")]
    color: u32,
    #[serde(default)]
    style: String,
    #[serde(default)]
    adaptive: bool,
    #[serde(default = "default_blur_strength")]
    blur_strength: f32,
    #[serde(default = "default_pixel_size")]
    pixel_size: u32,
}

#[derive(Deserialize)]
struct MaskAverageRequest {
    source_path: String,
    masks: Vec<MaskRectJson>,
}

#[derive(Deserialize)]
struct MaskRectJson {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
}

#[derive(Serialize)]
struct MaskAverageResultJson {
    colors: Vec<[u8; 3]>,
}

fn default_blur_strength() -> f32 {
    8.0
}

fn default_pixel_size() -> u32 {
    12
}

fn default_mask_color() -> u32 {
    0xFF000000
}

#[derive(Serialize)]
struct RedactionResultJson {
    width: u32,
    height: u32,
}

/// Apply masks to one image and re-encode it without source metadata.
#[no_mangle]
pub extern "C" fn stitch_redact(request_json: *const c_char, out_json: *mut *mut c_char) -> i32 {
    if out_json.is_null() {
        return 2;
    }
    let result = run_ffi(|| -> Result<RedactionResultJson, String> {
        let request_json = unsafe { cstr_arg(request_json) }?;
        let req: RedactionRequest =
            serde_json::from_str(&request_json).map_err(|e| format!("请求解析失败: {e}"))?;
        let format = match req.format.as_str() {
            "png" => ExportFormat::Png,
            "jpeg" => ExportFormat::Jpeg {
                quality: req.quality,
            },
            "webp" => ExportFormat::Webp,
            other => return Err(format!("未知格式: {other}")),
        };
        let mut masks = Vec::with_capacity(req.masks.len());
        for mask in &req.masks {
            let style = match mask.style.as_str() {
                "" | "solid" => RedactionStyle::Solid,
                "blur" => RedactionStyle::Blur,
                "pixelate" => RedactionStyle::Pixelate,
                other => return Err(format!("未知遮挡样式: {other}")),
            };
            masks.push(RedactionRect {
                x: mask.x,
                y: mask.y,
                w: mask.w,
                h: mask.h,
                color: [
                    ((mask.color >> 16) & 0xFF) as u8,
                    ((mask.color >> 8) & 0xFF) as u8,
                    (mask.color & 0xFF) as u8,
                ],
                alpha: (mask.color >> 24) as u8,
                style,
                blur_strength: mask.blur_strength,
                pixel_size: mask.pixel_size,
                adaptive: mask.adaptive,
            });
        }
        let (width, height) = stitch_core::redact_to_file(
            std::path::Path::new(&req.source_path),
            &masks,
            format,
            std::path::Path::new(&req.out_path),
        )
        .map_err(|e| e.to_string())?;
        Ok(RedactionResultJson { width, height })
    });
    unsafe { write_response(out_json, result) }
}

/// Sample adaptive mask colors from one oriented source image.
#[no_mangle]
pub extern "C" fn stitch_sample_mask_averages(
    request_json: *const c_char,
    out_json: *mut *mut c_char,
) -> i32 {
    if out_json.is_null() {
        return 2;
    }
    let result = run_ffi(|| -> Result<MaskAverageResultJson, String> {
        let request_json = unsafe { cstr_arg(request_json) }?;
        let request: MaskAverageRequest = serde_json::from_str(&request_json)
            .map_err(|error| format!("请求解析失败: {error}"))?;
        let masks = request
            .masks
            .iter()
            .map(|mask| RedactionRect {
                x: mask.x,
                y: mask.y,
                w: mask.w,
                h: mask.h,
                color: [0, 0, 0],
                alpha: u8::MAX,
                style: RedactionStyle::Solid,
                blur_strength: 8.0,
                pixel_size: 12,
                adaptive: true,
            })
            .collect::<Vec<_>>();
        let colors = stitch_core::redaction::average_mask_colors(
            std::path::Path::new(&request.source_path),
            &masks,
        )
        .map_err(|error| error.to_string())?;
        Ok(MaskAverageResultJson { colors })
    });
    unsafe { write_response(out_json, result) }
}
