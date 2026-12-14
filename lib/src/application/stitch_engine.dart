/// Image analysis and composition used by a stitching session.
library;

import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/ffi/rust_bridge.dart';

abstract interface class StitchEngine {
  bool get available;
  Future<PairAnalysis> analyzePair(String topPath, String bottomPath);
  Future<(int, int)> compose(ComposeRequest request);
}
