part of 'redaction_controller.dart';

extension RedactionControllerExport on RedactionController {
  String exportPath(String fileName) => store.exportPath(fileName);

  Future<int> cacheSize() => store.cacheSize();

  Future<int> clearCache() async {
    final running = _cacheRun;
    if (running != null) return running;
    final run = _clearCache(_exportRun);
    _cacheRun = run;
    try {
      return await run;
    } finally {
      if (identical(_cacheRun, run)) _cacheRun = null;
    }
  }

  Future<int> _clearCache(Future<void>? exportRun) async {
    if (exportRun != null) await exportRun;
    return store.clearCache();
  }

  Future<bool> exportNow({
    required String outPath,
    required ExportFormat format,
    int quality = 95,
  }) async {
    final running = _exportRun;
    if (running != null) {
      await running;
      return false;
    }
    final source = _imagePath;
    final masks = List<MaskRegion>.unmodifiable(_masks);
    final run = _performExport(
      outPath: outPath,
      format: format,
      quality: quality,
      source: source,
      masks: masks,
      cacheRun: _cacheRun,
      adaptivePreviewRun: _adaptivePreviewRun,
    );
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
    required ExportFormat format,
    required int quality,
    required String? source,
    required List<MaskRegion> masks,
    required Future<int>? cacheRun,
    required Future<void>? adaptivePreviewRun,
  }) async {
    if (!engine.available) {
      _error = 'Rust 原生引擎未加载';
      _notifyStateChanged();
      return false;
    }
    if (source == null || masks.isEmpty) {
      _error = '请至少确认一个需要遮挡的区域';
      _notifyStateChanged();
      return false;
    }
    _exporting = true;
    _error = null;
    _notifyStateChanged();
    try {
      if (cacheRun != null) await cacheRun;
      if (adaptivePreviewRun != null) await adaptivePreviewRun;
      await store.ensureExportDirectory();
      await engine.export(
        sourcePath: source,
        masks: masks,
        format: format,
        quality: quality,
        outPath: outPath,
      );
      return true;
    } catch (error) {
      _error = '导出失败：$error';
      return false;
    } finally {
      _exporting = false;
      _notifyStateChanged();
    }
  }
}
