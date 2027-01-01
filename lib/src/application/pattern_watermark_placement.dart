/// Saliency-guided placement and luminance-adaptive color analysis for pattern watermarks.
///
/// Adapted from wtr's integral-map saliency analyzer with a subject-overlap
/// strategy that gently covers part of the artwork edge to resist cropping.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pixelforge/src/application/pattern_watermark_models.dart';
import 'package:pixelforge/src/infrastructure/storage/image_orientation.dart';
import 'package:pixelforge/src/infrastructure/storage/orient_png_image.dart';

const _analysisMaxSide = 256;
const _darkThreshold = 145.0;
const _searchColumns = 9;
const _searchRows = 7;
const _marginRatio = 0.04;
const _targetSubjectCoverage = 0.38;

class PatternFootprint {
  const PatternFootprint({
    this.widthRatio = 0.24,
    this.heightRatio = 0.22,
  });

  final double widthRatio;
  final double heightRatio;
}

/// Decodes a small downscaled analysis frame and returns the recommended placement.
Future<PatternPlacement> analyzePatternPlacementFromFile(
  String sourcePath, {
  PatternPlacementStrategy strategy = PatternPlacementStrategy.overlapSubject,
  PatternFootprint footprint = const PatternFootprint(),
}) async {
  final sample = await _decodeAnalysisRgba(sourcePath);
  return choosePatternPlacement(
    sample.rgba,
    sample.width,
    sample.height,
    strategy: strategy,
    footprint: footprint,
  );
}

/// Samples both luminance auto-color and adaptive pastel glow color at (x, y).
Future<({int autoColor, int glowColor})> analyzePatternColorsFromFile(
  String sourcePath, {
  required double x,
  required double y,
  PatternFootprint footprint = const PatternFootprint(),
}) async {
  final sample = await _decodeAnalysisRgba(sourcePath);
  return (
    autoColor: choosePatternColor(
      sample.rgba,
      sample.width,
      sample.height,
      x: x,
      y: y,
      footprint: footprint,
    ),
    glowColor: choosePatternGlowColor(
      sample.rgba,
      sample.width,
      sample.height,
      x: x,
      y: y,
      footprint: footprint,
    ),
  );
}

