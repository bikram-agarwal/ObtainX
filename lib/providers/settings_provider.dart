// Exposes functions used to save/load app settings

import 'dart:async';
import 'dart:convert';
import 'dart:math' show log;
import 'dart:ui' show PlatformDispatcher;

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/locale_resolution.dart';
import 'package:obtainium/main.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:obtainium/utils/update_health.dart';
import 'package:obtainium/widgets/app_toast.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_storage/shared_storage.dart' as saf;

/// Persisted rate-limit cooldown state for a single app in background checks.
class BgRateLimitBackoff {
  const BgRateLimitBackoff({required this.until, required this.attempts});

  final DateTime until;
  final int attempts;
}

String obtainiumTempId = 'bikram-agarwal_ObtainX_${GitHub().hosts[0]}';
String obtainiumId = 'dev.bikram.obtainx';
String obtainiumUrl = 'https://github.com/bikram-agarwal/ObtainX';
Color obtainiumThemeColor = const Color(0xFF6438B5);

// Cached mirror of [SettingsProvider.tactileFeedbackEnabled]. Haptic feedback fires
// from deep widget trees and providers alike, so the guarded helpers below read this
// cached flag instead of requiring a SettingsProvider instance at every call site.
// Kept in sync by SettingsProvider.initializeSettings and the setter.
bool _tactileFeedbackEnabled = true;

// Cached mirror of [SettingsProvider.globalApkFilterRegEx], for the release-
// filter checks (Needs attention, the "Filtered" chip) that run without a
// SettingsProvider instance. Kept in sync by initializeSettings and the setter.
String? _globalApkFilterRegExMirror;

// Cached mirror of [SettingsProvider.treatNewAssetSameVersionAsUpdate], read by
// pure version-decision helpers without a SettingsProvider instance.
bool _treatNewAssetSameVersionAsUpdateMirror = false;

const String treatNewAssetSameVersionAsUpdateKey =
    'treatNewAssetSameVersionAsUpdate';

bool get activeGlobalTreatNewAssetSameVersionAsUpdate =>
    _treatNewAssetSameVersionAsUpdateMirror;

@visibleForTesting
void setGlobalTreatNewAssetSameVersionAsUpdateForTesting(bool value) {
  _treatNewAssetSameVersionAsUpdateMirror = value;
}

/// Effective per-app setting: `'on'`/`true` enables, `'off'`/`false` disables,
/// and `''`/unset inherits [activeGlobalTreatNewAssetSameVersionAsUpdate].
bool effectiveTreatNewAssetSameVersionAsUpdate(
  Map<String, dynamic> additionalSettings, {
  bool? globalOverride,
}) {
  final dynamic raw = additionalSettings[treatNewAssetSameVersionAsUpdateKey];
  if (raw == true || raw == 'on') return true;
  if (raw == false || raw == 'off') return false;
  return globalOverride ?? _treatNewAssetSameVersionAsUpdateMirror;
}

/// [regEx] if it is set and compiles, else null. A stored global filter that
/// doesn't compile is ignored, rather than failing every update check.
String? usableApkFilterRegEx(String? regEx) {
  if (regEx == null || regEx.trim().isEmpty) return null;
  try {
    RegExp(regEx);
  } on FormatException {
    return null;
  }
  return regEx;
}

/// The global APK filter as the release-filter checks see it: set, and valid.
String? get activeGlobalApkFilterRegEx =>
    usableApkFilterRegEx(_globalApkFilterRegExMirror);

/// Whether the app's own APK filter is set. A blank value counts as unset:
/// saved apps always carry the key, so a plain null check would never let
/// the global filter apply.
bool appApkFilterRegExIsSet(Map<String, dynamic> additionalSettings) {
  final dynamic value = additionalSettings['apkFilterRegEx'];
  return value is String && value.trim().isNotEmpty;
}

void hapticSelection() {
  if (_tactileFeedbackEnabled) HapticFeedback.selectionClick();
}

void hapticLightImpact() {
  if (_tactileFeedbackEnabled) HapticFeedback.lightImpact();
}

void hapticMediumImpact() {
  if (_tactileFeedbackEnabled) HapticFeedback.mediumImpact();
}

/// User-picked SAF folders with a `warnIfInaccessible` toast, for the shared
/// access-warning plumbing in [SettingsProvider._showStorageAccessWarning].
/// The icons folder has no entry here - see [SettingsProvider.getIconsDir].
enum SafFolderKind { export, apkSave }

void hapticHeavyImpact() {
  if (_tactileFeedbackEnabled) HapticFeedback.heavyImpact();
}

void hapticVibrate() {
  if (_tactileFeedbackEnabled) HapticFeedback.vibrate();
}

enum ThemeSettings { system, light, dark }

enum SortColumnSettings {
  added,
  nameAuthor,
  authorName,
  releaseDate,
  lastUpdateCheck,
}

enum SortOrderSettings { ascending, descending }

enum AppsListGroupBy { none, category, source, appType, updateStatus }

enum AppsListLayout { list, grid }

// Append-only: legacy int prefs (`rightSwipeAction` / `leftSwipeAction`) map
// stored indexes onto this order, so new values go after `none`. Dropdowns
// sort alphabetically by localized label with `none` pinned last
// ([swipeActionsSortedByLocalizedLabel]).
enum SwipeAction {
  update,
  pin,
  appOptions,
  delete,
  open,
  appInfo,
  edit,
  none,
  openAppSource,
}

// Installer selection, converged with upstream Obtainium: same pref key
// (`installMethod`) and same values (these names). ObtainX drives it through the
// string [installerMode] getter/setter; the enum defines the shared vocabulary.
// [AppsListGroupBy] is ObtainX's grouping model — it too persists under
// upstream's `groupBy` key (its none/category/source names match upstream), with
// `appType` and `updateStatus` as ObtainX-only extras that Obtainium safely
// ignores.
// Append-only: the legacy int migration maps stored indexes onto this order, so
// `root` (upstream #3277) is index 4 even though upstream's enum puts it at 3.
// Values persist by name, so Obtainium backups carrying 'root' still match.
enum InstallerMode { system, shizuku, external, dhizuku, root }

/// What background work may run while a guard's condition (on Wi-Fi, on
/// charge) is unmet (upstream #3370). When the condition is met, the mode
/// doesn't matter.
///
/// ObtainX mapping of the old switches (v1.7.4 sync, D5): the old "Wi-Fi
/// only" / "charging only" switch ON meant *no background check at all*
/// (an Android WorkManager constraint), so a stored legacy `true` maps to
/// [nothing], not to upstream's [checksOnly]. OFF maps to [checksAndUpdates].
/// Only [nothing] is enforced through Android's job constraints.
enum BgGuardMode { nothing, checksOnly, checksAndUpdates }

/// Each guard's pref key and the old switch it replaced. The old switch is
/// still read when the guard key is absent, and mapped on import
/// (`normalizeImportedSettings`).
const Map<String, String> bgGuardLegacyKeys = {
  'bgGuardOnWiFi': 'bgUpdatesOnWiFiOnly',
  'bgGuardWhileCharging': 'bgUpdatesWhileChargingOnly',
};

/// The [BgGuardMode] an old Wi-Fi-only / charging-only switch stands for.
BgGuardMode bgGuardModeFromLegacy(bool legacyOn) =>
    legacyOn ? BgGuardMode.nothing : BgGuardMode.checksAndUpdates;

enum ColourSchemeMode { standard, vibrant, expressive, materialYou }

/// Order for settings dropdowns: alphabetical by localized action label,
/// with [SwipeAction.none] ("None") always last.
List<SwipeAction> swipeActionsSortedByLocalizedLabel() {
  final List<SwipeAction> actions = List<SwipeAction>.from(SwipeAction.values);
  actions.sort((SwipeAction first, SwipeAction second) {
    if (first == SwipeAction.none) return 1;
    if (second == SwipeAction.none) return -1;
    final String labelFirst = tr('swipeAction_${first.name}').toLowerCase();
    final String labelSecond = tr('swipeAction_${second.name}').toLowerCase();
    return labelFirst.compareTo(labelSecond);
  });
  return actions;
}

/// [minutes] moved to the nearest of [SettingsProvider.updateIntervalStops],
/// or 0 (never) if it isn't positive.
///
/// Nearest by ratio, not difference: the stops roughly double, so 225 minutes
/// is closer to 180 than to 360. A tie goes to the shorter interval.
int snapUpdateInterval(int minutes) {
  if (minutes <= 0) return 0;
  int nearest = SettingsProvider.updateIntervalStops.first;
  for (final int stop in SettingsProvider.updateIntervalStops) {
    if (log(stop / minutes).abs() < log(nearest / minutes).abs()) {
      nearest = stop;
    }
  }
  return nearest;
}

/// The [minimumUpdateAgeOptions] entry nearest [days]. A stored value that
/// isn't one (an imported one) is applied as the slider shows it.
int snapMinimumUpdateAgeDays(int days) =>
    snapToOption(days, minimumUpdateAgeOptions);

/// The entry of [options] (ascending, starting at 0) nearest [value]; 0 for
/// anything at or below 0.
int snapToOption(int value, List<int> options) {
  if (value <= 0) return 0;
  int nearest = options.first;
  for (final int option in options) {
    if ((option - value).abs() < (nearest - value).abs()) nearest = option;
  }
  return nearest;
}

/// Prefix of the per-section expanded flags the Settings page persisted until
/// 2026-11-20. No longer written; purged on start, and still classed as
/// ObtainX-only in backups so an older backup's keys stay out of the
/// Obtainium-compatible settings.
const String obtainXSettingsSectionPrefix = 'settingsSection_';

/// Upstream Obtainium settings ObtainX doesn't adopt. They're purged from
/// prefs on start and skipped on import, so they can't ride along in a backup
/// either way.
const Set<String> droppedUpstreamSettingKeys = {
  'disableSwipeActions',
  'showActionBannerForUpdateOnly',
  'actionBannerMode',
  'hideDowngrades',
  'collapseGroupsOnStartup',
  'appListDensity',
  'exportInstalledOnly',
  // v1.7.4 sync: category "skip update checks" (D7), Cronet's DCL warning
  // (D1; `useAndroidCertStore` is now supported on dart:io via
  // UserCaStoreChannel), and upstream's Shizuku sub-backend (ObtainX has
  // Dhizuku as its own mode; backups map it on import before this skip
  // applies).
  'categoriesExcludedFromChecks',
  'dclWarningShown',
  'shizukuInstallerMode',
  // v1.7.5 sync: the opt-in refresh button (ObtainX refreshes on a tap of the
  // page title, always on) and the system-disabled-apps check (skipped:
  // on-demand apps cover it per app).
  'useRefreshButton',
  'checkSystemDisabledApps',
};

class SettingsProvider with ChangeNotifier {
  SharedPreferences? prefs;
  String? defaultAppDir;
  // One-time-init guard per instance.
  bool _settingsInitialized = false;
  // Process-lifetime caches shared across SettingsProvider instances.
  // App sources frequently construct short-lived SettingsProvider() objects to
  // read preferences during update checks; caching these immutable process
  // values and migration state avoids repeating platform-channel round-trips
  // (getAppStorageDir, DeviceInfoPlugin, UserCaStore) and migration scans on
  // every HTTP request.
  static SharedPreferences? _migrationsRunForPrefs;
  static String? _cachedDefaultAppDir;
  static bool? _cachedIsTV;
  static bool? _configuredUserCaEnabled;
  static String? _configuredUserCaCacheDir;

  @visibleForTesting
  static void resetProcessCachesForTesting() {
    _migrationsRunForPrefs = null;
    _cachedDefaultAppDir = null;
    _cachedIsTV = null;
    _configuredUserCaEnabled = null;
    _configuredUserCaCacheDir = null;
  }

  bool justStarted = true;
  bool isTV = false;
  Brightness _platformBrightness =
      PlatformDispatcher.instance.platformBrightness;

  static const Duration _storageAccessWarningCooldown = Duration(minutes: 5);
  DateTime? _lastExportDirAccessWarningAt;
  DateTime? _lastApkSaveDirAccessWarningAt;

  // Mirrors last [setCategories] write; [getString] can lag [setString] briefly.
  Map<String, int>? _categoriesMemory;

  // Mirrors last [appFolders] write; avoids re-parsing JSON on every access.
  List<AppFolder>? _appFoldersMemory;

