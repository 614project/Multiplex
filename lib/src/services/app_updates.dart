import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/json_read.dart';

/// A release version such as 1.2.0 or 1.2.0-beta.1, compared the semantic versioning way.
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, [this.preRelease = '']);

  final int major;
  final int minor;
  final int patch;

  /// The part after "-", empty for a final release.
  final String preRelease;

  static final _pattern = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$');

  /// Null for anything that is not a version, such as the "dev" of local builds.
  static AppVersion? tryParse(String text) {
    final match = _pattern.firstMatch(text.trim());
    if (match == null) {
      return null;
    }

    return AppVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      match.group(4) ?? '',
    );
  }

  @override
  int compareTo(AppVersion other) {
    for (final (a, b) in [(major, other.major), (minor, other.minor), (patch, other.patch)]) {
      if (a != b) {
        return a.compareTo(b);
      }
    }

    // A pre-release comes before its final release.
    if (preRelease.isEmpty || other.preRelease.isEmpty) {
      return (preRelease.isEmpty ? 1 : 0) - (other.preRelease.isEmpty ? 1 : 0);
    }

    final mine = preRelease.split('.');
    final theirs = other.preRelease.split('.');
    for (var index = 0; index < mine.length && index < theirs.length; index++) {
      final a = int.tryParse(mine[index]);
      final b = int.tryParse(theirs[index]);
      final result = a != null && b != null
          ? a.compareTo(b)
          : a != null
          ? -1
          : b != null
          ? 1
          : mine[index].compareTo(theirs[index]);
      if (result != 0) {
        return result;
      }
    }

    return mine.length.compareTo(theirs.length);
  }

  bool operator >(AppVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) => other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, preRelease);

  @override
  String toString() => '$major.$minor.$patch${preRelease.isEmpty ? '' : '-$preRelease'}';
}

class ReleaseAsset {
  const ReleaseAsset({required this.name, required this.downloadUrl, required this.size});

  final String name;
  final Uri downloadUrl;
  final int size;
}

/// A published GitHub release of Multiplex.
class AppRelease {
  const AppRelease({
    required this.version,
    required this.pageUrl,
    required this.notes,
    required this.assets,
    this.publishedAt,
  });

  final AppVersion version;
  final Uri pageUrl;
  final String notes;
  final List<ReleaseAsset> assets;
  final DateTime? publishedAt;

  /// Reads the GitHub API's release object; null when it does not describe a versioned release.
  static AppRelease? fromJson(Object? json) {
    final map = JsonRead.map(json);
    final version = map == null ? null : AppVersion.tryParse(JsonRead.string(map, 'tag_name') ?? '');
    final page = map == null ? null : Uri.tryParse(JsonRead.string(map, 'html_url') ?? '');
    if (map == null || version == null || page == null) {
      return null;
    }

    return AppRelease(
      version: version,
      pageUrl: page,
      notes: JsonRead.string(map, 'body') ?? '',
      publishedAt: JsonRead.dateTime(map, 'published_at'),
      assets: [
        for (final asset in JsonRead.list(JsonRead.value(map, 'assets')) ?? const <Object?>[])
          if (JsonRead.map(asset) case final asset?)
            if ((JsonRead.string(asset, 'name'), Uri.tryParse(JsonRead.string(asset, 'browser_download_url') ?? ''))
                case (final name?, final url?))
              ReleaseAsset(name: name, downloadUrl: url, size: JsonRead.integer(asset, 'size') ?? 0),
      ],
    );
  }

  /// The "what's new" part of the notes, without the download table that follows it.
  String get highlights {
    final downloads = notes.indexOf('## Downloads');
    return (downloads < 0 ? notes : notes.substring(0, downloads)).trim();
  }

  ReleaseAsset? assetFor(UpdateTarget target) {
    for (final asset in assets) {
      if (asset.name.endsWith(target.assetSuffix)) {
        return asset;
      }
    }

    return null;
  }
}

