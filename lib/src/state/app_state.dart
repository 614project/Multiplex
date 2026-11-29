import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../api/sd_client.dart';
import '../app_info.dart';
import '../core/ids.dart';
import '../core/path_safety.dart';
import '../models/app_preferences.dart';
import '../models/project_data.dart';
import '../models/project_settings.dart';
import '../services/app_log.dart';
import '../services/app_paths.dart';
import '../services/autocomplete_service.dart';
import '../services/comfy_metadata_cache.dart';
import '../services/data_backup.dart';
import '../services/file_io.dart';
import '../services/preferences_store.dart';
import '../services/project_store.dart';
import '../services/project_transfer.dart';
import 'app_messenger.dart';
import 'project_session.dart';

/// Root state: preferences, the project list, the selected project and shared services.
class AppState extends ChangeNotifier implements SessionEnvironment {
  AppState({required this.paths, http.Client Function()? httpClientFactory})
    : store = ProjectStore(paths),
      _preferencesStore = PreferencesStore(paths.preferencesFile),
      comfyCache = ComfyMetadataCache(paths.comfyMetadataCacheFile),
      autocomplete = AutocompleteService(paths),
      _httpClientFactory = httpClientFactory;

  @override
  final AppPaths paths;
  @override
  final ProjectStore store;
  @override
  final ComfyMetadataCache comfyCache;
  @override
  final WebUiMetadataCache webUiCache = WebUiMetadataCache();
  @override
  final AppMessenger messenger = AppMessenger();
  final AutocompleteService autocomplete;
  final PreferencesStore _preferencesStore;
  final http.Client Function()? _httpClientFactory;

  @override
  AppPreferences preferences = AppPreferences();
  final List<ProjectSession> _projects = [];
  ProjectSession? _selected;
  bool _initialized = false;
  bool _busy = false;
  Timer? _preferencesSaveTimer;

