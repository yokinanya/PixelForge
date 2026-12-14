import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pixelforge/src/application/redaction_classifier.dart';
import 'package:pixelforge/src/application/redaction_exporter.dart';
import 'package:pixelforge/src/application/redaction_history.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/redaction/redaction_detector.dart';
import 'package:pixelforge/src/infrastructure/storage/redaction_store.dart';

part 'redaction_controller_adaptive_preview.dart';
part 'redaction_controller_export.dart';

class RedactionController extends ChangeNotifier {
  RedactionController({
    required this.store,
    required this.detector,
    required this.engine,
    SensitiveTextClassifier? classifier,
  }) : _classifier = classifier ?? SensitiveTextClassifier();

  final RedactionStore store;
  final RedactionDetector detector;
  final RedactionEngine engine;
  final SensitiveTextClassifier _classifier;

  void _notifyStateChanged() => notifyListeners();

  void _ensureEditable() {
    if (_exporting) throw StateError('正在导出，请等待完成后修改遮罩');
  }

  RedactionStage _stage = RedactionStage.empty;
  String? _imagePath;
  ImageSize? _imageSize;
  List<DetectionCandidate> _candidates = const [];
  List<MaskRegion> _masks = const [];
  Map<String, int> _adaptivePreviewColors = const {};
  var _maskSettings = MaskStyleSettings.defaultSettings;
  List<RedactionSnapshot> _history = const [];
  var _historyIndex = -1;
  var _analyzing = false;
  var _exporting = false;
  Future<void>? _exportRun;
  Future<int>? _cacheRun;
  var _operationToken = 0;
  var _adaptivePreviewGeneration = 0;
  var _adaptivePreviewing = false;
  Future<void>? _adaptivePreviewRun;
  _AdaptivePreviewRequest? _pendingAdaptivePreview;
  String? _error;
  String? _adaptivePreviewError;

  RedactionStage get stage => _stage;
  String? get imagePath => _imagePath;
  ImageSize? get imageSize => _imageSize;
  List<DetectionCandidate> get candidates => List.unmodifiable(_candidates);
  List<MaskRegion> get masks => List.unmodifiable(_masks);
  Map<String, int> get adaptivePreviewColors =>
      Map.unmodifiable(_adaptivePreviewColors);
  MaskStyle get maskStyle => _maskSettings.style;
  MaskColorMode get maskColorMode => _maskSettings.colorMode;
  int get maskColor => _maskSettings.color;
  double get maskPadding => _maskSettings.padding;
  double get maskBlurStrength => _maskSettings.blurStrength;
  bool get analyzing => _analyzing;
  bool get exporting => _exporting;
  bool get canUndo => _historyIndex > 0;
  bool get canRedo => _historyIndex >= 0 && _historyIndex < _history.length - 1;
  bool get adaptivePreviewing => _adaptivePreviewing;
  String? get error => _error;
  String? get adaptivePreviewError => _adaptivePreviewError;

  Future<void> importImage(String sourcePath) async {
    final operationToken = ++_operationToken;
    _analyzing = false;
    final exportRun = _exportRun;
    if (exportRun != null) await exportRun;
    if (operationToken != _operationToken) return;
    final previousPath = _takeCurrentImage();
    String? importedPath;
    try {
      if (previousPath != null) await store.deleteFile(previousPath);
      if (operationToken != _operationToken) return;
      _error = null;
      importedPath = await store.importFile(sourcePath);
      final size = await store.readSize(importedPath);
      if (operationToken != _operationToken) {
        return;
      }
      if (size.width <= 0 || size.height <= 0) {
        throw const FormatException('无法读取图片尺寸');
      }
      _imagePath = importedPath;
      importedPath = null;
      _imageSize = size;
      _candidates = const [];
      _masks = const [];
      _invalidateAdaptivePreviewColors();
      _maskSettings = MaskStyleSettings.defaultSettings;
      _stage = RedactionStage.previewing;
      _resetHistory();
      notifyListeners();
      await Future<void>.delayed(Duration.zero);
      await analyze();
    } catch (error) {
      if (operationToken != _operationToken) return;
      _stage = _imagePath == null
          ? RedactionStage.empty
          : RedactionStage.previewing;
      _error = '导入或识别失败：$error';
      notifyListeners();
    } finally {
      if (importedPath != null) await store.deleteFile(importedPath);
    }
  }

  Future<void> analyze() async {
    final path = _imagePath;
    if (path == null || _analyzing) return;
    final operationToken = _operationToken;
    _analyzing = true;
    _stage = RedactionStage.analyzing;
    _error = null;
    notifyListeners();
    try {
      final result = await detector.analyze(path);
      if (operationToken != _operationToken) return;
      if (result.size.width != _imageSize!.width ||
          result.size.height != _imageSize!.height) {
        throw StateError(
          '识别尺寸 ${result.size.width}x${result.size.height} 与图片方向尺寸 '
          '${_imageSize!.width}x${_imageSize!.height} 不一致，检测框坐标无法安全应用',
        );
      }
      _imageSize = result.size;
      _candidates = _classifier.classify(result.rawDetections);
      _masks = [
        for (final candidate in _candidates)
          if (candidate.selected) _maskForCandidate(candidate),
      ];
      _stage = RedactionStage.editing;
      _resetHistory();
      _refreshAdaptivePreviewColors();
    } catch (error) {
      if (operationToken != _operationToken) return;
      _stage = RedactionStage.editing;
      _error = '识别失败：$error';
    }
    _analyzing = false;
    notifyListeners();
  }

