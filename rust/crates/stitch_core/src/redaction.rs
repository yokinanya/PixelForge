//! Streaming solid, pixelated, and blurred redaction for one source image.

use std::path::Path;

use crate::encoder::{
    buffered_output_bytes, buffered_rgba_output_bytes, ensure_pipeline_budget, open_rgba_sink,
    open_sink, paths_alias, write_atomic, ExportFormat, RowSink,
};
use crate::error::{StitchError, StitchResult};
use crate::image::PixelImage;

mod blur;
use blur::{blur_strip, blur_working_bytes, validate_blur_strength, BlurredRows, BLUR_STRIP_ROWS};

const MIN_PIXEL_SIZE: u32 = 4;
const MAX_PIXEL_SIZE: u32 = 64;
const BORDER_RING_PX: u32 = 3;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RedactionRect {
    pub x: u32,
    pub y: u32,
    pub w: u32,
    pub h: u32,
    pub color: [u8; 3],
    pub alpha: u8,
    pub style: RedactionStyle,
    pub adaptive: bool,
    pub blur_strength: f32,
    pub pixel_size: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RedactionStyle {
    Solid,
    Blur,
    Pixelate,
}

/// Re-encode an image with solid, pixelated, or blurred rectangular masks.
pub fn redact_to_file(
    source: &Path,
    masks: &[RedactionRect],
    format: ExportFormat,
    output: &Path,
) -> StitchResult<(u32, u32)> {
    if paths_alias(source, output)? {
        return Err(StitchError::Export("输入文件和输出文件不能相同".into()));
    }
    write_atomic(output, |temporary| {
        redact_to_path(source, masks, format, temporary)
    })
}

fn redact_to_path(
    source: &Path,
    masks: &[RedactionRect],
    format: ExportFormat,
    output: &Path,
) -> StitchResult<(u32, u32)> {
    let info = crate::image::load_info(source)?;
    let source_bytes = if info.has_alpha {
        crate::image::rgba_size(&info)
    } else {
        crate::image::rgb_size(&info)
    };
    let buffered_bytes = if info.has_alpha {
        buffered_rgba_output_bytes(format, info.width, info.height)?
    } else {
        buffered_output_bytes(format, info.width, info.height)?
    };
    let blur_bytes = masks
        .iter()
        .filter(|mask| mask.style == RedactionStyle::Blur)
        .map(|mask| blur_working_bytes(&info, mask.blur_strength))
        .fold(0u64, u64::saturating_add);
    let pixelate_bytes = masks
        .iter()
        .filter(|mask| mask.style == RedactionStyle::Pixelate && mask.pixel_size >= MIN_PIXEL_SIZE)
        .map(pixelate_working_bytes)
        .fold(0u64, u64::saturating_add);
    ensure_pipeline_budget(
        source_bytes
            .saturating_add(blur_bytes)
            .saturating_add(pixelate_bytes)
            .saturating_add(buffered_bytes),
        "打码导出",
    )?;
    let image = PixelImage::load(source, info.has_alpha)?;
    let (width, height) = (image.width(), image.height());
    validate_masks(masks, width, height)?;
    validate_blur_strengths(masks)?;
    validate_pixel_sizes(masks)?;
    let colors = resolve_mask_colors(&image, masks);
    let pixelated: Vec<Option<PixelatedGrid>> = masks
        .iter()
        .map(|mask| {
            (mask.style == RedactionStyle::Pixelate).then(|| build_pixelated_grid(&image, mask))
        })
        .collect();
    let sink = match format {
        ExportFormat::Jpeg { .. } => open_sink(format, output, width, height)?,
        ExportFormat::Png | ExportFormat::Webp if info.has_alpha => {
            open_rgba_sink(format, output, width, height)?
        }
        ExportFormat::Png | ExportFormat::Webp => open_sink(format, output, width, height)?,
    };
    write_redacted_rows(
        sink,
        &RedactionRows {
            image: &image,
            masks,
            colors: &colors,
            pixelated: &pixelated,
            format,
            preserve_alpha: info.has_alpha,
        },
    )?;
    Ok((width, height))
}

struct RedactionRows<'a> {
    image: &'a PixelImage,
    masks: &'a [RedactionRect],
    colors: &'a [[u8; 3]],
    pixelated: &'a [Option<PixelatedGrid>],
    format: ExportFormat,
    preserve_alpha: bool,
}

