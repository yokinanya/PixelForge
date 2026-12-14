/// Displays the first frame used by the image-processing pipelines.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:pixelforge/src/infrastructure/storage/image_orientation.dart';
import 'package:pixelforge/src/infrastructure/storage/orient_png_image.dart';

class StaticImageFile extends StatelessWidget {
  const StaticImageFile({
    super.key,
    required this.path,
    this.cacheWidth,
    this.fit,
    this.filterQuality = FilterQuality.medium,
    this.errorBuilder,
  });

  final String path;
  final int? cacheWidth;
  final BoxFit? fit;
  final FilterQuality filterQuality;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) => Image(
    key: ValueKey(path),
    image: FirstFrameFileImage(path, cacheWidth: cacheWidth),
    fit: fit,
    filterQuality: filterQuality,
    errorBuilder: errorBuilder,
    gaplessPlayback: true,
  );
}

@immutable
class FirstFrameFileImage extends ImageProvider<FirstFrameFileImage> {
  const FirstFrameFileImage(this.path, {this.cacheWidth});

  final String path;
  final int? cacheWidth;

  @override
  Future<FirstFrameFileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    FirstFrameFileImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_loadFirstFrame(decode));

  Future<ImageInfo> _loadFirstFrame(ImageDecoderCallback decode) async {
    final file = File(path);
    if (await file.length() == 0) {
      throw StateError('图片文件为空');
    }
    final orientation = await readImageOrientation(file);
    final rotatePng = orientation.container == ImageContainer.png;
    final codec = await decode(
      await ui.ImmutableBuffer.fromFilePath(path),
      getTargetSize: (width, height) =>
          _targetSize(width, height, rotatePng && orientation.swapsDimensions),
    );
    try {
      final source = (await codec.getNextFrame()).image;
      if (!rotatePng || orientation.value == 1) return ImageInfo(image: source);
      try {
        return ImageInfo(
          image: await orientPngImage(source, orientation.value),
        );
      } finally {
        source.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  ui.TargetImageSize _targetSize(int width, int height, bool rotated) {
    final desired = cacheWidth;
    if (desired == null) return const ui.TargetImageSize();
    final intrinsicWidth = rotated ? height : width;
    final target = desired.clamp(1, intrinsicWidth);
    return rotated
        ? ui.TargetImageSize(height: target)
        : ui.TargetImageSize(width: target);
  }

  @override
  bool operator ==(Object other) =>
      other is FirstFrameFileImage &&
      other.path == path &&
      other.cacheWidth == cacheWidth;

  @override
  int get hashCode => Object.hash(path, cacheWidth);
}
