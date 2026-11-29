import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../core/json_read.dart';
import '../core/path_safety.dart';
import 'app_paths.dart';

/// What a backup holds, from its manifest.
class BackupInfo {
  const BackupInfo({
    required this.createdAt,
    required this.appVersion,
    required this.projectNames,
    required this.hasPreferences,
  });

  final DateTime? createdAt;
  final String appVersion;
  final List<String> projectNames;
  final bool hasPreferences;

  Map<String, Object?> toJson(List<({String id, String name})> projects) => {
    'format': DataBackup.format,
    'version': DataBackup.version,
    'createdAt': createdAt?.toUtc().toIso8601String(),
    'appVersion': appVersion,
    'preferences': hasPreferences,
    'projects': [
      for (final project in projects) {'id': project.id, 'name': project.name},
    ],
  };

  static BackupInfo fromJson(Object? json) {
    final map = JsonRead.map(json);
    if (map == null || JsonRead.string(map, 'format') != DataBackup.format) {
      throw const FormatException('This is not a Multiplex backup.');
    }

    final version = JsonRead.integer(map, 'version') ?? 0;
    if (version > DataBackup.version) {
      throw const FormatException('This backup was made by a newer Multiplex. Update the app first.');
    }

    return BackupInfo(
      createdAt: JsonRead.dateTime(map, 'createdAt'),
      appVersion: JsonRead.string(map, 'appVersion') ?? '',
      hasPreferences: JsonRead.boolean(map, 'preferences') ?? false,
      projectNames: [
        for (final project in JsonRead.list(JsonRead.value(map, 'projects')) ?? const <Object?>[])
          if (JsonRead.map(project) case final project?) JsonRead.string(project, 'name') ?? '',
      ],
    );
  }
}

/// A zip of everything Multiplex stores that can't be downloaded again: app settings, every project
/// (settings, cells, generated images, source images and masks) and the custom autocomplete tags.
///
/// ```
/// multiplex-backup.json         manifest
/// preferences.json
/// custom-tags.csv
/// projects/<project-id>/...
/// ```
abstract final class DataBackup {
  static const format = 'multiplex-backup';
  static const version = 1;
  static const manifestName = 'multiplex-backup.json';
  static const preferencesName = 'preferences.json';
  static const customTagsName = 'custom-tags.csv';
  static const projectsFolder = 'projects';

  static String suggestedFileName(DateTime now) {
    String two(int value) => value.toString().padLeft(2, '0');
    return 'Multiplex-backup-${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}.zip';
  }

  /// Writes a backup of the data under [paths] to [zipPath], in a background isolate.
  static Future<BackupInfo> create(
    AppPaths paths,
    String zipPath, {
    required String appVersion,
    required List<({String id, String name})> projects,
    DateTime? now,
  }) {
    final root = paths.root;
    final createdAt = now ?? DateTime.now();
    return Isolate.run(() => _create(AppPaths(root), zipPath, appVersion, projects, createdAt));
  }

  static Future<BackupInfo> _create(
    AppPaths paths,
    String zipPath,
    String appVersion,
    List<({String id, String name})> projects,
    DateTime createdAt,
  ) async {
    await Directory(p.dirname(zipPath)).create(recursive: true);
    final partial = '$zipPath.partial';
    final preferences = File(paths.preferencesFile);
    final info = BackupInfo(
      createdAt: createdAt,
      appVersion: appVersion,
      projectNames: [for (final project in projects) project.name],
      hasPreferences: preferences.existsSync(),
    );

    final encoder = ZipFileEncoder()..create(partial);
    try {
      final manifest = utf8.encode(const JsonEncoder.withIndent('  ').convert(info.toJson(projects)));
      encoder.addArchiveFile(ArchiveFile.bytes(manifestName, manifest));
      if (info.hasPreferences) {
        await encoder.addFile(preferences, preferencesName);
      }

      final customTags = File(paths.autocompleteCustomFile);
      if (customTags.existsSync()) {
        await encoder.addFile(customTags, customTagsName);
      }

      for (final project in projects) {
        final folder = Directory(paths.projectFolder(project.id));
        if (!folder.existsSync()) {
          continue;
        }

        await for (final entity in folder.list(recursive: true, followLinks: false)) {
          if (entity is! File || entity.path.endsWith('.partial')) {
            continue;
          }

          final relative = p.posix.joinAll(p.split(p.relative(entity.path, from: paths.projectsRoot)));
          // Images are already compressed; storing them is much faster and barely larger.
          final compressed = const {'.json', '.csv', '.txt'}.contains(p.extension(entity.path).toLowerCase());
          await encoder.addFile(entity, '$projectsFolder/$relative', compressed ? 6 : 0);
        }
      }

      await encoder.close();
    } catch (_) {
      await encoder.close();
      await _deleteQuietly(partial);
      rethrow;
    }

    final target = File(zipPath);
    if (target.existsSync()) {
      await target.delete();
    }

    await File(partial).rename(zipPath);
    return info;
  }

  /// Reads the manifest of the backup at [zipPath] without extracting it.
  static Future<BackupInfo> readInfo(String zipPath) => Isolate.run(() {
    final input = InputFileStream(zipPath);
    try {
      return _manifest(ZipDecoder().decodeStream(input));
    } finally {
      input.closeSync();
    }
  });

  /// Extracts the backup at [zipPath] into [destination] and returns its manifest. Entries that
  /// would land outside [destination] are rejected.
  static Future<BackupInfo> extract(String zipPath, String destination) => Isolate.run(() async {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeStream(input);
      final info = _manifest(archive);
      for (final entry in archive) {
        if (!entry.isFile || entry.name == manifestName) {
          continue;
        }

        final name = entry.name.replaceAll('\\', '/');
        if (!PathSafety.isSafeRelativePath(name)) {
          throw FormatException('The backup contains an unsafe path: ${entry.name}');
        }

        final target = p.joinAll([destination, ...name.split('/')]);
        await Directory(p.dirname(target)).create(recursive: true);
        final output = OutputFileStream(target);
        try {
          entry.writeContent(output);
        } finally {
          await output.close();
        }
      }

      return info;
    } finally {
      input.closeSync();
    }
  });

  static BackupInfo _manifest(Archive archive) {
    final manifest = archive.findFile(manifestName);
    final bytes = manifest?.readBytes();
    if (bytes == null) {
      throw const FormatException('This is not a Multiplex backup.');
    }

    try {
      return BackupInfo.fromJson(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('The backup manifest is damaged.');
    }
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Nothing to clean up.
    }
  }
}
