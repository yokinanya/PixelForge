/// Custom PNG stamp validation, pure-text marker layout, and painting.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/pattern_watermark_models.dart';

const maxCustomStampBytes = 2 * 1024 * 1024;
const _pngSignature = <int>[137, 80, 78, 71, 13, 10, 26, 10];
const _stampBaseRatio = 0.26;
const _stampMarginRatio = 0.02;
const _textBaseRatio = 0.036;
const _textMinSize = 16.0;
const _textMaxSize = 110.0;

/// Validates a custom PNG stamp buffer (size <= 2 MiB, valid PNG signature & IHDR).
({int width, int height}) validatePngStampBytes(Uint8List bytes) {
  if (bytes.length > maxCustomStampBytes) {
    throw const FormatException('水印图案文件不能超过 2 MiB');
  }
  if (bytes.length < 24) {
    throw const FormatException('PNG 图案文件过小或已损坏');
  }
  for (var i = 0; i < _pngSignature.length; i++) {
    if (bytes[i] != _pngSignature[i]) {
      throw const FormatException('仅支持有效的 PNG 透明图案');
    }
  }
  final ihdr = String.fromCharCodes(bytes.sublist(12, 16));
  if (ihdr != 'IHDR') {
    throw const FormatException('PNG 图案缺少 IHDR 头信息');
  }
  final view = ByteData.sublistView(bytes);
  final width = view.getUint32(16);
  final height = view.getUint32(20);
  if (width == 0 || height == 0) {
    throw const FormatException('PNG 图案尺寸无效');
  }
  return (width: width, height: height);
}

/// Computes the stamp rectangle in canvas pixel coordinates.
Rect computeStampFrame({
  required Size canvasSize,
  required double aspectRatio,
  required double scale,
  required double xRatio,
  required double yRatio,
}) {
  final safeAspect = aspectRatio.isFinite && aspectRatio > 0
      ? aspectRatio
      : 1.0;
  final shortSide = canvasSize.shortestSide;
  final maxLongest = shortSide * _stampBaseRatio * scale;
  final double stampW;
  final double stampH;
  if (safeAspect >= 1.0) {
    stampW = maxLongest;
    stampH = maxLongest / safeAspect;
  } else {
    stampH = maxLongest;
    stampW = maxLongest * safeAspect;
  }
  final clampedW = math.min(stampW, canvasSize.width * 0.92);
  final clampedH = math.min(stampH, canvasSize.height * 0.92);
  final margin = shortSide * _stampMarginRatio;
  final minCx = math.min(canvasSize.width / 2, margin + clampedW / 2);
  final maxCx = math.max(canvasSize.width / 2, canvasSize.width - minCx);
  final minCy = math.min(canvasSize.height / 2, margin + clampedH / 2);
  final maxCy = math.max(canvasSize.height / 2, canvasSize.height - minCy);
  final cx = (canvasSize.width * xRatio).clamp(minCx, maxCx).toDouble();
  final cy = (canvasSize.height * yRatio).clamp(minCy, maxCy).toDouble();
  return Rect.fromCenter(
    center: Offset(cx, cy),
    width: clampedW,
    height: clampedH,
  );
}

