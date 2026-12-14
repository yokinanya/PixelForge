//! Row-wise image encoders used by the streaming composer.
//!
//! The PNG encoder is fully streaming: scanlines are deflated incrementally
//! and flushed into multiple IDAT chunks, so peak memory stays bounded by the
//! block buffer. The JPEG encoder buffers rows and encodes once at the end
//! (JPEG has no scanline API in the pure-Rust encoder); use PNG for very
//! long outputs.

use std::fs::{self, File};
use std::io::BufWriter;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::error::{StitchError, StitchResult};

mod png;
mod raster;
mod rgba;

use png::PngSink;
use raster::{JpegSink, WebpSink};
pub use rgba::open_rgba_sink;

const JPEG_MAX_DIMENSION: u32 = u16::MAX as u32;
pub(crate) const MAX_PIPELINE_BYTES: u64 = 192 * 1024 * 1024;
const MAX_BUFFERED_OUTPUT_BYTES: u64 = 96 * 1024 * 1024;
const RGB_BYTES_PER_PIXEL: u64 = 3;
const RGBA_BYTES_PER_PIXEL: u64 = 4;
const TEMP_FILE_PREFIX: &str = ".pixelforge-export";
static TEMP_FILE_SEQUENCE: AtomicU64 = AtomicU64::new(0);

/// Export image format.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ExportFormat {
    Png,
    Jpeg { quality: u8 },
    Webp,
}

/// A sink that consumes one packed image row at a time.
pub trait RowSink {
    /// Write one RGB or RGBA row, according to the sink selected for output.
    /// Called in top-to-bottom order, exactly `height` times.
    fn write_row(&mut self, row: &[u8]) -> StitchResult<()>;
    /// Finish the stream (flush, finalize) and report the output path.
    fn finish(self: Box<Self>) -> StitchResult<()>;
}

/// Create the right sink for `format` writing to `path` with `width`/`height`.
pub fn open_sink(
    format: ExportFormat,
    path: &Path,
    width: u32,
    height: u32,
) -> StitchResult<Box<dyn RowSink>> {
    validate_output_format(format, width, height)?;
    let writer = create_output_writer(path)?;
    match format {
        ExportFormat::Png => Ok(Box::new(PngSink::new(writer, width, height)?)),
        ExportFormat::Jpeg { quality } => {
            Ok(Box::new(JpegSink::new(writer, width, height, quality)?))
        }
        ExportFormat::Webp => Ok(Box::new(WebpSink::new(writer, width, height)?)),
    }
}

fn create_output_writer(path: &Path) -> StitchResult<BufWriter<File>> {
    let file = File::create(path).map_err(|error| {
        StitchError::Export(format!("无法创建文件 {}: {error}", path.display()))
    })?;
    Ok(BufWriter::new(file))
}

pub(crate) fn buffered_output_bytes(
    format: ExportFormat,
    width: u32,
    height: u32,
) -> StitchResult<u64> {
    validate_output_format(format, width, height)?;
    match format {
        ExportFormat::Png => Ok(0),
        ExportFormat::Jpeg { .. } | ExportFormat::Webp => {
            let bytes = rgb_bytes(width, height)?;
            if bytes > MAX_BUFFERED_OUTPUT_BYTES {
                return Err(StitchError::Export(format!(
                    "{} 输出需要缓存整图，内存需求 {} bytes，超过上限 {} bytes",
                    format_name(format),
                    bytes,
                    MAX_BUFFERED_OUTPUT_BYTES
                )));
            }
            Ok(bytes)
        }
    }
}

pub(crate) fn buffered_rgba_output_bytes(
    format: ExportFormat,
    width: u32,
    height: u32,
) -> StitchResult<u64> {
    validate_output_format(format, width, height)?;
    match format {
        ExportFormat::Png => Ok(0),
        ExportFormat::Webp => {
            let bytes = rgba_bytes(width, height)?;
            let max_rgba_bytes =
                MAX_BUFFERED_OUTPUT_BYTES / RGB_BYTES_PER_PIXEL * RGBA_BYTES_PER_PIXEL;
            if bytes > max_rgba_bytes {
                return Err(StitchError::Export(format!(
                    "WebP 输出需要缓存整图，内存需求 {} bytes，超过上限 {} bytes",
                    bytes, max_rgba_bytes
                )));
            }
            Ok(bytes)
        }
        ExportFormat::Jpeg { .. } => buffered_output_bytes(format, width, height),
    }
}

pub(crate) fn ensure_pipeline_budget(bytes: u64, operation: &str) -> StitchResult<()> {
    if bytes > MAX_PIPELINE_BYTES {
        return Err(StitchError::Export(format!(
            "{operation} 内存需求过大: {} bytes，超过上限 {} bytes",
            bytes, MAX_PIPELINE_BYTES
        )));
    }
    Ok(())
}

