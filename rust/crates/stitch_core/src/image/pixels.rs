//! Decoded pixel storage that keeps opaque sources in RGB form.

use std::path::Path;

use image::{RgbImage, RgbaImage};

use crate::error::StitchResult;

pub(crate) enum PixelImage {
    Rgb(RgbImage),
    Rgba(RgbaImage),
}

impl PixelImage {
    pub(crate) fn load(path: &Path, preserve_alpha: bool) -> StitchResult<Self> {
        if preserve_alpha {
            Ok(Self::Rgba(super::load_rgba(path)?))
        } else {
            Ok(Self::Rgb(super::load_rgb(path)?))
        }
    }

    pub(crate) fn width(&self) -> u32 {
        match self {
            Self::Rgb(image) => image.width(),
            Self::Rgba(image) => image.width(),
        }
    }

    pub(crate) fn height(&self) -> u32 {
        match self {
            Self::Rgb(image) => image.height(),
            Self::Rgba(image) => image.height(),
        }
    }

    pub(crate) fn channels(&self) -> usize {
        match self {
            Self::Rgb(_) => 3,
            Self::Rgba(_) => 4,
        }
    }

    pub(crate) fn as_raw(&self) -> &[u8] {
        match self {
            Self::Rgb(image) => image.as_raw(),
            Self::Rgba(image) => image.as_raw(),
        }
    }

    pub(crate) fn pixel(&self, x: u32, y: u32) -> [u8; 4] {
        match self {
            Self::Rgb(image) => {
                let [red, green, blue] = image.get_pixel(x, y).0;
                [red, green, blue, u8::MAX]
            }
            Self::Rgba(image) => image.get_pixel(x, y).0,
        }
    }

    pub(crate) fn rgba_row(&self, y: u32) -> Vec<u8> {
        let width = self.width() as usize;
        let channels = self.channels();
        let start = y as usize * width * channels;
        let row = &self.as_raw()[start..start + width * channels];
        if channels == 4 {
            return row.to_vec();
        }
        let mut output = Vec::with_capacity(width * 4);
        for pixel in row.chunks_exact(3) {
            output.extend_from_slice(pixel);
            output.push(u8::MAX);
        }
        output
    }
}
