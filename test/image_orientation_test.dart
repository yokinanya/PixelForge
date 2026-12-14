import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/watermark_renderer.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';
import 'package:pixelforge/src/infrastructure/storage/image_orientation.dart';
import 'package:pixelforge/src/infrastructure/storage/image_size_parser.dart';
import 'package:pixelforge/src/infrastructure/storage/orient_png_image.dart';

import 'support/image_metadata_fixtures.dart';

const _colors = <int>[
  0xff0000,
  0x00ff00,
  0x0000ff,
  0x00ffff,
  0xff00ff,
  0xffff00,
];
const _animatedGif =
    'R0lGODlhAgACAIAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQICgAAACwAAAAAAgACAID/AAAAAAACAoRRACH5BAgKAAAALAAAAAACAAIAgAAA/wAAAAIChFEAOw==';

void main() {
  _registerPngOrientationTest();
  _registerPngFileTest();
  _registerWebpMetadataTest();
  _registerAnimatedFrameTest();
}

void _registerPngOrientationTest() {
  testWidgets('all PNG orientations produce the expected pixel layout', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = await _createImage();
      final orders = <int, List<int>>{
        1: [0, 1, 2, 3, 4, 5],
        2: [2, 1, 0, 5, 4, 3],
        3: [5, 4, 3, 2, 1, 0],
        4: [3, 4, 5, 0, 1, 2],
        5: [0, 3, 1, 4, 2, 5],
        6: [3, 0, 4, 1, 5, 2],
        7: [5, 2, 4, 1, 3, 0],
        8: [2, 5, 1, 4, 0, 3],
      };
      try {
        for (final entry in orders.entries) {
          final oriented = await orientPngImage(source, entry.key);
          try {
            expect(await _imageColors(oriented), [
              for (final index in entry.value) _colors[index],
            ], reason: 'orientation ${entry.key}');
            expect(oriented.width, entry.key >= 5 ? 2 : 3);
            expect(oriented.height, entry.key >= 5 ? 3 : 2);
          } finally {
            if (!identical(oriented, source)) oriented.dispose();
          }
        }
      } finally {
        source.dispose();
      }
    });
  });
}

void _registerPngFileTest() {
  testWidgets('PNG size and first-frame provider apply EXIF orientation', (
    tester,
  ) async {
    await tester.runAsync(_verifyPngFile);
  });
}

void _registerWebpMetadataTest() {
  test('reads WebP EXIF after a large image chunk', () async {
    final directory = await Directory.systemTemp.createTemp('pf_webp_exif_');
    try {
      final file = File('${directory.path}/metadata.webp');
      await file.writeAsBytes(webpWithLateExif(6));
      final orientation = await readImageOrientation(file);
      final size = await readImageSize(file);
      expect(orientation.value, 6);
      expect((size.width, size.height), (2, 3));
    } finally {
      await directory.delete(recursive: true);
    }
  });
}

void _registerAnimatedFrameTest() {
  testWidgets('animated source preview uses its first frame', (tester) async {
    late Directory directory;
    late ImageStream stream;
    late ImageStreamListener listener;
    var deliveredFrames = 0;
    await tester.runAsync(() async {
      final ready = Completer<ui.Image>();
      directory = await Directory.systemTemp.createTemp('pf_first_frame_');
      final bytes = base64Decode(_animatedGif);
      final codec = await ui.instantiateImageCodec(bytes);
      expect(codec.frameCount, 2);
      codec.dispose();
      final file = File('${directory.path}/animation.gif');
      await file.writeAsBytes(bytes);
      stream = FirstFrameFileImage(file.path).resolve(ImageConfiguration.empty);
      listener = ImageStreamListener((info, _) {
        deliveredFrames++;
        if (!ready.isCompleted) ready.complete(info.image.clone());
      }, onError: (error, stack) => ready.completeError(error, stack));
      stream.addListener(listener);
      final image = await ready.future;
      try {
        expect(await _imageColors(image), everyElement(0xff0000));
      } finally {
        image.dispose();
      }
    });
    try {
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));
      expect(deliveredFrames, 1);
    } finally {
      stream.removeListener(listener);
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });
}

Future<void> _verifyPngFile() async {
  final directory = await Directory.systemTemp.createTemp('pf_orientation_');
  try {
    final source = await _createImage();
    final png = (await source.toByteData(format: ui.ImageByteFormat.png))!;
    source.dispose();
    final bytes = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    final file = File('${directory.path}/orientation.png');
    await file.writeAsBytes(pngWithExif(bytes, 6));
    final orientation = await readImageOrientation(file);
    final size = await readImageSize(file);
    expect(orientation.value, 6);
    expect((size.width, size.height), (2, 3));
    await _verifyPngProvider(file);
    final output = File('${directory.path}/watermarked.png');
    await WatermarkRenderer.render(
      sourcePath: file.path,
      text: 'stamp',
      outPath: output.path,
    );
    final outputSize = await readImageSize(output);
    expect((outputSize.width, outputSize.height), (2, 3));
    final lateFile = File('${directory.path}/late-exif.png');
    await lateFile.writeAsBytes(pngWithExif(bytes, 6, afterPixels: true));
    final lateSize = await readImageSize(lateFile);
    expect((lateSize.width, lateSize.height), (2, 3));
    final bigEndianFile = File('${directory.path}/big-endian.png');
    await bigEndianFile.writeAsBytes(pngWithExif(bytes, 8, bigEndian: true));
    expect((await readImageOrientation(bigEndianFile)).value, 8);
  } finally {
    await directory.delete(recursive: true);
  }
}

Future<void> _verifyPngProvider(File file) async {
  final image = await _resolveImage(FirstFrameFileImage(file.path));
  try {
    expect((image.width, image.height), (2, 3));
    expect(await _imageColors(image), [
      _colors[3],
      _colors[0],
      _colors[4],
      _colors[1],
      _colors[5],
      _colors[2],
    ]);
  } finally {
    image.dispose();
  }
  final thumbnail = await _resolveImage(
    FirstFrameFileImage(file.path, cacheWidth: 1),
  );
  try {
    expect((thumbnail.width, thumbnail.height), (1, 2));
  } finally {
    thumbnail.dispose();
  }
}

Future<ui.Image> _createImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (var index = 0; index < _colors.length; index++) {
    canvas.drawRect(
      Rect.fromLTWH((index % 3).toDouble(), (index ~/ 3).toDouble(), 1, 1),
      Paint()..color = Color(0xff000000 | _colors[index]),
    );
  }
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(3, 2);
  } finally {
    picture.dispose();
  }
}

Future<List<int>> _imageColors(ui.Image image) async {
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  return [
    for (var offset = 0; offset < bytes.length; offset += 4)
      (bytes[offset] << 16) | (bytes[offset + 1] << 8) | bytes[offset + 2],
  ];
}

Future<ui.Image> _resolveImage(ImageProvider provider) async {
  final stream = provider.resolve(ImageConfiguration.empty);
  final result = Completer<ui.Image>();
  final listener = ImageStreamListener(
    (info, _) => result.complete(info.image.clone()),
    onError: (error, stack) => result.completeError(error, stack),
  );
  stream.addListener(listener);
  try {
    return await result.future;
  } finally {
    stream.removeListener(listener);
  }
}
