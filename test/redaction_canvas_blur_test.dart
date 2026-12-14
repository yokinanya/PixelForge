import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';
import 'package:pixelforge/src/features/redaction/redaction_canvas.dart';

const _sourceSize = 160;
const _softBlurSigma = 2.0;
const _sourceBlurSigma = 8.0;
const _edgeX = _sourceSize ~/ 2;
const _sampleY = _sourceSize ~/ 2;
const _sampleXs = <int>[72, 76, 80, 84, 88];
const _softBlurOffset = _overlapMaskOffset + _sourceSize;
const _halfScaleOffset = _sourceSize;
const _singleMaskOffset = _halfScaleOffset + _sourceSize ~/ 2;
const _overlapMaskOffset = _singleMaskOffset + _sourceSize;
// Rust PNG export values at y=80 with sigma 8 and a mask spanning x=40..120.
const _nativeExportRedSamples = <int>[44, 84, 134, 182, 218];
const _exportColorTolerance = 10;
const _scaledColorTolerance = 16;
const _referenceColorTolerance = 3;
const _overlapColorTolerance = 1;

void main() {
  late Directory fixtureDirectory;
  late File sourceFile;
  late _Raster expectedBlur;

  setUpAll(() async {
    fixtureDirectory = await Directory.systemTemp.createTemp(
      'pixelforge_redaction_blur_',
    );
    sourceFile = File('${fixtureDirectory.path}/edge.png');
    final source = await _writeEdgeImage(sourceFile);
    expectedBlur = await _blurSource(source);
    source.dispose();
  });

  tearDownAll(() async {
    await fixtureDirectory.delete(recursive: true);
  });

  testWidgets('blur preview matches source scale and does not stack', (
    tester,
  ) async {
    final cases = await _renderCases(tester: tester, sourceFile: sourceFile);
    _expectBlurCases(cases, expectedBlur);
    _expectBlurStrengthChanges(cases);
  });
}

void _expectBlurCases(_CanvasCases cases, _Raster expectedBlur) {
  for (var index = 0; index < _sampleXs.length; index++) {
    final sourceX = _sampleXs[index];
    final expected = expectedBlur.redAt(sourceX, _sampleY);
    final nativeExpected = _nativeExportRedSamples[index];
    final fullPixel = cases.fullScale.redAt(sourceX, _sampleY);
    final halfPixel = cases.halfScale.redAt(sourceX ~/ 2, _sampleY ~/ 2);
    expect(
      (fullPixel - expected).abs(),
      lessThanOrEqualTo(_referenceColorTolerance),
      reason: 'full scale should use the source 8 pixel blur at x=$sourceX',
    );
    expect(
      (fullPixel - nativeExpected).abs(),
      lessThanOrEqualTo(_exportColorTolerance),
      reason: 'full-scale preview should match Rust export at x=$sourceX',
    );
    expect(
      (halfPixel - fullPixel).abs(),
      lessThanOrEqualTo(_scaledColorTolerance),
      reason: 'half scale should preserve source-space blur at x=$sourceX',
    );
    expect(
      (halfPixel - nativeExpected).abs(),
      lessThanOrEqualTo(_scaledColorTolerance),
      reason: 'half-scale preview should match Rust export at x=$sourceX',
    );
    expect(
      (cases.overlappingMasks.redAt(sourceX, _sampleY) -
              cases.singleMask.redAt(sourceX, _sampleY))
          .abs(),
      lessThanOrEqualTo(_overlapColorTolerance),
      reason: 'overlap must match one blur pass at x=$sourceX',
    );
  }
  _expectUnmaskedPixels(cases.fullScale, blackX: 20, whiteX: 140, y: 80);
  _expectUnmaskedPixels(cases.halfScale, blackX: 10, whiteX: 70, y: 40);
  _expectUnmaskedPixels(cases.singleMask, blackX: 20, whiteX: 140, y: 80);
  _expectUnmaskedPixels(cases.overlappingMasks, blackX: 20, whiteX: 140, y: 80);
}

void _expectUnmaskedPixels(
  _Raster raster, {
  required int blackX,
  required int whiteX,
  required int y,
}) {
  expect(raster.redAt(blackX, y), 0, reason: 'unmasked black pixel changed');
  expect(raster.redAt(whiteX, y), 255, reason: 'unmasked white pixel changed');
}

MaskRegion _blurMask(double left, double right, {required double sigma}) {
  final rect = PixelRect(left: left, top: 32, right: right, bottom: 128);
  return MaskRegion(
    id: 'mask_${left}_$right',
    rect: rect,
    sourceRect: rect,
    source: MaskSource.manual,
    style: MaskStyle.blur,
    colorMode: MaskColorMode.fixed,
    color: Colors.black.toARGB32(),
    blurStrength: sigma,
  );
}

Future<_CanvasCases> _renderCases({
  required WidgetTester tester,
  required File sourceFile,
}) async {
  await _precacheSource(
    tester: tester,
    sourceFile: sourceFile,
    displaySize: _sourceSize,
  );
  await _precacheSource(
    tester: tester,
    sourceFile: sourceFile,
    displaySize: _sourceSize ~/ 2,
  );
  final rowKey = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: rowKey,
            child: _caseRow(sourceFile: sourceFile),
          ),
        ),
      ),
    ),
  );
  final row = await _captureCanvas(tester: tester, key: rowKey);
  return _CanvasCases(
    fullScale: row.crop(left: 0, width: _sourceSize),
    halfScale: row.crop(left: _halfScaleOffset, width: _sourceSize ~/ 2),
    softBlur: row.crop(left: _softBlurOffset, width: _sourceSize),
    singleMask: row.crop(left: _singleMaskOffset, width: _sourceSize),
    overlappingMasks: row.crop(left: _overlapMaskOffset, width: _sourceSize),
  );
}