/// Pure-Dart placement analysis over an RGBA byte buffer.
PatternPlacement choosePatternPlacement(
  Uint8List rgba,
  int width,
  int height, {
  PatternPlacementStrategy strategy = PatternPlacementStrategy.overlapSubject,
  PatternFootprint footprint = const PatternFootprint(),
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return PatternPlacement.fallback;
  }
  final luminance = _readLuminanceMap(rgba, width, height);
  final luminanceIntegral = _IntegralMap.from(luminance, width, height);

  if (strategy == PatternPlacementStrategy.center) {
    final region = _regionFor(width, height, 0.5, 0.5, footprint);
    final avgLuma = luminanceIntegral.average(region);
    return PatternPlacement(
      x: 0.5,
      y: 0.5,
      autoColor: avgLuma < _darkThreshold
          ? patternLightColor
          : patternDarkColor,
      glowColor: choosePatternGlowColor(
        rgba,
        width,
        height,
        x: 0.5,
        y: 0.5,
        footprint: footprint,
      ),
    );
  }

  final saliency = _computeSaliency(luminance, luminanceIntegral);
  final saliencyIntegral = _IntegralMap.from(saliency, width, height);
  final candidates = _buildCandidates(width, height, footprint);

  if (strategy == PatternPlacementStrategy.avoidSubject) {
    ({double x, double y, double luma, double score})? best;
    for (final point in candidates) {
      final region = _regionFor(width, height, point.x, point.y, footprint);
      final avgSaliency = saliencyIntegral.average(region);
      final avgLuma = luminanceIntegral.average(region);
      final score = avgSaliency + _avoidPositionPenalty(point.x, point.y);
      if (best == null || score < best.score) {
        best = (x: point.x, y: point.y, luma: avgLuma, score: score);
      }
    }
    if (best == null) return PatternPlacement.fallback;
    return PatternPlacement(
      x: best.x,
      y: best.y,
      autoColor: best.luma < _darkThreshold
          ? patternLightColor
          : patternDarkColor,
      glowColor: choosePatternGlowColor(
        rgba,
        width,
        height,
        x: best.x,
        y: best.y,
        footprint: footprint,
      ),
    );
  }

  // overlapSubject: find subject pixels (high saliency) and place the stamp
  // across the subject boundary (~38% subject coverage) while staying clear of
  // the tightest focal center so the artwork remains clean and resists cropping.
  final subjectStats = _buildSubjectMask(saliency, width, height);
  final maskIntegral = _IntegralMap.from(subjectStats.mask, width, height);
  final maxSaliency = subjectStats.maxSaliency;

  ({double x, double y, double luma, double score})? best;
  for (final point in candidates) {
    final region = _regionFor(width, height, point.x, point.y, footprint);
    final coverage = maskIntegral.average(region);
    final avgLuma = luminanceIntegral.average(region);
    final normalizedSaliency = maxSaliency > 1e-6
        ? saliencyIntegral.average(region) / maxSaliency
        : 0.0;

    final coveragePenalty = (coverage - _targetSubjectCoverage).abs() * 42.0;
    final emptyPenalty = coverage < 0.12 ? 25.0 : 0.0;
    final distToCore = math.sqrt(
      math.pow(point.x - subjectStats.centroidX, 2) +
          math.pow(point.y - subjectStats.centroidY, 2),
    );
    // Avoid dead-center over the densest focal detail, and avoid drifting too
    // far from the subject.
    final corePenalty = distToCore < 0.14 ? (0.14 - distToCore) * 55.0 : 0.0;
    final farPenalty = distToCore > 0.42 ? (distToCore - 0.42) * 18.0 : 0.0;
    // Slight preference for lower-right / lower-left artistic balance and
    // avoiding the extreme outer border that can be cropped off trivially.
    final edgeDist = math.min(
      math.min(point.x, 1.0 - point.x),
      math.min(point.y, 1.0 - point.y),
    );
    final edgePenalty = edgeDist < 0.14 ? (0.14 - edgeDist) * 20.0 : 0.0;
    final detailTieBreaker = normalizedSaliency * 3.0;
    final balanceBias = (1.0 - point.y) * 1.2 + (1.0 - point.x) * 0.6;

    final score =
        coveragePenalty +
        emptyPenalty +
        corePenalty +
        farPenalty +
        edgePenalty +
        detailTieBreaker +
        balanceBias;
    if (best == null || score < best.score) {
      best = (x: point.x, y: point.y, luma: avgLuma, score: score);
    }
  }
  if (best == null) return PatternPlacement.fallback;
  return PatternPlacement(
    x: best.x,
    y: best.y,
    autoColor: best.luma < _darkThreshold
        ? patternLightColor
        : patternDarkColor,
    glowColor: choosePatternGlowColor(
      rgba,
      width,
      height,
      x: best.x,
      y: best.y,
      footprint: footprint,
    ),
  );
}

int choosePatternColor(
  Uint8List rgba,
  int width,
  int height, {
  required double x,
  required double y,
  PatternFootprint footprint = const PatternFootprint(),
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return patternLightColor;
  }
  final luminance = _readLuminanceMap(rgba, width, height);
  final integral = _IntegralMap.from(luminance, width, height);
  final region = _regionFor(width, height, x, y, footprint);
  final average = integral.average(region);
  return average < _darkThreshold ? patternLightColor : patternDarkColor;
}

