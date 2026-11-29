import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../api/sd_client.dart';
import '../../core/image_signature.dart';
import '../../models/img2img.dart';
import '../../state/app_state.dart';
import '../../state/cell_model.dart';
import '../../state/project_session.dart';
import '../theme.dart';

/// Files dropped onto the window, sorted by what Multiplex can do with them.
class DroppedFiles {
  DroppedFiles(Iterable<String> paths) {
    for (final path in paths) {
      final extension = p.extension(path).toLowerCase();
      if (extension == '.json') {
        projects.add(path);
      } else if (ImageSignature.supportedExtensions.contains(extension)) {
        images.add(path);
      } else {
        other.add(path);
      }
    }
  }

  final List<String> images = [];
  final List<String> projects = [];
  final List<String> other = [];
}

/// Accepts files dragged onto the window (desktops) and hands images to the innermost
/// [FileDropZone] under the pointer. Project files (.json) are imported wherever they are dropped.
///
/// One target for the whole window, found by hit testing, means pages and dialogs on top block the
/// zones below them, and nested zones need no coordination.
class FileDropHost extends StatefulWidget {
  const FileDropHost({super.key, required this.child});

  final Widget child;

  /// Desktops only. On Android the plugin also receives drags of selected text inside the app and
  /// never reports their end, which left the drop hint on screen, and dropped files arrive as
  /// content:// URIs that can't be read as files.
  static bool get supported => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  State<FileDropHost> createState() => _FileDropHostState();
}

class _FileDropHostState extends State<FileDropHost> {
  final _controller = _FileDropController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  _FileDropZoneState? _zoneAt(Offset globalPosition) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, globalPosition, View.of(context).viewId);
    // The path starts with the deepest hit, so the innermost zone wins.
    for (final entry in result.path) {
      final target = entry.target;
      if (target is _RenderDropZone && target.zone.mounted) {
        return target.zone;
      }
    }

    return null;
  }

  void _update(Offset globalPosition) => _controller.update(dragging: true, active: _zoneAt(globalPosition));

  Future<void> _drop(DropDoneDetails details) async {
    final zone = _zoneAt(details.globalPosition);
    _controller.update(dragging: false, active: null);
    // The sandboxed macOS app reads files from outside its container through security-scoped
    // bookmarks that come with the drop.
    final bookmarks = Platform.isMacOS
        ? details.files
              .map((file) => file.extraAppleBookmark)
              .whereType<Uint8List>()
              .where((b) => b.isNotEmpty)
              .toList()
        : const <Uint8List>[];
    for (final bookmark in bookmarks) {
      await _scoped(() => DesktopDrop.instance.startAccessingSecurityScopedResource(bookmark: bookmark));
    }

    try {
      await _handle(zone, DroppedFiles(details.files.map((file) => file.path).where((path) => path.isNotEmpty)));
    } finally {
      for (final bookmark in bookmarks) {
        await _scoped(() => DesktopDrop.instance.stopAccessingSecurityScopedResource(bookmark: bookmark));
      }
    }
  }

  static Future<void> _scoped(Future<bool> Function() call) async {
    try {
      await call();
    } catch (error) {
      debugPrint('Security-scoped access for a dropped file failed: $error');
    }
  }

  Future<void> _handle(_FileDropZoneState? zone, DroppedFiles files) async {
    final app = context.read<AppState>();
    if (files.other.isNotEmpty) {
      app.messenger.warning(
        'Skipped ${files.other.map(p.basename).join(', ')}: only images and Multiplex project files can be dropped.',
      );
    }

    for (final path in files.projects) {
      try {
        await app.importProjects(await File(path).readAsString());
      } catch (error) {
        app.messenger.error('Could not import ${p.basename(path)}: ${SdClient.describeError(error)}');
      }
    }

    if (files.images.isEmpty || !mounted) {
      return;
    }

    if (zone != null && zone.mounted) {
      await zone.widget.onImages(files.images);
    } else {
      app.messenger.info('Close this page first, then drop images on a cell or the cell list.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = _FileDropScope(
      controller: _controller,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          IgnorePointer(
            child: ListenableBuilder(
              listenable: _controller,
              builder: (context, _) => _DropHint(controller: _controller),
            ),
          ),
        ],
      ),
    );
    if (!FileDropHost.supported) {
      return content;
    }

    return DropTarget(
      onDragEntered: (details) => _update(details.globalPosition),
      onDragUpdated: (details) => _update(details.globalPosition),
      onDragExited: (_) => _controller.update(dragging: false, active: null),
      onDragDone: (details) => unawaited(_drop(details)),
      child: content,
    );
  }
}