Widget _caseRow({required File sourceFile}) => Row(
  mainAxisSize: MainAxisSize.min,
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    _canvasCase(
      sourceFile: sourceFile,
      displaySize: _sourceSize,
      masks: [_blurMask(40, 120, sigma: _sourceBlurSigma)],
    ),
    _canvasCase(
      sourceFile: sourceFile,
      displaySize: _sourceSize ~/ 2,
      masks: [_blurMask(40, 120, sigma: _sourceBlurSigma)],
    ),
    _canvasCase(
      sourceFile: sourceFile,
      displaySize: _sourceSize,
      masks: [_blurMask(40, 120, sigma: _sourceBlurSigma)],
    ),
    _canvasCase(
      sourceFile: sourceFile,
      displaySize: _sourceSize,
      masks: [
        _blurMask(40, 96, sigma: _sourceBlurSigma),
        _blurMask(64, 120, sigma: _sourceBlurSigma),
      ],
    ),
    _canvasCase(
      sourceFile: sourceFile,
      displaySize: _sourceSize,
      masks: [_blurMask(40, 120, sigma: _softBlurSigma)],
    ),
  ],
);

Widget _canvasCase({
  required File sourceFile,
  required int displaySize,
  required List<MaskRegion> masks,
}) => SizedBox.square(
  dimension: displaySize.toDouble(),
  child: RedactionCanvas(
    path: sourceFile.path,
    size: const ImageSize(_sourceSize, _sourceSize),
    candidates: const [],
    masks: masks,
    mode: RedactionInteractionMode.normal,
    onSelectCandidate: (_) {},
    onAddManualRect: (_) {},
  ),
);

Future<_Raster> _captureCanvas({
  required WidgetTester tester,
  required GlobalKey key,
}) async {
  final raster = await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final result = _Raster(
      image.width,
      image.height,
      Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ),
    );
    image.dispose();
    return result;
  });
  return raster!;
}

Future<void> _precacheSource({
  required WidgetTester tester,
  required File sourceFile,
  required int displaySize,
}) async {
  await tester.runAsync(() async {
    final cacheWidth = (displaySize * tester.view.devicePixelRatio)
        .ceil()
        .clamp(1, _sourceSize);
    final provider = FirstFrameFileImage(
      sourceFile.path,
      cacheWidth: cacheWidth,
    );
    final stream = provider.resolve(ImageConfiguration.empty);
    final ready = Completer<void>();
    final listener = ImageStreamListener(
      (_, _) => ready.complete(),
      onError: (error, stackTrace) => ready.completeError(error, stackTrace),
    );
    stream.addListener(listener);
    try {
      await ready.future;
    } finally {
      stream.removeListener(listener);
    }
  });
}

Future<ui.Image> _writeEdgeImage(File file) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(Colors.black, BlendMode.src);
  canvas.drawRect(
    Rect.fromLTWH(
      _edgeX.toDouble(),
      0,
      _sourceSize / 2,
      _sourceSize.toDouble(),
    ),
    Paint()..color = Colors.white,
  );
  final image = await recorder.endRecording().toImage(_sourceSize, _sourceSize);
  final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  await file.writeAsBytes(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
  return image;
}

Future<_Raster> _blurSource(ui.Image source) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final bounds = Rect.fromLTWH(
    0,
    0,
    _sourceSize.toDouble(),
    _sourceSize.toDouble(),
  );
  canvas.saveLayer(
    bounds,
    Paint()
      ..imageFilter = ui.ImageFilter.blur(
        sigmaX: _sourceBlurSigma,
        sigmaY: _sourceBlurSigma,
      ),
  );
  canvas.drawImage(source, Offset.zero, Paint());
  canvas.restore();
  final image = await recorder.endRecording().toImage(_sourceSize, _sourceSize);
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final raster = _Raster(
    image.width,
    image.height,
    Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    ),
  );
  image.dispose();
  return raster;
}

class _Raster {
  const _Raster(this.width, this.height, this.bytes);

  final int width;
  final int height;
  final Uint8List bytes;

  int redAt(int x, int y) => bytes[(y * width + x) * 4];

  _Raster crop({required int left, required int width}) {
    final cropped = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      final sourceStart = (y * this.width + left) * 4;
      final targetStart = y * width * 4;
      cropped.setRange(
        targetStart,
        targetStart + width * 4,
        bytes,
        sourceStart,
      );
    }
    return _Raster(width, height, cropped);
  }
}

class _CanvasCases {
  const _CanvasCases({
    required this.fullScale,
    required this.softBlur,
    required this.halfScale,
    required this.singleMask,
    required this.overlappingMasks,
  });

  final _Raster fullScale;
  final _Raster softBlur;
  final _Raster halfScale;
  final _Raster singleMask;
  final _Raster overlappingMasks;
}

void _expectBlurStrengthChanges(_CanvasCases cases) {
  final soft = cases.softBlur.redAt(_edgeX, _sampleY);
  final standard = cases.fullScale.redAt(_edgeX, _sampleY);
  expect(
    (soft - standard).abs(),
    greaterThanOrEqualTo(3),
    reason: 'a lower blur strength must produce a visibly sharper transition',
  );
}

