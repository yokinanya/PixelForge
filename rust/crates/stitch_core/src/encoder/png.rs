use std::io::Write;

use flate2::write::ZlibEncoder;
use flate2::Compression;

use super::RowSink;
use crate::error::{StitchError, StitchResult};
/// Target size of each IDAT chunk written to the PNG stream.
const IDAT_CHUNK_LIMIT: usize = 64 * 1024;

/// Wraps a `png::Writer` and splits a byte stream into IDAT chunks.
struct IdatWriter<W: Write> {
    png: png::Writer<W>,
    buf: Vec<u8>,
}

impl<W: Write> IdatWriter<W> {
    fn flush_chunk(&mut self) -> Result<(), StitchError> {
        if self.buf.is_empty() {
            return Ok(());
        }
        let data = std::mem::take(&mut self.buf);
        self.png
            .write_chunk(png::chunk::IDAT, &data)
            .map_err(|e| StitchError::Export(format!("PNG IDAT 写入失败: {e}")))
    }
}

impl<W: Write> Write for IdatWriter<W> {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        self.buf.extend_from_slice(data);
        if self.buf.len() >= IDAT_CHUNK_LIMIT {
            self.flush_chunk().map_err(std::io::Error::other)?;
        }
        Ok(data.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        // Buffered; flushed by `finish`.
        Ok(())
    }
}

/// Streaming PNG encoder (RGB8, filter 0, incremental deflate).
pub(super) struct PngSink<W: Write> {
    zlib: ZlibEncoder<IdatWriter<W>>,
    rows_written: u32,
    height: u32,
    row_bytes: usize,
}

impl<W: Write> PngSink<W> {
    pub(super) fn new(writer: W, width: u32, height: u32) -> StitchResult<Self> {
        Self::new_with_color(writer, width, height, png::ColorType::Rgb)
    }

    pub(super) fn new_rgba(writer: W, width: u32, height: u32) -> StitchResult<Self> {
        Self::new_with_color(writer, width, height, png::ColorType::Rgba)
    }

    fn new_with_color(
        writer: W,
        width: u32,
        height: u32,
        color: png::ColorType,
    ) -> StitchResult<Self> {
        let channels = match color {
            png::ColorType::Rgb => super::RGB_BYTES_PER_PIXEL as usize,
            png::ColorType::Rgba => super::RGBA_BYTES_PER_PIXEL as usize,
            _ => {
                return Err(StitchError::Export("PNG sink 只接受 RGB 或 RGBA 行".into()));
            }
        };
        let mut encoder = png::Encoder::new(writer, width, height);
        encoder.set_color(color);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_filter(png::FilterType::NoFilter);
        let png = encoder
            .write_header()
            .map_err(|e| StitchError::Export(format!("PNG 头部写入失败: {e}")))?;
        let idat = IdatWriter {
            png,
            buf: Vec::new(),
        };
        let zlib = ZlibEncoder::new(idat, Compression::default());
        Ok(Self {
            zlib,
            rows_written: 0,
            height,
            row_bytes: (width as usize)
                .checked_mul(channels)
                .ok_or_else(|| StitchError::Export("PNG 行宽计算溢出".into()))?,
        })
    }
}

impl<W: Write> RowSink for PngSink<W> {
    fn write_row(&mut self, rgb: &[u8]) -> StitchResult<()> {
        if rgb.len() != self.row_bytes {
            return Err(StitchError::Export(format!(
                "PNG 行宽不匹配: 收到 {} 字节, 期望 {}",
                rgb.len(),
                self.row_bytes
            )));
        }
        if self.rows_written >= self.height {
            return Err(StitchError::Export("PNG 行数超出预期".into()));
        }
        // Scanline filter byte (0 = none) precedes the row data.
        self.zlib
            .write_all(&[0])
            .map_err(|e| StitchError::Export(format!("PNG 写入失败: {e}")))?;
        self.zlib
            .write_all(rgb)
            .map_err(|e| StitchError::Export(format!("PNG 写入失败: {e}")))?;
        self.rows_written += 1;
        Ok(())
    }

    fn finish(self: Box<Self>) -> StitchResult<()> {
        let Self {
            zlib,
            rows_written,
            height,
            ..
        } = *self;
        if rows_written != height {
            return Err(StitchError::Export(format!(
                "PNG 行数不匹配: 收到 {rows_written} 行, 期望 {height} 行"
            )));
        }
        let mut idat = zlib
            .finish()
            .map_err(|e| StitchError::Export(format!("PNG 压缩失败: {e}")))?;
        idat.flush_chunk()?;
        idat.png
            .finish()
            .map_err(|e| StitchError::Export(format!("PNG 收尾失败: {e}")))
    }
}
