import 'package:flutter/material.dart';

class AdaptivePreviewStatus extends StatelessWidget {
  const AdaptivePreviewStatus({
    super.key,
    required this.processing,
    required this.error,
  });

  final bool processing;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final failed = error != null;
    final message = failed
        ? '自适应遮罩预览不可用'
        : processing
        ? '正在计算自适应遮罩预览…'
        : '自适应遮罩颜色不可用';
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (processing)
              const CircularProgressIndicator()
            else
              Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
              ),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}
