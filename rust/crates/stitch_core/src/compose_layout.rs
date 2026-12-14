//! Compose output layout and source coordinate mapping.

use crate::encoder::ExportFormat;
use crate::error::{StitchError, StitchResult};

mod rows;

const MAX_OUTPUT_PIXELS: u64 = 400_000_000;
const MIN_SCALE_PERCENT: u32 = 1;
const MAX_SCALE_PERCENT: u32 = 100;

/// Seam between two consecutive screenshots in source pixels.
#[derive(Debug, Clone, Copy)]
pub struct SeamEntry {
    pub dx: i32,
    pub dy: u32,
}

#[derive(Debug, Clone)]
pub struct ComposeConfig {
    pub format: ExportFormat,
    /// Output scale relative to the source screenshots, in percent.
    pub scale_percent: u32,
    /// Exact output width requested by the user; when present, it defines the
    /// scale ratio used for both output dimensions.
    pub output_width: Option<u32>,
    /// One seam per adjacent pair; length must be `n - 1`.
    pub seams: Vec<SeamEntry>,
    /// Top crop heights per image. The first item is the status-bar height;
    /// later items are the repeated app-header heights.
    pub top_bars: Vec<u32>,
    /// Bottom fixed-bar heights per image. The final bar is emitted as a
    /// preserved tail so the chat box and system navigation remain visible.
    pub bottom_bars: Vec<u32>,
    /// Blank content rows immediately above the final bottom bar.
    pub last_bottom_whitespace: u32,
    /// Drop the first image's status bar from the output.
    pub remove_first_status_bar: bool,
    /// Drop the last image's bottom whitespace from the output.
    pub trim_last_bottom_whitespace: bool,
    /// Keep a small edge from the last image's bottom whitespace.
    pub retained_bottom_edge: u32,
}

/// Precomputed output layout.
#[derive(Debug, Clone)]
pub struct ComposePlan {
    pub width: u32,
    pub height: u32,
    pub source_width: u32,
    pub source_height: u32,
    pub scale_percent: u32,
    pub scale_numerator: u32,
    pub scale_denominator: u32,
    /// Horizontal placement of each image in the output canvas.
    /// Positive analyzer dx moves the later image left to align it.
    pub x_offsets: Vec<i64>,
    /// Output y-offset of each image's first emitted row.
    pub offsets: Vec<u32>,
    /// Number of rows each image contributes to the output.
    pub out_rows: Vec<u32>,
    /// Rows skipped at the top of each image (crop).
    pub crop_top: Vec<u32>,
    /// Rows skipped at the bottom of each image (crop).
    pub crop_bottom: Vec<u32>,
    /// Main rows emitted from the final image before its preserved tail.
    pub last_main_rows: u32,
    /// Start row of the preserved final bottom bar in source coordinates.
    pub last_tail_start: u32,
    /// Number of rows in the preserved final bottom bar.
    pub last_tail_rows: u32,
}

fn scaled_dimension(value: u32, numerator: u32, denominator: u32) -> u32 {
    ((u64::from(value) * u64::from(numerator) + u64::from(denominator / 2))
        / u64::from(denominator))
    .max(1) as u32
}

/// Compute the output layout from image dimensions and the seam list.
pub fn build_plan(
    width: u32,
    heights: &[u32],
    config: &ComposeConfig,
) -> StitchResult<ComposePlan> {
    validate_inputs(width, heights, config)?;
    let rows = rows::plan_rows(heights, config)?;
    let (scale_numerator, scale_denominator) = config
        .output_width
        .map_or((config.scale_percent, 100), |output_width| {
            (output_width, width)
        });
    let output_width = scaled_dimension(width, scale_numerator, scale_denominator);
    let height = scaled_dimension(rows.source_height, scale_numerator, scale_denominator);
    validate_output_size(output_width, height)?;
    Ok(ComposePlan {
        width: output_width,
        height,
        source_width: width,
        source_height: rows.source_height,
        scale_percent: config.scale_percent,
        scale_numerator,
        scale_denominator,
        x_offsets: horizontal_offsets(config),
        offsets: rows.offsets,
        out_rows: rows.out_rows,
        crop_top: rows.crop_top,
        crop_bottom: rows.crop_bottom,
        last_main_rows: rows.last_main_rows,
        last_tail_start: rows.last_tail_start,
        last_tail_rows: rows.last_tail_rows,
    })
}

