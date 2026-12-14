//! Streaming solid and blurred redaction for one source image.

use std::path::Path;

use crate::encoder::{
    buffered_output_bytes, buffered_rgba_output_bytes, ensure_pipeline_budget, open_rgba_sink,
    open_sink, paths_alias, write_atomic, ExportFormat, RowSink,
};
use crate::error::{StitchError, StitchResult};
use crate::image::PixelImage;

mod blur;
use blur::{blur_strip, blur_working_bytes, validate_blur_strength, BlurredRows, BLUR_STRIP_ROWS};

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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RedactionStyle {
    Solid,
    Blur,
}

/// Re-encode an image with solid or blurred rectangular masks.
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
    ensure_pipeline_budget(
        source_bytes
            .saturating_add(blur_bytes)
            .saturating_add(buffered_bytes),
        "打码导出",
    )?;
    let image = PixelImage::load(source, info.has_alpha)?;
    let (width, height) = (image.width(), image.height());
    validate_masks(masks, width, height)?;
    validate_blur_strengths(masks)?;
    let colors = resolve_mask_colors(&image, masks);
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
    format: ExportFormat,
    preserve_alpha: bool,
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
                average_color(image, mask)
            } else {
                mask.color
            }
        })
        .collect()
}

fn average_color(image: &PixelImage, mask: &RedactionRect) -> [u8; 3] {
    let mut sum = [0u64; 3];
    for y in mask.y..mask.y + mask.h {
        for x in mask.x..mask.x + mask.w {
            let pixel = image.pixel(x, y);
            for channel in 0..3 {
                sum[channel] += u64::from(pixel[channel]);
            }
        }
    }
    let count = u64::from(mask.w) * u64::from(mask.h);
    [
        (sum[0] / count) as u8,
        (sum[1] / count) as u8,
        (sum[2] / count) as u8,
    ]
}

/// Resolve the adaptive solid colors for a batch of regions using the same
/// oriented pixels and averaging logic as the export path.
pub fn average_mask_colors(source: &Path, masks: &[RedactionRect]) -> StitchResult<Vec<[u8; 3]>> {
    let image = PixelImage::load(source, false)?;
    validate_masks(masks, image.width(), image.height())?;
    Ok(masks
        .iter()
        .map(|mask| average_color(&image, mask))
        .collect())
}

fn apply_mask_to_row(
    row: &mut [u8],
    y: u32,
    mask: &RedactionRect,
    color: [u8; 3],
    blurred: Option<&BlurredRows>,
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
            "模糊程度无效: {}，范围应为 1 到 16",
            mask.blur_strength
        )));
    }
    Ok(())
}

#[cfg(test)]
#[path = "redaction/tests.rs"]
mod tests;
