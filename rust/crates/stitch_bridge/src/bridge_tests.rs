use super::*;
use image::GenericImageView;

#[test]
fn analyze_pair_ffi_roundtrip() {
    // Build two synthetic screenshots on disk and run the FFI function.
    let dir = std::env::temp_dir();
    let p1 = dir.join(format!("stitch_ffi_{}_a.png", std::process::id()));
    let p2 = dir.join(format!("stitch_ffi_{}_b.png", std::process::id()));
    let (w, h) = (120u32, 300u32);
    // A tall page with non-repeating pixel noise, then two windows
    // separated by a known scroll.
    let page = image::RgbImage::from_fn(w, 2 * h, |x, y| {
        let v = (y.wrapping_mul(2654435761) ^ x.wrapping_mul(40503)) as u8;
        image::Rgb([v, v, v])
    });
    let scroll = 90u32;
    let a: image::RgbImage = page.view(0, 0, w, h).to_image();
    let b: image::RgbImage = page.view(0, h - scroll, w, h).to_image();
    a.save(&p1).unwrap();
    b.save(&p2).unwrap();

    let top_c = CString::new(p1.to_str().unwrap()).unwrap();
    let bottom_c = CString::new(p2.to_str().unwrap()).unwrap();
    let opts = CString::new("{}").unwrap();
    let mut out: *mut c_char = std::ptr::null_mut();
    let code = stitch_analyze_pair(top_c.as_ptr(), bottom_c.as_ptr(), opts.as_ptr(), &mut out);
    assert_eq!(code, 0, "analyze failed");
    let json = unsafe { CStr::from_ptr(out) }
        .to_string_lossy()
        .into_owned();
    stitch_free_string(out);
    let resp: serde_json::Value = serde_json::from_str(&json).unwrap();
    assert!(resp["ok"].as_bool().unwrap());
    let dy = resp["data"]["dy"].as_u64().unwrap();
    // dy = row of the top image where the bottom image starts.
    let expected = (h - scroll) as u64;
    assert!(
        (dy as i64 - expected as i64).abs() <= 8,
        "dy = {dy}, expected {expected}"
    );
    std::fs::remove_file(&p1).ok();
    std::fs::remove_file(&p2).ok();
}

#[test]
fn compose_ffi_roundtrip() {
    let dir = std::env::temp_dir();
    let p1 = dir.join(format!("stitch_ffi_c_{}_a.png", std::process::id()));
    let p2 = dir.join(format!("stitch_ffi_c_{}_b.png", std::process::id()));
    let out = dir.join(format!("stitch_ffi_c_{}_out.png", std::process::id()));
    let (w, h) = (120u32, 200u32);
    let mk = |id: u8| {
        image::RgbImage::from_fn(w, h, |_, y| {
            let v = (y as u8).wrapping_mul(3).wrapping_add(id.wrapping_mul(37));
            image::Rgb([v, v, v])
        })
    };
    mk(0).save(&p1).unwrap();
    mk(1).save(&p2).unwrap();
    let req = serde_json::json!({
        "paths": [p1.to_str(), p2.to_str()],
        "seams": [{"dx": 0, "dy": 60}],
        "top_bars": [0, 0],
        "bottom_bars": [0, 0],
        "remove_first_status_bar": false,
        "trim_last_bottom_whitespace": false,
        "format": "png",
        "quality": 90,
        "out_path": out.to_str(),
    });
    let req_c = CString::new(req.to_string()).unwrap();
    let mut out_ptr: *mut c_char = std::ptr::null_mut();
    let code = stitch_compose(req_c.as_ptr(), &mut out_ptr);
    let json = unsafe { CStr::from_ptr(out_ptr) }
        .to_string_lossy()
        .into_owned();
    stitch_free_string(out_ptr);
    assert_eq!(code, 0, "compose failed: {json}");
    let resp: serde_json::Value = serde_json::from_str(&json).unwrap();
    assert!(resp["ok"].as_bool().unwrap());
    let img = image::open(&out).unwrap().into_rgb8();
    assert_eq!(img.dimensions(), (w, 60 + h));
    for p in [&p1, &p2, &out] {
        std::fs::remove_file(p).ok();
    }
}

#[test]
fn redact_ffi_roundtrip() {
    let dir = std::env::temp_dir();
    let source = dir.join(format!("stitch_redact_{}_source.png", std::process::id()));
    let output = dir.join(format!("stitch_redact_{}_output.png", std::process::id()));
    image::RgbImage::from_fn(4, 3, |x, y| image::Rgb([x as u8, y as u8, 9]))
        .save(&source)
        .unwrap();
    let request = serde_json::json!({
        "source_path": source.to_str(),
        "masks": [{"x": 1, "y": 1, "w": 2, "h": 1, "color": 4278190080u32}],
        "format": "png",
        "quality": 95,
        "out_path": output.to_str(),
    });
    let request_c = CString::new(request.to_string()).unwrap();
    let mut out: *mut c_char = std::ptr::null_mut();
    let code = stitch_redact(request_c.as_ptr(), &mut out);
    let json = unsafe { CStr::from_ptr(out) }
        .to_string_lossy()
        .into_owned();
    stitch_free_string(out);
    assert_eq!(code, 0, "redaction failed: {json}");
    let response: serde_json::Value = serde_json::from_str(&json).unwrap();
    assert!(response["ok"].as_bool().unwrap());
    let image = image::open(&output).unwrap().into_rgb8();
    assert_eq!(image.dimensions(), (4, 3));
    assert_eq!(image.get_pixel(1, 1).0, [0, 0, 0]);
    std::fs::remove_file(source).ok();
    std::fs::remove_file(output).ok();
}