/// Extracts a harmonious outer-glow hue from the surrounding artwork around (x, y).
/// Falls back to ice-blue (#5FB0FF) on purely grayscale/white images so white
/// foreground strokes remain crisp and luminous.
int choosePatternGlowColor(
  Uint8List rgba,
  int width,
  int height, {
  required double x,
  required double y,
  PatternFootprint footprint = const PatternFootprint(),
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return patternDefaultGlowColor;
  }
  final expanded = PatternFootprint(
    widthRatio: math.max(footprint.widthRatio * 1.5, 0.36),
    heightRatio: math.max(footprint.heightRatio * 1.5, 0.36),
  );
  final localRegion = _regionFor(width, height, x, y, expanded);
  final localHue = _sampleDominantHue(rgba, width, localRegion);
  final hue = localHue ??
      _sampleDominantHue(rgba, width, (
        left: 0,
        top: 0,
        right: width,
        bottom: height,
      ));
  if (hue == null) return patternDefaultGlowColor;

  // Slightly richer/deeper glow on bright backgrounds so pure white lettering pops.
  final luma = _averageRegionLuma(rgba, width, localRegion);
  final isBright = luma >= _darkThreshold;
  final saturation = isBright ? 0.68 : 0.62;
  final value = isBright ? 0.88 : 0.96;
  return _hsvToArgb(hue, saturation, value);
}

double? _sampleDominantHue(
  Uint8List rgba,
  int width,
  ({int left, int top, int right, int bottom}) region,
) {
  var sinSum = 0.0;
  var cosSum = 0.0;
  var weightSum = 0.0;
  for (var y = region.top; y < region.bottom; y++) {
    for (var x = region.left; x < region.right; x++) {
      final i = (y * width + x) * 4;
      final a = rgba[i + 3] / 255.0;
      if (a < 0.2) continue;
      final r = rgba[i] / 255.0;
      final g = rgba[i + 1] / 255.0;
      final b = rgba[i + 2] / 255.0;
      final maxC = math.max(r, math.max(g, b));
      final minC = math.min(r, math.min(g, b));
      final delta = maxC - minC;
      final sat = maxC > 1e-6 ? delta / maxC : 0.0;
      if (sat < 0.12 || maxC < 0.12) continue;
      double hueDeg;
      if (delta < 1e-6) {
        hueDeg = 0;
      } else if (maxC == r) {
        hueDeg = 60.0 * (((g - b) / delta) % 6.0);
      } else if (maxC == g) {
        hueDeg = 60.0 * (((b - r) / delta) + 2.0);
      } else {
        hueDeg = 60.0 * (((r - g) / delta) + 4.0);
      }
      if (hueDeg < 0) hueDeg += 360.0;
      final rad = hueDeg * math.pi / 180.0;
      final weight = sat * a * (0.4 + 0.6 * maxC);
      sinSum += math.sin(rad) * weight;
      cosSum += math.cos(rad) * weight;
      weightSum += weight;
    }
  }
  if (weightSum < 1.5) return null;
  var angle = math.atan2(sinSum, cosSum) * 180.0 / math.pi;
  if (angle < 0) angle += 360.0;
  return angle;
}

double _averageRegionLuma(
  Uint8List rgba,
  int width,
  ({int left, int top, int right, int bottom}) region,
) {
  var sum = 0.0;
  var count = 0;
  for (var y = region.top; y < region.bottom; y++) {
    for (var x = region.left; x < region.right; x++) {
      final i = (y * width + x) * 4;
      final a = rgba[i + 3] / 255.0;
      final luma =
          rgba[i] * 0.299 + rgba[i + 1] * 0.587 + rgba[i + 2] * 0.114;
      sum += luma * a + 255.0 * (1.0 - a);
      count++;
    }
  }
  return count > 0 ? sum / count : 255.0;
}

