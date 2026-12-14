import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/infrastructure/redaction/redaction_detection_image.dart';
import 'package:pixelforge/src/infrastructure/storage/image_orientation.dart';

const _fixture = 'rust/crates/stitch_core/src/image/fixtures/animated.webp';

void main() {
  testWidgets('animated WebP recognition uses the visible first frame', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('pf_webp_frame_');
      try {
        final source = await File(
          _fixture,
        ).copy('${directory.path}/source.webp');
        expect((await readImageOrientation(source)).animated, isTrue);
        final sourceCodec = await ui.instantiateImageCodec(
          await source.readAsBytes(),
        );
        expect(sourceCodec.frameCount, 2);
        sourceCodec.dispose();
        await withRedactionDetectionImage(source.path, (path) async {
          final codec = await ui.instantiateImageCodec(
            await File(path).readAsBytes(),
          );
          try {
            expect(codec.frameCount, 1);
            final image = (await codec.getNextFrame()).image;
            try {
              final data = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              expect(data.getUint8(0), greaterThanOrEqualTo(240));
              expect(data.getUint8(2), lessThanOrEqualTo(20));
              expect(data.getUint8(3), 255);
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
