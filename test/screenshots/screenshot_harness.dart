// Shared test harness for ObtainX Fastlane and documentation screenshots.
//
// Used by both `fastlane_screenshots_test.dart` and `doc_screenshots_test.dart`
// via `capture_screenshots.ps1` in the workspace root, which passes:
//   --dart-define=CAPTURE_SCREENSHOTS=true      (otherwise every test is a no-op)
//   --dart-define=SCREENSHOT_FORM_FACTOR=all|phone|tablet
//   --dart-define=SCREENSHOT_SHOTS=01_apps,...   (optional subset)
//   --dart-define=SCREENSHOT_OUT_DIR=<dir>       (PNG output; converted by script)
//   --dart-define=SCREENSHOT_LIQUID_GLASS=true|false (optional override)

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

// ignore: implementation_imports
import 'package:android_package_manager/src/entities/impl/package_info.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
// ignore: implementation_imports
import 'package:easy_localization/src/localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_ui_scaling.dart';
import 'package:obtainium/components/legacy_material_bridge.dart';
import 'package:obtainium/custom_errors.dart' show setAppLocale;
import 'package:obtainium/date_time_format.dart'
    show DeviceDateOrderScope, setSystemDateOrder;
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/main.dart'
    show
        AppScrollBehavior,
        fallbackLocale,
        globalNavigatorKey,
        homePageKey,
        localeDir,
        scaffoldMessengerKey,
        supportedLocales;
import 'package:obtainium/models/app.dart';
import 'package:obtainium/models/progress_bar_state.dart';
import 'package:obtainium/pages/add_app.dart';
import 'package:obtainium/pages/home.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/external_install_bridge.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/services/bulk_scan_cache.dart';
import 'package:obtainium/theme.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/theme/app_segmented_button_theme.dart';
import 'package:obtainium/theme/app_switch_theme.dart';
import 'package:obtainium/theme/app_text_button_theme.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:obtainium/widgets/app_toast.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const bool captureScreenshotsEnabled = bool.fromEnvironment(
  'CAPTURE_SCREENSHOTS',
);
const String requestedFormFactor = String.fromEnvironment(
  'SCREENSHOT_FORM_FACTOR',
  defaultValue: 'all',
);
const String requestedShotsCsv = String.fromEnvironment(
  'SCREENSHOT_SHOTS',
  defaultValue: '',
);
const String requestedOutDir = String.fromEnvironment(
  'SCREENSHOT_OUT_DIR',
  defaultValue: '',
);
const String requestedIconsDir = String.fromEnvironment(
  'SCREENSHOT_ICONS_DIR',
  defaultValue: '',
);
const String requestedLiquidGlass = String.fromEnvironment(
  'SCREENSHOT_LIQUID_GLASS',
  defaultValue: '',
);

// Geometry measured from the original screenshots (a Material switch track is
// 52 dp wide; label widths give the font scale). Phone: 1008x2244 at 360 dpi with
// Android's "Small" font size. Tablet: 1920x1200 at 240 dpi, default font size.
const Size phonePhysicalSize = Size(1008, 2244);
const double phonePixelRatio = 2.25;
const double phoneTextScale = 0.85;
// The phone's status bar area is tall: content starts ~66 dp down.
const EdgeInsets phoneSystemBars = EdgeInsets.only(top: 66, bottom: 20);

const Size tabletPhysicalSize = Size(1920, 1200);
const double tabletPixelRatio = 1.5;
const double tabletTextScale = 1.0;
const EdgeInsets tabletSystemBars = EdgeInsets.only(top: 24, bottom: 20);

// Saved custom accent shown after the presets in the accent picker.
const String customDeepPurpleHex = '#673AB7';
// Wallpaper colour behind the "Material You" shots (olive green).
const Color wallpaperOlive = Color(0xFF6B8E4E);

// Dummy (validated) GitHub token: "Verified Build" only shows while a validated
// PAT is configured. Never sent anywhere — every network path is mocked/offline.
const String demoGithubCreds = 'screenshots:ghp_screenshotDemoToken';

final int _year = DateTime.now().year;
DateTime demoDate(int month, int day, [int hour = 12, int minute = 0]) =>
    DateTime(_year, month, day, hour, minute);

// Category colours as configured on the maintainer's phone.
const Map<String, Color> phoneCategoryColors = <String, Color>{
  'App Managers': Color(0xFF00E5FF),
  'Bad Versioning': Color(0xFFE53935),
  'Cleaners': Color(0xFF9E9D24),
  'Entertainment': Color(0xFFEF5350),
  'Fdroid': Color(0xFF3DDC84),
  'Modifiers': Color(0xFF7E57C2),
  'Productivity': Color(0xFF4ADE80),
  'Root': Color(0xFFFFA726),
  'System': Color(0xFF2E7D4F),
  'Theme': Color(0xFF1E88E5),
  'Verified': Color(0xFF78909C),
};

const Map<String, Color> tabletCategoryColors = <String, Color>{
  ...phoneCategoryColors,
  'Personal': Color(0xFFEC407A),
};

// ---------------------------------------------------------------------------
// Scene model
// ---------------------------------------------------------------------------

