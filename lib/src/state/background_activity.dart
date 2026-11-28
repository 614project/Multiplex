import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;

import '../generation/generation_context.dart';
import 'app_state.dart';
import 'project_session.dart';

/// What is being generated right now, as shown in notifications.
@immutable
class GenerationStatus {
  const GenerationStatus({
    required this.title,
    required this.body,
    required this.completed,
    required this.total,
    this.progress,
  });

  final String title;
  final String body;
  final int completed;
  final int total;

  /// Overall progress (0-1) of the running jobs, when known.
  final double? progress;

  @override
  bool operator ==(Object other) =>
      other is GenerationStatus &&
      other.title == title &&
      other.body == body &&
      other.completed == completed &&
      other.total == total &&
      other.progress == progress;

  @override
  int get hashCode => Object.hash(title, body, completed, total, progress);
}

/// What a run that ended while Multiplex was in the background produced.
@immutable
class GenerationSummary {
  const GenerationSummary({required this.processed, required this.failed, required this.projects});

  /// Image requests that finished, successful or not.
  final int processed;
  final int failed;
  final List<String> projects;

  String get title => failed > 0 ? 'Generation finished with errors' : 'Generation finished';

  String get body {
    final where = projects.length == 1 ? projects.single : '${projects.length} projects';
    final images = '$processed image${processed == 1 ? '' : 's'}';
    return failed > 0 ? '$where · $images, $failed failed' : '$where · $images';
  }
}

/// What the platform can do for generation that continues while Multiplex is in the background.
/// Every call is best effort: implementations log failures instead of throwing.
abstract interface class BackgroundPlatform {
  /// Keeping the app alive already shows the status (Android's foreground service notification).
  bool get keepAliveShowsStatus;

  /// A shown status notification can be replaced in place (not on unpackaged Windows apps).
  bool get canUpdateStatus;

  Future<void> initialize();

  /// Asks for permission to show notifications, once, while the app is in the foreground.
  Future<void> requestPermission();

  /// Generation started: keep the process (Android) or the machine (desktop) awake.
  Future<void> startKeepAlive(GenerationStatus status);
  Future<void> updateKeepAlive(GenerationStatus status);
  Future<void> stopKeepAlive();

  /// The app left the foreground while generating (iOS asks for extra background time and, with
  /// [notify], says so in a notification when that time runs out).
  Future<void> enterBackground({required bool notify});
  Future<void> leaveBackground();

  Future<void> showStatus(GenerationStatus status);
  Future<void> cancelStatus();
  Future<void> showFinished(GenerationSummary summary);
}

/// A platform that does nothing, for tests and platforms without notifications.
class NoBackgroundPlatform implements BackgroundPlatform {
  const NoBackgroundPlatform();

  @override
  bool get keepAliveShowsStatus => false;
  @override
  bool get canUpdateStatus => false;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> requestPermission() async {}
  @override
  Future<void> startKeepAlive(GenerationStatus status) async {}
  @override
  Future<void> updateKeepAlive(GenerationStatus status) async {}
  @override
  Future<void> stopKeepAlive() async {}
  @override
  Future<void> enterBackground({required bool notify}) async {}
  @override
  Future<void> leaveBackground() async {}
  @override
  Future<void> showStatus(GenerationStatus status) async {}
  @override
  Future<void> cancelStatus() async {}
  @override
  Future<void> showFinished(GenerationSummary summary) async {}
}

/// Watches every project's queue and the app lifecycle, and drives [BackgroundPlatform]: while
/// anything generates the app is kept alive; once it leaves the foreground the status is shown in
/// a notification, and a run that ends in the background raises a "finished" alert.
class BackgroundActivity {
  BackgroundActivity(
    this.app,
    this.platform, {
    required this.desktop,
    this.updateInterval = const Duration(seconds: 1),
  });

  final AppState app;
  final BackgroundPlatform platform;

  /// On desktops losing focus counts as leaving the foreground; on phones only hiding the app does.
  final bool desktop;
  final Duration updateInterval;