struct PixelatedGrid {
    origin_x: u32,
    origin_y: u32,
    block_size: u32,
    cols: u32,
    blocks: Vec<[u8; 4]>,
}

impl PixelatedGrid {
    fn pixel(&self, x: u32, y: u32) -> [u8; 4] {
        let bx = (x - self.origin_x) / self.block_size;
        let by = (y - self.origin_y) / self.block_size;
        self.blocks[(by * self.cols + bx) as usize]
    }
}

fn pixelate_working_bytes(mask: &RedactionRect) -> u64 {
    let block = u64::from(mask.pixel_size.max(MIN_PIXEL_SIZE));
    let cols = u64::from(mask.w).div_ceil(block);
    let rows = u64::from(mask.h).div_ceil(block);
    cols.saturating_mul(rows).saturating_mul(4)
}

fn build_pixelated_grid(image: &PixelImage, mask: &RedactionRect) -> PixelatedGrid {
    let block = mask.pixel_size;
    let cols = mask.w.div_ceil(block);
    let rows = mask.h.div_ceil(block);
    let mut blocks = Vec::with_capacity((cols * rows) as usize);
    let mask_right = mask.x + mask.w;
    let mask_bottom = mask.y + mask.h;
    for by in 0..rows {
        let y0 = mask.y + by * block;
        let y1 = (y0 + block).min(mask_bottom);
        for bx in 0..cols {
            let x0 = mask.x + bx * block;
            let x1 = (x0 + block).min(mask_right);
            let mut sum_rgb = [0u64; 3];
            let mut sum_a = 0u64;
            let mut count = 0u64;
            for y in y0..y1 {
                for x in x0..x1 {
                    let [r, g, b, a] = image.pixel(x, y);
                    let alpha = u64::from(a);
                    sum_rgb[0] += u64::from(r) * alpha;
                    sum_rgb[1] += u64::from(g) * alpha;
                    sum_rgb[2] += u64::from(b) * alpha;
                    sum_a += alpha;
                    count += 1;
                }
            }
            if sum_a == 0 || count == 0 {
                blocks.push([0, 0, 0, 0]);
            } else {
                let avg_a = ((sum_a + count / 2) / count).min(255) as u8;
                let avg_r = ((sum_rgb[0] + sum_a / 2) / sum_a).min(255) as u8;
                let avg_g = ((sum_rgb[1] + sum_a / 2) / sum_a).min(255) as u8;
                let avg_b = ((sum_rgb[2] + sum_a / 2) / sum_a).min(255) as u8;
                blocks.push([avg_r, avg_g, avg_b, avg_a]);
            }
        }
    }
    PixelatedGrid {
        origin_x: mask.x,
        origin_y: mask.y,
        block_size: block,
        cols,
        blocks,
    }
}

fn write_redacted_rows(mut sink: Box<dyn RowSink>, data: &RedactionRows<'_>) -> StitchResult<()> {
    let height = data.image.height();
    let mut blurred: Vec<Option<BlurredRows>> = (0..data.masks.len()).map(|_| None).collect();
    for y in 0..height {
        if y % BLUR_STRIP_ROWS == 0 {
            refresh_blurred_strips(&mut blurred, data, y)?;
        }
        let mut row = data.image.rgba_row(y);
        for (index, mask) in data.masks.iter().enumerate() {
            apply_mask_to_row(
                &mut row,
                y,
                mask,
                data.colors[index],
                blurred[index].as_ref(),
                data.pixelated[index].as_ref(),
            )?;
        }
        write_redacted_row(sink.as_mut(), data, &row)?;
    }
    sink.finish()
}

fn refresh_blurred_strips(
    blurred: &mut [Option<BlurredRows>],
    data: &RedactionRows<'_>,
    start: u32,
) -> StitchResult<()> {
    let end = start
        .saturating_add(BLUR_STRIP_ROWS)
        .min(data.image.height());
    for (index, mask) in data.masks.iter().enumerate() {
        let active = mask.style == RedactionStyle::Blur
            && mask.y < end
            && mask.y.saturating_add(mask.h) > start;
        blurred[index] = active.then(|| blur_strip(data.image, start, end, mask.blur_strength));
    }
    Ok(())
}

