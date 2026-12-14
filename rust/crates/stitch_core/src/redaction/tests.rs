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

#[test]
fn covers_requested_pixels_and_preserves_dimensions() {
    let source = temp_path("source.png");
    let output = temp_path("output.png");
    write_source(&source);
    redact_to_file(
        &source,
        &[RedactionRect {
            x: 1,
            y: 1,
            w: 2,
            h: 1,
            color: [0, 0, 0],
            alpha: u8::MAX,
            style: RedactionStyle::Solid,
            adaptive: false,
            blur_strength: 8.0,
        }],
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
    let invalid = [
        RedactionRect {
            x: 0,
            y: 0,
            w: 0,
            h: 1,
            color: [0, 0, 0],
            alpha: u8::MAX,
            style: RedactionStyle::Solid,
            adaptive: false,
            blur_strength: 8.0,
        },
        RedactionRect {
            x: 3,
            y: 0,
            w: 2,
            h: 1,
            color: [0, 0, 0],
            alpha: u8::MAX,
            style: RedactionStyle::Solid,
            adaptive: false,
            blur_strength: 8.0,
        },
    ];
    assert!(redact_to_file(&source, &invalid[..1], ExportFormat::Png, &output).is_err());
    assert!(redact_to_file(&source, &invalid[1..], ExportFormat::Png, &output).is_err());
    std::fs::remove_file(source).unwrap();
}

#[test]
fn rejects_output_alias_without_truncating_source() {
    let source = temp_path("alias_source.png");
    write_source(&source);
    let before = std::fs::read(&source).unwrap();
    let mask = RedactionRect {
        x: 0,
        y: 0,
        w: 1,
        h: 1,
        color: [0, 0, 0],
        alpha: u8::MAX,
        style: RedactionStyle::Solid,
        adaptive: false,
        blur_strength: 8.0,
    };
    assert!(redact_to_file(&source, &[mask], ExportFormat::Png, &source).is_err());
    assert_eq!(std::fs::read(&source).unwrap(), before);
    std::fs::remove_file(source).unwrap();
}

#[test]
fn adaptive_solid_uses_the_source_region_average() {
    let source = temp_path("adaptive_source.png");
    let output = temp_path("adaptive_output.png");
    write_source(&source);
    redact_to_file(
        &source,
        &[RedactionRect {
            x: 0,
            y: 0,
            w: 2,
            h: 1,
            color: [255, 255, 255],
            alpha: u8::MAX,
            style: RedactionStyle::Solid,
            adaptive: true,
            blur_strength: 8.0,
        }],
        ExportFormat::Png,
        &output,
    )
    .unwrap();
    let image = image::open(&output).unwrap().into_rgb8();
    assert_eq!(image.get_pixel(0, 0).0, [0, 0, 9]);
    assert_eq!(image.get_pixel(1, 0).0, [0, 0, 9]);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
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
    redact_to_file(
        &source,
        &[RedactionRect {
            x: 1,
            y: 1,
            w: 3,
            h: 3,
            color: [0, 0, 0],
            alpha: u8::MAX,
            style: RedactionStyle::Blur,
            adaptive: false,
            blur_strength: 8.0,
        }],
        ExportFormat::Png,
        &output,
    )
    .unwrap();
    let result = image::open(&output).unwrap().into_rgb8();
    assert_eq!(result.dimensions(), (5, 5));
    assert!(result.get_pixel(2, 2).0[0] < 255);
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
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
        x: 1,
        y: 1,
        w: 1,
        h: 1,
        color: [255, 0, 0],
        alpha: 128,
        style: RedactionStyle::Solid,
        adaptive: false,
        blur_strength: 8.0,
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
    let mask = RedactionRect {
        x: 0,
        y: 0,
        w: 1,
        h: 1,
        color: [0, 0, 0],
        alpha: u8::MAX,
        style: RedactionStyle::Solid,
        adaptive: false,
        blur_strength: 8.0,
    };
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
fn adaptive_color_query_uses_export_region_rgb_average() {
    let source = temp_path("average_rgba_source.png");
    RgbaImage::from_vec(2, 1, vec![10, 20, 30, 0, 20, 40, 60, 128])
        .unwrap()
        .save(&source)
        .unwrap();
    let mask = RedactionRect {
        x: 0,
        y: 0,
        w: 2,
        h: 1,
        color: [0, 0, 0],
        alpha: u8::MAX,
        style: RedactionStyle::Solid,
        adaptive: true,
        blur_strength: 8.0,
    };
    assert_eq!(
        average_mask_colors(&source, &[mask]).unwrap(),
        [[15, 30, 45]]
    );
    std::fs::remove_file(source).unwrap();
}

#[test]
fn adaptive_mask_does_not_reuse_transparent_fixed_color_alpha() {
    let source = temp_path("adaptive_alpha_source.png");
    let output = temp_path("adaptive_alpha_output.png");
    RgbaImage::from_pixel(2, 1, Rgba([10, 20, 30, 128]))
        .save(&source)
        .unwrap();
    let mask = RedactionRect {
        x: 0,
        y: 0,
        w: 2,
        h: 1,
        color: [0, 0, 0],
        alpha: 64,
        style: RedactionStyle::Solid,
        adaptive: true,
        blur_strength: 8.0,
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
        x: 16,
        y: 16,
        w: 32,
        h: 32,
        color: [0, 0, 0],
        alpha: u8::MAX,
        style: RedactionStyle::Blur,
        adaptive: false,
        blur_strength: 8.0,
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
        x: 16,
        y: 16,
        w: 32,
        h: 32,
        color: [0, 0, 0],
        alpha: u8::MAX,
        style: RedactionStyle::Blur,
        adaptive: false,
        blur_strength,
    };
    redact_to_file(&source, &[mask(2.0)], ExportFormat::Png, &soft_output).unwrap();
    redact_to_file(&source, &[mask(12.0)], ExportFormat::Png, &strong_output).unwrap();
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
    for strength in [0.9, 16.1, f32::NAN] {
        let mask = RedactionRect {
            x: 0,
            y: 0,
            w: 1,
            h: 1,
            color: [0, 0, 0],
            alpha: u8::MAX,
            style: RedactionStyle::Blur,
            adaptive: false,
            blur_strength: strength,
        };
        assert!(redact_to_file(&source, &[mask], ExportFormat::Png, &output).is_err());
    }
    std::fs::remove_file(source).unwrap();
}
