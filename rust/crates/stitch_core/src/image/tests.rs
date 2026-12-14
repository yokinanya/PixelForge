use super::*;
use image::ImageEncoder;
use std::borrow::Cow;

fn test_luma() -> LumaImage {
    // 4x4 checker-ish pattern with a strong vertical edge.
    let data = vec![
        10, 10, 200, 200, //
        10, 10, 200, 200, //
        10, 10, 200, 200, //
        10, 10, 200, 200, //
    ];
    LumaImage::new(4, 4, data).unwrap()
}

#[test]
fn luma_get_bounds_check() {
    let l = test_luma();
    assert_eq!(l.get(0, 0), Some(10));
    assert_eq!(l.get(3, 3), Some(200));
    assert_eq!(l.get(4, 0), None);
    assert_eq!(l.get(0, 4), None);
}

#[test]
fn luma_size_mismatch_rejected() {
    assert!(LumaImage::new(4, 4, vec![0u8; 15]).is_err());
}

#[test]
fn downsample_averages() {
    let l = test_luma();
    let d = downsample(&l, 2);
    assert_eq!((d.width, d.height), (2, 2));
    // Each 2x2 block: (10+10+10+10)/4 = 10, (200+200+200+200)/4 = 200.
    assert_eq!(d.get(0, 0), Some(10));
    assert_eq!(d.get(1, 0), Some(200));
    assert_eq!(d.get(0, 1), Some(10));
    assert_eq!(d.get(1, 1), Some(200));
}

#[test]
fn downsample_rounds_up() {
    let l = LumaImage::new(5, 5, vec![0u8; 25]).unwrap();
    let d = downsample(&l, 2);
    assert_eq!((d.width, d.height), (3, 3));
}

#[test]
fn sobel_detects_vertical_edge() {
    // 8x8: left half 10, right half 200 -> vertical edge at x=4.
    let mut data = vec![0u8; 64];
    for y in 0..8 {
        for x in 0..8 {
            data[y * 8 + x] = if x < 4 { 10 } else { 200 };
        }
    }
    let l = LumaImage::new(8, 8, data).unwrap();
    let g = sobel(&l);
    // At the vertical edge (x=4), magnitude should be high.
    let mag = g.get(4, 4).unwrap();
    assert!(mag > 100, "edge magnitude was {mag}");
    // Interior flat region (away from the edge) is ~0.
    let flat = g.get(1, 4).unwrap();
    assert!(flat < 10, "flat magnitude was {flat}");
}

#[test]
fn luma_from_rgb_matches_bt601() {
    let rgb = RgbImage::from_fn(1, 1, |_, _| image::Rgb([255, 0, 0]));
    let l = luma_from_rgb(&rgb);
    assert_eq!(l.get(0, 0), Some(76)); // 0.299 * 255 ≈ 76
}

#[test]
fn exif_rotation_is_applied_to_metadata_and_pixels() {
    let path = std::env::temp_dir().join(format!("stitch_exif_{}_rotate.jpg", std::process::id()));
    let image = RgbImage::from_fn(3, 2, |x, y| image::Rgb([x as u8, y as u8, 0]));
    let mut jpeg = Vec::new();
    jpeg_encoder::Encoder::new(&mut jpeg, 100)
        .encode(
            image.as_raw(),
            image.width() as u16,
            image.height() as u16,
            jpeg_encoder::ColorType::Rgb,
        )
        .unwrap();
    let mut bytes = vec![0xFF, 0xD8];
    bytes.extend_from_slice(&exif_orientation_segment(6));
    bytes.extend_from_slice(&jpeg[2..]);
    std::fs::write(&path, bytes).unwrap();

    let info = load_info(&path).unwrap();
    assert_eq!((info.width, info.height), (2, 3));
    assert_eq!(load_rgb(&path).unwrap().dimensions(), (2, 3));
    let luma = load_luma(&path).unwrap();
    assert_eq!((luma.width, luma.height), (2, 3));
    std::fs::remove_file(path).ok();
}

#[test]
fn png_orientation_is_found_after_idat() {
    let path =
        std::env::temp_dir().join(format!("stitch_exif_{}_post_idat.png", std::process::id()));
    let image = RgbImage::from_fn(3, 2, |x, y| image::Rgb([x as u8, y as u8, 0]));
    let exif = [
        b'I', b'I', 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0,
    ];
    let mut png = Vec::new();
    let mut encoder = image::codecs::png::PngEncoder::new(&mut png);
    encoder.set_exif_metadata(exif.to_vec()).unwrap();
    encoder
        .write_image(
            image.as_raw(),
            image.width(),
            image.height(),
            image::ExtendedColorType::Rgb8,
        )
        .unwrap();
    std::fs::write(&path, move_exif_after_idat(&png)).unwrap();

    let info = load_info(&path).unwrap();
    let rgba = load_rgba(&path).unwrap();
    assert_eq!((info.width, info.height), (2, 3));
    assert_eq!(rgba.dimensions(), (2, 3));
    std::fs::remove_file(path).unwrap();
}