/// The kind of build that is running, which decides the release file it updates from.
enum UpdateTarget {
  android('-android.apk'),
  ios('-ios-unsigned.ipa'),
  windowsInstaller('-windows-x64-setup.exe'),
  windowsPortable('-windows-x64.zip'),
  macos('-macos.dmg'),
  linuxPackage('-linux-x64.deb'),
  linuxPortable('-linux-x64.tar.gz');

  const UpdateTarget(this.assetSuffix);

  final String assetSuffix;

  /// The installer opens the new version over the installed one; portable builds are unpacked by hand.
  bool get isPortable => this == windowsPortable || this == linuxPortable;

  /// Detects how this copy of Multiplex was installed.
  static UpdateTarget? current({String? executable}) {
    final exe = executable ?? Platform.resolvedExecutable;
    if (Platform.isAndroid) {
      return android;
    }

    if (Platform.isIOS) {
      return ios;
    }

    if (Platform.isMacOS) {
      return macos;
    }

    if (Platform.isWindows) {
      // The installer leaves its uninstaller next to the app.
      return File(p.join(p.dirname(exe), 'unins000.exe')).existsSync() ? windowsInstaller : windowsPortable;
    }

    if (Platform.isLinux) {
      return exe.startsWith('/opt/multiplex/') ? linuxPackage : linuxPortable;
    }

    return null;
  }
}

/// Looks for releases on GitHub and downloads their files.
class UpdateService {
  UpdateService({required http.Client Function() clientFactory, this.repository = defaultRepository})
    : _clientFactory = clientFactory;

  static const defaultRepository = '614project/Multiplex';

  final http.Client Function() _clientFactory;
  final String repository;

  static const _headers = {'Accept': 'application/vnd.github+json', 'User-Agent': 'Multiplex-app'};

  /// The newest final release (GitHub's "latest" skips pre-releases and drafts).
  Future<AppRelease> latestRelease() async {
    final client = _clientFactory();
    try {
      final response = await client
          .get(Uri.https('api.github.com', '/repos/$repository/releases/latest'), headers: _headers)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 404) {
        throw const UpdateException('No release has been published yet.');
      }

      if (response.statusCode != 200) {
        throw UpdateException('GitHub answered HTTP ${response.statusCode}.');
      }

      final release = AppRelease.fromJson(jsonDecode(utf8.decode(response.bodyBytes)));
      if (release == null) {
        throw const UpdateException('The latest release has no version number.');
      }

      return release;
    } on TimeoutException {
      throw const UpdateException('GitHub did not answer in time.');
    } on SocketException catch (error) {
      throw UpdateException('Could not reach GitHub: ${error.message}');
    } on http.ClientException catch (error) {
      throw UpdateException('Could not reach GitHub: ${error.message}');
    } finally {
      client.close();
    }
  }

  /// Downloads [asset] into [folder] and returns the file. A complete earlier download is reused.
  Future<File> download(ReleaseAsset asset, String folder, {void Function(double? progress)? onProgress}) async {
    final target = File(p.join(folder, asset.name));
    if (asset.size > 0 && await target.exists() && await target.length() == asset.size) {
      onProgress?.call(1);
      return target;
    }

    await Directory(folder).create(recursive: true);
    final partial = File('${target.path}.partial');
    final client = _clientFactory();
    try {
      final request = http.Request('GET', asset.downloadUrl)..headers['User-Agent'] = _headers['User-Agent']!;
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw UpdateException('The download failed with HTTP ${response.statusCode}.');
      }

      final total = response.contentLength ?? (asset.size > 0 ? asset.size : null);
      var received = 0;
      final sink = partial.openWrite();
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(total == null || total == 0 ? null : (received / total).clamp(0.0, 1.0));
        }
      } finally {
        await sink.close();
      }

      if (asset.size > 0 && received != asset.size) {
        throw UpdateException('The download was incomplete ($received of ${asset.size} bytes).');
      }

      return await partial.rename(target.path);
    } on SocketException catch (error) {
      throw UpdateException('The download failed: ${error.message}');
    } on http.ClientException catch (error) {
      throw UpdateException('The download failed: ${error.message}');
    } finally {
      client.close();
      if (await partial.exists()) {
        await partial.delete();
      }
    }
  }
}

class UpdateException implements Exception {
  const UpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}
