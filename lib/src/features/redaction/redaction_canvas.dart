/// Zoomable image canvas with redaction and interaction overlays.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';
import 'package:pixelforge/src/features/redaction/redaction_adaptive_preview_status.dart';
import 'package:pixelforge/src/features/redaction/redaction_blur_overlay.dart';
import 'package:pixelforge/src/features/redaction/redaction_candidate_layout.dart';

class RedactionCanvas extends StatefulWidget {
  const RedactionCanvas({
    super.key,
    required this.path,
    required this.size,
    required this.candidates,
    required this.masks,
    this.adaptiveColors = const {},
    this.adaptivePreviewing = false,
    this.adaptivePreviewError,
    required this.mode,
    required this.onSelectCandidate,
    required this.onAddManualRect,
  });

  final String path;
  final ImageSize size;
  final List<DetectionCandidate> candidates;
  final List<MaskRegion> masks;
  final Map<String, int> adaptiveColors;
  final bool adaptivePreviewing;
  final String? adaptivePreviewError;
  final RedactionInteractionMode mode;
  final ValueChanged<String> onSelectCandidate;
  final ValueChanged<PixelRect> onAddManualRect;

  @override
  State<RedactionCanvas> createState() => _RedactionCanvasState();
}

class _RedactionCanvasState extends State<RedactionCanvas> {
  final _transformationController = TransformationController();
  Offset? _dragStart;
  Offset? _dragCurrent;
  var _zoomScale = 1.0;

