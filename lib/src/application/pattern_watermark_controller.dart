/// Session state and batch workflow for the pattern/stamp watermark tool.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pixelforge/src/application/pattern_watermark_models.dart';
import 'package:pixelforge/src/application/pattern_watermark_placement.dart';
import 'package:pixelforge/src/application/pattern_watermark_renderer.dart';
import 'package:pixelforge/src/application/pattern_watermark_stamp.dart';
import 'package:pixelforge/src/infrastructure/storage/pattern_watermark_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef PatternPlacementAnalyzer =
    Future<PatternPlacement> Function(
      String path, {
      required PatternPlacementStrategy strategy,
    });

typedef PatternColorAnalyzer =
    Future<({int autoColor, int glowColor})> Function(
      String path, {
      required double x,
      required double y,
    });

class PatternWatermarkController extends ChangeNotifier {
  PatternWatermarkController({
    required this.store,
    SharedPreferences? preferences,
    PatternPlacementAnalyzer? placementAnalyzer,
    PatternColorAnalyzer? colorAnalyzer,
  }) : _preferences = preferences,
       _placementAnalyzer = placementAnalyzer ?? _defaultPlacementAnalyzer,
       _colorAnalyzer = colorAnalyzer ?? _defaultColorAnalyzer {
    _settings = _loadSettings(preferences);
    _savedStamps = _loadSavedStamps(preferences);
    final storedActiveId = preferences?.getString(_prefActiveStampIdKey);
    if (storedActiveId != null &&
        _savedStamps.any((stamp) => stamp.id == storedActiveId)) {
      _activeStampId = storedActiveId;
    } else if (_savedStamps.isNotEmpty) {
      _activeStampId = _savedStamps.first.id;
    }
  }

  static const _prefMarkerKindKey = 'pattern_wm_marker_kind';
  static const _prefTextKey = 'pattern_wm_text';
  static const _prefFontWeightKey = 'pattern_wm_font_weight';
  static const _prefStrategyKey = 'pattern_wm_strategy';
  static const _prefColorModeKey = 'pattern_wm_color_mode';
  static const _prefScaleKey = 'pattern_wm_scale';
  static const _prefOpacityKey = 'pattern_wm_opacity';
  static const _prefSavedStampsKey = 'pattern_wm_saved_stamps';
  static const _prefActiveStampIdKey = 'pattern_wm_active_stamp_id';

  final PatternWatermarkStore store;
  final SharedPreferences? _preferences;
  final PatternPlacementAnalyzer _placementAnalyzer;
  final PatternColorAnalyzer _colorAnalyzer;

  List<PatternWatermarkJob> _jobs = const [];
  var _activeIndex = 0;
  late PatternWatermarkSettings _settings;
  List<CustomStampAsset> _savedStamps = const [];
  String? _activeStampId;
  var _busy = false;
  var _exporting = false;
  var _operationToken = 0;
  String? _error;

  List<PatternWatermarkJob> get jobs => List.unmodifiable(_jobs);
  int get activeIndex => _activeIndex;
  PatternWatermarkJob? get activeJob =>
      _jobs.isEmpty ? null : _jobs[_activeIndex.clamp(0, _jobs.length - 1)];
  PatternWatermarkSettings get settings => _settings;
  List<CustomStampAsset> get savedStamps => List.unmodifiable(_savedStamps);
  CustomStampAsset? get customStamp {
    if (_savedStamps.isEmpty) return null;
    for (final stamp in _savedStamps) {
      if (stamp.id == _activeStampId) return stamp;
    }
    return _savedStamps.first;
  }
  bool get busy => _busy;
  bool get exporting => _exporting;
  String? get error => _error;
  bool get canExport => _settings.markerKind == PatternMarkerKind.text
      ? _settings.text.trim().isNotEmpty
      : customStamp != null;

  static Future<PatternPlacement> _defaultPlacementAnalyzer(
    String path, {
    required PatternPlacementStrategy strategy,
  }) => analyzePatternPlacementFromFile(path, strategy: strategy);

  static Future<({int autoColor, int glowColor})> _defaultColorAnalyzer(
    String path, {
    required double x,
    required double y,
  }) => analyzePatternColorsFromFile(path, x: x, y: y);