class _FileDropController extends ChangeNotifier {
  bool dragging = false;
  _FileDropZoneState? active;
  Timer? _stale;

  /// Drags report their position continuously; when nothing arrives for this long the drag ended
  /// without the platform telling us (for example when it was cancelled), so the hint is hidden.
  static const staleAfter = Duration(seconds: 3);

  void update({required bool dragging, required _FileDropZoneState? active}) {
    _stale?.cancel();
    _stale = dragging ? Timer(staleAfter, () => update(dragging: false, active: null)) : null;
    if (this.dragging == dragging && identical(this.active, active)) {
      return;
    }

    this.dragging = dragging;
    this.active = active;
    notifyListeners();
  }

  @override
  void dispose() {
    _stale?.cancel();
    super.dispose();
  }
}

class _FileDropScope extends InheritedNotifier<_FileDropController> {
  const _FileDropScope({required _FileDropController controller, required super.child}) : super(notifier: controller);

  static _FileDropController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FileDropScope>()?.notifier;
}

/// The bar at the bottom of the window that says what a drop would do.
class _DropHint extends StatelessWidget {
  const _DropHint({required this.controller});

  final _FileDropController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final active = controller.active;
    final text = active != null && active.mounted
        ? active.widget.label
        : 'Images go on a cell, the cell list or a source image · project files (.json) are imported';
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 150),
      opacity: controller.dragging ? 1 : 0,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Material(
            color: colors.inverseSurface,
            elevation: 6,
            borderRadius: BorderRadius.circular(28),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.file_download_outlined, color: colors.onInverseSurface),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodyMedium?.copyWith(color: colors.onInverseSurface),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A part of the window that takes dropped images. While files are dragged over it, it is
/// outlined and the window's hint shows [label].
class FileDropZone extends StatefulWidget {
  const FileDropZone({
    super.key,
    required this.label,
    required this.onImages,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
  });

  final String label;
  final Future<void> Function(List<String> images) onImages;
  final Widget child;
  final BorderRadius borderRadius;

  @override
  State<FileDropZone> createState() => _FileDropZoneState();
}

