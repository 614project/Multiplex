import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../api/sd_client.dart';
import '../../services/source_images.dart';
import '../../state/app_state.dart';
import '../../state/cell_model.dart';
import '../../state/project_session.dart';
import '../inpaint/mask_editor_page.dart';
import '../platform_actions.dart';
import '../theme.dart';
import 'cell_image.dart';
import 'file_drop.dart';

/// Lets the user pick an image and stores it as a source image of [session]. Returns the stored
/// copy's path, or null when the picker was cancelled or the file is not a supported image.
Future<String?> pickSourceImage(BuildContext context, ProjectSession session) async {
  final messenger = context.read<AppState>().messenger;
  try {
    final bytes = await PlatformActions.pickImage();
    return bytes == null ? null : await session.storeSourceImage(bytes);
  } on FormatException catch (error) {
    messenger.error(error.message);
  } catch (error) {
    messenger.error('Could not use that image: ${SdClient.describeError(error)}');
  }

  return null;
}

Future<void> chooseProjectSourceImage(BuildContext context, ProjectSession session) async {
  final path = await pickSourceImage(context, session);
  if (path != null) {
    await session.setProjectSourceImage(path);
  }
}

Future<void> chooseCellSourceImage(BuildContext context, ProjectSession session, CellModel cell) async {
  final path = await pickSourceImage(context, session);
  if (path != null) {
    await session.setCellSourceImage(cell, path);
  }
}

/// Opens the mask editor for the project's source image and stores the result.
Future<void> editProjectMask(BuildContext context, ProjectSession session) async {
  final source = session.projectSourceImagePath;
  if (source == null) {
    return;
  }

  final messenger = context.read<AppState>().messenger;
  final MaskEditResult? result;
  try {
    result = await openMaskEditor(
      context,
      sourcePath: source,
      maskPath: session.projectMaskImagePath,
      subtitle: 'Project source image',
    );
  } catch (error) {
    messenger.error('Could not open the mask editor: ${SdClient.describeError(error)}');
    return;
  }

  if (result == null) {
    return;
  }

  try {
    await session.setProjectMask(result.png);
  } catch (error) {
    messenger.error('Could not save the mask: ${SdClient.describeError(error)}');
  }
}

/// Opens the mask editor for the image [cell] is generated from. A cell that uses the project's
/// image gets it as its own, so the mask only applies to this cell.
Future<void> editCellMask(BuildContext context, ProjectSession session, CellModel cell) async {
  final source = session.sourceImageFor(cell);
  if (source == null) {
    return;
  }

  final messenger = context.read<AppState>().messenger;
  final MaskEditResult? result;
  try {
    result = await openMaskEditor(
      context,
      sourcePath: source,
      maskPath: session.maskImageFor(cell),
      subtitle: cell.sourceImagePath == null ? '${cell.displayName} · from the project image' : cell.displayName,
    );
  } catch (error) {
    messenger.error('Could not open the mask editor: ${SdClient.describeError(error)}');
    return;
  }

  if (result == null) {
    return;
  }

  try {
    if (result.png == null && cell.sourceImagePath == null) {
      // Nothing was painted on the project's image: the cell keeps using it unmasked.
      return;
    }

    await session.setCellMask(cell, result.png);
  } catch (error) {
    messenger.error('Could not save the mask: ${SdClient.describeError(error)}');
  }
}

/// "1024 × 768 · PNG" for a source image file.
class SourceImageInfoText extends StatefulWidget {
  const SourceImageInfoText({super.key, required this.path, this.style});

  final String path;
  final TextStyle? style;

  @override
  State<SourceImageInfoText> createState() => _SourceImageInfoTextState();
}

class _SourceImageInfoTextState extends State<SourceImageInfoText> {
  late Future<SourceImageInfo?> _info = SourceImages.readInfoFromFile(widget.path);