/// Draws either the imported PNG stamp or the pure-text watermark onto [canvas].
void paintPatternWatermark({
  required Canvas canvas,
  required Size canvasSize,
  required PatternWatermarkSettings settings,
  required PatternPlacement placement,
  PatternOverride? override,
  ui.Image? customStampImage,
  double customStampAspectRatio = 1.0,
}) {
  if (canvasSize.isEmpty) return;
  final scale = override?.scale ?? settings.scale;
  final opacity = (override?.opacity ?? settings.opacity).clamp(0.0, 1.0);
  final xRatio = override?.x ?? placement.x;
  final yRatio = override?.y ?? placement.y;

  if (settings.markerKind == PatternMarkerKind.text) {
    _paintTextMarker(
      canvas: canvas,
      canvasSize: canvasSize,
      settings: settings,
      placement: placement,
      scale: scale,
      opacity: opacity,
      xRatio: xRatio,
      yRatio: yRatio,
    );
    return;
  }

  if (customStampImage == null) return;
  final frame = computeStampFrame(
    canvasSize: canvasSize,
    aspectRatio: customStampAspectRatio,
    scale: scale,
    xRatio: xRatio,
    yRatio: yRatio,
  );
  final src = Rect.fromLTWH(
    0,
    0,
    customStampImage.width.toDouble(),
    customStampImage.height.toDouble(),
  );

  final paint = Paint()
    ..filterQuality = FilterQuality.high
    ..color = Color.fromRGBO(255, 255, 255, opacity);

  switch (settings.colorMode) {
    case PatternColorMode.original:
      break;
    case PatternColorMode.auto:
      paint.colorFilter = ColorFilter.mode(
        Color(placement.autoColor),
        BlendMode.srcIn,
      );
    case PatternColorMode.light:
      paint.colorFilter = const ColorFilter.mode(
        Color(patternLightColor),
        BlendMode.srcIn,
      );
    case PatternColorMode.dark:
      paint.colorFilter = const ColorFilter.mode(
        Color(patternDarkColor),
        BlendMode.srcIn,
      );
    case PatternColorMode.difference:
      paint.colorFilter = const ColorFilter.mode(
        Colors.white,
        BlendMode.srcIn,
      );
      paint.blendMode = BlendMode.difference;
  }

  canvas.drawImageRect(customStampImage, src, frame, paint);
}

void _paintTextMarker({
  required Canvas canvas,
  required Size canvasSize,
  required PatternWatermarkSettings settings,
  required PatternPlacement placement,
  required double scale,
  required double opacity,
  required double xRatio,
  required double yRatio,
}) {
  final value = settings.text.trim();
  if (value.isEmpty) return;

  final shortSide = canvasSize.shortestSide;
  final baseSize = (shortSide * _textBaseRatio)
      .clamp(_textMinSize, _textMaxSize)
      .toDouble();
  final fontSize = baseSize * scale;
  final weight = switch (settings.fontWeightIndex) {
    0 => FontWeight.w400,
    2 => FontWeight.w700,
    _ => FontWeight.w500,
  };
  final color = switch (settings.colorMode) {
    PatternColorMode.original || PatternColorMode.auto =>
      Color(placement.autoColor),
    PatternColorMode.light => const Color(patternLightColor),
    PatternColorMode.dark => const Color(patternDarkColor),
    PatternColorMode.difference => Colors.white,
  };
  final margin = shortSide * _stampMarginRatio;
  final maxWidth = math.max(1.0, canvasSize.width - margin * 2);

  final painter = TextPainter(
    text: TextSpan(
      text: value,
      style: TextStyle(
        color: color.withValues(alpha: opacity),
        fontSize: fontSize,
        fontWeight: weight,
        letterSpacing: fontSize * 0.06,
        height: 1.28,
      ),
    ),
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);

  final halfW = painter.width / 2;
  final halfH = painter.height / 2;
  final minCx = math.min(canvasSize.width / 2, margin + halfW);
  final maxCx = math.max(canvasSize.width / 2, canvasSize.width - minCx);
  final minCy = math.min(canvasSize.height / 2, margin + halfH);
  final maxCy = math.max(canvasSize.height / 2, canvasSize.height - minCy);
  final cx = (canvasSize.width * xRatio).clamp(minCx, maxCx).toDouble();
  final cy = (canvasSize.height * yRatio).clamp(minCy, maxCy).toDouble();
  final topLeft = Offset(cx - halfW, cy - halfH);

  if (settings.colorMode == PatternColorMode.difference) {
    canvas.saveLayer(
      Rect.fromLTWH(
        topLeft.dx - 4,
        topLeft.dy - 4,
        painter.width + 8,
        painter.height + 8,
      ),
      Paint()..blendMode = BlendMode.difference,
    );
    painter.paint(canvas, topLeft);
    canvas.restore();
  } else {
    painter.paint(canvas, topLeft);
  }
}
