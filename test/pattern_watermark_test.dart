import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/pattern_watermark_controller.dart';
import 'package:pixelforge/src/application/pattern_watermark_models.dart';
import 'package:pixelforge/src/application/pattern_watermark_placement.dart';
import 'package:pixelforge/src/application/pattern_watermark_stamp.dart';
import 'package:pixelforge/src/infrastructure/storage/pattern_watermark_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Pattern watermark placement & color', () {
    Uint8List buildSubjectCanvas(int width, int height) {
      final rgba = Uint8List(width * height * 4);
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final i = (y * width + x) * 4;
          final inSubject =
              x >= width * 0.32 &&
              x <= width * 0.68 &&
              y >= height * 0.32 &&
              y <= height * 0.68;
          if (inSubject) {
            // Checkerboard high-contrast subject
            final dark = ((x ~/ 4) + (y ~/ 4)).isEven;
            final v = dark ? 20 : 210;
            rgba[i] = v;
            rgba[i + 1] = v;
            rgba[i + 2] = v;
            rgba[i + 3] = 255;
          } else {
            rgba[i] = 250;
            rgba[i + 1] = 250;
            rgba[i + 2] = 250;
            rgba[i + 3] = 255;
          }
        }
      }
      return rgba;
    }

    test('overlapSubject stays near subject edge while avoidSubject moves to corner', () {
      const w = 128;
      const h = 128;
      final rgba = buildSubjectCanvas(w, h);

      final overlap = choosePatternPlacement(
        rgba,
        w,
        h,
        strategy: PatternPlacementStrategy.overlapSubject,
      );
      final avoid = choosePatternPlacement(
        rgba,
        w,
        h,
        strategy: PatternPlacementStrategy.avoidSubject,
      );

      final overlapDist = math.sqrt(
        math.pow(overlap.x - 0.5, 2) + math.pow(overlap.y - 0.5, 2),
      );
      final avoidDist = math.sqrt(
        math.pow(avoid.x - 0.5, 2) + math.pow(avoid.y - 0.5, 2),
      );

      // Overlap sits on the subject edge: neither dead center nor pushed to far corner.
      expect(overlapDist, greaterThan(0.10));
      expect(overlapDist, lessThan(avoidDist));
    });

    test('choosePatternColor picks light on dark backgrounds and dark on light', () {
      final dark = Uint8List(32 * 32 * 4);
      for (var i = 0; i < dark.length; i += 4) {
        dark[i] = 20;
        dark[i + 1] = 20;
        dark[i + 2] = 20;
        dark[i + 3] = 255;
      }
      final light = Uint8List(32 * 32 * 4)..fillRange(0, 32 * 32 * 4, 245);

      expect(
        choosePatternColor(dark, 32, 32, x: 0.5, y: 0.5),
        patternLightColor,
      );
      expect(
        choosePatternColor(light, 32, 32, x: 0.5, y: 0.5),
        patternDarkColor,
      );
    });

    test('choosePatternGlowColor extracts artwork hue and falls back to ice blue', () {
      // Pure white image -> ice blue fallback
      final white = Uint8List(32 * 32 * 4)..fillRange(0, 32 * 32 * 4, 255);
      expect(
        choosePatternGlowColor(white, 32, 32, x: 0.5, y: 0.5),
        patternDefaultGlowColor,
      );

      // Soft pink artwork -> warm pink/red glow (R > B, R > G)
      final pink = Uint8List(32 * 32 * 4);
      for (var i = 0; i < pink.length; i += 4) {
        pink[i] = 250;
        pink[i + 1] = 150;
        pink[i + 2] = 180;
        pink[i + 3] = 255;
      }
      final pinkGlow = Color(choosePatternGlowColor(pink, 32, 32, x: 0.5, y: 0.5));
      expect(pinkGlow.r, greaterThan(pinkGlow.g));
    });
  });

  group('Custom PNG stamp validation', () {
    test('rejects invalid signature and oversized payload', () {
      expect(
        () => validatePngStampBytes(Uint8List.fromList(List.filled(32, 0))),
        throwsFormatException,
      );
      expect(
        () => validatePngStampBytes(Uint8List(maxCustomStampBytes + 1)),
        throwsFormatException,
      );
    });

    test('accepts valid PNG header and reads exact dimensions', () {
      final bytes = Uint8List(24);
      bytes.setRange(0, 8, [137, 80, 78, 71, 13, 10, 26, 10]);
      bytes.setRange(12, 16, 'IHDR'.codeUnits);
      final view = ByteData.sublistView(bytes);
      view.setUint32(16, 320);
      view.setUint32(20, 160);
      final dims = validatePngStampBytes(bytes);
      expect(dims.width, 320);
      expect(dims.height, 160);
    });
  });

  group('PatternWatermarkController batch & persistence', () {
    testWidgets('handles multi-image overrides, strategy switch, and prefs', (
      tester,
    ) async {
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final dir = await Directory.systemTemp.createTemp('pf_pwm_test_');
        final img1 = File('${dir.path}/a.png');
        final img2 = File('${dir.path}/b.png');
        await _writeSolidPng(img1, Colors.white, 80, 60);
        await _writeSolidPng(img2, Colors.black, 60, 80);

        final controller = PatternWatermarkController(
          store: PatternWatermarkStore.withDirectory(dir),
          preferences: prefs,
          placementAnalyzer: (path, {required strategy}) async =>
              PatternPlacement(
                x: strategy == PatternPlacementStrategy.center ? 0.5 : 0.65,
                y: strategy == PatternPlacementStrategy.center ? 0.5 : 0.62,
                autoColor: patternDarkColor,
              ),
          colorAnalyzer: (path, {required x, required y}) async => (
            autoColor: patternLightColor,
            glowColor: 0xFFFF8BB3,
          ),
        );
        try {
          await controller.importImages([img1.path, img2.path]);
          expect(controller.jobs, hasLength(2));
          expect(controller.activeIndex, 0);

          controller.updateActivePosition(0.3, 0.4);
          expect(controller.jobs[0].effectiveX, closeTo(0.3, 1e-6));
          expect(controller.jobs[1].override, isNull);

          await controller.refreshActiveAutoColor();
          expect(controller.jobs[0].placement.autoColor, patternLightColor);

          final stampFile1 = File('${dir.path}/seal_a.png');
          final stampFile2 = File('${dir.path}/seal_b.png');
          await _writeSolidPng(stampFile1, Colors.white, 64, 64);
          await _writeSolidPng(stampFile2, Colors.black, 128, 64);
          await controller.importCustomPngStamp(stampFile1.path);
          await controller.importCustomPngStamp(stampFile2.path);
          expect(controller.savedStamps, hasLength(2));
          expect(controller.customStamp?.name, 'seal_b');

          controller.selectStamp(controller.savedStamps.first.id);
          expect(controller.customStamp?.name, 'seal_a');

          controller.setScale(1.3);
          controller.setOpacity(0.6);
          controller.setColorMode(PatternColorMode.original);
          await controller.setStrategy(PatternPlacementStrategy.center);
          expect(controller.jobs[0].override, isNull);
          expect(controller.jobs[0].placement.x, 0.5);

          controller.setMarkerKind(PatternMarkerKind.text);
          controller.setText('SAMPLE');
          expect(controller.canExport, isTrue);
          controller.setFontWeightIndex(2);

          final reloaded = PatternWatermarkController(
            store: PatternWatermarkStore.withDirectory(dir),
            preferences: prefs,
          );
          expect(reloaded.savedStamps, hasLength(2));
          expect(reloaded.customStamp?.name, 'seal_a');
          expect(reloaded.settings.markerKind, PatternMarkerKind.text);
          expect(reloaded.settings.text, 'SAMPLE');
          expect(reloaded.settings.fontWeightIndex, 2);
          expect(reloaded.settings.scale, closeTo(1.3, 1e-6));
          expect(reloaded.settings.opacity, closeTo(0.6, 1e-6));
          expect(reloaded.settings.colorMode, PatternColorMode.original);
          expect(
            reloaded.settings.strategy,
            PatternPlacementStrategy.center,
          );
          await reloaded.removeSavedStamp(reloaded.savedStamps.first.id);
          expect(reloaded.savedStamps, hasLength(1));
          expect(reloaded.customStamp?.name, 'seal_b');
          reloaded.dispose();
        } finally {
          controller.dispose();
          await dir.delete(recursive: true);
        }
      });
    });
  });
}

Future<void> _writeSolidPng(File file, Color color, int w, int h) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(w, h);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await file.writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
  } finally {
    image.dispose();
  }
}
