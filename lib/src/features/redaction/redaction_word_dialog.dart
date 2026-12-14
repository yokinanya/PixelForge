/// Bottom sheet for selecting word-level masks from one OCR text line.
library;

import 'package:flutter/material.dart';
import 'package:pixelforge/src/application/redaction_models.dart';

Future<Set<String>?> showRedactionWordSelectionSheet({
  required BuildContext context,
  required List<DetectionCandidate> words,
}) => showModalBottomSheet<Set<String>>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => RedactionWordSelectionSheet(words: words),
);

Future<Set<String>?> showRedactionWordSelectionDialog({
  required BuildContext context,
  required List<DetectionCandidate> words,
}) => showRedactionWordSelectionSheet(context: context, words: words);

class RedactionWordSelectionSheet extends StatefulWidget {
  const RedactionWordSelectionSheet({super.key, required this.words});

  final List<DetectionCandidate> words;

  @override
  State<RedactionWordSelectionSheet> createState() =>
      _RedactionWordSelectionSheetState();
}

class _RedactionWordSelectionSheetState
    extends State<RedactionWordSelectionSheet> {
  late final Set<String> _selectedIds = {
    for (final word in widget.words)
      if (word.selected) word.id,
  };

  @override
  Widget build(BuildContext context) {
    final allSelected =
        widget.words.isNotEmpty && _selectedIds.length == widget.words.length;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '按词精确打码',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    if (allSelected) {
                      _selectedIds.clear();
                    } else {
                      _selectedIds.addAll(widget.words.map((word) => word.id));
                    }
                  }),
                  child: Text(allSelected ? '清空' : '全选'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final word in widget.words)
                      FilterChip(
                        label: Text(word.text ?? ''),
                        selected: _selectedIds.contains(word.id),
                        onSelected: (selected) => setState(() {
                          if (selected) {
                            _selectedIds.add(word.id);
                          } else {
                            _selectedIds.remove(word.id);
                          }
                        }),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, _selectedIds),
                    child: const Text('应用'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
