//! First-frame decoding for PNG, GIF and WebP.

use std::fs::File;
use std::io::BufReader;

use image::metadata::Orientation;
use image::{AnimationDecoder, DynamicImage, ImageDecoder};

use super::{ensure_decode_budget, png_orientation};
use crate::error::{StitchError, StitchResult};

pub(super) fn webp_has_animation(path: &std::path::Path) -> StitchResult<bool> {
    let file = File::open(path).map_err(|error| StitchError::Decode(error.to_string()))?;
    let decoder = image::codecs::webp::WebPDecoder::new(BufReader::new(file))
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    Ok(decoder.has_animation())
}

pub(super) fn decode_png_oriented(path: &std::path::Path) -> StitchResult<DynamicImage> {
    let file = File::open(path).map_err(|error| StitchError::Decode(error.to_string()))?;
    let mut decoder = image::codecs::png::PngDecoder::new(BufReader::new(file))
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    let mut orientation = decoder
        .orientation()
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    if orientation == Orientation::NoTransforms {
        orientation = png_orientation::read_orientation(path)?.unwrap_or(orientation);
    }
    ensure_decode_budget(path, decoder.total_bytes())?;
    // Flutter's PNG codec displays the IDAT default image for APNG files.
    let mut image = DynamicImage::from_decoder(decoder)
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    image.apply_orientation(orientation);
    Ok(image)
}

pub(super) fn decode_gif_first_frame(path: &std::path::Path) -> StitchResult<DynamicImage> {
    let file = File::open(path).map_err(|error| StitchError::Decode(error.to_string()))?;
    let decoder = image::codecs::gif::GifDecoder::new(BufReader::new(file))
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    ensure_decode_budget(path, decoder.total_bytes())?;
    let first_frame = decoder
        .into_frames()
        .next()
        .ok_or_else(|| StitchError::Decode("GIF 没有图像帧".into()))?
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    Ok(DynamicImage::ImageRgba8(first_frame.into_buffer()))
}

pub(super) fn decode_webp_first_frame(path: &std::path::Path) -> StitchResult<DynamicImage> {
    let file = File::open(path).map_err(|error| StitchError::Decode(error.to_string()))?;
    let mut decoder = image::codecs::webp::WebPDecoder::new(BufReader::new(file))
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    let orientation = decoder
        .orientation()
        .map_err(|error| StitchError::Decode(error.to_string()))?;
    let animated = decoder.has_animation();
    ensure_decode_budget(path, decoder.total_bytes())?;
    let mut image = if animated {
        let first_frame = decoder
            .into_frames()
            .next()
            .ok_or_else(|| StitchError::Decode("WebP 没有动画帧".into()))?
            .map_err(|error| StitchError::Decode(error.to_string()))?;
        DynamicImage::ImageRgba8(first_frame.into_buffer())
    } else {
        DynamicImage::from_decoder(decoder)
            .map_err(|error| StitchError::Decode(error.to_string()))?
    };
    image.apply_orientation(orientation);
    Ok(image)
}
