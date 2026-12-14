/// Compose one source blur pass clipped to all redaction masks.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:pixelforge/src/application/redaction_models.dart';

class RedactionBlurredImage extends StatelessWidget {
  const RedactionBlurredImage({
    super.key,
    required this.masks,
    required this.scale,
    required this.child,
  });

  final List<MaskRegion> masks;
  final double scale;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final blurMasks = masks
        .where((mask) => mask.style == MaskStyle.blur)
        .toList(growable: false);
    if (blurMasks.isEmpty) return child;
    final sigma = math.max(blurMasks.first.blurStrength * scale, 0.5);
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipPath(
          clipper: _BlurMaskClipper(blurMasks, scale, inverted: true),
          clipBehavior: Clip.hardEdge,
          child: child,
        ),
        ClipPath(
          clipper: _BlurMaskClipper(blurMasks, scale),
          clipBehavior: Clip.hardEdge,
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: ui.TileMode.clamp,
            ),
            child: child,
          ),
        ),
      ],
    );
  }
}

class _BlurMaskClipper extends CustomClipper<Path> {
  const _BlurMaskClipper(this.masks, this.scale, {this.inverted = false});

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
  bool shouldReclip(covariant _BlurMaskClipper oldClipper) =>
      oldClipper.masks != masks ||
      oldClipper.scale != scale ||
      oldClipper.inverted != inverted;
}
