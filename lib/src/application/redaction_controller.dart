import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pixelforge/src/application/redaction_classifier.dart';
import 'package:pixelforge/src/application/redaction_exporter.dart';
import 'package:pixelforge/src/application/redaction_history.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/redaction/redaction_detector.dart';
import 'package:pixelforge/src/infrastructure/storage/redaction_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'redaction_controller_adaptive_preview.dart';
part 'redaction_controller_export.dart';

class RedactionController extends ChangeNotifier {
  RedactionController({
    required this.store,
    required this.detector,
    required this.engine,
    SensitiveTextClassifier? classifier,
    SharedPreferences? preferences,
  }) : _classifier = classifier ?? SensitiveTextClassifier(),
       _preferences = preferences {
    _preferredSettings = _loadPreferredSettings(preferences);
    _maskSettings = _preferredSettings;
  }

  static const _prefStyleKey = 'redaction_mask_style';
  static const _prefColorModeKey = 'redaction_mask_color_mode';
  static const _prefColorKey = 'redaction_mask_color';
  static const _prefPaddingKey = 'redaction_mask_padding';
  static const _prefBlurKey = 'redaction_mask_blur_strength';
  static const _prefPixelSizeKey = 'redaction_mask_pixel_size';

  final RedactionStore store;
  final RedactionDetector detector;
  final RedactionEngine engine;
  final SensitiveTextClassifier _classifier;
  final SharedPreferences? _preferences;
  late MaskStyleSettings _preferredSettings;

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
  int get maskPixelSize => _maskSettings.pixelSize;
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
      _maskSettings = _preferredSettings;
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
    _persistPreferredSettings(_maskSettings);
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void setCandidatesSelected(Map<String, bool> changes) {
    _ensureEditable();
    if (changes.isEmpty) return;
    var changed = false;
    final updated = List<DetectionCandidate>.of(_candidates);
    for (var i = 0; i < updated.length; i++) {
      final candidate = updated[i];
      final target = changes[candidate.id];
      if (target == null || target == candidate.selected) continue;
      final next = candidate.copyWith(selected: target);
      updated[i] = next;
      changed = true;
    }
    if (!changed) return;
    _candidates = updated;
    if (_stage == RedactionStage.editing) {
      for (final candidate in updated) {
        if (changes.containsKey(candidate.id)) {
          _syncMaskForCandidate(candidate);
        }
      }
    }
    _recordHistory();
    _persistPreferredSettings(_maskSettings);
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

  void toggleTextGroup(String groupId) {
    _ensureEditable();
    final group = _candidates
        .where(
          (candidate) =>
              candidate.kind == DetectionKind.textLine &&
              candidate.groupId == groupId,
        )
        .toList();
    if (group.isEmpty) return;
    final selectAll = group.any((candidate) => !candidate.selected);
    setCandidatesSelected({
      for (final candidate in group) candidate.id: selectAll,
    });
  }

  void setKindSelected(DetectionKind kind, bool selected) {
    _ensureEditable();
    final targets = _candidates.where((candidate) => candidate.kind == kind);
    setCandidatesSelected({
      for (final candidate in targets) candidate.id: selected,
    });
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
        pixelSize: _maskSettings.pixelSize,
      ),
    ];
    _recordHistory();
    _persistPreferredSettings(_maskSettings);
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
    _persistPreferredSettings(_maskSettings);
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

  void setMaskBlurStrength(double strength, {bool commit = true}) {
    if (!strength.isFinite ||
        strength < minMaskBlurStrength ||
        strength > maxMaskBlurStrength) {
      throw ArgumentError.value(
        strength,
        'strength',
        '模糊程度必须在 $minMaskBlurStrength 到 $maxMaskBlurStrength 之间',
      );
    }
    _updateMaskSettings(
      _maskSettings.copyWith(blurStrength: strength),
      commit: commit,
    );
  }

