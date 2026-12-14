use crate::compose::{build_plan, compose_to_file, ComposeConfig, SeamEntry};
use crate::compose_layout::source_row_for_output;
use crate::encoder::ExportFormat;
use image::{RgbImage, RgbaImage};
use std::path::{Path, PathBuf};

fn temp_path(name: &str) -> PathBuf {
    std::env::temp_dir().join(format!("stitch_cmp_{}_{name}", std::process::id()))
}

/// Write an RGB test image with a horizontal gradient and a marker column.
fn write_test_image(path: &Path, w: u32, h: u32, id: u8) {
    let img = RgbImage::from_fn(w, h, |x, y| {
        let v = (y as u8).wrapping_mul(3).wrapping_add(id.wrapping_mul(40));
        let marker = if x == w / 2 { 255u8 } else { v };
        image::Rgb([marker, v, v.wrapping_add(17)])
    });
    img.save(path).unwrap();
}

fn two_image_config() -> ComposeConfig {
    ComposeConfig {
        format: ExportFormat::Png,
        scale_percent: 100,
        output_width: None,
        seams: vec![SeamEntry { dx: 0, dy: 100 }],
        top_bars: vec![0, 0],
        bottom_bars: vec![0, 0],
        last_bottom_whitespace: 0,
        remove_first_status_bar: false,
        trim_last_bottom_whitespace: false,
        retained_bottom_edge: 0,
    }
}

fn one_image_config(format: ExportFormat) -> ComposeConfig {
    ComposeConfig {
        format,
        scale_percent: 100,
        output_width: None,
        seams: vec![],
        top_bars: vec![0],
        bottom_bars: vec![0],
        last_bottom_whitespace: 0,
        remove_first_status_bar: false,
        trim_last_bottom_whitespace: false,
        retained_bottom_edge: 0,
    }
}

#[test]
fn plan_layout_simple() {
    let cfg = two_image_config();
    let plan = build_plan(1080, &[800, 800], &cfg).unwrap();
    assert_eq!(plan.width, 1080);
    assert_eq!(plan.height, 900);
    assert_eq!(plan.offsets, vec![0, 100]);
    assert_eq!(plan.out_rows, vec![800, 800]);
}

#[test]
fn plan_tracks_alignment_offsets() {
    let mut cfg = two_image_config();
    cfg.seams[0].dx = 12;
    let plan = build_plan(1080, &[800, 800], &cfg).unwrap();
    assert_eq!(plan.x_offsets, vec![0, -12]);
}

#[test]
fn plan_layout_with_scale() {
    let mut cfg = two_image_config();
    cfg.scale_percent = 75;
    let plan = build_plan(1000, &[800, 800], &cfg).unwrap();
    assert_eq!(plan.width, 750);
    assert_eq!(plan.height, 675);
    assert_eq!(plan.source_width, 1000);
    assert_eq!(plan.source_height, 900);
}

#[test]
fn plan_layout_with_exact_output_width_preserves_aspect_ratio() {
    let mut cfg = two_image_config();
    cfg.output_width = Some(1000);
    let plan = build_plan(1080, &[800, 800], &cfg).unwrap();
    assert_eq!(plan.width, 1000);
    assert_eq!(plan.height, 833);
    assert_eq!(plan.scale_numerator, 1000);
    assert_eq!(plan.scale_denominator, 1080);
    assert_eq!(source_row_for_output(&plan, 500), 540);
}

#[test]
fn rejects_custom_width_above_source_width() {
    let mut cfg = two_image_config();
    cfg.output_width = Some(1081);
    assert!(build_plan(1080, &[800, 800], &cfg).is_err());
}

#[test]
fn plan_layout_with_crops() {
    let mut cfg = two_image_config();
    cfg.top_bars[0] = 40;
    cfg.bottom_bars[1] = 60;
    cfg.last_bottom_whitespace = 60;
    cfg.remove_first_status_bar = true;
    cfg.trim_last_bottom_whitespace = true;
    cfg.retained_bottom_edge = 10;
    let plan = build_plan(1080, &[800, 800], &cfg).unwrap();
    assert_eq!(plan.height, 810);
    assert_eq!(plan.crop_top, vec![40, 0]);
    assert_eq!(plan.crop_bottom, vec![0, 110]);
    assert_eq!(plan.offsets, vec![0, 60]);
    assert_eq!(plan.last_main_rows, 690);
    assert_eq!(plan.last_tail_start, 740);
    assert_eq!(plan.last_tail_rows, 60);
}

