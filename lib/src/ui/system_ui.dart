import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'layout.dart';

/// The phone status bar: shown normally, or hidden for full screen use. A swipe from the top edge
/// shows it for a moment; it hides again after [rehideAfter].
abstract final class SystemUi {
  static bool _fullScreen = false;
  static bool _changed = false;
  static bool _watching = false;
  static Timer? _rehide;

  static const rehideAfter = Duration(seconds: 3);

  static bool get fullScreen => _fullScreen;

  /// Lets tests run the phone behavior on a desktop test host.
  @visibleForTesting
  static bool? debugIsMobile;

  /// Applies [fullScreen] (phones only). Before full screen was ever turned on, the system default
  /// is left alone.
  static Future<void> apply(bool fullScreen) async {
    if (!(debugIsMobile ?? PlatformInfo.isMobile) || (!fullScreen && !_changed)) {
      _fullScreen = fullScreen;
      return;
    }

    _fullScreen = fullScreen;
    _changed = true;
    _rehide?.cancel();
    try {
      if (!_watching) {
        _watching = true;
        await SystemChrome.setSystemUIChangeCallback(_overlaysChanged);
      }

      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: fullScreen ? const [SystemUiOverlay.bottom] : SystemUiOverlay.values,
      );
    } catch (error) {
      debugPrint('Changing the system bars failed: $error');
    }
  }

  /// Hides the status bar again after the user swiped it into view.
  static Future<void> _overlaysChanged(bool visible) async {
    _rehide?.cancel();
    if (visible && _fullScreen) {
      _rehide = Timer(rehideAfter, () => unawaited(apply(true)));
    }
  }
}
