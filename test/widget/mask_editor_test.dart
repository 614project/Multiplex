import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiplex/src/ui/inpaint/mask_editor_page.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory folder;
  late String sourcePath;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('multiplex-mask-');
    final source = img.Image(width: 200, height: 100);
    img.fill(source, color: img.ColorRgb8(40, 120, 200));
    sourcePath = p.join(folder.path, 'source.png');
    await File(sourcePath).writeAsBytes(img.encodePng(source));
  });

  tearDown(() => folder.delete(recursive: true));

  /// Lets image decoding and rendering, which need real async, finish.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var attempt = 0; attempt < 50 && !done(); attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump();
    }
  }

  /// Opens the editor; the returned function saves and returns what the editor produced.
  Future<Future<MaskEditResult?> Function()> openEditor(WidgetTester tester, {String? maskPath}) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Decoding needs real async, outside the fake clock of widget tests.
    final images = (await tester.runAsync(() => MaskEditorImages.load(sourcePath, maskPath)))!;
    MaskEditResult? result;
    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  result = await Navigator.of(context)
                      .push<MaskEditResult>(MaterialPageRoute(builder: (_) => MaskEditorPage(images: images)));
                  closed = true;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Inpainting mask'), findsOneWidget);

    return () async {
      await tester.tap(find.text('Save'));
      await tester.pump();
      await settle(tester, () => closed);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      return result;
    };
  }

  Offset canvasCenter(WidgetTester tester) => tester.getCenter(find.byKey(MaskEditorPage.canvasKey));

  testWidgets('painting and saving returns a mask the size of the source', (tester) async {
    final save = await openEditor(tester);
    final center = canvasCenter(tester);
    await tester.dragFrom(center - const Offset(120, 0), const Offset(60, 0));
    await tester.pump();
    final result = await save();

    expect(result, isNotNull);
    final mask = img.decodePng(result!.png!)!;
    expect([mask.width, mask.height], [200, 100]);
    // The image is fitted to the canvas, so the stroke ran left of its centre, through its middle.
    expect(mask.getPixel(76, 50).luminanceNormalized, greaterThan(0.9));
    expect(mask.getPixel(30, 50).luminanceNormalized, lessThan(0.1));
    expect(mask.getPixel(190, 5).luminanceNormalized, lessThan(0.1));
  });

  testWidgets('erasing everything removes the mask', (tester) async {
    final existing = img.Image(width: 200, height: 100);
    img.fill(existing, color: img.ColorRgb8(255, 255, 255));
    final maskPath = p.join(folder.path, 'mask.png');
    await tester.runAsync(() => File(maskPath).writeAsBytes(img.encodePng(existing)));

    final save = await openEditor(tester, maskPath: maskPath);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear mask'));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo)).onPressed, isNotNull);

    final result = await save();
    expect(result, isNotNull);
    expect(result!.png, isNull);
  });
}
