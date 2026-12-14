/// Full-resolution renderer for pattern/stamp watermarks.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/pattern_watermark_models.dart';
import 'package:pixelforge/src/application/pattern_watermark_stamp.dart';
import 'package:pixelforge/src/infrastructure/storage/image_orientation.dart';
import 'package:pixelforge/src/infrastructure/storage/orient_png_image.dart';

class PatternWatermarkRenderer {
  const PatternWatermarkRenderer._();

  static Future<void> render({
    required PatternWatermarkJob job,
    required PatternWatermarkSettings settings,
    required String outPath,
    CustomStampAsset? customStamp,
  }) async {
    final orientation = await readImageOrientation(File(job.path));
    final source = await _decodeOrientedImage(job.path, orientation);
    ui.Image? stampImage;
    try {
      if (settings.markerKind == PatternMarkerKind.stamp) {
        if (customStamp == null) throw StateError('请先导入 PNG 水印图案');
        stampImage = await _decodeRawImage(customStamp.path);
      }
      final size = Size(source.width.toDouble(), source.height.toDouble());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImage(source, Offset.zero, Paint());
      paintPatternWatermark(
        canvas: canvas,
        canvasSize: size,
        settings: settings,
        placement: job.placement,
        override: job.override,
        customStampImage: stampImage,
        customStampAspectRatio: customStamp?.aspectRatio ?? 1.0,
      );
      final output = await recorder.endRecording().toImage(
        source.width,
        source.height,
      );
      try {
        final outputData = await output.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (outputData == null) throw StateError('无法生成图案水印图片');
        await _writeAtomic(
          outPath,
          outputData.buffer.asUint8List(
            outputData.offsetInBytes,
            outputData.lengthInBytes,
          ),
        );
      } finally {
        output.dispose();
      }
    } finally {
      stampImage?.dispose();
      source.dispose();
    }
  }

  static Future<ui.Image> _decodeOrientedImage(
    String path,
    ImageOrientation orientation,
  ) async {
    final decoded = await _decodeRawImage(path);
    if (orientation.container != ImageContainer.png || orientation.value == 1) {
      return decoded;
    }
    try {
      final oriented = await orientPngImage(decoded, orientation.value);
      if (!identical(oriented, decoded)) decoded.dispose();
      return oriented;
    } catch (_) {
      decoded.dispose();
      rethrow;
    }
  }

  static Future<ui.Image> _decodeRawImage(String path) async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final codec = await descriptor.instantiateCodec();
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  static Future<void> _writeAtomic(String outPath, List<int> bytes) async {
    final temporaryPath =
        '$outPath.tmp-${DateTime.now().microsecondsSinceEpoch}';
    final temporary = File(temporaryPath);
    try {
      await temporary.writeAsBytes(bytes);
      final target = File(outPath);
      if (await target.exists()) await target.delete();
      await temporary.rename(outPath);
    } catch (_) {
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
  }
}
