import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multiplex/src/app.dart';
import 'package:multiplex/src/state/project_session.dart';

import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

void main() {
  late TestApp testApp;

  Future<void> pumpApp(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      testApp = await createTestApp(FakeSdServer());
      final project = testApp.app.selected!;
      project.cells.first.prompt = 'a red fox';
      project.edit((settings) => settings.commonPrompt = 'forest');
      testApp.app.updatePreferences((prefs) {
        prefs
          ..globalCommonPrompt = 'masterpiece'
          ..globalNegativePrompt = 'blurry';
      });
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

  String richTexts(WidgetTester tester) =>
      tester.widgetList<RichText>(find.byType(RichText)).map((text) => text.text.toPlainText()).join('\n');

  testWidgets('the phone preview shows the global additions and where they come from', (tester) async {
    await pumpApp(tester, const Size(400, 860));
    await tester.tap(find.text('a red fox'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Prompt preview'));
    await tester.tap(find.text('Prompt preview'));
    await tester.pumpAndSettle();

    final previews = tester.widgetList<SelectableText>(find.byType(SelectableText)).map((text) => text.data);
    expect(previews, containsAll(['masterpiece,forest,a red fox', 'blurry']));
    expect(richTexts(tester), contains('Global addition (from Settings): masterpiece'));

    // A project that overrides the global addition with nothing drops it, and the preview says why.
    testApp.app.selected!.edit((settings) => settings.overrideGlobalCommonPrompt = true);
    await tester.pumpAndSettle();
    expect(
      tester.widgetList<SelectableText>(find.byType(SelectableText)).map((text) => text.data),
      contains('forest,a red fox'),
    );
    expect(richTexts(tester), contains("Global addition (this project's override replaces the one in Settings): none"));
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(testApp.app.selected!.saveNow);
  });

  testWidgets('the desktop settings have project defaults and backup', (tester) async {
    await pumpApp(tester, const Size(1440, 900));
    await tester.tap(find.text('Settings').first);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Project defaults'));
    expect(find.text('New projects start with these settings'), findsOneWidget);
    await tester.ensureVisible(find.text('Back up all data'));
    expect(find.text('Restore from backup'), findsOneWidget);

    await tester.ensureVisible(find.textContaining('Apply to '));
    await tester.pumpAndSettle();
    testApp.app.updatePreferences((prefs) => prefs.defaultSteps = 33);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Apply to '));
    await tester.pump(const Duration(seconds: 1));
    expect(testApp.app.selected!.settings.steps, 33);
    expect(tester.takeException(), isNull);
    await tester.runAsync(testApp.app.selected!.saveNow);
  });
}