#[test]
fn plan_crops_internal_fixed_bars() {
    let cfg = ComposeConfig {
        format: ExportFormat::Png,
        scale_percent: 100,
        output_width: None,
        seams: vec![SeamEntry { dx: 0, dy: 500 }, SeamEntry { dx: 0, dy: 500 }],
        top_bars: vec![0, 40, 40],
        bottom_bars: vec![60, 60, 0],
        last_bottom_whitespace: 0,
        remove_first_status_bar: false,
        trim_last_bottom_whitespace: false,
        retained_bottom_edge: 0,
    };
    let plan = build_plan(100, &[800, 800, 800], &cfg).unwrap();
    assert_eq!(plan.crop_top, vec![0, 40, 40]);
    assert_eq!(plan.crop_bottom, vec![60, 60, 0]);
    assert_eq!(plan.offsets, vec![0, 540, 1040]);
    assert_eq!(plan.height, 1800);
}

#[test]
fn compose_two_png() {
    let (w, h) = (64u32, 200u32);
    let p1 = temp_path("a.png");
    let p2 = temp_path("b.png");
    let out = temp_path("out.png");
    write_test_image(&p1, w, h, 0);
    write_test_image(&p2, w, h, 1);
    let cfg = two_image_config();
    let mut last = 0u64;
    compose_to_file(&[p1.clone(), p2.clone()], &cfg, &out, |done, total| {
        last = done;
        assert!(total > 0);
        assert!(done <= total);
    })
    .unwrap();
    assert_eq!(last, 100 + h as u64);
    let img = image::open(&out).unwrap().into_rgb8();
    assert_eq!(img.dimensions(), (w, 100 + h));
    let a = image::open(&p1).unwrap().into_rgb8();
    let b = image::open(&p2).unwrap().into_rgb8();
    // Top part (rows < 100) comes from image 1 unchanged.
    assert_eq!(img.get_pixel(0, 5), a.get_pixel(0, 5));
    // Bottom part (rows >= 100) comes from image 2; bottom row 0 sits at
    // output row 100 (dy=100).
    assert_eq!(img.get_pixel(0, 100), b.get_pixel(0, 0));
    assert_eq!(img.get_pixel(3, 150), b.get_pixel(3, 50));
    for p in [&p1, &p2, &out] {
        std::fs::remove_file(p).ok();
    }
}

#[test]
fn png_and_webp_composition_preserve_source_alpha() {
    let source = temp_path("alpha_source.png");
    image::RgbaImage::from_raw(2, 1, vec![10, 20, 30, 0, 40, 50, 60, 128])
        .unwrap()
        .save(&source)
        .unwrap();

    for (format, suffix) in [(ExportFormat::Png, "png"), (ExportFormat::Webp, "webp")] {
        let output = temp_path(&format!("alpha_output.{suffix}"));
        compose_to_file(
            std::slice::from_ref(&source),
            &one_image_config(format),
            &output,
            |_, _| {},
        )
        .unwrap();
        let image = image::open(&output).unwrap().into_rgba8();
        assert_eq!(image.get_pixel(0, 0).0, [10, 20, 30, 0]);
        assert_eq!(image.get_pixel(1, 0).0, [40, 50, 60, 128]);
        std::fs::remove_file(output).unwrap();
    }
    std::fs::remove_file(source).unwrap();
}

#[test]
fn jpeg_composition_flattens_transparent_pixels_to_white() {
    let source = temp_path("alpha_jpeg_source.png");
    let output = temp_path("alpha_jpeg_output.jpg");
    let source_image = RgbaImage::from_fn(32, 32, |x, _| {
        if x < 16 {
            image::Rgba([10, 20, 30, 0])
        } else {
            image::Rgba([40, 50, 60, 128])
        }
    });
    source_image.save(&source).unwrap();
    compose_to_file(
        std::slice::from_ref(&source),
        &one_image_config(ExportFormat::Jpeg { quality: 100 }),
        &output,
        |_, _| {},
    )
    .unwrap();
    let image = image::open(&output).unwrap().into_rgb8();
    assert!(image
        .get_pixel(4, 16)
        .0
        .iter()
        .all(|channel| *channel >= 250));
    let semi_transparent = image.get_pixel(28, 16).0;
    for (actual, expected) in semi_transparent.iter().zip([147, 152, 157]) {
        assert!((i16::from(*actual) - expected).abs() <= 4);
    }
    std::fs::remove_file(source).unwrap();
    std::fs::remove_file(output).unwrap();
}

