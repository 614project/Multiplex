import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:multiplex/src/models/api_platform.dart';
import 'package:multiplex/src/models/img2img.dart';
import 'package:multiplex/src/services/inpaint_masks.dart';
import 'package:multiplex/src/services/png_metadata_reader.dart';
import 'package:multiplex/src/services/project_transfer.dart';
import 'package:multiplex/src/state/project_session.dart';
import 'package:path/path.dart' as p;

import '../support/fake_sd_server.dart';
import '../support/test_app.dart';
import 'img2img_test.dart' show writeSourceFile;

/// A mask the size of a 320 × 200 source that repaints its left half.
Uint8List leftHalfMask({int width = 320, int height = 200}) {
  final mask = img.Image(width: width, height: height);
  img.fill(mask, color: img.ColorRgb8(0, 0, 0));
  img.fillRect(mask, x1: 0, y1: 0, x2: width ~/ 2 - 1, y2: height - 1, color: img.ColorRgb8(255, 255, 255));
  return img.encodePng(mask);
}

List<String> nodeTypes(Map<String, Object?> graph) =>
    graph.values.cast<Map<String, Object?>>().map((node) => node['class_type']! as String).toList();

void main() {
  group('inpainting', _inpaintingTests);

  test('masks are fitted like their source image', () {
    final mask = leftHalfMask(width: 200, height: 100);
    img.Image fit(String mode, {int blur = 0}) =>
        img.decodePng(InpaintMasks.fitForComfy(mask, width: 100, height: 100, resizeMode: mode, blur: blur))!;

    final stretched = fit(Img2ImgResizeModes.justResize);
    expect([stretched.width, stretched.height], [100, 100]);
    expect(stretched.getPixel(45, 50).luminanceNormalized, greaterThan(0.9));
    expect(stretched.getPixel(55, 50).luminanceNormalized, lessThan(0.1));

    // Cropping the middle of a 2:1 mask leaves half of each side.
    final cropped = fit(Img2ImgResizeModes.cropAndResize);
    expect(cropped.getPixel(20, 50).luminanceNormalized, greaterThan(0.9));
    expect(cropped.getPixel(80, 50).luminanceNormalized, lessThan(0.1));

    final filled = fit(Img2ImgResizeModes.resizeAndFill);
    expect(filled.getPixel(50, 5).luminanceNormalized, greaterThan(0.9), reason: 'padding is repainted');
    expect(filled.getPixel(80, 50).luminanceNormalized, lessThan(0.1));

    final blurred = fit(Img2ImgResizeModes.justResize, blur: 8);
    final edge = blurred.getPixel(50, 50).luminanceNormalized;
    expect(edge, inExclusiveRange(0.1, 0.9));

    expect(InpaintMasks.hasMaskedPixels(mask), isTrue);
    expect(InpaintMasks.hasMaskedPixels(img.encodePng(img.Image(width: 4, height: 4))), isFalse);
  });
}

