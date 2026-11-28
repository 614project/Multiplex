import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_updates.dart';

/// What happened after a downloaded update was handed to the system.
enum InstallOutcome {
  /// The system installer is open (Android).
  started,

  /// Android first needs "install unknown apps" for Multiplex; its settings page is open.
  needsPermission,

  /// The installer, disk image or package was opened.
  opened,

  /// A portable archive was shown in its folder, to be unpacked by hand.
  revealed,
}

/// Hands downloaded updates to the operating system.
abstract interface class UpdateInstaller {
  /// Where update files are downloaded to.
  Future<String> downloadFolder(UpdateTarget target);

  Future<InstallOutcome> install(File file, UpdateTarget target);

  Future<void> openPage(Uri url);
}

class PlatformUpdateInstaller implements UpdateInstaller {
  const PlatformUpdateInstaller();

  /// Implemented in MainActivity.kt.
  static const channel = MethodChannel('io.github.project614.multiplex/update');

  @override
  Future<String> downloadFolder(UpdateTarget target) async {
    // Android shares the APK with its installer through a FileProvider on the cache folder.
    if (target == UpdateTarget.android) {
      return p.join((await getTemporaryDirectory()).path, 'updates');
    }

    final downloads = await getDownloadsDirectory();
    return downloads?.path ?? p.join((await getTemporaryDirectory()).path, 'multiplex-updates');
  }

  @override
  Future<InstallOutcome> install(File file, UpdateTarget target) async {
    if (target == UpdateTarget.android) {
      final result = await channel.invokeMethod<String>('installApk', {'path': file.path});
      return result == 'needsPermission' ? InstallOutcome.needsPermission : InstallOutcome.started;
    }

    if (target.isPortable) {
      await launchUrl(Uri.directory(file.parent.path));
      return InstallOutcome.revealed;
    }

    if (!await launchUrl(Uri.file(file.path))) {
      throw UpdateException('Could not open ${p.basename(file.path)}.');
    }

    return InstallOutcome.opened;
  }

  @override
  Future<void> openPage(Uri url) async {
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }
}
