import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:multiplex/src/state/background_activity.dart';
import 'package:multiplex/src/state/project_session.dart';

import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

/// Records what [BackgroundActivity] asks the platform to do.
class FakeBackgroundPlatform implements BackgroundPlatform {
  FakeBackgroundPlatform({this.keepAliveShowsStatus = false, this.canUpdateStatus = true});

  @override
  final bool keepAliveShowsStatus;
  @override
  final bool canUpdateStatus;

  final List<String> calls = [];
  final List<GenerationStatus> statuses = [];
  final List<GenerationStatus> keepAliveUpdates = [];
  final List<GenerationSummary> summaries = [];
  final List<bool> backgroundNotices = [];

  int count(String call) => calls.where((entry) => entry == call).length;

  @override
  Future<void> initialize() async => calls.add('initialize');
  @override
  Future<void> requestPermission() async => calls.add('requestPermission');
  @override
  Future<void> startKeepAlive(GenerationStatus status) async {
    calls.add('startKeepAlive');
    keepAliveUpdates.add(status);
  }

  @override
  Future<void> updateKeepAlive(GenerationStatus status) async {
    calls.add('updateKeepAlive');
    keepAliveUpdates.add(status);
  }

  @override
  Future<void> stopKeepAlive() async => calls.add('stopKeepAlive');
  @override
  Future<void> enterBackground({required bool notify}) async {
    calls.add('enterBackground');
    backgroundNotices.add(notify);
  }

  @override
  Future<void> leaveBackground() async => calls.add('leaveBackground');
  @override
  Future<void> showStatus(GenerationStatus status) async {
    calls.add('showStatus');
    statuses.add(status);
  }

  @override
  Future<void> cancelStatus() async => calls.add('cancelStatus');
  @override
  Future<void> showFinished(GenerationSummary summary) async {
    calls.add('showFinished');
    summaries.add(summary);
  }
}