  final Map<ProjectSession, VoidCallback> _listeners = {};
  bool _inBackground = false;
  bool _working = false;
  bool _keepingAlive = false;
  bool _statusShown = false;
  bool _backgroundTime = false;
  bool _permissionRequested = false;

  // The current run: every job from the first start until all queues are empty.
  final Map<GenerationJob, ({int completed, int failed})> _seen = {};
  final Set<ProjectSession> _runProjects = {};
  int _runProcessed = 0;
  int _runFailed = 0;

  GenerationStatus? _lastKeepAlive;
  GenerationStatus? _lastStatus;
  DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _updateTimer;

  bool get inBackground => _inBackground;
  bool get isWorking => _working;

  void start() {
    app.addListener(_projectsChanged);
    unawaited(_guard(platform.initialize));
    _projectsChanged();
  }

  void dispose() {
    app.removeListener(_projectsChanged);
    for (final MapEntry(key: project, value: listener) in _listeners.entries) {
      project.generation.removeListener(listener);
    }

    _listeners.clear();
    _updateTimer?.cancel();
    if (_keepingAlive) {
      unawaited(_guard(platform.stopKeepAlive));
    }
  }

  /// Feeds app lifecycle changes (see `AppLifecycleListener.onStateChange`).
  void setLifecycleState(AppLifecycleState state) {
    final background = desktop
        ? state != AppLifecycleState.resumed
        : state == AppLifecycleState.hidden || state == AppLifecycleState.paused || state == AppLifecycleState.detached;
    if (background == _inBackground) {
      return;
    }

    _inBackground = background;
    if (background) {
      if (_working) {
        _enterBackgroundWhileWorking();
      }
    } else {
      _returnToForeground();
    }
  }

  void _projectsChanged() {
    final projects = app.projects.toSet();
    for (final project in _listeners.keys.where((project) => !projects.contains(project)).toList()) {
      project.generation.removeListener(_listeners.remove(project)!);
    }

    for (final project in projects.where((project) => !_listeners.containsKey(project))) {
      void listener() => _sync();
      _listeners[project] = listener;
      project.generation.addListener(listener);
    }

    _sync();
  }

  void _sync() {
    final busy = app.projects.where((project) => project.generation.hasWork).toList();
    if (busy.isNotEmpty && !_working) {
      _working = true;
      _seen.clear();
      _runProjects.clear();
      _runProcessed = 0;
      _runFailed = 0;
      _lastKeepAlive = null;
      _lastStatus = null;
      _count(busy);
      _startRun(_statusOf(busy));
      return;
    }

    if (busy.isNotEmpty) {
      _count(busy);
      _scheduleUpdate();
      return;
    }

    if (_working) {
      _working = false;
      _finishRun();
    }
  }

  void _count(List<ProjectSession> busy) {
    for (final project in busy) {
      _runProjects.add(project);
      final job = project.generation.current;
      if (job == null) {
        continue;
      }

      final seen = _seen[job] ?? (completed: 0, failed: 0);
      _runProcessed += job.completedImages - seen.completed;
      _runFailed += job.failedImages - seen.failed;
      _seen[job] = (completed: job.completedImages, failed: job.failedImages);
    }
  }

  void _startRun(GenerationStatus status) {
    final prefs = app.preferences;
    if (prefs.backgroundNotifications && !_permissionRequested && !_inBackground) {
      _permissionRequested = true;
      unawaited(_guard(platform.requestPermission));
    }

    if (prefs.keepRunningWhileGenerating) {
      _keepingAlive = true;
      _lastKeepAlive = status;
      unawaited(_guard(() => platform.startKeepAlive(status)));
    }

    if (_inBackground) {
      _enterBackgroundWhileWorking();
    }
  }

