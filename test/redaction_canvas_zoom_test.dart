import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';
import 'package:pixelforge/src/features/redaction/redaction_canvas.dart';

const _sourceSize = 1600;
const _viewportSize = 300.0;
const _initialCacheWidth = 900;
const _zoomedCacheWidth = _sourceSize;

void main() {
  late Directory fixtureDirectory;
  late File sourceFile;

  setUpAll(() async {
    fixtureDirectory = await Directory.systemTemp.createTemp(
      'pixelforge_redaction_zoom_',
    );
    sourceFile = File('${fixtureDirectory.path}/source.png');
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
    final image = await recorder.endRecording().toImage(
      _sourceSize,
      _sourceSize,
    );
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await sourceFile.writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    image.dispose();
  });

  tearDownAll(() async {
    await fixtureDirectory.delete(recursive: true);
  });

  testWidgets('decodes more source pixels after zoom ends', (tester) async {
    await tester.runAsync(() async {
      await _precache(sourceFile, _initialCacheWidth);
      await _precache(sourceFile, _zoomedCacheWidth);
    });
    await tester.pumpWidget(_canvasScene(sourceFile));
    expect(_sourceCacheWidth(tester), _initialCacheWidth);

    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    viewer.transformationController!.value = Matrix4.diagonal3Values(2, 2, 1);
    viewer.onInteractionEnd!(ScaleEndDetails());
    await tester.pump();

    expect(_sourceCacheWidth(tester), _zoomedCacheWidth);
  });
}

Future<void> _precache(File file, int width) async {
  final stream = FirstFrameFileImage(
    file.path,
    cacheWidth: width,
  ).resolve(ImageConfiguration.empty);
  final ready = Completer<void>();
  final listener = ImageStreamListener(
    (_, _) => ready.complete(),
    onError: (error, stack) => ready.completeError(error, stack),
  );
  stream.addListener(listener);
  try {
    await ready.future;
  } finally {
    stream.removeListener(listener);
  }
}

Widget _canvasScene(File sourceFile) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox.square(
        dimension: _viewportSize,
        child: RedactionCanvas(
          path: sourceFile.path,
          size: const ImageSize(_sourceSize, _sourceSize),
          candidates: const [],
          masks: const [],
          mode: RedactionInteractionMode.normal,
          onSelectCandidate: (_) {},
          onAddManualRect: (_) {},
        ),
      ),
    ),
  ),
);

int? _sourceCacheWidth(WidgetTester tester) =>
    (tester.widget<Image>(find.byType(Image).first).image
            as FirstFrameFileImage)
        .cacheWidth;
