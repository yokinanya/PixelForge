/// 图案水印页面：纯导入 PNG 印章预设 + 纯文本水印，支持轻遮主体定位与多图批量处理。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pixelforge/src/application/pattern_watermark_controller.dart';
import 'package:pixelforge/src/application/pattern_watermark_models.dart';
import 'package:pixelforge/src/application/pattern_watermark_provider.dart';
import 'package:pixelforge/src/application/pattern_watermark_stamp.dart';
import 'package:pixelforge/src/domain/models.dart';
import 'package:pixelforge/src/features/common/static_image_file.dart';
import 'package:pixelforge/src/features/export/image_export_sheet.dart';
import 'package:pixelforge/src/infrastructure/storage/public_media_store.dart';
import 'package:pixelforge/src/infrastructure/storage/share_store.dart';

enum _PanelTab { content, placement, style }

class PatternWatermarkPage extends ConsumerStatefulWidget {
  const PatternWatermarkPage({super.key});

  @override
  ConsumerState<PatternWatermarkPage> createState() =>
      _PatternWatermarkPageState();
}

class _PatternWatermarkPageState extends ConsumerState<PatternWatermarkPage> {
  var _delivering = false;
  _PanelTab? _expandedTab;
  ui.Image? _loadedStampImage;
  String? _loadedStampPath;

