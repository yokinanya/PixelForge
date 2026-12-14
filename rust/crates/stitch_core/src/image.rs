//! Image loading, downsampling and luminance extraction.
//!
//! All analysis works on a compact in-memory representation: a grayscale
//! [`LumaImage`] plus an optional gradient magnitude plane. This keeps memory
//! usage low for phone-sized screenshots (typical 1080x2400) while the
//! original images stay on disk and are only decoded lazily during export.

use image::metadata::Orientation;
use image::{DynamicImage, ImageDecoder, ImageFormat, ImageReader, RgbImage, RgbaImage};

use crate::error::{StitchError, StitchResult};

mod animation;
mod pixels;
mod png_orientation;

use animation::{decode_gif_first_frame, decode_png_oriented, decode_webp_first_frame};
pub(crate) use pixels::PixelImage;

const MAX_DECODED_IMAGE_BYTES: u64 = 96 * 1024 * 1024;
const RGB_BYTES_PER_PIXEL: u64 = 3;
const RGBA_BYTES_PER_PIXEL: u64 = 4;

/// A grayscale image with a fixed max side used for analysis.
///
/// Pixels are stored in `u8`, row-major, top-to-bottom.
#[derive(Debug, Clone)]
pub struct LumaImage {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>,
}

impl LumaImage {
    /// Build from raw luminance data. `data.len()` must equal `width * height`.
    pub fn new(width: u32, height: u32, data: Vec<u8>) -> StitchResult<Self> {
        let expected = (width as usize) * (height as usize);
        if data.len() != expected {
            return Err(crate::internal_err!(
                "luma buffer size mismatch: got {}, expected {}",
                data.len(),
                expected
            ));
        }
        Ok(Self {
            width,
            height,
            data,
        })
    }

    /// Look up a pixel with bounds checking.
    #[inline]
    pub fn get(&self, x: u32, y: u32) -> Option<u8> {
        if x < self.width && y < self.height {
            Some(self.data[(y * self.width + x) as usize])
        } else {
            None
        }
    }
}

/// A luminance image plus a Sobel gradient magnitude plane of the same size.
#[derive(Debug, Clone)]
pub struct GradientImage {
    pub luma: LumaImage,
    pub grad: LumaImage,
}

/// Downsample factor applied before overlap search. Kept as a struct so the
/// caller can scale detected offsets back to full resolution.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Scale {
    /// Factor applied to both axes (>= 1).
    pub factor: u32,
}

impl Scale {
    pub const fn identity() -> Self {
        Self { factor: 1 }
    }

    /// Map a coordinate in downsampled space back to original space.
    #[inline]
    pub fn unscale(&self, v: u32) -> u32 {
        v * self.factor
    }
}

/// Image metadata read without decoding pixel data.
#[derive(Debug, Clone, Copy)]
pub struct ImageInfo {
    pub width: u32,
    pub height: u32,
    pub format: ImageFormat,
    pub has_alpha: bool,
}

/// Load metadata only (cheap, used by the session model).
pub fn load_info(path: &std::path::Path) -> StitchResult<ImageInfo> {
    let reader = ImageReader::open(path)
        .map_err(|e| StitchError::Decode(e.to_string()))?
        .with_guessed_format()
        .map_err(|e| StitchError::Decode(e.to_string()))?;
    let format = reader
        .format()
        .ok_or_else(|| StitchError::Decode(format!("无法识别格式: {}", path.display())))?;
    let mut decoder = reader
        .into_decoder()
        .map_err(|e| StitchError::Decode(e.to_string()))?;
    let orientation = decoder
        .orientation()
        .map_err(|e| StitchError::Decode(e.to_string()))?;
    let orientation = if format == ImageFormat::Png && orientation == Orientation::NoTransforms {
        png_orientation::read_orientation(path)?.unwrap_or(orientation)
    } else {
        orientation
    };
    ensure_decode_budget(path, decoder.total_bytes())?;
    let dims = oriented_dimensions(decoder.dimensions(), orientation);
    let has_alpha = decoder.color_type().has_alpha()
        || (format == ImageFormat::WebP && animation::webp_has_animation(path)?);
    Ok(ImageInfo {
        width: dims.0,
        height: dims.1,
        format,
        has_alpha,
    })
}

