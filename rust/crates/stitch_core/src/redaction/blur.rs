//! Bounded-memory Gaussian blur in premultiplied RGBA space.

use image::{imageops, RgbImage, Rgba, RgbaImage};

use crate::image::{ImageInfo, PixelImage};

const MIN_SIGMA: f32 = 1.0;
const MAX_SIGMA: f32 = 32.0;
pub(super) const BLUR_STRIP_ROWS: u32 = 64;
const BYTE_BUFFERS: u64 = 2;
const FLOAT_BUFFERS: u64 = 2;

pub(super) struct BlurredRows {
    start: u32,
    image: PixelImage,
}

impl BlurredRows {
    pub(super) fn pixel(&self, x: u32, y: u32) -> [u8; 4] {
        self.image.pixel(x, y - self.start)
    }
}

pub(super) fn validate_blur_strength(strength: f32) -> bool {
    strength.is_finite() && (MIN_SIGMA..=MAX_SIGMA).contains(&strength)
}

pub(super) fn blur_radius(sigma: f32) -> u32 {
    let radius = (sigma * 3.0).ceil() as u32;
    radius.max(1)
}

pub(super) fn blur_strip(image: &PixelImage, start: u32, end: u32, sigma: f32) -> BlurredRows {
    let radius = blur_radius(sigma);
    let first = start.saturating_sub(radius);
    let last = end.saturating_add(radius).min(image.height());
    let blurred = match image {
        PixelImage::Rgb(source) => {
            let strip: RgbImage =
                imageops::crop_imm(source, 0, first, source.width(), last - first).to_image();
            PixelImage::Rgb(imageops::blur(&strip, sigma))
        }
        PixelImage::Rgba(source) => {
            let premultiplied = premultiply_alpha(source, first, last);
            let mut result = imageops::blur(&premultiplied, sigma);
            unpremultiply_alpha(&mut result);
            PixelImage::Rgba(result)
        }
    };
    BlurredRows {
        start: first,
        image: blurred,
    }
}

pub(super) fn blur_working_bytes(info: &ImageInfo, sigma: f32) -> u64 {
    let radius = blur_radius(sigma);
    let rows = info.height.min(BLUR_STRIP_ROWS + radius * 2);
    let pixels = u64::from(info.width).saturating_mul(u64::from(rows));
    let channels = if info.has_alpha { 4 } else { 3 };
    let image_copies = BYTE_BUFFERS * channels;
    let float_scratch = FLOAT_BUFFERS * channels * std::mem::size_of::<f32>() as u64;
    pixels.saturating_mul(image_copies + float_scratch)
}

fn premultiply_alpha(image: &RgbaImage, first: u32, last: u32) -> RgbaImage {
    RgbaImage::from_fn(image.width(), last - first, |x, y| {
        let [red, green, blue, alpha] = image.get_pixel(x, y + first).0;
        let alpha = u32::from(alpha);
        let premultiply = |channel: u8| {
            ((u32::from(channel) * alpha + u32::from(u8::MAX) / 2) / u32::from(u8::MAX)) as u8
        };
        Rgba([
            premultiply(red),
            premultiply(green),
            premultiply(blue),
            alpha as u8,
        ])
    })
}

fn unpremultiply_alpha(image: &mut RgbaImage) {
    for pixel in image.pixels_mut() {
        let alpha = u32::from(pixel[3]);
        if alpha == 0 {
            pixel.0 = [0, 0, 0, 0];
            continue;
        }
        for channel in &mut pixel.0[..3] {
            *channel = ((u32::from(*channel) * u32::from(u8::MAX) + alpha / 2) / alpha)
                .min(u32::from(u8::MAX)) as u8;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::Rgb;

    #[test]
    fn rgb_and_opaque_rgba_strips_match_pixel_for_pixel() {
        let rgb = RgbImage::from_fn(12, 150, |x, y| {
            Rgb([(x * 17) as u8, y as u8, 255 - y as u8])
        });
        let rgba = RgbaImage::from_fn(rgb.width(), rgb.height(), |x, y| {
            let [red, green, blue] = rgb.get_pixel(x, y).0;
            Rgba([red, green, blue, u8::MAX])
        });
        let rgb = PixelImage::Rgb(rgb);
        let rgba = PixelImage::Rgba(rgba);

        for sigma in [1.0, 4.0, 8.0, 16.0] {
            for start in (0..rgb.height()).step_by(BLUR_STRIP_ROWS as usize) {
                let end = (start + BLUR_STRIP_ROWS).min(rgb.height());
                let rgb_strip = blur_strip(&rgb, start, end, sigma);
                let rgba_strip = blur_strip(&rgba, start, end, sigma);
                for y in start..end {
                    for x in 0..rgb.width() {
                        assert_eq!(rgb_strip.pixel(x, y), rgba_strip.pixel(x, y));
                    }
                }
            }
        }
    }

    #[test]
    fn strips_match_full_image_blur_across_edges_and_transparency() {
        let image = RgbaImage::from_fn(12, 150, |x, y| {
            Rgba([(x * 17) as u8, y as u8, 255 - y as u8, (x * 19 + y) as u8])
        });
        for sigma in [1.0, 4.0, 8.0, 16.0] {
            let source = premultiply_alpha(&image, 0, image.height());
            let mut expected = imageops::blur(&source, sigma);
            unpremultiply_alpha(&mut expected);
            let source = PixelImage::Rgba(image.clone());
            for start in (0..source.height()).step_by(BLUR_STRIP_ROWS as usize) {
                let end = (start + BLUR_STRIP_ROWS).min(source.height());
                let strip = blur_strip(&source, start, end, sigma);
                for y in start..end {
                    for x in 0..source.width() {
                        assert_eq!(strip.pixel(x, y), expected.get_pixel(x, y).0);
                    }
                }
            }
        }
    }
}
