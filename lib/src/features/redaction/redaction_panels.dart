/// Unified bottom workspace for redaction editing.
library;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/redaction_controller.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/features/redaction/redaction_style_controls.dart';

class RedactionWorkspacePanel extends StatelessWidget {
  const RedactionWorkspacePanel({
    super.key,
    required this.session,
    required this.mode,
    required this.showCandidateOutlines,
    required this.styleExpanded,
    required this.enabled,
    required this.onOpenList,
    required this.onModeChanged,
    required this.onToggleOutlines,
    required this.onToggleStyle,
  });

  final RedactionController session;
  final RedactionInteractionMode mode;
  final bool showCandidateOutlines;
  final bool styleExpanded;
  final bool enabled;
  final VoidCallback onOpenList;
  final ValueChanged<RedactionInteractionMode> onModeChanged;
  final VoidCallback onToggleOutlines;
  final VoidCallback onToggleStyle;

  @override
  Widget build(BuildContext context) {
    final freeBox = mode == RedactionInteractionMode.freeBox;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: enabled ? onOpenList : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 6,
                    ),
                    child: Text(
                      '已遮挡 ${session.masks.length} 处',
                      style: Theme.of(context).textTheme.bodyMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              _ToolButton(
                icon: Icons.checklist,
                label: '列表',
                enabled: enabled,
                onPressed: onOpenList,
              ),
              const SizedBox(width: 6),
              _ToolButton(
                icon: Icons.select_all,
                label: '识别框',
                enabled: enabled,
                selected: showCandidateOutlines && !freeBox,
                onPressed: onToggleOutlines,
              ),
              const SizedBox(width: 6),
              _ToolButton(
                icon: Icons.crop_free,
                label: '框选',
                enabled: enabled,
                selected: freeBox,
                onPressed: () => onModeChanged(
                  freeBox
                      ? RedactionInteractionMode.selection
                      : RedactionInteractionMode.freeBox,
                ),
              ),
              const SizedBox(width: 6),
              _ToolButton(
                icon: Icons.tune,
                label: '样式',
                enabled: enabled,
                selected: styleExpanded,
                onPressed: onToggleStyle,
              ),
            ],
          ),
          if (styleExpanded && enabled) ...[
            const SizedBox(height: 10),
            RedactionStyleControls(session: session),
          ],
        ],
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onPressed,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = selected
        ? scheme.primaryContainer
        : scheme.surfaceContainerHigh;
    final foreground = !enabled
        ? scheme.onSurface.withValues(alpha: 0.38)
        : selected
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onPressed : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: foreground),
              const SizedBox(height: 2),
              Text(
                label,
                style: Theme.of(
                  context,
                ).textTheme.labelSmall?.copyWith(color: foreground),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String redactionCandidateLabel(DetectionCandidate candidate) =>
    switch (candidate.kind) {
      DetectionKind.personName => '可能的姓名',
      DetectionKind.address => '可能的地址',
      DetectionKind.phone => '手机号',
      DetectionKind.email => '邮箱',
      DetectionKind.url => '网址',
      DetectionKind.ipAddress => 'IP 地址',
      DetectionKind.longNumber => '疑似编号',
      DetectionKind.licensePlate => '车牌号',
      DetectionKind.qrCode => '二维码',
      DetectionKind.barcode => '条形码',
      DetectionKind.face => '人脸',
      DetectionKind.textLine =>
        candidate.text == null ? '文字' : '文字：${candidate.text}',
    };

String redactionKindGroupLabel(DetectionKind kind) => switch (kind) {
  DetectionKind.face => '人脸',
  DetectionKind.qrCode => '二维码',
  DetectionKind.barcode => '条形码',
  DetectionKind.phone => '手机号',
  DetectionKind.email => '邮箱',
  DetectionKind.url => '网址',
  DetectionKind.ipAddress => 'IP 地址',
  DetectionKind.longNumber => '疑似编号',
  DetectionKind.licensePlate => '车牌号',
  DetectionKind.personName => '可能的姓名',
  DetectionKind.address => '可能的地址',
  DetectionKind.textLine => '已选文字',
};
