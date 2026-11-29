import 'package:flutter/material.dart';

import '../core/json_read.dart';
import 'api_platform.dart';

enum CellLayout { list, grid }

/// App-wide preferences, persisted as `preferences.json`.
class AppPreferences {
  AppPreferences({
    this.themeMode = ThemeMode.system,
    this.seedColor = defaultSeedColor,
    this.useDynamicColor = true,
    this.cellLayout = CellLayout.list,
    this.mobileCellColumns = 2,
    this.globalApiBaseUrl = '',
    this.defaultTimeoutSeconds = defaultTimeout,
    this.defaultGenerationMode = GenerationModes.standard,
    this.defaultClipSkip = 1,
    this.globalCommonPrompt = '',
    this.globalNegativePrompt = '',
    this.pollingRecoveryGraceSeconds = 4,
    this.livePreviewEnabled = true,
    this.listCellHeight = 228,
    this.gridCellWidth = 420,
    this.cellDetailGalleryWidth = 420,
    this.promptAutocompleteEnabled = true,
    this.lastProjectId = '',
    this.projectsPaneExpanded = true,
    this.backgroundNotifications = true,
    this.keepRunningWhileGenerating = true,
    this.checkForUpdates = true,
    this.lastUpdateCheck,
    this.skippedUpdateVersion = '',
    this.defaultWidth = 512,
    this.defaultHeight = 512,
    this.defaultSteps = 20,
    this.defaultCfgScale = 7.0,
    this.defaultSamplerName = 'Euler a',
    this.defaultScheduler = 'Automatic',
    this.autoCellSize = false,
    this.cellColumns = 3,
    this.fullScreen = false,
  });

  static const defaultSeedColor = 0xFF5B5BD6;
  static const defaultTimeout = 600;
  static const minListCellHeight = 160;
  static const maxListCellHeight = 420;
  static const minGridCellWidth = 280;
  static const maxGridCellWidth = 640;
  static const minGalleryWidth = 280;
  static const maxGalleryWidth = 1400;

  ThemeMode themeMode;
  int seedColor;
  bool useDynamicColor;
  CellLayout cellLayout;
  int mobileCellColumns;
  String globalApiBaseUrl;
  int defaultTimeoutSeconds;
  String defaultGenerationMode;
  int defaultClipSkip;
  String globalCommonPrompt;
  String globalNegativePrompt;
  int pollingRecoveryGraceSeconds;
  bool livePreviewEnabled;
  int listCellHeight;
  int gridCellWidth;
  int cellDetailGalleryWidth;
  bool promptAutocompleteEnabled;
  String lastProjectId;
  bool projectsPaneExpanded;

  /// Show the generation status and a "finished" alert while Multiplex is in the background.
  bool backgroundNotifications;

  /// Keep generating when Multiplex leaves the foreground: a foreground service and wake lock on
  /// Android, extra background time on iOS, no system sleep on desktops.
  bool keepRunningWhileGenerating;

  /// Look for a newer release on GitHub at startup (at most twice a day).
  bool checkForUpdates;
  DateTime? lastUpdateCheck;

  /// A release the user chose to skip; it isn't offered again at startup.
  String skippedUpdateVersion;

  // Project defaults: the settings a new project starts with.
  int defaultWidth;
  int defaultHeight;
  int defaultSteps;
  double defaultCfgScale;
  String defaultSamplerName;
  String defaultScheduler;

  /// Desktop cells fill the window width in [cellColumns] columns, and their height follows each
  /// image's aspect ratio, instead of the fixed list height and icon width.
  bool autoCellSize;
  int cellColumns;

  static const maxCellColumns = 8;

  /// Phones: hide the status bar and let the app use its space.
  bool fullScreen;

  void normalize() {
    globalApiBaseUrl = globalApiBaseUrl.trim();
    defaultTimeoutSeconds = defaultTimeoutSeconds <= 0 ? defaultTimeout : defaultTimeoutSeconds;
    defaultGenerationMode = GenerationModes.all.contains(defaultGenerationMode)
        ? defaultGenerationMode
        : GenerationModes.standard;
    defaultClipSkip = defaultClipSkip.clamp(1, 24);
    pollingRecoveryGraceSeconds = pollingRecoveryGraceSeconds.clamp(0, 30);
    listCellHeight = listCellHeight.clamp(minListCellHeight, maxListCellHeight);
    gridCellWidth = gridCellWidth.clamp(minGridCellWidth, maxGridCellWidth);
    cellDetailGalleryWidth = cellDetailGalleryWidth.clamp(minGalleryWidth, maxGalleryWidth);
    mobileCellColumns = mobileCellColumns.clamp(1, 3);
    defaultWidth = defaultWidth.clamp(64, 4096);
    defaultHeight = defaultHeight.clamp(64, 4096);
    defaultSteps = defaultSteps.clamp(1, 150);
    defaultCfgScale = defaultCfgScale.isNaN || defaultCfgScale.isInfinite ? 7.0 : defaultCfgScale.clamp(1.0, 30.0);
    defaultSamplerName = defaultSamplerName.trim().isEmpty ? 'Euler a' : defaultSamplerName.trim();
    defaultScheduler = defaultScheduler.trim().isEmpty ? 'Automatic' : defaultScheduler.trim();
    cellColumns = cellColumns.clamp(1, maxCellColumns);
  }