class _FileDropZoneState extends State<FileDropZone> {
  @override
  Widget build(BuildContext context) {
    final controller = _FileDropScope.maybeOf(context);
    final active = controller != null && identical(controller.active, this);
    final colors = context.colors;
    return _DropZoneRegion(
      zone: this,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (active)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.12),
                    borderRadius: widget.borderRadius,
                    border: Border.all(color: colors.primary, width: 2.5),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DropZoneRegion extends SingleChildRenderObjectWidget {
  const _DropZoneRegion({required this.zone, required super.child});

  final _FileDropZoneState zone;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderDropZone(zone);

  @override
  void updateRenderObject(BuildContext context, _RenderDropZone renderObject) => renderObject.zone = zone;
}

class _RenderDropZone extends RenderProxyBoxWithHitTestBehavior {
  _RenderDropZone(this.zone) : super(behavior: HitTestBehavior.translucent);

  _FileDropZoneState zone;
}

/// Drops on a cell set its source image.
class CellDropZone extends StatelessWidget {
  const CellDropZone({
    super.key,
    required this.session,
    required this.cell,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
  });

  final ProjectSession session;
  final CellModel cell;
  final Widget child;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) => FileDropZone(
    label: 'Use as the source image of ${cell.displayName}',
    borderRadius: borderRadius,
    onImages: (images) => ImageDrops.setCellSource(context, session, cell, images),
    child: child,
  );
}

/// Drops on the project view add a cell for each image to the selected project.
class ProjectDropZone extends StatelessWidget {
  const ProjectDropZone({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final name = context.select<AppState, String?>((app) => app.selected?.name);
    return FileDropZone(
      label: name == null ? 'Create or open a project first' : 'Add a cell for each image to $name',
      borderRadius: BorderRadius.zero,
      onImages: (images) async {
        final app = context.read<AppState>();
        final session = app.selected;
        if (session == null) {
          app.messenger.warning('Create or open a project first.');
          return;
        }

        await ImageDrops.addCells(context, session, images);
      },
      child: child,
    );
  }
}

/// Shared drop handling for projects.
abstract final class ImageDrops {
  /// Turns image to image on for [session] when it is off, and says so.
  static void _ensureImg2Img(AppState app, ProjectSession session) {
    if (!session.isImg2Img) {
      session.setGenerationType(GenerationType.img2img);
      app.messenger.info('Image to image is now on for ${session.name}.');
    }
  }

  /// Uses the first of [images] as the source image of [cell].
  static Future<void> setCellSource(
    BuildContext context,
    ProjectSession session,
    CellModel cell,
    List<String> images,
  ) async {
    final app = context.read<AppState>();
    try {
      await session.setCellSourceImage(cell, images.first);
      _ensureImg2Img(app, session);
      app.messenger.success(
        images.length == 1
            ? '${p.basename(images.first)} is now the source image of ${cell.displayName}.'
            : 'Used ${p.basename(images.first)} as the source image of ${cell.displayName}; '
                  'drop several images on the cell list to add a cell for each.',
      );
    } on FormatException catch (error) {
      app.messenger.error('${p.basename(images.first)}: ${error.message}');
    } catch (error) {
      app.messenger.error('Could not use ${p.basename(images.first)}: ${SdClient.describeError(error)}');
    }
  }

  /// Uses the first of [images] as the project's source image.
  static Future<void> setProjectSource(BuildContext context, ProjectSession session, List<String> images) async {
    final app = context.read<AppState>();
    try {
      await session.setProjectSourceImage(images.first);
      _ensureImg2Img(app, session);
      app.messenger.success('${p.basename(images.first)} is now the project source image.');
    } on FormatException catch (error) {
      app.messenger.error('${p.basename(images.first)}: ${error.message}');
    } catch (error) {
      app.messenger.error('Could not use ${p.basename(images.first)}: ${SdClient.describeError(error)}');
    }
  }

  /// Adds a cell for each image, named after the file and using it as its source image.
  static Future<void> addCells(BuildContext context, ProjectSession session, List<String> images) async {
    final app = context.read<AppState>();
    var added = 0;
    final skipped = <String>[];
    for (final path in images) {
      final String stored;
      try {
        stored = await session.importSourceImage(path);
      } on FormatException {
        skipped.add(p.basename(path));
        continue;
      } on FileSystemException {
        skipped.add(p.basename(path));
        continue;
      }

      final cell = session.addCell()..name = p.basenameWithoutExtension(path);
      await session.setCellSourceImage(cell, stored);
      added++;
    }

    if (added > 0) {
      _ensureImg2Img(app, session);
      app.messenger.success('Added ${added == 1 ? 'a cell' : '$added cells'} from the dropped images.');
    }

    if (skipped.isNotEmpty) {
      app.messenger.warning('Skipped ${skipped.join(', ')}: not a PNG, JPEG, WebP or BMP image.');
    }
  }
}
