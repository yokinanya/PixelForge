/// Zoomable image canvas with redaction and interaction overlays.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';
import 'package:pixelforge/src/features/redaction/redaction_blur_overlay.dart';
import 'package:pixelforge/src/features/redaction/redaction_candidate_layout.dart';
import 'package:pixelforge/src/features/redaction/redaction_pixelate_overlay.dart';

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
    this.showCandidateOutlines = false,
    this.hideMasks = false,
    required this.onSelectCandidate,
    this.onLongPressCandidate,
    this.onRemoveManualMask,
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
  final bool showCandidateOutlines;
  final bool hideMasks;
  final ValueChanged<String> onSelectCandidate;
  final ValueChanged<String>? onLongPressCandidate;
  final ValueChanged<String>? onRemoveManualMask;
  final ValueChanged<PixelRect> onAddManualRect;

  @override
  State<RedactionCanvas> createState() => _RedactionCanvasState();
}

class _RedactionCanvasState extends State<RedactionCanvas> {
  final _transformationController = TransformationController();
  final _activePointers = <int>{};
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
    if (oldWidget.mode != widget.mode &&
        widget.mode != RedactionInteractionMode.freeBox) {
      _dragStart = null;
      _dragCurrent = null;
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
    final multiTouch = _activePointers.length >= 2;
    return Listener(
      onPointerDown: (event) {
        _activePointers.add(event.pointer);
        if (_activePointers.length >= 2 && _dragStart != null) {
          setState(() {
            _dragStart = null;
            _dragCurrent = null;
          });
        } else if (freeBox && _activePointers.length == 2) {
          setState(() {});
        }
      },
      onPointerUp: _handlePointerEnd,
      onPointerCancel: _handlePointerEnd,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: SizedBox(
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          child: InteractiveViewer(
            transformationController: _transformationController,
            constrained: false,
            panEnabled: !freeBox || multiTouch,
            scaleEnabled: true,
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
      ),
    );
  }

  void _handlePointerEnd(PointerEvent event) {
    final hadMulti = _activePointers.length >= 2;
    _activePointers.remove(event.pointer);
    if (hadMulti && _activePointers.length < 2 && mounted) {
      setState(() {});
    }
  }

  Widget _buildEditor(double scale, bool freeBox) {
    final displayWidth = widget.size.width * scale;
    final canDrawBox = freeBox && _activePointers.length <= 1;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) => _selectAt(details.localPosition, scale),
      onLongPressStart: widget.mode == RedactionInteractionMode.selection
          ? (details) => _longPressAt(details.localPosition, scale)
          : null,
      onPanStart: canDrawBox
          ? (details) => setState(() {
              _dragStart = details.localPosition;
              _dragCurrent = details.localPosition;
            })
          : null,
      onPanUpdate: canDrawBox
          ? (details) {
              if (_dragStart == null) return;
              setState(() {
                _dragCurrent = details.localPosition;
              });
            }
          : null,
      onPanEnd: canDrawBox ? (_) => _finishDrag(scale) : null,
      onPanCancel: canDrawBox
          ? () => setState(() {
              _dragStart = null;
              _dragCurrent = null;
            })
          : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!widget.hideMasks &&
              widget.masks.any((mask) => mask.style == MaskStyle.blur))
            RedactionBlurredImage(
              masks: widget.masks,
              scale: scale,
              child: _buildSourceImage(displayWidth),
            )
          else if (!widget.hideMasks &&
              widget.masks.any((mask) => mask.style == MaskStyle.pixelate))
            RedactionPixelatedImage(
              path: widget.path,
              imageSize: widget.size,
              masks: widget.masks,
              scale: scale,
              child: _buildSourceImage(displayWidth),
            )
          else
            _buildSourceImage(displayWidth),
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
        mode: widget.mode,
        showCandidateOutlines: widget.showCandidateOutlines,
        hideMasks: widget.hideMasks,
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
    // Allow tapping an existing manual mask to remove it directly.
    if (widget.onRemoveManualMask != null) {
      final manualHits =
          widget.masks
              .where(
                (mask) =>
                    mask.source == MaskSource.manual &&
                    mask.rect.contains(x, y),
              )
              .toList()
            ..sort((a, b) => _area(a.rect).compareTo(_area(b.rect)));
      if (manualHits.isNotEmpty) {
        widget.onRemoveManualMask!(manualHits.first.id);
        return;
      }
    }
    final hit = _hitCandidate(x, y);
    if (hit != null) widget.onSelectCandidate(hit.id);
  }

  void _longPressAt(Offset position, double scale) {
    final handler = widget.onLongPressCandidate;
    if (handler == null) return;
    final x = position.dx / scale;
    final y = position.dy / scale;
    final hit = _hitCandidate(x, y);
    if (hit != null) handler(hit.id);
  }

  DetectionCandidate? _hitCandidate(double x, double y) {
    final visible =
        widget.candidates
            .where((candidate) => candidate.rect.contains(x, y))
            .toList()
          ..sort(_compareTapPriority);
    return visible.isEmpty ? null : visible.first;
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
    required this.mode,
    required this.showCandidateOutlines,
    required this.hideMasks,
    required this.draft,
    required this.draftColor,
    required this.candidateColor,
  });

  final double scale;
  final List<DetectionCandidate> candidates;
  final List<MaskRegion> masks;
  final Map<String, int> adaptiveColors;
  final RedactionInteractionMode mode;
  final bool showCandidateOutlines;
  final bool hideMasks;
  final PixelRect? draft;
  final Color draftColor;
  final Color candidateColor;

  @override
  void paint(Canvas canvas, Size displaySize) {
    if (!hideMasks) _drawMasks(canvas);
    if (!hideMasks &&
        mode == RedactionInteractionMode.selection &&
        showCandidateOutlines) {
      _drawCandidates(canvas);
    }
    if (mode == RedactionInteractionMode.freeBox && draft != null) {
      _drawRect(
        canvas,
        draft!,
        Paint()
          ..style = PaintingStyle.fill
          ..color = draftColor.withValues(alpha: 0.14),
      );
      _drawRect(
        canvas,
        draft!,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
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
      ..strokeWidth = 1.5
      ..color = candidateColor.withValues(alpha: 0.85);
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
      oldDelegate.showCandidateOutlines != showCandidateOutlines ||
      oldDelegate.hideMasks != hideMasks ||
      oldDelegate.candidates != candidates ||
      oldDelegate.masks != masks ||
      oldDelegate.adaptiveColors != adaptiveColors ||
      oldDelegate.draft != draft ||
      oldDelegate.draftColor != draftColor ||
      oldDelegate.candidateColor != candidateColor;
}