  Future<void> importImages(List<String> sourcePaths, {bool append = false}) async {
    if (sourcePaths.isEmpty) return;
    final token = ++_operationToken;
    _busy = true;
    _error = null;
    notifyListeners();

    final existingJobs = append ? List<PatternWatermarkJob>.of(_jobs) : <PatternWatermarkJob>[];
    final previousToDelete = append ? const <String>[] : _jobs.map((j) => j.path).toList();
    final newlyImported = <PatternWatermarkJob>[];

    try {
      for (final sourcePath in sourcePaths) {
        if (token != _operationToken) break;
        final importedPath = await store.importFile(sourcePath);
        try {
          final size = await store.readSize(importedPath);
          if (size.width <= 0 || size.height <= 0) {
            throw const FormatException('无法读取图片尺寸');
          }
          final placement = await _placementAnalyzer(
            importedPath,
            strategy: _settings.strategy,
          );
          if (token != _operationToken) {
            await store.deleteFile(importedPath);
            break;
          }
          final name = _baseName(sourcePath);
          newlyImported.add(
            PatternWatermarkJob(
              id: 'pwm_${DateTime.now().microsecondsSinceEpoch}_${newlyImported.length}',
              path: importedPath,
              name: name,
              size: size,
              placement: placement,
            ),
          );
        } catch (_) {
          await store.deleteFile(importedPath);
          rethrow;
        }
      }
      if (token != _operationToken) return;
      _jobs = [...existingJobs, ...newlyImported];
      if (!append || existingJobs.isEmpty) {
        _activeIndex = 0;
      } else if (newlyImported.isNotEmpty) {
        _activeIndex = existingJobs.length;
      }
      for (final path in previousToDelete) {
        await store.deleteFile(path);
      }
    } catch (error) {
      if (token == _operationToken) {
        _error = '导入或分析图片失败：$error';
      }
    } finally {
      if (token == _operationToken) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> importCustomPngStamp(String sourcePath) async {
    _error = null;
    try {
      final bytes = await File(sourcePath).readAsBytes();
      final dims = validatePngStampBytes(bytes);
      final savedPath = await store.saveCustomStamp(bytes);
      final stamp = CustomStampAsset(
        id: 'stamp_${DateTime.now().microsecondsSinceEpoch}',
        path: savedPath,
        name: _baseName(sourcePath),
        width: dims.width,
        height: dims.height,
      );
      _savedStamps = [..._savedStamps, stamp];
      _activeStampId = stamp.id;
      _settings = _settings.copyWith(markerKind: PatternMarkerKind.stamp);
      _persistSettings(_settings);
      _persistSavedStamps();
      notifyListeners();
    } catch (error) {
      _error = '导入 PNG 图案失败：$error';
      notifyListeners();
    }
  }

  void selectStamp(String stampId) {
    if (!_savedStamps.any((stamp) => stamp.id == stampId)) return;
    _activeStampId = stampId;
    _settings = _settings.copyWith(markerKind: PatternMarkerKind.stamp);
    _persistSettings(_settings);
    _persistSavedStamps();
    notifyListeners();
  }

  void setMarkerKind(PatternMarkerKind kind) {
    if (_settings.markerKind == kind) return;
    _settings = _settings.copyWith(markerKind: kind);
    _persistSettings(_settings);
    notifyListeners();
  }

  void setText(String text) {
    if (_settings.text == text) return;
    _settings = _settings.copyWith(text: text);
    _persistSettings(_settings);
    notifyListeners();
  }

  void setFontWeightIndex(int index) {
    final clamped = index.clamp(0, 2);
    if (_settings.fontWeightIndex == clamped) return;
    _settings = _settings.copyWith(fontWeightIndex: clamped);
    _persistSettings(_settings);
    notifyListeners();
  }

  Future<void> removeSavedStamp(String stampId) async {
    final index = _savedStamps.indexWhere((stamp) => stamp.id == stampId);
    if (index < 0) return;
    final removed = _savedStamps[index];
    final next = List<CustomStampAsset>.of(_savedStamps)..removeAt(index);
    _savedStamps = next;
    if (_activeStampId == stampId) {
      _activeStampId = next.isEmpty ? null : next.first.id;
    }
    _persistSavedStamps();
    notifyListeners();
    await store.deleteFile(removed.path);
  }

  Future<void> setStrategy(PatternPlacementStrategy strategy) async {
    if (_settings.strategy == strategy) return;
    _settings = _settings.copyWith(strategy: strategy);
    _persistSettings(_settings);
    notifyListeners();
    if (_jobs.isEmpty) return;

    final token = ++_operationToken;
    _busy = true;
    notifyListeners();
    try {
      final updated = <PatternWatermarkJob>[];
      for (final job in _jobs) {
        if (token != _operationToken) return;
        final placement = await _placementAnalyzer(
          job.path,
          strategy: strategy,
        );
        updated.add(job.copyWith(placement: placement, clearOverride: true));
      }
      if (token != _operationToken) return;
      _jobs = updated;
    } catch (error) {
      if (token == _operationToken) {
        _error = '重新计算水印位置失败：$error';
      }
    } finally {
      if (token == _operationToken) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  void setColorMode(PatternColorMode mode) {
    if (_settings.colorMode == mode) return;
    _settings = _settings.copyWith(colorMode: mode);
    _persistSettings(_settings);
    notifyListeners();
  }

  void setScale(double scale, {bool persist = true}) {
    final clamped = scale.clamp(minPatternScale, maxPatternScale).toDouble();
    if (_settings.scale == clamped) return;
    _settings = _settings.copyWith(scale: clamped);
    if (persist) _persistSettings(_settings);
    notifyListeners();
  }

  void setOpacity(double opacity, {bool persist = true}) {
    final clamped = opacity
        .clamp(minPatternOpacity, maxPatternOpacity)
        .toDouble();
    if (_settings.opacity == clamped) return;
    _settings = _settings.copyWith(opacity: clamped);
    if (persist) _persistSettings(_settings);
    notifyListeners();
  }

  void commitSettings() => _persistSettings(_settings);

  void selectJob(int index) {
    if (index < 0 || index >= _jobs.length || index == _activeIndex) return;
    _activeIndex = index;
    notifyListeners();
  }

  Future<void> removeJob(int index) async {
    if (index < 0 || index >= _jobs.length) return;
    final removed = _jobs[index];
    final next = List<PatternWatermarkJob>.of(_jobs)..removeAt(index);
    _jobs = next;
    if (_jobs.isEmpty) {
      _activeIndex = 0;
    } else if (_activeIndex >= _jobs.length) {
      _activeIndex = _jobs.length - 1;
    }
    notifyListeners();
    await store.deleteFile(removed.path);
  }

  void updateActivePosition(double xRatio, double yRatio) {
    final current = activeJob;
    if (current == null) return;
    final x = xRatio.clamp(0.05, 0.95).toDouble();
    final y = yRatio.clamp(0.05, 0.95).toDouble();
    final nextOverride = (current.override ?? PatternOverride(x: x, y: y))
        .copyWith(x: x, y: y);
    _jobs = List<PatternWatermarkJob>.of(_jobs)
      ..[_activeIndex] = current.copyWith(override: nextOverride);
    notifyListeners();
  }

  Future<void> refreshActiveAutoColor() async {
    final current = activeJob;
    if (current == null) return;
    final index = _activeIndex;
    final jobId = current.id;
    try {
      final colors = await _colorAnalyzer(
        current.path,
        x: current.effectiveX,
        y: current.effectiveY,
      );
      if (index < _jobs.length && _jobs[index].id == jobId) {
        _jobs = List<PatternWatermarkJob>.of(_jobs)
          ..[index] = _jobs[index].copyWith(
            placement: _jobs[index].placement.copyWith(
              autoColor: colors.autoColor,
              glowColor: colors.glowColor,
            ),
          );
        notifyListeners();
      }
    } catch (_) {
      // Keep previous autoColor if sampling fails during rapid drag.
    }
  }

  void resetActiveOverride() {
    final current = activeJob;
    if (current == null || current.override == null) return;
    _jobs = List<PatternWatermarkJob>.of(_jobs)
      ..[_activeIndex] = current.copyWith(clearOverride: true);
    notifyListeners();
  }

  String exportPath(String fileName) => store.exportPath(fileName);

  Future<bool> exportJob(PatternWatermarkJob job, String outPath) async {
    if (_exporting) return false;
    if (!canExport) {
      _error = _settings.markerKind == PatternMarkerKind.text
          ? '请先输入水印文字'
          : '请先导入 PNG 水印图案';
      notifyListeners();
      return false;
    }
    _exporting = true;
    _error = null;
    notifyListeners();
    try {
      await store.ensureExportDirectory();
      await PatternWatermarkRenderer.render(
        job: job,
        settings: _settings,
        outPath: outPath,
        customStamp: customStamp,
      );
      return true;
    } catch (error) {
      _error = '导出图案水印失败：$error';
      return false;
    } finally {
      _exporting = false;
      notifyListeners();
    }
  }

  Future<void> clearSession() async {
    ++_operationToken;
    _jobs = const [];
    _activeIndex = 0;
    _busy = false;
    _exporting = false;
    _error = null;
    notifyListeners();
    await store.clearSession();
  }

  String _baseName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final fileName = slash >= 0 ? normalized.substring(slash + 1) : normalized;
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  static PatternWatermarkSettings _loadSettings(SharedPreferences? prefs) {
    if (prefs == null) return PatternWatermarkSettings.defaultSettings;
    final kindName = prefs.getString(_prefMarkerKindKey);
    final markerKind = PatternMarkerKind.values.firstWhere(
      (item) => item.name == kindName,
      orElse: () => PatternMarkerKind.stamp,
    );
    final text = prefs.getString(_prefTextKey) ?? '';
    final fontWeightIndex = (prefs.getInt(_prefFontWeightKey) ?? 1).clamp(0, 2);
    final strategyName = prefs.getString(_prefStrategyKey);
    final strategy = PatternPlacementStrategy.values.firstWhere(
      (item) => item.name == strategyName,
      orElse: () => PatternPlacementStrategy.overlapSubject,
    );
    final colorModeName = prefs.getString(_prefColorModeKey);
    final colorMode = PatternColorMode.values.firstWhere(
      (item) => item.name == colorModeName,
      orElse: () => PatternColorMode.auto,
    );
    final scale = (prefs.getDouble(_prefScaleKey) ?? defaultPatternScale)
        .clamp(minPatternScale, maxPatternScale)
        .toDouble();
    final opacity = (prefs.getDouble(_prefOpacityKey) ?? defaultPatternOpacity)
        .clamp(minPatternOpacity, maxPatternOpacity)
        .toDouble();
    return PatternWatermarkSettings(
      markerKind: markerKind,
      text: text,
      fontWeightIndex: fontWeightIndex,
      strategy: strategy,
      colorMode: colorMode,
      scale: scale,
      opacity: opacity,
    );
  }

  static List<CustomStampAsset> _loadSavedStamps(SharedPreferences? prefs) {
    if (prefs == null) return const [];
    final raw = prefs.getString(_prefSavedStampsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final loaded = <CustomStampAsset>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final stamp = CustomStampAsset.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (stamp != null && File(stamp.path).existsSync()) {
          loaded.add(stamp);
        }
      }
      return loaded;
    } catch (_) {
      return const [];
    }
  }

  void _persistSettings(PatternWatermarkSettings settings) {
    final prefs = _preferences;
    if (prefs == null) return;
    unawaited(prefs.setString(_prefMarkerKindKey, settings.markerKind.name));
    unawaited(prefs.setString(_prefTextKey, settings.text));
    unawaited(prefs.setInt(_prefFontWeightKey, settings.fontWeightIndex));
    unawaited(prefs.setString(_prefStrategyKey, settings.strategy.name));
    unawaited(prefs.setString(_prefColorModeKey, settings.colorMode.name));
    unawaited(prefs.setDouble(_prefScaleKey, settings.scale));
    unawaited(prefs.setDouble(_prefOpacityKey, settings.opacity));
  }

  void _persistSavedStamps() {
    final prefs = _preferences;
    if (prefs == null) return;
    final payload = jsonEncode([
      for (final stamp in _savedStamps) stamp.toJson(),
    ]);
    unawaited(prefs.setString(_prefSavedStampsKey, payload));
    if (_activeStampId == null) {
      unawaited(prefs.remove(_prefActiveStampIdKey));
    } else {
      unawaited(prefs.setString(_prefActiveStampIdKey, _activeStampId!));
    }
  }
}
