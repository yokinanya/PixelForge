/// Compose one source pixelate (mosaic) pass clipped to all pixelate masks.
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';

class RedactionPixelatedImage extends StatelessWidget {
  const RedactionPixelatedImage({
    super.key,
    required this.path,
    required this.imageSize,
    required this.masks,
    required this.scale,
    required this.child,
  });

  final String path;
  final ImageSize imageSize;
  final List<MaskRegion> masks;
  final double scale;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final pixelMasks = masks
        .where((mask) => mask.style == MaskStyle.pixelate)
        .toList(growable: false);
    if (pixelMasks.isEmpty) return child;
    final pixelSize = pixelMasks.first.pixelSize.clamp(
      minMaskPixelSize,
      maxMaskPixelSize,
    );
    final mosaicWidth = math.max(1, (imageSize.width / pixelSize).round());
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipPath(
          clipper: _PixelateMaskClipper(pixelMasks, scale, inverted: true),
          clipBehavior: Clip.hardEdge,
          child: child,
        ),
        ClipPath(
          clipper: _PixelateMaskClipper(pixelMasks, scale),
          clipBehavior: Clip.hardEdge,
          child: StaticImageFile(
            path: path,
            fit: BoxFit.fill,
            cacheWidth: mosaicWidth,
            filterQuality: FilterQuality.none,
          ),
        ),
      ],
    );
  }
}

class _PixelateMaskClipper extends CustomClipper<Path> {
  const _PixelateMaskClipper(this.masks, this.scale, {this.inverted = false});

  final List<MaskRegion> masks;
  final double scale;
  final bool inverted;

  @override
  Path getClip(Size size) {
    final path = Path();
    for (final mask in masks) {
      path.addRect(
        Rect.fromLTRB(
          mask.rect.left * scale,
          mask.rect.top * scale,
          mask.rect.right * scale,
          mask.rect.bottom * scale,
        ),
      );
    }
    if (!inverted) return path;
    return Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      path,
    );
  }

  @override
  bool shouldReclip(covariant _PixelateMaskClipper oldClipper) =>
      oldClipper.masks != masks ||
      oldClipper.scale != scale ||
      oldClipper.inverted != inverted;
}