fn validate_inputs(width: u32, heights: &[u32], config: &ComposeConfig) -> StitchResult<()> {
    let count = heights.len();
    if count == 0 {
        return Err(StitchError::Export("没有可导出的图片".into()));
    }
    if config.output_width.is_none()
        && !(MIN_SCALE_PERCENT..=MAX_SCALE_PERCENT).contains(&config.scale_percent)
    {
        return Err(StitchError::Export(format!(
            "导出尺寸比例必须在 {MIN_SCALE_PERCENT}% 到 {MAX_SCALE_PERCENT}% 之间"
        )));
    }
    if config.seams.len() != count - 1 {
        return Err(StitchError::Export(format!(
            "接缝数量不匹配: 有 {} 张图但 {} 个接缝",
            count,
            config.seams.len()
        )));
    }
    if config.top_bars.len() != count || config.bottom_bars.len() != count {
        return Err(StitchError::Export("固定区域数据与图片数量不一致".into()));
    }
    if config
        .output_width
        .is_some_and(|output_width| output_width == 0 || output_width > width)
    {
        return Err(StitchError::Export(format!(
            "自定义输出宽度必须在 1 到 {width} 像素之间"
        )));
    }
    if heights.contains(&0) {
        return Err(StitchError::Export("存在高度为 0 的图片".into()));
    }
    Ok(())
}

fn validate_output_size(width: u32, height: u32) -> StitchResult<()> {
    let total_pixels = u64::from(width) * u64::from(height);
    if total_pixels > MAX_OUTPUT_PIXELS {
        return Err(StitchError::Export(format!(
            "输出尺寸过大 ({}x{} = {:.1}MP，上限 {}MP)",
            width,
            height,
            total_pixels as f64 / 1e6,
            MAX_OUTPUT_PIXELS / 1_000_000
        )));
    }
    if height == 0 {
        return Err(StitchError::Export("输出高度为 0".into()));
    }
    Ok(())
}

fn horizontal_offsets(config: &ComposeConfig) -> Vec<i64> {
    let mut offsets = vec![0; config.seams.len() + 1];
    for (index, seam) in config.seams.iter().enumerate() {
        offsets[index + 1] = offsets[index] - i64::from(seam.dx);
    }
    offsets
}
pub(crate) fn source_row_for_output(plan: &ComposePlan, output_y: u32) -> u32 {
    let numerator = u64::from(output_y) * u64::from(plan.scale_denominator)
        + u64::from(plan.scale_numerator / 2);
    (numerator / u64::from(plan.scale_numerator)).min(plan.source_height.saturating_sub(1) as u64)
        as u32
}

/// Map an output row to `(image_index, local_row)`.
pub(crate) fn map_row(plan: &ComposePlan, out_y: u32) -> StitchResult<(usize, u32)> {
    if plan.offsets.is_empty() {
        return Err(StitchError::Internal("合成布局没有图片偏移".into()));
    }
    let mut lo = 0usize;
    let mut hi = plan.offsets.len() - 1;
    while lo < hi {
        let mid = (lo + hi).div_ceil(2);
        if plan.offsets[mid] <= out_y {
            lo = mid;
        } else {
            hi = mid - 1;
        }
    }
    let local = out_y
        .checked_sub(plan.offsets[lo])
        .ok_or_else(|| StitchError::Internal("合成行偏移无效".into()))?;
    if lo + 1 == plan.offsets.len() && plan.last_tail_rows > 0 && local >= plan.last_main_rows {
        return Ok((lo, plan.last_tail_start + local - plan.last_main_rows));
    }
    Ok((lo, local + plan.crop_top[lo]))
}