#[test]
fn apng_uses_the_default_image_displayed_by_flutter() {
    let path = std::env::temp_dir().join(format!(
        "stitch_apng_{}_first_frame.png",
        std::process::id()
    ));
    let mut output = Vec::new();
    let mut encoder = png::Encoder::new(&mut output, 2, 1);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    encoder.set_animated(1, 0).unwrap();
    encoder.set_sep_def_img(true).unwrap();
    let mut writer = encoder.write_header().unwrap();
    writer
        .write_image_data(&[255, 0, 0, 255, 255, 0, 0, 255])
        .unwrap();
    writer.set_frame_dimension(1, 1).unwrap();
    writer.set_frame_position(1, 0).unwrap();
    writer.write_image_data(&[0, 0, 255, 255]).unwrap();
    writer.finish().unwrap();
    std::fs::write(&path, output).unwrap();

    let image = load_rgba(&path).unwrap();
    assert_eq!(image.dimensions(), (2, 1));
    assert_eq!(image.get_pixel(0, 0).0, [255, 0, 0, 255]);
    assert_eq!(image.get_pixel(1, 0).0, [255, 0, 0, 255]);
    std::fs::remove_file(path).unwrap();
}

#[test]
fn gif_uses_composited_partial_first_frame() {
    let path =
        std::env::temp_dir().join(format!("stitch_gif_{}_first_frame.gif", std::process::id()));
    let mut encoder =
        gif::Encoder::new(Vec::new(), 2, 1, &[0, 0, 0, 255, 0, 0, 0, 0, 255]).unwrap();
    let first_frame = gif::Frame {
        left: 1,
        width: 1,
        height: 1,
        buffer: Cow::Owned(vec![1]),
        ..gif::Frame::default()
    };
    encoder.write_frame(&first_frame).unwrap();
    let next_frame = gif::Frame {
        width: 2,
        height: 1,
        buffer: Cow::Owned(vec![2, 2]),
        ..gif::Frame::default()
    };
    encoder.write_frame(&next_frame).unwrap();
    std::fs::write(&path, encoder.into_inner().unwrap()).unwrap();

    let image = load_rgba(&path).unwrap();
    assert_eq!(image.dimensions(), (2, 1));
    assert_eq!(image.get_pixel(0, 0).0, [0, 0, 0, 0]);
    assert_eq!(image.get_pixel(1, 0).0, [255, 0, 0, 255]);
    std::fs::remove_file(path).unwrap();
}

#[test]
fn animated_webp_uses_the_first_frame() {
    let path = std::env::temp_dir().join(format!(
        "stitch_webp_{}_first_frame.webp",
        std::process::id()
    ));
    std::fs::write(&path, include_bytes!("fixtures/animated.webp")).unwrap();
    let image = load_rgba(&path).unwrap();
    let pixel = image.get_pixel(0, 0).0;
    assert_eq!(image.dimensions(), (2, 2));
    assert!(pixel[0] >= 240 && pixel[2] <= 20 && pixel[3] == 255);
    std::fs::remove_file(path).unwrap();
}

#[test]
fn white_matte_composite_preserves_opaque_pixels_and_fills_transparency() {
    let row = [200, 10, 50, 0, 128, 0, 0, 128, 5, 10, 15, 255];
    let flattened = flatten_rgba_row_to_rgb_white(&row).unwrap();
    assert_eq!(&flattened[0..3], &[255, 255, 255]);
    assert_eq!(&flattened[3..6], &[191, 127, 127]);
    assert_eq!(&flattened[6..9], &[5, 10, 15]);
    assert!(flatten_rgba_row_to_rgb_white(&row[..7]).is_err());
}

fn move_exif_after_idat(bytes: &[u8]) -> Vec<u8> {
    let mut output = bytes[..8].to_vec();
    let mut exif_chunk = Vec::new();
    let mut end_chunk = Vec::new();
    let mut offset = 8;
    while offset < bytes.len() {
        let data_length =
            u32::from_be_bytes(bytes[offset..offset + 4].try_into().unwrap()) as usize;
        let chunk_end = offset + 12 + data_length;
        let chunk = &bytes[offset..chunk_end];
        match &bytes[offset + 4..offset + 8] {
            b"eXIf" => exif_chunk.extend_from_slice(chunk),
            b"IEND" => end_chunk.extend_from_slice(chunk),
            _ => output.extend_from_slice(chunk),
        }
        offset = chunk_end;
    }
    output.extend_from_slice(&exif_chunk);
    output.extend_from_slice(&end_chunk);
    output
}

fn exif_orientation_segment(orientation: u16) -> Vec<u8> {
    let exif = [
        b'E',
        b'x',
        b'i',
        b'f',
        0,
        0,
        b'I',
        b'I',
        42,
        0,
        8,
        0,
        0,
        0,
        1,
        0,
        0x12,
        0x01,
        3,
        0,
        1,
        0,
        0,
        0,
        orientation as u8,
        (orientation >> 8) as u8,
        0,
        0,
        0,
        0,
        0,
        0,
    ];
    let length = (exif.len() + 2) as u16;
    let mut segment = vec![0xFF, 0xE1, (length >> 8) as u8, length as u8];
    segment.extend_from_slice(&exif);
    segment
}