  // Per-folder view settings cache; avoids re-decoding 'folderView_<id>' JSON
  // on every getter call. Null value means the key exists but has no override.
  final Map<String, Map<String, dynamic>?> _folderViewCache = {};

  // Decoded 'savedCustomSeedHexList' cache, keyed by the raw stored string so it
  // self-invalidates whenever the pref changes (no matter which write path) and
  // avoids re-running jsonDecode on every theme-picker rebuild.
  String? _savedSeedHexesRaw;
  List<String>? _savedSeedHexesDecoded;

  String sourceUrl = 'https://github.com/bikram-agarwal/ObtainX';

  Future<void> _configureUserCaStoreIfNeeded() async {
    final bool enabled = useAndroidCertStore;
    if (_configuredUserCaEnabled == enabled &&
        _configuredUserCaCacheDir == defaultAppDir) {
      return;
    }
    _configuredUserCaEnabled = enabled;
    _configuredUserCaCacheDir = defaultAppDir;
    await HttpService.configureUserCaStore(
      enabled: enabled,
      cacheDirPath: defaultAppDir,
    );
  }

  // Not done in constructor as we want to be able to await it
  Future<void> initializeSettings() async {
    prefs = await SharedPreferences.getInstance();
    _platformBrightness = PlatformDispatcher.instance.platformBrightness;
    _categoriesMemory = null;
    _appFoldersMemory = null;
    _folderViewCache.clear();
    if (_settingsInitialized) {
      // Already fully initialized on this instance — the migrations and native
      // lookups below are one-time work. Just notify so late listeners rebuild.
      // An import writes prefs directly and then calls this, so the
      // top-level mirrors (the global APK filter, haptics) are re-read here
      // too, and the decoded caches are dropped: kept, they would go on
      // answering with the settings from before the import.
      _globalApkFilterRegExMirror = globalApkFilterRegEx;
      _treatNewAssetSameVersionAsUpdateMirror =
          treatNewAssetSameVersionAsUpdate;
      _tactileFeedbackEnabled = tactileFeedbackEnabled;
      HttpService.setDefaultCertificatePinning(enableCertificatePinning);
      await _configureUserCaStoreIfNeeded();
      notifyListeners();
      return;
    }
    if (!identical(_migrationsRunForPrefs, prefs)) {
      _removeUnusedUpstreamSettings();
      _removeLegacySettingsSectionState();
      _migrateProgressiveBlurDefaultForExistingUsers();
      _migrateInstallMethodSetting();
      _migrateExternalInstallerTarget();
      _migrateSwipeActionPrefs();
      _syncSwipeActionNameStringsIfMissing();
      _migrateThemeAccentPrefs();
      _migrateGroupBySetting();
      _migrationsRunForPrefs = prefs;
    }
    defaultAppDir = _cachedDefaultAppDir ??= (await getAppStorageDir()).path;
    if (_cachedIsTV == null) {
      final info = await DeviceInfoPlugin().androidInfo;
      _cachedIsTV =
          info.systemFeatures.contains('android.hardware.type.television') ||
          info.systemFeatures.contains('android.software.leanback');
    }
    isTV = _cachedIsTV!;
    _tactileFeedbackEnabled = prefs?.getBool('tactileFeedbackEnabled') ?? true;
    _globalApkFilterRegExMirror = globalApkFilterRegEx;
    _treatNewAssetSameVersionAsUpdateMirror = treatNewAssetSameVersionAsUpdate;
    HttpService.setDefaultCertificatePinning(enableCertificatePinning);
    await _configureUserCaStoreIfNeeded();
    _settingsInitialized = true;
    notifyListeners();
  }

  /// Wipes every persisted setting back to ObtainX's out-of-the-box defaults.
  /// Used by backup "Restore" (as opposed to "Import"): a restore is meant to
  /// be OOTB-ObtainX-plus-whatever-the-backup-contains, not the backup merged
  /// on top of whatever settings happened to be in place before it.
  ///
  /// Re-runs [initializeSettings]'s one-time bootstrap (by clearing the
  /// [_settingsInitialized] and migration guards) rather than hand-clearing
  /// each in-memory cache here, so this can't drift out of sync with what a
  /// real fresh install does.
  Future<void> resetToDefaults() async {
    await prefs?.clear();
    _settingsInitialized = false;
    _migrationsRunForPrefs = null;
    _configuredUserCaEnabled = null;
    _configuredUserCaCacheDir = null;
    await initializeSettings();
  }

  /// Settings used to persist each section's expanded flag
  /// (`settingsSection_<key>`). That state is in-memory only now (see
  /// `SettingsPageState`), so leftover keys are removed and can't ride along
  /// in later backups. The scan reads the prefs' in-memory key set; a remove
  /// (a platform write) happens only when a key is found.
  void _removeLegacySettingsSectionState() {
    if (prefs == null) return;
    final List<String> stale = prefs!
        .getKeys()
        .where((String key) => key.startsWith(obtainXSettingsSectionPrefix))
        .toList();
    for (final String key in stale) {
      prefs!.remove(key);
    }
  }

  void _removeUnusedUpstreamSettings() {
    if (prefs == null) return;
    // containsKey first: every fresh SettingsProvider runs this, and a remove
    // is a platform write even when there's nothing to remove.
    for (final String key in droppedUpstreamSettingKeys) {
      if (prefs!.containsKey(key)) prefs!.remove(key);
    }
  }

  bool get tactileFeedbackEnabled =>
      prefs?.getBool('tactileFeedbackEnabled') ?? true;

  set tactileFeedbackEnabled(bool val) {
    prefs?.setBool('tactileFeedbackEnabled', val);
    _tactileFeedbackEnabled = val;
    notifyListeners();
  }

  bool get includePrereleasesByDefault =>
      prefs?.getBool('includePrereleasesByDefault') ?? false;

  set includePrereleasesByDefault(bool val) {
    prefs?.setBool('includePrereleasesByDefault', val);
    notifyListeners();
  }

  bool get treatNewAssetSameVersionAsUpdate =>
      prefs?.getBool(treatNewAssetSameVersionAsUpdateKey) ?? false;

  set treatNewAssetSameVersionAsUpdate(bool val) {
    prefs?.setBool(treatNewAssetSameVersionAsUpdateKey, val);
    _treatNewAssetSameVersionAsUpdateMirror = val;
    notifyListeners();
  }

  bool get showAppDowngradeError =>
      prefs?.getBool('showAppDowngradeError') ?? true;

  set showAppDowngradeError(bool val) {
    prefs?.setBool('showAppDowngradeError', val);
    notifyListeners();
  }

  void _migrateProgressiveBlurDefaultForExistingUsers() {
    if (prefs == null) return;
    if (prefs!.containsKey('progressiveBlurDefaultMigrated')) return;
    // Progressive blur defaults to on (see progressiveBlurEnabled getter);
    // this historical marker is kept as a one-time no-op guard.
    prefs!.setBool('progressiveBlurDefaultMigrated', true);
  }

  void _migrateThemeAccentPrefs() {
    if (prefs == null) return;
    if (prefs!.containsKey('appAccentColorSource')) return;
    final bool oldMaterialYou = prefs!.getBool('useMaterialYou') ?? true;
    if (oldMaterialYou) {
      prefs!.setString(
        'appAccentColorSource',
        AppAccentColorSource.materialYou.name,
      );
    } else {
      prefs!.setString(
        'appAccentColorSource',
        AppAccentColorSource.custom.name,
      );
      final int? colorCode = prefs!.getInt('themeColor');
      final Color fromLegacy = (colorCode != null)
          ? Color(colorCode)
          : obtainiumThemeColor;
      final String hex = colorToCanonicalHex(fromLegacy);
      prefs!.setString('activeCustomSeedHex', hex);
      prefs!.setString('savedCustomSeedHexList', jsonEncode([hex]));
    }
    prefs!.setString(
      'appThemePaletteStyle',
      AppThemePaletteStyle.tonalSpot.name,
    );
  }

  /// Converges grouping onto upstream Obtainium's representation: pref key
  /// `groupBy`, value = [AppsListGroupBy] name. ObtainX's `none`/`category`/
  /// `source` names match upstream Obtainium's groupBy names, so Obtainium reads
  /// them directly; ObtainX's extra `appType` and `updateStatus` values are ones
  /// Obtainium simply ignores (its getter falls back to `none`). Migrates from
  /// ObtainX's older int `appsListGroupBy` key — which is authoritative because
  /// it alone can encode `appType` — and the even-older `groupByCategory` bool.
  void _migrateGroupBySetting() {
    if (prefs == null) return;
    if (prefs!.containsKey('appsListGroupBy')) {
      final int? idx = prefs!.getInt('appsListGroupBy');
      final AppsListGroupBy mode =
          (idx != null && idx >= 0 && idx < AppsListGroupBy.values.length)
          ? AppsListGroupBy.values[idx]
          : AppsListGroupBy.none;
      prefs!.setString('groupBy', mode.name);
      prefs!.remove('appsListGroupBy');
      prefs!.remove('groupByCategory');
      return;
    }
    final String? existing = prefs!.getString('groupBy');
    final bool validExisting =
        existing != null &&
        AppsListGroupBy.values.any((AppsListGroupBy m) => m.name == existing);
    if (!validExisting) {
      final AppsListGroupBy mode = (prefs!.getBool('groupByCategory') == true)
          ? AppsListGroupBy.category
          : AppsListGroupBy.none;
      prefs!.setString('groupBy', mode.name);
    }
    prefs!.remove('groupByCategory');
  }

  static const String _rightSwipeNameKey = 'rightSwipeActionName';
  static const String _leftSwipeNameKey = 'leftSwipeActionName';

  /// v1: [SwipeAction.none] was index 6 on the 7-value enum. v2 remaps that to index 7.
  /// v3 clears stored swipe name prefs once so they are rebuilt from ints (fixes stale
  /// [rightSwipeActionName] / [leftSwipeActionName] from older ObtainX builds).
  void _migrateSwipeActionPrefs() {
    if (prefs == null) return;
    int schemaVersion = prefs!.getInt('swipeActionEnumVersion') ?? 0;

    if (schemaVersion < 2) {
      for (final String prefKey in ['rightSwipeAction', 'leftSwipeAction']) {
        if (prefs!.containsKey(prefKey) && prefs!.getInt(prefKey) == 6) {
          prefs!.setInt(prefKey, SwipeAction.none.index);
        }
      }
      prefs!.setInt('swipeActionEnumVersion', 2);
      schemaVersion = 2;
    }

    if (schemaVersion < 3) {
      prefs!.remove(_rightSwipeNameKey);
      prefs!.remove(_leftSwipeNameKey);
      prefs!.setInt('swipeActionEnumVersion', 3);
      schemaVersion = 3;
    }

    if (schemaVersion < 4) {
      if (prefs!.getString(_leftSwipeNameKey) == 'pin' ||
          (!prefs!.containsKey(_leftSwipeNameKey) &&
              prefs!.getInt('leftSwipeAction') == SwipeAction.pin.index)) {
        prefs!.remove(_leftSwipeNameKey);
        prefs!.remove('leftSwipeAction');
      }
      prefs!.setInt('swipeActionEnumVersion', 4);
    }
  }

  /// Prefer stable enum [SwipeAction.name] in prefs so reordering does not break gestures.
  void _syncSwipeActionNameStringsIfMissing() {
    if (prefs == null) return;
    void syncOne(String intKey, String nameKey, int defaultIndex) {
      if (prefs!.containsKey(nameKey)) return;
      final int raw = prefs!.getInt(intKey) ?? defaultIndex;
      final SwipeAction action =
          SwipeAction.values[raw.clamp(0, SwipeAction.values.length - 1)];
      prefs!.setString(nameKey, action.name);
    }

    syncOne('rightSwipeAction', _rightSwipeNameKey, SwipeAction.update.index);
    syncOne('leftSwipeAction', _leftSwipeNameKey, SwipeAction.delete.index);
  }

  SwipeAction _swipeActionFromPrefs(
    String intKey,
    String nameKey,
    int defaultIndex,
  ) {
    final String? storedName = prefs?.getString(nameKey);
    if (storedName != null && storedName.isNotEmpty) {
      for (final SwipeAction candidate in SwipeAction.values) {
        if (candidate.name == storedName) return candidate;
      }
    }
    final int index = prefs?.getInt(intKey) ?? defaultIndex;
    return SwipeAction.values[index.clamp(0, SwipeAction.values.length - 1)];
  }