fn write_redacted_row(
    sink: &mut dyn RowSink,
    data: &RedactionRows<'_>,
    row: &[u8],
) -> StitchResult<()> {
    if data.preserve_alpha && matches!(data.format, ExportFormat::Jpeg { .. }) {
        let rgb = crate::image::flatten_rgba_row_to_rgb_white(row)?;
        sink.write_row(&rgb)
    } else if data.preserve_alpha {
        sink.write_row(row)
    } else {
        let rgb: Vec<u8> = row
            .chunks_exact(4)
            .flat_map(|pixel| pixel[..3].iter().copied())
            .collect();
        sink.write_row(&rgb)
    }
}

fn resolve_mask_colors(image: &PixelImage, masks: &[RedactionRect]) -> Vec<[u8; 3]> {
    masks
        .iter()
        .map(|mask| {
            if mask.adaptive && mask.style == RedactionStyle::Solid {
                sample_border_background_color(image, mask)
            } else {
                mask.color
            }
        })
        .collect()
}

/// Samples a 1..=3 px border ring immediately outside the mask rectangle and
/// returns the per-channel median RGB color. This excludes foreground text
/// pixels inside the mask so adaptive solid masks blend seamlessly into the
/// surrounding background ("hide text" effect). Falls back to interior median
/// if the mask covers the entire image.
fn sample_border_background_color(image: &PixelImage, mask: &RedactionRect) -> [u8; 3] {
    let width = image.width();
    let height = image.height();
    let mask_right = mask.x + mask.w;
    let mask_bottom = mask.y + mask.h;
    let outer_left = mask.x.saturating_sub(BORDER_RING_PX);
    let outer_top = mask.y.saturating_sub(BORDER_RING_PX);
    let outer_right = mask_right.saturating_add(BORDER_RING_PX).min(width);
    let outer_bottom = mask_bottom.saturating_add(BORDER_RING_PX).min(height);

    let mut hist = [[0u32; 256]; 3];
    let mut count = 0u32;

    for y in outer_top..outer_bottom {
        let inside_y = y >= mask.y && y < mask_bottom;
        if inside_y {
            for x in outer_left..mask.x {
                record_pixel(&mut hist, image.pixel(x, y));
                count += 1;
            }
            for x in mask_right..outer_right {
                record_pixel(&mut hist, image.pixel(x, y));
                count += 1;
            }
        } else {
            for x in outer_left..outer_right {
                record_pixel(&mut hist, image.pixel(x, y));
                count += 1;
            }
        }
    }

    if count == 0 {
        for y in mask.y..mask_bottom {
            for x in mask.x..mask_right {
                record_pixel(&mut hist, image.pixel(x, y));
                count += 1;
            }
        }
    }

    [
        histogram_median(&hist[0], count),
        histogram_median(&hist[1], count),
        histogram_median(&hist[2], count),
    ]
}

fn record_pixel(hist: &mut [[u32; 256]; 3], pixel: [u8; 4]) {
    hist[0][usize::from(pixel[0])] += 1;
    hist[1][usize::from(pixel[1])] += 1;
    hist[2][usize::from(pixel[2])] += 1;
}

fn histogram_median(hist: &[u32; 256], count: u32) -> u8 {
    if count == 0 {
        return 0;
    }
    let target = count.div_ceil(2);
    let mut seen = 0u32;
    for (value, &freq) in hist.iter().enumerate() {
        seen += freq;
        if seen >= target {
            return value as u8;
        }
    }
    255
}

/// Resolve the adaptive solid colors for a batch of regions using the same
/// oriented pixels and border-sampling logic as the export path.
pub fn average_mask_colors(source: &Path, masks: &[RedactionRect]) -> StitchResult<Vec<[u8; 3]>> {
    let image = PixelImage::load(source, false)?;
    validate_masks(masks, image.width(), image.height())?;
    Ok(masks
        .iter()
        .map(|mask| sample_border_background_color(&image, mask))
        .collect())
}

