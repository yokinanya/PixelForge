part of 'rust_bridge.dart';

/// 合成导出请求（JSON 序列化）。
class ComposeRequest {
  ComposeRequest({
    required this.paths,
    required this.seams,
    required this.topBars,
    required this.bottomBars,
    required this.lastBottomWhitespace,
    required this.removeFirstStatusBar,
    required this.trimLastBottomWhitespace,
    required this.retainedBottomEdge,
    required this.format,
    required this.quality,
    required this.scalePercent,
    this.outputWidth,
    required this.outPath,
  });

  final List<String> paths;
  final List<({int dx, int dy})> seams;
  final List<int> topBars;
  final List<int> bottomBars;
  final int lastBottomWhitespace;
  final bool removeFirstStatusBar;
  final bool trimLastBottomWhitespace;
  final int retainedBottomEdge;
  final ExportFormat format;
  final int quality;
  final int scalePercent;
  final int? outputWidth;
  final String outPath;

  Map<String, dynamic> toJson() => {
    'paths': paths,
    'seams': [
      for (final s in seams) {'dx': s.dx, 'dy': s.dy},
    ],
    'top_bars': topBars,
    'bottom_bars': bottomBars,
    'last_bottom_whitespace': lastBottomWhitespace,
    'remove_first_status_bar': removeFirstStatusBar,
    'trim_last_bottom_whitespace': trimLastBottomWhitespace,
    'retained_bottom_edge': retainedBottomEdge,
    'format': format.rustName,
    'quality': quality,
    'scale_percent': scalePercent,
    if (outputWidth != null) 'output_width': outputWidth,
    'out_path': outPath,
  };
}

class RedactionRequest {
  RedactionRequest({
    required this.sourcePath,
    required this.masks,
    required this.format,
    required this.quality,
    required this.outPath,
  });

  final String sourcePath;
  final List<Map<String, dynamic>> masks;
  final ExportFormat format;
  final int quality;
  final String outPath;

  Map<String, dynamic> toJson() => {
    'source_path': sourcePath,
    'masks': masks,
    'format': format.rustName,
    'quality': quality,
    'out_path': outPath,
  };
}
