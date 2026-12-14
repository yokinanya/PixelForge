/// Apply PNG EXIF orientation to a Flutter-decoded image.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

Future<ui.Image> orientPngImage(ui.Image source, int orientation) async {
  if (orientation == 1) return source;
  final width = source.width.toDouble();
  final height = source.height.toDouble();
  final swapsDimensions = orientation >= 5;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.transform(_orientationMatrix(orientation, width, height));
  canvas.drawImage(source, ui.Offset.zero, ui.Paint());
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(
      swapsDimensions ? source.height : source.width,
      swapsDimensions ? source.width : source.height,
    );
  } finally {
    picture.dispose();
  }
}

Float64List _orientationMatrix(int orientation, double width, double height) {
  final (a, b, c, d, x, y) = switch (orientation) {
    2 => (-1.0, 0.0, 0.0, 1.0, width, 0.0),
    3 => (-1.0, 0.0, 0.0, -1.0, width, height),
    4 => (1.0, 0.0, 0.0, -1.0, 0.0, height),
    5 => (0.0, 1.0, 1.0, 0.0, 0.0, 0.0),
    6 => (0.0, 1.0, -1.0, 0.0, height, 0.0),
    7 => (0.0, -1.0, -1.0, 0.0, height, width),
    8 => (0.0, -1.0, 1.0, 0.0, 0.0, width),
    _ => throw ArgumentError.value(orientation, 'orientation'),
  };
  return Float64List.fromList([a, b, 0, 0, c, d, 0, 0, 0, 0, 1, 0, x, y, 0, 1]);
}
