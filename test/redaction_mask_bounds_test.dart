import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/redaction_models.dart';

void main() {
  test(
    'rounds fractional mask edges outward while staying in image bounds',
    () {
      const imageWidth = 100;
      const imageHeight = 20;
      final mask = PixelRect(
        left: 10.5,
        top: 0.5,
        right: imageWidth.toDouble(),
        bottom: 10.5,
      );

      final bounds = mask.toEnclosingPixelBounds();

      expect(bounds, {'x': 10, 'y': 0, 'w': 90, 'h': 11});
      expect(bounds['x']! + bounds['w']!, lessThanOrEqualTo(imageWidth));
      expect(bounds['y']! + bounds['h']!, lessThanOrEqualTo(imageHeight));
      expect(bounds['x']!.toDouble(), lessThanOrEqualTo(mask.left));
      expect(
        (bounds['x']! + bounds['w']!).toDouble(),
        greaterThanOrEqualTo(mask.right),
      );
    },
  );
}
