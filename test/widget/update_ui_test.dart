import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:multiplex/src/app.dart';
import 'package:multiplex/src/services/app_updates.dart';
import 'package:multiplex/src/state/project_session.dart';
import 'package:multiplex/src/state/update_controller.dart';

import '../services/app_updates_test.dart' show FakeInstaller, releaseJson;
import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

void main() {
  late TestApp testApp;
  late Directory folder;

  Future<UpdateController> pumpApp(WidgetTester tester, {String latest = 'v1.2.0'}) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      testApp = await createTestApp(FakeSdServer());
      folder = await Directory.systemTemp.createTemp('multiplex-update-ui-');
      await waitFor(() => testApp.app.selected!.serverStatus == ServerStatus.online);
    });
    addTearDown(
      () => tester.runAsync(() async {
        await testApp.app.selected!.saveNow();
        await testApp.dispose();
        await folder.delete(recursive: true);
      }),
    );
    final updates = UpdateController(
      app: testApp.app,
      service: UpdateService(
        clientFactory: () => MockClient(
          (_) async =>
              http.Response(jsonEncode(releaseJson(latest, assets: [('Multiplex-1.2.0-android.apk', 3)])), 200),
        ),
      ),
      installer: FakeInstaller(folder.path),
      currentVersion: '1.1.0',
      target: UpdateTarget.android,
    );
    await tester.pumpWidget(MultiplexApp(appState: testApp.app, updates: updates));
    await tester.pumpAndSettle();
    return updates;
  }

  testWidgets('a new release is offered in a banner after startup', (tester) async {
    await pumpApp(tester);
    expect(find.byType(MaterialBanner), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('Multiplex 1.2.0 is available. You have 1.1.0.'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Update'));
    await tester.pumpAndSettle();
    expect(find.text('Multiplex 1.2.0'), findsOneWidget);
    expect(find.textContaining('Inpainting'), findsOneWidget);
    expect(find.text('Download and install'), findsOneWidget);
    expect(find.text('Downloads'), findsNothing, reason: 'the download table is left out');

    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('the settings page checks for updates on request', (tester) async {
    final updates = await pumpApp(tester, latest: 'v1.1.0');
    // Let the startup check run: 1.1.0 is current, so no banner.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);

    await tester.tap(find.text('Settings').first);
    await tester.pumpAndSettle();
    final switchTile = find.text('Check for updates at startup');
    await tester.ensureVisible(switchTile);
    await tester.pumpAndSettle();
    expect(find.text('Version 1.1.0'), findsOneWidget);
    expect(find.text('Multiplex is up to date.'), findsOneWidget);
    expect(updates.status, UpdateStatus.upToDate);

    await tester.tap(switchTile);
    // Preferences are saved shortly after a change.
    await tester.pump(const Duration(seconds: 1));
    expect(testApp.app.preferences.checkForUpdates, isFalse);
    expect(tester.takeException(), isNull);
  });
}
