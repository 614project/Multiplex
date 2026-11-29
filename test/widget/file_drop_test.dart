import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiplex/src/app.dart';
import 'package:multiplex/src/services/project_transfer.dart';
import 'package:multiplex/src/state/project_session.dart';
import 'package:multiplex/src/ui/common/file_drop.dart';
import 'package:path/path.dart' as p;

import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

void main() {
  late TestApp testApp;
  late Directory dropped;

  ProjectSession session() => testApp.app.selected!;

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      testApp = await createTestApp(FakeSdServer());
      dropped = await Directory.systemTemp.createTemp('multiplex-dropped-');
      await session().saveNow();
      await waitFor(() => session().serverStatus == ServerStatus.online);
    });
    addTearDown(
      () => tester.runAsync(() async {
        await session().saveNow();
        await testApp.dispose();
        await dropped.delete(recursive: true);
      }),
    );
    await tester.pumpWidget(MultiplexApp(appState: testApp.app));
    await tester.pumpAndSettle();
  }

  String writeImage(String name, {int width = 96, int height = 64}) {
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8(30, 160, 90));
    final file = File(p.join(dropped.path, name))..writeAsBytesSync(img.encodePng(image));
    return file.path;
  }

  Future<void> send(WidgetTester tester, String method, Object? arguments) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );

  /// Drags files to [position] (logical pixels) and drops them, letting the file work finish.
  Future<void> drop(WidgetTester tester, Offset position, List<String> paths, {bool Function()? until}) async {
    await send(tester, 'entered', [position.dx, position.dy]);
    await send(tester, 'updated', [position.dx + 1, position.dy + 1]);
    await tester.pump();
    await tester.runAsync(() async {
      await send(tester, 'performOperation', paths);
      if (until != null) {
        await waitFor(until);
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('dragging over a cell names the drop target', (tester) async {
    await pumpApp(tester);
    final target = tester.getCenter(find.text('Cell 2'));
    await send(tester, 'entered', [target.dx, target.dy]);
    await send(tester, 'updated', [target.dx + 2, target.dy]);
    await tester.pump();
    expect(find.text('Use as the source image of Cell 2'), findsOneWidget);

    await send(tester, 'exited', null);
    await tester.pumpAndSettle();
    expect(find.text('Use as the source image of Cell 2'), findsNothing);
  });

  testWidgets('the drop hint goes away when a drag ends without telling us', (tester) async {
    await pumpApp(tester);
    final target = tester.getCenter(find.text('Cell 2'));
    double hintOpacity() => tester
        .widget<AnimatedOpacity>(
          find.ancestor(of: find.byIcon(Icons.file_download_outlined), matching: find.byType(AnimatedOpacity)).first,
        )
        .opacity;

    await send(tester, 'entered', [target.dx, target.dy]);
    await tester.pump();
    expect(hintOpacity(), 1);

    // No exit or drop arrives (a cancelled drag); the hint must not stay on screen.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(hintOpacity(), 0);
  });

  testWidgets('an image dropped on a cell becomes its source image', (tester) async {
    await pumpApp(tester);
    final project = session();
    final cell = project.cells[1];
    final image = writeImage('portrait.png');
    await drop(tester, tester.getCenter(find.text('Cell 2')), [image], until: () => cell.sourceImagePath != null);

    expect(project.isImg2Img, isTrue, reason: 'dropping a source image turns image to image on');
    expect(p.isWithin(project.sourceFolder, cell.sourceImagePath!), isTrue);
    expect(File(cell.sourceImagePath!).readAsBytesSync(), File(image).readAsBytesSync());
    expect(testApp.messageTexts, contains('portrait.png is now the source image of Cell 2.'));
  });

  testWidgets('images dropped on the project view become new cells', (tester) async {
    await pumpApp(tester);
    final project = session();
    final images = [writeImage('first.png'), writeImage('second.jpg'), p.join(dropped.path, 'notes.txt')];
    File(images.last).writeAsStringSync('not an image');

    // The header of the cell list is outside every cell.
    await drop(tester, tester.getCenter(find.text('Cells (4)')), images, until: () => project.cells.length == 6);

    expect(project.cells.map((cell) => cell.displayName).skip(4), ['first', 'second']);
    expect(project.cells.skip(4).every((cell) => cell.sourceImagePath != null), isTrue);
    expect(testApp.messageTexts, contains('Added 2 cells from the dropped images.'));
    expect(testApp.messageTexts.any((text) => text.startsWith('Skipped notes.txt')), isTrue);
  });

  testWidgets('project files are imported wherever they are dropped', (tester) async {
    await pumpApp(tester);
    final export = File(p.join(dropped.path, 'shared.json'));
    await tester.runAsync(
      () async =>
          export.writeAsString(ProjectTransfer.serializeProject((session()..cells.first.prompt = 'a fox').snapshot())),
    );

    await drop(tester, const Offset(700, 20), [export.path], until: () => testApp.app.projects.length == 2);
    expect(testApp.app.projects.where((project) => project.cells.first.prompt == 'a fox'), hasLength(2));
    expect(FileDropHost.supported, isTrue);
  });
}
