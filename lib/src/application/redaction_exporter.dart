/// Native export adapter for redaction masks.
library;

import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/ffi/rust_bridge.dart';

abstract interface class RedactionEngine {
  bool get available;

  Future<void> export({
    required String sourcePath,
    required List<MaskRegion> masks,
    required ExportFormat format,
    required int quality,
    required String outPath,
  });

  Future<List<int>> sampleMaskAverages(
    String sourcePath, {
    required List<Map<String, int>> masks,
  });
}

class RedactionExporter implements RedactionEngine {
  const RedactionExporter(this.bridge);

  final RustBridge? bridge;

  @override
  bool get available => bridge != null;

  @override
  Future<void> export({
    required String sourcePath,
    required List<MaskRegion> masks,
    required ExportFormat format,
    required int quality,
    required String outPath,
  }) async {
    final native = bridge;
    if (native == null) throw RustBridgeUnavailable();
    await runRedactionInIsolate(
      RedactionRequest(
        sourcePath: sourcePath,
        masks: [
          for (final mask in masks)
            {
              ...mask.rect.toEnclosingPixelBounds(),
              'color': mask.color,
              'style': mask.style.name,
              'blur_strength': mask.blurStrength,
              'pixel_size': mask.pixelSize,
              'adaptive': mask.colorMode == MaskColorMode.adaptive,
            },
        ],
        format: format,
        quality: quality,
        outPath: outPath,
      ),
    );
  }

  @override
  Future<List<int>> sampleMaskAverages(
    String sourcePath, {
    required List<Map<String, int>> masks,
  }) {
    if (!available) throw RustBridgeUnavailable();
    return runSampleMaskAveragesInIsolate(sourcePath, masks: masks);
  }
}