/// One emulated tracked app.
class DemoApp {
  const DemoApp({
    required this.id,
    required this.name,
    required this.author,
    required this.url,
    required this.latest,
    this.installed,
    this.categories = const <String>[],
    this.release,
    this.changeLog,
    this.apkCount = 1,
    this.apkFileName,
    this.apkSizeMb,
    this.lastCheck,
    this.verifiedBuild = false,
    this.attestationStatus,
    this.malwareClean = false,
    this.folderIds = const <String>[],
    this.downloadProgress,
    this.downloadTotalBytes,
    this.confirmedInstallReceipt = false,
    this.extraAdditionalSettings = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String author;
  final String url;
  final String latest;

  /// Installed version name; null = not installed.
  final String? installed;
  final List<String> categories;
  final DateTime? release;
  final String? changeLog;
  final int apkCount;
  final String? apkFileName;
  final int? apkSizeMb;
  final DateTime? lastCheck;
  final bool verifiedBuild;

  /// Explicit GitHub attestation status override (`verified`, `unsupported`,
  /// `error`). When null, falls back to [verifiedBuild].
  final String? attestationStatus;
  final bool malwareClean;

  /// Folder membership (normally materialised by the real provider).
  final List<String> folderIds;
  final double? downloadProgress;
  final int? downloadTotalBytes;
  final bool confirmedInstallReceipt;
  final Map<String, dynamic> extraAdditionalSettings;
}

/// One emulated installed device app (bulk add / installer picker).
class DeviceApp {
  const DeviceApp(this.packageName, this.label);

  final String packageName;
  final String label;
}

class ScreenshotScene {
  const ScreenshotScene({
    required this.isTablet,
    required this.theme,
    required this.accent,
    required this.apps,
    this.customSeedHex,
    this.useBlackTheme = false,
    this.use24HourClock = false,
    this.prefs = const <String, Object>{},
    this.folders = const <AppFolder>[],
    this.deviceApps = const <DeviceApp>[],
    this.categoryColors,
    this.signingCerts,
    this.bulkScanCache,
  });

  final bool isTablet;
  final ThemeSettings theme;
  final AppAccentColorSource accent;
  final String? customSeedHex;
  final bool useBlackTheme;
  final bool use24HourClock;
  final List<DemoApp> apps;
  final Map<String, Object> prefs;
  final List<AppFolder> folders;
  final List<DeviceApp> deviceApps;

  /// Category set for this shot (defaults to the phone/tablet set).
  final Map<String, Color>? categoryColors;

  /// Signing certificates returned by `getSigningCertificates`.
  final List<Uint8List>? signingCerts;

  /// Store availability map seeded into [BulkScanCache].
  final Map<String, Map<String, String>>? bulkScanCache;
}

// ---------------------------------------------------------------------------
// Fake providers
// ---------------------------------------------------------------------------

class DemoNotificationsProvider implements NotificationsProvider {
  @override
  Future<void> cancel(int id) async {}

  @override
  Future<void> checkLaunchByNotif() async {}

  @override
  Future<void> notify(
    ObtainiumNotification notif, {
    bool cancelExisting = false,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

class DemoUpdateHistoryProvider extends UpdateHistoryProvider {
  @override
  Future<bool> hasEntries({String? packageId, String? listingKey}) async =>
      true;

  @override
  Future<List<UpdateHistoryEntry>> getEntries({
    String? query,
    String? packageId,
    String? listingKey,
    UpdateHistoryTrigger? trigger,
    UpdateHistoryEventType? eventType,
    int? limit,
  }) async => const <UpdateHistoryEntry>[];

  @override
  Future<bool> record(UpdateHistoryEntry entry) async => false;

  @override
  Future<int> deleteEntries(Set<int> ids) async => 0;

  @override
  Future<int> clear({String? packageId, String? listingKey}) async => 0;

  @override
  Future<void> close() async {}
}

class DemoAppsProvider extends ChangeNotifier implements AppsProvider {
  DemoAppsProvider({
    required this.settingsProvider,
    required this.logs,
    required Directory storageRoot,
  }) : apkDir = Directory('${storageRoot.path}/apks')
         ..createSync(recursive: true),
       iconsCacheDir = Directory('${storageRoot.path}/icons')
         ..createSync(recursive: true),
       userAppIconsDir = Directory('${storageRoot.path}/user_icons')
         ..createSync(recursive: true),
       deducedAppIconsDir = Directory('${storageRoot.path}/deduced_icons')
         ..createSync(recursive: true);

  @override
  final AppListings apps = AppListings();

  @override
  SettingsProvider settingsProvider;

  @override
  LogsProvider logs;

  @override
  final Directory apkDir;

  @override
  final Directory iconsCacheDir;

  @override
  final Directory userAppIconsDir;

  @override
  final Directory deducedAppIconsDir;

  @override
  bool get iconsCacheDirReady => true;

  @override
  final ValueNotifier<ProgressBarState> refreshProgressNotifier = ValueNotifier(
    const ProgressIdle(),
  );

  @override
  ProgressBarState get refreshProgress => refreshProgressNotifier.value;

  @override
  set refreshProgress(ProgressBarState value) =>
      refreshProgressNotifier.value = value;

  @override
  final Map<String, AppPageError> appPageErrors = <String, AppPageError>{};

  @override
  final Set<String> detailPageAutoChecksInFlight = <String>{};

  @override
  final Map<String, DateTime> lastDetailPageAutoCheckStartedAt =
      <String, DateTime>{};

  @override
  final Map<String, Timer> deferredObtainiumTimers = <String, Timer>{};

  @override
  final Map<String, AppInMemory> deferredObtainiumSnapshots =
      <String, AppInMemory>{};

  @override
  final Map<String, Timer> thirdPartyInstallIndicatorTimers = <String, Timer>{};

  @override
  bool loadingApps = false;

  @override
  bool isForeground = true;

  @override
  int appsListRevision = 1;

  @override
  int get pendingUpdateCount => findExistingUpdates(
    installedOnly: true,
    excludeOnDemandOnly: true,
    includeVersionOrderUncertain: true,
  ).length;

  @override
  Iterable<AppInMemory> getAppValues() => apps.values;

  @override
  void notify() => notifyListeners();

  @override
  void markAppsChanged() {
    appsListRevision += 1;
  }

  @override
  Future<void> waitForInitialLoad() => Future<void>.value();

  @override
  Future<void> waitForAppsToLoad() => Future<void>.value();

  @override
  void dispose() {
    refreshProgressNotifier.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

class _InMemoryAssetLoader extends AssetLoader {
  const _InMemoryAssetLoader(this.translations);

  final Map<String, dynamic> translations;

  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async {
    return translations;
  }
}

// ---------------------------------------------------------------------------
// Fonts and icons
// ---------------------------------------------------------------------------

Directory? _findMaterialFontsDirectory() {
  Directory current = File(Platform.resolvedExecutable).parent;
  for (int depth = 0; depth < 8; depth++) {
    for (final String relativePath in <String>[
      'cache/artifacts/material_fonts',
      'bin/cache/artifacts/material_fonts',
    ]) {
      final Directory candidateDir = Directory('${current.path}/$relativePath');
      if (candidateDir.existsSync()) {
        return candidateDir;
      }
    }
    final Directory parentDir = current.parent;
    if (parentDir.path == current.path) break;
    current = parentDir;
  }
  return null;
}

Future<void> _loadFontFamily(String family, List<File> files) async {
  final FontLoader loader = FontLoader(family);
  bool added = false;
  for (final File fontFile in files) {
    if (fontFile.existsSync()) {
      loader.addFont(
        Future<ByteData>.value(
          ByteData.sublistView(await fontFile.readAsBytes()),
        ),
      );
      added = true;
    }
  }
  if (added) await loader.load();
}

/// Loads real Roboto + Material Icons from the Flutter SDK cache, and a
/// monospace face for the version / certificate rows (Android uses Droid Sans
/// Mono; Consolas is the closest face available on the Windows host).
Future<void> loadRealFonts() async {
  final Directory? fontsDir = _findMaterialFontsDirectory();
  if (fontsDir == null) {
    throw StateError('Could not locate the Flutter material_fonts cache.');
  }
  final List<File> robotoFiles = <String>[
    'roboto-regular.ttf',
    'roboto-medium.ttf',
    'roboto-bold.ttf',
    'roboto-light.ttf',
    'roboto-thin.ttf',
    'roboto-black.ttf',
    'roboto-italic.ttf',
    'roboto-mediumitalic.ttf',
    'roboto-bolditalic.ttf',
    'roboto-lightitalic.ttf',
  ].map((String name) => File('${fontsDir.path}/$name')).toList();
  await _loadFontFamily('Roboto', robotoFiles);
  await _loadFontFamily('sans-serif', robotoFiles);
  final String windowsFonts =
      '${Platform.environment['WINDIR'] ?? r'C:\Windows'}\\Fonts';
  final List<File> monoFiles = <File>[
    File('$windowsFonts\\consola.ttf'),
    File('$windowsFonts\\consolab.ttf'),
  ];
  await _loadFontFamily(
    'monospace',
    monoFiles.any((File file) => file.existsSync())
        ? monoFiles
        : <File>[robotoFiles.first],
  );
  // Load Segoe UI & Segoe UI Emoji as fallbacks so Unicode arrows (→) and
  // release-note emojis render cleanly instead of missing-glyph boxes.
  await _loadFontFamily('Segoe UI', <File>[
    File('$windowsFonts\\segoeui.ttf'),
    File('$windowsFonts\\segoeuib.ttf'),
  ]);
  await _loadFontFamily('Segoe UI Emoji', <File>[
    File('$windowsFonts\\seguiemj.ttf'),
  ]);
  await _loadFontFamily('MaterialIcons', <File>[
    File('${fontsDir.path}/materialicons-regular.otf'),
  ]);
}

Future<Uint8List> _encodePng(ui.Picture picture, int dimension) async {
  final ui.Image image = await picture.toImage(dimension, dimension);
  final ByteData? pngBytes = await image.toByteData(
    format: ui.ImageByteFormat.png,
  );
  image.dispose();
  return pngBytes!.buffer.asUint8List();
}

void _paintCentredText(
  Canvas canvas,
  double dimension,
  String text,
  TextStyle style,
) {
  final TextPainter painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: dimension);
  painter.paint(
    canvas,
    Offset((dimension - painter.width) / 2, (dimension - painter.height) / 2),
  );
}

/// A circular launcher-style icon: [background] disc with a Material glyph or
/// short text in [foreground].
Future<Uint8List> circleIcon(
  Color background, {
  IconData? glyph,
  String? text,
  Color foreground = Colors.white,
  double glyphScale = 0.56,
  FontWeight textWeight = FontWeight.w700,
  double textScale = 0.42,
}) async {
  const double dimension = 192;
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  canvas.drawCircle(
    const Offset(dimension / 2, dimension / 2),
    dimension / 2,
    Paint()..color = background,
  );
  if (glyph != null) {
    _paintCentredText(
      canvas,
      dimension,
      String.fromCharCode(glyph.codePoint),
      TextStyle(
        fontFamily: glyph.fontFamily ?? 'MaterialIcons',
        package: glyph.fontPackage,
        fontSize: dimension * glyphScale,
        color: foreground,
      ),
    );
  } else if (text != null) {
    _paintCentredText(
      canvas,
      dimension,
      text,
      TextStyle(
        fontFamily: 'Roboto',
        fontSize: dimension * textScale,
        fontWeight: textWeight,
        height: 1.0,
        color: foreground,
      ),
    );
  }
  return _encodePng(recorder.endRecording(), dimension.toInt());
}

/// Prepares an Android launcher icon from raw encoded PNG/WebP bytes.
///
/// Icons that already have transparent corners (e.g. round launcher icons like
/// AdAway/VLC or squircle icons like Wa Enhancer) keep their exact native shape
/// with zero white halo or re-clipping. Full-bleed opaque square icons (e.g.
/// Google Play listings) are cleanly masked into an Android circle.
Future<Uint8List> _prepareLauncherIcon(Uint8List bytes) async {
  final ui.Codec codec = await ui.instantiateImageCodec(bytes);
  final ui.Image source = (await codec.getNextFrame()).image;
  final ByteData? rgba = await source.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  bool hasTransparentCorners = false;
  if (rgba != null && source.width >= 4 && source.height >= 4) {
    final int w = source.width;
    final int h = source.height;
    int alphaAt(int x, int y) => rgba.getUint8((y * w + x) * 4 + 3);
    hasTransparentCorners =
        alphaAt(1, 1) < 200 ||
        alphaAt(w - 2, 1) < 200 ||
        alphaAt(1, h - 2) < 200 ||
        alphaAt(w - 2, h - 2) < 200;
  }

  const double dimension = 192;
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  if (!hasTransparentCorners) {
    canvas.clipPath(
      Path()..addOval(const Rect.fromLTWH(0, 0, dimension, dimension)),
    );
  }
  canvas.drawImageRect(
    source,
    Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
    const Rect.fromLTWH(0, 0, dimension, dimension),
    Paint()..filterQuality = FilterQuality.high,
  );
  source.dispose();
  return _encodePng(recorder.endRecording(), dimension.toInt());
}

/// Clips a square asset to a disc, as Android's launcher mask does.
Future<Uint8List> _circleClippedAsset(
  String assetPath, {
  Color? background,
}) async {
  final ByteData data = await rootBundle.load(assetPath);
  final ui.Codec codec = await ui.instantiateImageCodec(
    data.buffer.asUint8List(),
  );
  final ui.Image source = (await codec.getNextFrame()).image;
  const double dimension = 192;
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  canvas.clipPath(
    Path()..addOval(const Rect.fromLTWH(0, 0, dimension, dimension)),
  );
  if (background != null) {
    canvas.drawPaint(Paint()..color = background);
  }
  canvas.drawImageRect(
    source,
    Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
    const Rect.fromLTWH(0, 0, dimension, dimension),
    Paint()..filterQuality = FilterQuality.high,
  );
  source.dispose();
  return _encodePng(recorder.endRecording(), dimension.toInt());
}

Directory? _resolveExternalIconsDir() {
  final List<String> candidates = <String>[
    if (requestedIconsDir.isNotEmpty) requestedIconsDir,
    '${Directory.current.parent.path}/localdocs/ObtainX/screenshot_icons',
  ];
  for (final String path in candidates) {
    final Directory dir = Directory(path);
    if (dir.existsSync()) return dir;
  }
  return null;
}

Future<Map<String, Uint8List>> buildDemoIcons() async {
  final Uint8List remember = await _circleClippedAsset(
    'assets/graphics/logo_remember.png',
  );
  final Uint8List filePipe = await _circleClippedAsset(
    'assets/graphics/logo_filepipe.png',
  );
  final Uint8List obtainx = await _circleClippedAsset(
    'assets/graphics/icon_small.png',
    background: Colors.white,
  );
  final Map<String, Uint8List> result = <String, Uint8List>{
    'dev.bikram.remember.gh': remember,
    'dev.bikram.filepipe.gh': filePipe,
    'dev.imranr.obtainium': obtainx,
    'dev.bikram.obtainx': obtainx,
    'dev.bikram.obtainx.debug': obtainx,
    '_generic': await circleIcon(
      const Color(0xFF607D8B),
      glyph: Icons.android_rounded,
    ),
  };

  final Directory? externalIconsDir = _resolveExternalIconsDir();
  if (externalIconsDir != null) {
    for (final FileSystemEntity entity in externalIconsDir.listSync()) {
      if (entity is! File) continue;
      final String fileName = entity.uri.pathSegments.last;
      if (fileName.startsWith('_')) continue;
      final Match? match = RegExp(
        r'^(.+)\.(png|webp|jpe?g)$',
        caseSensitive: false,
      ).firstMatch(fileName);
      if (match == null) continue;
      final String packageName = match.group(1)!;
      final Uint8List rawBytes = await entity.readAsBytes();
      result[packageName] = await _prepareLauncherIcon(rawBytes);
    }
  } else {
    throw StateError(
      'Real app icons directory not found. Pass '
      '--dart-define=SCREENSHOT_ICONS_DIR=<path> or place PNGs in '
      '../localdocs/ObtainX/screenshot_icons.',
    );
  }

  return result;
}

// ---------------------------------------------------------------------------
// Demo data
// ---------------------------------------------------------------------------

DemoApp demoRemember({
  String installed = '1.1.8',
  String latest = 'v1.1.9',
  DateTime? release,
  List<String> categories = const <String>['Fdroid', 'Productivity'],
  DateTime? lastCheck,
  double? downloadProgress,
  int? downloadTotalBytes,
  Map<String, dynamic> extraAdditionalSettings = const <String, dynamic>{},
}) => DemoApp(
  id: 'dev.bikram.remember.gh',
  name: 'Remember',
  author: 'bikram-agarwal',
  url: 'https://github.com/bikram-agarwal/Remember',
  installed: installed,
  latest: latest,
  release: release ?? demoDate(7, 13, 14, 51),
  changeLog: 'Material 3 Expressive editor polish and reminder fixes.',
  categories: categories,
  apkCount: 2,
  apkSizeMb: 8,
  lastCheck: lastCheck,
  verifiedBuild: true,
  malwareClean: true,
  downloadProgress: downloadProgress,
  downloadTotalBytes: downloadTotalBytes,
  extraAdditionalSettings: extraAdditionalSettings,
);

DemoApp demoFilePipe({
  String installed = '3.9.0',
  String latest = 'v3.9.1',
  DateTime? release,
  List<String> categories = const <String>['Fdroid', 'Productivity'],
  DateTime? lastCheck,
  int apkSizeMb = 7,
}) => DemoApp(
  id: 'dev.bikram.filepipe.gh',
  name: 'FilePipe',
  author: 'bikram-agarwal',
  url: 'https://github.com/bikram-agarwal/FilePipe',
  installed: installed,
  latest: latest,
  release: release ?? demoDate(7, 14),
  changeLog: 'Material 3 Expressive rules polish and reliability fixes.',
  categories: categories,
  apkCount: 2,
  apkSizeMb: apkSizeMb,
  lastCheck: lastCheck,
  verifiedBuild: true,
  malwareClean: true,
);

DemoApp demoVlc({
  String installed = '3.7.2 Beta 1',
  String? latest,
  int? apkSizeMb,
  String? apkFileName,
  DateTime? lastCheck,
}) => DemoApp(
  id: 'org.videolan.vlc',
  name: 'VLC',
  author: 'F-Droid official',
  url: 'https://f-droid.org/packages/org.videolan.vlc',
  installed: installed,
  latest: latest ?? installed,
  changeLog: 'https://code.videolan.org/videolan/vlc-android/-/tags',
  categories: const <String>['Entertainment'],
  apkSizeMb: apkSizeMb,
  apkFileName: apkFileName,
  lastCheck: lastCheck,
);

final DemoApp demoAuroraStoreNotInstalled = DemoApp(
  id: 'com.aurora.store',
  name: 'Aurora Store',
  author: 'AuroraOSS',
  url: 'https://gitlab.com/AuroraOSS/AuroraStore',
  latest: '4.7.4',
  release: demoDate(5, 13),
  categories: const <String>['Modifiers'],
);

const DemoApp demoInstallerX = DemoApp(
  id: 'com.rosan.installer.x.revived',
  name: 'InstallerX Revived',
  author: 'wxxsfxyzm',
  url: 'https://github.com/wxxsfxyzm/InstallerX-Revived',
  installed: '26.07.a048293',
  // Clearly newer so the row shows an update, not "order uncertain".
  latest: 'v26.08.0',
  categories: <String>['App Managers', 'Bad Versioning', 'Root', 'Verified'],
);

const DemoApp demoAppManager = DemoApp(
  id: 'io.github.muntashirakon.AppManager',
  name: 'App Manager',
  author: 'MuntashirAkon',
  url: 'https://github.com/MuntashirAkon/AppManager',
  installed: '4.0.5',
  latest: 'v4.0.5',
  categories: <String>['App Managers', 'Verified'],
);

const List<String> demoFillerNames = <String>[
  'Aves',
  'Breezy Weather',
  'Catima',
  'Droid-ify',
  'Element',
  'Fossify Gallery',
  'Fossify Clock',
  'Gadgetbridge',
  'Heliboard',
  'Immich',
  'Jellyfin',
  'K-9 Mail',
  'Librera',
  'Mihon',
  'NewPipe',
  'Nextcloud',
  'OsmAnd',
  'Pano Scrobbler',
  'Quillpad',
  'Read You',
  'Seal',
  'Shizuku',
  'Signal',
  'Syncthing',
  'Termux',
  'Tusky',
  'Untracker',
  'VLC Remote',
  'Weechat',
  'Xtra',
  'Yubico Authenticator',
  'Zapp',
];

/// Apps for collapsed groups (only their count is visible).
List<DemoApp> demoFillerApps(
  String source,
  int count, {
  int offset = 0,
  bool installed = true,
  bool hasUpdate = false,
  String author = '',
  List<String> categories = const <String>[],
}) {
  return List<DemoApp>.generate(count, (int index) {
    final int nameIndex = (offset + index) % demoFillerNames.length;
    final String name = demoFillerNames[nameIndex];
    final String slug = name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
    final String packageId = 'demo.$source.$slug${offset + index}'
        .toLowerCase();
    final String url = switch (source) {
      'APKPure' => 'https://apkpure.com/$slug/$packageId',
      'GitHub' => 'https://github.com/demo-$slug/$slug',
      'GitLab' => 'https://gitlab.com/demo-$slug/$slug',
      'IzzyOnDroid' => 'https://apt.izzysoft.de/fdroid/index/apk/$packageId',
      'APKMirror' => 'https://www.apkmirror.com/apk/google-inc/$slug/',
      _ => 'https://f-droid.org/packages/$packageId',
    };
    return DemoApp(
      id: packageId,
      name: name,
      author: author.isNotEmpty ? author : 'demo-$slug',
      url: url,
      installed: installed ? '2.${index % 9}.0' : null,
      latest: hasUpdate ? '2.${index % 9}.1' : '2.${index % 9}.0',
      // Recent, so Update health doesn't flag them (stale = 180+ days).
      release: demoDate(8 + (index % 3), 1 + (index % 27)),
      categories: categories,
    );
  });
}

/// 53 Google apps (the "Google" folder). Exactly 10 are installed and carry a
/// category from the 11_folders rule (App Managers/Entertainment/System/Theme,
/// none of Bad Versioning/Root), so that rule reports "matches 10 app(s)".
List<DemoApp> demoGoogleApps() {
  const List<String> googleNames = <String>[
    'Android Auto',
    'Android System WebView',
    'Calculator',
    'Calendar',
    'Camera',
    'Chrome',
    'Clock',
    'Contacts',
    'Drive',
    'Files',
    'Gemini',
    'Gmail',
    'Google',
    'Google Home',
    'Google Lens',
    'Google One',
    'Google Pay',
    'Google Photos',
    'Google Play Games',
    'Google TV',
    'Keep Notes',
    'Maps',
    'Meet',
    'Messages',
    'News',
    'Phone',
    'Photos',
    'Pixel Launcher',
    'Pixel Tips',
    'Podcasts',
    'Recorder',
    'Safety',
    'Settings Services',
    'Sheets',
    'Slides',
    'Snapseed',
    'Sound Amplifier',
    'Speech Services',
    'Tasks',
    'Translate',
    'Voice',
    'Wallet',
    'Wallpapers',
    'Wear OS',
    'YouTube',
    'YouTube Music',
    'Docs',
    'Find Hub',
    'Fitbit',
    'Gboard',
    'Assistant',
    'Authenticator',
    'Digital Wellbeing',
  ];
  return List<DemoApp>.generate(googleNames.length, (int index) {
    final String name = googleNames[index];
    final String slug = name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
    final List<String> categories = index < 10
        ? <String>[
            const <String>[
              'System',
              'Entertainment',
              'Theme',
              'App Managers',
            ][index % 4],
          ]
        : index < 14
        ? const <String>['System', 'Root']
        : const <String>[];
    return DemoApp(
      id: 'com.google.android.demo.$slug',
      name: name,
      author: 'Google LLC',
      folderIds: const <String>['folder_google'],
      url: 'https://www.apkmirror.com/apk/google-inc/$slug/',
      installed: index < 40 ? '1.${index % 7}.0' : null,
      latest: index < 3 ? '1.${index % 7}.1' : '1.${index % 7}.0',
      release: demoDate(8 + (index % 3), 1 + (index % 27)),
      categories: categories,
    );
  });
}

final AppFolder demoGoogleFolderAuthorOnly = AppFolder(
  id: 'folder_google',
  name: 'Google',
  criteria: FolderCriteria(author: const FolderTextCriterion(query: 'Google')),
);

final AppFolder demoGoogleFolderFullRule = AppFolder(
  id: 'folder_google',
  name: 'Google',
  criteria: FolderCriteria(
    author: const FolderTextCriterion(query: 'Google'),
    includedCategories: const <String>{
      'App Managers',
      'Entertainment',
      'System',
      'Theme',
    },
    excludedCategories: const <String>{'Bad Versioning'},
    installedIntent: FolderConditionIntent.include,
  ),
);

List<DeviceApp> demoPhoneDeviceApps() {
  const List<DeviceApp> visible = <DeviceApp>[
    DeviceApp('com.onepassword.android', '1Password'),
    DeviceApp('com.tplink.aginet', 'Aginet'),
    DeviceApp('com.maxpatchs.aivy', 'Aivy icons'),
    DeviceApp('com.bandot.alexis.minimal.iconpack', 'Alexis'),
    DeviceApp('com.amazon.mp3', 'Amazon Music'),
    DeviceApp('com.americanexpress.android.acctsvcs.us', 'Amex'),
    DeviceApp('com.maxpatchs.ango', 'Ango icons'),
    DeviceApp('org.chromium.webapk.a88ef60f112e1dcbf_v2', 'APKMirror'),
    DeviceApp('com.anod.appwatcher', 'App Watcher'),
    DeviceApp('com.appsales', 'AppSales'),
  ];
  // 155 more user apps that sort after "AppSales" (only the count is visible).
  final List<DeviceApp> rest = List<DeviceApp>.generate(155, (int index) {
    final String name = demoFillerNames[index % demoFillerNames.length];
    return DeviceApp(
      'demo.device.${name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '')}$index',
      '$name ${index ~/ demoFillerNames.length + 1}',
    );
  });
  return <DeviceApp>[...visible, ...rest];
}

const List<DeviceApp> demoTabletDeviceApps = <DeviceApp>[
  DeviceApp('io.github.muntashirakon.AppManager', 'App Manager'),
  DeviceApp('dev.bikram.filepipe.gh', 'FilePipe'),
  DeviceApp('com.mixplorer', 'MiXplorer'),
  DeviceApp('dev.imranr.obtainium', 'Obtainium'),
  DeviceApp('dev.bikram.obtainx.debug', 'ObtainX Debug'),
  DeviceApp('dev.bikram.remember.gh', 'Remember'),
  DeviceApp('org.videolan.vlc', 'VLC'),
];

/// View options common to the maintainer's setup (group by tracked source,
/// updates and non-installed apps grouped separately, category stripes).
Map<String, Object> demoViewPrefs({
  bool categoriesBadge = false,
  SortColumnSettings sort = SortColumnSettings.releaseDate,
  SortOrderSettings order = SortOrderSettings.descending,
  bool groupUpdates = true,
  bool groupNonInstalled = true,
  bool groupTrackOnly = false,
  List<String> collapsed = const <String>[],
}) => <String, Object>{
  'showAppTypeBadge': true,
  'showTrackedStoreBadge': true,
  'showCategoriesBadge': categoriesBadge,
  'showAuthorBadge': true,
  'showVersionBadge': true,
  'sortColumn': sort.index,
  'sortOrder': order.index,
  'groupBy': AppsListGroupBy.source.name,
  'groupUpdatesSeparately': groupUpdates,
  'groupNonInstalledSeparately': groupNonInstalled,
  'groupTrackOnlySeparately': groupTrackOnly,
  'pinUpdates': true,
  'buryNonInstalled': true,
  'showFolderedAppsOnMainPage': false,
  'collapsedGroups': collapsed,
};

// ---------------------------------------------------------------------------
// Theme (mirrors main.dart's _resolveThemeSchemes + _buildAppThemeData)
// ---------------------------------------------------------------------------

ThemeData _appThemeFor(ColorScheme scheme) {
  final ThemeData base = buildObtainiumTheme(scheme, 'Roboto');
  final double focusAlpha = scheme.brightness == Brightness.dark ? 0.24 : 0.12;
  const List<String> fallbacks = <String>['Segoe UI', 'Segoe UI Emoji'];
  TextStyle? withFallback(TextStyle? style) =>
      style?.copyWith(fontFamilyFallback: fallbacks);
  TextTheme applyFallbacks(TextTheme theme) => theme.copyWith(
    displayLarge: withFallback(theme.displayLarge),
    displayMedium: withFallback(theme.displayMedium),
    displaySmall: withFallback(theme.displaySmall),
    headlineLarge: withFallback(theme.headlineLarge),
    headlineMedium: withFallback(theme.headlineMedium),
    headlineSmall: withFallback(theme.headlineSmall),
    titleLarge: withFallback(theme.titleLarge),
    titleMedium: withFallback(theme.titleMedium),
    titleSmall: withFallback(theme.titleSmall),
    bodyLarge: withFallback(theme.bodyLarge),
    bodyMedium: withFallback(theme.bodyMedium),
    bodySmall: withFallback(theme.bodySmall),
    labelLarge: withFallback(theme.labelLarge),
    labelMedium: withFallback(theme.labelMedium),
    labelSmall: withFallback(theme.labelSmall),
  );
  return base.copyWith(
    textTheme: applyFallbacks(base.textTheme),
    primaryTextTheme: applyFallbacks(base.primaryTextTheme),
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    cardColor: scheme.surfaceContainer,
    focusColor: scheme.primary.withValues(alpha: focusAlpha),
    segmentedButtonTheme: appSegmentedButtonTheme(scheme),
    switchTheme: appSwitchTheme(scheme),
    dialogTheme: appDialogTheme().copyWith(shape: base.dialogTheme.shape),
    textButtonTheme: TextButtonThemeData(
      style: appTextButtonTheme().style!.merge(base.textButtonTheme.style),
    ),
  );
}

({ThemeData light, ThemeData dark}) _buildThemes(SettingsProvider settings) {
  // "Material You" shots: the OS hands the app a wallpaper-derived scheme.
  final ColorScheme lightDynamic = ColorScheme.fromSeed(
    seedColor: wallpaperOlive,
  );
  final ColorScheme darkDynamic = ColorScheme.fromSeed(
    seedColor: wallpaperOlive,
    brightness: Brightness.dark,
  );
  ColorScheme schemeFor(Brightness brightness) {
    final bool dark = brightness == Brightness.dark;
    ColorScheme scheme = colorSchemeForAccentSettings(
      brightness: brightness,
      accentSource: settings.appAccentColorSource,
      paletteStyle: settings.appThemePaletteStyle,
      lightDynamic: lightDynamic,
      darkDynamic: darkDynamic,
      activeCustomSeedHex: settings.activeCustomSeedHex,
    );
    scheme = scheme.boostSurfaceContainersTowardPrimary(
      darkTheme: dark,
      useGradient: settings.useGradientBackground,
      shadingIntensity: settings.shadingIntensity,
    );
    if (settings.appAccentColorSource != AppAccentColorSource.materialYou) {
      scheme = scheme.boostContainersForSeedThemes(darkTheme: dark);
    }
    if (dark && settings.useBlackTheme) {
      scheme = scheme.withPureBlackBackgrounds();
    }
    return scheme;
  }

  final ColorScheme light = schemeFor(Brightness.light);
  final ColorScheme dark = schemeFor(Brightness.dark);
  // Same slot logic as main.dart: a forced theme fills both MaterialApp slots.
  final ColorScheme themeSlot = settings.theme == ThemeSettings.dark
      ? dark
      : light;
  final ColorScheme darkSlot = settings.theme == ThemeSettings.light
      ? light
      : dark;
  return (light: _appThemeFor(themeSlot), dark: _appThemeFor(darkSlot));
}

PackageInfoImpl _packageInfo(String packageName, String versionName) {
  return PackageInfoImpl(<String, dynamic>{
    'packageName': packageName,
    'versionName': versionName,
    'versionCode': 1000,
    'longRevisionCode': 1000,
    'installLocation': 0,
    'firstInstallTime': DateTime.utc(2025, 11, 10).millisecondsSinceEpoch,
    'lastUpdateTime': DateTime.utc(2026, 3, 18).millisecondsSinceEpoch,
    'applicationInfo': <String, dynamic>{
      'packageName': packageName,
      'compatibleWidthLimitDp': 0,
      'dataDir': '/data/user/0/$packageName',
      'descriptionRes': 0,
      'enabled': true,
      'flags': 0,
      'largestWidthLimitDp': 0,
      'processName': packageName,
      'publicSourceDir': '/data/app/$packageName-1/base.apk',
      'requiresSmallestWidthDp': 0,
      'sourceDir': '/data/app/$packageName-1/base.apk',
      'targetSdkVersion': 36,
      'theme': 0,
      'uiOptions': 0,
      'uid': 10200,
    },
  });
}

// ---------------------------------------------------------------------------
// Harness controller
// ---------------------------------------------------------------------------

class ScreenshotHarness {
  ScreenshotHarness()
    : binding = TestWidgetsFlutterBinding.ensureInitialized(),
      requestedShots = requestedShotsCsv
          .split(',')
          .map(
            (String rawShot) =>
                rawShot.trim().replaceAll(RegExp(r'\.(png|jpe?g|webp)$'), ''),
          )
          .where((String trimmedShot) => trimmedShot.isNotEmpty)
          .toSet();

  final TestWidgetsFlutterBinding binding;
  final Set<String> requestedShots;

  late Map<String, dynamic> englishTranslations;
  late Map<String, Uint8List> icons;
  late Directory tempStorageDir;
  List<DeviceApp> activeDeviceApps = const <DeviceApp>[];

  bool shouldRunShot(String shotName, {required bool isTablet}) {
    if (!captureScreenshotsEnabled) return false;
    if (requestedShots.isNotEmpty) return requestedShots.contains(shotName);
    return switch (requestedFormFactor) {
      'phone' => !isTablet,
      'tablet' => isTablet,
      'tablet10' => false,
      _ => true,
    };
  }

  Uint8List iconFor(String key) => icons[key] ?? icons['_generic']!;

  void registerLifecycleHooks() {
    setUpAll(() async {
      if (!captureScreenshotsEnabled) return;
      await binding.runAsync(() async {
        await loadRealFonts();
        tempStorageDir = await Directory.systemTemp.createTemp(
          'obtainx_screenshots_',
        );
        englishTranslations = (await const RootBundleAssetLoader().load(
          localeDir,
          fallbackLocale,
        ))!;
        icons = await buildDemoIcons();
      });
      Localization.load(
        fallbackLocale,
        translations: Translations(englishTranslations),
      );
      setAppLocale(fallbackLocale);
      setSystemDateOrder('mdy');
    });

    tearDownAll(() async {
      ExternalInstallerBridge.listTargetsOverrideForTesting = null;
      AddAppPage.searchOverrideForTesting = null;
      if (captureScreenshotsEnabled) {
        await binding.runAsync(() async {
          if (tempStorageDir.existsSync()) {
            await tempStorageDir.delete(recursive: true);
          }
        });
      }
    });
  }

  void _installPlatformChannelMocks(ScreenshotScene scene) {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    for (final String channel in <String>[
      'com.llfbandit.app_links/messages',
      'com.llfbandit.app_links/events',
      'dev.imranr.obtainium/share',
      'dev.imranr.obtainium/shortcuts',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (MethodCall call) async => null,
      );
    }
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => tempStorageDir.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.imranr.obtainium/storage'),
      (MethodCall call) async =>
          call.method == 'hasPersistedDocumentTreePermission' ? true : null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('io.alexrintt.plugins/sharedstorage/documentfile'),
      (MethodCall call) async =>
          <String>['canRead', 'canWrite', 'exists'].contains(call.method)
          ? true
          : null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/device_info'),
      (MethodCall call) async => <String, dynamic>{
        'version': <String, dynamic>{
          'baseOS': '',
          'codename': 'REL',
          'incremental': '123456',
          'previewSdkInt': 0,
          'release': '16',
          'sdkInt': 36,
          'securityPatch': '2026-07-01',
        },
        'board': 'husky',
        'bootloader': 'ripcurrent',
        'brand': 'google',
        'device': 'husky',
        'display': 'BP2A.250705.008',
        'fingerprint': 'google/husky/husky:16/BP2A/123:user/release-keys',
        'hardware': 'tensor',
        'host': 'abfarm',
        'id': 'BP2A.250705.008',
        'manufacturer': 'Google',
        'model': 'Pixel 8 Pro',
        'product': 'husky',
        'name': 'husky',
        'supported32BitAbis': <String>[],
        'supported64BitAbis': <String>['arm64-v8a'],
        'supportedAbis': <String>['arm64-v8a'],
        'tags': 'release-keys',
        'time': 1751328000000,
        'type': 'user',
        'isPhysicalDevice': true,
        'freeDiskSize': 64 * 1024 * 1024 * 1024,
        'totalDiskSize': 128 * 1024 * 1024 * 1024,
        'systemFeatures': <String>[],
        'serialNumber': 'unknown',
        'isLowRamDevice': false,
        'physicalRamSize': 12288,
        'availableRamSize': 6144,
      },
    );
    final List<Uint8List> signingCerts =
        scene.signingCerts ??
        <Uint8List>[
          Uint8List.fromList(utf8.encode('bikram-agarwal release key')),
        ];
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.imranr.obtainium/device_apps'),
      (MethodCall call) async {
        switch (call.method) {
          case 'uses24HourFormat':
            return scene.use24HourClock;
          case 'dateFormatOrder':
            return 'mdy';
          case 'getSigningCertificates':
            return <String, dynamic>{
              'hasMultipleSigners': signingCerts.length > 1,
              'signatures': signingCerts,
            };
          case 'getInstalledAppsLight':
            return activeDeviceApps
                .map(
                  (DeviceApp app) => <String, dynamic>{
                    'packageName': app.packageName,
                    'label': app.label,
                    'isSystem': false,
                    'sourceDir': '/data/app/${app.packageName}/base.apk',
                  },
                )
                .toList();
          case 'getAppIcon':
            final Map<dynamic, dynamic> iconArgs =
                call.arguments as Map<dynamic, dynamic>;
            return iconFor(iconArgs['packageName']?.toString() ?? '');
          case 'getApplicationLabels':
            return <String, String>{};
          default:
            return null;
        }
      },
    );

    InstallerTarget target(String package, String activity, String label) =>
        InstallerTarget(
          package: package,
          activity: activity,
          activityLabel: label,
          label: switch (package) {
            'io.github.muntashirakon.AppManager' => 'App Manager',
            'com.rosan.installer.x.revived' => 'InstallerX Revived',
            'com.mixplorer' => 'MiXplorer',
            _ => 'Package installer',
          },
          icon: iconFor(package),
        );
    const String appManager = 'io.github.muntashirakon.AppManager';
    ExternalInstallerBridge.listTargetsOverrideForTesting = () async =>
        <InstallerTarget>[
          target(
            appManager,
            '$appManager.apk.installer.PackageInstallerActivity',
            'Install',
          ),
          target(
            appManager,
            '$appManager.details.AppDetailsActivity',
            'App info',
          ),
          target(appManager, '$appManager.fm.FmActivity', 'Explore'),
          target(
            appManager,
            '$appManager.intercept.ActivityInterceptor',
            'Interceptor',
          ),
          target(
            appManager,
            '$appManager.details.manifest.ManifestViewerActivity',
            'Manifest viewer',
          ),
          target(appManager, '$appManager.scanner.ScannerActivity', 'Scanner'),
          target(
            'com.rosan.installer.x.revived',
            'com.rosan.installer.ui.activity.InstallerActivity',
            'Install',
          ),
          target(
            'com.mixplorer',
            'com.mixplorer.activities.InstallActivity',
            'Package Installer',
          ),
          target(
            'com.google.android.packageinstaller',
            'com.android.packageinstaller.InstallStart',
            'Package installer',
          ),
        ];
  }

  AppInMemory toAppInMemory(DemoApp demo) {
    final String? effectiveAttestationStatus =
        demo.attestationStatus ??
        (demo.verifiedBuild ? githubAttestationStatusVerified : null);
    final App model = App(
      id: demo.id,
      url: demo.url,
      author: demo.author,
      name: demo.name,
      installedVersion: demo.installed,
      latestVersion: demo.latest,
      apkUrls: List<MapEntry<String, String>>.generate(
        demo.apkCount,
        (int index) => MapEntry<String, String>(
          demo.apkCount == 1 && demo.apkFileName != null
              ? demo.apkFileName!
              : '${demo.name}-${demo.latest}-${<String>['arm64-v8a', 'armeabi-v7a', 'x86_64'][index % 3]}.apk',
          '${demo.url}/releases/download/${demo.latest}/${demo.name}-$index.apk',
        ),
      ),
      preferredApkIndex: 0,
      additionalSettings: <String, dynamic>{
        'versionDetection': 'standard',
        if (demo.verifiedBuild)
          GitHub.buildVerificationModeKey: GitHub.buildVerificationAudit,
        if (demo.folderIds.isNotEmpty) 'folderIds': demo.folderIds,
        ...demo.extraAdditionalSettings,
      },
      lastUpdateCheck: demo.lastCheck ?? demoDate(7, 18, 15, 47),
      releaseDate: demo.release,
      changeLog: demo.changeLog,
      categories: demo.categories,
      apkSizeBytes: demo.apkSizeMb == null ? null : demo.apkSizeMb! << 20,
      latestAttestationStatus: effectiveAttestationStatus,
      latestMalwareScanStatus: demo.malwareClean
          ? malwareScanStatusClean
          : null,
    );
    final PackageInfoImpl? pkgInfo = demo.installed == null
        ? null
        : _packageInfo(demo.id, demo.installed!.replaceFirst('v', ''));
    if (demo.confirmedInstallReceipt && pkgInfo != null) {
      model.additionalSettings[observedPackageIdKey] = pkgInfo.packageName;
      model.additionalSettings[observedVersionNameKey] = pkgInfo.versionName;
      model.additionalSettings[observedVersionCodeKey] = pkgInfo.versionCode;
      model.additionalSettings[confirmedInstallReleaseKey] =
          InstallReleaseSnapshot.fromApp(model).withPackage(pkgInfo).toJson();
    }
    final AppInMemory entry = AppInMemory(
      model,
      demo.downloadProgress,
      pkgInfo,
      iconFor(demo.id),
    );
    if (demo.downloadTotalBytes != null) {
      entry.downloadTotalBytes = demo.downloadTotalBytes;
    }
    return entry;
  }

  Future<({SettingsProvider settings, GlobalKey repaintKey})> mountScene(
    WidgetTester tester,
    ScreenshotScene scene, {
    Widget? home,
  }) async {
    _installPlatformChannelMocks(scene);
    activeDeviceApps = scene.deviceApps;

    final double pixelRatio = scene.isTablet
        ? tabletPixelRatio
        : phonePixelRatio;
    final EdgeInsets systemBars = scene.isTablet
        ? tabletSystemBars
        : phoneSystemBars;
    tester.view.devicePixelRatio = pixelRatio;
    tester.view.physicalSize = scene.isTablet
        ? tabletPhysicalSize
        : phonePhysicalSize;
    tester.view.padding = FakeViewPadding(
      top: systemBars.top * pixelRatio,
      bottom: systemBars.bottom * pixelRatio,
    );
    tester.view.viewPadding = FakeViewPadding(
      top: systemBars.top * pixelRatio,
      bottom: systemBars.bottom * pixelRatio,
    );
    // Simulate Android gesture navigation so edge-to-edge bottom bars (e.g.
    // AppPage's action bar) extend cleanly to the bottom edge instead of
    // leaving a 3-button nav-bar gap below them.
    tester.view.systemGestureInsets = FakeViewPadding(
      top: systemBars.top * pixelRatio,
      bottom: systemBars.bottom * pixelRatio,
    );
    tester.platformDispatcher.textScaleFactorTestValue = scene.isTablet
        ? tabletTextScale
        : phoneTextScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    SharedPreferences.setMockInitialValues(<String, Object>{
      'firstRun': false,
      'welcomeShown': true,
      'checkOnStart': false,
      'theme': scene.theme.index,
      'appAccentColorSource': scene.accent.name,
      'useMaterialYou': scene.accent == AppAccentColorSource.materialYou,
      'activeCustomSeedHex': scene.customSeedHex ?? customDeepPurpleHex,
      'savedCustomSeedHexList': jsonEncode(<String>[customDeepPurpleHex]),
      'appThemePaletteStyle': AppThemePaletteStyle.tonalSpot.name,
      'useBlackTheme': scene.useBlackTheme,
      'useGradientBackground': true,
      'shadingIntensity': 1.0,
      'progressiveBlurEnabled': true,
      'reduceVisualEffects': false,
      // Update health is newer than the originals: with its stale-release /
      // stale-version checks off (0), no app is flagged and the list has no
      // "Update health (n)" footer (Aurora's real 05-13 release is >180 days).
      'showUpdateHealthIndicator': false,
      'updateHealthStaleReleaseDays': 0,
      'updateHealthStaleVersionDays': 0,
      GitHub.githubCredsKey: demoGithubCreds,
      GitHub.validatedPATFingerprintKey: GitHub.patFingerprint(
        demoGithubCreds,
      )!,
      ...demoViewPrefs(),
      ...scene.prefs,
      if (requestedLiquidGlass.toLowerCase() == 'true' ||
          requestedLiquidGlass.toLowerCase() == 'on')
        'liquidGlassEnabled': true
      else if (requestedLiquidGlass.toLowerCase() == 'false' ||
          requestedLiquidGlass.toLowerCase() == 'off')
        'liquidGlassEnabled': false,
    });

    final SettingsProvider settings = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    final LogsProvider logs = LogsProvider(runDefaultClear: false);
    final DemoAppsProvider apps = DemoAppsProvider(
      settingsProvider: settings,
      logs: logs,
      storageRoot: tempStorageDir,
    );
    settings.setCategories(<String, int>{
      for (final MapEntry<String, Color> entry
          in (scene.categoryColors ??
                  (scene.isTablet ? tabletCategoryColors : phoneCategoryColors))
              .entries)
        entry.key: entry.value.toARGB32(),
    }, appsProvider: apps);
    settings.appFolders = scene.folders;
    for (final DemoApp demo in scene.apps) {
      final AppInMemory entry = toAppInMemory(demo);
      apps.apps[entry.listingKey] = entry;
    }
    BulkScanCache.setCacheForTesting(
      scene.bulkScanCache ??
          <String, Map<String, String>>{
            'dev.bikram.remember.gh': <String, String>{
              'PlayStore': 'https://play.google.com/store/apps/details?id=dev.bikram.remember',
              'F-Droid': 'https://f-droid.org/packages/dev.bikram.remember',
            },
            'dev.bikram.filepipe.gh': <String, String>{
              'PlayStore': 'https://play.google.com/store/apps/details?id=dev.bikram.filepipe',
              'F-Droid': 'https://f-droid.org/packages/dev.bikram.filepipe',
            },
          },
    );
    final DemoUpdateHistoryProvider updateHistory = DemoUpdateHistoryProvider();
    addTearDown(apps.dispose);
    addTearDown(settings.dispose);
    addTearDown(updateHistory.dispose);

    final ({ThemeData light, ThemeData dark}) themes = _buildThemes(settings);
    final GlobalKey repaintKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: repaintKey,
        child: EasyLocalization(
          supportedLocales: supportedLocales
              .map((MapEntry<Locale, String> item) => item.key)
              .toList(),
          path: localeDir,
          fallbackLocale: fallbackLocale,
          startLocale: fallbackLocale,
          assetLoader: _InMemoryAssetLoader(englishTranslations),
          useOnlyLangCode: true,
          child: MultiProvider(
            providers: [
              ChangeNotifierProvider<AppsProvider>.value(value: apps),
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              ChangeNotifierProvider<UpdateHistoryProvider>.value(
                value: updateHistory,
              ),
              Provider<NotificationsProvider>.value(
                value: DemoNotificationsProvider(),
              ),
              Provider<LogsProvider>.value(value: logs),
            ],
            child: Builder(
              builder: (BuildContext context) => MaterialApp(
                title: 'ObtainX',
                scrollBehavior: const AppScrollBehavior(),
                localizationsDelegates: <LocalizationsDelegate<dynamic>>[
                  ...context.localizationDelegates,
                  ...GlobalMaterialLocalizations.delegates,
                ],
                supportedLocales: context.supportedLocales,
                locale: fallbackLocale,
                navigatorKey: globalNavigatorKey,
                scaffoldMessengerKey: scaffoldMessengerKey,
                debugShowCheckedModeBanner: false,
                themeAnimationDuration: Duration.zero,
                theme: themes.light,
                darkTheme: themes.dark,
                builder: (BuildContext innerContext, Widget? child) =>
                    DeviceDateOrderScope(
                      child: LegacyMaterialBridge(
                        child: AppUiScaler(
                          scale: settings.appUiScale,
                          child: child ?? const SizedBox.shrink(),
                        ),
                      ),
                    ),
                home: AppToastHost(child: home ?? HomePage(key: homePageKey)),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.runAsync(() async {
      final BuildContext? navContext = globalNavigatorKey.currentContext;
      if (navContext != null) {
        for (final Uint8List iconBytes in icons.values) {
          await precacheImage(MemoryImage(iconBytes), navContext);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pumpAndSettle();
    return (settings: settings, repaintKey: repaintKey);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
  }

  Future<void> tapText(
    WidgetTester tester,
    String text, {
    bool last = false,
  }) async {
    final Finder finder = find.text(text);
    expect(finder, findsWidgets, reason: 'No widget with text "$text"');
    await tester.tap(last ? finder.last : finder.first);
    await settle(tester);
  }

  /// Scrolls the accent swatch row to its end (as in the originals) and opens
  /// the colour panel from the trailing add/expand swatch.
  Future<void> openAccentColorPanel(WidgetTester tester) async {
    final Finder swatchRow = find.ancestor(
      of: find
          .byWidgetPredicate(
            (Widget widget) =>
                widget.runtimeType.toString() == '_AccentSourceSwatch',
          )
          .first,
      matching: find.byType(ListView),
    );
    await tester.drag(swatchRow.first, const Offset(-3000, 0));
    await settle(tester);
    await tester.tap(
      find.descendant(of: swatchRow.first, matching: find.byIcon(Icons.add)),
    );
    await settle(tester);
  }

  Future<void> capture(
    WidgetTester tester,
    GlobalKey repaintKey,
    String shotName, {
    required bool isTablet,
    bool keepFocus = false,
    bool settleAnimations = true,
    String subDirectory = '',
  }) async {
    if (!keepFocus) FocusManager.instance.primaryFocus?.unfocus();
    if (settleAnimations) {
      await settle(tester);
    } else {
      await tester.pump(const Duration(milliseconds: 350));
    }
    final RenderRepaintBoundary boundary =
        repaintKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(
        pixelRatio: isTablet ? tabletPixelRatio : phonePixelRatio,
      );
      final ByteData? byteData = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      image.dispose();
      final String outDirPath = requestedOutDir.isNotEmpty
          ? requestedOutDir
          : '${Directory.current.path}/build/screenshots_png';
      final Directory outDir = Directory(
        subDirectory.isEmpty ? outDirPath : '$outDirPath/$subDirectory',
      );
      if (!outDir.existsSync()) await outDir.create(recursive: true);
      await File('${outDir.path}/$shotName.png')
          .writeAsBytes(byteData!.buffer.asUint8List(), flush: true);
    });
  }

  /// Registers one screenshot test.
  void shot(
    String name,
    ScreenshotScene Function() sceneBuilder,
    Future<void> Function(WidgetTester tester) interact, {
    Widget Function()? home,
    bool keepFocus = false,
    bool settleAnimations = true,
  }) {
    testWidgets(name, (WidgetTester tester) async {
      final ScreenshotScene scene = sceneBuilder();
      if (!shouldRunShot(name, isTablet: scene.isTablet)) return;
      // flutter_test replaces every shadow with a hard black outline unless
      // this is off; it must be back on before the test ends (the framework
      // verifies painting debug flags are reset).
      debugDisableShadows = false;
      try {
        final mounted = await mountScene(tester, scene, home: home?.call());
        try {
          await interact(tester);
        } catch (_) {
          // Save what was on screen when a step failed (failed/<name>.png;
          // the capture script only converts top-level PNGs), then fail.
          await capture(
            tester,
            mounted.repaintKey,
            name,
            isTablet: scene.isTablet,
            keepFocus: true,
            settleAnimations: false,
            subDirectory: 'failed',
          );
          rethrow;
        }
        await capture(
          tester,
          mounted.repaintKey,
          name,
          isTablet: scene.isTablet,
          keepFocus: keepFocus,
          settleAnimations: settleAnimations,
        );
      } finally {
        AddAppPage.searchOverrideForTesting = null;
        debugDisableShadows = true;
      }
    });
  }
}
