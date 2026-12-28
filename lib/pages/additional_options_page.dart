import 'package:easy_localization/easy_localization.dart';
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/utils/update_health.dart' show updateHealthSectionKey;
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/generated_form_renderer.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show AppAlertDialog, LiquidGlassFab, showAppDialog;
import 'package:obtainium/components/ui_widgets.dart' show AppPageFab;
import 'package:obtainium/components/version_regex_assist_dialog.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/virustotal_provider.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/theme/app_page_icon_colors.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:provider/provider.dart';

import 'page_route_slide_up.dart';

enum _AdditionalOptionsUnsavedAction { keepEditing, discard, saveAndExit }

/// Prefer [slideUpPageRoute]; kept for call sites that still use this name.
PageRouteBuilder<T> additionalOptionsPageRoute<T>(WidgetBuilder builder) =>
    slideUpPageRoute<T>(builder);

/// Merges [formValues] into the app, applies version/release-date rules, saves.
/// Returns whether version detection was newly enabled (for follow-up refresh).
Future<bool> persistAdditionalOptionsForm({
  required AppsProvider appsProvider,
  required SettingsProvider settingsProvider,
  required String appId,
  required Map<String, dynamic> formValues,
}) async {
  final AppInMemory? appInMem = appsProvider.apps[appId];
  if (appInMem == null) return false;
  // App is immutable; work on a fresh copy and reassign via copyWith. The
  // copied additionalSettings map is safe to mutate in place below.
  App app = appInMem.app.copyWith();
  final AppSource source = SourceProvider().getSource(
    app.url,
    overrideSource: app.overrideSource,
  );
  final Map<String, dynamic> originalSettings = Map<String, dynamic>.from(
    app.additionalSettings,
  );
  syncVersionStringSourceSettings(originalSettings);
  normalizeVersionDetectionSettings(
    originalSettings,
    promoteLegacyBoolean: true,
  );
  app = app.copyWith(additionalSettings: {...originalSettings, ...formValues});
  syncVersionStringSourceSettings(app.additionalSettings);
  normalizeVersionDetectionSettings(app.additionalSettings);
  if (app.additionalSettings.containsKey(installStatusResetKey)) {
    app = resetInstallStatusToDeviceVersion(app, appInMem.installedInfo);
  }
  // Excluding an app drops any verdict a previous scan left behind. The app
  // detail page renders latestMalwareScanStatus as a Clean/Flagged/Failed chip,
  // and once scanning is off for this app that chip can never be refreshed or
  // contradicted - leaving a stale "Clean" badge asserting something nothing is
  // checking anymore.
  if (!app.settings.getBool(enableVirusTotalScanKey, defaultValue: true) &&
      app.latestMalwareScanStatus != null) {
    app = app.copyWith(
      latestMalwareScanStatus: null,
      latestMalwareScanDetail: null,
      latestMalwareScanReportUrl: null,
    );
  }
  if (source is GitHub) {
    if (!source.canVerifyAttestations(
      app.additionalSettings,
      settingsProvider,
    )) {
      app.additionalSettings[GitHub.buildVerificationModeKey] =
          GitHub.buildVerificationOff;
    }
    app.additionalSettings[GitHub.enforceAttestationsKey] = false;
  }

  if (source.enforceTrackOnly) {
    app.additionalSettings['trackOnly'] = true;
    showMessage(tr('appsFromSourceAreTrackOnly'));
  }

  final bool versionDetectionPreviouslyActive =
      versionDetectionModeOf(originalSettings) != VersionDetectionMode.pseudo;
  final bool versionDetectionCurrentlyActive = app.usesStandardVersionDetection;

  final bool versionDetectionEnabled =
      versionDetectionCurrentlyActive && !versionDetectionPreviouslyActive;
  final bool versionDetectionDisabled =
      !versionDetectionCurrentlyActive && versionDetectionPreviouslyActive;

  final bool releaseDateVersionEnabled =
      app.additionalSettings['releaseDateAsVersion'] == true &&
      originalSettings['releaseDateAsVersion'] != true;
  final bool releaseDateVersionDisabled =
      app.additionalSettings['releaseDateAsVersion'] != true &&
      originalSettings['releaseDateAsVersion'] == true;

  if (releaseDateVersionEnabled && app.releaseDate != null) {
    final bool isUpdated =
        versionDecisionForApp(appInMem.app).relation == VersionRelation.same;
    app = app.copyWith(
      latestVersion: app.releaseDate!.toUtc().toIso8601String(),
    );
    if (isUpdated) app = app.copyWith(installedVersion: app.latestVersion);
  } else if (releaseDateVersionDisabled) {
    app = app.copyWith(
      installedVersion:
          appInMem.installedInfo?.versionName ?? app.installedVersion,
    );
  }

  if (versionDetectionEnabled) {
    if (!app.usesStandardVersionDetection) {
      app.additionalSettings['versionDetection'] =
          VersionDetectionMode.auto.key;
    }
    if (app.additionalSettings['releaseDateAsVersion'] == true) {
      app.additionalSettings['versionStringSource'] =
          versionStringSourceDefault;
      syncVersionStringSourceSettings(app.additionalSettings);
    }
  } else if (versionDetectionDisabled && app.installedVersion != null) {
    // Explicitly entering Pseudo starts tracking the current source release.
    // Device observations remain separate and are refreshed by saveApps.
    app = app.copyWith(installedVersion: app.latestVersion);
  }

  bool versionSettingsChanged = versionDetectionEnabled;
  if (versionDetectionCurrentlyActive) {
    final List<String> versionKeys = [
      'useVersionCodeAsOSVersion',
      'versionStringSource',
      'versionExtractionRegEx',
      'matchGroupToUse',
      'releaseCommitShaAsVersion',
    ];
    for (final String key in versionKeys) {
      if (originalSettings[key] != app.additionalSettings[key]) {
        versionSettingsChanged = true;
        app = app.copyWith(installedVersion: null);
        break;
      }
    }
  }

  await appsProvider.saveApps([app], updateInstalledInfo: false);
  return versionSettingsChanged;
}

