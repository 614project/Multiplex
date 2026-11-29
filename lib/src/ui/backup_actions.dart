import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api/sd_client.dart';
import '../core/image_timestamps.dart';
import '../services/data_backup.dart';
import '../state/app_state.dart';
import 'layout.dart';
import 'theme.dart';

enum RestoreChoice { add, replace }

/// Backing up all data to a .zip and restoring it.
abstract final class BackupActions {
  static Future<void> backUp(BuildContext context) async {
    final app = context.read<AppState>();
    final name = DataBackup.suggestedFileName(DateTime.now());
    try {
      if (PlatformInfo.isMobile) {
        // Phones save through the share sheet: Files, Drive, "Save to device" and so on.
        final path = p.join((await getTemporaryDirectory()).path, name);
        if (!context.mounted) {
          return;
        }

        final info = await _withProgress(context, 'Creating the backup…', () => app.createBackup(path));
        if (info == null || !context.mounted) {
          return;
        }

        final box = context.findRenderObject();
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(path, mimeType: 'application/zip')],
            sharePositionOrigin: box is RenderBox && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null,
          ),
        );
        return;
      }

      final folder = await FilePicker.getDirectoryPath(dialogTitle: 'Choose where to save the backup');
      if (folder == null || !context.mounted) {
        return;
      }

      final path = uniquePath(p.join(folder, name));
      final info = await _withProgress(context, 'Creating the backup…', () => app.createBackup(path));
      if (info != null) {
        app.messenger.success('Backed up ${_projects(info.projectNames.length)} to $path');
      }
    } catch (error) {
      app.messenger.error('The backup failed: ${SdClient.describeError(error)}');
    }
  }

  static Future<void> restore(BuildContext context) async {
    final file = await FilePicker.pickFile(
      dialogTitle: 'Choose a Multiplex backup',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final path = file?.path;
    if (path == null || !context.mounted) {
      return;
    }

    await restoreFrom(context, path);
  }

  /// Shows what the backup at [path] holds, asks how to restore it and does so.
  static Future<void> restoreFrom(BuildContext context, String path) async {
    final app = context.read<AppState>();
    final BackupInfo info;
    try {
      info = await DataBackup.readInfo(path);
    } on FormatException catch (error) {
      app.messenger.error(error.message);
      return;
    } catch (error) {
      app.messenger.error('Could not read the backup: ${SdClient.describeError(error)}');
      return;
    }

    if (!context.mounted) {
      return;
    }

    final choice = await showDialog<RestoreChoice>(
      context: context,
      builder: (context) => RestoreBackupDialog(info: info, currentProjects: app.projects.length),
    );
    if (choice == null || !context.mounted) {
      return;
    }

    if (choice == RestoreChoice.replace) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded),
          title: const Text('Replace everything?'),
          content: Text(
            'Your ${_projects(app.projects.length)} and the app settings are deleted and replaced by the backup. '
            'This cannot be undone.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: context.colors.error,
                foregroundColor: context.colors.onError,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) {
        return;
      }
    }

    try {
      await _withProgress(
        context,
        'Restoring the backup…',
        () => app.restoreBackup(path, replace: choice == RestoreChoice.replace),
      );
    } on StateError catch (error) {
      app.messenger.warning(error.message);
    } on FormatException catch (error) {
      app.messenger.error(error.message);
    } catch (error) {
      app.messenger.error('Restoring failed: ${SdClient.describeError(error)}');
    }
  }

  /// [path], or the same name with " (2)", " (3)"… when the file exists.
  static String uniquePath(String path) {
    if (!File(path).existsSync()) {
      return path;
    }

    final base = p.withoutExtension(path);
    final extension = p.extension(path);
    for (var index = 2; ; index++) {
      final candidate = '$base ($index)$extension';
      if (!File(candidate).existsSync()) {
        return candidate;
      }
    }
  }

  static String _projects(int count) => '$count project${count == 1 ? '' : 's'}';

  /// Runs [action] behind a modal progress dialog.
  static Future<T> _withProgress<T>(BuildContext context, String message, Future<T> Function() action) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                const SizedBox.square(dimension: 28, child: CircularProgressIndicator()),
                const SizedBox(width: 20),
                Expanded(child: Text(message)),
              ],
            ),
          ),
        ),
      ),
    );
    try {
      return await action();
    } finally {
      navigator.pop();
    }
  }
}

/// Shows what a backup holds and lets the user add its projects or replace everything with it.
class RestoreBackupDialog extends StatelessWidget {
  const RestoreBackupDialog({super.key, required this.info, required this.currentProjects});

  final BackupInfo info;
  final int currentProjects;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final names = info.projectNames.where((name) => name.trim().isNotEmpty).toList();
    final shown = names.take(6).join(', ');
    final more = names.length > 6 ? ' and ${names.length - 6} more' : '';
    final createdAt = info.createdAt;
    return AlertDialog(
      icon: const Icon(Icons.restore),
      title: const Text('Restore backup'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                if (createdAt != null) 'Made ${ImageTimestamps.format(createdAt)}',
                if (info.appVersion.isNotEmpty) 'with Multiplex ${info.appVersion}',
              ].join(' '),
              style: context.text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Text(
              '${info.projectNames.length} project${info.projectNames.length == 1 ? '' : 's'}'
              '${shown.isEmpty ? '' : ': $shown$more'}',
            ),
            const SizedBox(height: 16),
            Text('Add the projects', style: context.text.titleSmall),
            Text(
              'Adds them next to your $currentProjects current project${currentProjects == 1 ? '' : 's'}. '
              'Your settings stay as they are.',
              style: context.text.bodySmall,
            ),
            const SizedBox(height: 10),
            Text('Replace everything', style: context.text.titleSmall?.copyWith(color: colors.error)),
            Text(
              'Deletes the current projects and replaces them${info.hasPreferences ? ' and the app settings' : ''} '
              'with the backup.',
              style: context.text.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: colors.error),
          onPressed: () => Navigator.of(context).pop(RestoreChoice.replace),
          child: const Text('Replace everything'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(RestoreChoice.add),
          child: const Text('Add the projects'),
        ),
      ],
    );
  }
}