int _hsvToArgb(double hue, double saturation, double value) {
  final c = value * saturation;
  final x = c * (1.0 - (((hue / 60.0) % 2.0) - 1.0).abs());
  final m = value - c;
  final (double r1, double g1, double b1) = switch (hue) {
    < 60 => (c, x, 0.0),
    < 120 => (x, c, 0.0),
    < 180 => (0.0, c, x),
    < 240 => (0.0, x, c),
    < 300 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  final r = ((r1 + m) * 255.0).round().clamp(0, 255);
  final g = ((g1 + m) * 255.0).round().clamp(0, 255);
  final b = ((b1 + m) * 255.0).round().clamp(0, 255);
  return 0xFF000000 | (r << 16) | (g << 8) | b;
}

({Float64List mask, double centroidX, double centroidY, double maxSaliency})
_buildSubjectMask(Float64List saliency, int width, int height) {
  final count = saliency.length;
  var maxVal = 0.0;
  var sum = 0.0;
  for (var i = 0; i < count; i++) {
    final v = saliency[i];
    if (v > maxVal) maxVal = v;
    sum += v;
  }
  final mean = count > 0 ? sum / count : 0.0;
  // Adaptive threshold: pixels clearly above background noise.
  final threshold = math.max(mean * 1.15, maxVal * 0.18);
  final mask = Float64List(count);
  var weightSum = 0.0;
  var wx = 0.0;
  var wy = 0.0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final index = y * width + x;
      final v = saliency[index];
      if (v >= threshold && maxVal > 1e-6) {
        mask[index] = 1.0;
        weightSum += v;
        wx += (x + 0.5) * v;
        wy += (y + 0.5) * v;
      }
    }
  }
  final centroidX = weightSum > 0 ? (wx / weightSum) / width : 0.5;
  final centroidY = weightSum > 0 ? (wy / weightSum) / height : 0.5;
  return (
    mask: mask,
    centroidX: centroidX.clamp(0.15, 0.85).toDouble(),
    centroidY: centroidY.clamp(0.15, 0.85).toDouble(),
    maxSaliency: maxVal,
  );
}

Float64List _readLuminanceMap(Uint8List rgba, int width, int height) {
  final count = width * height;
  final result = Float64List(count);
  for (var pixel = 0; pixel < count; pixel++) {
    final i = pixel * 4;
    final alpha = rgba[i + 3] / 255.0;
    final luma =
        rgba[i] * 0.299 + rgba[i + 1] * 0.587 + rgba[i + 2] * 0.114;
    result[pixel] = luma * alpha + 255.0 * (1.0 - alpha);
  }
  return result;
}

Float64List _computeSaliency(Float64List luminance, _IntegralMap integral) {
  final width = integral.width;
  final height = integral.height;
  final saliency = Float64List(luminance.length);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final index = y * width + x;
      final value = luminance[index];
      final horizontal = x + 1 < width
          ? (value - luminance[index + 1]).abs()
          : 0.0;
      final vertical = y + 1 < height
          ? (value - luminance[index + width]).abs()
          : 0.0;
      final localContrast = (value - integral.radiusAverage(x, y, 2)).abs();
      final broadContrast = (value - integral.radiusAverage(x, y, 8)).abs();
      saliency[index] =
          (horizontal + vertical) * 0.8 +
          localContrast * 0.7 +
          broadContrast * 0.35;
    }
  }
  return saliency;
}

List<({double x, double y})> _buildCandidates(
  int width,
  int height,
  PatternFootprint footprint,
) {
  final windowW = math.max(1.0, width * footprint.widthRatio);
  final windowH = math.max(1.0, height * footprint.heightRatio);
  final minX = math.min(width / 2, windowW / 2 + width * _marginRatio);
  final maxX = math.max(width / 2, width - minX);
  final minY = math.min(height / 2, windowH / 2 + height * _marginRatio);
  final maxY = math.max(height / 2, height - minY);
  final xs = _axis(minX, maxX, _searchColumns);
  final ys = _axis(minY, maxY, _searchRows);
  return [
    for (final x in xs)
      for (final y in ys) (x: x / width, y: y / height),
  ];
}

List<double> _axis(double start, double end, int count) {
  if (start == end || count <= 1) return [start];
  return [
    for (var i = 0; i < count; i++) start + (end - start) * i / (count - 1),
  ];
}