/// Full-screen editor for per-app additional options (keyboard-friendly).
class AdditionalOptionsPage extends StatefulWidget {
  const AdditionalOptionsPage({
    super.key,
    required this.appId,
    this.scrollToSection,
  });

  final String appId;

  /// The key of a [GeneratedFormSectionHeader] whose card the page opens
  /// scrolled to (upstream's `scrollToSection`, for the Update health card,
  /// `updateHealthSectionKey`). Unknown keys open at the top.
  final String? scrollToSection;

  @override
  State<AdditionalOptionsPage> createState() => _AdditionalOptionsPageState();
}

class _AdditionalOptionsPageState extends State<AdditionalOptionsPage> {
  late List<List<GeneratedFormItem>> _items;
  Map<String, dynamic> _values = {};
  Map<String, dynamic> _baselineValues = {};
  bool _baselineReady = false;
  bool _valid = false;
  bool _saving = false;

  ColorScheme? _iconDerivedColorScheme;
  String? _iconSchemeCacheKey;
  String? _iconSchemeLoadingForKey;
  String? _iconSchemeFailedCacheKey;
  ThemeData? _cachedPageTheme;
  String? _cachedPageThemeKey;
  bool _requestedMissingIconLoad = false;

  /// Marks the [AdditionalOptionsPage.scrollToSection] card: an empty widget
  /// rendered right under that card's header (the form renders an item's
  /// `belowWidgets` after it), so no form-renderer change is needed.
  final GlobalKey _scrollTargetKey = GlobalKey();

  /// Puts [_scrollTargetKey] under the header keyed [sectionKey], if any.
  bool _markScrollTarget(String sectionKey) {
    for (final List<GeneratedFormItem> row in _items) {
      for (final GeneratedFormItem item in row) {
        if (item is GeneratedFormSectionHeader && item.key == sectionKey) {
          item.belowWidgets = [SizedBox.shrink(key: _scrollTargetKey)];
          return true;
        }
      }
    }
    return false;
  }

