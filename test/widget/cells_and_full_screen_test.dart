import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multiplex/src/app.dart';
import 'package:multiplex/src/state/project_session.dart';
import 'package:multiplex/src/ui/system_ui.dart';

import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

void main() {
  late TestApp testApp;

  ProjectSession session() => testApp.app.selected!;

  Future<void> pumpApp(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      testApp = await createTestApp(FakeSdServer());
      final project = session();
      for (var index = 0; index < project.cells.length; index++) {
        project.cells[index].prompt = 'prompt ${index + 1}';
      }

      await project.saveNow();
      await waitFor(() => project.serverStatus == ServerStatus.online);
    });
    addTearDown(
      () => tester.runAsync(() async {
        await testApp.app.flush();
        await testApp.dispose();
      }),
    );
    await tester.pumpWidget(MultiplexApp(appState: testApp.app));
    await tester.pumpAndSettle();
  }

  test('duplicating selected cells keeps their order and selects the copies', () async {
    testApp = await createTestApp(FakeSdServer());
    addTearDown(testApp.dispose);
    final project = session();
    final cells = project.cells;
    cells[0]
      ..prompt = 'first'
      ..setOverrides(steps: 12, cfgScale: null, width: null, height: null, negativePrompt: 'ugly');
    cells[2].prompt = 'third';

    final copies = project.copyCells([cells[2], cells[0]]);
    expect(copies.map((cell) => cell.prompt), ['first', 'third']);
    expect(project.cells.map((cell) => cell.displayName), [
      'Cell 1',
      'Cell 2',
      'Cell 3',
      'Cell 1 Copy',
      'Cell 3 Copy',
      'Cell 4',
    ]);
    expect(copies.first.overrideSteps, 12);
    expect(copies.first.overrideNegativePrompt, 'ugly');
    expect(project.cells.where((cell) => cell.isSelected), copies);
    expect(project.copyCells(const []), isEmpty);
    await project.saveNow();
  });

  testWidgets('desktop and phone offer to duplicate the selection', (tester) async {
    await pumpApp(tester, const Size(1440, 900));
    final project = session();
    project.cells[0].isSelected = true;
    project.cells[1].isSelected = true;
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate 2'));
    await tester.pumpAndSettle();
    expect(project.cells, hasLength(6));
    expect(find.text('Duplicate 2'), findsOneWidget, reason: 'the copies are selected now');

    // Phone layout: the selection app bar has the same action.
    tester.view.physicalSize = const Size(400, 860);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Duplicate selected cells'));
    await tester.pumpAndSettle();
    expect(project.cells, hasLength(8));
    await tester.runAsync(project.saveNow);
  });

  testWidgets('full screen hides the status bar and keeps it hidden', (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });
    SystemUi.debugIsMobile = true;
    addTearDown(() => SystemUi.debugIsMobile = null);

    await pumpApp(tester, const Size(400, 860));
    expect(
      calls.where((call) => call.method == 'SystemChrome.setEnabledSystemUIMode'),
      isEmpty,
      reason: 'the system default stays until full screen is turned on',
    );

    testApp.app.updatePreferences((prefs) => prefs.fullScreen = true);
    await tester.pump();
    final hide = calls.lastWhere((call) => call.method == 'SystemChrome.setEnabledSystemUIOverlays');
    expect(hide.arguments, ['SystemUiOverlay.bottom']);

    testApp.app.updatePreferences((prefs) => prefs.fullScreen = false);
    await tester.pump();
    final show = calls.lastWhere((call) => call.method == 'SystemChrome.setEnabledSystemUIOverlays');
    expect(show.arguments, ['SystemUiOverlay.top', 'SystemUiOverlay.bottom']);
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(session().saveNow);
  });
}
