import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:multiplex/src/services/app_updates.dart';
import 'package:multiplex/src/services/update_installer.dart';
import 'package:multiplex/src/state/update_controller.dart';
import 'package:path/path.dart' as p;

import '../support/fake_sd_server.dart';
import '../support/test_app.dart';

Map<String, Object?> releaseJson(String tag, {List<(String, int)> assets = const []}) => {
  'tag_name': tag,
  'html_url': 'https://github.com/614project/Multiplex/releases/tag/$tag',
  'published_at': '2026-11-28T11:17:29Z',
  'body': "## What's new\n\n- Inpainting\n\n## Downloads\n\n| Platform | File |",
  'assets': [
    for (final (name, size) in assets)
      {
        'name': name,
        'size': size,
        'browser_download_url': 'https://github.com/614project/Multiplex/releases/download/$tag/$name',
      },
  ],
};

class FakeInstaller implements UpdateInstaller {
  FakeInstaller(this.folder);

  final String folder;
  final List<(String, UpdateTarget)> installed = [];
  final List<Uri> opened = [];

  @override
  Future<String> downloadFolder(UpdateTarget target) async => folder;

  @override
  Future<InstallOutcome> install(File file, UpdateTarget target) async {
    installed.add((file.path, target));
    return InstallOutcome.started;
  }

  @override
  Future<void> openPage(Uri url) async => opened.add(url);
}

