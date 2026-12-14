//! Streaming composition from oriented source images.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

pub use crate::compose_layout::{build_plan, ComposeConfig, ComposePlan, SeamEntry};
use crate::compose_layout::{map_row, source_row_for_output};
use crate::encoder::{
    buffered_output_bytes, buffered_rgba_output_bytes, ensure_pipeline_budget, open_rgba_sink,
    open_sink, paths_alias, write_atomic, ExportFormat,
};
use crate::error::{StitchError, StitchResult};
use crate::image::PixelImage;

/// Number of output rows processed per block.
const BLOCK_ROWS: u32 = 128;
/// Decode the images needed by one output block.
fn decode_needed(
    paths: &[PathBuf],
    needed: &HashSet<usize>,
    preserve_alpha: bool,
) -> StitchResult<std::collections::HashMap<usize, PixelImage>> {
    let mut out = std::collections::HashMap::with_capacity(needed.len());
    for &i in needed {
        let img = PixelImage::load(&paths[i], preserve_alpha)?;
        out.insert(i, img);
    }
    Ok(out)
}

/// Assemble a single output row from the decoded sources.
fn assemble_row(
    plan: &ComposePlan,
    imgs: &std::collections::HashMap<usize, PixelImage>,
    source_y: u32,
) -> StitchResult<Vec<u8>> {
    let (k, local_y) = map_row(plan, source_y)?;
    let img = imgs
        .get(&k)
        .ok_or_else(|| StitchError::Internal(format!("合成图片 {} 未加载", k + 1)))?;
    let channels = img.channels();
    let row_width = (img.width() as usize)
        .checked_mul(channels)
        .ok_or_else(|| StitchError::Internal("合成行宽计算溢出".into()))?;
    let row_start = (local_y as usize)
        .checked_mul(row_width)
        .ok_or_else(|| StitchError::Internal("合成行偏移计算溢出".into()))?;
    let row_end = row_start
        .checked_add(row_width)
        .ok_or_else(|| StitchError::Internal("合成行结束位置溢出".into()))?;
    let row = img.as_raw().get(row_start..row_end).ok_or_else(|| {
        StitchError::Internal(format!(
            "合成行超出图片范围: image={}, row={}, height={}",
            k + 1,
            local_y,
            img.height()
        ))
    })?;
    if plan.width == plan.source_width && plan.x_offsets[k] == 0 {
        return Ok(row.to_vec());
    }
    let mut output = vec![0u8; plan.width as usize * channels];
    for x in 0..plan.width {
        let source_canvas_x = ((u64::from(x) * u64::from(plan.scale_denominator)
            + u64::from(plan.scale_numerator / 2))
            / u64::from(plan.scale_numerator)) as i64;
        // Keep the established source-width canvas and crop drift at its edge.
        let source_x =
            (source_canvas_x - plan.x_offsets[k]).clamp(0, img.width().saturating_sub(1) as i64);
        let source_start = source_x as usize * channels;
        let output_start = x as usize * channels;
        output[output_start..output_start + channels]
            .copy_from_slice(&row[source_start..source_start + channels]);
    }
    Ok(output)
}

/// Export the stitched image to `out_path`, calling `progress(done, total)`
/// after each block.
pub fn compose_to_file(
    paths: &[PathBuf],
    config: &ComposeConfig,
    out_path: &Path,
    mut progress: impl FnMut(u64, u64),
) -> StitchResult<()> {
    for path in paths {
        if paths_alias(path, out_path)? {
            return Err(StitchError::Export("输入文件和输出文件不能相同".into()));
        }
    }
    write_atomic(out_path, |temporary| {
        compose_to_path(&ComposeTask { paths, config }, temporary, &mut progress)
    })
}

struct ComposeTask<'a> {
    paths: &'a [PathBuf],
    config: &'a ComposeConfig,
}

struct PreparedPlan {
    infos: Vec<crate::image::ImageInfo>,
    plan: ComposePlan,
}

struct RowContext<'a> {
    task: &'a ComposeTask<'a>,
    prepared: &'a PreparedPlan,
    buffered_bytes: u64,
    preserve_alpha: bool,
}

