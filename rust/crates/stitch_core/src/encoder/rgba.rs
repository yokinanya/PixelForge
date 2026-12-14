//! RGBA output sinks used when source transparency must be retained.

use std::io::Write;
use std::path::Path;

use image::RgbaImage;

use crate::encoder::{
    create_output_writer, validate_output_format, ExportFormat, PngSink, RowSink,
};
use crate::error::{StitchError, StitchResult};

/// Create an RGBA sink for formats that support alpha.
pub fn open_rgba_sink(
    format: ExportFormat,
    path: &Path,
    width: u32,
    height: u32,
) -> StitchResult<Box<dyn RowSink>> {
    if matches!(format, ExportFormat::Jpeg { .. }) {
        return Err(StitchError::Export(
            "JPEG 不支持透明通道；请先指定合成背景色".into(),
        ));
    }
    validate_output_format(format, width, height)?;
    let writer = create_output_writer(path)?;
    match format {
        ExportFormat::Png => Ok(Box::new(PngSink::new_rgba(writer, width, height)?)),
        ExportFormat::Webp => Ok(Box::new(RgbaWebpSink::new(writer, width, height))),
        ExportFormat::Jpeg { .. } => Err(StitchError::Export(
            "JPEG 不支持透明通道；请先指定合成背景色".into(),
        )),
    }
}

struct RgbaWebpSink<W: Write> {
    image: RgbaImage,
    writer: Option<W>,
    width: u32,
    height: u32,
    rows_written: u32,
}

impl<W: Write> RgbaWebpSink<W> {
    fn new(writer: W, width: u32, height: u32) -> Self {
        Self {
            image: RgbaImage::new(width, height),
            writer: Some(writer),
            width,
            height,
            rows_written: 0,
        }
    }
}

impl<W: Write> RowSink for RgbaWebpSink<W> {
    fn write_row(&mut self, rgba: &[u8]) -> StitchResult<()> {
        let expected = (self.width as usize)
            .checked_mul(4)
            .ok_or_else(|| StitchError::Export("WebP 行宽计算溢出".into()))?;
        if rgba.len() != expected {
            return Err(StitchError::Export(format!(
                "WebP RGBA 行宽不匹配: 收到 {} 字节, 期望 {expected}",
                rgba.len()
            )));
        }
        if self.rows_written >= self.height {
            return Err(StitchError::Export("WebP 行数超出预期".into()));
        }
        let row_bytes = expected;
        let start = self.rows_written as usize * row_bytes;
        self.image.as_mut()[start..start + row_bytes].copy_from_slice(rgba);
        self.rows_written += 1;
        Ok(())
    }

    fn finish(self: Box<Self>) -> StitchResult<()> {
        let Self {
            image,
            writer,
            width,
            height,
            rows_written,
        } = *self;
        if rows_written != height {
            return Err(StitchError::Export(format!(
                "WebP 行数不匹配: 收到 {rows_written} 行, 期望 {height} 行"
            )));
        }
        image::codecs::webp::WebPEncoder::new_lossless(writer.expect("writer present until finish"))
            .encode(
                image.as_raw(),
                width,
                height,
                image::ExtendedColorType::Rgba8,
            )
            .map_err(|error| StitchError::Export(format!("WebP 编码失败: {error}")))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_path(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!("pixelforge_rgba_{}_{}", std::process::id(), name))
    }

    fn encode_roundtrip(path: &Path, format: ExportFormat) {
        let mut sink = open_rgba_sink(format, path, 2, 1).unwrap();
        sink.write_row(&[50, 60, 70, 0, 10, 20, 30, 128]).unwrap();
        sink.finish().unwrap();
        let result = image::open(path).unwrap().into_rgba8();
        assert_eq!(result.dimensions(), (2, 1));
        assert_eq!(result.get_pixel(0, 0).0, [50, 60, 70, 0]);
        assert_eq!(result.get_pixel(1, 0).0, [10, 20, 30, 128]);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn png_sink_preserves_rgba_rows() {
        encode_roundtrip(&temp_path("roundtrip.png"), ExportFormat::Png);
    }

    #[test]
    fn webp_sink_preserves_rgba_rows() {
        encode_roundtrip(&temp_path("roundtrip.webp"), ExportFormat::Webp);
    }

    #[test]
    fn rgba_sink_rejects_jpeg_before_creating_output() {
        let path = temp_path("invalid.jpg");
        let result = open_rgba_sink(ExportFormat::Jpeg { quality: 90 }, &path, 1, 1);
        assert!(result.is_err());
        assert!(!path.exists());
    }
}
