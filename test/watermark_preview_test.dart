import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/features/watermark/watermark_painter.dart';

const _sourceSize = Size(600, 400);
const _previewSize = Size(150, 100);
const _watermarkText = 'TEST';

void main() {
  testWidgets('watermark preview follows the source-size export layout', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = await _render(_sourceSize, (canvas) {
        paintWatermark(canvas, _sourceSize, _watermarkText);
      });
      final preview = await _render(_previewSize, (canvas) {
        WatermarkPainter(
          _watermarkText,
          _sourceSize,
        ).paint(canvas, _previewSize);
      });
      final expected = await _render(_previewSize, (canvas) {
        canvas.drawImageRect(
          source,
          Offset.zero & _sourceSize,
          Offset.zero & _previewSize,
          Paint()..filterQuality = FilterQuality.medium,
        );
      });
      final unscaled = await _render(_previewSize, (canvas) {
        paintWatermark(canvas, _previewSize, _watermarkText);
      });
      try {
        final previewBytes = await _rgba(preview);
        final expectedBytes = await _rgba(expected);
        final unscaledBytes = await _rgba(unscaled);
        var deviation = 0;
        var unscaledDeviation = 0;
        var signal = 0;
        for (var index = 0; index < previewBytes.length; index += 4) {
          deviation += (previewBytes[index] - expectedBytes[index]).abs();
          unscaledDeviation += (unscaledBytes[index] - expectedBytes[index])
              .abs();
          signal += expectedBytes[index];
        }
        expect(signal, greaterThan(0));
        expect(deviation / signal, lessThan(0.7));
        expect(deviation * 2, lessThan(unscaledDeviation));
      } finally {
        source.dispose();
        preview.dispose();
        expected.dispose();
        unscaled.dispose();
      }
    });
  });
}

Future<ui.Image> _render(Size size, void Function(Canvas) paint) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.black, BlendMode.src);
  paint(canvas);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(size.width.toInt(), size.height.toInt());
  } finally {
    picture.dispose();
  }
}

Future<List<int>> _rgba(ui.Image image) async {
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}