fn compose_to_path(
    task: &ComposeTask<'_>,
    out_path: &Path,
    progress: &mut impl FnMut(u64, u64),
) -> StitchResult<()> {
    let prepared = prepare_plan(task)?;
    let format = task.config.format;
    let plan = &prepared.plan;
    let preserve_alpha = prepared.infos.iter().any(|info| info.has_alpha);
    let buffered_bytes = if preserve_alpha {
        buffered_rgba_output_bytes(format, plan.width, plan.height)?
    } else {
        buffered_output_bytes(format, plan.width, plan.height)?
    };
    ensure_pipeline_budget(buffered_bytes, "拼接导出")?;
    let sink = match format {
        ExportFormat::Jpeg { .. } => open_sink(format, out_path, plan.width, plan.height)?,
        ExportFormat::Png | ExportFormat::Webp if preserve_alpha => {
            open_rgba_sink(format, out_path, plan.width, plan.height)?
        }
        ExportFormat::Png | ExportFormat::Webp => {
            open_sink(format, out_path, plan.width, plan.height)?
        }
    };
    let context = RowContext {
        task,
        prepared: &prepared,
        buffered_bytes,
        preserve_alpha,
    };
    write_composed_rows(sink, &context, progress)
}

fn prepare_plan(task: &ComposeTask<'_>) -> StitchResult<PreparedPlan> {
    if task.paths.is_empty() {
        return Err(StitchError::Export("没有可导出的图片".into()));
    }
    let infos: Vec<crate::image::ImageInfo> = task
        .paths
        .iter()
        .map(|path| crate::image::load_info(path))
        .collect::<StitchResult<_>>()?;
    let width = infos[0].width;
    if infos.iter().any(|info| info.width != width) {
        return Err(StitchError::Export("所有图片必须具有相同宽度".into()));
    }
    let heights: Vec<u32> = infos.iter().map(|info| info.height).collect();
    let plan = build_plan(width, &heights, task.config)?;
    validate_seams(&heights, task.config)?;
    Ok(PreparedPlan { infos, plan })
}

fn validate_seams(heights: &[u32], config: &ComposeConfig) -> StitchResult<()> {
    for (index, seam) in config.seams.iter().enumerate() {
        if seam.dy >= heights[index] {
            return Err(StitchError::Export(format!(
                "第 {} 个接缝无效 (dy={} >= 高度 {})",
                index + 1,
                seam.dy,
                heights[index]
            )));
        }
    }
    Ok(())
}

fn write_composed_rows(
    mut sink: Box<dyn crate::encoder::RowSink>,
    context: &RowContext<'_>,
    progress: &mut impl FnMut(u64, u64),
) -> StitchResult<()> {
    let plan = &context.prepared.plan;
    let mut out_y = 0u32;
    let mut images = std::collections::HashMap::new();
    while out_y < plan.height {
        let last_y = out_y + BLOCK_ROWS.min(plan.height - out_y) - 1;
        let first_source = source_row_for_output(plan, out_y);
        let last_source = source_row_for_output(plan, last_y);
        let (first_index, _) = map_row(plan, first_source)?;
        let (last_index, _) = map_row(plan, last_source)?;
        let needed: HashSet<usize> = (first_index..=last_index).collect();
        let source_bytes = needed
            .iter()
            .map(|index| {
                let info = &context.prepared.infos[*index];
                if context.preserve_alpha {
                    crate::image::rgba_size(info)
                } else {
                    crate::image::rgb_size(info)
                }
            })
            .fold(0u64, u64::saturating_add);
        ensure_pipeline_budget(
            source_bytes.saturating_add(context.buffered_bytes),
            "拼接导出",
        )?;
        images.retain(|index, _| needed.contains(index));
        let missing: HashSet<usize> = needed
            .iter()
            .copied()
            .filter(|index| !images.contains_key(index))
            .collect();
        images.extend(decode_needed(
            context.task.paths,
            &missing,
            context.preserve_alpha,
        )?);
        for y in out_y..=last_y {
            let row = assemble_row(plan, &images, source_row_for_output(plan, y))?;
            write_output_row(sink.as_mut(), context, &row)?;
        }
        out_y = last_y + 1;
        progress(u64::from(out_y), u64::from(plan.height));
    }
    sink.finish()
}

fn write_output_row(
    sink: &mut dyn crate::encoder::RowSink,
    context: &RowContext<'_>,
    row: &[u8],
) -> StitchResult<()> {
    if context.preserve_alpha && matches!(context.task.config.format, ExportFormat::Jpeg { .. }) {
        let rgb = crate::image::flatten_rgba_row_to_rgb_white(row)?;
        sink.write_row(&rgb)
    } else {
        sink.write_row(row)
    }
}
#[cfg(test)]
#[path = "compose_tests.rs"]
mod tests;