  @override
  void dispose() {
    _loadedStampImage?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(patternWatermarkProvider);
    final customStamp = session.customStamp;
    _syncStampImage(customStamp?.path);
    final activeJob = session.activeJob;
    final busy = session.busy || session.exporting || _delivering;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) unawaited(session.clearSession());
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            session.jobs.length > 1
                ? '图案水印 (${session.activeIndex + 1}/${session.jobs.length})'
                : '图案水印',
          ),
          actions: activeJob == null
              ? null
              : [
                  if (activeJob.override != null)
                    IconButton(
                      tooltip: '恢复自动位置',
                      icon: const Icon(Icons.my_location_outlined),
                      onPressed: busy ? null : session.resetActiveOverride,
                    ),
                  IconButton(
                    tooltip: '添加图片',
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    onPressed: busy
                        ? null
                        : () => _pickImages(session, append: true),
                  ),
                  IconButton(
                    tooltip: session.jobs.length > 1 ? '批量保存' : '导出',
                    icon: busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.ios_share_outlined),
                    onPressed: busy || !session.canExport
                        ? null
                        : () => _handleExport(session),
                  ),
                ],
        ),
        body: activeJob == null
            ? _EmptyPatternState(
                error: session.error,
                busy: session.busy,
                onPick: () => _pickImages(session),
              )
            : _buildWorkspace(context, session, activeJob, busy),
      ),
    );
  }

  Widget _buildWorkspace(
    BuildContext context,
    PatternWatermarkController session,
    PatternWatermarkJob activeJob,
    bool busy,
  ) {
    return Column(
      children: [
        if (session.error != null)
          MaterialBanner(
            content: Text(session.error!),
            actions: [
              TextButton(
                onPressed: () => session.selectJob(session.activeIndex),
                child: const Text('知道了'),
              ),
            ],
          ),
        Expanded(
          child: _PatternPreviewCanvas(
            job: activeJob,
            settings: session.settings,
            customStampImage: _loadedStampImage,
            customStampAspectRatio: session.customStamp?.aspectRatio ?? 1.0,
            enabled: !busy,
            onDragPosition: session.updateActivePosition,
            onDragEnd: () => unawaited(session.refreshActiveAutoColor()),
          ),
        ),
        if (session.busy || session.exporting)
          const LinearProgressIndicator(minHeight: 2),
        if (session.jobs.length > 1)
          _ThumbnailStrip(
            jobs: session.jobs,
            activeIndex: session.activeIndex,
            enabled: !busy,
            onSelect: session.selectJob,
            onRemove: (index) => unawaited(session.removeJob(index)),
          ),
        _CollapsibleBottomWorkspace(
          session: session,
          expandedTab: _expandedTab,
          enabled: !busy,
          onToggleTab: (tab) => setState(
            () => _expandedTab = _expandedTab == tab ? null : tab,
          ),
          onPickCustomStamp: () => _pickCustomStamp(session),
          onEditText: () => _editWatermarkText(session),
        ),
      ],
    );
  }

  void _syncStampImage(String? path) {
    if (path == _loadedStampPath) return;
    _loadedStampPath = path;
    _loadedStampImage?.dispose();
    _loadedStampImage = null;
    if (path == null) return;
    unawaited(_decodeStampPreview(path));
  }

  Future<void> _decodeStampPreview(String path) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          final codec = await descriptor.instantiateCodec();
          try {
            final image = (await codec.getNextFrame()).image;
            if (!mounted || _loadedStampPath != path) {
              image.dispose();
              return;
            }
            setState(() {
              _loadedStampImage?.dispose();
              _loadedStampImage = image;
            });
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
    } catch (_) {
      // Errors are surfaced during import/export.
    }
  }

  Future<void> _pickImages(
    PatternWatermarkController session, {
    bool append = false,
  }) async {
    final picked = await ImagePicker().pickMultiImage(imageQuality: null);
    if (picked.isEmpty || !mounted) return;
    await session.importImages(
      picked.map((file) => file.path).toList(),
      append: append,
    );
    if (mounted && !session.canExport) {
      setState(() => _expandedTab = _PanelTab.content);
    }
  }

  Future<void> _pickCustomStamp(PatternWatermarkController session) async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: null,
    );
    if (picked == null || !mounted) return;
    await session.importCustomPngStamp(picked.path);
  }

  Future<void> _editWatermarkText(PatternWatermarkController session) async {
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          _PatternWatermarkTextSheet(initialText: session.settings.text),
    );
    if (result != null && mounted) {
      session.setMarkerKind(PatternMarkerKind.text);
      session.setText(result);
    }
  }

  Future<void> _handleExport(PatternWatermarkController session) async {
    if (session.jobs.length == 1) {
      await _exportSingle(session, session.jobs.single);
    } else {
      await _exportBatch(session);
    }
  }

  Future<void> _exportSingle(
    PatternWatermarkController session,
    PatternWatermarkJob job,
  ) async {
    final result = await showModalBottomSheet<ImageExportResult>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ImageExportSheet(
        title: '导出图案水印',
        fileNamePrefix: '${job.name}_stamp',
        exportPath: session.exportPath,
      ),
    );
    if (result == null || !mounted) return;
    setState(() => _delivering = true);
    try {
      final ok = await session.exportJob(job, result.path);
      if (!mounted) return;
      if (!ok) {
        _showMessage(session.error ?? '导出失败');
        return;
      }
      if (result.action == ImageExportAction.share) {
        await ShareStore.shareImage(
          sourcePath: result.path,
          displayName: result.fileName,
          mimeType: result.mimeType,
        );
      } else {
        final savedPath = await PublicMediaStore.saveImage(
          sourcePath: result.path,
          displayName: result.fileName,
          mimeType: result.mimeType,
          location: result.location,
        );
        _showMessage('已保存到 $savedPath');
      }
    } catch (error) {
      _showMessage('保存或分享失败：$error');
    } finally {
      await session.store.deleteFile(result.path);
      if (mounted) setState(() => _delivering = false);
    }
  }

  Future<void> _exportBatch(PatternWatermarkController session) async {
    final confirmed = await showModalBottomSheet<ExportLocation>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '批量保存 ${session.jobs.length} 张图片',
                style: Theme.of(sheetContext).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('保存到相册（Pictures）'),
                onTap: () => Navigator.pop(sheetContext, ExportLocation.pictures),
              ),
              ListTile(
                leading: const Icon(Icons.download_outlined),
                title: const Text('保存到下载（Downloads）'),
                onTap: () =>
                    Navigator.pop(sheetContext, ExportLocation.downloads),
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed == null || !mounted) return;
    setState(() => _delivering = true);
    var savedCount = 0;
    try {
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < session.jobs.length; i++) {
        final job = session.jobs[i];
        final fileName = '${job.name}_stamp_${timestamp}_$i.png';
        final tempPath = session.exportPath(fileName);
        try {
          final ok = await session.exportJob(job, tempPath);
          if (!ok) throw StateError(session.error ?? '导出失败');
          await PublicMediaStore.saveImage(
            sourcePath: tempPath,
            displayName: fileName,
            mimeType: 'image/png',
            location: confirmed,
          );
          savedCount++;
        } finally {
          await session.store.deleteFile(tempPath);
        }
      }
      if (mounted) _showMessage('已批量保存 $savedCount 张图片');
    } catch (error) {
      if (mounted) _showMessage('已保存 $savedCount 张，其余失败：$error');
    } finally {
      if (mounted) setState(() => _delivering = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}

class _CollapsibleBottomWorkspace extends StatelessWidget {
  const _CollapsibleBottomWorkspace({
    required this.session,
    required this.expandedTab,
    required this.enabled,
    required this.onToggleTab,
    required this.onPickCustomStamp,
    required this.onEditText,
  });

  final PatternWatermarkController session;
  final _PanelTab? expandedTab;
  final bool enabled;
  final ValueChanged<_PanelTab> onToggleTab;
  final VoidCallback onPickCustomStamp;
  final VoidCallback onEditText;

  @override
  Widget build(BuildContext context) {
    final settings = session.settings;
    final statusText = settings.markerKind == PatternMarkerKind.text
        ? (settings.text.trim().isEmpty
              ? '未填写文本'
              : '文本 · ${settings.text.trim().replaceAll('\n', ' ')}')
        : (session.customStamp == null
              ? '未导入印章'
              : '印章 · ${session.customStamp!.name}');

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: enabled ? () => onToggleTab(_PanelTab.content) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 6,
                    ),
                    child: Text(
                      statusText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ),
              ),
              _BarToolButton(
                icon: settings.markerKind == PatternMarkerKind.text
                    ? Icons.text_fields
                    : Icons.auto_awesome_outlined,
                label: '水印',
                selected: expandedTab == _PanelTab.content,
                enabled: enabled,
                onPressed: () => onToggleTab(_PanelTab.content),
              ),
              const SizedBox(width: 6),
              _BarToolButton(
                icon: Icons.place_outlined,
                label: '位置',
                selected: expandedTab == _PanelTab.placement,
                enabled: enabled,
                onPressed: () => onToggleTab(_PanelTab.placement),
              ),
              const SizedBox(width: 6),
              _BarToolButton(
                icon: Icons.tune,
                label: '样式',
                selected: expandedTab == _PanelTab.style,
                enabled: enabled,
                onPressed: () => onToggleTab(_PanelTab.style),
              ),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: expandedTab == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: switch (expandedTab!) {
                      _PanelTab.content => _buildContentDrawer(context),
                      _PanelTab.placement => _buildPlacementDrawer(context),
                      _PanelTab.style => _buildStyleDrawer(context),
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildContentDrawer(BuildContext context) {
    final settings = session.settings;
    final isText = settings.markerKind == PatternMarkerKind.text;
    final savedStamps = session.savedStamps;
    final activeStamp = session.customStamp;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final kind in PatternMarkerKind.values)
              ChoiceChip(
                label: Text(kind == PatternMarkerKind.stamp ? '图案印章' : '纯文本'),
                selected: settings.markerKind == kind,
                onSelected: enabled ? (_) => session.setMarkerKind(kind) : null,
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (!isText)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final stamp in savedStamps) ...[
                  InputChip(
                    avatar: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: SizedBox.square(
                        dimension: 20,
                        child: StaticImageFile(
                          path: stamp.path,
                          fit: BoxFit.contain,
                          cacheWidth: 64,
                        ),
                      ),
                    ),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 100),
                      child: Text(
                        stamp.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    selected: activeStamp?.id == stamp.id,
                    onSelected: enabled
                        ? (_) => session.selectStamp(stamp.id)
                        : null,
                    onDeleted: enabled
                        ? () => unawaited(session.removeSavedStamp(stamp.id))
                        : null,
                  ),
                  const SizedBox(width: 6),
                ],
                FilledButton.tonalIcon(
                  onPressed: enabled ? onPickCustomStamp : null,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                  label: Text(savedStamps.isEmpty ? '导入 PNG 印章' : '导入新印章'),
                ),
              ],
            ),
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: enabled ? onEditText : null,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: Text(
                        settings.text.trim().isEmpty
                            ? '点击输入水印文字'
                            : settings.text.trim().replaceAll('\n', ' / '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in const [
                    (0, '常规'),
                    (1, '中等'),
                    (2, '粗体'),
                  ])
                    ChoiceChip(
                      label: Text(entry.$2),
                      selected: settings.fontWeightIndex == entry.$1,
                      onSelected: enabled
                          ? (_) => session.setFontWeightIndex(entry.$1)
                          : null,
                    ),
                ],
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildPlacementDrawer(BuildContext context) {
    final settings = session.settings;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final strategy in PatternPlacementStrategy.values)
          ChoiceChip(
            label: Text(strategy.label),
            selected: settings.strategy == strategy,
            onSelected: enabled
                ? (_) => unawaited(session.setStrategy(strategy))
                : null,
          ),
      ],
    );
  }

  Widget _buildStyleDrawer(BuildContext context) {
    final settings = session.settings;
    final modes = settings.markerKind == PatternMarkerKind.text
        ? const [
            PatternColorMode.auto,
            PatternColorMode.glow,
            PatternColorMode.light,
            PatternColorMode.dark,
            PatternColorMode.difference,
          ]
        : PatternColorMode.values;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final mode in modes) ...[
                ChoiceChip(
                  label: Text(mode.label),
                  selected:
                      settings.colorMode == mode ||
                      (settings.markerKind == PatternMarkerKind.text &&
                          settings.colorMode == PatternColorMode.original &&
                          mode == PatternColorMode.auto),
                  onSelected: enabled
                      ? (_) => session.setColorMode(mode)
                      : null,
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            SizedBox(
              width: 44,
              child: Text('大小', style: Theme.of(context).textTheme.bodySmall),
            ),
            Expanded(
              child: Slider(
                value: settings.scale,
                min: minPatternScale,
                max: maxPatternScale,
                divisions: 26,
                label: '${(settings.scale * 100).round()}%',
                onChanged: enabled
                    ? (v) => session.setScale(v, persist: false)
                    : null,
                onChangeEnd: enabled ? (_) => session.commitSettings() : null,
              ),
            ),
            SizedBox(
              width: 44,
              child: Text(
                '${(settings.scale * 100).round()}%',
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
        Row(
          children: [
            SizedBox(
              width: 44,
              child: Text('透明', style: Theme.of(context).textTheme.bodySmall),
            ),
            Expanded(
              child: Slider(
                value: settings.opacity,
                min: minPatternOpacity,
                max: maxPatternOpacity,
                divisions: 24,
                label: '${(settings.opacity * 100).round()}%',
                onChanged: enabled
                    ? (v) => session.setOpacity(v, persist: false)
                    : null,
                onChangeEnd: enabled ? (_) => session.commitSettings() : null,
              ),
            ),
            SizedBox(
              width: 44,
              child: Text(
                '${(settings.opacity * 100).round()}%',
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _BarToolButton extends StatelessWidget {
  const _BarToolButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool enabled;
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

class _PatternPreviewCanvas extends StatelessWidget {
  const _PatternPreviewCanvas({
    required this.job,
    required this.settings,
    required this.customStampImage,
    required this.customStampAspectRatio,
    required this.enabled,
    required this.onDragPosition,
    required this.onDragEnd,
  });

  final PatternWatermarkJob job;
  final PatternWatermarkSettings settings;
  final ui.Image? customStampImage;
  final double customStampAspectRatio;
  final bool enabled;
  final void Function(double xRatio, double yRatio) onDragPosition;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final aspectRatio = job.size.width / job.size.height;
          var width = constraints.maxWidth;
          var height = width / aspectRatio;
          if (height > constraints.maxHeight) {
            height = constraints.maxHeight;
            width = height * aspectRatio;
          }
          return Center(
            child: SizedBox(
              width: width,
              height: height,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: enabled
                    ? (details) =>
                          _handleDrag(details.localPosition, width, height)
                    : null,
                onPanUpdate: enabled
                    ? (details) =>
                          _handleDrag(details.localPosition, width, height)
                    : null,
                onPanEnd: enabled ? (_) => onDragEnd() : null,
                child: ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      StaticImageFile(
                        path: job.path,
                        fit: BoxFit.fill,
                        cacheWidth: job.size.width.clamp(1, 1440).toInt(),
                        filterQuality: FilterQuality.medium,
                      ),
                      IgnorePointer(
                        child: CustomPaint(
                          painter: _PatternWatermarkPainter(
                            sourceSize: Size(
                              job.size.width.toDouble(),
                              job.size.height.toDouble(),
                            ),
                            settings: settings,
                            placement: job.placement,
                            positionOverride: job.override,
                            customStampImage: customStampImage,
                            customStampAspectRatio: customStampAspectRatio,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _handleDrag(Offset localPosition, double width, double height) {
    if (width <= 0 || height <= 0) return;
    onDragPosition(localPosition.dx / width, localPosition.dy / height);
  }
}

class _PatternWatermarkPainter extends CustomPainter {
  const _PatternWatermarkPainter({
    required this.sourceSize,
    required this.settings,
    required this.placement,
    required this.positionOverride,
    required this.customStampImage,
    required this.customStampAspectRatio,
  });

  final Size sourceSize;
  final PatternWatermarkSettings settings;
  final PatternPlacement placement;
  final PatternOverride? positionOverride;
  final ui.Image? customStampImage;
  final double customStampAspectRatio;

  @override
  void paint(Canvas canvas, Size size) {
    if (sourceSize.isEmpty || size.isEmpty) return;
    canvas.save();
    canvas.scale(
      size.width / sourceSize.width,
      size.height / sourceSize.height,
    );
    paintPatternWatermark(
      canvas: canvas,
      canvasSize: sourceSize,
      settings: settings,
      placement: placement,
      override: positionOverride,
      customStampImage: customStampImage,
      customStampAspectRatio: customStampAspectRatio,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PatternWatermarkPainter oldDelegate) =>
      oldDelegate.sourceSize != sourceSize ||
      oldDelegate.settings != settings ||
      oldDelegate.placement != placement ||
      oldDelegate.positionOverride != positionOverride ||
      oldDelegate.customStampImage != customStampImage ||
      oldDelegate.customStampAspectRatio != customStampAspectRatio;
}

class _ThumbnailStrip extends StatelessWidget {
  const _ThumbnailStrip({
    required this.jobs,
    required this.activeIndex,
    required this.enabled,
    required this.onSelect,
    required this.onRemove,
  });

  final List<PatternWatermarkJob> jobs;
  final int activeIndex;
  final bool enabled;
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 64,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        itemCount: jobs.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final selected = index == activeIndex;
          return GestureDetector(
            onTap: enabled ? () => onSelect(index) : null,
            child: Stack(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: selected ? scheme.primary : scheme.outlineVariant,
                      width: selected ? 2.5 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: StaticImageFile(
                    path: jobs[index].path,
                    fit: BoxFit.cover,
                    cacheWidth: 160,
                  ),
                ),
                Positioned(
                  top: 0,
                  right: 0,
                  child: GestureDetector(
                    onTap: enabled ? () => onRemove(index) : null,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: scheme.surface.withValues(alpha: 0.85),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close, size: 12),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PatternWatermarkTextSheet extends StatefulWidget {
  const _PatternWatermarkTextSheet({required this.initialText});

  final String initialText;

  @override
  State<_PatternWatermarkTextSheet> createState() =>
      _PatternWatermarkTextSheetState();
}

class _PatternWatermarkTextSheetState
    extends State<_PatternWatermarkTextSheet> {
  static const _presets = <String>[
    'SAMPLE',
    '仅作预览',
    '無断転載・AI学習禁止',
    'DO NOT REPOST · NO AI',
  ];

  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 4, 16, bottomInset + 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('文本水印内容', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in _presets)
                ActionChip(
                  label: Text(preset),
                  onPressed: () {
                    _controller.text = preset;
                    _controller.selection = TextSelection.collapsed(
                      offset: preset.length,
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: '输入水印文字（支持换行）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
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
                  onPressed: () => Navigator.pop(context, _controller.text),
                  child: const Text('应用'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyPatternState extends StatelessWidget {
  const _EmptyPatternState({
    required this.error,
    required this.busy,
    required this.onPick,
  });

  final String? error;
  final bool busy;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_awesome_outlined,
              size: 72,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text('选择要加图案水印的图片', style: theme.textTheme.titleMedium),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(
                error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: busy ? null : onPick,
              icon: const Icon(Icons.photo_library_outlined),
              label: const Text('选择图片（可多选）'),
            ),
          ],
        ),
      ),
    );
  }
}