void main() {
  group('AppVersion', () {
    test('parses release tags and rejects development builds', () {
      expect(AppVersion.tryParse('v1.2.3').toString(), '1.2.3');
      expect(AppVersion.tryParse('1.2.0-beta.1')!.preRelease, 'beta.1');
      expect(AppVersion.tryParse('1.2.0+10200').toString(), '1.2.0');
      expect(AppVersion.tryParse('dev'), isNull);
      expect(AppVersion.tryParse('1.2'), isNull);
    });

    test('orders versions like semantic versioning', () {
      AppVersion v(String text) => AppVersion.tryParse(text)!;
      expect(v('1.1.0') > v('1.0.9'), isTrue);
      expect(v('1.10.0') > v('1.9.0'), isTrue);
      expect(v('1.1.0') > v('1.1.0-beta.2'), isTrue);
      expect(v('1.1.0-beta.10') > v('1.1.0-beta.2'), isTrue);
      expect(v('1.1.0-rc.1') > v('1.1.0-beta.9'), isTrue);
      expect(v('1.1.0'), v('v1.1.0'));
      expect(v('1.0.0') > v('1.0.0'), isFalse);
    });
  });

  group('AppRelease', () {
    test('reads the GitHub release and picks the file for each kind of build', () {
      final release = AppRelease.fromJson(
        releaseJson(
          'v1.2.0',
          assets: [
            ('Multiplex-1.2.0-android.apk', 10),
            ('Multiplex-1.2.0-windows-x64-setup.exe', 20),
            ('Multiplex-1.2.0-windows-x64.zip', 30),
            ('Multiplex-1.2.0-linux-x64.deb', 40),
            ('SHA256SUMS.txt', 1),
          ],
        ),
      )!;
      expect(release.version.toString(), '1.2.0');
      expect(release.highlights, "## What's new\n\n- Inpainting");
      expect(release.assetFor(UpdateTarget.android)!.size, 10);
      expect(release.assetFor(UpdateTarget.windowsInstaller)!.name, endsWith('setup.exe'));
      expect(release.assetFor(UpdateTarget.windowsPortable)!.name, endsWith('.zip'));
      expect(release.assetFor(UpdateTarget.linuxPackage)!.downloadUrl.path, endsWith('linux-x64.deb'));
      expect(release.assetFor(UpdateTarget.macos), isNull);
      expect(AppRelease.fromJson({'tag_name': 'nightly', 'html_url': 'https://x'}), isNull);
    });

    test('a Linux package install is told apart from an unpacked archive', () {
      if (!Platform.isLinux) {
        return;
      }

      expect(UpdateTarget.current(executable: '/opt/multiplex/multiplex'), UpdateTarget.linuxPackage);
      expect(UpdateTarget.current(executable: '/home/me/Multiplex/multiplex'), UpdateTarget.linuxPortable);
    });
  });

  group('UpdateService', () {
    late Directory folder;

    setUp(() async => folder = await Directory.systemTemp.createTemp('multiplex-update-'));
    tearDown(() => folder.delete(recursive: true));

    test('asks GitHub for the latest release', () async {
      final requests = <http.Request>[];
      final service = UpdateService(
        clientFactory: () => MockClient((request) async {
          requests.add(request);
          return http.Response(jsonEncode(releaseJson('v1.2.0')), 200);
        }),
      );
      final release = await service.latestRelease();
      expect(release.version.toString(), '1.2.0');
      expect(requests.single.url.toString(), 'https://api.github.com/repos/614project/Multiplex/releases/latest');
      expect(requests.single.headers['User-Agent'], 'Multiplex-app');

      final missing = UpdateService(clientFactory: () => MockClient((_) async => http.Response('{}', 404)));
      await expectLater(missing.latestRelease(), throwsA(isA<UpdateException>()));
    });

    test('downloads a release file with progress and reuses a finished download', () async {
      final bytes = List<int>.generate(10000, (index) => index % 256);
      var downloads = 0;
      final service = UpdateService(
        clientFactory: () => MockClient.streaming((request, _) async {
          downloads++;
          return http.StreamedResponse(
            Stream.fromIterable([bytes.sublist(0, 4000), bytes.sublist(4000)]),
            200,
            contentLength: bytes.length,
          );
        }),
      );
      final asset = ReleaseAsset(
        name: 'Multiplex-1.2.0-android.apk',
        downloadUrl: Uri.parse('https://example.com/a.apk'),
        size: bytes.length,
      );
      final progress = <double?>[];
      final file = await service.download(asset, folder.path, onProgress: progress.add);
      expect(file.path, p.join(folder.path, 'Multiplex-1.2.0-android.apk'));
      expect(await file.readAsBytes(), bytes);
      expect(progress, [0.4, 1.0]);
      expect(File('${file.path}.partial').existsSync(), isFalse);

      await service.download(asset, folder.path);
      expect(downloads, 1, reason: 'the complete file is reused');

      final truncated = ReleaseAsset(name: 'other.apk', downloadUrl: asset.downloadUrl, size: bytes.length + 1);
      await expectLater(service.download(truncated, folder.path), throwsA(isA<UpdateException>()));
      expect(File(p.join(folder.path, 'other.apk')).existsSync(), isFalse);
    });
  });

  group('UpdateController', () {
    late TestApp testApp;
    late Directory folder;
    late FakeInstaller installer;
    var now = DateTime(2026, 11, 28, 12);
    var latestTag = 'v1.2.0';

    UpdateController controller({String version = '1.1.0', UpdateTarget target = UpdateTarget.android}) =>
        UpdateController(
          app: testApp.app,
          service: UpdateService(
            clientFactory: () => MockClient((request) async {
              if (request.url.host == 'api.github.com') {
                return http.Response(
                  jsonEncode(releaseJson(latestTag, assets: [('Multiplex-1.2.0-android.apk', 3)])),
                  200,
                );
              }

              return http.Response.bytes([1, 2, 3], 200);
            }),
          ),
          installer: installer,
          currentVersion: version,
          target: target,
          clock: () => now,
        );

    setUp(() async {
      testApp = await createTestApp(FakeSdServer());
      folder = await Directory.systemTemp.createTemp('multiplex-update-');
      installer = FakeInstaller(folder.path);
      now = DateTime(2026, 11, 28, 12);
      latestTag = 'v1.2.0';
    });

    tearDown(() async {
      await testApp.dispose();
      await folder.delete(recursive: true);
    });

    test('finds a newer release and installs its file', () async {
      final updates = controller();
      expect((await updates.check())!.version.toString(), '1.2.0');
      expect(updates.status, UpdateStatus.available);
      expect(testApp.app.preferences.lastUpdateCheck, now);

      expect(await updates.install(), InstallOutcome.started);
      final (path, target) = installer.installed.single;
      expect(target, UpdateTarget.android);
      expect(File(path).readAsBytesSync(), [1, 2, 3]);
    });

    test('reports being up to date', () async {
      latestTag = 'v1.1.0';
      final updates = controller();
      expect(await updates.check(), isNull);
      expect(updates.status, UpdateStatus.upToDate);
      expect(updates.updateAvailable, isFalse);
    });

    test('the startup check respects the setting, the interval and a skipped version', () async {
      final updates = controller();
      testApp.app.updatePreferences((prefs) => prefs.checkForUpdates = false);
      expect(await updates.checkAtStartup(), isNull);
      expect(updates.status, UpdateStatus.idle);

      testApp.app.updatePreferences((prefs) => prefs.checkForUpdates = true);
      final release = await updates.checkAtStartup();
      expect(release!.version.toString(), '1.2.0');

      now = now.add(const Duration(hours: 1));
      expect(await updates.checkAtStartup(), isNull, reason: 'checked an hour ago');

      updates.skip(release);
      now = now.add(UpdateController.checkInterval);
      expect(await updates.checkAtStartup(), isNull, reason: 'the user skipped 1.2.0');
      expect(updates.updateAvailable, isTrue, reason: 'the settings page still offers it');

      expect(await controller(version: 'dev').checkAtStartup(), isNull, reason: 'development builds never check');
    });

    test('iOS opens the release page instead of downloading', () async {
      final updates = controller(target: UpdateTarget.ios);
      await updates.check();
      expect(updates.canInstallDirectly, isFalse);
      await updates.install();
      expect(installer.installed, isEmpty);
      expect(installer.opened.single.path, '/614project/Multiplex/releases/tag/v1.2.0');
    });
  });
}
