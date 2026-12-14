import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/compose_request_builder.dart';
import 'package:pixelforge/src/application/session_models.dart';
import 'package:pixelforge/src/domain/models.dart';

void main() {
  test('custom output width reaches the native compose request unchanged', () {
    final request = buildComposeRequest(
      images: const [
        SessionImage(path: 'source.png', size: ImageSize(1080, 800)),
      ],
      seams: const [],
      settings: ExportSettings(),
      outPath: 'output.png',
      format: ExportFormat.png,
      scalePercent: 100,
      outputWidth: 1000,
    );

    expect(request.toJson()['output_width'], 1000);
  });

  test('preset export widths omit the custom output width', () {
    final request = buildComposeRequest(
      images: const [
        SessionImage(path: 'source.png', size: ImageSize(1080, 800)),
      ],
      seams: const [],
      settings: ExportSettings(),
      outPath: 'output.png',
      format: ExportFormat.png,
      scalePercent: 75,
    );

    expect(request.toJson().containsKey('output_width'), isFalse);
  });
}
