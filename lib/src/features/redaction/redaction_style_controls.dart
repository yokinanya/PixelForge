/// Controls for the visual style of all current redaction regions.
library;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/redaction_controller.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/features/redaction/redaction_color_picker.dart';

class RedactionStyleControls extends StatelessWidget {
  const RedactionStyleControls({super.key, required this.session});

  final RedactionController session;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('无痕/色块'),
              selected: session.maskStyle == MaskStyle.solid,
              onSelected: (_) => session.setMaskStyle(MaskStyle.solid),
            ),
            ChoiceChip(
              label: const Text('马赛克'),
              selected: session.maskStyle == MaskStyle.pixelate,
              onSelected: (_) => session.setMaskStyle(MaskStyle.pixelate),
            ),
            ChoiceChip(
              label: const Text('模糊'),
              selected: session.maskStyle == MaskStyle.blur,
              onSelected: (_) => session.setMaskStyle(MaskStyle.blur),
            ),
          ],
        ),
        if (session.maskStyle == MaskStyle.pixelate) ...[
          const SizedBox(height: 6),
          Text('马赛克粒度 ${session.maskPixelSize} px'),
          Slider(
            value: session.maskPixelSize.toDouble(),
            min: minMaskPixelSize.toDouble(),
            max: maxMaskPixelSize.toDouble(),
            divisions: (maxMaskPixelSize - minMaskPixelSize) ~/ 2,
            label: '${session.maskPixelSize} px',
            onChanged: (value) =>
                session.setMaskPixelSize(value.round(), commit: false),
            onChangeEnd: (_) => session.commitMaskSettings(),
          ),
        ],
        if (session.maskStyle == MaskStyle.blur) ...[
          const SizedBox(height: 6),
          Text('模糊程度 ${session.maskBlurStrength.toStringAsFixed(0)}'),
          Slider(
            value: session.maskBlurStrength,
            min: minMaskBlurStrength,
            max: maxMaskBlurStrength,
            divisions: 31,
            label: session.maskBlurStrength.toStringAsFixed(0),
            onChanged: (value) =>
                session.setMaskBlurStrength(value, commit: false),
            onChangeEnd: (_) => session.commitMaskSettings(),
          ),
        ],
        const SizedBox(height: 4),
        Text('遮罩边缘扩展 ${session.maskPadding.round()} px'),
        Slider(
          value: session.maskPadding,
          min: 0,
          max: 12,
          divisions: 6,
          label: '${session.maskPadding.round()} px',
          onChanged: (value) => session.setMaskPadding(value, commit: false),
          onChangeEnd: (_) => session.commitMaskSettings(),
        ),
        const SizedBox(height: 4),
        if (session.maskStyle == MaskStyle.solid) ...[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('无痕自适应'),
                selected: session.maskColorMode == MaskColorMode.adaptive,
                onSelected: (_) =>
                    session.setMaskColorMode(MaskColorMode.adaptive),
              ),
              for (final preset in _presetColors)
                _ColorChip(preset: preset, session: session),
              ChoiceChip(
                avatar: _ColorSwatch(color: Color(session.maskColor)),
                label: const Text('自选'),
                selected: _isCustomColor(session),
                onSelected: (_) => _showColorDialog(context, session),
              ),
            ],
          ),
        ],
      ],
    );
  }

  bool _isCustomColor(RedactionController session) =>
      session.maskColorMode == MaskColorMode.fixed &&
      !_presetColors.any((preset) => preset.color == session.maskColor);

  Future<void> _showColorDialog(
    BuildContext context,
    RedactionController session,
  ) async {
    final color = await showDialog<int>(
      context: context,
      builder: (dialogContext) => MediaQuery.removeViewInsets(
        context: dialogContext,
        removeBottom: true,
        child: RedactionColorPickerDialog(initialColor: session.maskColor),
      ),
    );
    if (color != null) session.setMaskColor(color);
  }
}

class _ColorChip extends StatelessWidget {
  const _ColorChip({required this.preset, required this.session});

  final _PresetColor preset;
  final RedactionController session;

  @override
  Widget build(BuildContext context) => ChoiceChip(
    avatar: _ColorSwatch(color: Color(preset.color)),
    label: Text(preset.label),
    selected:
        session.maskColorMode == MaskColorMode.fixed &&
        session.maskColor == preset.color,
    onSelected: (_) => session.setMaskColor(preset.color),
  );
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: 9,
    backgroundColor: color,
    child: color.computeLuminance() < 0.35
        ? const Icon(Icons.check, size: 12, color: Colors.white)
        : const Icon(Icons.check, size: 12, color: Colors.black),
  );
}

class _PresetColor {
  const _PresetColor(this.label, this.color);

  final String label;
  final int color;
}

const _presetColors = <_PresetColor>[
  _PresetColor('黑色', 0xFF000000),
  _PresetColor('白色', 0xFFFFFFFF),
];
