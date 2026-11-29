import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multiplex/src/models/img2img.dart';
import 'package:multiplex/src/services/data_backup.dart';
import 'package:multiplex/src/state/project_session.dart';
import 'package:path/path.dart' as p;

import '../generation/img2img_test.dart' show writeSourceFile;
import '../generation/inpaint_test.dart' show leftHalfMask;
import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

void main() {
  late FakeSdServer server;
  late TestApp testApp;
  late Directory scratch;
  final others = <TestApp>[];

  setUp(() async {
    server = FakeSdServer();
    testApp = await createTestApp(server);
    scratch = await Directory.systemTemp.createTemp('multiplex-backup-');
  });

  tearDown(() async {
    for (final other in others) {
      await other.dispose();
    }

    others.clear();
    await testApp.dispose();
    await scratch.delete(recursive: true);
  });

  /// Two projects: one with a generated image, one with a source image and a mask.
  Future<(ProjectSession, ProjectSession)> fillData() async {
    final app = testApp.app;
    app.updatePreferences((prefs) {
      prefs
        ..globalCommonPrompt = 'masterpiece'
        ..defaultWidth = 768;
    });
    final first = app.selected!..rename('Landscapes');
    first.cells.first.prompt = 'a lake';
    first.regenerate(first.cells.first);
    await waitFor(() => !first.generation.hasWork);
    expect(await first.listImages(first.cells.first), hasLength(1));

    final second = (await app.createProject(name: 'Portraits'))!..setGenerationType(GenerationType.img2img);
    await second.setProjectSourceImage(await writeSourceFile(scratch, 'face.png'));
    await second.setProjectMask(leftHalfMask());
    await app.flush();
    return (first, second);
  }

  Future<String> backUp() async {
    final path = p.join(scratch.path, 'backup.zip');
    final info = await testApp.app.createBackup(path);
    expect(info, isNotNull);
    return path;
  }

  test('a backup lists its projects and restores everything into another install', () async {
    final (first, second) = await fillData();
    final path = await backUp();

    final info = await DataBackup.readInfo(path);
    expect(info.projectNames, unorderedEquals(['Landscapes', 'Portraits']));
    expect(info.hasPreferences, isTrue);

    final other = await createTestApp(server);
    others.add(other);
    expect(await other.app.restoreBackup(path, replace: true), 2);

    final restored = other.app.projects;
    expect(restored.map((project) => project.name), unorderedEquals(['Landscapes', 'Portraits']));
    expect(other.app.preferences.globalCommonPrompt, 'masterpiece');
    expect(other.app.preferences.defaultWidth, 768);

    final landscapes = restored.firstWhere((project) => project.id == first.id);
    expect(landscapes.cells.first.prompt, 'a lake');
    final image = (await landscapes.listImages(landscapes.cells.first)).single;
    expect(p.isWithin(other.app.paths.root, image.path), isTrue);

    final portraits = restored.firstWhere((project) => project.id == second.id);
    expect(portraits.isImg2Img, isTrue);
    expect(File(portraits.projectSourceImagePath!).existsSync(), isTrue);
    expect(
      File(portraits.projectMaskImagePath!).readAsBytesSync(),
      File(second.projectMaskImagePath!).readAsBytesSync(),
    );
    expect(other.messageTexts.last, 'Restored the backup: settings and 2 projects.');
  });

  test('replacing brings back deleted projects and old settings', () async {
    await fillData();
    final path = await backUp();
    final app = testApp.app;
    await app.removeProject(app.projects.firstWhere((project) => project.name == 'Portraits'));
    app.updatePreferences((prefs) => prefs.globalCommonPrompt = 'changed');
    expect(app.projects, hasLength(1));

    expect(await app.restoreBackup(path, replace: true), 2);
    expect(app.projects.map((project) => project.name), unorderedEquals(['Landscapes', 'Portraits']));
    expect(app.preferences.globalCommonPrompt, 'masterpiece');
    expect(app.selected, isNotNull);
    // Nothing is left behind in the temporary folder.
    expect(Directory(app.paths.tempRoot).listSync(), isEmpty);
  });

  test('adding keeps the current projects and copies ones that already exist', () async {
    final (first, _) = await fillData();
    final path = await backUp();
    final app = testApp.app;
    app.updatePreferences((prefs) => prefs.globalCommonPrompt = 'kept');

    expect(await app.restoreBackup(path, replace: false), 2);
    expect(app.projects, hasLength(4));
    expect(
      app.projects.map((project) => project.name),
      containsAll(['Landscapes', 'Portraits', 'Landscapes (restored)', 'Portraits (restored)']),
    );
    expect(app.preferences.globalCommonPrompt, 'kept', reason: 'adding leaves the settings alone');

    final copy = app.projects.firstWhere((project) => project.name == 'Landscapes (restored)');
    expect(copy.id, isNot(first.id));
    expect(await copy.listImages(copy.cells.first), hasLength(1));
    // The copy is a project of its own on disk.
    expect(File(app.paths.projectFile(copy.id)).readAsStringSync(), contains(copy.id));
  });

  test('other zip files and unsafe paths are rejected', () async {
    final plain = p.join(scratch.path, 'plain.zip');
    final encoder = ZipFileEncoder()..create(plain);
    encoder.addArchiveFile(ArchiveFile.string('notes.txt', 'hello'));
    await encoder.close();
    await expectLater(DataBackup.readInfo(plain), throwsA(isA<FormatException>()));
    await expectLater(testApp.app.restoreBackup(plain, replace: true), throwsA(isA<FormatException>()));
    expect(testApp.app.projects, hasLength(1), reason: 'a failed restore changes nothing');

    final evil = p.join(scratch.path, 'evil.zip');
    final evilEncoder = ZipFileEncoder()..create(evil);
    evilEncoder
      ..addArchiveFile(ArchiveFile.string(DataBackup.manifestName, '{"format":"multiplex-backup","version":1}'))
      ..addArchiveFile(ArchiveFile.string('../outside.txt', 'escape'));
    await evilEncoder.close();
    await expectLater(DataBackup.extract(evil, p.join(scratch.path, 'out')), throwsA(isA<FormatException>()));
    expect(File(p.join(scratch.path, 'outside.txt')).existsSync(), isFalse);
  });

  test('restoring waits until nothing is generating', () async {
    await fillData();
    final path = await backUp();
    final project = testApp.app.selected!;
    project.generate();
    await expectLater(testApp.app.restoreBackup(path, replace: true), throwsA(isA<StateError>()));
    await waitFor(() => !project.generation.hasWork);
  });

  test('new projects start with the project defaults', () async {
    testApp.app.updatePreferences((prefs) {
      prefs
        ..defaultWidth = 832
        ..defaultHeight = 1216
        ..defaultSteps = 28
        ..defaultCfgScale = 5.5
        ..defaultSamplerName = 'DPM++ 2M'
        ..defaultScheduler = 'Karras';
    });
    final project = (await testApp.app.createProject(name: 'Fresh'))!;
    final settings = project.settings;
    expect([settings.width, settings.height, settings.steps], [832, 1216, 28]);
    expect(settings.cfgScale, 5.5);
    expect(settings.samplerName, 'DPM++ 2M');
    expect(settings.scheduler, 'Karras');
    await project.saveNow();
  });
}
