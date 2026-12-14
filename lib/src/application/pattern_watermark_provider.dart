import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pixelforge/src/application/pattern_watermark_controller.dart';

final patternWatermarkProvider =
    ChangeNotifierProvider<PatternWatermarkController>(
      (ref) => throw UnimplementedError(
        'patternWatermarkProvider must be overridden',
      ),
    );
