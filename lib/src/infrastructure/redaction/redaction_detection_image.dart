/// Prepare the exact displayed static image for Android image recognition.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:path_provider/path_provider.dart';
import 'package:pixelforge/src/infrastructure/storage/image_orientation.dart';
import 'package:pixelforge/src/infrastructure/storage/orient_png_image.dart';

Future<T> withRedactionDetectionImage<T>(
  String sourcePath,
  Future<T> Function(String path) recognize, {
  Future<Directory> Function()? cacheDirectory,
}) async {
  final metadata = await readImageOrientation(File(sourcePath));
  if (!_requiresCanonicalFrame(metadata)) return recognize(sourcePath);
  final cache = await (cacheDirectory ?? getTemporaryDirectory)();
  final directory = await cache.createTemp('redaction_detection_');
  Object? operationError;
  StackTrace? operationStack;
  late T result;
  try {
    final path = '${directory.path}/preview-frame.png';
    await _writeFirstFrame(sourcePath, path, metadata);
    result = await recognize(path);
  } catch (error, stack) {
    operationError = error;
    operationStack = stack;
  }
  try {
    await directory.delete(recursive: true);
  } catch (error, stack) {
    if (operationError != null) {
      throw StateError('识别失败：$operationError；清理临时图片失败：$error');
    }
    Error.throwWithStackTrace(error, stack);
  }
  if (operationError != null) {
    Error.throwWithStackTrace(operationError, operationStack!);
  }
  return result;
}

bool _requiresCanonicalFrame(ImageOrientation metadata) =>
    metadata.container == ImageContainer.gif ||
    metadata.animated ||
    (metadata.container != ImageContainer.other && metadata.value != 1);

Future<void> _writeFirstFrame(
  String sourcePath,
  String outputPath,
  ImageOrientation metadata,
) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(sourcePath);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        await _writeFrame(codec, outputPath, metadata);
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Future<void> _writeFrame(
  ui.Codec codec,
  String outputPath,
  ImageOrientation metadata,
) async {
  final decoded = (await codec.getNextFrame()).image;
  try {
    final image = metadata.container == ImageContainer.png
        ? await orientPngImage(decoded, metadata.value)
        : decoded;
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) throw StateError('无法生成识别用预览图片');
      await File(outputPath).writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      if (!identical(image, decoded)) image.dispose();
    }
  } finally {
    decoded.dispose();
  }
}