  void _scrollToMarkedSection({int framesLeft = 3}) {
    if (!mounted) return;
    final BuildContext? targetContext = _scrollTargetKey.currentContext;
    if (targetContext == null) {
      // Not laid out yet; the form builds its rows after the first frame.
      if (framesLeft > 0) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _scrollToMarkedSection(framesLeft: framesLeft - 1),
        );
      }
      return;
    }
    Scrollable.ensureVisible(
      targetContext,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      // Below the pinned app bar, with the card's header in view above.
      alignment: 0.2,
      alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
    );
  }

  @override
  void initState() {
    super.initState();
    final AppsProvider appsProvider = context.read<AppsProvider>();
    final AppInMemory? appInMem = appsProvider.apps[widget.appId];
    if (appInMem == null) {
      _items = [];
      _valid = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop();
      });
      return;
    }
    final App app = appInMem.app;
    final Map<String, dynamic> appAdditionalSettings =
        Map<String, dynamic>.from(app.additionalSettings);
    syncVersionStringSourceSettings(appAdditionalSettings);
    // Normalize versionDetection to one of the dropdown's own values. App.fromJson
    // normally migrates legacy encodings, but it falls back to raw JSON if that
    // migration throws — a bool here would crash the DropdownButton ("no item
    // with value: false").
    normalizeVersionDetectionSettings(
      appAdditionalSettings,
      promoteLegacyBoolean: true,
    );
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();
    final AppSource source = SourceProvider().getSource(
      app.url,
      overrideSource: app.overrideSource,
    );
    final List<List<GeneratedFormItem>> combined =
        source.combinedAppSpecificSettingFormItems;
    final bool includeSourceConfig =
        app.overrideSource != null || source is Forgejo;
    if (includeSourceConfig && source.sourceConfigSettingFormItems.isNotEmpty) {
      final int updateHealthCardStart = combined.indexWhere(
        (List<GeneratedFormItem> row) => row.any(
          (GeneratedFormItem item) => item.key == updateHealthSectionKey,
        ),
      );
      final int sourceConfigAt = updateHealthCardStart >= 0
          ? updateHealthCardStart
          : combined.length;
      _items = cloneFormItems([
        ...combined.sublist(0, sourceConfigAt),
        ...source.sourceConfigSettingFormItems.map(
          (GeneratedFormItem item) => <GeneratedFormItem>[item],
        ),
        ...combined.sublist(sourceConfigAt),
      ]);
    } else {
      _items = cloneFormItems(combined);
    }
    for (final List<GeneratedFormItem> row in _items) {
      for (final GeneratedFormItem element in row) {
        if (appAdditionalSettings[element.key] != null) {
          final dynamic stored = appAdditionalSettings[element.key];
          // For a dropdown, never assign a stored value that isn't one of the
          // current options — DropdownButton asserts ("no item with value X")
          // and crashes the page. This happens when the source's offered
          // options change (e.g. versionStringSource after an overrideSource /
          // URL edit, or a legacy value). Keep the item's default instead.
          if (element is GeneratedFormDropdown &&
              element.opts?.any((o) => o.key == stored.toString()) != true) {
            // leave element.value at its constructor default
          } else {
            element.value = stored;
          }
        }
        if (element is GeneratedFormTextField &&
            element.invertToggleKey != null &&
            appAdditionalSettings[element.invertToggleKey!] != null) {
          element.invertToggleValue = element.ensureInvertValue(
            appAdditionalSettings[element.invertToggleKey!],
          );
        }
        // Same shape as the build-verification gating below: the switch stays
        // visible but inert when VirusTotal scanning isn't usable, so people can
        // see the option exists (and, via its tooltip, what it needs) instead of
        // hunting for a control that silently vanished.
        //
        // Unlike buildVerificationMode, a disabled value here is NOT clamped. The
        // attestation clamp exists because a stale 'enforce' is a security claim
        // that must not outlive the PAT backing it; this switch is the opposite -
        // clamping it would silently re-enable scanning for an app the user
        // deliberately excluded (e.g. a 700MB APK) the moment they toggled global
        // scanning off and back on.
        if (element is GeneratedFormSwitch &&
            element.key == enableVirusTotalScanKey &&
            !virusTotalScanningAvailable(settingsProvider)) {
          element.disabled = true;
        }
        if (source is GitHub &&
            element is GeneratedFormDropdown &&
            element.key == GitHub.buildVerificationModeKey) {
          final bool canVerifyGitHubBuild = source.canVerifyAttestations(
            appAdditionalSettings,
            settingsProvider,
          );
          if (!canVerifyGitHubBuild) {
            element.disabledOptKeys = [
              GitHub.buildVerificationAudit,
              GitHub.buildVerificationEnforce,
            ];
            element.value = GitHub.buildVerificationOff;
          } else if (appAdditionalSettings[GitHub.buildVerificationModeKey] ==
                  null &&
              appAdditionalSettings[GitHub.enforceAttestationsKey] == true) {
            element.value = GitHub.buildVerificationEnforce;
          }
        }
      }
    }
    _baselineValues = Map<String, dynamic>.from(
      getDefaultValuesFromFormItems(_items),
    );
    _baselineReady = _items.isNotEmpty;
    attachRegexAssistToItems(
      _items,
      rawLatestVersionFromSource: app.rawLatestVersionFromSource,
      rawApkNamesFromSource: app.rawApkNamesFromSource,
      rawReleaseTitlesFromSource: app.rawReleaseTitlesFromSource,
      resolveRawLatestVersionFromValues:
          (Map<String, dynamic> currentValues) async {
            final Map<String, dynamic> settings = <String, dynamic>{
              ...appAdditionalSettings,
              ...currentValues,
            };
            syncVersionStringSourceSettings(settings);
            settings['versionExtractionRegEx'] = '';
            settings['matchGroupToUse'] = '';
            try {
              final App resolvedApp = await SourceProvider().getApp(
                source,
                app.url,
                settings,
                currentApp: app,
              );
              return resolvedApp.rawLatestVersionFromSource;
            } catch (_) {
              return null;
            }
          },
    );
    _valid = _items.isEmpty;
    final String? scrollToSection = widget.scrollToSection;
    if (scrollToSection != null && _markScrollTarget(scrollToSection)) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToMarkedSection(),
      );
    }
  }

  void _startIconSchemeLoadIfNeeded(Uint8List iconBytes, String cacheKey) {
    if (!mounted) return;
    if (!context.read<SettingsProvider>().matchAppPageToIconColors) return;
    if (_iconSchemeCacheKey == cacheKey) return;
    if (_iconSchemeLoadingForKey == cacheKey) return;
    _iconSchemeLoadingForKey = cacheKey;
    _extractColorSchemeFromIcon(iconBytes, cacheKey);
  }

  Future<void> _extractColorSchemeFromIcon(
    Uint8List iconBytes,
    String cacheKey,
  ) async {
    if (!context.mounted) return;
    final Brightness brightness = Theme.of(context).brightness;
    final AppsProvider apps = context.read<AppsProvider>();
    final SettingsProvider settings = context.read<SettingsProvider>();
    final ColorScheme? scheme = await loadColorSchemeFromAppIcon(
      iconBytes: iconBytes,
      brightness: brightness,
    );
    if (!mounted) return;
    if (!identical(apps.apps[widget.appId]?.icon, iconBytes)) return;
    if (!settings.matchAppPageToIconColors) return;
    if (scheme != null) {
      setState(() {
        if (_iconSchemeLoadingForKey == cacheKey) {
          _iconDerivedColorScheme = scheme;
          _iconSchemeCacheKey = cacheKey;
          _iconSchemeLoadingForKey = null;
          _iconSchemeFailedCacheKey = null;
        }
      });
    } else {
      setState(() {
        if (_iconSchemeLoadingForKey == cacheKey) {
          _iconSchemeLoadingForKey = null;
          _iconSchemeFailedCacheKey = cacheKey;
        }
      });
    }
  }

  Future<void> _onSave() async {
    if (!_valid || _saving || !_isDirty()) return;
    setState(() {
      _saving = true;
    });
    try {
      final AppsProvider appsProvider = context.read<AppsProvider>();
      final SettingsProvider settingsProvider = context
          .read<SettingsProvider>();
      final NavigatorState navigator = Navigator.of(context);
      final bool versionDetectionEnabled = await persistAdditionalOptionsForm(
        appsProvider: appsProvider,
        settingsProvider: settingsProvider,
        appId: widget.appId,
        formValues: _values,
      );
      if (!mounted || !navigator.mounted) return;
      navigator.pop(versionDetectionEnabled);
    } catch (err) {
      showError(err);
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  bool _formValuesEqual(
    Map<String, dynamic> current,
    Map<String, dynamic> baseline,
  ) {
    if (current.length != baseline.length) {
      return false;
    }
    for (final MapEntry<String, dynamic> entry in current.entries) {
      if (!_formValueEquals(baseline[entry.key], entry.value)) {
        return false;
      }
    }
    return true;
  }

  bool _formValueEquals(dynamic left, dynamic right) {
    if (identical(left, right)) return true;
    if (left is MapEntry && right is MapEntry) {
      return _formValueEquals(left.key, right.key) &&
          _formValueEquals(left.value, right.value);
    }
    if (left is Map && right is Map) {
      if (left.length != right.length) return false;
      for (final dynamic key in left.keys) {
        if (!right.containsKey(key)) return false;
        if (!_formValueEquals(left[key], right[key])) return false;
      }
      return true;
    }
    if (left is List && right is List) {
      if (left.length != right.length) return false;
      for (int index = 0; index < left.length; index++) {
        if (!_formValueEquals(left[index], right[index])) return false;
      }
      return true;
    }
    return left == right;
  }

  bool _isDirty() {
    return _baselineReady && !_formValuesEqual(_values, _baselineValues);
  }

  Future<_AdditionalOptionsUnsavedAction?> _showUnsavedChangesDialog(
    BuildContext dialogHostContext,
    ThemeData dialogTheme,
  ) {
    return showAppDialog<_AdditionalOptionsUnsavedAction>(
      context: dialogHostContext,
      builder: (BuildContext dialogContext) {
        return Theme(
          data: dialogTheme,
          child: AppAlertDialog(
            title: Text(tr('appEditsUnsavedTitle')),
            contentPadding: appDialogContentPadding,
            content: Text(tr('appEditsUnsavedBody')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(
                  dialogContext,
                  _AdditionalOptionsUnsavedAction.discard,
                ),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(dialogContext).colorScheme.error,
                ),
                child: Text(tr('discard')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(
                  dialogContext,
                  _AdditionalOptionsUnsavedAction.keepEditing,
                ),
                child: Text(tr('keepEditing')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(
                  dialogContext,
                  _AdditionalOptionsUnsavedAction.saveAndExit,
                ),
                child: Text(tr('saveAndExit')),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _handleLeaveRequest(
    BuildContext actionContext,
    ThemeData pageTheme,
  ) async {
    if (_saving) {
      return;
    }
    if (!_isDirty()) {
      if (mounted) {
        Navigator.of(actionContext).pop();
      }
      return;
    }
    final _AdditionalOptionsUnsavedAction? action =
        await _showUnsavedChangesDialog(actionContext, pageTheme);
    if (!actionContext.mounted) {
      return;
    }
    switch (action) {
      case _AdditionalOptionsUnsavedAction.discard:
        Navigator.of(actionContext).pop();
        break;
      case _AdditionalOptionsUnsavedAction.saveAndExit:
        await _onSave();
        break;
      case _AdditionalOptionsUnsavedAction.keepEditing:
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    context.select<SettingsProvider, int>(
      (SettingsProvider settings) => Object.hash(
        settings.matchAppPageToIconColors,
        settings.blackThemeActive,
        settings.useGradientBackground,
      ),
    );
    context.select<AppsProvider, int>((AppsProvider provider) {
      final AppInMemory? inMemory = provider.apps[widget.appId];
      return Object.hash(
        identityHashCode(inMemory?.icon),
        inMemory?.icon?.length,
      );
    });

    final ThemeData parentTheme = Theme.of(context);
    final Brightness themeBrightness = parentTheme.brightness;
    final AppsProvider appsProvider = context.read<AppsProvider>();
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();
    final AppInMemory? appInMem = appsProvider.apps[widget.appId];

    if (appInMem != null &&
        appInMem.icon == null &&
        !_requestedMissingIconLoad) {
      _requestedMissingIconLoad = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        appsProvider.updateAppIcon(widget.appId, ignoreCache: false);
      });
    }

    final Uint8List? iconBytes = appInMem?.icon;
    final bool useIconPageColors = settingsProvider.matchAppPageToIconColors;

    if (useIconPageColors && iconBytes != null) {
      final String iconSchemeCacheKey =
          '${identityHashCode(iconBytes)}_${themeBrightness.name}';
      final ColorScheme? cachedScheme = getCachedColorScheme(
        iconBytes,
        themeBrightness,
      );
      if (cachedScheme != null) {
        _iconDerivedColorScheme = cachedScheme;
        _iconSchemeCacheKey = iconSchemeCacheKey;
      } else if (_iconSchemeCacheKey != iconSchemeCacheKey &&
          _iconSchemeLoadingForKey != iconSchemeCacheKey &&
          _iconSchemeFailedCacheKey != iconSchemeCacheKey) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _startIconSchemeLoadIfNeeded(iconBytes, iconSchemeCacheKey);
        });
      }
    } else {
      if (_iconDerivedColorScheme != null ||
          _iconSchemeCacheKey != null ||
          _iconSchemeLoadingForKey != null ||
          _iconSchemeFailedCacheKey != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          setState(() {
            _iconDerivedColorScheme = null;
            _iconSchemeCacheKey = null;
            _iconSchemeLoadingForKey = null;
            _iconSchemeFailedCacheKey = null;
          });
        });
      }
    }

    final bool applyIconDerivedPageTheming =
        useIconPageColors && _iconDerivedColorScheme != null;
    final ColorScheme themedPageColorScheme = !applyIconDerivedPageTheming
        ? parentTheme.colorScheme
        : darkenIconPageSchemeInDarkMode(
            appPageSurfacesWithVisibleAccent(_iconDerivedColorScheme!),
          );
    final bool applyBlackPageTheme = settingsProvider.blackThemeActive;
    final ColorScheme pageColorSchemeForPage = applyBlackPageTheme
        ? themedPageColorScheme.withPureBlackBackgrounds()
        : themedPageColorScheme;
    final Brightness pageBrightness = pageColorSchemeForPage.brightness;

    final String pageThemeKey =
        '${applyIconDerivedPageTheming ? _iconSchemeCacheKey : "none"}_${themeBrightness.name}_${applyBlackPageTheme ? "black" : "standard"}';
    if (_cachedPageThemeKey != pageThemeKey || _cachedPageTheme == null) {
      _cachedPageThemeKey = pageThemeKey;
      _cachedPageTheme = buildAppPageThemedData(
        parentTheme,
        pageColorSchemeForPage,
      );
    }
    final ThemeData pageThemeForPage = _cachedPageTheme!;

    final bool useGradientBackground = settingsProvider.useGradientBackground;
    // The gradient is painted behind the page, so the Scaffold has to get out of
    // its way; the deeper surface stays the backdrop when the gradient is off.
    final Color scaffoldBackground = useGradientBackground
        ? Colors.transparent
        : appPageDeeperSurfaceColor(
            pageColorSchemeForPage.surface,
            pageBrightness,
          );
    final Widget? gradientBackdrop = useGradientBackground
        ? Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: pageColorSchemeForPage.schemePageBackgroundGradient,
              ),
            ),
          )
        : null;

    if (_items.isEmpty) {
      return Theme(
        data: pageThemeForPage,
        child: Scaffold(
          backgroundColor: scaffoldBackground,
          appBar: AppBar(title: Text(tr('additionalOptions'))),
          body: Stack(
            fit: StackFit.expand,
            children: [
              ?gradientBackdrop,
              const Center(child: SizedBox.shrink()),
            ],
          ),
        ),
      );
    }

    final double fabBottomPadding = MediaQuery.of(context).padding.bottom + 16;
    final bool canSave = _valid && !_saving && _isDirty();
    final ColorScheme colorScheme = pageThemeForPage.colorScheme;
    final Color disabledSaveFabColor =
        Color.lerp(
          colorScheme.surfaceContainerHighest,
          colorScheme.onSurface,
          Theme.of(context).brightness == Brightness.dark ? 0.18 : 0.08,
        ) ??
        colorScheme.surfaceContainerHighest;

    return Theme(
      data: pageThemeForPage,
      child: PopScope(
        canPop: !_saving && !_isDirty(),
        onPopInvokedWithResult: (bool didPop, dynamic result) async {
          if (didPop) {
            return;
          }
          if (_saving) {
            return;
          }
          await _handleLeaveRequest(context, pageThemeForPage);
        },
        child: Scaffold(
          resizeToAvoidBottomInset: true,
          backgroundColor: scaffoldBackground,
          floatingActionButton: Padding(
            padding: EdgeInsets.only(bottom: fabBottomPadding),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                LiquidGlassFab(
                  builder: (BuildContext context, bool liquidGlass) =>
                      FloatingActionButton.small(
                        heroTag: 'additional_options_cancel',
                        tooltip: tr('cancel'),
                        backgroundColor: liquidGlass
                            ? Colors.transparent
                            : null,
                        elevation: liquidGlass ? 0 : null,
                        focusElevation: liquidGlass ? 0 : null,
                        hoverElevation: liquidGlass ? 0 : null,
                        highlightElevation: liquidGlass ? 0 : null,
                        onPressed: _saving
                            ? null
                            : () => _handleLeaveRequest(
                                context,
                                pageThemeForPage,
                              ),
                        child: const Icon(Icons.close),
                      ),
                ),
                const SizedBox(height: 12),
                AppPageFab(
                  heroTag: 'additional_options_save',
                  tooltip: tr('continue'),
                  backgroundColor: canSave ? null : disabledSaveFabColor,
                  foregroundColor: canSave
                      ? null
                      : colorScheme.onSurface.withValues(alpha: 0.48),
                  elevation: canSave ? null : 0,
                  includeBottomClearance: false,
                  onPressed: canSave ? _onSave : null,
                  child: _saving
                      ? Builder(
                          builder: (indicatorContext) {
                            return ExpressiveLoadingIndicator(
                              color: IconTheme.of(indicatorContext).color,
                              constraints: const BoxConstraints.tightFor(
                                width: 26,
                                height: 26,
                              ),
                            );
                          },
                        )
                      : const Icon(Icons.check),
                ),
              ],
            ),
          ),
          floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
          body: Stack(
            fit: StackFit.expand,
            children: [
              ?gradientBackdrop,
              CustomScrollView(
                scrollCacheExtent: const ScrollCacheExtent.pixels(1600),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  CustomAppBar(
                    title: tr('additionalOptions'),
                    matchGradientBackground: useGradientBackground,
                    leading: IconButton(
                      icon: const Icon(Icons.arrow_back),
                      tooltip: MaterialLocalizations.of(context)
                          .backButtonTooltip,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      8,
                      12,
                      fabBottomPadding + 124,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: GeneratedForm(
                        items: _items,
                        outlinedInputFields: true,
                        prominentSectionHeaders: true,
                        wrapFormSectionsInCards: true,
                        useGlassSectionCards: true,
                        onValueChanges: (values, valid, isBuilding) {
                          if (isBuilding) {
                            _values = values;
                            _valid = valid;
                          } else {
                            setState(() {
                              _values = values;
                              _valid = valid;
                            });
                          }
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