fn apply_mask_to_row(
    row: &mut [u8],
    y: u32,
    mask: &RedactionRect,
    color: [u8; 3],
    blurred: Option<&BlurredRows>,
    pixelated: Option<&PixelatedGrid>,
) -> StitchResult<()> {
    if y < mask.y || y >= mask.y.saturating_add(mask.h) {
        return Ok(());
    }
    let start = mask.x as usize * 4;
    let end = (mask.x + mask.w) as usize * 4;
    for (offset, pixel) in row[start..end].chunks_exact_mut(4).enumerate() {
        let replacement = match mask.style {
            RedactionStyle::Solid => composite_mask_color(
                pixel,
                color,
                if mask.adaptive { u8::MAX } else { mask.alpha },
            ),
            RedactionStyle::Blur => blurred
                .ok_or_else(|| StitchError::Internal("模糊导出缺少分块数据".into()))?
                .pixel(mask.x + offset as u32, y),
            RedactionStyle::Pixelate => pixelated
                .ok_or_else(|| StitchError::Internal("马赛克导出缺少分块数据".into()))?
                .pixel(mask.x + offset as u32, y),
        };
        pixel.copy_from_slice(&replacement);
    }
    Ok(())
}

fn composite_mask_color(source: &[u8], color: [u8; 3], alpha: u8) -> [u8; 4] {
    if alpha == 0 {
        return [source[0], source[1], source[2], source[3]];
    }
    if alpha == u8::MAX {
        return [color[0], color[1], color[2], u8::MAX];
    }
    let source_alpha = u32::from(source[3]);
    let mask_alpha = u32::from(alpha);
    let inverse_mask_alpha = u32::from(u8::MAX) - mask_alpha;
    let output_alpha = mask_alpha
        + (source_alpha * inverse_mask_alpha + u32::from(u8::MAX) / 2) / u32::from(u8::MAX);
    if output_alpha == 0 {
        return [source[0], source[1], source[2], 0];
    }
    let output_color: [u8; 3] = std::array::from_fn(|channel| {
        let premultiplied = u32::from(color[channel]) * mask_alpha * u32::from(u8::MAX)
            + u32::from(source[channel]) * source_alpha * inverse_mask_alpha;
        ((premultiplied + output_alpha * u32::from(u8::MAX) / 2)
            / (output_alpha * u32::from(u8::MAX))) as u8
    });
    [
        output_color[0],
        output_color[1],
        output_color[2],
        output_alpha as u8,
    ]
}

fn validate_masks(masks: &[RedactionRect], width: u32, height: u32) -> StitchResult<()> {
    for mask in masks {
        if mask.w == 0 || mask.h == 0 {
            return Err(StitchError::Export("遮罩区域不能为空".into()));
        }
        let right = mask.x.saturating_add(mask.w);
        let bottom = mask.y.saturating_add(mask.h);
        if mask.x >= width || mask.y >= height || right > width || bottom > height {
            return Err(StitchError::Export(format!(
                "遮罩区域超出图片范围: x={}, y={}, w={}, h={}, image={}x{}",
                mask.x, mask.y, mask.w, mask.h, width, height
            )));
        }
    }
    Ok(())
}

fn validate_blur_strengths(masks: &[RedactionRect]) -> StitchResult<()> {
    if let Some(mask) = masks.iter().find(|mask| {
        mask.style == RedactionStyle::Blur && !validate_blur_strength(mask.blur_strength)
    }) {
        return Err(StitchError::Export(format!(
            "模糊程度无效: {}，范围应为 1 到 32",
            mask.blur_strength
        )));
    }
    Ok(())
}

fn validate_pixel_sizes(masks: &[RedactionRect]) -> StitchResult<()> {
    if let Some(mask) = masks.iter().find(|mask| {
        mask.style == RedactionStyle::Pixelate
            && !(MIN_PIXEL_SIZE..=MAX_PIXEL_SIZE).contains(&mask.pixel_size)
    }) {
        return Err(StitchError::Export(format!(
            "马赛克块大小无效: {}，范围应为 {} 到 {}",
            mask.pixel_size, MIN_PIXEL_SIZE, MAX_PIXEL_SIZE
        )));
    }
    Ok(())
}

#[cfg(test)]
#[path = "redaction/tests.rs"]
mod tests;