void main() {
  late TestApp testApp;
  late FakeBackgroundPlatform platform;
  late BackgroundActivity activity;

  ProjectSession session() => testApp.app.selected!;

  Future<void> setUpActivity({
    required bool desktop,
    FakeSdServer? server,
    bool keepAliveShowsStatus = false,
    bool canUpdateStatus = true,
    Map<String, Object?> preferences = const {},
  }) async {
    testApp = await createTestApp(
      server ?? FakeSdServer(generationTime: const Duration(milliseconds: 150)),
      preferences: {'livePreviewEnabled': false, ...preferences},
    );
    platform = FakeBackgroundPlatform(keepAliveShowsStatus: keepAliveShowsStatus, canUpdateStatus: canUpdateStatus);
    activity = BackgroundActivity(
      testApp.app,
      platform,
      desktop: desktop,
      updateInterval: const Duration(milliseconds: 20),
    )..start();
    final project = session();
    for (var index = 0; index < project.cells.length; index++) {
      project.cells[index].prompt = 'subject ${index + 1}';
    }
  }

  tearDown(() async {
    activity.dispose();
    await testApp.dispose();
  });

  Future<void> generateAll() async {
    session().generate();
    await waitFor(() => activity.isWorking);
  }

  Future<void> waitForIdle() async {
    await waitFor(() => !session().generation.hasWork);
    await waitFor(() => !activity.isWorking);
    // Platform calls are fired without awaiting them.
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  test('a run in the foreground keeps the app alive without notifications', () async {
    await setUpActivity(desktop: false, keepAliveShowsStatus: true);
    await generateAll();
    await waitForIdle();

    expect(platform.calls.first, 'initialize');
    expect(platform.count('requestPermission'), 1);
    expect(platform.count('startKeepAlive'), 1);
    expect(platform.count('stopKeepAlive'), 1);
    expect(platform.count('updateKeepAlive'), greaterThan(0));
    expect(platform.calls, isNot(contains('showStatus')));
    expect(platform.calls, isNot(contains('showFinished')));

    expect(platform.keepAliveUpdates.first.title, 'Generating · ${session().name}');
    expect(platform.keepAliveUpdates.map((status) => status.total), contains(4));
    final last = platform.keepAliveUpdates.last;
    expect(last.completed, greaterThanOrEqualTo(3));
    expect(last.body, contains('/4 images'));
  });

  test('losing focus on a desktop shows the status and a finished alert', () async {
    await setUpActivity(desktop: true);
    await generateAll();
    activity.setLifecycleState(AppLifecycleState.inactive);
    expect(activity.inBackground, isTrue);
    await waitForIdle();

    expect(platform.count('enterBackground'), 1);
    expect(platform.backgroundNotices, [true]);
    expect(platform.count('showStatus'), greaterThan(1), reason: 'the status is updated while generating');
    final completed = platform.statuses.map((status) => status.completed).toList();
    expect(completed, orderedEquals([...completed]..sort()));
    expect(platform.calls.sublist(platform.calls.indexOf('stopKeepAlive')), [
      'stopKeepAlive',
      'cancelStatus',
      'showFinished',
      'leaveBackground',
    ]);

    final summary = platform.summaries.single;
    expect(summary.processed, 4);
    expect(summary.failed, 0);
    expect(summary.title, 'Generation finished');
    expect(summary.body, '${session().name} · 4 images');
  });

  test('coming back removes the status notification', () async {
    await setUpActivity(desktop: true, canUpdateStatus: false);
    await generateAll();
    activity.setLifecycleState(AppLifecycleState.inactive);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    // Unpackaged Windows apps cannot update a toast in place, so it is shown once.
    expect(platform.count('showStatus'), 1);

    activity.setLifecycleState(AppLifecycleState.resumed);
    expect(activity.inBackground, isFalse);
    await waitForIdle();

    expect(platform.calls.where((call) => call == 'cancelStatus'), hasLength(1));
    expect(platform.calls, isNot(contains('showFinished')));
    expect(platform.count('leaveBackground'), 1);
  });

  test('on phones only hiding the app counts as background', () async {
    await setUpActivity(desktop: false, keepAliveShowsStatus: true);
    await generateAll();
    activity.setLifecycleState(AppLifecycleState.inactive);
    expect(activity.inBackground, isFalse);

    activity
      ..setLifecycleState(AppLifecycleState.hidden)
      ..setLifecycleState(AppLifecycleState.paused);
    expect(activity.inBackground, isTrue);
    await waitForIdle();

    // The foreground service notification already shows the status.
    expect(platform.calls, isNot(contains('showStatus')));
    expect(platform.count('enterBackground'), 1);
    expect(platform.summaries.single.processed, 4);
  });

  test('a run that starts in the background shows its status right away', () async {
    await setUpActivity(desktop: true);
    activity.setLifecycleState(AppLifecycleState.inactive);
    session().regenerate(session().cells.first);
    await waitForIdle();

    expect(platform.calls, isNot(contains('requestPermission')), reason: 'permission is only asked in the foreground');
    expect(platform.statuses.first.title, 'Generating · ${session().name}');
    expect(platform.summaries.single.processed, 1);
  });

  test('failed requests are counted in the finished alert', () async {
    await setUpActivity(desktop: true, server: FakeSdServer(dropFinalGenerationResponse: true));
    activity.setLifecycleState(AppLifecycleState.hidden);
    session().regenerate(session().cells.first);
    await waitForIdle();

    final summary = platform.summaries.single;
    expect(summary.failed, 1);
    expect(summary.title, 'Generation finished with errors');
    expect(summary.body, '${session().name} · 1 image, 1 failed');
  });

  test('both preferences off leaves the platform alone', () async {
    await setUpActivity(
      desktop: true,
      preferences: {'backgroundNotifications': false, 'keepRunningWhileGenerating': false},
    );
    await generateAll();
    activity.setLifecycleState(AppLifecycleState.inactive);
    await waitForIdle();

    expect(platform.calls, ['initialize']);
  });

  test('statuses describe several busy projects', () async {
    await setUpActivity(desktop: true);
    final first = session();
    final second = (await testApp.app.createProject())!;
    for (final cell in second.cells) {
      cell.prompt = 'other';
    }

    activity.setLifecycleState(AppLifecycleState.inactive);
    first.generate();
    second.generate();
    await waitFor(() => platform.statuses.any((status) => status.title == 'Generating in 2 projects'));
    await waitFor(() => !first.generation.hasWork && !second.generation.hasWork);
    await waitFor(() => !activity.isWorking);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(platform.summaries.single.processed, 8);
    expect(platform.summaries.single.body, '2 projects · 8 images');
  });
}