  List<ProjectSession> get projects => List.unmodifiable(_projects);
  ProjectSession? get selected => _selected;
  bool get isInitialized => _initialized;
  bool get isBusy => _busy;

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }

    await paths.ensureCreated();
    AppLog.configure(paths.logFile);
    try {
      preferences = await _preferencesStore.load();
    } catch (error, stackTrace) {
      // Broken app settings must not keep the projects from loading; defaults are used instead.
      AppLog.write('Loading app settings', error, stackTrace);
      messenger.warning('Failed to load app settings, so defaults are used: $error');
    }

    autocomplete.enabled = preferences.promptAutocompleteEnabled;
    await comfyCache.load();

    final unreadable = <String>[];
    final loaded = await store.loadAll(unreadableProjectIds: unreadable);
    for (final data in loaded) {
      _projects.add(ProjectSession(this, data));
    }

    if (unreadable.isNotEmpty) {
      messenger.warning(
        'Skipped ${unreadable.length} project(s) whose data could not be read. Details are in ${paths.logFile}.',
      );
    }

    if (_projects.isEmpty) {
      _projects.add(
        ProjectSession(this, await store.create(ProjectStore.defaultProjectName(), settings: newProjectSettings())),
      );
    }

    final last = _projects.where((project) => project.id == preferences.lastProjectId).firstOrNull;
    _initialized = true;
    select(last ?? _projects.first);

    if (preferences.promptAutocompleteEnabled) {
      unawaited(autocomplete.warmUp(onFailure: messenger.warning));
    }
  }

  @override
  SdClient createClient() => SdClient(httpClient: _httpClientFactory?.call());

  @override
  void projectChanged(ProjectSession session) => notifyListeners();

  void select(ProjectSession? session) {
    if (session == null || identical(session, _selected) || !_projects.contains(session)) {
      return;
    }

    _selected?.deactivate();
    _selected = session;
    session.activate();
    if (preferences.lastProjectId != session.id) {
      updatePreferences((prefs) => prefs.lastProjectId = session.id);
    }

    notifyListeners();
  }

  /// Applies a preference change, notifies the UI and saves shortly after.
  void updatePreferences(void Function(AppPreferences prefs) change) {
    final previousGlobalUrl = preferences.globalApiBaseUrl;
    change(preferences);
    preferences.normalize();
    autocomplete.enabled = preferences.promptAutocompleteEnabled;
    if (preferences.promptAutocompleteEnabled && !autocomplete.isReady) {
      unawaited(autocomplete.warmUp(onFailure: messenger.warning));
    }

    if (previousGlobalUrl != preferences.globalApiBaseUrl) {
      for (final project in _projects) {
        project.preferencesChanged();
      }
    }

    notifyListeners();
    _preferencesSaveTimer?.cancel();
    _preferencesSaveTimer = Timer(const Duration(milliseconds: 600), () => unawaited(_savePreferences()));
  }

  Future<void> _savePreferences() async {
    _preferencesSaveTimer?.cancel();
    try {
      await _preferencesStore.save(preferences);
    } catch (error, stackTrace) {
      AppLog.write('Saving app settings', error, stackTrace);
      messenger.error('Failed to save app settings: $error');
    }
  }

  Future<T?> _runBusy<T>(Future<T> Function() action) async {
    if (_busy) {
      return null;
    }

    _busy = true;
    notifyListeners();
    try {
      return await action();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<ProjectSession?> createProject({String? name}) => _runBusy<ProjectSession?>(() async {
    try {
      final session = ProjectSession(
        this,
        await store.create(name ?? ProjectStore.defaultProjectName(), settings: newProjectSettings()),
      );
      _projects.insert(0, session);
      select(session);
      return session;
    } catch (error, stackTrace) {
      AppLog.write('Creating project', error, stackTrace);
      messenger.error('Failed to create project: $error');
      return null;
    }
  });

  /// Settings for a new project: the project defaults from the app settings.
  ProjectSettings newProjectSettings() {
    final settings = ProjectSettings(
      width: preferences.defaultWidth,
      height: preferences.defaultHeight,
      steps: preferences.defaultSteps,
      cfgScale: preferences.defaultCfgScale,
      samplerName: preferences.defaultSamplerName,
      scheduler: preferences.defaultScheduler,
    );
    settings.normalize();
    return settings;
  }

  Future<ProjectSession?> cloneProject(ProjectSession source) => _runBusy<ProjectSession?>(() async {
    try {
      await source.saveNow();
      final session = ProjectSession(this, await store.clone(source.snapshot()));
      _projects.insert(0, session);
      select(session);
      messenger.success('Project cloned.');
      return session;
    } catch (error, stackTrace) {
      AppLog.write('Cloning project ${source.id}', error, stackTrace);
      messenger.error('Failed to clone project: $error');
      return null;
    }
  });

  Future<void> removeProject(ProjectSession session) async {
    if (session.generation.hasWork) {
      messenger.warning('Stop or clear the generation queue of "${session.name}" before removing it.');
      return;
    }

    await _runBusy(() async {
      final wasSelected = identical(session, _selected);
      try {
        await store.delete(session.id);
      } catch (error, stackTrace) {
        // The project is still on disk, so its changes must be saved again.
        store.abortRemoval(session.id);
        AppLog.write('Removing project ${session.id}', error, stackTrace);
        messenger.error('Failed to remove project: $error');
        return;
      }

      _projects.remove(session);
      if (wasSelected) {
        _selected = null;
      }

      session.dispose();
      if (_projects.isEmpty) {
        _projects.add(ProjectSession(this, await store.create(ProjectStore.defaultProjectName())));
      }

      if (wasSelected) {
        select(_projects.first);
      }

      messenger.info('Project removed.');
    });
  }

  /// Imports one or more projects from WebuiMultiflex/Multiplex JSON. Returns the number imported.
  Future<int> importProjects(String json) async {
    final result = await _runBusy(() async {
      try {
        final imported = ProjectTransfer.deserialize(json);
        final sessions = <ProjectSession>[];
        for (final project in imported) {
          final data = await store.create(project.name, settings: project.settings, cells: project.cells);
          await _writeSourceImages(data.metadata.id, project.sourceImages);
          sessions.add(ProjectSession(this, data));
        }

        _projects.insertAll(0, sessions);
        select(sessions.first);
        messenger.success(
          sessions.length == 1 ? 'Project "${sessions.first.name}" imported.' : 'Imported ${sessions.length} projects.',
        );
        return sessions.length;
      } catch (error, stackTrace) {
        AppLog.write('Importing projects', error, stackTrace);
        messenger.error('Failed to import project: ${error is FormatException ? error.message : error}');
        return 0;
      }
    });
    return result ?? 0;
  }

  Future<String> exportAllProjects() async {
    await flush();
    return ProjectTransfer.serializeProjects(
      _projects.map((project) => project.snapshot()),
      sourceImages: {for (final project in _projects) project.id: await project.readSourceImages()},
    );
  }

  Future<void> _writeSourceImages(String projectId, Map<String, Uint8List> images) async {
    final folder = paths.projectFolder(projectId);
    for (final MapEntry(:key, :value) in images.entries) {
      final target = PathSafety.tryResolveWithinRoot(folder, key);
      if (target != null) {
        await FileIo.writeBytesAtomic(target, value);
      }
    }
  }

  /// Writes pending project and preference changes (called when the app is paused or closed).
  // ---------------------------------------------------------------------------------------------
  // Backup and restore
  // ---------------------------------------------------------------------------------------------

  /// Writes a backup of the settings and every project to [zipPath].
  Future<BackupInfo?> createBackup(String zipPath) => _runBusy<BackupInfo?>(() async {
    await flush();
    return DataBackup.create(
      paths,
      zipPath,
      appVersion: appVersion,
      projects: [for (final project in _projects) (id: project.id, name: project.name)],
    );
  });

  /// Restores the backup at [zipPath]. With [replace] the app settings and all projects are
  /// replaced by the backup's; otherwise the backup's projects are added next to the current ones
  /// (as copies when a project with the same id exists). Returns the number of restored projects,
  /// or null when another operation is running. Throws [FormatException] for files that are not
  /// Multiplex backups and [StateError] while a project is generating.
  Future<int?> restoreBackup(String zipPath, {required bool replace}) async {
    if (_projects.any((project) => project.generation.hasWork)) {
      throw StateError('Stop generating in every project before restoring a backup.');
    }

    return _runBusy<int>(() async {
      await flush();
      final staging = p.join(paths.tempRoot, 'restore-${newId()}');
      try {
        final info = await DataBackup.extract(zipPath, staging);
        final restored = replace ? await _replaceWithBackup(staging, info) : await _addFromBackup(staging);
        messenger.success(
          replace
              ? 'Restored the backup: settings and ${_plural(restored, 'project')}.'
              : 'Added ${_plural(restored, 'project')} from the backup.',
        );
        return restored;
      } finally {
        try {
          await Directory(staging).delete(recursive: true);
        } on FileSystemException {
          // Already gone, or the extraction never started.
        }
      }
    });
  }

  static String _plural(int count, String noun) => '$count $noun${count == 1 ? '' : 's'}';

  Future<int> _replaceWithBackup(String staging, BackupInfo info) async {
    final previous = p.join(paths.tempRoot, 'replaced-${newId()}');
    final restoredProjects = Directory(p.join(staging, DataBackup.projectsFolder));
    for (final project in _projects) {
      project.dispose();
    }

    _projects.clear();
    _selected = null;

    final projectsRoot = Directory(paths.projectsRoot);
    await Directory(paths.tempRoot).create(recursive: true);
    if (await projectsRoot.exists()) {
      await projectsRoot.rename(previous);
    }

    try {
      if (await restoredProjects.exists()) {
        await restoredProjects.rename(paths.projectsRoot);
      } else {
        await projectsRoot.create(recursive: true);
      }
    } catch (_) {
      // Put the old projects back before giving up.
      if (await Directory(previous).exists() && !await projectsRoot.exists()) {
        await Directory(previous).rename(paths.projectsRoot);
      }

      await _loadProjects();
      rethrow;
    }

    final restoredPreferences = File(p.join(staging, DataBackup.preferencesName));
    if (await restoredPreferences.exists()) {
      await restoredPreferences.copy(paths.preferencesFile);
      try {
        preferences = await _preferencesStore.load();
      } catch (error, stackTrace) {
        AppLog.write('Loading restored app settings', error, stackTrace);
        messenger.warning('The settings in the backup could not be read, so the current ones are kept.');
      }

      autocomplete.enabled = preferences.promptAutocompleteEnabled;
    }

    final customTags = File(p.join(staging, DataBackup.customTagsName));
    if (await customTags.exists()) {
      await autocomplete.importCustomCsv(await customTags.readAsBytes(), onFailure: messenger.warning);
    }

    final count = await _loadProjects();
    try {
      await Directory(previous).delete(recursive: true);
    } on FileSystemException catch (error, stackTrace) {
      AppLog.write('Removing the replaced projects', error, stackTrace);
    }

    return count;
  }

  /// Loads every project from disk (after a restore), creating one when there are none.
  Future<int> _loadProjects() async {
    final loaded = await store.loadAll();
    for (final data in loaded) {
      _projects.add(ProjectSession(this, data));
    }

    if (_projects.isEmpty) {
      _projects.add(
        ProjectSession(this, await store.create(ProjectStore.defaultProjectName(), settings: newProjectSettings())),
      );
    }

    final last = _projects.where((project) => project.id == preferences.lastProjectId).firstOrNull;
    select(last ?? _projects.first);
    return loaded.length;
  }

  Future<int> _addFromBackup(String staging) async {
    final folder = Directory(p.join(staging, DataBackup.projectsFolder));
    if (!await folder.exists()) {
      return 0;
    }

    final added = <ProjectSession>[];
    await for (final entity in folder.list(followLinks: false)) {
      final file = File(p.join(entity.path, 'project.json'));
      if (entity is! Directory || !await file.exists()) {
        continue;
      }

      final backupId = p.basename(entity.path);
      final exists =
          _projects.any((project) => project.id == backupId) || await Directory(paths.projectFolder(backupId)).exists();
      final id = exists ? newId() : backupId;
      await Directory(paths.projectsRoot).create(recursive: true);
      await entity.rename(paths.projectFolder(id));
      try {
        var data = await store.load(id);
        if (data.metadata.id != id) {
          // Copies of projects that are already here get their own id and a marked name.
          final metadata = data.metadata;
          data = ProjectData(
            metadata: ProjectMetadata(
              id: id,
              name: '${metadata.name} (restored)',
              createdAt: metadata.createdAt,
              updatedAt: DateTime.now(),
              lastOpenedAt: metadata.lastOpenedAt,
            ),
            settings: data.settings,
            cells: data.cells,
          );
          await store.save(data);
        }

        added.add(ProjectSession(this, data));
      } catch (error, stackTrace) {
        AppLog.write('Restoring project $backupId', error, stackTrace);
        messenger.warning('Skipped a project from the backup that could not be read.');
        await Directory(paths.projectFolder(id)).delete(recursive: true);
      }
    }

    if (added.isNotEmpty) {
      _projects.insertAll(0, added);
      select(added.first);
    }

    return added.length;
  }

  Future<void> flush() async {
    for (final project in _projects) {
      await project.saveNow();
    }

    if (_preferencesSaveTimer?.isActive ?? false) {
      await _savePreferences();
    }

    await store.flush();
  }

  @override
  void dispose() {
    _preferencesSaveTimer?.cancel();
    for (final project in _projects) {
      project.dispose();
    }

    autocomplete.dispose();
    unawaited(comfyCache.dispose());
    unawaited(messenger.dispose());
    super.dispose();
  }
}