#[test]
fn compose_applies_horizontal_alignment() {
    let p1 = temp_path("dx_a.png");
    let p2 = temp_path("dx_b.png");
    let out = temp_path("dx_out.png");
    let top = RgbImage::from_fn(8, 2, |x, y| image::Rgb([x as u8, y as u8, 0]));
    let bottom = RgbImage::from_fn(8, 2, |x, y| image::Rgb([100 + x as u8, y as u8, 0]));
    top.save(&p1).unwrap();
    bottom.save(&p2).unwrap();
    let mut cfg = two_image_config();
    cfg.seams[0] = SeamEntry { dx: 1, dy: 1 };
    compose_to_file(&[p1.clone(), p2.clone()], &cfg, &out, |_, _| {}).unwrap();
    let image = image::open(&out).unwrap().into_rgb8();
    assert_eq!(image.get_pixel(0, 1), &image::Rgb([101, 0, 0]));
    for path in [&p1, &p2, &out] {
        std::fs::remove_file(path).ok();
    }
}

#[test]
fn compose_rejects_output_alias_without_truncating_source() {
    let path = temp_path("alias.png");
    write_test_image(&path, 16, 8, 0);
    let before = std::fs::read(&path).unwrap();
    let config = ComposeConfig {
        format: ExportFormat::Png,
        scale_percent: 100,
        output_width: None,
        seams: vec![],
        top_bars: vec![0],
        bottom_bars: vec![0],
        last_bottom_whitespace: 0,
        remove_first_status_bar: false,
        trim_last_bottom_whitespace: false,
        retained_bottom_edge: 0,
    };
    assert!(compose_to_file(std::slice::from_ref(&path), &config, &path, |_, _| {}).is_err());
    assert_eq!(std::fs::read(&path).unwrap(), before);
    std::fs::remove_file(path).ok();
}

#[test]
fn build_plan_rejects_bad_seams() {
    let cfg = ComposeConfig {
        format: ExportFormat::Png,
        scale_percent: 100,
        output_width: None,
        seams: vec![],
        top_bars: vec![0],
        bottom_bars: vec![0],
        last_bottom_whitespace: 0,
        remove_first_status_bar: false,
        trim_last_bottom_whitespace: false,
        retained_bottom_edge: 0,
    };
    // Two images but zero seams -> rejected.
    assert!(build_plan(1080, &[800, 800], &cfg).is_err());
    // Single image with zero seams is valid.
    assert!(build_plan(1080, &[800], &cfg).is_ok());
}

#[test]
fn compose_rejects_seam_that_exceeds_previous_image_after_next_crop() {
    let p1 = temp_path("invalid_crop_a.png");
    let p2 = temp_path("invalid_crop_b.png");
    let out = temp_path("invalid_crop_out.png");
    write_test_image(&p1, 64, 100, 0);
    write_test_image(&p2, 64, 100, 1);
    let mut config = two_image_config();
    config.seams[0] = SeamEntry { dx: 0, dy: 90 };
    config.top_bars = vec![0, 20];

    let error = compose_to_file(&[p1.clone(), p2.clone()], &config, &out, |_, _| {})
        .expect_err("an invalid seam must return an error");
    assert!(error
        .to_string()
        .contains("第 1 个接缝超出第 1 张图片有效内容范围"));
    for path in [&p1, &p2, &out] {
        std::fs::remove_file(path).ok();
    }
}

#[test]
fn compose_rejects_oversized_output() {
    let cfg = two_image_config();
    // Two huge heights -> > MAX_OUTPUT_PIXELS.
    let err = build_plan(1080, &[u32::MAX / 2, u32::MAX / 2], &cfg);
    assert!(err.is_err());
}
