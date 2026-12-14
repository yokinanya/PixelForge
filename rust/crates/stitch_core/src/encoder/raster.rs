use std::io::Write;

use image::RgbImage;

use super::{RowSink, JPEG_MAX_DIMENSION};
use crate::error::{StitchError, StitchResult};
/// JPEG encoder: buffers rows, encodes once at the end.
pub(super) struct JpegSink<W: Write> {
    image: RgbImage,
    writer: Option<W>,
    quality: u8,
    width: u32,
    height: u32,
    rows_written: u32,
}

impl<W: Write> JpegSink<W> {
    pub(super) fn new(writer: W, width: u32, height: u32, quality: u8) -> StitchResult<Self> {
        if width > JPEG_MAX_DIMENSION || height > JPEG_MAX_DIMENSION {
            return Err(StitchError::Export(format!(
                "JPEG 尺寸不能超过 {JPEG_MAX_DIMENSION} 像素: {width}x{height}"
            )));
        }
        Ok(Self {
            image: RgbImage::new(width, height),
            writer: Some(writer),
            quality,
            width,
            height,
            rows_written: 0,
        })
    }
}

impl<W: Write> RowSink for JpegSink<W> {
    fn write_row(&mut self, rgb: &[u8]) -> StitchResult<()> {
        let expected = (self.width * 3) as usize;
        if rgb.len() != expected {
            return Err(StitchError::Export(format!(
                "JPEG 行宽不匹配: 收到 {} 字节, 期望 {}",
                rgb.len(),
                expected
            )));
        }
        if self.rows_written >= self.height {
            return Err(StitchError::Export("JPEG 行数超出预期".into()));
        }
        let raw = self.image.as_mut();
        let start = (self.rows_written as usize) * (self.width as usize) * 3;
        let end = start + rgb.len();
        raw[start..end].copy_from_slice(rgb);
        self.rows_written += 1;
        Ok(())
    }

    fn finish(self: Box<Self>) -> StitchResult<()> {
        let Self {
            image,
            writer,
            quality,
            width,
            rows_written,
            height,
            ..
        } = *self;
        if rows_written != height {
            return Err(StitchError::Export(format!(
                "JPEG 行数不匹配: 收到 {rows_written} 行, 期望 {height} 行"
            )));
        }
        let writer = writer.expect("writer present until finish");
        let encoder = jpeg_encoder::Encoder::new(writer, quality);
        encoder
            .encode(
                image.as_raw(),
                width as u16,
                height as u16,
                jpeg_encoder::ColorType::Rgb,
            )
            .map_err(|e| StitchError::Export(format!("JPEG 编码失败: {e}")))
    }
}

/// Lossless WebP encoder: buffers rows, then encodes the complete image.
pub(super) struct WebpSink<W: Write> {
    image: RgbImage,
    writer: Option<W>,
    width: u32,
    height: u32,
    rows_written: u32,
}

impl<W: Write> WebpSink<W> {
    pub(super) fn new(writer: W, width: u32, height: u32) -> StitchResult<Self> {
        Ok(Self {
            image: RgbImage::new(width, height),
            writer: Some(writer),
            width,
            height,
            rows_written: 0,
        })
    }
}

impl<W: Write> RowSink for WebpSink<W> {
    fn write_row(&mut self, rgb: &[u8]) -> StitchResult<()> {
        let expected = (self.width * 3) as usize;
        if rgb.len() != expected {
            return Err(StitchError::Export(format!(
                "WebP 行宽不匹配: 收到 {} 字节, 期望 {}",
                rgb.len(),
                expected
            )));
        }
        if self.rows_written >= self.height {
            return Err(StitchError::Export("WebP 行数超出预期".into()));
        }
        let raw = self.image.as_mut();
        let start = (self.rows_written as usize) * (self.width as usize) * 3;
        let end = start + rgb.len();
        raw[start..end].copy_from_slice(rgb);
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
        let writer = writer.expect("writer present until finish");
        image::codecs::webp::WebPEncoder::new_lossless(writer)
            .encode(
                image.as_raw(),
                width,
                height,
                image::ExtendedColorType::Rgb8,
            )
            .map_err(|e| StitchError::Export(format!("WebP 编码失败: {e}")))
    }
}
