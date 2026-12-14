import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixelforge/src/application/redaction_classifier.dart';
import 'package:pixelforge/src/application/redaction_controller.dart';
import 'package:pixelforge/src/application/redaction_exporter.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/application/redaction_ocr_line_merger.dart';
import 'package:pixelforge/src/application/redaction_text_rules.dart';
import 'package:pixelforge/src/application/redaction_word_tokenizer.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/infrastructure/redaction/redaction_detector.dart';
import 'package:pixelforge/src/infrastructure/storage/redaction_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('OCR recall & post-processing', () {
    test('keeps horizontally separated columns on the same visual row', () {
      final merger = RedactionOcrLineMerger();
      final merged = merger.merge(const [
        RawDetection(
          kind: 'textLine',
          text: '姓名：张三',
          rect: PixelRect(left: 10, top: 20, right: 110, bottom: 44),
          confidence: 0.95,
          recognizer: 'chinese',
        ),
        RawDetection(
          kind: 'textLine',
          text: '13800138000',
          rect: PixelRect(left: 140, top: 21, right: 260, bottom: 45),
          confidence: 0.96,
          recognizer: 'latin',
        ),
      ]);
      expect(merged, hasLength(2));
      expect(merged.map((item) => item.text), ['姓名：张三', '13800138000']);
    });

    test('sorts merged symbols left-to-right even when top jitters', () {
      final merger = RedactionOcrLineMerger();
      final merged = merger.merge(const [
        RawDetection(
          kind: 'textLine',
          text: 'AB',
          rect: PixelRect(left: 10, top: 20, right: 50, bottom: 40),
          confidence: 0.9,
          recognizer: 'chinese',
          fragments: [
            TextFragment(
              text: 'AB',
              rect: PixelRect(left: 10, top: 20, right: 50, bottom: 40),
              symbols: [
                TextSymbol(
                  text: 'A',
                  rect: PixelRect(left: 10, top: 22, right: 28, bottom: 40),
                ),
                TextSymbol(
                  text: 'B',
                  rect: PixelRect(left: 30, top: 20, right: 50, bottom: 39),
                ),
              ],
            ),
          ],
        ),
        RawDetection(
          kind: 'textLine',
          text: 'AB',
          rect: PixelRect(left: 10, top: 20, right: 50, bottom: 40),
          confidence: 0.92,
          recognizer: 'latin',
          fragments: [
            TextFragment(
              text: 'AB',
              rect: PixelRect(left: 10, top: 20, right: 50, bottom: 40),
              symbols: [
                TextSymbol(
                  text: 'A',
                  rect: PixelRect(left: 10, top: 22, right: 28, bottom: 40),
                ),
                TextSymbol(
                  text: 'B',
                  rect: PixelRect(left: 30, top: 20, right: 50, bottom: 39),
                ),
              ],
            ),
          ],
        ),
      ]);
      expect(merged, hasLength(1));
      expect(merged.single.text, 'AB');
    });

    test('tokenizer preserves full-width, kana, hangul, and symbol fallback', () {
      final fullWidth = RedactionWordTokenizer.tokenize('ＡＢＣ１２３');
      expect(fullWidth.map((t) => t.text), ['ＡＢＣ１２３']);

      final japanese = RedactionWordTokenizer.tokenize('こんにちは');
      expect(japanese.map((t) => t.text), ['こんにちは']);

      final korean = RedactionWordTokenizer.tokenize('안녕하세요');
      expect(korean.map((t) => t.text), ['안녕하세요']);

      final symbolsOnly = RedactionWordTokenizer.tokenize('***');
      expect(symbolsOnly.map((t) => t.text), ['***']);
    });

    test('classifier keeps text adjacent to barcode instead of wiping it', () {
      final classifier = SensitiveTextClassifier();
      final candidates = classifier.classify(const [
        RawDetection(
          kind: 'barcode',
          rect: PixelRect(left: 20, top: 20, right: 200, bottom: 80),
          confidence: 0.98,
        ),
        // Slightly overlapping bottom edge of barcode, center is outside (y=89)
        RawDetection(
          kind: 'textLine',
          text: '6901234567890',
          rect: PixelRect(left: 30, top: 78, right: 190, bottom: 100),
          confidence: 0.95,
          recognizer: 'latin',
        ),
      ]);
      expect(
        candidates.any(
          (item) =>
              item.kind == DetectionKind.longNumber &&
              item.text == '6901234567890',
        ),
        isTrue,
      );
    });
  });

  group('Expanded sensitive text rules', () {
    List<DetectionKind> matchKinds(String text) => RedactionTextRules.matches(
      item: RawDetection(
        kind: 'textLine',
        text: text,
        rect: const PixelRect(left: 0, top: 0, right: 300, bottom: 24),
      ),
    ).map((m) => m.kind).toList();

    test('matches 18-digit ID card with trailing X', () {
      final matches = RedactionTextRules.matches(
        item: const RawDetection(
          kind: 'textLine',
          text: '身份证 11010119900307123X',
          rect: PixelRect(left: 0, top: 0, right: 300, bottom: 24),
        ),
      );
      expect(matches.map((m) => m.text), contains('11010119900307123X'));
    });

    test('matches spaced phone, landline, grouped bank card, and plates', () {
      expect(matchKinds('联系 138 1234 5678'), contains(DetectionKind.phone));
      expect(matchKinds('电话 010-82345678'), contains(DetectionKind.phone));
      expect(
        matchKinds('卡号 6222 0212 3456 7890'),
        contains(DetectionKind.longNumber),
      );
      expect(matchKinds('车牌 粤B·12345D'), contains(DetectionKind.licensePlate));
      expect(matchKinds('京A88888'), contains(DetectionKind.licensePlate));
    });
  });

  group('RedactionController batch UX & persistence', () {
    testWidgets('toggleTextGroup, slider commit, pixelate, and persistence', (
      tester,
    ) async {
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final dir = await Directory.systemTemp.createTemp('pf_ux_test_');
        final source = File('${dir.path}/src.png');
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawColor(Colors.white, BlendMode.src);
        final img = await recorder.endRecording().toImage(100, 100);
        final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!;
        await source.writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        );
        img.dispose();

        final controller = RedactionController(
          store: RedactionStore.withDirectory(dir),
          detector: const _FakeDetector(),
          engine: _FakeEngine(),
          preferences: prefs,
        );
        try {
          await controller.importImage(source.path);
          final textWords = controller.candidates
              .where((c) => c.kind == DetectionKind.textLine)
              .toList();
          expect(textWords.length, greaterThanOrEqualTo(2));
          final groupId = textWords.first.groupId!;

          // One tap toggles entire line as 1 undo step
          controller.toggleTextGroup(groupId);
          expect(
            controller.candidates
                .where((c) => c.groupId == groupId)
                .every((c) => c.selected),
            isTrue,
          );
          expect(controller.canUndo, isTrue);
          controller.undo();
          expect(
            controller.candidates
                .where((c) => c.groupId == groupId)
                .every((c) => !c.selected),
            isTrue,
          );

          // Slider preview does not spam Undo; commitMaskSettings records once
          controller.setMaskStyle(MaskStyle.pixelate);
          controller.setMaskPixelSize(18, commit: false);
          controller.setMaskPixelSize(24, commit: false);
          controller.commitMaskSettings();
          expect(controller.maskPixelSize, 24);
          controller.undo();
          expect(controller.maskPixelSize, defaultMaskPixelSize);

          // Preferences persist style across new controllers
          controller.setMaskStyle(MaskStyle.pixelate);
          controller.setMaskPixelSize(28);
          final reloaded = RedactionController(
            store: RedactionStore.withDirectory(dir),
            detector: const _FakeDetector(),
            engine: _FakeEngine(),
            preferences: prefs,
          );
          expect(reloaded.maskStyle, MaskStyle.pixelate);
          expect(reloaded.maskPixelSize, 28);
          reloaded.dispose();
        } finally {
          controller.dispose();
          await dir.delete(recursive: true);
        }
      });
    });
  });
}

class _FakeDetector implements RedactionDetector {
  const _FakeDetector();

  @override
  Future<RedactionDetectionResult> analyze(String imagePath) async =>
      const RedactionDetectionResult(
        size: ImageSize(100, 100),
        rawDetections: [
          RawDetection(
            kind: 'textLine',
            text: '测试 第一行 内容',
            rect: PixelRect(left: 10, top: 10, right: 90, bottom: 30),
            confidence: 0.95,
            recognizer: 'chinese',
          ),
        ],
      );
}

class _FakeEngine implements RedactionEngine {
  @override
  bool get available => true;

  @override
  Future<void> export({
    required String sourcePath,
    required List<MaskRegion> masks,
    required ExportFormat format,
    required int quality,
    required String outPath,
  }) async {}

  @override
  Future<List<int>> sampleMaskAverages(
    String sourcePath, {
    required List<Map<String, int>> masks,
  }) async => List.filled(masks.length, 0xFFFFFFFF);
}
