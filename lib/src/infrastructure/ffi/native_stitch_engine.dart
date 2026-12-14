/// Native implementation of stitching analysis and composition.
library;

import 'package:pixelforge/src/application/stitch_engine.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/ffi/rust_bridge.dart';

class NativeStitchEngine implements StitchEngine {
  const NativeStitchEngine(this.bridge);

  final RustBridge? bridge;

  @override
  bool get available => bridge != null;

  @override
  Future<PairAnalysis> analyzePair(String topPath, String bottomPath) {
    if (!available) throw RustBridgeUnavailable();
    return runAnalyzePairInIsolate(topPath, bottomPath);
  }

  @override
  Future<(int, int)> compose(ComposeRequest request) {
    if (!available) throw RustBridgeUnavailable();
    return runComposeInIsolate(request);
  }
}
