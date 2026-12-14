import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/infrastructure/redaction/redaction_detection_image.dart';

// A red default PNG image and a separate blue first APNG frame.
const _apngWithSeparateDefault =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAACGFjVEwAAAABAAAAALQt6aAAAAAUSURBVHgBAQkA9v8A/wAA//8AAP8R9wP93vnQ3QAAABpmY1RMAAAAAAAAAAEAAAABAAAAAQAAAAAAAQAeAACA3uS8AAAAFGZkQVQAAAABeAEBBQD6/wAAAP//AwIB/y+0e00AAAAASUVORK5CYII=';
const _partialGif =
    'R0lGODlhAgABAJEAAAAAAP8AAAAA/wAAACH5BAQAAAAALAEAAAABAAEAAAICTAEAIfkEBAAAAAAsAAAAAAIAAQAAAgKUCgA7';

void main() {
  _registerApngTest();
  _registerCleanupTest();
  _registerPartialGifTest();
}

void _registerApngTest() {
  testWidgets('recognition sees the APNG image displayed by Flutter', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('pf_detection_');
      String? temporaryPath;
      try {
        final source = File('${directory.path}/source.png');
        await source.writeAsBytes(base64Decode(_apngWithSeparateDefault));
        await withRedactionDetectionImage(source.path, (path) async {
          temporaryPath = path;
          final codec = await ui.instantiateImageCodec(
            await File(path).readAsBytes(),
          );
          try {
            expect(codec.frameCount, 1);
            final image = (await codec.getNextFrame()).image;
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              expect(bytes.getUint8(0), 255);
              expect(bytes.getUint8(3), 255);
              expect(bytes.getUint8(4), 255);
              expect(bytes.getUint8(6), 0);
              expect(bytes.getUint8(7), 255);
            } finally {
              image.dispose();
            }
          } finally {
            codec.dispose();
          }
        }, cacheDirectory: () async => directory);
        expect(await File(temporaryPath!).exists(), isFalse);
        expect(await source.exists(), isTrue);
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });
}

void _registerCleanupTest() {
  testWidgets('temporary recognition frame is removed on failure', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('pf_detection_');
      String? temporaryPath;
      try {
        final source = File('${directory.path}/source.png');
        await source.writeAsBytes(base64Decode(_apngWithSeparateDefault));
        await expectLater(
          withRedactionDetectionImage(source.path, (path) async {
            temporaryPath = path;
            throw StateError('recognition failed');
          }, cacheDirectory: () async => directory),
          throwsStateError,
        );
        expect(await File(temporaryPath!).exists(), isFalse);
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });
}

void _registerPartialGifTest() {
  testWidgets('partial GIF frame uses the same transparent canvas', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('pf_detection_');
      try {
        final source = File('${directory.path}/source.gif');
        await source.writeAsBytes(base64Decode(_partialGif));
        await withRedactionDetectionImage(source.path, (path) async {
          final codec = await ui.instantiateImageCodec(
            await File(path).readAsBytes(),
          );
          try {
            final image = (await codec.getNextFrame()).image;
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              expect(bytes.getUint8(3), 0);
              expect(bytes.getUint8(4), 255);
              expect(bytes.getUint8(7), 255);
            } finally {
              image.dispose();
            }
          } finally {
            codec.dispose();
          }
        }, cacheDirectory: () async => directory);
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });
}
