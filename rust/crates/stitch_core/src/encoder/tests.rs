use super::*;

#[test]
fn png_roundtrip() {
    let dir = std::env::temp_dir();
    let path = dir.join(format!("stitch_test_{}.png", std::process::id()));
    let (w, h) = (16u32, 8u32);
    {
        let mut sink = open_sink(ExportFormat::Png, &path, w, h).unwrap();
        let mut row = vec![0u8; (w * 3) as usize];
        for y in 0..h {
            for x in 0..w {
                row[(x * 3) as usize] = (x * 16) as u8;
                row[(x * 3 + 1) as usize] = (y * 32) as u8;
                row[(x * 3 + 2) as usize] = 128;
            }
            sink.write_row(&row).unwrap();
        }
        sink.finish().unwrap();
    }
    let img = image::open(&path).unwrap().into_rgb8();
    assert_eq!(img.dimensions(), (w, h));
    assert_eq!(img.get_pixel(1, 1), &image::Rgb([16, 32, 128]));
    std::fs::remove_file(&path).ok();
}

#[test]
fn png_large_roundtrip_reads_every_idat_chunk() {
    let dir = std::env::temp_dir();
    let path = dir.join(format!("stitch_large_png_{}.png", std::process::id()));
    let (w, h) = (1200u32, 4571u32);
    {
        let mut sink = open_sink(ExportFormat::Png, &path, w, h).unwrap();
        let mut row = vec![0u8; (w * 3) as usize];
        for y in 0..h {
            for x in 0..w {
                let offset = (x * 3) as usize;
                row[offset] = (x.wrapping_mul(13) as u8).wrapping_add(y as u8);
                row[offset + 1] = (y.wrapping_mul(7) as u8).wrapping_add(x as u8);
                row[offset + 2] = (x ^ y) as u8;
            }
            sink.write_row(&row).unwrap();
        }
        sink.finish().unwrap();
    }
    let img = image::open(&path).unwrap().into_rgb8();
    assert_eq!(img.dimensions(), (w, h));
    assert_eq!(
        img.get_pixel(117, 3200),
        &image::Rgb([
            ((117 * 13 + 3200) & 255) as u8,
            ((3200 * 7 + 117) & 255) as u8,
            (117 ^ 3200) as u8
        ])
    );
    std::fs::remove_file(&path).ok();
}

#[test]
fn jpeg_roundtrip() {
    let dir = std::env::temp_dir();
    let path = dir.join(format!("stitch_test_{}.jpg", std::process::id()));
    let (w, h) = (32u32, 8u32);
    {
        let mut sink = open_sink(ExportFormat::Jpeg { quality: 90 }, &path, w, h).unwrap();
        let row = vec![128u8; (w * 3) as usize];
        for _ in 0..h {
            sink.write_row(&row).unwrap();
        }
        sink.finish().unwrap();
    }
    let img = image::open(&path).unwrap().into_rgb8();
    assert_eq!(img.dimensions(), (w, h));
    // Flat gray survives lossy encoding approximately.
    let px = img.get_pixel(4, 4);
    assert!((px[0] as i32 - 128).abs() <= 6, "got {:?}", px);
    std::fs::remove_file(&path).ok();
}

#[test]
fn jpeg_rejects_dimensions_above_encoder_limit() {
    let path = std::env::temp_dir().join(format!("stitch_jpeg_limit_{}.jpg", std::process::id()));
    assert!(open_sink(ExportFormat::Jpeg { quality: 90 }, &path, 65_536, 1).is_err());
    std::fs::remove_file(path).ok();
}

#[test]
fn jpeg_rejects_invalid_quality_before_creating_file() {
    let path = std::env::temp_dir().join(format!("stitch_jpeg_quality_{}.jpg", std::process::id()));
    assert!(open_sink(ExportFormat::Jpeg { quality: 0 }, &path, 16, 8).is_err());
    assert!(!path.exists());
}

#[test]
fn webp_roundtrip() {
    let dir = std::env::temp_dir();
    let path = dir.join(format!("stitch_test_{}.webp", std::process::id()));
    let (w, h) = (16u32, 8u32);
    {
        let mut sink = open_sink(ExportFormat::Webp, &path, w, h).unwrap();
        let row = vec![42u8; (w * 3) as usize];
        for _ in 0..h {
            sink.write_row(&row).unwrap();
        }
        sink.finish().unwrap();
    }
    let img = image::open(&path).unwrap().into_rgb8();
    assert_eq!(img.dimensions(), (w, h));
    assert_eq!(img.get_pixel(1, 1), &image::Rgb([42, 42, 42]));
    std::fs::remove_file(&path).ok();
}