  /// Converges the installer setting onto upstream Obtainium's representation:
  /// key `installMethod`, values [InstallerMode] names (system/shizuku/external).
  /// Migrates from ObtainX's older `installerMode` key (stock/shizuku/legacy) and
  /// the even-older `useShizuku` bool. Runs once; skips if `installMethod` is set.
  void _migrateInstallMethodSetting() {
    if (prefs == null) return;
    final Object? existing = prefs!.get('installMethod');
    if (existing is int) {
      final String converged =
          (existing >= 0 && existing < InstallerMode.values.length)
          ? InstallerMode.values[existing].name
          : InstallerMode.system.name;
      prefs!.setString('installMethod', converged);
    }
    if (prefs!.containsKey('installMethod')) return;
    final Object? legacyMode = prefs!.get('installerMode');
    if (legacyMode != null) {
      final String legacyStr = legacyMode.toString();
      final String converged = switch (legacyStr) {
        'shizuku' || '1' => InstallerMode.shizuku.name,
        'dhizuku' => InstallerMode.dhizuku.name,
        'legacy' || '2' => InstallerMode.external.name,
        'stock' || '0' => InstallerMode.system.name,
        _ =>
          int.tryParse(legacyStr) != null
              ? (int.parse(legacyStr) >= 0 &&
                        int.parse(legacyStr) < InstallerMode.values.length
                    ? InstallerMode.values[int.parse(legacyStr)].name
                    : InstallerMode.system.name)
              : InstallerMode.system.name,
      };
      prefs!.setString('installMethod', converged);
      prefs!.remove('installerMode');
      prefs!.remove('useShizuku');
      return;
    }
    final Object? useShizukuVal = prefs!.get('useShizuku');
    if (useShizukuVal == true ||
        useShizukuVal == 1 ||
        useShizukuVal.toString().toLowerCase() == 'true') {
      prefs!.setString('installMethod', InstallerMode.shizuku.name);
    }
    prefs!.remove('useShizuku');
  }

  void _migrateExternalInstallerTarget() {
    if (prefs?.containsKey('externalInstallerPackage') != true) {
      final String? legacyPackage = prefs?.getString('legacyInstallerPackage');
      if (legacyPackage != null && legacyPackage.isNotEmpty) {
        prefs?.setString('externalInstallerPackage', legacyPackage);
      }
    }
    if (prefs?.containsKey('externalInstallerComponent') != true) {
      final String? legacyActivity = prefs?.getString(
        'legacyInstallerActivity',
      );
      if (legacyActivity != null && legacyActivity.isNotEmpty) {
        prefs?.setString('externalInstallerComponent', legacyActivity);
      }
    }
    prefs?.remove('legacyInstallerPackage');
    prefs?.remove('legacyInstallerActivity');
  }

  // ── App UI scale ────────────────────────────────────────────────────────
  // User-tunable multiplier applied to the complete app viewport in main.dart.
  // The system text scaler is capped separately at 1.2, and the viewport scale
  // stays inside this 0.75-1.25 range.
  static const double appUiScaleMin = 0.75;
  static const double appUiScaleMax = 1.25;
  static const double appUiScaleDefault = 1.0;
  static const double cardCornerScaleMin = 0.5;
  static const double cardCornerScaleMax = 1.5;
  static const double cardCornerScaleDefault = 1.0;
  static const double baseCardRadius = 14.0;
  static const double baseCollapsedHeaderRadius = 28.0;
  static const double collapsedHeaderHeight = 56.0;
  static const double collapsedHeaderGap = 6.0;

  double get appUiScale {
    final double raw = prefs?.getDouble('appUiScale') ?? appUiScaleDefault;
    if (raw.isNaN || raw <= 0) return appUiScaleDefault;
    return raw.clamp(appUiScaleMin, appUiScaleMax);
  }

  set appUiScale(double scale) {
    final double clamped = scale.clamp(appUiScaleMin, appUiScaleMax);
    prefs?.setDouble('appUiScale', clamped);
    notifyListeners();
  }

  double get cardCornerScale {
    final double raw =
        prefs?.getDouble('cardCornerScale') ?? cardCornerScaleDefault;
    if (raw.isNaN || raw <= 0) return cardCornerScaleDefault;
    return raw.clamp(cardCornerScaleMin, cardCornerScaleMax);
  }

  set cardCornerScale(double scale) {
    final double stepped = (scale * 10).round() / 10;
    final double clamped = stepped.clamp(
      cardCornerScaleMin,
      cardCornerScaleMax,
    );
    prefs?.setDouble('cardCornerScale', clamped);
    notifyListeners();
  }

  static double cardCornerRadiusForScale(double baseRadius, double scale) {
    return (baseRadius * scale).clamp(4.0, 40.0);
  }

  double cardCornerRadiusFor(double baseRadius) {
    return cardCornerRadiusForScale(baseRadius, cardCornerScale);
  }

  // Installer selection, stored the same way upstream Obtainium stores it: pref
  // key `installMethod`, values are [InstallerMode] names — 'system' (default
  // Android installer), 'shizuku', or 'external' (third-party, user-chosen app).
  // Sharing the key/values with upstream is what lets backups move cleanly
  // between ObtainX and Obtainium without any translation.
  String get installerMode {
    final Object? stored = prefs?.get('installMethod');
    if (stored is String) {
      if (InstallerMode.values.any(
        (InstallerMode modeOption) => modeOption.name == stored,
      )) {
        return stored;
      }
    } else if (stored is int) {
      if (stored >= 0 && stored < InstallerMode.values.length) {
        return InstallerMode.values[stored].name;
      }
    }
    return InstallerMode.system.name;
  }

  set installerMode(String mode) {
    final String resolved =
        InstallerMode.values.any(
          (InstallerMode modeOption) => modeOption.name == mode,
        )
        ? mode
        : InstallerMode.system.name;
    prefs?.setString('installMethod', resolved);
    notifyListeners();
  }

  bool get useShizuku {
    return installerMode == InstallerMode.shizuku.name;
  }

  set useShizuku(bool useShizuku) {
    installerMode = useShizuku
        ? InstallerMode.shizuku.name
        : InstallerMode.system.name;
  }

  bool get useDhizuku {
    return installerMode == InstallerMode.dhizuku.name;
  }

  set useDhizuku(bool useDhizuku) {
    installerMode = useDhizuku
        ? InstallerMode.dhizuku.name
        : InstallerMode.system.name;
  }

  ThemeSettings get theme {
    final stored = prefs?.getInt('theme');
    if (stored == null || stored < 0 || stored >= ThemeSettings.values.length) {
      return ThemeSettings.system;
    }
    return ThemeSettings.values[stored];
  }

  set theme(ThemeSettings t) {
    if (theme == t) return;
    prefs?.setInt('theme', t.index);
    notifyListeners();
  }

  Color get themeColor {
    final Color? fromHex = colorFromNormalizedHex(
      normalizeCustomSeedHexOrNull(activeCustomSeedHex),
    );
    if (fromHex != null) return fromHex;
    final int? colorCode = prefs?.getInt('themeColor');
    return (colorCode != null) ? Color(colorCode) : obtainiumThemeColor;
  }

  set themeColor(Color themeColor) {
    prefs?.setInt('themeColor', themeColor.toARGB32());
    final String hex = colorToCanonicalHex(themeColor);
    prefs?.setString('activeCustomSeedHex', hex);
    prefs?.setString('appAccentColorSource', AppAccentColorSource.custom.name);
    prefs?.setBool('useMaterialYou', false);
    _ensureHexInSavedList(hex);
    notifyListeners();
  }

  AppAccentColorSource get appAccentColorSource {
    final AppAccentColorSource? parsed = AppAccentColorSourceX.tryParse(
      prefs?.getString('appAccentColorSource'),
    );
    if (parsed != null) return parsed;
    return (prefs?.getBool('useMaterialYou') ?? true)
        ? AppAccentColorSource.materialYou
        : AppAccentColorSource.custom;
  }

  set appAccentColorSource(AppAccentColorSource source) {
    prefs?.setString('appAccentColorSource', source.name);
    prefs?.setBool(
      'useMaterialYou',
      source == AppAccentColorSource.materialYou,
    );
    notifyListeners();
  }

  AppThemePaletteStyle get appThemePaletteStyle {
    return AppThemePaletteStyleX.tryParse(
          prefs?.getString('appThemePaletteStyle'),
        ) ??
        AppThemePaletteStyle.tonalSpot;
  }

  set appThemePaletteStyle(AppThemePaletteStyle style) {
    prefs?.setString('appThemePaletteStyle', style.name);
    notifyListeners();
  }

  String get activeCustomSeedHex {
    final String? stored = prefs?.getString('activeCustomSeedHex');
    final String? normalized = stored != null
        ? normalizeCustomSeedHexOrNull(stored)
        : null;
    if (normalized != null) return normalized;
    final int? colorCode = prefs?.getInt('themeColor');
    return colorToCanonicalHex(
      (colorCode != null) ? Color(colorCode) : obtainiumThemeColor,
    );
  }

  set activeCustomSeedHex(String value) {
    final String? normalized = normalizeCustomSeedHexOrNull(value);
    if (normalized == null) return;
    _setActiveCustomSeedHexNormalized(normalized);
    notifyListeners();
  }

  void _setActiveCustomSeedHexNormalized(String normalized) {
    prefs?.setString('activeCustomSeedHex', normalized);
    final Color? c = colorFromNormalizedHex(normalized);
    if (c != null) prefs?.setInt('themeColor', c.toARGB32());
  }

  List<String> get savedCustomSeedHexes {
    final String? raw = prefs?.getString('savedCustomSeedHexList');
    if (raw == null || raw.isEmpty) {
      return [activeCustomSeedHex];
    }
    // Re-decode only when the raw pref string actually changes. The
    // activeCustomSeedHex fallback stays outside the cache since it can change
    // independently of this list.
    List<String>? out = raw == _savedSeedHexesRaw
        ? _savedSeedHexesDecoded
        : null;
    if (out == null) {
      try {
        final List<dynamic> decoded = jsonDecode(raw) as List<dynamic>;
        out = decoded
            .map((dynamic e) => normalizeCustomSeedHexOrNull(e.toString()))
            .whereType<String>()
            .toList();
      } catch (_) {
        return [activeCustomSeedHex];
      }
      _savedSeedHexesRaw = raw;
      _savedSeedHexesDecoded = out;
    }
    return out.isNotEmpty ? out : [activeCustomSeedHex];
  }

  void _persistSavedCustomSeedHexes(List<String> list) {
    prefs?.setString('savedCustomSeedHexList', jsonEncode(list));
  }

  void _ensureHexInSavedList(String normalizedHex) {
    final List<String> list = savedCustomSeedHexes.toList();
    if (!list.contains(normalizedHex)) {
      list.add(normalizedHex);
      _persistSavedCustomSeedHexes(list);
    }
  }

  void addCustomSeedHex(String raw) {
    final String? normalized = normalizeCustomSeedHexOrNull(raw);
    if (normalized == null) return;
    final List<String> list = savedCustomSeedHexes.toList();
    if (!list.contains(normalized)) list.add(normalized);
    _persistSavedCustomSeedHexes(list);
    previewCustomSeedHex(normalized);
  }

  void removeCustomSeedHex(String raw) {
    final String? normalized = normalizeCustomSeedHexOrNull(raw);
    if (normalized == null) return;
    final List<String> list = savedCustomSeedHexes
        .where((String h) => h != normalized)
        .toList();
    _persistSavedCustomSeedHexes(list);
    if (activeCustomSeedHex == normalized) {
      final String nextHex = list.isNotEmpty
          ? list.first
          : colorToCanonicalHex(obtainiumThemeColor);
      prefs?.setString('activeCustomSeedHex', nextHex);
      final Color? c = colorFromNormalizedHex(nextHex);
      if (c != null) prefs?.setInt('themeColor', c.toARGB32());
    }
    notifyListeners();
  }

  void selectSavedCustomSeedHex(String raw) {
    previewCustomSeedHex(raw);
  }