#[test]
fn sample_mask_averages_returns_colors_in_request_order() {
    let source =
        std::env::temp_dir().join(format!("stitch_average_{}_source.png", std::process::id()));
    // Left half [0..8) is pure [20, 40, 60], right half [8..16) is pure [200, 210, 220],
    // with black text blocks inside each half.
    image::RgbImage::from_fn(16, 10, |x, y| {
        if ((2..6).contains(&x) || (10..14).contains(&x)) && (3..7).contains(&y) {
            image::Rgb([0, 0, 0])
        } else if x < 8 {
            image::Rgb([20, 40, 60])
        } else {
            image::Rgb([200, 210, 220])
        }
    })
    .save(&source)
    .unwrap();
    let request = serde_json::json!({
        "source_path": source.to_str(),
        "masks": [
            {"x": 10, "y": 3, "w": 4, "h": 4},
            {"x": 2, "y": 3, "w": 4, "h": 4},
        ],
    });
    let request_c = CString::new(request.to_string()).unwrap();
    let mut output: *mut c_char = std::ptr::null_mut();
    assert_eq!(
        stitch_sample_mask_averages(request_c.as_ptr(), &mut output),
        0,
    );
    let response = unsafe { CStr::from_ptr(output) }
        .to_string_lossy()
        .into_owned();
    stitch_free_string(output);
    let response: serde_json::Value = serde_json::from_str(&response).unwrap();
    assert_eq!(
        response["data"]["colors"],
        serde_json::json!([[200, 210, 220], [20, 40, 60]])
    );
    std::fs::remove_file(source).unwrap();
}

#[test]
fn redact_ffi_pixelate_roundtrip() {
    let dir = std::env::temp_dir();
    let source = dir.join(format!("stitch_pixelate_{}_source.png", std::process::id()));
    let output = dir.join(format!("stitch_pixelate_{}_output.png", std::process::id()));
    image::RgbImage::from_fn(8, 8, |x, _| {
        if x < 4 {
            image::Rgb([0, 0, 0])
        } else {
            image::Rgb([200, 100, 50])
        }
    })
    .save(&source)
    .unwrap();
    let request = serde_json::json!({
        "source_path": source.to_str(),
        "masks": [{"x": 2, "y": 0, "w": 4, "h": 4, "style": "pixelate", "pixel_size": 4}],
        "format": "png",
        "quality": 95,
        "out_path": output.to_str(),
    });
    let request_c = CString::new(request.to_string()).unwrap();
    let mut out: *mut c_char = std::ptr::null_mut();
    let code = stitch_redact(request_c.as_ptr(), &mut out);
    let json = unsafe { CStr::from_ptr(out) }
        .to_string_lossy()
        .into_owned();
    stitch_free_string(out);
    assert_eq!(code, 0, "pixelate redaction failed: {json}");
    let image = image::open(&output).unwrap().into_rgb8();
    assert_eq!(image.get_pixel(2, 0).0, [100, 50, 25]);
    assert_eq!(image.get_pixel(5, 3).0, [100, 50, 25]);
    std::fs::remove_file(source).ok();
    std::fs::remove_file(output).ok();
}

#[test]
fn sample_mask_averages_reports_out_of_bounds_rectangles() {
    let source =
        std::env::temp_dir().join(format!("stitch_average_{}_bounds.png", std::process::id()));
    image::RgbImage::from_pixel(4, 2, image::Rgb([10, 20, 30]))
        .save(&source)
        .unwrap();
    let request = serde_json::json!({
        "source_path": source.to_str(),
        "masks": [{"x": 3, "y": 0, "w": 2, "h": 1}],
    });
    let request_c = CString::new(request.to_string()).unwrap();
    let mut output: *mut c_char = std::ptr::null_mut();
    assert_eq!(
        stitch_sample_mask_averages(request_c.as_ptr(), &mut output),
        1,
    );
    let response = unsafe { CStr::from_ptr(output) }
        .to_string_lossy()
        .into_owned();
    stitch_free_string(output);
    let response: serde_json::Value = serde_json::from_str(&response).unwrap();
    assert!(response["error"].as_str().unwrap().contains("超出图片范围"));
    std::fs::remove_file(source).unwrap();
}
