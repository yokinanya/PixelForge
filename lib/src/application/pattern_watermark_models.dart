/// Domain models for the local custom-stamp pattern watermark workflow.
library;

import 'package:pixelforge/src/domain/models.dart';

const minPatternScale = 0.5;
const maxPatternScale = 1.8;
const defaultPatternScale = 1.0;

const minPatternOpacity = 0.12;
const maxPatternOpacity = 0.85;
const defaultPatternOpacity = 0.42;

const patternLightColor = 0xFFF8FAFC;
const patternDarkColor = 0xFF111827;
const patternDefaultGlowColor = 0xFF5FB0FF;

enum PatternMarkerKind {
  stamp('图案'),
  text('文本');

  const PatternMarkerKind(this.label);

  final String label;
}

enum PatternPlacementStrategy {
  overlapSubject('轻遮图案'),
  center('居中'),
  avoidSubject('角落');

  const PatternPlacementStrategy(this.label);

  final String label;
}

enum PatternColorMode {
  original('原色'),
  auto('自动深浅'),
  glow('柔光'),
  light('浅色'),
  dark('深色'),
  difference('反色');

  const PatternColorMode(this.label);

  final String label;
}

class CustomStampAsset {
  const CustomStampAsset({
    required this.id,
    required this.path,
    required this.name,
    required this.width,
    required this.height,
  });

  final String id;
  final String path;
  final String name;
  final int width;
  final int height;

  double get aspectRatio => height > 0 ? width / height : 1.0;

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'name': name,
    'width': width,
    'height': height,
  };

  static CustomStampAsset? fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String?;
    final path = json['path'] as String?;
    final name = json['name'] as String?;
    final width = (json['width'] as num?)?.toInt();
    final height = (json['height'] as num?)?.toInt();
    if (id == null ||
        path == null ||
        name == null ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0) {
      return null;
    }
    return CustomStampAsset(
      id: id,
      path: path,
      name: name,
      width: width,
      height: height,
    );
  }
}

class PatternPlacement {
  const PatternPlacement({
    required this.x,
    required this.y,
    required this.autoColor,
    this.glowColor = patternDefaultGlowColor,
  });

  static const fallback = PatternPlacement(
    x: 0.68,
    y: 0.68,
    autoColor: patternLightColor,
    glowColor: patternDefaultGlowColor,
  );

  final double x;
  final double y;
  final int autoColor;
  final int glowColor;

  PatternPlacement copyWith({
    double? x,
    double? y,
    int? autoColor,
    int? glowColor,
  }) => PatternPlacement(
    x: x ?? this.x,
    y: y ?? this.y,
    autoColor: autoColor ?? this.autoColor,
    glowColor: glowColor ?? this.glowColor,
  );
}

class PatternOverride {
  const PatternOverride({
    required this.x,
    required this.y,
    this.scale,
    this.opacity,
  });

  final double x;
  final double y;
  final double? scale;
  final double? opacity;

  PatternOverride copyWith({
    double? x,
    double? y,
    double? scale,
    double? opacity,
  }) => PatternOverride(
    x: x ?? this.x,
    y: y ?? this.y,
    scale: scale ?? this.scale,
    opacity: opacity ?? this.opacity,
  );
}

class PatternWatermarkSettings {
  const PatternWatermarkSettings({
    this.markerKind = PatternMarkerKind.stamp,
    this.text = '',
    this.fontWeightIndex = 1,
    this.strategy = PatternPlacementStrategy.overlapSubject,
    this.colorMode = PatternColorMode.auto,
    this.scale = defaultPatternScale,
    this.opacity = defaultPatternOpacity,
  });

  static const defaultSettings = PatternWatermarkSettings();

  final PatternMarkerKind markerKind;
  final String text;
  final int fontWeightIndex;
  final PatternPlacementStrategy strategy;
  final PatternColorMode colorMode;
  final double scale;
  final double opacity;

  PatternWatermarkSettings copyWith({
    PatternMarkerKind? markerKind,
    String? text,
    int? fontWeightIndex,
    PatternPlacementStrategy? strategy,
    PatternColorMode? colorMode,
    double? scale,
    double? opacity,
  }) => PatternWatermarkSettings(
    markerKind: markerKind ?? this.markerKind,
    text: text ?? this.text,
    fontWeightIndex: fontWeightIndex ?? this.fontWeightIndex,
    strategy: strategy ?? this.strategy,
    colorMode: colorMode ?? this.colorMode,
    scale: scale ?? this.scale,
    opacity: opacity ?? this.opacity,
  );
}

class PatternWatermarkJob {
  const PatternWatermarkJob({
    required this.id,
    required this.path,
    required this.name,
    required this.size,
    required this.placement,
    this.override,
  });

  final String id;
  final String path;
  final String name;
  final ImageSize size;
  final PatternPlacement placement;
  final PatternOverride? override;

  double get effectiveX => override?.x ?? placement.x;
  double get effectiveY => override?.y ?? placement.y;

  PatternWatermarkJob copyWith({
    PatternPlacement? placement,
    PatternOverride? override,
    bool clearOverride = false,
  }) => PatternWatermarkJob(
    id: id,
    path: path,
    name: name,
    size: size,
    placement: placement ?? this.placement,
    override: clearOverride ? null : (override ?? this.override),
  );
}