  void _enterBackgroundWhileWorking() {
    final prefs = app.preferences;
    if (prefs.keepRunningWhileGenerating && !_backgroundTime) {
      _backgroundTime = true;
      unawaited(_guard(() => platform.enterBackground(notify: prefs.backgroundNotifications)));
    }

    if (prefs.backgroundNotifications && !(_keepingAlive && platform.keepAliveShowsStatus)) {
      final status = _currentStatus();
      if (status != null) {
        _statusShown = true;
        _lastStatus = status;
        unawaited(_guard(() => platform.showStatus(status)));
      }
    }
  }

  void _returnToForeground() {
    _updateTimer?.cancel();
    if (_statusShown) {
      _statusShown = false;
      unawaited(_guard(platform.cancelStatus));
    }

    if (_backgroundTime) {
      _backgroundTime = false;
      unawaited(_guard(platform.leaveBackground));
    }
  }

  void _finishRun() {
    _updateTimer?.cancel();
    if (_keepingAlive) {
      _keepingAlive = false;
      unawaited(_guard(platform.stopKeepAlive));
    }

    if (_statusShown) {
      _statusShown = false;
      unawaited(_guard(platform.cancelStatus));
    }

    if (_inBackground && app.preferences.backgroundNotifications) {
      final summary = GenerationSummary(
        processed: _runProcessed,
        failed: _runFailed,
        projects: [for (final project in _runProjects) project.name],
      );
      unawaited(_guard(() => platform.showFinished(summary)));
    }

    if (_backgroundTime) {
      _backgroundTime = false;
      unawaited(_guard(platform.leaveBackground));
    }
  }

  /// Progress changes many times a second; notifications are updated at most every [updateInterval].
  void _scheduleUpdate() {
    if (!_keepingAlive && !(_statusShown && platform.canUpdateStatus)) {
      return;
    }

    final wait = updateInterval - DateTime.now().difference(_lastUpdate);
    if (wait <= Duration.zero) {
      _pushUpdate();
    } else {
      _updateTimer ??= Timer(wait, _pushUpdate);
    }
  }

  void _pushUpdate() {
    _updateTimer?.cancel();
    _updateTimer = null;
    final status = _currentStatus();
    if (status == null || !_working) {
      return;
    }

    _lastUpdate = DateTime.now();
    if (_keepingAlive && status != _lastKeepAlive) {
      _lastKeepAlive = status;
      unawaited(_guard(() => platform.updateKeepAlive(status)));
    }

    if (_statusShown && platform.canUpdateStatus && status != _lastStatus) {
      _lastStatus = status;
      unawaited(_guard(() => platform.showStatus(status)));
    }
  }

  GenerationStatus? _currentStatus() {
    final busy = app.projects.where((project) => project.generation.hasWork).toList();
    return busy.isEmpty ? null : _statusOf(busy);
  }

  static GenerationStatus _statusOf(List<ProjectSession> busy) {
    var completed = 0;
    var total = 0;
    var weighted = 0.0;
    var queued = 0;
    final parts = <String>[];
    for (final project in busy) {
      final generation = project.generation;
      queued += generation.pending.length;
      final job = generation.current;
      if (job == null) {
        parts.add('${project.name}: queued');
        continue;
      }

      completed += job.completedImages;
      total += job.totalImages;
      weighted += job.fraction * job.totalImages;
      parts.add(
        busy.length == 1
            ? '${job.title} · ${job.completedImages}/${job.totalImages} images'
            : '${project.name} ${job.completedImages}/${job.totalImages}',
      );
    }

    final progress = total == 0 ? null : (weighted / total).clamp(0.0, 1.0);
    final percent = progress == null ? '' : ' · ${(progress * 100).round()}%';
    final more = queued == 0 ? '' : ' · $queued more job${queued == 1 ? '' : 's'} queued';
    return GenerationStatus(
      title: busy.length == 1 ? 'Generating · ${busy.single.name}' : 'Generating in ${busy.length} projects',
      body: '${parts.join(' · ')}$percent$more',
      completed: completed,
      total: total,
      progress: progress,
    );
  }

  static Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      debugPrint('Background notification call failed: $error');
    }
  }
}