  Map<String, Object?> toJson() => {
    'themeMode': themeMode.name,
    'seedColor': seedColor,
    'useDynamicColor': useDynamicColor,
    'cellLayout': cellLayout.name,
    'mobileCellColumns': mobileCellColumns,
    'globalApiBaseUrl': globalApiBaseUrl,
    'defaultTimeoutSeconds': defaultTimeoutSeconds,
    'defaultGenerationMode': defaultGenerationMode,
    'defaultClipSkip': defaultClipSkip,
    'globalCommonPrompt': globalCommonPrompt,
    'globalNegativePrompt': globalNegativePrompt,
    'pollingRecoveryGraceSeconds': pollingRecoveryGraceSeconds,
    'livePreviewEnabled': livePreviewEnabled,
    'listCellHeight': listCellHeight,
    'gridCellWidth': gridCellWidth,
    'cellDetailGalleryWidth': cellDetailGalleryWidth,
    'promptAutocompleteEnabled': promptAutocompleteEnabled,
    'lastProjectId': lastProjectId,
    'projectsPaneExpanded': projectsPaneExpanded,
    'backgroundNotifications': backgroundNotifications,
    'keepRunningWhileGenerating': keepRunningWhileGenerating,
    'checkForUpdates': checkForUpdates,
    'lastUpdateCheck': lastUpdateCheck?.toUtc().toIso8601String(),
    'skippedUpdateVersion': skippedUpdateVersion,
    'defaultWidth': defaultWidth,
    'defaultHeight': defaultHeight,
    'defaultSteps': defaultSteps,
    'defaultCfgScale': defaultCfgScale,
    'defaultSamplerName': defaultSamplerName,
    'defaultScheduler': defaultScheduler,
    'autoCellSize': autoCellSize,
    'cellColumns': cellColumns,
    'fullScreen': fullScreen,
  };

  factory AppPreferences.fromJson(Object? json) {
    final map = JsonRead.map(json) ?? const <String, Object?>{};
    final defaults = AppPreferences();
    final preferences = AppPreferences(
      themeMode: ThemeMode.values.firstWhere(
        (mode) => mode.name == JsonRead.string(map, 'themeMode'),
        orElse: () => defaults.themeMode,
      ),
      seedColor: JsonRead.integer(map, 'seedColor') ?? defaults.seedColor,
      useDynamicColor: JsonRead.boolean(map, 'useDynamicColor') ?? defaults.useDynamicColor,
      cellLayout: CellLayout.values.firstWhere(
        (layout) => layout.name == JsonRead.string(map, 'cellLayout'),
        orElse: () => defaults.cellLayout,
      ),
      mobileCellColumns: JsonRead.integer(map, 'mobileCellColumns') ?? defaults.mobileCellColumns,
      globalApiBaseUrl: JsonRead.string(map, 'globalApiBaseUrl') ?? '',
      defaultTimeoutSeconds: JsonRead.integer(map, 'defaultTimeoutSeconds') ?? defaults.defaultTimeoutSeconds,
      defaultGenerationMode: JsonRead.string(map, 'defaultGenerationMode') ?? defaults.defaultGenerationMode,
      defaultClipSkip: JsonRead.integer(map, 'defaultClipSkip') ?? defaults.defaultClipSkip,
      globalCommonPrompt: JsonRead.string(map, 'globalCommonPrompt') ?? '',
      globalNegativePrompt: JsonRead.string(map, 'globalNegativePrompt') ?? '',
      pollingRecoveryGraceSeconds:
          JsonRead.integer(map, 'pollingRecoveryGraceSeconds') ?? defaults.pollingRecoveryGraceSeconds,
      livePreviewEnabled: JsonRead.boolean(map, 'livePreviewEnabled') ?? defaults.livePreviewEnabled,
      listCellHeight: JsonRead.integer(map, 'listCellHeight') ?? defaults.listCellHeight,
      gridCellWidth: JsonRead.integer(map, 'gridCellWidth') ?? defaults.gridCellWidth,
      cellDetailGalleryWidth: JsonRead.integer(map, 'cellDetailGalleryWidth') ?? defaults.cellDetailGalleryWidth,
      promptAutocompleteEnabled:
          JsonRead.boolean(map, 'promptAutocompleteEnabled') ?? defaults.promptAutocompleteEnabled,
      lastProjectId: JsonRead.string(map, 'lastProjectId') ?? '',
      projectsPaneExpanded: JsonRead.boolean(map, 'projectsPaneExpanded') ?? defaults.projectsPaneExpanded,
      backgroundNotifications: JsonRead.boolean(map, 'backgroundNotifications') ?? defaults.backgroundNotifications,
      keepRunningWhileGenerating:
          JsonRead.boolean(map, 'keepRunningWhileGenerating') ?? defaults.keepRunningWhileGenerating,
      checkForUpdates: JsonRead.boolean(map, 'checkForUpdates') ?? defaults.checkForUpdates,
      lastUpdateCheck: JsonRead.dateTime(map, 'lastUpdateCheck'),
      skippedUpdateVersion: JsonRead.string(map, 'skippedUpdateVersion') ?? '',
      defaultWidth: JsonRead.integer(map, 'defaultWidth') ?? defaults.defaultWidth,
      defaultHeight: JsonRead.integer(map, 'defaultHeight') ?? defaults.defaultHeight,
      defaultSteps: JsonRead.integer(map, 'defaultSteps') ?? defaults.defaultSteps,
      defaultCfgScale: JsonRead.number(map, 'defaultCfgScale')?.toDouble() ?? defaults.defaultCfgScale,
      defaultSamplerName: JsonRead.string(map, 'defaultSamplerName') ?? defaults.defaultSamplerName,
      defaultScheduler: JsonRead.string(map, 'defaultScheduler') ?? defaults.defaultScheduler,
      autoCellSize: JsonRead.boolean(map, 'autoCellSize') ?? defaults.autoCellSize,
      cellColumns: JsonRead.integer(map, 'cellColumns') ?? defaults.cellColumns,
      fullScreen: JsonRead.boolean(map, 'fullScreen') ?? defaults.fullScreen,
    );
    preferences.normalize();
    return preferences;
  }
}
