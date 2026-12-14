import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/redaction_controller.dart';
import 'package:pixelforge/src/application/redaction_exporter.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/redaction/redaction_detector.dart';
import 'package:pixelforge/src/infrastructure/storage/redaction_store.dart';

const _imageSize = 20;

void main() {
  _registerExportLockTest();
  _registerAdaptivePreviewTest();
  _registerBlurStrengthTest();
}

void _registerExportLockTest() {
  testWidgets('export locks mask editing until its snapshot completes', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _withController((controller, engine, directory) async {
        controller.setMaskColor(Colors.black.toARGB32());
        controller.addManualRect(
          const PixelRect(left: 2, top: 2, right: 8, bottom: 8),
        );
        final export = controller.exportNow(
          outPath: '${directory.path}/output.png',
          format: ExportFormat.png,
        );
        await engine.exportStarted.future;
        expect(controller.exporting, isTrue);
        expect(
          () => controller.addManualRect(
            const PixelRect(left: 10, top: 10, right: 16, bottom: 16),
          ),
          throwsStateError,
        );
        expect(
          () => controller.setMaskColor(Colors.white.toARGB32()),
          throwsStateError,
        );
        expect(engine.exportedMasks, hasLength(1));
        engine.finishExport.complete();
        expect(await export, isTrue);
        expect(controller.exporting, isFalse);
      });
    });
  });
}

void _registerBlurStrengthTest() {
  testWidgets('blur strength updates every mask and export snapshot', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _withController((controller, engine, directory) async {
        controller.setMaskStyle(MaskStyle.blur);
        controller.addManualRect(
          const PixelRect(left: 2, top: 2, right: 8, bottom: 8),
        );
        expect(() => controller.setMaskBlurStrength(0.5), throwsArgumentError);
        expect(
          () => controller.setMaskBlurStrength(double.nan),
          throwsArgumentError,
        );
        controller.setMaskBlurStrength(12.5);
        expect(controller.maskBlurStrength, 12.5);
        expect(controller.masks.single.blurStrength, 12.5);
        final output = '${directory.path}/blur-output.png';
        final export = controller.exportNow(
          outPath: output,
          format: ExportFormat.png,
        );
        await engine.exportStarted.future;
        expect(engine.exportedMasks.single.blurStrength, 12.5);
        engine.finishExport.complete();
        expect(await export, isTrue);
      });
    });
  });
}

void _registerAdaptivePreviewTest() {
  testWidgets(
    'adaptive preview discards old colors and processes the latest masks',
    (tester) async {
      await tester.runAsync(() async {
        await _withController((controller, engine, _) async {
          controller.addManualRect(
            const PixelRect(left: 2, top: 2, right: 8, bottom: 8),
          );
          expect(engine.sampleRequests, hasLength(1));
          controller.addManualRect(
            const PixelRect(left: 10, top: 10, right: 16, bottom: 16),
          );
          expect(engine.sampleRequests, hasLength(1));
          engine.sampleRequests.first.complete([0xff112233]);
          await engine.secondSampleStarted.future;
          expect(controller.adaptivePreviewColors, isEmpty);
          final ready = Completer<void>();
          controller.addListener(() {
            if (!controller.adaptivePreviewing && !ready.isCompleted) {
              ready.complete();
            }
          });
          engine.sampleRequests.last.complete([0xff010203, 0xff040506]);
          await ready.future;
          expect(controller.adaptivePreviewColors.values, [
            0xff010203,
            0xff040506,
          ]);
        });
      });
    },
  );
}

Future<void> _withController(
  Future<void> Function(
    RedactionController controller,
    _ControlledEngine engine,
    Directory directory,
  )
  body,
) async {
  final directory = await Directory.systemTemp.createTemp('pf_redaction_race_');
  final source = File('${directory.path}/source.png');
  await _writeImage(source);
  final engine = _ControlledEngine();
  final controller = RedactionController(
    store: RedactionStore.withDirectory(directory),
    detector: const _EmptyDetector(),
    engine: engine,
  );
  try {
    await controller.importImage(source.path);
    expect(controller.stage, RedactionStage.editing);
    await body(controller, engine, directory);
  } finally {
    controller.dispose();
    await directory.delete(recursive: true);
  }
}

Future<void> _writeImage(File output) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Colors.white, BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(_imageSize, _imageSize);
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await output.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } finally {
    image.dispose();
    picture.dispose();
  }
}

class _EmptyDetector implements RedactionDetector {
  const _EmptyDetector();

  @override
  Future<RedactionDetectionResult> analyze(String imagePath) async =>
      const RedactionDetectionResult(
        size: ImageSize(_imageSize, _imageSize),
        rawDetections: [],
      );
}

class _ControlledEngine implements RedactionEngine {
  final exportStarted = Completer<void>();
  final finishExport = Completer<void>();
  final secondSampleStarted = Completer<void>();
  final sampleRequests = <Completer<List<int>>>[];
  List<MaskRegion> exportedMasks = const [];

  @override
  bool get available => true;

  @override
  Future<void> export({
    required String sourcePath,
    required List<MaskRegion> masks,
    required ExportFormat format,
    required int quality,
    required String outPath,
  }) async {
    exportedMasks = List.unmodifiable(masks);
    exportStarted.complete();
    await finishExport.future;
  }

  @override
  Future<List<int>> sampleMaskAverages(
    String sourcePath, {
    required List<Map<String, int>> masks,
  }) {
    final result = Completer<List<int>>();
    sampleRequests.add(result);
    if (sampleRequests.length == 2) secondSampleStarted.complete();
    return result.future;
  }
}