  @override
  void didUpdateWidget(SourceImageInfoText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _info = SourceImages.readInfoFromFile(widget.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<SourceImageInfo?>(
      future: _info,
      builder: (context, snapshot) {
        final info = snapshot.data;
        final text = snapshot.connectionState != ConnectionState.done
            ? ' '
            : info == null
            ? 'The image file is missing'
            : '${info.sizeText} · ${info.extension.substring(1).toUpperCase()}';
        return Text(
          text,
          style: widget.style ?? context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
        );
      },
    );
  }
}

/// A source image thumbnail. [inherited] dims it, for cells that use the project's image;
/// without a [path] it shows an "add image" placeholder.
class SourceThumbnail extends StatelessWidget {
  const SourceThumbnail({
    super.key,
    required this.path,
    required this.size,
    this.inherited = false,
    this.masked = false,
    this.radius = 12,
  });

  final String? path;
  final double size;
  final bool inherited;

  /// The image has an inpainting mask; shows a brush badge.
  final bool masked;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final path = this.path;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: path == null
            ? DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  border: Border.all(color: colors.outlineVariant),
                  borderRadius: BorderRadius.circular(radius),
                ),
                child: Icon(Icons.add_photo_alternate_outlined, size: size * 0.45, color: colors.onSurfaceVariant),
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  Opacity(
                    opacity: inherited ? 0.55 : 1,
                    child: FileThumbnail(path: path, decodeWidth: size),
                  ),
                  if (masked)
                    Align(
                      alignment: Alignment.bottomRight,
                      child: Container(
                        margin: EdgeInsets.all(size >= 48 ? 4 : 1),
                        padding: EdgeInsets.all(size >= 48 ? 3 : 1.5),
                        decoration: BoxDecoration(color: colors.tertiary, shape: BoxShape.circle),
                        child: Icon(Icons.brush, size: size >= 48 ? 14 : 9, color: colors.onTertiary),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

/// Thumbnail, size and choose/clear buttons for a source image.
class SourceImagePanel extends StatelessWidget {
  const SourceImagePanel({
    super.key,
    required this.path,
    required this.title,
    required this.onChoose,
    this.onClear,
    this.clearLabel = 'Remove',
    this.inherited = false,
    this.emptyText = 'No source image yet',
    this.enabled = true,
    this.thumbnailSize = 88,
    this.masked = false,
    this.onEditMask,
    this.onRemoveMask,
    this.onDropImages,
    this.dropLabel = 'Use as the source image',
  });

  final String? path;
  final String title;
  final VoidCallback onChoose;
  final VoidCallback? onClear;
  final String clearLabel;

  /// The image has an inpainting mask.
  final bool masked;

  /// Paints the inpainting mask; null hides the mask buttons.
  final VoidCallback? onEditMask;
  final VoidCallback? onRemoveMask;

  /// Takes images dropped onto the panel; null ignores drops.
  final Future<void> Function(List<String> images)? onDropImages;
  final String dropLabel;

  /// The image shown is not this item's own (a cell showing the project's image).
  final bool inherited;
  final String emptyText;
  final bool enabled;
  final double thumbnailSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final path = this.path;
    final panel = Row(
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: enabled ? onChoose : null,
          child: SourceThumbnail(path: path, size: thumbnailSize, inherited: inherited, masked: masked),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: context.text.labelLarge),
              const SizedBox(height: 2),
              if (path == null)
                Text(emptyText, style: context.text.bodySmall?.copyWith(color: colors.error))
              else if (masked)
                Row(
                  children: [
                    Flexible(child: SourceImageInfoText(path: path)),
                    Text(' · inpainting', style: context.text.bodySmall?.copyWith(color: colors.tertiary)),
                  ],
                )
              else
                SourceImageInfoText(path: path),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: enabled ? onChoose : null,
                    icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                    label: Text(path == null || inherited ? 'Choose image' : 'Replace'),
                  ),
                  if (path != null && onEditMask != null)
                    OutlinedButton.icon(
                      onPressed: enabled ? onEditMask : null,
                      icon: const Icon(Icons.brush_outlined, size: 18),
                      label: Text(masked ? 'Edit mask' : 'Paint mask'),
                    ),
                  if (masked && onRemoveMask != null)
                    TextButton(onPressed: enabled ? onRemoveMask : null, child: const Text('Remove mask')),
                  if (onClear != null) TextButton(onPressed: enabled ? onClear : null, child: Text(clearLabel)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
    final onDropImages = this.onDropImages;
    if (onDropImages == null || !enabled) {
      return panel;
    }

    return FileDropZone(
      label: dropLabel,
      borderRadius: BorderRadius.circular(14),
      onImages: onDropImages,
      child: panel,
    );
  }
}

/// Source image editor for one cell: its own image, or the project's shown dimmed.
class CellSourcePanel extends StatelessWidget {
  const CellSourcePanel({super.key, required this.session, required this.cell, this.thumbnailSize = 88});

  final ProjectSession session;
  final CellModel cell;
  final double thumbnailSize;

  @override
  Widget build(BuildContext context) {
    final own = cell.sourceImagePath;
    final project = session.projectSourceImagePath;
    return SourceImagePanel(
      path: own ?? project,
      inherited: own == null,
      thumbnailSize: thumbnailSize,
      title: own != null
          ? 'Source image · this cell'
          : project != null
          ? 'Source image · project'
          : 'Source image',
      emptyText: 'Choose one here or in the project settings',
      onChoose: () => chooseCellSourceImage(context, session, cell),
      onClear: own == null ? null : () => session.setCellSourceImage(cell, null),
      clearLabel: project == null ? 'Remove' : 'Use project image',
      masked: session.maskImageFor(cell) != null,
      onEditMask: () => editCellMask(context, session, cell),
      onRemoveMask: cell.maskImagePath == null ? null : () => session.setCellMask(cell, null),
      dropLabel: 'Use as the source image of ${cell.displayName}',
      onDropImages: (images) => ImageDrops.setCellSource(context, session, cell, images),
    );
  }
}

enum _CellSourceAction { choose, mask, removeMask, clear }

/// Small source thumbnail for cell cards; opens a menu to change the cell's source image.
class CellSourceButton extends StatelessWidget {
  const CellSourceButton({super.key, required this.session, required this.cell, this.size = 32});

  final ProjectSession session;
  final CellModel cell;
  final double size;

  @override
  Widget build(BuildContext context) {
    final own = cell.sourceImagePath;
    final effective = own ?? session.projectSourceImagePath;
    final masked = session.maskImageFor(cell) != null;
    return PopupMenuButton<_CellSourceAction>(
      tooltip: own != null
          ? 'Source image of this cell'
          : effective != null
          ? 'Uses the project source image'
          : 'No source image',
      padding: EdgeInsets.zero,
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: _CellSourceAction.choose,
          child: ListTile(leading: Icon(Icons.add_photo_alternate_outlined), title: Text('Choose source image…')),
        ),
        if (effective != null)
          PopupMenuItem(
            value: _CellSourceAction.mask,
            child: ListTile(
              leading: const Icon(Icons.brush_outlined),
              title: Text(masked ? 'Edit inpainting mask…' : 'Paint inpainting mask…'),
            ),
          ),
        if (cell.maskImagePath != null)
          const PopupMenuItem(
            value: _CellSourceAction.removeMask,
            child: ListTile(leading: Icon(Icons.format_color_reset_outlined), title: Text('Remove mask')),
          ),
        if (own != null)
          const PopupMenuItem(
            value: _CellSourceAction.clear,
            child: ListTile(leading: Icon(Icons.layers_clear_outlined), title: Text('Use project source image')),
          ),
      ],
      onSelected: (action) => switch (action) {
        _CellSourceAction.choose => chooseCellSourceImage(context, session, cell),
        _CellSourceAction.mask => editCellMask(context, session, cell),
        _CellSourceAction.removeMask => session.setCellMask(cell, null),
        _CellSourceAction.clear => session.setCellSourceImage(cell, null),
      },
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: own != null
                  ? context.colors.primary
                  : effective == null
                  ? context.colors.error
                  : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: SourceThumbnail(path: effective, size: size, inherited: own == null, masked: masked, radius: 8),
        ),
      ),
    );
  }
}
