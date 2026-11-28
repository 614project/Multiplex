import 'dart:io';

import 'package:flutter/foundation.dart';

import '../services/app_log.dart';
import '../services/app_updates.dart';
import '../services/update_installer.dart';
import 'app_state.dart';

enum UpdateStatus { idle, checking, upToDate, available, failed, downloading, installing }

/// Checks GitHub for a newer Multiplex and installs it: Android downloads the APK and opens the
/// system installer, desktops download and open the installer (or show a portable archive), and
/// iOS opens the release page.
class UpdateController extends ChangeNotifier {
  UpdateController({
    required this.app,
    required this.service,
    required this.installer,
    required String currentVersion,
    UpdateTarget? target,
    DateTime Function()? clock,
  }) : current = AppVersion.tryParse(currentVersion),
       currentLabel = currentVersion,
       target = target ?? UpdateTarget.current(),
       _clock = clock ?? DateTime.now;

  final AppState app;
  final UpdateService service;
  final UpdateInstaller installer;

  /// Null for local development builds.
  final AppVersion? current;
  final String currentLabel;
  final UpdateTarget? target;
  final DateTime Function() _clock;

  /// Startup checks happen at most this often.
  static const checkInterval = Duration(hours: 12);

  UpdateStatus _status = UpdateStatus.idle;
  AppRelease? _latest;
  String? _error;
  double? _progress;
  InstallOutcome? _outcome;

  UpdateStatus get status => _status;
  AppRelease? get latest => _latest;
  String? get error => _error;
  double? get progress => _progress;
  InstallOutcome? get lastOutcome => _outcome;
  bool get isBusy =>
      _status == UpdateStatus.checking || _status == UpdateStatus.downloading || _status == UpdateStatus.installing;

  /// [latest] is newer than this build. Development builds count every release as newer.
  bool get updateAvailable {
    final latest = _latest;
    final current = this.current;
    return latest != null && (current == null || latest.version > current);
  }

  /// The release file for this kind of build, if the release has one.
  ReleaseAsset? get asset {
    final target = this.target;
    return target == null ? null : _latest?.assetFor(target);
  }

  /// Can download and hand over the file; otherwise the release page is opened (iOS sideloading).
  bool get canInstallDirectly => asset != null && target != UpdateTarget.ios;

  /// Looks for a newer release. Returns it when there is one.
  Future<AppRelease?> check() async {
    if (isBusy) {
      return null;
    }

    _set(UpdateStatus.checking, error: null);
    try {
      _latest = await service.latestRelease();
      app.updatePreferences((prefs) => prefs.lastUpdateCheck = _clock());
      _set(updateAvailable ? UpdateStatus.available : UpdateStatus.upToDate);
      return updateAvailable ? _latest : null;
    } catch (error) {
      _set(UpdateStatus.failed, error: '$error');
      return null;
    }
  }

  /// The startup check: only when it is turned on, this is a release build and the last check is
  /// [checkInterval] ago. Returns a release the user hasn't skipped.
  Future<AppRelease?> checkAtStartup() async {
    final prefs = app.preferences;
    final last = prefs.lastUpdateCheck;
    if (!prefs.checkForUpdates || current == null || target == null) {
      return null;
    }

    if (last != null && _clock().difference(last) < checkInterval) {
      return null;
    }

    final release = await check();
    return release == null || release.version.toString() == prefs.skippedUpdateVersion ? null : release;
  }

  /// Don't offer [release] at startup again.
  void skip(AppRelease release) => app.updatePreferences((prefs) => prefs.skippedUpdateVersion = '${release.version}');

  /// Downloads the update and hands it to the system.
  Future<InstallOutcome?> install() async {
    final latest = _latest;
    final asset = this.asset;
    final target = this.target;
    if (latest == null || isBusy) {
      return null;
    }

    if (asset == null || target == null || target == UpdateTarget.ios) {
      await installer.openPage(latest.pageUrl);
      return null;
    }

    _progress = 0;
    _set(UpdateStatus.downloading, error: null);
    try {
      final folder = await installer.downloadFolder(target);
      final File file = await service.download(
        asset,
        folder,
        onProgress: (progress) {
          _progress = progress;
          notifyListeners();
        },
      );
      _set(UpdateStatus.installing);
      _outcome = await installer.install(file, target);
      _set(UpdateStatus.available);
      return _outcome;
    } catch (error, stackTrace) {
      AppLog.write('Installing update ${latest.version}', error, stackTrace);
      _set(UpdateStatus.failed, error: '$error');
      return null;
    }
  }

  Future<void> openReleasePage() async {
    final latest = _latest;
    if (latest != null) {
      await installer.openPage(latest.pageUrl);
    }
  }

  void _set(UpdateStatus status, {Object? error = _keep}) {
    _status = status;
    if (!identical(error, _keep)) {
      _error = error as String?;
    }

    notifyListeners();
  }

  static const _keep = Object();
}
