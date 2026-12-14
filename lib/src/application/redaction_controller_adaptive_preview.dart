part of 'redaction_controller.dart';

class _AdaptivePreviewRequest {
  const _AdaptivePreviewRequest({
    required this.sourcePath,
    required this.masks,
    required this.generation,
  });

  final String sourcePath;
  final List<MaskRegion> masks;
  final int generation;
}

extension RedactionControllerAdaptivePreview on RedactionController {
  void _invalidateAdaptivePreviewColors({bool clearColors = true}) {
    _adaptivePreviewGeneration++;
    if (clearColors) _adaptivePreviewColors = const {};
    _adaptivePreviewing = false;
    _adaptivePreviewError = null;
    _pendingAdaptivePreview = null;
  }

  void _refreshAdaptivePreviewColors() {
    final masks = [
      for (final mask in _masks)
        if (mask.style == MaskStyle.solid &&
            mask.colorMode == MaskColorMode.adaptive)
          mask,
    ];
    if (masks.isEmpty) {
      _invalidateAdaptivePreviewColors();
      return;
    }
    final activeIds = {for (final mask in masks) mask.id};
    _adaptivePreviewColors = {
      for (final entry in _adaptivePreviewColors.entries)
        if (activeIds.contains(entry.key)) entry.key: entry.value,
    };
    _invalidateAdaptivePreviewColors(clearColors: false);

    final sourcePath = _imagePath;
    if (sourcePath == null || !engine.available) {
      _adaptivePreviewError = '自适应遮罩预览无法读取原图或 Rust 引擎';
      return;
    }

    final generation = _adaptivePreviewGeneration;
    _adaptivePreviewing = true;
    _pendingAdaptivePreview = _AdaptivePreviewRequest(
      sourcePath: sourcePath,
      masks: masks,
      generation: generation,
    );
    _startAdaptivePreviewDrain();
  }

  void _startAdaptivePreviewDrain() {
    if (_adaptivePreviewRun != null) return;
    final run = _drainAdaptivePreviewRequests();
    _adaptivePreviewRun = run;
    unawaited(
      run.whenComplete(() {
        if (!identical(_adaptivePreviewRun, run)) return;
        _adaptivePreviewRun = null;
        if (_pendingAdaptivePreview != null) _startAdaptivePreviewDrain();
      }),
    );
  }

  Future<void> _drainAdaptivePreviewRequests() async {
    while (_pendingAdaptivePreview != null) {
      final request = _pendingAdaptivePreview!;
      _pendingAdaptivePreview = null;
      await _loadAdaptivePreviewColors(request);
    }
  }

  Future<void> _loadAdaptivePreviewColors(
    _AdaptivePreviewRequest request,
  ) async {
    try {
      final colors = await engine.sampleMaskAverages(
        request.sourcePath,
        masks: [
          for (final mask in request.masks) mask.rect.toEnclosingPixelBounds(),
        ],
      );
      if (!_isCurrentAdaptivePreview(request)) return;
      if (colors.length != request.masks.length) {
        throw StateError(
          '自适应遮罩颜色数量不匹配：收到 ${colors.length} 个，期望 ${request.masks.length} 个',
        );
      }
      _adaptivePreviewColors = {
        for (var index = 0; index < request.masks.length; index++)
          request.masks[index].id: colors[index],
      };
    } catch (error) {
      if (_isCurrentAdaptivePreview(request)) {
        _adaptivePreviewError = '计算自适应遮罩预览失败：$error';
      }
    } finally {
      if (_isCurrentAdaptivePreview(request)) {
        _adaptivePreviewing = false;
        _notifyStateChanged();
      }
    }
  }

  bool _isCurrentAdaptivePreview(_AdaptivePreviewRequest request) =>
      request.generation == _adaptivePreviewGeneration &&
      request.sourcePath == _imagePath;
}