pub(crate) fn paths_alias(first: &Path, second: &Path) -> StitchResult<bool> {
    let first = comparable_path(first)?;
    let second = comparable_path(second)?;
    #[cfg(windows)]
    return Ok(first
        .to_string_lossy()
        .eq_ignore_ascii_case(&second.to_string_lossy()));
    #[cfg(not(windows))]
    Ok(first == second)
}

pub(crate) fn write_atomic<T>(
    output: &Path,
    write: impl FnOnce(&Path) -> StitchResult<T>,
) -> StitchResult<T> {
    let temporary = temporary_output_path(output);
    match write(&temporary) {
        Ok(value) => match finalize_output(&temporary, output) {
            Ok(()) => Ok(value),
            Err(error) => match remove_temporary(&temporary) {
                Ok(()) => Err(error),
                Err(cleanup) => Err(combine_export_errors(error, cleanup)),
            },
        },
        Err(error) => match remove_temporary(&temporary) {
            Ok(()) => Err(error),
            Err(cleanup) => Err(combine_export_errors(error, cleanup)),
        },
    }
}

fn validate_output_format(format: ExportFormat, width: u32, height: u32) -> StitchResult<()> {
    if width == 0 || height == 0 {
        return Err(StitchError::Export("输出尺寸不能为 0".into()));
    }
    if let ExportFormat::Jpeg { quality } = format {
        if !(1..=100).contains(&quality) {
            return Err(StitchError::Export(format!(
                "JPEG 质量必须在 1 到 100 之间: {quality}"
            )));
        }
        if width > JPEG_MAX_DIMENSION || height > JPEG_MAX_DIMENSION {
            return Err(StitchError::Export(format!(
                "JPEG 尺寸不能超过 {JPEG_MAX_DIMENSION} 像素: {width}x{height}"
            )));
        }
    }
    Ok(())
}

fn rgb_bytes(width: u32, height: u32) -> StitchResult<u64> {
    u64::from(width)
        .checked_mul(u64::from(height))
        .and_then(|pixels| pixels.checked_mul(RGB_BYTES_PER_PIXEL))
        .ok_or_else(|| StitchError::Export("输出尺寸计算溢出".into()))
}

fn rgba_bytes(width: u32, height: u32) -> StitchResult<u64> {
    u64::from(width)
        .checked_mul(u64::from(height))
        .and_then(|pixels| pixels.checked_mul(RGBA_BYTES_PER_PIXEL))
        .ok_or_else(|| StitchError::Export("输出尺寸计算溢出".into()))
}

fn format_name(format: ExportFormat) -> &'static str {
    match format {
        ExportFormat::Png => "PNG",
        ExportFormat::Jpeg { .. } => "JPEG",
        ExportFormat::Webp => "WebP",
    }
}

fn comparable_path(path: &Path) -> StitchResult<PathBuf> {
    if path.exists() {
        return fs::canonicalize(path)
            .map_err(|e| StitchError::Export(format!("无法解析路径 {}: {e}", path.display())));
    }
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    let file_name = path
        .file_name()
        .ok_or_else(|| StitchError::Export(format!("输出路径无效: {}", path.display())))?;
    let parent = fs::canonicalize(parent)
        .map_err(|e| StitchError::Export(format!("无法解析输出目录 {}: {e}", parent.display())))?;
    Ok(parent.join(file_name))
}

fn temporary_output_path(output: &Path) -> PathBuf {
    let sequence = TEMP_FILE_SEQUENCE.fetch_add(1, Ordering::Relaxed);
    let file_name = output
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("output");
    let temporary_name = format!(
        "{TEMP_FILE_PREFIX}-{file_name}-{}-{sequence}.tmp",
        std::process::id()
    );
    output.with_file_name(temporary_name)
}

fn finalize_output(temporary: &Path, output: &Path) -> StitchResult<()> {
    if output.exists() {
        fs::remove_file(output).map_err(|e| {
            StitchError::Export(format!("无法替换旧输出文件 {}: {e}", output.display()))
        })?;
    }
    fs::rename(temporary, output)
        .map_err(|e| StitchError::Export(format!("无法完成输出文件写入 {}: {e}", output.display())))
}

fn remove_temporary(path: &Path) -> StitchResult<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(StitchError::Export(format!(
            "无法清理临时输出文件 {}: {error}",
            path.display()
        ))),
    }
}

fn combine_export_errors(error: StitchError, cleanup: StitchError) -> StitchError {
    StitchError::Export(format!("{error}; {cleanup}"))
}

#[cfg(test)]
#[path = "encoder/tests.rs"]
mod tests;