  void toggleCandidate(String id) {
    _ensureEditable();
    final index = _candidates.indexWhere((candidate) => candidate.id == id);
    if (index < 0) return;
    final candidate = _candidates[index];
    final next = candidate.copyWith(selected: !candidate.selected);
    final updated = List<DetectionCandidate>.of(_candidates)..[index] = next;
    _candidates = updated;
    if (_stage == RedactionStage.editing) _syncMaskForCandidate(next);
    _recordHistory();
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void addManualRect(PixelRect rect) {
    _ensureEditable();
    final size = _imageSize;
    if (size == null) return;
    final clamped = rect.clampTo(size).normalized();
    if (clamped.width < 2 || clamped.height < 2) return;
    _masks = [
      ..._masks,
      MaskRegion(
        id: 'manual_${DateTime.now().microsecondsSinceEpoch}',
        rect: _expandedRect(clamped),
        sourceRect: clamped,
        source: MaskSource.manual,
        style: _maskSettings.style,
        colorMode: _maskSettings.colorMode,
        color: _maskSettings.color,
        blurStrength: _maskSettings.blurStrength,
      ),
    ];
    _recordHistory();
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void removeMask(String id) {
    _ensureEditable();
    final next = _masks.where((mask) => mask.id != id).toList();
    if (next.length == _masks.length) return;
    _masks = next;
    final candidateId = id.startsWith('mask_') ? id.substring(5) : null;
    if (candidateId != null) _setCandidateSelection(candidateId, false);
    _recordHistory();
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void undo() {
    _ensureEditable();
    if (!canUndo) return;
    _historyIndex--;
    _restore(_history[_historyIndex]);
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void redo() {
    _ensureEditable();
    if (!canRedo) return;
    _historyIndex++;
    _restore(_history[_historyIndex]);
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void setMaskStyle(MaskStyle style) =>
      _updateMaskSettings(_maskSettings.copyWith(style: style));

  void setMaskColorMode(MaskColorMode mode) =>
      _updateMaskSettings(_maskSettings.copyWith(colorMode: mode));

  void setMaskColor(int color) => _updateMaskSettings(
    _maskSettings.copyWith(colorMode: MaskColorMode.fixed, color: color),
  );

  void setMaskBlurStrength(double strength) {
    if (!strength.isFinite ||
        strength < minMaskBlurStrength ||
        strength > maxMaskBlurStrength) {
      throw ArgumentError.value(
        strength,
        'strength',
        '模糊程度必须在 $minMaskBlurStrength 到 $maxMaskBlurStrength 之间',
      );
    }
    _updateMaskSettings(_maskSettings.copyWith(blurStrength: strength));
  }

  void setMaskPadding(double padding) =>
      _updateMaskSettings(_maskSettings.copyWith(padding: padding));

  Future<void> clear() async {
    final operationToken = ++_operationToken;
    final previousPath = _takeCurrentImage();
    final exportRun = _exportRun;
    _analyzing = false;
    _exporting = false;
    _stage = RedactionStage.empty;
    _imageSize = null;
    _candidates = const [];
    _masks = const [];
    _invalidateAdaptivePreviewColors();
    _maskSettings = MaskStyleSettings.defaultSettings;
    _resetHistory();
    _error = null;
    notifyListeners();
    try {
      if (exportRun != null) await exportRun;
      if (previousPath != null) await store.deleteFile(previousPath);
    } catch (error) {
      _error = '清理图片失败：$error';
      notifyListeners();
      rethrow;
    }
    if (operationToken == _operationToken) notifyListeners();
  }

  String? _takeCurrentImage() {
    final path = _imagePath;
    _imagePath = null;
    return path;
  }

  void _syncMaskForCandidate(DetectionCandidate candidate) {
    final maskId = 'mask_${candidate.id}';
    final next = _masks.where((mask) => mask.id != maskId).toList();
    if (candidate.selected) next.add(_maskForCandidate(candidate));
    _masks = next;
  }

  MaskRegion _maskForCandidate(DetectionCandidate candidate) {
    final sourceRect = candidate.rect.clampTo(_imageSize!).normalized();
    return candidate
        .toMask(settings: _maskSettings)
        .copyWith(rect: _expandedRect(sourceRect), sourceRect: sourceRect);
  }

  PixelRect _expandedRect(PixelRect sourceRect) => sourceRect
      .expand(_maskSettings.padding)
      .clampTo(_imageSize!)
      .normalized();

  void _updateMaskSettings(MaskStyleSettings settings) {
    _ensureEditable();
    if (_maskSettings.style == settings.style &&
        _maskSettings.colorMode == settings.colorMode &&
        _maskSettings.color == settings.color &&
        _maskSettings.padding == settings.padding &&
        _maskSettings.blurStrength == settings.blurStrength) {
      return;
    }
    _maskSettings = settings;
    _masks = [
      for (final mask in _masks)
        mask.copyWith(
          style: settings.style,
          colorMode: settings.colorMode,
          color: settings.color,
          blurStrength: settings.blurStrength,
          rect: _expandedRect(mask.sourceRect),
        ),
    ];
    _recordHistory();
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void _setCandidateSelection(String id, bool selected) {
    final index = _candidates.indexWhere((candidate) => candidate.id == id);
    if (index < 0) return;
    _candidates = List<DetectionCandidate>.of(_candidates)
      ..[index] = _candidates[index].copyWith(selected: selected);
  }

  void _resetHistory() {
    _history = [RedactionSnapshot(_candidates, _masks, _maskSettings)];
    _historyIndex = 0;
  }

  void _recordHistory() {
    final next = _history.take(_historyIndex + 1).toList()
      ..add(RedactionSnapshot(_candidates, _masks, _maskSettings));
    _history = next;
    _historyIndex = next.length - 1;
  }

  void _restore(RedactionSnapshot snapshot) {
    _candidates = List.of(snapshot.candidates);
    _masks = List.of(snapshot.masks);
    _maskSettings = snapshot.settings;
  }
}