/// Number of bytes required to hold the decoded image in RGB8.
pub fn rgb_size(info: &ImageInfo) -> u64 {
    (info.width as u64)
        .saturating_mul(info.height as u64)
        .saturating_mul(RGB_BYTES_PER_PIXEL)
}

/// Number of bytes required to hold the oriented image in RGBA8.
pub fn rgba_size(info: &ImageInfo) -> u64 {
    (info.width as u64)
        .saturating_mul(info.height as u64)
        .saturating_mul(RGBA_BYTES_PER_PIXEL)
}

/// Decode an image, orient it upright (EXIF) and convert to grayscale.
pub fn load_luma(path: &std::path::Path) -> StitchResult<LumaImage> {
    let img = decode_oriented(path)?;
    let img = img.into_rgb8();
    Ok(luma_from_rgb(&img))
}

/// Convert an RGB image to luminance using BT.601 weights.
pub fn luma_from_rgb(rgb: &RgbImage) -> LumaImage {
    let (w, h) = rgb.dimensions();
    let mut data = Vec::with_capacity((w * h) as usize);
    for px in rgb.pixels() {
        let (r, g, b) = (px[0] as u32, px[1] as u32, px[2] as u32);
        // BT.601: 0.299 R + 0.587 G + 0.114 B
        let y = (r * 299 + g * 587 + b * 114) / 1000;
        data.push(y as u8);
    }
    LumaImage::new(w, h, data).expect("buffer size matches dimensions")
}

/// Apply a uniform box downsample by `factor` (averaging). The result is
/// rounded up so that the analysis image never loses the bottom rows.
pub fn downsample(src: &LumaImage, factor: u32) -> LumaImage {
    if factor <= 1 {
        return src.clone();
    }
    let w = src.width.div_ceil(factor);
    let h = src.height.div_ceil(factor);
    let mut data = vec![0u8; (w * h) as usize];
    for y in 0..h {
        for x in 0..w {
            let mut sum = 0u32;
            let mut n = 0u32;
            for dy in 0..factor {
                for dx in 0..factor {
                    let sx = x * factor + dx;
                    let sy = y * factor + dy;
                    if let Some(v) = src.get(sx, sy) {
                        sum += v as u32;
                        n += 1;
                    }
                }
            }
            data[(y * w + x) as usize] = (sum / n.max(1)) as u8;
        }
    }
    LumaImage::new(w, h, data).expect("buffer size matches dimensions")
}

/// Compute a Sobel gradient magnitude plane for `luma`.
pub fn sobel(luma: &LumaImage) -> LumaImage {
    let (w, h) = (luma.width, luma.height);
    let mut data = vec![0u8; (w * h) as usize];
    for y in 1..h.saturating_sub(1) {
        for x in 1..w.saturating_sub(1) {
            let gx = luma.get(x + 1, y - 1).unwrap_or(0) as i32
                + 2 * luma.get(x + 1, y).unwrap_or(0) as i32
                + luma.get(x + 1, y + 1).unwrap_or(0) as i32
                - luma.get(x - 1, y - 1).unwrap_or(0) as i32
                - 2 * luma.get(x - 1, y).unwrap_or(0) as i32
                - luma.get(x - 1, y + 1).unwrap_or(0) as i32;
            let gy = luma.get(x - 1, y + 1).unwrap_or(0) as i32
                + 2 * luma.get(x, y + 1).unwrap_or(0) as i32
                + luma.get(x + 1, y + 1).unwrap_or(0) as i32
                - luma.get(x - 1, y - 1).unwrap_or(0) as i32
                - 2 * luma.get(x, y - 1).unwrap_or(0) as i32
                - luma.get(x + 1, y - 1).unwrap_or(0) as i32;
            let mag = ((gx * gx + gy * gy) as f32).sqrt().min(255.0) as u8;
            data[(y * w + x) as usize] = mag;
        }
    }
    LumaImage::new(w, h, data).expect("buffer size matches dimensions")
}

/// Compute the gradient magnitude of a colour image directly (used when the
/// caller already has the decoded RGB image at hand).
pub fn gradient_of(rgb: &RgbImage) -> GradientImage {
    let luma = luma_from_rgb(rgb);
    let grad = sobel(&luma);
    GradientImage { luma, grad }
}

