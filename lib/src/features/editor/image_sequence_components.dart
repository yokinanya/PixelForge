/// 导入截图页面的预览与计算操作组件。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/session_controller.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';
import 'package:pixelforge/src/features/editor/result_page.dart';

class ImageSequencePreview extends StatelessWidget {
  const ImageSequencePreview({
    super.key,
    required this.controller,
    required this.images,
    required this.currentIndex,
    required this.onPageChanged,
  });

  final PageController controller;
  final List<SessionImage> images;
  final int currentIndex;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final image = images[currentIndex];
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Text(
                '第 ${currentIndex + 1} / ${images.length} 张',
                style: theme.textTheme.titleSmall,
              ),
              const Spacer(),
              Text(
                '${image.size.width} × ${image.size.height} px',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(16),
            ),
            clipBehavior: Clip.antiAlias,
            child: PageView.builder(
              controller: controller,
              itemCount: images.length,
              onPageChanged: onPageChanged,
              itemBuilder: (context, index) => _FullImage(image: images[index]),
            ),
          ),
        ),
      ],
    );
  }
}

class _FullImage extends StatefulWidget {
  const _FullImage({required this.image});

  final SessionImage image;

  @override
  State<_FullImage> createState() => _FullImageState();
}

class _FullImageState extends State<_FullImage> {
  final _transformationController = TransformationController();
  var _decodeScaleBucket = 1;

  @override
  void initState() {
    super.initState();
    _transformationController.addListener(_updateDecodeScale);
  }

  @override
  void didUpdateWidget(covariant _FullImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image.path == widget.image.path) return;
    _decodeScaleBucket = 1;
    _transformationController.value = Matrix4.identity();
  }

  @override
  void dispose() {
    _transformationController
      ..removeListener(_updateDecodeScale)
      ..dispose();
    super.dispose();
  }

  void _updateDecodeScale() {
    final scale = _transformationController.value.getMaxScaleOnAxis();
    final next = scale >= 4
        ? 5
        : scale >= 2
        ? 4
        : scale >= 1.5
        ? 2
        : 1;
    if (next == _decodeScaleBucket) return;
    setState(() => _decodeScaleBucket = next);
  }

  @override
  Widget build(BuildContext context) {
    return InteractiveViewer(
      minScale: 1,
      maxScale: 5,
      boundaryMargin: const EdgeInsets.all(24),
      transformationController: _transformationController,
      child: SizedBox.expand(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final image = widget.image;
            final fitScale = math.min(
              constraints.maxWidth / image.size.width,
              constraints.maxHeight / image.size.height,
            );
            final displayWidth = image.size.width * fitScale;
            final cacheWidth =
                (displayWidth *
                        MediaQuery.devicePixelRatioOf(context) *
                        _decodeScaleBucket)
                    .ceil()
                    .clamp(1, image.size.width)
                    .toInt();
            return StaticImageFile(
              path: image.path,
              fit: BoxFit.contain,
              cacheWidth: cacheWidth,
              errorBuilder: (_, error, _) =>
                  Center(child: Text('图片无法读取：$error')),
            );
          },
        ),
      ),
    );
  }
}

class CalculationFooter extends StatelessWidget {
  const CalculationFooter({super.key, required this.session});

  final SessionController session;

  @override
  Widget build(BuildContext context) {
    final isCalculating = session.analyzing;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        children: [
          if (isCalculating)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: LinearProgressIndicator(),
            ),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: isCalculating
                  ? null
                  : () => _nextStep(context, session),
              icon: const Icon(Icons.auto_awesome_motion_outlined),
              label: Text(isCalculating ? '正在分析接缝…' : '下一步'),
            ),
          ),
        ],
      ),
    );
  }

  void _nextStep(BuildContext context, SessionController session) {
    if (session.hasPendingAnalysis) {
      unawaited(session.recalculateStitch());
    }
    Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => StitchResultPage(session: session)),
    );
  }
}