double _avoidPositionPenalty(double x, double y) {
  final centerDist = math.sqrt(math.pow(x - 0.5, 2) + math.pow(y - 0.5, 2));
  final centerPenalty = math.max(0.0, 0.42 - centerDist) * 18.0;
  final cornerDist = [
    math.sqrt(math.pow(x - 0.2, 2) + math.pow(y - 0.16, 2)),
    math.sqrt(math.pow(x - 0.8, 2) + math.pow(y - 0.16, 2)),
    math.sqrt(math.pow(x - 0.2, 2) + math.pow(y - 0.84, 2)),
    math.sqrt(math.pow(x - 0.8, 2) + math.pow(y - 0.84, 2)),
  ].reduce(math.min);
  return centerPenalty + cornerDist * 5.0 + (1.0 - y) * 0.3 + (1.0 - x) * 0.15;
}

({int left, int top, int right, int bottom}) _regionFor(
  int width,
  int height,
  double x,
  double y,
  PatternFootprint footprint,
) {
  final halfW = width * footprint.widthRatio / 2;
  final halfH = height * footprint.heightRatio / 2;
  return (
    left: (width * x - halfW).floor().clamp(0, width).toInt(),
    right: (width * x + halfW).ceil().clamp(0, width).toInt(),
    top: (height * y - halfH).floor().clamp(0, height).toInt(),
    bottom: (height * y + halfH).ceil().clamp(0, height).toInt(),
  );
}

class _IntegralMap {
  _IntegralMap(this.width, this.height, this.stride, this.data);

  factory _IntegralMap.from(Float64List values, int width, int height) {
    final stride = width + 1;
    final data = Float64List(stride * (height + 1));
    for (var y = 0; y < height; y++) {
      var rowSum = 0.0;
      for (var x = 0; x < width; x++) {
        rowSum += values[y * width + x];
        data[(y + 1) * stride + x + 1] = data[y * stride + x + 1] + rowSum;
      }
    }
    return _IntegralMap(width, height, stride, data);
  }

  final int width;
  final int height;
  final int stride;
  final Float64List data;

  double average(({int left, int top, int right, int bottom}) r) {
    final area = (r.right - r.left) * (r.bottom - r.top);
    if (area <= 0) return 0.0;
    final total =
        data[r.bottom * stride + r.right] -
        data[r.top * stride + r.right] -
        data[r.bottom * stride + r.left] +
        data[r.top * stride + r.left];
    return total / area;
  }

  double radiusAverage(int x, int y, int radius) => average((
    left: math.max(0, x - radius),
    right: math.min(width, x + radius + 1),
    top: math.max(0, y - radius),
    bottom: math.min(height, y + radius + 1),
  ));
}

Future<({Uint8List rgba, int width, int height})> _decodeAnalysisRgba(
  String sourcePath,
) async {
  final orientation = await readImageOrientation(File(sourcePath));
  final buffer = await ui.ImmutableBuffer.fromFilePath(sourcePath);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final maxSide = math.max(descriptor.width, descriptor.height);
      final scale = maxSide > _analysisMaxSide
          ? _analysisMaxSide / maxSide
          : 1.0;
      final targetW = math.max(1, (descriptor.width * scale).round());
      final targetH = math.max(1, (descriptor.height * scale).round());
      final codec = await descriptor.instantiateCodec(
        targetWidth: targetW,
        targetHeight: targetH,
      );
      try {
        final frame = await codec.getNextFrame();
        final decoded = frame.image;
        try {
          final oriented = orientation.container == ImageContainer.png
              ? await orientPngImage(decoded, orientation.value)
              : decoded;
          try {
            final bytes = await oriented.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            if (bytes == null) throw StateError('无法读取图片像素进行分析');
            return (
              rgba: bytes.buffer.asUint8List(
                bytes.offsetInBytes,
                bytes.lengthInBytes,
              ),
              width: oriented.width,
              height: oriented.height,
            );
          } finally {
            if (!identical(oriented, decoded)) oriented.dispose();
          }
        } finally {
          decoded.dispose();
        }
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
