import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multiplex/src/app.dart';
import 'package:multiplex/src/models/app_preferences.dart';
import 'package:multiplex/src/state/project_session.dart';
import 'package:multiplex/src/ui/workspace/cells_board.dart';
import 'package:multiplex/src/ui/workspace/project_settings_view.dart';

import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

void main() {
  late TestApp testApp;

  Future<void> pumpApp(WidgetTester tester, Size size, {Map<String, Object?> preferences = const {}}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      testApp = await createTestApp(FakeSdServer(imageSize: 96), preferences: preferences);
      final project = testApp.app.selected!;
      project.edit((settings) {
        settings
          ..width = 768
          ..height = 512;
      });
      project.cells.first.prompt = 'a wide landscape';
      project.regenerate(project.cells.first);
      await waitFor(() => !project.generation.hasWork);
      // The image is 3:2; the project then asks for squares, which the other cells show.
      project.edit((settings) {
        settings
          ..width = 512
          ..height = 512;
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

  /// Lets the image header be read (real file IO) and the cards rebuild.
  Future<void> settle(WidgetTester tester) async {
    for (var round = 0; round < 5; round++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  List<double> previewAspects(WidgetTester tester) => [
    for (final card in tester.widgetList<GridCellCard>(find.byType(GridCellCard)))
      tester
          .widget<AspectRatio>(find.descendant(of: find.byWidget(card), matching: find.byType(AspectRatio)).first)
          .aspectRatio,
  ];

  testWidgets('auto size fits the columns to the window and follows the image ratio', (tester) async {
    await pumpApp(
      tester,
      const Size(1440, 900),
      preferences: {'cellLayout': 'grid', 'autoCellSize': true, 'cellColumns': 2},
    );
    await settle(tester);

    final wrap = tester.getSize(find.byType(Wrap).last).width;
    final width = tester.widget<GridCellCard>(find.byType(GridCellCard).first).width;
    expect(width * 2 + 12, inInclusiveRange(wrap - 3, wrap));
    expect(tester.getSize(find.byType(GridCellCard).first).width, width, reason: 'the border is inside the width');
    final first = tester.getTopLeft(find.byType(GridCellCard).at(0));
    final second = tester.getTopLeft(find.byType(GridCellCard).at(1));
    final third = tester.getTopLeft(find.byType(GridCellCard).at(2));
    expect(second.dy, first.dy, reason: 'two cells share a row');
    expect(third.dy, greaterThan(first.dy));

    final aspects = previewAspects(tester);
    expect(aspects.first, closeTo(1.5, 0.05), reason: 'the generated image is 3:2');
    expect(aspects.skip(1), everyElement(1.0), reason: 'cells without images use the project size');

    // Three columns from the header.
    await tester.tap(find.byTooltip('More columns'));
    await tester.pumpAndSettle();
    expect(testApp.app.preferences.cellColumns, 3);
    final narrower = tester.widget<GridCellCard>(find.byType(GridCellCard).first).width;
    expect(narrower, lessThan(width));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('without auto size the icon width and project ratio are used', (tester) async {
    await pumpApp(tester, const Size(1440, 900), preferences: {'cellLayout': 'grid', 'gridCellWidth': 300});
    await settle(tester);
    expect(tester.widget<GridCellCard>(find.byType(GridCellCard).first).width, 300);
    expect(previewAspects(tester), everyElement(1.0));
    expect(find.byTooltip('More columns'), findsNothing);
  });

  testWidgets('phone sliders stop at 40 steps and CFG 15', (tester) async {
    await pumpApp(tester, const Size(400, 860));
    await tester.tap(find.text('Setup'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Sampling'), 300, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Sampling'));
    await tester.pumpAndSettle();
    final steps = find.widgetWithText(LabeledSlider, 'Steps');
    await tester.ensureVisible(steps);
    await tester.pumpAndSettle();
    expect(tester.widget<LabeledSlider>(steps).max, sliderMaxSteps);
    expect(tester.widget<LabeledSlider>(find.widgetWithText(LabeledSlider, 'CFG scale')).max, sliderMaxCfgScale);

    // A larger value set elsewhere widens the slider instead of being cut off.
    testApp.app.selected!.edit((settings) {
      settings
        ..steps = 60
        ..cfgScale = 18;
    });
    await tester.pumpAndSettle();
    expect(tester.widget<LabeledSlider>(steps).max, 60);
    expect(tester.widget<LabeledSlider>(find.widgetWithText(LabeledSlider, 'CFG scale')).max, 18);
    expect(AppPreferences().autoCellSize, isFalse);
    await tester.runAsync(testApp.app.selected!.saveNow);
  });
}
