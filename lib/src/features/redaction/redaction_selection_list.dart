/// Bottom sheet showing grouped redaction candidates and manual masks.
library;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/redaction_controller.dart';
import 'package:pixelforge/src/application/redaction_models.dart';
import 'package:pixelforge/src/features/redaction/redaction_panels.dart';

class RedactionSelectionList extends StatelessWidget {
  const RedactionSelectionList({super.key, required this.session});

  final RedactionController session;

  static const _groupOrder = <DetectionKind>[
    DetectionKind.face,
    DetectionKind.qrCode,
    DetectionKind.barcode,
    DetectionKind.phone,
    DetectionKind.email,
    DetectionKind.longNumber,
    DetectionKind.licensePlate,
    DetectionKind.personName,
    DetectionKind.address,
    DetectionKind.url,
    DetectionKind.ipAddress,
    DetectionKind.textLine,
  ];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final groups = _buildGroups();
        final manualMasks = session.masks
            .where((mask) => mask.source == MaskSource.manual)
            .toList();
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.72,
            ),
            child: groups.isEmpty && manualMasks.isEmpty
                ? const SizedBox(
                    height: 140,
                    child: Center(child: Text('暂未识别或添加遮挡区域')),
                  )
                : ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 12),
                    children: [
                      for (final group in groups) _buildKindSection(context, group),
                      if (manualMasks.isNotEmpty)
                        _buildManualSection(context, manualMasks),
                    ],
                  ),
          ),
        );
      },
    );
  }

  List<({DetectionKind kind, List<DetectionCandidate> items})> _buildGroups() {
    final result = <({DetectionKind kind, List<DetectionCandidate> items})>[];
    for (final kind in _groupOrder) {
      final items = session.candidates.where((candidate) {
        if (candidate.kind != kind) return false;
        return kind == DetectionKind.textLine ? candidate.selected : true;
      }).toList();
      if (items.isNotEmpty) result.add((kind: kind, items: items));
    }
    return result;
  }

  Widget _buildKindSection(
    BuildContext context,
    ({DetectionKind kind, List<DetectionCandidate> items}) group,
  ) {
    final allSelected = group.items.every((item) => item.selected);
    final selectedCount = group.items.where((item) => item.selected).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${redactionKindGroupLabel(group.kind)}（$selectedCount/${group.items.length}）',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              TextButton(
                onPressed: session.exporting
                    ? null
                    : () => session.setKindSelected(group.kind, !allSelected),
                child: Text(allSelected ? '取消全选' : '全选'),
              ),
            ],
          ),
        ),
        for (final candidate in group.items)
          CheckboxListTile(
            dense: true,
            value: candidate.selected,
            onChanged: session.exporting
                ? null
                : (_) => session.toggleCandidate(candidate.id),
            title: Text(
              candidate.text?.trim().isNotEmpty == true
                  ? candidate.text!.trim()
                  : redactionCandidateLabel(candidate),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        const Divider(height: 1),
      ],
    );
  }

  Widget _buildManualSection(
    BuildContext context,
    List<MaskRegion> manualMasks,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            '手动框选（${manualMasks.length}）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        for (var i = 0; i < manualMasks.length; i++)
          ListTile(
            dense: true,
            leading: const Icon(Icons.crop_free, size: 20),
            title: Text('手动区域 ${i + 1}'),
            subtitle: Text(
              '${manualMasks[i].sourceRect.width.round()} × ${manualMasks[i].sourceRect.height.round()} px',
            ),
            trailing: IconButton(
              tooltip: '删除',
              icon: const Icon(Icons.delete_outline),
              onPressed: session.exporting
                  ? null
                  : () => session.removeMask(manualMasks[i].id),
            ),
          ),
      ],
    );
  }
}