  void setMaskPixelSize(int size, {bool commit = true}) {
    if (size < minMaskPixelSize || size > maxMaskPixelSize) {
      throw ArgumentError.value(
        size,
        'size',
        '马赛克粒度必须在 $minMaskPixelSize 到 $maxMaskPixelSize 之间',
      );
    }
    _updateMaskSettings(_maskSettings.copyWith(pixelSize: size), commit: commit);
  }

  void setMaskPadding(double padding, {bool commit = true}) =>
      _updateMaskSettings(
        _maskSettings.copyWith(padding: padding),
        commit: commit,
      );

  void commitMaskSettings() {
    _ensureEditable();
    if (_historyIndex >= 0 && _historyIndex < _history.length) {
      final last = _history[_historyIndex].settings;
      if (last.style == _maskSettings.style &&
          last.colorMode == _maskSettings.colorMode &&
          last.color == _maskSettings.color &&
          last.padding == _maskSettings.padding &&
          last.blurStrength == _maskSettings.blurStrength &&
          last.pixelSize == _maskSettings.pixelSize) {
        return;
      }
    }
    _recordHistory();
    _persistPreferredSettings(_maskSettings);
    _refreshAdaptivePreviewColors();
    notifyListeners();
  }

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
    _maskSettings = _preferredSettings;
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

  void _updateMaskSettings(MaskStyleSettings settings, {bool commit = true}) {
    _ensureEditable();
    if (_maskSettings.style == settings.style &&
        _maskSettings.colorMode == settings.colorMode &&
        _maskSettings.color == settings.color &&
        _maskSettings.padding == settings.padding &&
        _maskSettings.blurStrength == settings.blurStrength &&
        _maskSettings.pixelSize == settings.pixelSize) {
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
          pixelSize: settings.pixelSize,
          rect: _expandedRect(mask.sourceRect),
        ),
    ];
    if (commit) {
      _recordHistory();
      _persistPreferredSettings(_maskSettings);
      _refreshAdaptivePreviewColors();
    }
    notifyListeners();
  }

  static MaskStyleSettings _loadPreferredSettings(
    SharedPreferences? preferences,
  ) {
    if (preferences == null) return MaskStyleSettings.defaultSettings;
    final styleName = preferences.getString(_prefStyleKey);
    final style = MaskStyle.values.firstWhere(
      (item) => item.name == styleName,
      orElse: () => MaskStyleSettings.defaultSettings.style,
    );
    final colorModeName = preferences.getString(_prefColorModeKey);
    final colorMode = MaskColorMode.values.firstWhere(
      (item) => item.name == colorModeName,
      orElse: () => MaskStyleSettings.defaultSettings.colorMode,
    );
    final color =
        preferences.getInt(_prefColorKey) ??
        MaskStyleSettings.defaultSettings.color;
    final padding =
        (preferences.getDouble(_prefPaddingKey) ??
                MaskStyleSettings.defaultSettings.padding)
            .clamp(0.0, 12.0)
            .toDouble();
    final blurStrength =
        (preferences.getDouble(_prefBlurKey) ?? defaultMaskBlurStrength)
            .clamp(minMaskBlurStrength, maxMaskBlurStrength)
            .toDouble();
    final pixelSize =
        (preferences.getInt(_prefPixelSizeKey) ?? defaultMaskPixelSize)
            .clamp(minMaskPixelSize, maxMaskPixelSize)
            .toInt();
    return MaskStyleSettings(
      style: style,
      colorMode: colorMode,
      color: color,
      padding: padding,
      blurStrength: blurStrength,
      pixelSize: pixelSize,
    );
  }

  void _persistPreferredSettings(MaskStyleSettings settings) {
    _preferredSettings = settings;
    final prefs = _preferences;
    if (prefs == null) return;
    unawaited(prefs.setString(_prefStyleKey, settings.style.name));
    unawaited(prefs.setString(_prefColorModeKey, settings.colorMode.name));
    unawaited(prefs.setInt(_prefColorKey, settings.color));
    unawaited(prefs.setDouble(_prefPaddingKey, settings.padding));
    unawaited(prefs.setDouble(_prefBlurKey, settings.blurStrength));
    unawaited(prefs.setInt(_prefPixelSizeKey, settings.pixelSize));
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
