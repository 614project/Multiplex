import 'dart:async';
import 'dart:ui';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'state/app_messenger.dart';
import 'state/app_state.dart';
import 'state/background_activity.dart';
import 'state/update_controller.dart';
import 'ui/common/file_drop.dart';
import 'ui/desktop/desktop_shell.dart';
import 'ui/layout.dart';
import 'ui/mobile/mobile_shell.dart';
import 'ui/settings/app_settings_page.dart';
import 'ui/settings/update_dialog.dart';
import 'ui/system_ui.dart';
import 'ui/theme.dart';

class MultiplexApp extends StatefulWidget {
  const MultiplexApp({
    super.key,
    required this.appState,
    this.initialization,
    this.backgroundPlatform = const NoBackgroundPlatform(),
    this.updates,
  });

  final AppState appState;

  /// Notifications and keep-alive while generating in the background.
  final BackgroundPlatform backgroundPlatform;

  /// Looks for new releases; null turns the update check off (tests, local tools).
  final UpdateController? updates;

  /// Completes when [AppState.initialize] finished (or failed).
  final Future<void>? initialization;

  @override
  State<MultiplexApp> createState() => _MultiplexAppState();
}

class _MultiplexAppState extends State<MultiplexApp> {
  final GlobalKey<ScaffoldMessengerState> _messengerKey = GlobalKey<ScaffoldMessengerState>();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  late final StreamSubscription<AppMessage> _messages = widget.appState.messenger.stream.listen(_showMessage);
  late final BackgroundActivity _background = BackgroundActivity(
    widget.appState,
    widget.backgroundPlatform,
    desktop: PlatformInfo.isDesktop,
  );
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onStateChange: (state) => _background.setLifecycleState(state),
    // Android shows the status bar again after switching apps.
    onResume: () => unawaited(SystemUi.apply(widget.appState.preferences.fullScreen)),
    onHide: _flush,
    onPause: _flush,
    onDetach: _flush,
    onExitRequested: () async {
      await widget.appState.flush();
      return AppExitResponse.exit;
    },
  );
  Object? _initializationError;

  @override
  void initState() {
    super.initState();
    _background.start();
    widget.appState.addListener(_applySystemUi);
    widget.initialization?.then((_) => _applySystemUi(), onError: (_) {});
    _lifecycle;
    _messages;
    widget.initialization?.catchError((Object error) {
      if (mounted) {
        setState(() => _initializationError = error);
      }
    });
    if (widget.updates != null) {
      unawaited(_checkForUpdates());
    }
  }

  /// Looks for a new release shortly after startup and offers it in a banner.
  Future<void> _checkForUpdates() async {
    try {
      await widget.initialization;
    } catch (_) {
      return;
    }

    await Future<void>.delayed(const Duration(seconds: 4));
    final updates = widget.updates;
    final release = mounted && updates != null ? await updates.checkAtStartup() : null;
    final messenger = _messengerKey.currentState;
    if (release == null || updates == null || messenger == null || !mounted) {
      return;
    }

    messenger.showMaterialBanner(
      MaterialBanner(
        leading: const Icon(Icons.system_update_alt),
        content: Text('Multiplex ${release.version} is available. You have ${updates.currentLabel}.'),
        actions: [
          TextButton(
            onPressed: () {
              updates.skip(release);
              messenger.hideCurrentMaterialBanner();
            },
            child: const Text('Skip this version'),
          ),
          TextButton(onPressed: messenger.hideCurrentMaterialBanner, child: const Text('Later')),
          FilledButton(
            onPressed: () {
              messenger.hideCurrentMaterialBanner();
              final context = _navigatorKey.currentContext;
              if (context != null) {
                unawaited(showUpdateDialog(context, updates));
              }
            },
            child: const Text('Update'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _background.dispose();
    widget.appState.removeListener(_applySystemUi);
    unawaited(_messages.cancel());
    super.dispose();
  }

  void _flush() => unawaited(widget.appState.flush());

  bool? _fullScreen;

  /// Follows the full screen setting.
  void _applySystemUi() {
    final fullScreen = widget.appState.preferences.fullScreen;
    if (fullScreen != _fullScreen) {
      _fullScreen = fullScreen;
      unawaited(SystemUi.apply(fullScreen));
    }
  }

  void _showMessage(AppMessage message) {
    final messenger = _messengerKey.currentState;
    final context = _messengerKey.currentContext;
    if (messenger == null || context == null) {
      return;
    }

    final colors = Theme.of(context).colorScheme;
    final (icon, color, duration) = switch (message.severity) {
      MessageSeverity.error => (Icons.error_outline, colors.error, const Duration(seconds: 8)),
      MessageSeverity.warning => (Icons.warning_amber_rounded, Colors.amber.shade400, const Duration(seconds: 6)),
      MessageSeverity.success => (Icons.check_circle_outline, Colors.green.shade400, const Duration(seconds: 3)),
      MessageSeverity.info => (Icons.info_outline, colors.inversePrimary, const Duration(seconds: 4)),
    };
    final wide = !WindowClass.of(context).usesMobileLayout;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          width: wide ? 560 : null,
          duration: duration,
          showCloseIcon: true,
          content: Row(
            children: [
              Icon(icon, color: color),
              const SizedBox(width: 12),
              Expanded(child: Text(message.text)),
            ],
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final app = ChangeNotifierProvider<AppState>.value(
      value: widget.appState,
      child: Builder(
        builder: (context) {
          final (themeMode, seed, useDynamic) = context.select<AppState, (ThemeMode, int, bool)>(
            (app) => (app.preferences.themeMode, app.preferences.seedColor, app.preferences.useDynamicColor),
          );
          return DynamicColorBuilder(
            builder: (lightDynamic, darkDynamic) {
              final dynamicAvailable = lightDynamic != null && darkDynamic != null;
              var light = ColorScheme.fromSeed(seedColor: Color(seed), brightness: Brightness.light);
              var dark = ColorScheme.fromSeed(seedColor: Color(seed), brightness: Brightness.dark);
              if (useDynamic && lightDynamic != null && darkDynamic != null) {
                light = lightDynamic.harmonized();
                dark = darkDynamic.harmonized();
              }

              return Provider<DynamicColorSupport>.value(
                value: DynamicColorSupport(available: dynamicAvailable),
                child: MaterialApp(
                  title: 'Multiplex',
                  navigatorKey: _navigatorKey,
                  debugShowCheckedModeBanner: false,
                  scaffoldMessengerKey: _messengerKey,
                  themeMode: themeMode,
                  theme: buildTheme(light),
                  darkTheme: buildTheme(dark),
                  scrollBehavior: const _AppScrollBehavior(),
                  builder: (context, child) => FileDropHost(child: child!),
                  home: _Home(error: _initializationError),
                ),
              );
            },
          );
        },
      ),
    );
    final updates = widget.updates;
    return updates == null ? app : UpdateScope(controller: updates, child: app);
  }
}

class _Home extends StatelessWidget {
  const _Home({required this.error});

  final Object? error;

  @override
  Widget build(BuildContext context) {
    final initialized = context.select<AppState, bool>((app) => app.isInitialized);
    if (error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, size: 48, color: context.colors.error),
                const SizedBox(height: 16),
                Text('Multiplex could not start', style: context.text.titleLarge),
                const SizedBox(height: 8),
                Text('$error', textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      );
    }

    if (!initialized) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_awesome_mosaic_outlined, size: 56, color: context.colors.primary),
              const SizedBox(height: 16),
              Text('Multiplex', style: context.text.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 24),
              const SizedBox(width: 160, child: LinearProgressIndicator()),
            ],
          ),
        ),
      );
    }

    return ProjectDropZone(
      child: LayoutBuilder(
        builder: (context, constraints) =>
            WindowClass.fromWidth(constraints.maxWidth).usesMobileLayout ? const MobileShell() : const DesktopShell(),
      ),
    );
  }
}

/// Lets mouse and trackpad users drag scrollables (galleries, chip rows) like on touch screens.
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}
