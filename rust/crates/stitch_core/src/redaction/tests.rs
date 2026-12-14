use super::*;
use image::{Rgb, RgbImage, Rgba, RgbaImage};

fn temp_path(name: &str) -> std::path::PathBuf {
    std::env::temp_dir().join(format!(
        "pixelforge_redaction_{}_{name}",
        std::process::id()
    ))
}

fn write_source(path: &Path) {
    let image = RgbImage::from_fn(4, 3, |x, y| Rgb([x as u8, y as u8, 9]));
    image.save(path).unwrap();
}

fn solid_mask(x: u32, y: u32, w: u32, h: u32) -> RedactionRect {
    RedactionRect {
        x,
        y,
        w,
        h,
        color: [0, 0, 0],
        alpha: u8::MAX,
        style: RedactionStyle::Solid,
        adaptive: false,
        blur_strength: 8.0,
        pixel_size: 12,
    }
}

#[test]
fn covers_requested_pixels_and_preserves_dimensions() {
    let source = temp_path("source.png");
    let output = temp_path("output.png");
    write_source(&source);
    redact_to_file(
        &source,
        &[solid_mask(1, 1, 2, 1)],
        ExportFormat::Png,
        &output,
    )
    .unwrap();
    let image = image::open(&output).unwrap().into_rgb8();
    assert_eq!(image.dimensions(), (4, 3));
    assert_eq!(image.get_pixel(1, 1).0, [0, 0, 0]);
    assert_eq!(image.get_pixel(2, 1).0, [0, 0, 0]);
    assert_ne!(image.get_pixel(0, 1).0, [0, 0, 0]);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn rejects_zero_or_out_of_bounds_masks() {
    let source = temp_path("invalid_source.png");
    let output = temp_path("invalid_output.png");
    write_source(&source);
    let invalid = [solid_mask(0, 0, 0, 1), solid_mask(3, 0, 2, 1)];
    assert!(redact_to_file(&source, &invalid[..1], ExportFormat::Png, &output).is_err());
    assert!(redact_to_file(&source, &invalid[1..], ExportFormat::Png, &output).is_err());
    std::fs::remove_file(source).unwrap();
}

#[test]
fn rejects_output_alias_without_truncating_source() {
    let source = temp_path("alias_source.png");
    write_source(&source);
    let before = std::fs::read(&source).unwrap();
    let mask = solid_mask(0, 0, 1, 1);
    assert!(redact_to_file(&source, &[mask], ExportFormat::Png, &source).is_err());
    assert_eq!(std::fs::read(&source).unwrap(), before);
    std::fs::remove_file(source).unwrap();
}

#[test]
fn adaptive_solid_samples_surrounding_background_excluding_foreground_text() {
    let source = temp_path("adaptive_border_source.png");
    let output = temp_path("adaptive_border_output.png");
    // White background (255, 255, 255) with solid black text block inside [4..12, 4..10)
    let image = RgbImage::from_fn(16, 16, |x, y| {
        if (4..12).contains(&x) && (4..10).contains(&y) {
            Rgb([0, 0, 0])
        } else {
            Rgb([255, 255, 255])
        }
    });
    image.save(&source).unwrap();
    let mask = RedactionRect {
        adaptive: true,
        ..solid_mask(4, 4, 8, 6)
    };
    redact_to_file(&source, &[mask], ExportFormat::Png, &output).unwrap();
    let result = image::open(&output).unwrap().into_rgb8();
    assert_eq!(result.get_pixel(6, 6).0, [255, 255, 255]);
    assert_eq!(
        average_mask_colors(&source, &[mask]).unwrap(),
        [[255, 255, 255]]
    );
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn adaptive_full_image_mask_falls_back_to_interior_median() {
    let source = temp_path("adaptive_full_source.png");
    RgbaImage::from_vec(
        3,
        1,
        vec![10, 20, 30, 255, 20, 40, 60, 255, 200, 210, 220, 255],
    )
    .unwrap()
    .save(&source)
    .unwrap();
    let mask = RedactionRect {
        adaptive: true,
        ..solid_mask(0, 0, 3, 1)
    };
    assert_eq!(
        average_mask_colors(&source, &[mask]).unwrap(),
        [[20, 40, 60]]
    );
    std::fs::remove_file(source).unwrap();
}

#[test]
fn blur_replaces_pixels_with_blurred_source_values() {
    let source = temp_path("blur_source.png");
    let output = temp_path("blur_output.png");
    let image = RgbImage::from_fn(5, 5, |x, y| {
        if x == 2 && y == 2 {
            image::Rgb([255, 0, 0])
        } else {
            image::Rgb([0, 0, 0])
        }
    });
    image.save(&source).unwrap();
    let mask = RedactionRect {
        style: RedactionStyle::Blur,
        ..solid_mask(1, 1, 3, 3)
    };
    redact_to_file(&source, &[mask], ExportFormat::Png, &output).unwrap();
    let result = image::open(&output).unwrap().into_rgb8();
    assert_eq!(result.dimensions(), (5, 5));
    assert!(result.get_pixel(2, 2).0[0] < 255);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn pixelate_replaces_blocks_with_uniform_block_averages() {
    let source = temp_path("pixelate_source.png");
    let output = temp_path("pixelate_output.png");
    let image = RgbImage::from_fn(12, 8, |x, _| {
        if x < 4 {
            Rgb([0, 0, 0])
        } else if x < 8 {
            Rgb([200, 100, 50])
        } else {
            Rgb([10, 20, 30])
        }
    });
    image.save(&source).unwrap();
    let mask = RedactionRect {
        style: RedactionStyle::Pixelate,
        pixel_size: 4,
        ..solid_mask(2, 0, 8, 8)
    };
    redact_to_file(&source, &[mask], ExportFormat::Png, &output).unwrap();
    let result = image::open(&output).unwrap().into_rgb8();
    // First 4x4 block covers x=2..6 (half [0,0,0], half [200,100,50] -> [100, 50, 25])
    assert_eq!(result.get_pixel(2, 0).0, [100, 50, 25]);
    assert_eq!(result.get_pixel(5, 3).0, [100, 50, 25]);
    // Outside mask untouched
    assert_eq!(result.get_pixel(0, 0).0, [0, 0, 0]);
    assert_eq!(result.get_pixel(11, 0).0, [10, 20, 30]);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn rejects_pixel_size_outside_supported_range() {
    let source = temp_path("invalid_pixelate_source.png");
    let output = temp_path("invalid_pixelate_output.png");
    write_source(&source);
    for pixel_size in [0, 3, 65] {
        let mask = RedactionRect {
            style: RedactionStyle::Pixelate,
            pixel_size,
            ..solid_mask(0, 0, 2, 2)
        };
        assert!(redact_to_file(&source, &[mask], ExportFormat::Png, &output).is_err());
    }
    std::fs::remove_file(source).unwrap();
}

#[test]
fn preserves_transparency_and_composites_argb_masks() {
    let source = temp_path("alpha_source.png");
    RgbaImage::from_fn(3, 2, |x, y| {
        if x == 0 && y == 0 {
            Rgba([200, 10, 50, 0])
        } else {
            Rgba([0, 0, 255, 255])
        }
    })
    .save(&source)
    .unwrap();
    let mask = RedactionRect {
        color: [255, 0, 0],
        alpha: 128,
        ..solid_mask(1, 1, 1, 1)
    };
    for (name, format) in [
        ("alpha_output.png", ExportFormat::Png),
        ("alpha_output.webp", ExportFormat::Webp),
    ] {
        let output = temp_path(name);
        redact_to_file(&source, &[mask], format, &output).unwrap();
        let image = image::open(&output).unwrap().into_rgba8();
        assert_eq!(image.get_pixel(0, 0).0, [200, 10, 50, 0]);
        assert_eq!(image.get_pixel(1, 1).0, [128, 0, 127, 255]);
        assert_eq!(image.get_pixel(2, 1).0, [0, 0, 255, 255]);
        std::fs::remove_file(output).unwrap();
    }
    std::fs::remove_file(source).unwrap();
}

#[test]
fn jpeg_redaction_flattens_transparency_over_white() {
    let source = temp_path("jpeg_alpha_source.png");
    let output = temp_path("jpeg_alpha_output.jpg");
    RgbaImage::from_pixel(16, 16, Rgba([200, 10, 50, 0]))
        .save(&source)
        .unwrap();
    let mask = solid_mask(0, 0, 1, 1);
    redact_to_file(
        &source,
        &[mask],
        ExportFormat::Jpeg { quality: 100 },
        &output,
    )
    .unwrap();
    let image = image::open(&output).unwrap().into_rgb8();
    assert!(image
        .get_pixel(8, 8)
        .0
        .iter()
        .all(|channel| *channel >= 250));
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn adaptive_mask_does_not_reuse_transparent_fixed_color_alpha() {
    let source = temp_path("adaptive_alpha_source.png");
    let output = temp_path("adaptive_alpha_output.png");
    RgbaImage::from_pixel(2, 1, Rgba([10, 20, 30, 128]))
        .save(&source)
        .unwrap();
    let mask = RedactionRect {
        alpha: 64,
        adaptive: true,
        ..solid_mask(0, 0, 2, 1)
    };
    redact_to_file(&source, &[mask], ExportFormat::Png, &output).unwrap();
    let image = image::open(&output).unwrap().into_rgba8();
    assert_eq!(image.get_pixel(0, 0).0, [10, 20, 30, 255]);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn blur_does_not_mix_hidden_color_into_transparent_edges() {
    let source = temp_path("blur_alpha_source.png");
    let output = temp_path("blur_alpha_output.png");
    RgbaImage::from_fn(64, 64, |x, _| {
        if x < 32 {
            Rgba([255, 0, 0, 0])
        } else {
            Rgba([0, 0, 255, 255])
        }
    })
    .save(&source)
    .unwrap();
    let mask = RedactionRect {
        style: RedactionStyle::Blur,
        ..solid_mask(16, 16, 32, 32)
    };
    redact_to_file(&source, &[mask], ExportFormat::Png, &output).unwrap();
    let image = image::open(&output).unwrap().into_rgba8();
    let edge = image.get_pixel(32, 32).0;
    assert_eq!(edge[0], 0);
    assert!(edge[2] >= 250 && (100..=160).contains(&edge[3]));
    assert_eq!(image.get_pixel(0, 0).0, [255, 0, 0, 0]);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn blur_strength_controls_the_export_kernel() {
    let source = temp_path("variable_blur_source.png");
    let soft_output = temp_path("variable_blur_soft.png");
    let strong_output = temp_path("variable_blur_strong.png");
    RgbImage::from_fn(64, 64, |x, _| {
        if x < 32 {
            image::Rgb([0, 0, 0])
        } else {
            image::Rgb([255, 255, 255])
        }
    })
    .save(&source)
    .unwrap();
    let mask = |blur_strength| RedactionRect {
        style: RedactionStyle::Blur,
        blur_strength,
        ..solid_mask(16, 16, 32, 32)
    };
    redact_to_file(&source, &[mask(2.0)], ExportFormat::Png, &soft_output).unwrap();
    redact_to_file(&source, &[mask(24.0)], ExportFormat::Png, &strong_output).unwrap();
    let soft = image::open(&soft_output).unwrap().into_rgb8();
    let strong = image::open(&strong_output).unwrap().into_rgb8();
    let soft_edge = u16::from(soft.get_pixel(32, 32).0[0]);
    let strong_edge = u16::from(strong.get_pixel(32, 32).0[0]);
    assert!((soft_edge as i32 - strong_edge as i32).abs() >= 3);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(soft_output).unwrap();
    std::fs::remove_file(strong_output).unwrap();
}

#[test]
fn rejects_blur_strength_outside_supported_range() {
    let source = temp_path("invalid_blur_source.png");
    let output = temp_path("invalid_blur_output.png");
    write_source(&source);
    for strength in [0.9, 32.1, f32::NAN] {
        let mask = RedactionRect {
            style: RedactionStyle::Blur,
            blur_strength: strength,
            ..solid_mask(0, 0, 1, 1)
        };
        assert!(redact_to_file(&source, &[mask], ExportFormat::Png, &output).is_err());
    }
    std::fs::remove_file(source).unwrap();
}
