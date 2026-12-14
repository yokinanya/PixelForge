import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/features/redaction/redaction_blur_overlay.dart';

const _canvasSize = 64;
const _mask = PixelRect(left: 24, top: 24, right: 40, bottom: 40);
const _translucentRed = Color.fromARGB(128, 255, 0, 0);

void main() {
  testWidgets('draws translucent input once inside and outside blur masks', (
    tester,
  ) async {
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(_testScene(boundaryKey));

    final pixels = await tester.runAsync(() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final bytes = Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      image.dispose();
      return bytes;
    });

    final outsideRed = _redAt(pixels!, 8, 32);
    final insideRed = _redAt(pixels, 32, 32);
    expect(outsideRed, 128);
    expect(insideRed, outsideRed);
  });
}

Widget _testScene(GlobalKey boundaryKey) => MaterialApp(
  home: Scaffold(
    backgroundColor: Colors.black,
    body: Center(
      child: RepaintBoundary(
        key: boundaryKey,
        child: SizedBox.square(
          dimension: _canvasSize.toDouble(),
          child: RedactionBlurredImage(
            masks: [
              MaskRegion(
                id: 'center',
                rect: _mask,
                sourceRect: _mask,
                source: MaskSource.manual,
                style: MaskStyle.blur,
                colorMode: MaskColorMode.fixed,
                color: Colors.black.toARGB32(),
                blurStrength: defaultMaskBlurStrength,
              ),
            ],
            scale: 1,
            child: const ColoredBox(color: _translucentRed),
          ),
        ),
      ),
    ),
  ),
);

int _redAt(Uint8List pixels, int x, int y) => pixels[(y * _canvasSize + x) * 4];