void _inpaintingTests() {
  late FakeSdServer server;
  late TestApp testApp;
  late Directory picked;

  ProjectSession session() => testApp.app.selected!;

  Future<ProjectSession> setUpInpaint({bool projectMask = true}) async {
    server = FakeSdServer();
    testApp = await createTestApp(server, preferences: {'livePreviewEnabled': false});
    picked = await Directory.systemTemp.createTemp('multiplex-picked-');
    final project = session()..setGenerationType(GenerationType.img2img);
    for (var index = 0; index < project.cells.length; index++) {
      project.cells[index].prompt = 'subject ${index + 1}';
    }

    await project.setProjectSourceImage(await writeSourceFile(picked, 'photo.png'));
    if (projectMask) {
      await project.setProjectMask(leftHalfMask());
    }

    return project;
  }

  tearDown(() async {
    await testApp.dispose();
    await picked.delete(recursive: true);
  });

  Future<void> waitForIdle() => waitFor(() => !session().generation.hasWork);

  test('WebUI inpainting sends the mask and its settings', () async {
    final project = await setUpInpaint();
    project
      ..edit((settings) {
        settings
          ..maskBlur = 8
          ..maskedContent = InpaintMaskedContent.latentNoise
          ..inpaintOnlyMasked = true
          ..onlyMaskedPadding = 48;
      })
      ..cells[0].isSelected = true;
    expect(project.usesInpainting, isTrue);

    project.generate();
    await waitForIdle();

    final request = server.img2imgRequests.single;
    expect(base64.decode(request['mask']! as String), File(project.projectMaskImagePath!).readAsBytesSync());
    expect(request['mask_blur'], 8);
    expect(request['inpainting_fill'], 2);
    expect(request['inpaint_full_res'], isTrue);
    expect(request['inpaint_full_res_padding'], 48);
    expect(request['inpainting_mask_invert'], 0);

    final image = (await project.listImages(project.cells.first)).single;
    final metadata = await PngMetadataReader.readFile(image.path);
    expect(metadata.isImg2Img, isTrue);
    expect(metadata.isInpaint, isTrue);
    expect(metadata.maskBlur, 8);
  });

  test('a cell mask applies to that cell only', () async {
    final project = await setUpInpaint(projectMask: false);
    await project.setCellMask(project.cells[1], leftHalfMask());
    // The cell takes the project's image as its own, so the mask belongs to it.
    expect(project.cells[1].sourceImagePath, project.projectSourceImagePath);
    expect(project.maskImageFor(project.cells[1]), isNotNull);
    expect(project.maskImageFor(project.cells[0]), isNull);

    project
      ..cells[0].isSelected = true
      ..cells[1].isSelected = true
      ..generate();
    await waitForIdle();

    expect(server.img2imgRequests[0].containsKey('mask'), isFalse);
    expect(server.img2imgRequests[1]['mask'], isNotNull);
    final plain = await PngMetadataReader.readFile((await project.listImages(project.cells[0])).single.path);
    expect(plain.isInpaint, isFalse);
  });

  test('ComfyUI inpainting uploads a fitted mask and composites the result', () async {
    final project = await setUpInpaint();
    project
      ..setPlatform(ApiPlatform.comfyUi)
      ..edit((settings) {
        settings
          ..useSourceImageSize = false
          ..width = 256
          ..height = 256
          ..resizeMode = Img2ImgResizeModes.resizeAndFill;
      })
      ..generateRepeatCount = 2;
    project.cells[3].setOverrides(steps: null, cfgScale: null, width: 512, height: null, negativePrompt: '');
    project.generate();
    await waitForIdle();

    // One source upload, and one fitted mask per output size.
    final masks = server.comfyInputs.keys.where((name) => name.startsWith('multiplex-mask-')).toList();
    expect(masks, hasLength(2), reason: testApp.messageTexts.join('\n'));
    final fitted = img.decodePng(server.comfyInputs[masks.firstWhere((name) => name.endsWith('256x256.png'))]!)!;
    expect([fitted.width, fitted.height], [256, 256]);
    // "Resize and fill" pads the 320 × 200 source; the padding is repainted too.
    expect(fitted.getPixel(128, 2).luminanceNormalized, greaterThan(0.9));
    expect(fitted.getPixel(250, 128).luminanceNormalized, lessThan(0.1));

    expect(server.comfyPrompts, hasLength(8));
    final types = nodeTypes(server.comfyPrompts.first);
    expect(types, containsAll(['ImageToMask', 'SetLatentNoiseMask', 'ImageCompositeMasked']));
    expect(types, isNot(contains('VAEEncodeForInpaint')));

    final image = (await project.listImages(project.cells.first)).first;
    final metadata = await PngMetadataReader.readFile(image.path);
    expect(metadata.isInpaint, isTrue);
    expect(metadata.steps, 20);
  });

  test('ComfyUI encodes a filled masked area for inpainting', () async {
    final project = await setUpInpaint();
    project
      ..setPlatform(ApiPlatform.comfyUi)
      ..edit((settings) => settings.maskedContent = InpaintMaskedContent.fill)
      ..cells[0].isSelected = true
      ..generate();
    await waitForIdle();

    final types = nodeTypes(server.comfyPrompts.single);
    expect(types, contains('VAEEncodeForInpaint'));
    expect(types, isNot(contains('SetLatentNoiseMask')));
    final metadata = await PngMetadataReader.readFile((await project.listImages(project.cells.first)).single.path);
    expect(metadata.isInpaint, isTrue);
  });

  test('a new source image drops the mask and unused masks are removed', () async {
    final project = await setUpInpaint();
    final mask = project.projectMaskImagePath!;
    expect(p.basename(mask), startsWith(InpaintMasks.filePrefix));
    await project.pruneSourceImages();
    expect(File(mask).existsSync(), isTrue, reason: 'masks in use are kept');

    await project.setProjectMask(leftHalfMask());
    await project.pruneSourceImages();
    expect(File(mask).existsSync(), isFalse);

    await project.setProjectSourceImage(await writeSourceFile(picked, 'other.png'));
    expect(project.projectMaskImagePath, isNull);
    expect(project.settings.maskImagePath, isEmpty);

    await project.setCellMask(project.cells[0], leftHalfMask());
    await project.setCellSourceImage(project.cells[0], await writeSourceFile(picked, 'third.png'));
    expect(project.cells[0].maskImagePath, isNull);
    await project.pruneSourceImages();
    expect(Directory(project.sourceFolder).listSync().where((file) => InpaintMasks.isMaskFile(file.path)), isEmpty);
  });

  test('exports carry masks and imports restore them', () async {
    final project = await setUpInpaint();
    await project.setCellMask(project.cells[2], leftHalfMask(width: 320, height: 200));
    project.edit((settings) => settings.maskBlur = 12);
    await project.saveNow();

    final json = ProjectTransfer.serializeProject(project.snapshot(), sourceImages: await project.readSourceImages());
    final decoded = jsonDecode(json) as Map<String, Object?>;
    final settings = decoded['Settings']! as Map<String, Object?>;
    expect(settings['MaskBlur'], 12);
    expect((decoded['SourceImages']! as Map).keys, contains(settings['MaskImagePath']));

    expect(await testApp.app.importProjects(json), 1);
    final imported = testApp.app.projects.firstWhere((candidate) => candidate.id != project.id);
    expect(
      File(imported.projectMaskImagePath!).readAsBytesSync(),
      File(project.projectMaskImagePath!).readAsBytesSync(),
    );
    expect(p.isWithin(imported.projectFolder, imported.cells[2].maskImagePath!), isTrue);
    expect(imported.settings.maskBlur, 12);
  });
}
