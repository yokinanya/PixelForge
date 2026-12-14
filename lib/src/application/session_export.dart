part of 'session_controller.dart';

extension SessionExport on SessionController {
  /// 组装并执行导出。成功返回 true。
  Future<bool> exportNow({
    required String outPath,
    required String outFormat,
  }) async {
    final running = _exportRun;
    if (running != null) {
      await running;
      return false;
    }
    final run = _performExport(outPath: outPath, outFormat: outFormat);
    late final Future<void> tracked;
    tracked = run.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _exportRun = tracked;
    try {
      return await run;
    } finally {
      if (identical(_exportRun, tracked)) _exportRun = null;
    }
  }

  Future<bool> _performExport({
    required String outPath,
    required String outFormat,
  }) async {
    if (!engine.available) {
      _lastError = 'Rust 原生引擎未加载';
      _notifyStateChanged();
      return false;
    }
    if (!hasCompleteAnalysis) {
      _lastError = '仍有截图接缝未完成分析，无法导出';
      _notifyStateChanged();
      return false;
    }
    final generation = _compositionGeneration;
    final request = _buildExportRequest(outPath, outFormat);
    if (request == null) return false;
    _exporting = true;
    _lastError = null;
    _notifyStateChanged();
    try {
      final cacheRun = _cacheRun;
      if (cacheRun != null) await cacheRun;
      await engine.compose(request);
      if (generation != _compositionGeneration) {
        _lastError = '拼接设置在导出期间发生变化，结果与当前预览不一致';
        return false;
      }
      return true;
    } catch (e) {
      _lastError = '导出失败: $e';
      return false;
    } finally {
      _exporting = false;
      _notifyStateChanged();
    }
  }

  ComposeRequest? _buildExportRequest(String outPath, String outFormat) {
    final format = switch (outFormat) {
      'jpeg' => ExportFormat.jpeg,
      'webp' => ExportFormat.webp,
      'png' => ExportFormat.png,
      _ => null,
    };
    if (format == null) {
      _lastError = '不支持的导出格式：$outFormat';
      _notifyStateChanged();
      return null;
    }
    final settings = _snapshotSettings(exportSettings);
    return buildComposeRequest(
      images: List<SessionImage>.of(_images),
      seams: _snapshotSeams(_seams),
      settings: settings,
      outPath: outPath,
      format: format,
      scalePercent: settings.scalePercent,
      outputWidth: settings.outputWidth,
    );
  }

  /// 更新预览裁切与导出设置（格式、质量）。
  void applyExportSettings({
    required ExportFormat format,
    required int jpegQuality,
    int? scalePercent,
    required int? outputWidth,
    required bool removeStatusBar,
    required bool trimBottomWhitespace,
    required int retainedBottomEdge,
    bool refreshPreview = true,
  }) {
    final compositionChanged =
        exportSettings.format != format ||
        exportSettings.jpegQuality != jpegQuality ||
        (scalePercent != null && exportSettings.scalePercent != scalePercent) ||
        exportSettings.outputWidth != outputWidth ||
        exportSettings.removeStatusBar != removeStatusBar ||
        exportSettings.trimBottomWhitespace != trimBottomWhitespace ||
        exportSettings.retainedBottomEdge != retainedBottomEdge;
    final previewChanged =
        exportSettings.removeStatusBar != removeStatusBar ||
        exportSettings.trimBottomWhitespace != trimBottomWhitespace ||
        exportSettings.retainedBottomEdge != retainedBottomEdge;
    if (!compositionChanged) return;
    exportSettings.format = format;
    exportSettings.jpegQuality = jpegQuality;
    exportSettings.scalePercent = scalePercent ?? exportSettings.scalePercent;
    exportSettings.outputWidth = outputWidth;
    exportSettings.removeStatusBar = removeStatusBar;
    exportSettings.trimBottomWhitespace = trimBottomWhitespace;
    exportSettings.retainedBottomEdge = retainedBottomEdge;
    _compositionGeneration++;
    if (previewChanged) {
      _clearPreviewPath('拼接设置已更新');
    }
    _notifyStateChanged();
    if (previewChanged && refreshPreview) unawaited(this.refreshPreview());
  }

  List<SeamState?> _snapshotSeams(List<SeamState?> seams) => [
    for (final seam in seams)
      if (seam == null)
        null
      else
        SeamState(analysis: seam.analysis)
          ..manual = seam.manual
          ..manualTopCut = seam.manualTopCut
          ..manualBottomCut = seam.manualBottomCut,
  ];

  ExportSettings _snapshotSettings(ExportSettings settings) => ExportSettings(
    format: settings.format,
    jpegQuality: settings.jpegQuality,
    scalePercent: settings.scalePercent,
    outputWidth: settings.outputWidth,
    removeStatusBar: settings.removeStatusBar,
    trimBottomWhitespace: settings.trimBottomWhitespace,
    retainedBottomEdge: settings.retainedBottomEdge,
  );
}
