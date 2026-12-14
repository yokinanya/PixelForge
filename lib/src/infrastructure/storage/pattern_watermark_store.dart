/// Local storage for pattern watermark session images, custom stamps, and exports.
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/storage/temp_store.dart';

class PatternWatermarkStore {
  PatternWatermarkStore._(
    this._sessionDirectory,
    this._stampDirectory,
    this._exportDirectory,
  );

  static PatternWatermarkStore? _instance;

  final Directory _sessionDirectory;
  final Directory _stampDirectory;
  final Directory _exportDirectory;

  static PatternWatermarkStore withDirectory(Directory directory) =>
      PatternWatermarkStore._(directory, directory, directory);

  static Future<PatternWatermarkStore> instance() async {
    if (_instance != null) return _instance!;
    final documents = await getApplicationDocumentsDirectory();
    final cache = await getApplicationCacheDirectory();
    final sessionDirectory = Directory(
      '${documents.path}/pattern_watermark_session',
    );
    final stampDirectory = Directory(
      '${documents.path}/pattern_watermark_stamps',
    );
    final exportDirectory = Directory(
      '${cache.path}/pattern_watermark_exports',
    );
    await Future.wait([
      sessionDirectory.create(recursive: true),
      stampDirectory.create(recursive: true),
      exportDirectory.create(recursive: true),
    ]);
    _instance = PatternWatermarkStore._(
      sessionDirectory,
      stampDirectory,
      exportDirectory,
    );
    return _instance!;
  }

  Future<String> importFile(String sourcePath) async {
    final safeExt = imageExtensionForPath(sourcePath);
    final destination =
        '${_sessionDirectory.path}/image_${DateTime.now().microsecondsSinceEpoch}.$safeExt';
    return (await File(sourcePath).copy(destination)).path;
  }

  Future<String> saveCustomStamp(List<int> pngBytes) async {
    await _stampDirectory.create(recursive: true);
    final destination =
        '${_stampDirectory.path}/stamp_${DateTime.now().microsecondsSinceEpoch}.png';
    final file = File(destination);
    await file.writeAsBytes(pngBytes, flush: true);
    return file.path;
  }

  Future<ImageSize> readSize(String path) => readImageSize(File(path));

  String exportPath(String fileName) => '${_exportDirectory.path}/$fileName';

  Future<void> ensureExportDirectory() =>
      _exportDirectory.create(recursive: true);

  Future<void> deleteFile(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  Future<void> clearSession() async {
    await _clearDirectory(_sessionDirectory);
    await _sessionDirectory.create(recursive: true);
    await _clearDirectory(_exportDirectory);
    await _exportDirectory.create(recursive: true);
  }

  Future<void> _clearDirectory(Directory directory) async {
    if (!directory.existsSync()) return;
    for (final entity in directory.listSync(followLinks: false)) {
      await entity.delete(recursive: entity is Directory);
    }
  }
}