  void previewCustomSeedHex(String raw) {
    final String? normalized = normalizeCustomSeedHexOrNull(raw);
    if (normalized == null) return;
    _setActiveCustomSeedHexNormalized(normalized);
    prefs?.setString('appAccentColorSource', AppAccentColorSource.custom.name);
    prefs?.setBool('useMaterialYou', false);
    notifyListeners();
  }

  // Defaults to on unless [reduceVisualEffects] forces it off.
  bool get progressiveBlurEnabled {
    if (reduceVisualEffects) return false;
    return prefs?.getBool('progressiveBlurEnabled') ?? true;
  }

  set progressiveBlurEnabled(bool value) {
    prefs?.setBool('progressiveBlurEnabled', value);
    notifyListeners();
  }

  // Defaults to off; forced off when [reduceVisualEffects] is enabled while
  // preserving the user's saved preference for when reduced effects is off.
  bool get liquidGlassEnabled {
    if (reduceVisualEffects) return false;
    return prefs?.getBool('liquidGlassEnabled') ?? false;
  }

  set liquidGlassEnabled(bool value) {
    prefs?.setBool('liquidGlassEnabled', value);
    notifyListeners();
  }

  // Master "low-fidelity mode" toggle. When on:
  //   - Forces [progressiveBlurEnabled] off regardless of its own setting,
  //     so all BackdropFilter passes are skipped.
  //   - Skips the [OpenContainer] container-transform morph for the apps
  //     list -> AppPage navigation; uses a plain page-route push instead.
  //   - Disables page gradients, section-card and detail-footer shadows, and
  //     the details cards' full-surface offscreen clipping.
  //   - Uses global page colors, skipping icon color extraction while keeping
  //     the saved icon-color preference for when reduced effects is off.
  // Intended for users who report frame-rate drops on older devices, as a
  // single-switch escape hatch. Default false to preserve the visual look
  // for everyone whose hardware can handle it.
  bool get reduceVisualEffects {
    return prefs?.getBool('reduceVisualEffects') ?? false;
  }

  set reduceVisualEffects(bool value) {
    prefs?.setBool('reduceVisualEffects', value);
    if (value) {
      prefs?.remove('progressiveBlurEnabled');
    }
    notifyListeners();
  }

  bool get useGradientBackground {
    if (reduceVisualEffects || blackThemeActive) return false;
    return prefs?.getBool('useGradientBackground') ?? true;
  }

  set useGradientBackground(bool value) {
    prefs?.setBool('useGradientBackground', value);
    notifyListeners();
  }

  double get shadingIntensity {
    if (blackThemeActive) return 1.0;
    return (prefs?.getDouble('shadingIntensity') ?? 1.0).clamp(0.0, 2.0);
  }

  set shadingIntensity(double value) {
    final double steppedValue = ((value * 10).round() / 10).clamp(0.0, 2.0);
    prefs?.setDouble('shadingIntensity', steppedValue);
    notifyListeners();
  }

  bool get useMaterialYou {
    return appAccentColorSource == AppAccentColorSource.materialYou;
  }

  set useMaterialYou(bool useMaterialYou) {
    prefs?.setBool('useMaterialYou', useMaterialYou);
    if (useMaterialYou) {
      prefs?.setString(
        'appAccentColorSource',
        AppAccentColorSource.materialYou.name,
      );
    } else {
      prefs?.setString(
        'appAccentColorSource',
        AppAccentColorSource.custom.name,
      );
    }
    notifyListeners();
  }

  bool get useBlackTheme {
    return prefs?.getBool('useBlackTheme') ?? false;
  }

  set useBlackTheme(bool useBlackTheme) {
    if (this.useBlackTheme == useBlackTheme) return;
    prefs?.setBool('useBlackTheme', useBlackTheme);
    notifyListeners();
  }

  String? get customFontPath {
    return prefs?.getString('customFontPath');
  }

  set customFontPath(String? value) {
    if (value == null) {
      prefs?.remove('customFontPath');
    } else {
      prefs?.setString('customFontPath', value);
    }
    notifyListeners();
  }

  String? get customFontName {
    return prefs?.getString('customFontName');
  }

  set customFontName(String? value) {
    if (value == null) {
      prefs?.remove('customFontName');
    } else {
      prefs?.setString('customFontName', value);
    }
    notifyListeners();
  }

  bool _blackThemeAppliesTo(Brightness platformBrightness) {
    if (!useBlackTheme || theme == ThemeSettings.light) return false;
    return theme == ThemeSettings.dark || platformBrightness == Brightness.dark;
  }

  // Pure black only applies while the app is effectively using a dark theme.
  // In System mode, the platform brightness determines that effective theme.
  bool get blackThemeActive {
    return _blackThemeAppliesTo(_platformBrightness);
  }

  void updatePlatformBrightness(Brightness platformBrightness) {
    final bool brightnessChanged = _platformBrightness != platformBrightness;
    _platformBrightness = platformBrightness;
    if (brightnessChanged) {
      notifyListeners();
    }
  }

  bool get matchAppPageToIconColors {
    // Keep the saved preference so it returns when reduced effects is off.
    if (reduceVisualEffects) return false;
    return prefs?.getBool('matchAppPageToIconColors') ?? true;
  }

  set matchAppPageToIconColors(bool matchAppPageToIconColors) {
    prefs?.setBool('matchAppPageToIconColors', matchAppPageToIconColors);
    notifyListeners();
  }

  bool get showAppTypeBadge {
    return prefs?.getBool('showAppTypeBadge') ?? true;
  }

  set showAppTypeBadge(bool value) {
    prefs?.setBool('showAppTypeBadge', value);
    notifyListeners();
  }

  bool get showTrackedStoreBadge {
    return prefs?.getBool('showTrackedStoreBadge') ?? true;
  }

  set showTrackedStoreBadge(bool value) {
    prefs?.setBool('showTrackedStoreBadge', value);
    notifyListeners();
  }

  bool get showCategoriesBadge {
    return prefs?.getBool('showCategoriesBadge') ?? false;
  }

  set showCategoriesBadge(bool value) {
    prefs?.setBool('showCategoriesBadge', value);
    notifyListeners();
  }

  bool get showAuthorBadge {
    return prefs?.getBool('showAuthorBadge') ?? true;
  }

  set showAuthorBadge(bool value) {
    prefs?.setBool('showAuthorBadge', value);
    notifyListeners();
  }

  bool get showVersionBadge {
    return prefs?.getBool('showVersionBadge') ?? true;
  }

  set showVersionBadge(bool value) {
    prefs?.setBool('showVersionBadge', value);
    notifyListeners();
  }

  AppsListLayout get appsListLayout {
    final String? stored = prefs?.getString('appsListLayout');
    if (stored == AppsListLayout.grid.name) return AppsListLayout.grid;
    return AppsListLayout.list;
  }

  set appsListLayout(AppsListLayout value) {
    prefs?.setString('appsListLayout', value.name);
    notifyListeners();
  }

  /// The background check intervals the settings slider offers, in minutes.
  /// 0 (never, manual only) sits below the first.
  static const List<int> updateIntervalStops = [
    15,
    30,
    60,
    120,
    180,
    360,
    720,
    1440,
    4320,
    10080,
    20160,
    43200,
  ];

  /// The interval checks run at, always one of [updateIntervalStops] or 0.
  ///
  /// Obtainium's slider also lands between stops (225 minutes, say), and such
  /// a value arrives with a restored Obtainium backup. Snapping it here means
  /// the slider shows the interval the scheduler actually uses.
  int get updateInterval =>
      snapUpdateInterval(prefs?.getInt('updateInterval') ?? 360);

  set updateInterval(int min) {
    final int stop = snapUpdateInterval(min);
    prefs?.setInt('updateInterval', stop);
    // Never read here: the interval is the only source. Obtainium (and builds
    // before 2.21) position the slider from this instead, so it's kept in step
    // for a backup restored there: the stop at index n sits at n + 1, and
    // never (0) at 0, which indexOf's -1 gives.
    prefs?.setDouble(
      'updateIntervalSliderVal',
      (updateIntervalStops.indexOf(stop) + 1).toDouble(),
    );
    // The cached due time was derived from the old interval.
    bgNextCheckDue = null;
    notifyListeners();
  }

  /// Earliest moment any tracked app can become due for a background check.
  ///
  /// Android wakes the periodic task on its own schedule, which is not the
  /// user's check interval, so most wake-ups have nothing to do. This lets one
  /// of those return before loading every app record and opening the check
  /// timestamp database. Treated as a hint only: it is cleared whenever the app
  /// set or the interval changes, and a missing value means "load and decide".
  /// Deliberately does not notify listeners - no UI reads it.
  DateTime? get bgNextCheckDue {
    final int? micros = prefs?.getInt('bgNextCheckDue');
    return micros == null ? null : DateTime.fromMicrosecondsSinceEpoch(micros);
  }

  set bgNextCheckDue(DateTime? due) {
    if (due == null) {
      // Cleared from [AppsProvider.markAppsChanged], which runs on every app
      // save, so skip the platform write when there is nothing to clear.
      if (prefs?.containsKey('bgNextCheckDue') ?? false) {
        prefs?.remove('bgNextCheckDue');
      }
    } else {
      prefs?.setInt('bgNextCheckDue', due.microsecondsSinceEpoch);
    }
  }

