/// Reconstructs a single reading-order OCR line from multiple recognizers.
library;

import 'dart:math' as math;

import 'redaction_models.dart';

class RedactionOcrLineMerger {
  List<RawDetection> merge(List<RawDetection> raw) {
    final textLines =
        raw
            .where((item) => item.kind == 'textLine' && _isLineGeometry(item))
            .toList()
          ..sort(_comparePosition);
    final groups = <List<RawDetection>>[];
    for (final line in textLines) {
      final group = _findGroup(groups, line);
      if (group == null) {
        groups.add([line]);
      } else {
        group.add(line);
      }
    }
    final merged = <RawDetection>[
      ...raw.where((item) => item.kind != 'textLine'),
      for (final group in groups) _mergeGroup(group),
    ]..sort(_comparePosition);
    return merged;
  }

  List<RawDetection>? _findGroup(
    List<List<RawDetection>> groups,
    RawDetection candidate,
  ) {
    for (final group in groups) {
      if (_sameVisualRegion(group, candidate)) return group;
    }
    return null;
  }

  RawDetection _mergeGroup(List<RawDetection> group) {
    if (group.length == 1) return group.single;
    final ordered = [...group]..sort(_compareRecognizerPriority);
    final primary = ordered.first;
    final symbols = _mergeSymbols(ordered);
    if (symbols.isEmpty) return primary;
    final symbolText = symbols.map((symbol) => symbol.text).join();
    final primaryCompact = _compact(primary.text ?? '');
    final symbolCompact = _compact(symbolText);
    final useSymbols =
        primaryCompact.isEmpty ||
        symbolCompact == primaryCompact ||
        (symbolCompact.contains(primaryCompact) &&
            symbolCompact.length >= primaryCompact.length);
    final text = useSymbols ? symbolText : primary.text ?? symbolText;
    final symbolRect = symbols
        .skip(1)
        .fold(symbols.first.rect, (rect, symbol) => rect.union(symbol.rect));
    return RawDetection(
      kind: 'textLine',
      text: text,
      rect: useSymbols
          ? group
                .skip(1)
                .fold(group.first.rect, (rect, item) => rect.union(item.rect))
          : primary.rect,
      confidence: group.map((item) => item.confidence).reduce(math.max),
      recognizer: primary.recognizer,
      fragments: useSymbols
          ? [TextFragment(text: text, rect: symbolRect, symbols: symbols)]
          : primary.fragments,
    );
  }

  String _compact(String value) =>
      value.replaceAll(RegExp(r'[\s，。；：、！？（）【】「」“”‘’]'), '');

  List<TextSymbol> _mergeSymbols(List<RawDetection> lines) {
    final merged = <TextSymbol>[];
    for (final line in lines) {
      for (final fragment in line.fragments) {
        for (final symbol in fragment.symbols) {
          if (_hasOverlappingSymbol(merged, symbol)) continue;
          merged.add(symbol);
        }
      }
    }
    return merged..sort(_compareSymbolPosition);
  }

  bool _hasOverlappingSymbol(List<TextSymbol> symbols, TextSymbol candidate) {
    return symbols.any((existing) {
      final overlapWidth =
          math.min(existing.rect.right, candidate.rect.right) -
          math.max(existing.rect.left, candidate.rect.left);
      final overlapHeight =
          math.min(existing.rect.bottom, candidate.rect.bottom) -
          math.max(existing.rect.top, candidate.rect.top);
      if (overlapWidth <= 0 || overlapHeight <= 0) return false;
      final minWidth = math.min(existing.rect.width, candidate.rect.width);
      final minHeight = math.min(existing.rect.height, candidate.rect.height);
      return overlapWidth / minWidth >= 0.45 &&
          overlapHeight / minHeight >= 0.45;
    });
  }

  /// Only merge detections that overlap the same visual text region (e.g.
  /// Chinese and Latin recognizers reporting the same line). Horizontally
  /// separated columns on the same row are kept as independent lines so no
  /// text is silently discarded.
  bool _sameVisualRegion(List<RawDetection>? group, RawDetection candidate) {
    if (group == null || group.isEmpty) return false;
    if (!_isLineGeometry(candidate)) return false;
    return group.any((line) {
      if (!_isLineGeometry(line)) return false;
      final verticalOverlap =
          math.min(line.rect.bottom, candidate.rect.bottom) -
          math.max(line.rect.top, candidate.rect.top);
      if (verticalOverlap <= 0) return false;
      final minHeight = math.min(line.rect.height, candidate.rect.height);
      if (verticalOverlap / minHeight < 0.45) return false;
      final horizontalOverlap =
          math.min(line.rect.right, candidate.rect.right) -
          math.max(line.rect.left, candidate.rect.left);
      if (horizontalOverlap <= 0) return false;
      final minWidth = math.min(line.rect.width, candidate.rect.width);
      return horizontalOverlap / minWidth >= 0.45;
    });
  }

  bool _isLineGeometry(RawDetection item) {
    final width = item.rect.width;
    final height = item.rect.height;
    if (width <= 0 || height <= 0) return false;
    return height <= width * 8;
  }

  static int _comparePosition(RawDetection first, RawDetection second) {
    final top = first.rect.top.compareTo(second.rect.top);
    return top == 0 ? first.rect.left.compareTo(second.rect.left) : top;
  }

  static int _compareSymbolPosition(TextSymbol first, TextSymbol second) {
    final left = first.rect.left.compareTo(second.rect.left);
    return left == 0 ? first.rect.top.compareTo(second.rect.top) : left;
  }

  static int _compareRecognizerPriority(
    RawDetection first,
    RawDetection second,
  ) {
    final firstScore = _recognizerScore(first);
    final secondScore = _recognizerScore(second);
    if (firstScore != secondScore) return secondScore.compareTo(firstScore);
    final firstLength = (first.text ?? '').trim().length;
    final secondLength = (second.text ?? '').trim().length;
    if (firstLength != secondLength) return secondLength.compareTo(firstLength);
    return second.fragments.length.compareTo(first.fragments.length);
  }

  static int _recognizerScore(RawDetection item) {
    final text = item.text ?? '';
    final hasHan = RegExp(r'[\u4e00-\u9fff]').hasMatch(text);
    final hasLatin = RegExp(r'[A-Za-z0-9]').hasMatch(text);
    if (item.recognizer == 'chinese' && hasHan) return 4;
    if (item.recognizer == 'latin' && !hasHan && hasLatin) return 3;
    if (hasHan) return 2;
    return hasLatin ? 1 : 0;
  }
}
