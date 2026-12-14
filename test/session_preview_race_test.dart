import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/session_controller.dart';
import 'package:pixelforge/src/application/stitch_engine.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/ffi/rust_bridge.dart';
import 'package:pixelforge/src/infrastructure/storage/temp_store.dart';

void main() {
  _registerPreviewTest();
  _registerExportTest();
}

void _registerPreviewTest() {
  testWidgets(
    'changed settings clear the old preview until regeneration ends',
    (tester) async {
      await tester.runAsync(() async {
        await _withSession((session, engine, _) async {
          final initial = session.refreshPreview();
          engine.complete(0);
          await initial;
          expect(session.previewPath, isNotNull);
          final ready = Completer<void>();
          session.addListener(() {
            if (!session.previewing &&
                session.previewPath != null &&
                !ready.isCompleted) {
              ready.complete();
            }
          });
          _changeCropSettings(session);
          expect(session.previewPath, isNull);
          expect(session.previewing, isTrue);
          expect(engine.requests, hasLength(2));
          engine.complete(1);
          await ready.future;
          expect(session.previewPath, isNotNull);
        });
      });
    },
  );
}

void _registerExportTest() {
  testWidgets('stale export reports failure without deleting the target', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _withSession((session, engine, directory) async {
        final output = File('${directory.path}/existing.png');
        await output.writeAsString('existing file');
        final export = session.exportNow(
          outPath: output.path,
          outFormat: 'png',
        );
        expect(session.exporting, isTrue);
        expect(engine.requests, hasLength(1));
        _changeCropSettings(session, refreshPreview: false);
        engine.complete(0);
        expect(await export, isFalse);
        expect(session.lastError, contains('结果与当前预览不一致'));
        expect(await output.readAsString(), 'existing file');
      });
    });
  });
}

void _changeCropSettings(
  SessionController session, {
  bool refreshPreview = true,
}) {
  final settings = session.exportSettings;
  session.applyExportSettings(
    format: settings.format,
    jpegQuality: settings.jpegQuality,
    outputWidth: settings.outputWidth,
    removeStatusBar: !settings.removeStatusBar,
    trimBottomWhitespace: settings.trimBottomWhitespace,
    retainedBottomEdge: settings.retainedBottomEdge,
    refreshPreview: refreshPreview,
  );
}

Future<void> _withSession(
  Future<void> Function(
    SessionController session,
    _ControlledStitchEngine engine,
    Directory directory,
  )
  body,
) async {
  final directory = await Directory.systemTemp.createTemp('pf_stitch_race_');
  await Directory('${directory.path}/stitch_preview').create();
  final source = File('${directory.path}/source.png');
  await _writeImage(source);
  final engine = _ControlledStitchEngine();
  final session = SessionController(
    store: TempStore.withDirectory(directory),
    engine: engine,
  );
  try {
    await session.addImages([source.path]);
    await body(session, engine, directory);
  } finally {
    session.dispose();
    await directory.delete(recursive: true);
  }
}

Future<void> _writeImage(File output) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Colors.white, BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(20, 20);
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

class _ControlledStitchEngine implements StitchEngine {
  final requests = <ComposeRequest>[];
  final completions = <Completer<(int, int)>>[];

  @override
  bool get available => true;

  @override
  Future<PairAnalysis> analyzePair(String topPath, String bottomPath) =>
      throw UnimplementedError('This fixture contains one image');

  @override
  Future<(int, int)> compose(ComposeRequest request) {
    requests.add(request);
    final completion = Completer<(int, int)>();
    completions.add(completion);
    return completion.future;
  }

  void complete(int index) => completions[index].complete((20, 20));
}