  /// Per-app rate-limit backoff for background checks: maps `listingKey` to
  /// when the app may next be checked and how many consecutive rate-limited
  /// attempts have occurred. Keeps the 15-minute periodic wake-up from
  /// re-hitting a rate-limited host inside its cooldown window without
  /// scheduling separate WorkManager retry tasks (#445).
  Map<String, BgRateLimitBackoff> get bgRateLimitBackoff {
    final String? raw = prefs?.getString('bgRateLimitBackoff');
    if (raw == null || raw.isEmpty) return <String, BgRateLimitBackoff>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, BgRateLimitBackoff>{};
      final Map<String, BgRateLimitBackoff> result = {};
      decoded.forEach((Object? key, Object? value) {
        if (key is! String || value is! Map) return;
        final Object? untilMs = value['u'];
        final Object? attempts = value['a'];
        if (untilMs is int && attempts is int) {
          result[key] = BgRateLimitBackoff(
            until: DateTime.fromMillisecondsSinceEpoch(untilMs),
            attempts: attempts,
          );
        }
      });
      return result;
    } catch (_) {
      return <String, BgRateLimitBackoff>{};
    }
  }

  set bgRateLimitBackoff(Map<String, BgRateLimitBackoff> backoff) {
    if (backoff.isEmpty) {
      if (prefs?.containsKey('bgRateLimitBackoff') ?? false) {
        prefs?.remove('bgRateLimitBackoff');
      }
      return;
    }
    final Map<String, Map<String, int>> encoded = {
      for (final MapEntry<String, BgRateLimitBackoff> entry in backoff.entries)
        entry.key: {
          'u': entry.value.until.millisecondsSinceEpoch,
          'a': entry.value.attempts,
        },
    };
    prefs?.setString('bgRateLimitBackoff', jsonEncode(encoded));
  }

  /// Whether the one-time cleanup of legacy orphaned `retry_*` WorkManager
  /// tasks (#445) has run on this install.
  bool get wmLegacyRetryTasksCleared {
    return prefs?.getBool('wmLegacyRetryTasksCleared') ?? false;
  }

  set wmLegacyRetryTasksCleared(bool value) {
    prefs?.setBool('wmLegacyRetryTasksCleared', value);
  }

  bool get checkOnStart {
    return prefs?.getBool('checkOnStart') ?? false;
  }

  set checkOnStart(bool checkOnStart) {
    prefs?.setBool('checkOnStart', checkOnStart);
    notifyListeners();
  }

  SortColumnSettings get sortColumn {
    final stored = prefs?.getInt('sortColumn');
    if (stored == null) return SortColumnSettings.nameAuthor;
    if (stored < 0 || stored >= SortColumnSettings.values.length) {
      return SortColumnSettings.nameAuthor;
    }
    return SortColumnSettings.values[stored];
  }

  set sortColumn(SortColumnSettings sortColumnSetting) {
    prefs?.setInt('sortColumn', sortColumnSetting.index);
    notifyListeners();
  }

  SortOrderSettings get sortOrder {
    final stored = prefs?.getInt('sortOrder');
    if (stored == null ||
        stored < 0 ||
        stored >= SortOrderSettings.values.length) {
      return SortOrderSettings.ascending;
    }
    return SortOrderSettings.values[stored];
  }

  set sortOrder(SortOrderSettings s) {
    prefs?.setInt('sortOrder', s.index);
    notifyListeners();
  }

  bool checkAndFlipFirstRun() {
    final bool result = prefs?.getBool('firstRun') ?? true;
    if (result) {
      prefs?.setBool('firstRun', false);
    }
    return result;
  }

  bool checkJustStarted() {
    if (justStarted) {
      justStarted = false;
      return true;
    }
    return false;
  }

  Future<bool> getInstallPermission({
    bool enforce = false,
    ThemeData? toastTheme,
  }) async {
    while (!(await Permission.requestInstallPackages.isGranted)) {
      // Explicit request as InstallPlugin request sometimes bugged
      showAppToast(
        tr('pleaseAllowInstallPerm'),
        type: ToastType.warning,
        duration: const Duration(seconds: 4),
        theme: toastTheme,
      );
      if ((await Permission.requestInstallPackages.request()) ==
          PermissionStatus.granted) {
        return true;
      }
      if (!enforce) {
        return false;
      }
    }
    return true;
  }

  bool get showAppWebpage {
    return prefs?.getBool('showAppWebpage') ?? false;
  }

  set showAppWebpage(bool show) {
    prefs?.setBool('showAppWebpage', show);
    notifyListeners();
  }

  bool get updateButtonsAtTopOfAppPage {
    // On by default on TV: a remote reaches the end of the page only by going
    // through every control on it, and Skip is the last one there.
    return prefs?.getBool('updateButtonsAtTopOfAppPage') ?? isTV;
  }

  set updateButtonsAtTopOfAppPage(bool value) {
    prefs?.setBool('updateButtonsAtTopOfAppPage', value);
    notifyListeners();
  }

  bool get pinUpdates {
    return prefs?.getBool('pinUpdates') ?? true;
  }

  set pinUpdates(bool show) {
    prefs?.setBool('pinUpdates', show);
    notifyListeners();
  }

  bool get buryNonInstalled {
    return prefs?.getBool('buryNonInstalled') ?? false;
  }

  set buryNonInstalled(bool show) {
    prefs?.setBool('buryNonInstalled', show);
    notifyListeners();
  }

  bool get groupNonInstalledSeparately {
    return prefs?.getBool('groupNonInstalledSeparately') ?? false;
  }

  set groupNonInstalledSeparately(bool show) {
    prefs?.setBool('groupNonInstalledSeparately', show);
    notifyListeners();
  }

  bool get groupTrackOnlySeparately {
    return prefs?.getBool('groupTrackOnlySeparately') ?? false;
  }

  set groupTrackOnlySeparately(bool show) {
    prefs?.setBool('groupTrackOnlySeparately', show);
    notifyListeners();
  }

  bool get groupUpdatesSeparately {
    return prefs?.getBool('groupUpdatesSeparately') ?? false;
  }

  set groupUpdatesSeparately(bool value) {
    prefs?.setBool('groupUpdatesSeparately', value);
    notifyListeners();
  }

  // Grouping is persisted under upstream Obtainium's `groupBy` key as the
  // [AppsListGroupBy] name (see [_migrateGroupBySetting]). The enum is kept in
  // code for type-safe grouping logic/UI; only its persisted form is shared with
  // upstream so backups move between ObtainX and Obtainium without translation.
  AppsListGroupBy get appsListGroupBy {
    final String? stored = prefs?.getString('groupBy');
    if (stored != null) {
      for (final AppsListGroupBy mode in AppsListGroupBy.values) {
        if (mode.name == stored) return mode;
      }
    }
    return AppsListGroupBy.none;
  }

  set appsListGroupBy(AppsListGroupBy mode) {
    prefs?.setString('groupBy', mode.name);
    notifyListeners();
  }

  bool get groupByCategory => appsListGroupBy == AppsListGroupBy.category;

  set groupByCategory(bool show) {
    appsListGroupBy = show ? AppsListGroupBy.category : AppsListGroupBy.none;
  }

  bool get hideTrackOnlyWarning {
    return prefs?.getBool('hideTrackOnlyWarning') ?? false;
  }

  set hideTrackOnlyWarning(bool show) {
    prefs?.setBool('hideTrackOnlyWarning', show);
    notifyListeners();
  }

  bool get hideAPKOriginWarning {
    return prefs?.getBool('hideAPKOriginWarning') ?? false;
  }

  set hideAPKOriginWarning(bool show) {
    prefs?.setBool('hideAPKOriginWarning', show);
    notifyListeners();
  }

  bool get hideBatteryOptimizationWarning {
    return prefs?.getBool('hideBatteryOptimizationWarning') ?? false;
  }

  set hideBatteryOptimizationWarning(bool show) {
    prefs?.setBool('hideBatteryOptimizationWarning', show);
    notifyListeners();
  }

  String? getSettingString(String settingId) {
    final String? str = prefs?.getString(settingId);
    return str?.isNotEmpty == true ? str : null;
  }

  void setSettingString(String settingId, String value) {
    prefs?.setString(settingId, value);
    notifyListeners();
  }

  bool? getSettingBool(String settingId) {
    return prefs?.getBool(settingId) ?? false;
  }

  void setSettingBool(String settingId, bool value) {
    prefs?.setBool(settingId, value);
    notifyListeners();
  }

  Map<String, int> get categories {
    if (_categoriesMemory != null) {
      return Map<String, int>.from(_categoriesMemory!);
    }
    // Lazily populate the in-memory cache on first read (mirrors [appFolders]).
    // Previously this decoded the 'categories' JSON on every read until a write
    // happened — and categories is read on every apps-list / settings rebuild.
    final Map<String, int> rawCats = Map<String, int>.from(
      jsonDecode(prefs?.getString('categories') ?? '{}'),
    );
    final List<MapEntry<String, int>> sortedEntries = rawCats.entries.toList()
      ..sort((a, b) {
        final int cmp = a.key.toLowerCase().compareTo(b.key.toLowerCase());
        if (cmp != 0) return cmp;
        return a.key.compareTo(b.key);
      });
    _categoriesMemory = Map<String, int>.fromEntries(sortedEntries);
    return Map<String, int>.from(_categoriesMemory!);
  }

  /// [appsProvider] is required, not optional: every write to the category map
  /// is also the only chance to strip deleted categories from the apps that
  /// carry them, and a call that skipped it used to leave orphaned tags behind.
  void setCategories(
    Map<String, int> cats, {
    required AppsProvider appsProvider,
  }) {
    final List<MapEntry<String, int>> sortedEntries = cats.entries.toList()
      ..sort((a, b) {
        final int cmp = a.key.toLowerCase().compareTo(b.key.toLowerCase());
        if (cmp != 0) return cmp;
        return a.key.compareTo(b.key);
      });
    final Map<String, int> sortedCats = Map<String, int>.fromEntries(
      sortedEntries,
    );

    // Detect a rename: one key removed from old map, one key added to new map.
    // Each UI action (rename, delete) fires a separate call, so at most one
    // rename is in flight per call.
    final Map<String, int> oldCats = categories;
    final Set<String> removed = oldCats.keys.toSet().difference(
      sortedCats.keys.toSet(),
    );
    final Set<String> added = sortedCats.keys.toSet().difference(
      oldCats.keys.toSet(),
    );
    final bool isRename = removed.length == 1 && added.length == 1;
    // Walking the loaded listings is cheap and catches tags orphaned by an
    // earlier delete that never reached every record. Without it, a library
    // that already holds orphans would only be repaired by another delete -
    // and once the last category is gone there is nothing left to delete.
    final bool hasOrphanedCategory = appsProvider.getAppValues().any(
      (a) => a.app.categories.any((c) => !sortedCats.containsKey(c)),
    );

    _categoriesMemory = Map<String, int>.from(sortedCats);
    prefs?.setString('categories', jsonEncode(sortedCats));
    notifyListeners();

    // The new map is committed before the sweep so the save it performs
    // notifies listeners against the already-updated category list. The sweep
    // reaches every saved app, loaded or not, and swallows its own errors.
    if (removed.isNotEmpty || hasOrphanedCategory) {
      unawaited(
        appsProvider.reconcileAppCategories(
          sortedCats.keys.toSet(),
          renamedFrom: isRename ? removed.first : null,
          renamedTo: isRename ? added.first : null,
        ),
      );
    }
  }

  List<AppFolder> get appFolders {
    if (_appFoldersMemory != null) {
      return List<AppFolder>.from(_appFoldersMemory!);
    }
    final raw = prefs?.getString('appFolders') ?? '[]';
    final list = jsonDecode(raw) as List<dynamic>;
    _appFoldersMemory = list
        .map((e) => AppFolder.fromJson(e as Map<String, dynamic>))
        .toList();
    return List<AppFolder>.from(_appFoldersMemory!);
  }

  set appFolders(List<AppFolder> folders) {
    _appFoldersMemory = List<AppFolder>.from(folders);
    prefs?.setString(
      'appFolders',
      jsonEncode(folders.map((f) => f.toJson()).toList()),
    );
    notifyListeners();
  }

  bool get showFolderedAppsOnMainPage =>
      prefs?.getBool('showFolderedAppsOnMainPage') ?? false;

  set showFolderedAppsOnMainPage(bool value) {
    prefs?.setBool('showFolderedAppsOnMainPage', value);
    notifyListeners();
  }

  // ── Per-folder view settings ──────────────────────────────────────────────
  // Stored as JSON maps in SharedPreferences under 'folderView_<id>'.
  // Each getter falls back to the global setting when no override is stored.

  Map<String, dynamic>? _getFolderViewRaw(String folderId) {
    if (_folderViewCache.containsKey(folderId)) {
      return _folderViewCache[folderId];
    }
    final raw = prefs?.getString('folderView_$folderId');
    final result = raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
    _folderViewCache[folderId] = result;
    return result;
  }

  void _setFolderViewField(String folderId, String key, dynamic value) {
    final data = Map<String, dynamic>.from(_getFolderViewRaw(folderId) ?? {});
    data[key] = value;
    _folderViewCache[folderId] = data;
    prefs?.setString('folderView_$folderId', jsonEncode(data));
    notifyListeners();
  }

  void clearFolderViewSettings(String folderId) {
    _folderViewCache.remove(folderId);
    prefs?.remove('folderView_$folderId');
    notifyListeners();
  }

  SortColumnSettings folderSortColumn(String id) {
    final idx = _getFolderViewRaw(id)?['sortColumn'] as int?;
    if (idx == null) return sortColumn;
    return SortColumnSettings.values[idx.clamp(
      0,
      SortColumnSettings.values.length - 1,
    )];
  }

  void setFolderSortColumn(String id, SortColumnSettings v) =>
      _setFolderViewField(id, 'sortColumn', v.index);

  SortOrderSettings folderSortOrder(String id) {
    final idx = _getFolderViewRaw(id)?['sortOrder'] as int?;
    if (idx == null) return sortOrder;
    return SortOrderSettings.values[idx.clamp(
      0,
      SortOrderSettings.values.length - 1,
    )];
  }

  void setFolderSortOrder(String id, SortOrderSettings v) =>
      _setFolderViewField(id, 'sortOrder', v.index);

  AppsListGroupBy folderGroupBy(String id) {
    final idx = _getFolderViewRaw(id)?['groupBy'] as int?;
    if (idx == null) return appsListGroupBy;
    return AppsListGroupBy.values[idx.clamp(
      0,
      AppsListGroupBy.values.length - 1,
    )];
  }

  void setFolderGroupBy(String id, AppsListGroupBy v) =>
      _setFolderViewField(id, 'groupBy', v.index);

  bool folderPinUpdates(String id) =>
      (_getFolderViewRaw(id)?['pinUpdates'] as bool?) ?? pinUpdates;

  void setFolderPinUpdates(String id, bool v) =>
      _setFolderViewField(id, 'pinUpdates', v);

  bool folderBuryNonInstalled(String id) =>
      (_getFolderViewRaw(id)?['buryNonInstalled'] as bool?) ?? buryNonInstalled;

  void setFolderBuryNonInstalled(String id, bool v) =>
      _setFolderViewField(id, 'buryNonInstalled', v);

  bool folderGroupNonInstalledSeparately(String id) =>
      (_getFolderViewRaw(id)?['groupNonInstalledSeparately'] as bool?) ??
      groupNonInstalledSeparately;

  void setFolderGroupNonInstalledSeparately(String id, bool v) =>
      _setFolderViewField(id, 'groupNonInstalledSeparately', v);

  bool folderGroupTrackOnlySeparately(String id) =>
      (_getFolderViewRaw(id)?['groupTrackOnlySeparately'] as bool?) ??
      groupTrackOnlySeparately;

  void setFolderGroupTrackOnlySeparately(String id, bool v) =>
      _setFolderViewField(id, 'groupTrackOnlySeparately', v);

  bool folderGroupUpdatesSeparately(String id) =>
      (_getFolderViewRaw(id)?['groupUpdatesSeparately'] as bool?) ??
      groupUpdatesSeparately;

  void setFolderGroupUpdatesSeparately(String id, bool v) =>
      _setFolderViewField(id, 'groupUpdatesSeparately', v);

  bool folderShowAppTypeBadge(String id) =>
      (_getFolderViewRaw(id)?['showAppTypeBadge'] as bool?) ?? showAppTypeBadge;

  void setFolderShowAppTypeBadge(String id, bool v) =>
      _setFolderViewField(id, 'showAppTypeBadge', v);

  bool folderShowTrackedStoreBadge(String id) =>
      (_getFolderViewRaw(id)?['showTrackedStoreBadge'] as bool?) ??
      showTrackedStoreBadge;

  void setFolderShowTrackedStoreBadge(String id, bool v) =>
      _setFolderViewField(id, 'showTrackedStoreBadge', v);

  bool folderShowCategoriesBadge(String id) =>
      (_getFolderViewRaw(id)?['showCategoriesBadge'] as bool?) ??
      showCategoriesBadge;

  void setFolderShowCategoriesBadge(String id, bool v) =>
      _setFolderViewField(id, 'showCategoriesBadge', v);

  bool folderShowAuthorBadge(String id) =>
      (_getFolderViewRaw(id)?['showAuthorBadge'] as bool?) ?? showAuthorBadge;

  void setFolderShowAuthorBadge(String id, bool v) =>
      _setFolderViewField(id, 'showAuthorBadge', v);

  bool folderShowVersionBadge(String id) =>
      (_getFolderViewRaw(id)?['showVersionBadge'] as bool?) ?? showVersionBadge;

  void setFolderShowVersionBadge(String id, bool v) =>
      _setFolderViewField(id, 'showVersionBadge', v);

  AppsListLayout folderLayout(String id) {
    final Object? stored = _getFolderViewRaw(id)?['appsListLayout'];
    if (stored == AppsListLayout.grid.name) return AppsListLayout.grid;
    if (stored == AppsListLayout.list.name) return AppsListLayout.list;
    return appsListLayout;
  }

  void setFolderLayout(String id, AppsListLayout value) =>
      _setFolderViewField(id, 'appsListLayout', value.name);

  Locale? get forcedLocale {
    final Locale? storedLocale = parseStoredLocaleTag(
      prefs?.getString('forcedLocale'),
    );
    if (storedLocale == null) return null;

    final bool isSupported = supportedLocales.any(
      (supportedLocale) => supportedLocale.key == storedLocale,
    );
    return isSupported ? storedLocale : null;
  }

  set forcedLocale(Locale? fl) {
    if (fl == null) {
      prefs?.remove('forcedLocale');
    } else if (supportedLocales.any(
      (supportedLocale) => supportedLocale.key == fl,
    )) {
      prefs?.setString('forcedLocale', fl.toLanguageTag());
    }
    notifyListeners();
  }

  bool setEqual(Set<String> a, Set<String> b) =>
      a.length == b.length && a.union(b).length == a.length;

  Future<void> resetLocaleSafe(BuildContext context) async {
    final Locale bestMatch = resolveBestSupportedLocale(
      // The platform's locale now, not easy_localization's deviceLocale: that
      // is read once at startup, so a language changed in Android's settings
      // while ObtainX runs wouldn't show until a restart.
      deviceLocale: WidgetsBinding.instance.platformDispatcher.locale,
      supportedLocales: context.supportedLocales,
      fallbackLocale: context.fallbackLocale ?? fallbackLocale,
    );
    if (context.locale == bestMatch) return;

    await context.setLocale(bestMatch);
    if (!context.mounted) return;
    await context.deleteSaveLocale();
  }

  bool get removeOnExternalUninstall {
    return prefs?.getBool('removeOnExternalUninstall') ?? false;
  }

  set removeOnExternalUninstall(bool show) {
    prefs?.setBool('removeOnExternalUninstall', show);
    notifyListeners();
  }

  bool get openAppInfoInAppManager {
    return prefs?.getBool('openAppInfoInAppManager') ?? false;
  }

  set openAppInfoInAppManager(bool value) {
    prefs?.setBool('openAppInfoInAppManager', value);
    notifyListeners();
  }

  /// Whether an installed downgrade module (Let Me Downgrade or CorePatch) lets
  /// stock-installer downgrades through to Android. The pref key predates
  /// CorePatch support and stays as-is so existing prefs and backups carry over.
  bool get enableDowngradeModules {
    return prefs?.getBool('enableLetMeDowngrade') ?? true;
  }

  set enableDowngradeModules(bool value) {
    prefs?.setBool('enableLetMeDowngrade', value);
    notifyListeners();
  }

  bool get checkUpdateOnDetailPage {
    return prefs?.getBool('checkUpdateOnDetailPage') ?? false;
  }

  set checkUpdateOnDetailPage(bool show) {
    prefs?.setBool('checkUpdateOnDetailPage', show);
    notifyListeners();
  }

  bool get enableBackgroundUpdates {
    return prefs?.getBool('enableBackgroundUpdates') ?? true;
  }

  set enableBackgroundUpdates(bool val) {
    prefs?.setBool('enableBackgroundUpdates', val);
    notifyListeners();
  }

  BgGuardMode _bgGuardMode(String key) {
    final Object? stored = prefs?.get(key);
    if (stored is String) {
      for (final BgGuardMode mode in BgGuardMode.values) {
        if (mode.name == stored) return mode;
      }
    }
    final Object? legacy = prefs?.get(bgGuardLegacyKeys[key]!);
    if (legacy is bool) {
      // See [BgGuardMode]: the old ON meant no checks at all.
      return bgGuardModeFromLegacy(legacy);
    }
    return BgGuardMode.checksAndUpdates;
  }

  void _setBgGuardMode(String key, BgGuardMode mode) {
    prefs?.setString(key, mode.name);
    notifyListeners();
  }

  /// What background work may run while not on Wi-Fi (an unmetered network).
  BgGuardMode get bgGuardOnWiFi => _bgGuardMode('bgGuardOnWiFi');

  set bgGuardOnWiFi(BgGuardMode mode) => _setBgGuardMode('bgGuardOnWiFi', mode);

  /// What background work may run while not charging.
  BgGuardMode get bgGuardWhileCharging => _bgGuardMode('bgGuardWhileCharging');

  set bgGuardWhileCharging(BgGuardMode mode) =>
      _setBgGuardMode('bgGuardWhileCharging', mode);

  DateTime get lastCompletedBGCheckTime {
    final int? temp = prefs?.getInt('lastCompletedBGCheckTime');
    return temp != null
        ? DateTime.fromMillisecondsSinceEpoch(temp)
        : DateTime.fromMillisecondsSinceEpoch(0);
  }

  set lastCompletedBGCheckTime(DateTime val) {
    prefs?.setInt('lastCompletedBGCheckTime', val.millisecondsSinceEpoch);
    notifyListeners();
  }

  bool get showDebugOpts {
    return prefs?.getBool('showDebugOpts') ?? false;
  }

  set showDebugOpts(bool val) {
    prefs?.setBool('showDebugOpts', val);
    notifyListeners();
  }

  bool get highlightTouchTargets {
    return prefs?.getBool('highlightTouchTargets') ?? false;
  }

  set highlightTouchTargets(bool val) {
    prefs?.setBool('highlightTouchTargets', val);
    notifyListeners();
  }

  Future<Uri?> getExportDir({
    bool requireAccess = true,
    bool warnIfInaccessible = false,
  }) async {
    final String? uriString = prefs?.getString('exportDir');
    if (uriString == null) {
      return null;
    }
    final Uri uri = Uri.parse(uriString);
    if (!requireAccess) {
      return uri;
    }

    if (!await _canReadAndWriteSafTree(uri)) {
      // Retry once so transient SAF failures do not hide a still-valid grant.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!await _canReadAndWriteSafTree(uri)) {
        // Deliberately not cleared here: only [pickExportDir]'s explicit
        // `remove: true` (the user's own long-press reset) should erase this.
        // A reinstall/new device always fails this check the first time (the
        // OS grant never survives even though a restored backup just set this
        // pref), and silently wiping it here would also lose it as the re-pick
        // picker's starting location (see [pickExportDir]'s `initialUri`).
        if (warnIfInaccessible) {
          _showStorageAccessWarning(SafFolderKind.export);
        }
        return null;
      }
    }
    return uri;
  }

  /// The folder picker, starting at [previousUriString]; null when cancelled.
  /// A device with no picker at all gets a toast saying so (upstream #3227).
  Future<Uri?> _pickDocumentTree(String? previousUriString) async {
    try {
      return await NativeFeatures.openPersistedDocumentTree(
        initialUri: previousUriString == null
            ? null
            : Uri.parse(previousUriString),
      );
    } on ObtainiumError catch (e) {
      showAppToast(e.toString(), type: ToastType.error);
      return null;
    }
  }

  /// Lets the user pick a folder for exports. Cancelling the system picker
  /// leaves the previous folder and persisted URI permission unchanged.
  /// Only the replaced export URI is released when the user picks a new tree.
  Future<void> pickExportDir({bool remove = false}) async {
    if (remove) {
      final String? saved = prefs?.getString('exportDir');
      unawaited(prefs?.remove('exportDir'));
      notifyListeners();
      if (saved != null && saved.isNotEmpty) {
        try {
          await saf.releasePersistableUriPermission(Uri.parse(saved));
        } catch (_) {}
      }
      return;
    }

    final String? previousExportDirString = prefs?.getString('exportDir');
    final Uri? newUri = await _pickDocumentTree(previousExportDirString);

    if (newUri == null) {
      return;
    }

    final String newUriString = newUri.toString();
    if (previousExportDirString == newUriString) {
      return;
    }

    unawaited(prefs?.setString('exportDir', newUriString));
    notifyListeners();

    if (previousExportDirString != null && previousExportDirString.isNotEmpty) {
      try {
        await saf.releasePersistableUriPermission(
          Uri.parse(previousExportDirString),
        );
      } catch (_) {}
    }
  }

  Future<Uri?> getApkSaveDir({
    bool requireAccess = true,
    bool warnIfInaccessible = false,
  }) async {
    final String? uriString = prefs?.getString('apkSaveDir');
    if (uriString == null) {
      return null;
    }
    final Uri uri = Uri.parse(uriString);
    if (!requireAccess) {
      return uri;
    }

    if (!await _canReadAndWriteSafTree(uri)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!await _canReadAndWriteSafTree(uri)) {
        // Deliberately not cleared here: only [pickApkSaveDir]'s explicit
        // `remove: true` (the user's own long-press reset) should erase this.
        // A reinstall/new device always fails this check the first time (the
        // OS grant never survives even though a restored backup just set this
        // pref), and silently wiping it here would also lose it as the re-pick
        // picker's starting location (see [pickApkSaveDir]'s `initialUri`).
        if (warnIfInaccessible) {
          _showStorageAccessWarning(SafFolderKind.apkSave);
        }
        return null;
      }
    }
    return uri;
  }

  /// Lets the user pick a folder for saved APK copies. Cancelling leaves the
  /// previous folder and persisted URI permission unchanged.
  Future<void> pickApkSaveDir({bool remove = false}) async {
    if (remove) {
      final String? saved = prefs?.getString('apkSaveDir');
      unawaited(prefs?.remove('apkSaveDir'));
      notifyListeners();
      if (saved != null && saved.isNotEmpty) {
        try {
          await saf.releasePersistableUriPermission(Uri.parse(saved));
        } catch (_) {}
      }
      return;
    }

    final String? previousApkSaveDirString = prefs?.getString('apkSaveDir');
    final Uri? newUri = await _pickDocumentTree(previousApkSaveDirString);

    if (newUri == null) {
      return;
    }

    final String newUriString = newUri.toString();
    if (previousApkSaveDirString == newUriString) {
      return;
    }

    unawaited(prefs?.setString('apkSaveDir', newUriString));
    notifyListeners();

    if (previousApkSaveDirString != null &&
        previousApkSaveDirString.isNotEmpty) {
      try {
        await saf.releasePersistableUriPermission(
          Uri.parse(previousApkSaveDirString),
        );
      } catch (_) {}
    }
  }

  /// Icon mirroring is always best-effort and silent (see
  /// AppsProviderIconBackup), so unlike [getExportDir]/[getApkSaveDir] there is
  /// no `warnIfInaccessible` toast here - a lost-access state is only ever
  /// surfaced inline, in the Backup page's "App icons" card.
  Future<Uri?> getIconsDir({bool requireAccess = true}) async {
    final String? uriString = prefs?.getString('iconsDir');
    if (uriString == null) {
      return null;
    }
    final Uri uri = Uri.parse(uriString);
    if (!requireAccess) {
      return uri;
    }

    if (!await _canReadAndWriteSafTree(uri)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!await _canReadAndWriteSafTree(uri)) {
        // Deliberately kept (not cleared) on a failed check: a reinstall/new
        // device always fails this the first time (the OS grant never
        // survives, even though a restored backup just set this pref), and
        // losing the old URI here would also lose it as the re-pick picker's
        // starting location (see [pickIconsDir]'s `initialUri`).
        return null;
      }
    }
    return uri;
  }

  /// Lets the user pick a folder that app icons are mirrored into, so custom
  /// and deduced icons survive a reinstall or a move to a new device. Cancelling
  /// leaves the previous folder and persisted URI permission unchanged.
  Future<void> pickIconsDir({bool remove = false}) async {
    if (remove) {
      final String? saved = prefs?.getString('iconsDir');
      unawaited(prefs?.remove('iconsDir'));
      notifyListeners();
      if (saved != null && saved.isNotEmpty) {
        try {
          await saf.releasePersistableUriPermission(Uri.parse(saved));
        } catch (_) {}
      }
      return;
    }

    final String? previousIconsDirString = prefs?.getString('iconsDir');
    final Uri? newUri = await _pickDocumentTree(previousIconsDirString);

    if (newUri == null) {
      return;
    }

    final String newUriString = newUri.toString();
    if (previousIconsDirString == newUriString) {
      return;
    }

    unawaited(prefs?.setString('iconsDir', newUriString));
    notifyListeners();

    if (previousIconsDirString != null && previousIconsDirString.isNotEmpty) {
      try {
        await saf.releasePersistableUriPermission(
          Uri.parse(previousIconsDirString),
        );
      } catch (_) {}
    }
  }

  Future<bool> _canReadAndWriteSafTree(Uri treeUri) async {
    try {
      if (await NativeFeatures.hasPersistedDocumentTreePermission(treeUri)) {
        bool canReadTree = await saf.canRead(treeUri) ?? false;
        if (!canReadTree) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          canReadTree = await saf.canRead(treeUri) ?? false;
          if (!canReadTree) {
            return false;
          }
        }
        bool canWriteTree = await saf.canWrite(treeUri) ?? false;
        if (!canWriteTree) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          canWriteTree = await saf.canWrite(treeUri) ?? false;
        }
        return canWriteTree;
      }

      final bool canReadTree = await saf.canRead(treeUri) ?? false;
      if (!canReadTree) {
        return false;
      }

      final bool canWriteTree = await saf.canWrite(treeUri) ?? false;
      return canWriteTree;
    } catch (e) {
      debugPrint('Error checking SAF tree permissions: $e');
      return false;
    }
  }

  void _showStorageAccessWarning(SafFolderKind kind) {
    final DateTime now = DateTime.now();
    final DateTime? lastWarningAt = switch (kind) {
      SafFolderKind.export => _lastExportDirAccessWarningAt,
      SafFolderKind.apkSave => _lastApkSaveDirAccessWarningAt,
    };

    if (lastWarningAt != null &&
        now.difference(lastWarningAt) < _storageAccessWarningCooldown) {
      return;
    }

    switch (kind) {
      case SafFolderKind.export:
        _lastExportDirAccessWarningAt = now;
      case SafFolderKind.apkSave:
        _lastApkSaveDirAccessWarningAt = now;
    }

    showError(
      tr(switch (kind) {
        SafFolderKind.export => 'exportFolderAccessUnavailable',
        SafFolderKind.apkSave => 'apkSaveFolderAccessUnavailable',
      }),
      fixTarget: switch (kind) {
        SafFolderKind.export => AppFixTarget.backupExportFolder,
        SafFolderKind.apkSave => AppFixTarget.backupApkSaveFolder,
      },
    );
  }

  /// When true (and an APK save folder is set), copies of downloaded APKs are
  /// persisted under the SAF tree. Default false so picking a folder alone does
  /// not enable copying until the user turns this on.
  bool get saveDownloadedApkCopies {
    return prefs?.getBool('saveDownloadedApkCopies') ?? false;
  }

  set saveDownloadedApkCopies(bool value) {
    prefs?.setBool('saveDownloadedApkCopies', value);
    notifyListeners();
  }

  bool get autoExportOnChanges {
    return prefs?.getBool('autoExportOnChanges') ?? false;
  }

  set autoExportOnChanges(bool val) {
    prefs?.setBool('autoExportOnChanges', val);
    notifyListeners();
  }

  // Intentional: ObtainX defaults this ON for new installs (OOTB defaults,
  // 911aca75). Upstream's default is false; don't "fix" it back.
  bool get onlyCheckInstalledOrTrackOnlyApps {
    return prefs?.getBool('onlyCheckInstalledOrTrackOnlyApps') ?? true;
  }

  set onlyCheckInstalledOrTrackOnlyApps(bool val) {
    prefs?.setBool('onlyCheckInstalledOrTrackOnlyApps', val);
    notifyListeners();
  }

  /// Fixed file name (without `.json`) for auto-exports, overwritten each time
  /// so sync tools see one file (upstream #2343). Null keeps the timestamped
  /// `-auto.json` names. Sanitised on read too, as an imported value never
  /// went through the setter.
  String? get autoExportFileName =>
      _sanitizedExportFileName(prefs?.getString('autoExportFileName'));

  set autoExportFileName(String? val) {
    final String? cleaned = _sanitizedExportFileName(val);
    if (cleaned == null) {
      prefs?.remove('autoExportFileName');
    } else {
      prefs?.setString('autoExportFileName', cleaned);
    }
    notifyListeners();
  }

  static String? _sanitizedExportFileName(String? raw) {
    final String? cleaned = raw
        ?.replaceAll(RegExp(r'[/\\:*?"<>|]'), '')
        .replaceFirst(RegExp(r'\.json$', caseSensitive: false), '')
        .trim();
    return cleaned == null || cleaned.isEmpty ? null : cleaned;
  }

  /// Supply-chain delay (upstream #3004): releases younger than this many days
  /// are held back. 0 disables it; apps can override it per app.
  int get minimumUpdateAgeDays {
    return snapMinimumUpdateAgeDays(prefs?.getInt('minimumUpdateAgeDays') ?? 0);
  }

  set minimumUpdateAgeDays(int val) {
    prefs?.setInt('minimumUpdateAgeDays', snapMinimumUpdateAgeDays(val));
    notifyListeners();
  }

  /// APK filter applied to apps that have no APK filter of their own
  /// (upstream #2979). Null when unset.
  String? get globalApkFilterRegEx {
    final String? value = prefs?.getString('globalApkFilterRegEx')?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  set globalApkFilterRegEx(String? val) {
    final cleaned = val?.trim();
    if (cleaned == null || cleaned.isEmpty) {
      prefs?.remove('globalApkFilterRegEx');
      _globalApkFilterRegExMirror = null;
    } else {
      prefs?.setString('globalApkFilterRegEx', cleaned);
      _globalApkFilterRegExMirror = cleaned;
    }
    notifyListeners();
  }

  /// Version-trimming regex applied to apps without their own (upstream
  /// #3368). Null when unset, blank, or not a valid regex (an invalid one
  /// imported from a backup is ignored rather than failing every check).
  String? get globalVersionExtractionRegEx {
    final String? value = prefs
        ?.getString('globalVersionExtractionRegEx')
        ?.trim();
    if (value == null || value.isEmpty) return null;
    try {
      RegExp(value);
    } on FormatException {
      return null;
    }
    return value;
  }

  set globalVersionExtractionRegEx(String? val) {
    final cleaned = val?.trim();
    if (cleaned == null || cleaned.isEmpty) {
      prefs?.remove('globalVersionExtractionRegEx');
    } else {
      prefs?.setString('globalVersionExtractionRegEx', cleaned);
    }
    notifyListeners();
  }

  /// Match group of [globalVersionExtractionRegEx] to keep; null = `$0`.
  String? get globalMatchGroupToUse {
    final String? value = prefs?.getString('globalMatchGroupToUse')?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  set globalMatchGroupToUse(String? val) {
    final cleaned = val?.trim();
    if (cleaned == null || cleaned.isEmpty) {
      prefs?.remove('globalMatchGroupToUse');
    } else {
      prefs?.setString('globalMatchGroupToUse', cleaned);
    }
    notifyListeners();
  }

  /// Opt-in (upstream #3345): when the check during add fails unexpectedly,
  /// offer to add the app anyway with placeholder details.
  bool get allowAddingAppsWithoutCheck {
    return prefs?.getBool('allowAddingAppsWithoutCheck') ?? false;
  }

  set allowAddingAppsWithoutCheck(bool val) {
    prefs?.setBool('allowAddingAppsWithoutCheck', val);
    notifyListeners();
  }

  // Update health (upstream #1753). Upstream's defaults, kept on purpose
  // (v1.7.4 sync, D8). 0 turns a heuristic off. Stored values are snapped to
  // the slider options, so an odd imported value can't break the sliders.
  int get updateHealthStaleReleaseDays => snapToOption(
    prefs?.getInt('updateHealthStaleReleaseDays') ?? 180,
    updateHealthDayOptions,
  );

  set updateHealthStaleReleaseDays(int val) {
    prefs?.setInt(
      'updateHealthStaleReleaseDays',
      snapToOption(val, updateHealthDayOptions),
    );
    notifyListeners();
  }

  int get updateHealthStaleVersionDays => snapToOption(
    prefs?.getInt('updateHealthStaleVersionDays') ?? 180,
    updateHealthDayOptions,
  );

  set updateHealthStaleVersionDays(int val) {
    prefs?.setInt(
      'updateHealthStaleVersionDays',
      snapToOption(val, updateHealthDayOptions),
    );
    notifyListeners();
  }

  int get updateHealthFailedChecksCount => snapToOption(
    prefs?.getInt('updateHealthFailedChecksCount') ?? 5,
    updateHealthFailedChecksOptions,
  );

  set updateHealthFailedChecksCount(int val) {
    prefs?.setInt(
      'updateHealthFailedChecksCount',
      snapToOption(val, updateHealthFailedChecksOptions),
    );
    notifyListeners();
  }

  bool get updateHealthArchivedEnabled {
    return prefs?.getBool('updateHealthArchivedEnabled') ?? true;
  }

  set updateHealthArchivedEnabled(bool val) {
    prefs?.setBool('updateHealthArchivedEnabled', val);
    notifyListeners();
  }

  int get updateHealthFilteredReleasesCount => snapToOption(
    prefs?.getInt('updateHealthFilteredReleasesCount') ?? 5,
    updateHealthFilteredReleasesOptions,
  );

  set updateHealthFilteredReleasesCount(int val) {
    prefs?.setInt(
      'updateHealthFilteredReleasesCount',
      snapToOption(val, updateHealthFilteredReleasesOptions),
    );
    notifyListeners();
  }

  /// Show the update-health marker in the app list. Lives in Settings > Update
  /// health with the rest of the feature, as upstream has it.
  bool get showUpdateHealthIndicator {
    return prefs?.getBool('showUpdateHealthIndicator') ?? true;
  }

  set showUpdateHealthIndicator(bool val) {
    prefs?.setBool('showUpdateHealthIndicator', val);
    notifyListeners();
  }

  int get exportSettings {
    try {
      // 0 for no, 1 for yes but no secrets, 2 for everything. Clamped like
      // the setter: an imported backup writes the pref directly, and an
      // out-of-range value (say 3) would otherwise read as "everything" in
      // the `>= 2` checks and auto-export secrets without the warning.
      final int? stored = prefs?.getInt('exportSettings');
      if (stored == null || stored < 0 || stored > 2) return 1;
      return stored;
    } catch (e) {
      final val = prefs?.getBool('exportSettings') == true ? 1 : 0;
      prefs?.setInt('exportSettings', val);
      return val;
    }
  }

  set exportSettings(int val) {
    prefs?.setInt('exportSettings', val > 2 || val < 0 ? 1 : val);
    notifyListeners();
  }

  bool get parallelDownloads {
    return prefs?.getBool('parallelDownloads') ?? false;
  }

  set parallelDownloads(bool val) {
    prefs?.setBool('parallelDownloads', val);
    notifyListeners();
  }

  /// Whether the app details page turns the disabled primary action into a
  /// Reinstall button when the app is already up to date (off by default).
  bool get showReinstall {
    return prefs?.getBool('showReinstall') ?? false;
  }

  set showReinstall(bool val) {
    prefs?.setBool('showReinstall', val);
    notifyListeners();
  }

  /// Search profiles left out of a search. Keyed by profile id: a source
  /// with one profile uses its name, so lists saved before search profiles
  /// (v1.7.4 sync, D20) still apply.
  List<String> get searchDeselected {
    return prefs?.getStringList('searchDeselected') ??
        SourceProvider().sourceTemplates
            .expand((s) => s.searchProfiles.map((profile) => profile.id))
            .toList();
  }

  set searchDeselected(List<String> list) {
    prefs?.setStringList('searchDeselected', list);
    notifyListeners();
  }

  static const int maxSavedGitHubStarUsernames = 5;
  static const String savedGitHubStarUsernamesKey = 'savedGitHubStarUsernames';

  /// Saved GitHub usernames for quick star imports, capped at
  /// [maxSavedGitHubStarUsernames] and deduplicated case-insensitively.
  List<String> get savedGitHubStarUsernames {
    final List<String>? stored = prefs?.getStringList(
      savedGitHubStarUsernamesKey,
    );
    if (stored == null || stored.isEmpty) {
      return const <String>[];
    }
    final List<String> normalized = <String>[];
    final Set<String> seenLower = <String>{};
    for (final String entry in stored) {
      final String trimmed = entry.trim();
      if (trimmed.isEmpty) continue;
      if (seenLower.add(trimmed.toLowerCase())) {
        normalized.add(trimmed);
        if (normalized.length >= maxSavedGitHubStarUsernames) {
          break;
        }
      }
    }
    return List<String>.unmodifiable(normalized);
  }

  /// Saves [username] at the front of the list (most recently used first),
  /// deduplicating case-insensitively and keeping at most
  /// [maxSavedGitHubStarUsernames] entries.
  void addSavedGitHubStarUsername(String username) {
    final String trimmed = username.trim();
    if (trimmed.isEmpty) return;
    final String lower = trimmed.toLowerCase();
    final List<String> updated = <String>[
      trimmed,
      ...savedGitHubStarUsernames.where(
        (String existing) => existing.toLowerCase() != lower,
      ),
    ];
    if (updated.length > maxSavedGitHubStarUsernames) {
      updated.removeRange(maxSavedGitHubStarUsernames, updated.length);
    }
    prefs?.setStringList(savedGitHubStarUsernamesKey, updated);
    notifyListeners();
  }

  void removeSavedGitHubStarUsername(String username) {
    final String lower = username.trim().toLowerCase();
    if (lower.isEmpty) return;
    final List<String> current = savedGitHubStarUsernames.toList();
    final int previousLength = current.length;
    current.removeWhere((String existing) => existing.toLowerCase() == lower);
    if (current.length == previousLength) return;
    if (current.isEmpty) {
      prefs?.remove(savedGitHubStarUsernamesKey);
    } else {
      prefs?.setStringList(savedGitHubStarUsernamesKey, current);
    }
    notifyListeners();
  }

  bool get beforeNewInstallsShareToAppVerifier {
    return prefs?.getBool('beforeNewInstallsShareToAppVerifier') ?? false;
  }

  set beforeNewInstallsShareToAppVerifier(bool val) {
    prefs?.setBool('beforeNewInstallsShareToAppVerifier', val);
    notifyListeners();
  }

  bool get enableVirusTotalScanning {
    return prefs?.getBool('enableVirusTotalScanning') ?? false;
  }

  set enableVirusTotalScanning(bool val) {
    prefs?.setBool('enableVirusTotalScanning', val);
    notifyListeners();
  }

  /// Opt-in: the update-all action skips the bulk update sheet and acts on
  /// what it would pre-select ([bulkUpdateDefaultSelection]).
  bool get skipBulkUpdateConfirmation {
    return prefs?.getBool('skipBulkUpdateConfirmation') ?? false;
  }

  set skipBulkUpdateConfirmation(bool val) {
    prefs?.setBool('skipBulkUpdateConfirmation', val);
    notifyListeners();
  }

  /// Before installing, compare the APK's signing certificate with the
  /// installed app's (upstream #2922). On by default.
  bool get verifySigningCertHashes {
    return prefs?.getBool('verifySigningCertHashes') ?? true;
  }

  set verifySigningCertHashes(bool val) {
    prefs?.setBool('verifySigningCertHashes', val);
    notifyListeners();
  }

  /// Opt-in: requests to GitHub, Codeberg, GitLab and RuStore (and their
  /// subdomains) only trust the bundled CA roots in `assets/ca-certs/`.
  bool get enableCertificatePinning {
    return prefs?.getBool('enableCertificatePinning') ?? false;
  }

  set enableCertificatePinning(bool val) {
    prefs?.setBool('enableCertificatePinning', val);
    HttpService.setDefaultCertificatePinning(val);
    notifyListeners();
  }

  /// Opt-in: trust user-installed CA certificates from Android's
  /// `AndroidCAStore` in `dart:io` requests (does not bypass pinned hosts
  /// when [enableCertificatePinning] is enabled).
  bool get useAndroidCertStore {
    return prefs?.getBool('useAndroidCertStore') ?? false;
  }

  set useAndroidCertStore(bool val) {
    prefs?.setBool('useAndroidCertStore', val);
    _configuredUserCaEnabled = val;
    _configuredUserCaCacheDir = defaultAppDir;
    unawaited(
      HttpService.configureUserCaStore(
        enabled: val,
        cacheDirPath: defaultAppDir,
      ),
    );
    notifyListeners();
  }

  bool get shizukuPretendToBeGooglePlay {
    return prefs?.getBool('shizukuPretendToBeGooglePlay') ?? false;
  }

  set shizukuPretendToBeGooglePlay(bool val) {
    prefs?.setBool('shizukuPretendToBeGooglePlay', val);
    notifyListeners();
  }

  bool get useFGService {
    return prefs?.getBool('useFGService') ?? false;
  }

  set useFGService(bool val) {
    prefs?.setBool('useFGService', val);
    notifyListeners();
  }

  SwipeAction get rightSwipeAction {
    return _swipeActionFromPrefs(
      'rightSwipeAction',
      _rightSwipeNameKey,
      SwipeAction.update.index,
    );
  }

  set rightSwipeAction(SwipeAction action) {
    prefs?.setInt('rightSwipeAction', action.index);
    prefs?.setString(_rightSwipeNameKey, action.name);
    notifyListeners();
  }

  SwipeAction get leftSwipeAction {
    return _swipeActionFromPrefs(
      'leftSwipeAction',
      _leftSwipeNameKey,
      SwipeAction.delete.index,
    );
  }

  set leftSwipeAction(SwipeAction action) {
    prefs?.setInt('leftSwipeAction', action.index);
    prefs?.setString(_leftSwipeNameKey, action.name);
    notifyListeners();
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Settings merged from Obtainium upstream.
  //
  // ObtainX's own settings (everything above) are kept intact; these adopt
  // upstream additions that the merged codebase now references. Grouping and the
  // installer setting have been converged onto upstream's pref keys/values (see
  // [appsListGroupBy] and [installerMode]), so those no longer diverge. Theme
  // accents still differ intentionally — ObtainX's accent system
  // ([appAccentColorSource], app_theme_accent.dart) is a superset of upstream's
  // [colourSchemeMode]/[ColourSchemeMode], so both are kept.
  // ───────────────────────────────────────────────────────────────────────────

  // Instance-method haptics (upstream API). ObtainX also exposes the top-level
  // haptic* helpers for call sites that lack a SettingsProvider instance; both
  // honor [tactileFeedbackEnabled].
  void lightImpact() {
    if (tactileFeedbackEnabled) HapticFeedback.lightImpact();
  }

  void heavyImpact() {
    if (tactileFeedbackEnabled) HapticFeedback.heavyImpact();
  }

  void selectionClick() {
    if (tactileFeedbackEnabled) HapticFeedback.selectionClick();
  }

  static const String twoPaneSplitRatioKey = 'twoPaneSplitRatio';
  static const double twoPaneSplitRatioDefault = 3 / 7;
  static const double twoPaneSplitRatioMin = 0.30;
  static const double twoPaneSplitRatioMax = 0.70;

  double get twoPaneSplitRatio {
    final double raw =
        prefs?.getDouble(twoPaneSplitRatioKey) ?? twoPaneSplitRatioDefault;
    if (raw.isNaN || !raw.isFinite) return twoPaneSplitRatioDefault;
    return raw.clamp(twoPaneSplitRatioMin, twoPaneSplitRatioMax);
  }

  set twoPaneSplitRatio(double ratio) {
    final double clamped = (ratio.isNaN || !ratio.isFinite)
        ? twoPaneSplitRatioDefault
        : ratio.clamp(twoPaneSplitRatioMin, twoPaneSplitRatioMax);
    prefs?.setDouble(twoPaneSplitRatioKey, clamped);
    notifyListeners();
  }

  bool get alwaysUsePhoneLayout {
    return prefs?.getBool('alwaysUsePhoneLayout') ?? false;
  }

  set alwaysUsePhoneLayout(bool val) {
    prefs?.setBool('alwaysUsePhoneLayout', val);
    notifyListeners();
  }

  bool get welcomeShown {
    return prefs?.getBool('welcomeShown') ?? false;
  }

  set welcomeShown(bool val) {
    prefs?.setBool('welcomeShown', val);
    notifyListeners();
  }

  bool get googleVerificationWarningShown {
    return prefs?.getBool('googleVerificationWarningShown') ?? false;
  }

  set googleVerificationWarningShown(bool val) {
    prefs?.setBool('googleVerificationWarningShown', val);
    notifyListeners();
  }

  String? get externalInstallerPackage {
    final value = prefs?.getString('externalInstallerPackage');
    return (value != null && value.isNotEmpty) ? value : null;
  }

  set externalInstallerPackage(String? val) {
    if (val == null || val.isEmpty) {
      prefs?.remove('externalInstallerPackage');
    } else {
      prefs?.setString('externalInstallerPackage', val);
    }
    notifyListeners();
  }

  String? get externalInstallerComponent {
    final value = prefs?.getString('externalInstallerComponent');
    return (value != null && value.isNotEmpty) ? value : null;
  }

  set externalInstallerComponent(String? val) {
    if (val == null || val.isEmpty) {
      prefs?.remove('externalInstallerComponent');
    } else {
      prefs?.setString('externalInstallerComponent', val);
    }
    notifyListeners();
  }

  ColourSchemeMode get colourSchemeMode {
    final stored = prefs?.getInt('colourSchemeMode');
    if (stored != null &&
        stored >= 0 &&
        stored < ColourSchemeMode.values.length) {
      return ColourSchemeMode.values[stored];
    }
    return (prefs?.getBool('useMaterialYou') ?? false)
        ? ColourSchemeMode.materialYou
        : ColourSchemeMode.standard;
  }

  set colourSchemeMode(ColourSchemeMode mode) {
    prefs?.setInt('colourSchemeMode', mode.index);
    prefs?.setBool('useMaterialYou', mode == ColourSchemeMode.materialYou);
    notifyListeners();
  }
}