/// Decode a full RGB image (used by fixed-element analysis and export).
pub fn load_rgb(path: &std::path::Path) -> StitchResult<RgbImage> {
    match decode_oriented(path)? {
        DynamicImage::ImageRgb8(rgb) => Ok(rgb),
        other => Ok(other.into_rgb8()),
    }
}

/// Decode a full RGBA image, preserving alpha and applying image orientation.
pub fn load_rgba(path: &std::path::Path) -> StitchResult<RgbaImage> {
    let img = decode_oriented(path)?;
    match img {
        DynamicImage::ImageRgba8(rgba) => Ok(rgba),
        other => Ok(other.into_rgba8()),
    }
}

/// Composite straight-alpha RGBA pixels over white for JPEG output.
pub fn flatten_rgba_to_rgb_white(rgba: &RgbaImage) -> RgbImage {
    let bytes = flatten_rgba_row_to_rgb_white(rgba.as_raw())
        .expect("RgbaImage storage always contains complete pixels");
    RgbImage::from_raw(rgba.width(), rgba.height(), bytes)
        .expect("flattened RGBA dimensions match RGB byte length")
}

/// Composite a packed RGBA row over white, returning packed RGB bytes.
pub fn flatten_rgba_row_to_rgb_white(row: &[u8]) -> StitchResult<Vec<u8>> {
    let rgba_bytes_per_pixel = RGBA_BYTES_PER_PIXEL as usize;
    let rgb_bytes_per_pixel = RGB_BYTES_PER_PIXEL as usize;
    if row.len() % rgba_bytes_per_pixel != 0 {
        return Err(StitchError::Export(
            "RGBA 行字节数不是完整像素的倍数".into(),
        ));
    }
    let mut rgb = Vec::with_capacity(row.len() / rgba_bytes_per_pixel * rgb_bytes_per_pixel);
    for pixel in row.chunks_exact(rgba_bytes_per_pixel) {
        let alpha = u32::from(pixel[rgb_bytes_per_pixel]);
        for channel in &pixel[..rgb_bytes_per_pixel] {
            rgb.push(
                ((u32::from(*channel) * alpha
                    + 255 * (u32::from(u8::MAX) - alpha)
                    + u32::from(u8::MAX) / 2)
                    / u32::from(u8::MAX)) as u8,
            );
        }
    }
    Ok(rgb)
}

fn decode_oriented(path: &std::path::Path) -> StitchResult<DynamicImage> {
    let reader = ImageReader::open(path)
        .map_err(|e| StitchError::Decode(e.to_string()))?
        .with_guessed_format()
        .map_err(|e| StitchError::Decode(e.to_string()))?;
    let format = reader
        .format()
        .ok_or_else(|| StitchError::Decode(format!("无法识别格式: {}", path.display())))?;
    if format == ImageFormat::Png {
        return decode_png_oriented(path);
    }
    if format == ImageFormat::Gif {
        return decode_gif_first_frame(path);
    }
    if format == ImageFormat::WebP {
        return decode_webp_first_frame(path);
    }
    let mut decoder = reader
        .into_decoder()
        .map_err(|e| StitchError::Decode(e.to_string()))?;
    let orientation = decoder
        .orientation()
        .map_err(|e| StitchError::Decode(e.to_string()))?;
    ensure_decode_budget(path, decoder.total_bytes())?;
    let mut image =
        DynamicImage::from_decoder(decoder).map_err(|e| StitchError::Decode(e.to_string()))?;
    image.apply_orientation(orientation);
    Ok(image)
}

fn oriented_dimensions(dimensions: (u32, u32), orientation: Orientation) -> (u32, u32) {
    if matches!(
        orientation,
        Orientation::Rotate90
            | Orientation::Rotate270
            | Orientation::Rotate90FlipH
            | Orientation::Rotate270FlipH
    ) {
        (dimensions.1, dimensions.0)
    } else {
        dimensions
    }
}

fn ensure_decode_budget(path: &std::path::Path, bytes: u64) -> StitchResult<()> {
    if bytes > MAX_DECODED_IMAGE_BYTES {
        return Err(StitchError::InvalidImage(format!(
            "图片解码内存需求过大: {} bytes，上限 {} bytes ({})",
            bytes,
            MAX_DECODED_IMAGE_BYTES,
            path.display()
        )));
    }
    Ok(())
}

#[cfg(test)]
#[path = "image/tests.rs"]
mod tests;