  @override
  void didUpdateWidget(covariant RedactionCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _transformationController.value = Matrix4.identity();
      _zoomScale = 1.0;
    }
  }

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = widget.size.width.toDouble();
        final height = widget.size.height.toDouble();
        final fitScale = math.min(
          constraints.maxWidth / width,
          constraints.maxHeight / height,
        );
        final scale = fitScale.isFinite && fitScale > 0 ? fitScale : 1.0;
        return _buildViewport(constraints, scale);
      },
    );
  }

  Widget _buildViewport(BoxConstraints constraints, double scale) {
    final freeBox = widget.mode == RedactionInteractionMode.freeBox;
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: SizedBox(
        width: constraints.maxWidth,
        height: constraints.maxHeight,
        child: InteractiveViewer(
          transformationController: _transformationController,
          constrained: false,
          panEnabled: !freeBox,
          scaleEnabled: !freeBox,
          minScale: 1,
          maxScale: 6,
          boundaryMargin: const EdgeInsets.all(80),
          onInteractionEnd: (_) => _updateZoomScale(),
          child: SizedBox(
            width: constraints.maxWidth,
            height: constraints.maxHeight,
            child: Center(
              child: SizedBox(
                width: widget.size.width * scale,
                height: widget.size.height * scale,
                child: _buildEditor(scale, freeBox),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditor(double scale, bool freeBox) {
    final displayWidth = widget.size.width * scale;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) => _selectAt(details.localPosition, scale),
      onPanStart: freeBox
          ? (details) => setState(() {
              _dragStart = details.localPosition;
              _dragCurrent = details.localPosition;
            })
          : null,
      onPanUpdate: freeBox
          ? (details) => setState(() {
              _dragCurrent = details.localPosition;
            })
          : null,
      onPanEnd: freeBox ? (_) => _finishDrag(scale) : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (widget.masks.any((mask) => mask.style == MaskStyle.blur))
            RedactionBlurredImage(
              masks: widget.masks,
              scale: scale,
              child: _buildSourceImage(displayWidth),
            )
          else
            _buildSourceImage(displayWidth),
          if (_hasMissingAdaptiveColor)
            AdaptivePreviewStatus(
              processing: widget.adaptivePreviewing,
              error: widget.adaptivePreviewError,
            ),
          _buildRedactionPaint(scale),
        ],
      ),
    );
  }

  Widget _buildRedactionPaint(double scale) {
    final scheme = Theme.of(context).colorScheme;
    return CustomPaint(
      painter: _RedactionPainter(
        scale: scale,
        candidates: widget.candidates,
        masks: widget.masks,
        adaptiveColors: widget.adaptiveColors,
        adaptivePreviewing: widget.adaptivePreviewing,
        adaptivePreviewError: widget.adaptivePreviewError,
        mode: widget.mode,
        draft: _draft(scale),
        draftColor: scheme.primary,
        candidateColor: scheme.secondary,
      ),
    );
  }

  Widget _buildSourceImage(double displayWidth) => StaticImageFile(
    path: widget.path,
    fit: BoxFit.fill,
    cacheWidth:
        (displayWidth * MediaQuery.devicePixelRatioOf(context) * _zoomScale)
            .ceil()
            .clamp(1, widget.size.width)
            .toInt(),
    filterQuality: FilterQuality.medium,
    errorBuilder: (_, error, _) => Center(child: Text('图片无法读取：$error')),
  );

  bool get _hasMissingAdaptiveColor => widget.masks.any(
    (mask) =>
        mask.style == MaskStyle.solid &&
        mask.colorMode == MaskColorMode.adaptive &&
        !widget.adaptiveColors.containsKey(mask.id),
  );

  void _updateZoomScale() {
    final nextScale = _transformationController.value.getMaxScaleOnAxis();
    if (nextScale == _zoomScale) return;
    setState(() => _zoomScale = nextScale);
  }

  PixelRect? _draft(double scale) {
    if (_dragStart == null || _dragCurrent == null) return null;
    return PixelRect(
      left: _dragStart!.dx / scale,
      top: _dragStart!.dy / scale,
      right: _dragCurrent!.dx / scale,
      bottom: _dragCurrent!.dy / scale,
    ).normalized();
  }

  void _selectAt(Offset position, double scale) {
    if (widget.mode != RedactionInteractionMode.selection) return;
    final x = position.dx / scale;
    final y = position.dy / scale;
    final visible =
        widget.candidates
            .where((candidate) => candidate.rect.contains(x, y))
            .toList()
          ..sort(_compareTapPriority);
    if (visible.isNotEmpty) widget.onSelectCandidate(visible.first.id);
  }

  int _compareTapPriority(DetectionCandidate first, DetectionCandidate second) {
    final firstIsWord = first.kind == DetectionKind.textLine;
    final secondIsWord = second.kind == DetectionKind.textLine;
    if (firstIsWord != secondIsWord) return firstIsWord ? -1 : 1;
    return _area(first.rect).compareTo(_area(second.rect));
  }

  double _area(PixelRect rect) => rect.width * rect.height;

  void _finishDrag(double scale) {
    final draft = _draft(scale);
    setState(() {
      _dragStart = null;
      _dragCurrent = null;
    });
    if (draft != null && draft.width >= 2 && draft.height >= 2) {
      widget.onAddManualRect(draft);
    }
  }
}

class _RedactionPainter extends CustomPainter {
  _RedactionPainter({
    required this.scale,
    required this.candidates,
    required this.masks,
    required this.adaptiveColors,
    required this.adaptivePreviewing,
    required this.adaptivePreviewError,
    required this.mode,
    required this.draft,
    required this.draftColor,
    required this.candidateColor,
  });

  final double scale;
  final List<DetectionCandidate> candidates;
  final List<MaskRegion> masks;
  final Map<String, int> adaptiveColors;
  final bool adaptivePreviewing;
  final String? adaptivePreviewError;
  final RedactionInteractionMode mode;
  final PixelRect? draft;
  final Color draftColor;
  final Color candidateColor;

  @override
  void paint(Canvas canvas, Size displaySize) {
    _drawMasks(canvas);
    if (mode == RedactionInteractionMode.selection) _drawCandidates(canvas);
    if (mode == RedactionInteractionMode.freeBox && draft != null) {
      _drawRect(
        canvas,
        draft!,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = draftColor,
      );
    }
  }

  void _drawMasks(Canvas canvas) {
    for (final mask in masks) {
      if (mask.style != MaskStyle.solid) continue;
      final maskColor = mask.colorMode == MaskColorMode.adaptive
          ? adaptiveColors[mask.id]
          : mask.color;
      if (maskColor == null) continue;
      final color = Color(maskColor);
      _drawRect(
        canvas,
        mask.rect.toEnclosingPixelRect(),
        Paint()..color = color,
      );
    }
  }

  void _drawCandidates(Canvas canvas) {
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = candidateColor;
    for (final rect in mergeAdjacentTextCandidateRects(
      candidates,
      includeSelected: true,
    )) {
      _drawRect(canvas, rect, outline);
    }
    for (final candidate in candidates) {
      if (candidate.kind == DetectionKind.textLine) continue;
      _drawRect(canvas, candidate.rect, outline);
    }
  }

  void _drawRect(Canvas canvas, PixelRect rect, Paint paint) {
    canvas.drawRect(
      Rect.fromLTRB(
        rect.left * scale,
        rect.top * scale,
        rect.right * scale,
        rect.bottom * scale,
      ),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _RedactionPainter oldDelegate) =>
      oldDelegate.scale != scale ||
      oldDelegate.mode != mode ||
      oldDelegate.candidates != candidates ||
      oldDelegate.masks != masks ||
      oldDelegate.adaptiveColors != adaptiveColors ||
      oldDelegate.draft != draft ||
      oldDelegate.draftColor != draftColor ||
      oldDelegate.candidateColor != candidateColor;
}
