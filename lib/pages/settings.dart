import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:android_package_manager/android_package_manager.dart'
    show PackageInfo;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:obtainium/app_distribution.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/installers/root_installer.dart';
import 'package:obtainium/layout_breakpoints.dart';
import 'package:obtainium/widgets/help_hint_icon.dart';
import 'package:obtainium/components/m3e_slider_theme.dart';
import 'package:obtainium/components/app_bottom_sheet.dart';
import 'package:obtainium/components/app_dropdown_field.dart';
import 'package:obtainium/components/app_page_section_title.dart';
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/performance_recording_control.dart';
import 'package:obtainium/components/themes_settings_section.dart';
import 'package:obtainium/components/generated_form_renderer.dart';
import 'package:obtainium/components/tv_slider_wrapper.dart';
import 'package:obtainium/components/ui_widgets.dart'
    show AppSwitch, AppSwitchListTile, ExplainedWhenOff, copyToClipboard;
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/installers/shizuku_plugin.dart';
import 'package:obtainium/main.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gitee.dart';
import 'package:obtainium/app_sources/gitlab.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/external_install_bridge.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/virustotal_provider.dart';
import 'package:obtainium/services/app_language.dart';
import 'package:obtainium/services/diagnostic_snapshot.dart';
import 'package:obtainium/services/performance_recorder.dart';
import 'package:obtainium/theme.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/theme/app_form_field_styles.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:obtainium/theme/m3e_expressive_list.dart';
import 'package:obtainium/widgets/app_toast.dart';
import 'package:obtainium/services/pick_file.dart';
import 'package:obtainium/pages/page_route_slide_up.dart';
import 'package:obtainium/pages/update_health.dart'
    show UpdateHealthPage, updateHealthSettingsToken;
import 'package:obtainium/utils/update_health.dart'
    show
        hasUpdateHealthIssues,
        isUpdateHealthIgnored,
        updateHealthDayOptions,
        updateHealthDaysLabel,
        updateHealthFailedChecksLabel,
        updateHealthFailedChecksOptions,
        updateHealthFilteredReleasesLabel,
        updateHealthFilteredReleasesOptions;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shizuku_apk_installer/shizuku_apk_installer.dart' as shizuku;
import 'package:url_launcher/url_launcher_string.dart';
import 'package:obtainium/components/legacy_material_bridge.dart';

IconData _swipeActionIcon(SwipeAction action) => switch (action) {
  SwipeAction.update => Icons.system_update_alt_rounded,
  SwipeAction.pin => Icons.push_pin_rounded,
  SwipeAction.appOptions => Icons.tune_rounded,
  SwipeAction.delete => Icons.delete_rounded,
  SwipeAction.open => Icons.open_in_new_rounded,
  SwipeAction.openAppSource => Icons.public_rounded,
  SwipeAction.appInfo => Icons.info_rounded,
  SwipeAction.edit => Icons.edit_rounded,
  SwipeAction.none => Icons.block_rounded,
};

String get _aboutObtainXWebsiteUrl => tr('aboutObtainXWebsiteUrl');
String get _aboutObtainXPrivacyUrl => tr('aboutObtainXPrivacyUrl');
String get _aboutObtainXTermsUrl => tr('aboutObtainXTermsUrl');
String get _aboutRememberUrl => tr('aboutRememberUrl');
String get _aboutFilePipeUrl => tr('aboutFilePipeUrl');
const String _aboutAuthorUrl = 'https://bikram-agarwal.github.io/';
const String _aboutWikiUrl = 'https://wiki.obtainium.imranr.dev/';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => SettingsPageState();
}

/// One entry in the large-screen settings master list (and its detail pane).
class _SettingsCategory {
  const _SettingsCategory({
    required this.key,
    required this.title,
    required this.icon,
    required this.widget,
  });

  final String key;
  final String title;
  final IconData icon;
  final Widget widget;
}

class SettingsPageState extends State<SettingsPage> {
  final GlobalKey<_SourceSpecificSectionState> _sourceSpecificKey =
      GlobalKey<_SourceSpecificSectionState>();
  final GlobalKey<_IntegrationsSectionState> _integrationsKey =
      GlobalKey<_IntegrationsSectionState>();
  late final Future<AndroidDeviceInfo> _androidInfo =
      DeviceInfoPlugin().androidInfo;
  // Which sections are expanded (phone layout). Deliberately in memory only,
  // for the life of the process: a cold start opens Settings with every
  // section collapsed, and while the app keeps running, coming back to
  // Settings (including a rebuild that recreates this State) shows them as the
  // user left them. Static so it outlives this State; never disposed.
  static final ValueNotifier<Map<String, bool>> _expandedSettingsSections =
      ValueNotifier<Map<String, bool>>(<String, bool>{});

  String? _selectedCategory;

  // ── Scaffold-level subscriptions ────────────────────────────────────
  // We deliberately avoid `context.watch<SettingsProvider>()`: that would
  // rebuild this whole widget tree on every single setter change. Instead
  // we subscribe only to the values needed for the Scaffold chrome, and
  // let each section widget subscribe to its own narrow set.
  static int _scaffoldSettingsHash(SettingsProvider sp) => Object.hash(
    sp.prefs,
    sp.useGradientBackground,
    sp.progressiveBlurEnabled,
    sp.cardCornerScale,
    sp.alwaysUsePhoneLayout,
  );

  static const List<String> _settingsSectionKeys = [
    'updates',
    'updateHealth',
    'integrations',
    'warnings',
    'sourceSpecific',
    'themes',
    'appearance',
    'interaction',
    'categories',
  ];

  Future<bool> confirmDiscardUnsavedChanges() async {
    final sourceSpecificState = _sourceSpecificKey.currentState;
    final integrationsState = _integrationsKey.currentState;
    final bool hasUnsavedChanges =
        (sourceSpecificState != null &&
            (sourceSpecificState.isGithubDirty ||
                sourceSpecificState.isGitlabDirty ||
                sourceSpecificState.isCodebergDirty ||
                sourceSpecificState.isGiteeDirty)) ||
        (integrationsState?.isVirusTotalApiKeyDirty ?? false);
    if (hasUnsavedChanges) {
      final bool? discard = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) {
          return AlertDialog(
            title: Text(tr('discardUnsavedChangesQuestion')),
            contentPadding: appDialogContentPadding,
            content: Text(tr('discardUnsavedPATChangesExplanation')),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(dialogContext).colorScheme.error,
                ),
                child: Text(tr('discard')),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(tr('stayHere')),
              ),
            ],
          );
        },
      );
      if (discard == true) {
        sourceSpecificState?.discardChanges();
        integrationsState?.discardChanges();
        return true;
      }
      return false;
    }
    return true;
  }

  static bool _sectionExpanded(Map<String, bool> expandedState, String key) {
    return expandedState[key] ?? false;
  }

  @override
  Widget build(BuildContext context) {
    // Narrow watch: register a dependency only on the values needed for the
    // Scaffold chrome (via context.select) so this page rebuilds when those
    // change, without rebuilding on every unrelated settings change. The hash
    // value itself is unused — the select call's dependency is the point.
    context.select<SettingsProvider, int>(_scaffoldSettingsHash);
    final SettingsProvider sp = context.read<SettingsProvider>();
    final ColorScheme cs = Theme.of(context).colorScheme;
    final SourceProvider sourceProvider = SourceProvider();

    // One-time initialization guard.
    if (sp.prefs == null) sp.initializeSettings();

    void setSectionExpanded(String key, bool value) {
      _expandedSettingsSections.value = <String, bool>{
        ..._expandedSettingsSections.value,
        key: value,
      };
    }

    void setAllSettingsSectionsExpanded(bool value) {
      _expandedSettingsSections.value = <String, bool>{
        for (final sectionKey in _settingsSectionKeys) sectionKey: value,
      };
    }

    final List<String> visibleSettingsSectionKeys = [
      'updates',
      'updateHealth',
      'integrations',
      'warnings',
      if (sourceProvider.sourceTemplates.any(
        (source) => source.sourceConfigSettingFormItems.isNotEmpty,
      ))
        'sourceSpecific',
      'themes',
      'appearance',
      'interaction',
      'categories',
    ];
    // Each section is wrapped in a RepaintBoundary so it composites to its own
    // cached layer. The settings body is one eager Column inside a single
    // SliverToBoxAdapter (unlike the apps list, which is a lazy ListView.builder
    // that gets per-row RepaintBoundaries for free). Without boundaries the whole
    // visible tree re-rasterizes every scroll frame — and because the scroll
    // offset lands on sub-pixels, text/border anti-aliasing differs frame to
    // frame, which reads as a shimmer/shiver while scrolling (made worse by the
    // app bar's BackdropFilter, which forces the content beneath it to re-raster
    // every frame). Cached layers just translate rigidly instead.
    Widget settingsCard(List<Widget> children) {
      return RepaintBoundary(
        child: M3eExpressiveSettingsCard(colorScheme: cs, items: children),
      );
    }

    Widget collapsibleCard(String key, Widget child) {
      // RepaintBoundary: see settingsCard above for why each section is its own
      // cached layer.
      return RepaintBoundary(
        child: ValueListenableBuilder<Map<String, bool>>(
          valueListenable: _expandedSettingsSections,
          child: child,
          builder: (context, expandedState, child) {
            final bool expanded = _sectionExpanded(expandedState, key);
            return AnimatedPadding(
              duration: const Duration(milliseconds: 360),
              curve: Curves.easeInOutCubicEmphasized,
              padding: EdgeInsets.only(
                bottom: expanded ? SettingsProvider.collapsedHeaderGap : 0,
              ),
              child: ClipRect(
                clipper: _SettingsSectionShadowClipper(expanded: expanded),
                child: AnimatedAlign(
                  duration: const Duration(milliseconds: 360),
                  curve: Curves.easeInOutCubicEmphasized,
                  alignment: Alignment.topCenter,
                  heightFactor: expanded ? 1.0 : 0.0,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeInOutCubicEmphasized,
                    opacity: expanded ? 1.0 : 0.0,
                    child: child!,
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    Widget sectionHeader(String title, IconData icon, String key) {
      const Duration headerTransitionDuration = Duration(milliseconds: 300);
      const Curve headerTransitionCurve = Curves.easeInOutCubicEmphasized;
      final Color collapsedHeaderColor = m3eCollapsedGroupHeaderFill(cs);
      final Color collapsedHeaderContentColor = cs.onSecondaryContainer;

      // RepaintBoundary: see settingsCard above for why each section is its own
      // cached layer.
      return RepaintBoundary(
        child: ValueListenableBuilder<Map<String, bool>>(
          valueListenable: _expandedSettingsSections,
          builder: (context, expandedState, _) {
            final bool expanded = _sectionExpanded(expandedState, key);
            final Color headerContentColor = expanded
                ? cs.primary
                : collapsedHeaderContentColor;
            final BorderSide outlineSide = expanded
                ? BorderSide.none
                : m3ePureBlackOutlineSide(cs, alpha: 0.16);

            final double collapsedRadius =
                SettingsProvider.cardCornerRadiusForScale(
                  SettingsProvider.baseCollapsedHeaderRadius,
                  context.select<SettingsProvider, double>(
                    (s) => s.cardCornerScale,
                  ),
                );

            return Padding(
              padding: const EdgeInsets.only(
                top: SettingsProvider.collapsedHeaderGap,
              ),
              child: AnimatedContainer(
                duration: headerTransitionDuration,
                curve: headerTransitionCurve,
                decoration: BoxDecoration(
                  color: expanded ? Colors.transparent : collapsedHeaderColor,
                  borderRadius: BorderRadius.circular(
                    expanded ? 8 : collapsedRadius,
                  ),
                  border: outlineSide == BorderSide.none
                      ? null
                      : Border.fromBorderSide(outlineSide),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () => setSectionExpanded(key, !expanded),
                    borderRadius: BorderRadius.circular(
                      expanded ? 8 : collapsedRadius,
                    ),
                    splashFactory: NoSplash.splashFactory,
                    splashColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                    hoverColor: Colors.transparent,
                    child: SizedBox(
                      height: SettingsProvider.collapsedHeaderHeight,
                      child: AnimatedPadding(
                        duration: headerTransitionDuration,
                        curve: headerTransitionCurve,
                        padding: EdgeInsets.symmetric(
                          horizontal: expanded ? 4 : 12,
                          vertical: expanded ? 4 : 8,
                        ),
                        child: Center(
                          child: Row(
                            children: [
                              AnimatedContainer(
                                duration: headerTransitionDuration,
                                curve: headerTransitionCurve,
                                width: expanded ? 20 : 30,
                                height: expanded ? 20 : 30,
                                decoration: BoxDecoration(
                                  color: expanded
                                      ? Colors.transparent
                                      : cs.primary.withValues(alpha: 0.16),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  icon,
                                  color: headerContentColor,
                                  size: expanded ? 16 : 17,
                                ),
                              ),
                              SizedBox(width: expanded ? 8 : 10),
                              Expanded(
                                child: AnimatedDefaultTextStyle(
                                  duration: headerTransitionDuration,
                                  curve: headerTransitionCurve,
                                  style: TextStyle(
                                    fontFamily: Theme.of(context)
                                        .textTheme
                                        .bodyLarge
                                        ?.fontFamily,
                                    fontWeight: expanded
                                        ? FontWeight.w600
                                        : FontWeight.w700,
                                    color: headerContentColor,
                                    fontSize: 13,
                                    letterSpacing: expanded ? 0 : 0.1,
                                    decoration: TextDecoration.none,
                                  ),
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              AnimatedContainer(
                                duration: headerTransitionDuration,
                                curve: headerTransitionCurve,
                                width: expanded ? 20 : 32,
                                height: expanded ? 20 : 32,
                                decoration: BoxDecoration(
                                  color: expanded
                                      ? Colors.transparent
                                      : cs.surfaceContainerHighest,
                                  shape: BoxShape.circle,
                                ),
                                child: AnimatedRotation(
                                  turns: expanded ? 0.25 : 0,
                                  duration: headerTransitionDuration,
                                  curve: headerTransitionCurve,
                                  child: Icon(
                                    Icons.chevron_right_rounded,
                                    color: expanded
                                        ? cs.primary
                                        : cs.onSurfaceVariant,
                                    size: expanded ? 18 : 20,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    Widget aboutSectionHeader() {
      // RepaintBoundary: see settingsCard above for why each section is its own
      // cached layer.
      return RepaintBoundary(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 20, 0, 4),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
            child: Row(
              children: [
                Icon(Icons.info_rounded, color: cs.primary, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr('about'),
                    style: TextStyle(
                      fontFamily: Theme.of(context)
                          .textTheme
                          .bodyLarge
                          ?.fontFamily,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                      fontSize: 13,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => _openLogsSheet(context),
                  icon: const Icon(Icons.bug_report_outlined),
                  tooltip: tr('appLogs'),
                  color: cs.primary,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 40,
                    height: 40,
                  ),
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool isLargeScreen =
        screenWidth >= kLargeScreenWidthBreakpoint && !sp.alwaysUsePhoneLayout;

    final List<_SettingsCategory> categoriesList = [
      _SettingsCategory(
        key: 'updates',
        title: tr('updates'),
        icon: Icons.update_rounded,
        widget: _UpdatesSection(cs: cs, androidInfo: _androidInfo),
      ),
      _SettingsCategory(
        key: 'updateHealth',
        title: tr('updateHealth'),
        icon: Icons.monitor_heart_rounded,
        widget: _UpdateHealthSection(cs: cs),
      ),
      _SettingsCategory(
        key: 'integrations',
        title: tr('integrations'),
        icon: Icons.extension_rounded,
        widget: _IntegrationsSection(key: _integrationsKey),
      ),
      _SettingsCategory(
        key: 'warnings',
        title: tr('warnings'),
        icon: Icons.warning_rounded,
        widget: const _WarningsSection(),
      ),
      if (sourceProvider.sourceTemplates.any(
        (s) => s.sourceConfigSettingFormItems.isNotEmpty,
      ))
        _SettingsCategory(
          key: 'sourceSpecific',
          title: tr('sourceSpecific'),
          icon: Icons.dns_rounded,
          widget: _SourceSpecificSection(key: _sourceSpecificKey),
        ),
      _SettingsCategory(
        key: 'themes',
        title: tr('settingsThemesSection'),
        icon: Icons.palette_rounded,
        widget: _ThemesSettingsSection(androidInfoFuture: _androidInfo),
      ),
      _SettingsCategory(
        key: 'appearance',
        title: tr('appearance'),
        icon: Icons.tune_rounded,
        widget: const _AppearanceSection(),
      ),
      _SettingsCategory(
        key: 'interaction',
        title: tr('interaction'),
        icon: Icons.touch_app_rounded,
        widget: const _InteractionSection(),
      ),
      _SettingsCategory(
        key: 'categories',
        title: tr('categories'),
        icon: Icons.label_rounded,
        widget: const _CategoriesSection(),
      ),
      _SettingsCategory(
        key: 'about',
        title: tr('about'),
        icon: Icons.info_rounded,
        widget: settingsCard([AboutSectionContent(colorScheme: cs)]),
      ),
    ];

    Widget buildCategoryTile(_SettingsCategory categoryObj) {
      final String key = categoryObj.key;
      final String title = categoryObj.title;
      final IconData icon = categoryObj.icon;
      final bool selected = _selectedCategory == key;

      final Color containerColor = selected
          ? cs.secondaryContainer
          : m3eCollapsedGroupHeaderFill(cs);
      final Color contentColor = cs.onSecondaryContainer;

      final Color iconBoxColor = cs.primary.withValues(alpha: 0.16);

      final Color iconColor = cs.onSecondaryContainer;

      final Color chevronColor = cs.onSurfaceVariant;

      final double categoryTileRadius = sp.cardCornerRadiusFor(
        SettingsProvider.baseCollapsedHeaderRadius,
      );

      return Padding(
        padding: const EdgeInsets.only(
          bottom: SettingsProvider.collapsedHeaderGap,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: containerColor,
            borderRadius: BorderRadius.circular(categoryTileRadius),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () async {
                if (await confirmDiscardUnsavedChanges()) {
                  setState(() {
                    _selectedCategory = key;
                  });
                }
              },
              borderRadius: BorderRadius.circular(categoryTileRadius),
              child: SizedBox(
                height: SettingsProvider.collapsedHeaderHeight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: iconBoxColor,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(icon, color: iconColor, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontFamily: Theme.of(context)
                                .textTheme
                                .bodyLarge
                                ?.fontFamily,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: contentColor,
                            fontSize: 14,
                          ),
                        ),
                      ),
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.chevron_right_rounded,
                          color: chevronColor,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (isLargeScreen) {
      _selectedCategory ??= categoriesList.first.key;
      if (!categoriesList.any((c) => c.key == _selectedCategory)) {
        _selectedCategory = categoriesList.first.key;
      }
      final selectedCategoryObj = categoriesList.firstWhere(
        (c) => c.key == _selectedCategory,
        orElse: () => categoriesList.first,
      );

      // Full-bleed page background painted *behind* both panes. The master
      // pane's app-bar progressive-blur BackdropFilter samples its layer's
      // backdrop, and in this Row the detail pane is painted after the master
      // - so without a background here, the strip just past the master's right
      // edge is transparent-black when the blur rasterizes, and the blur pulls
      // that darkness into the right end of the master title bar (the two-panel
      // "dark smudge"). Painting an opaque page background first gives the blur
      // real pixels to sample at the seam. See custom_app_bar.dart's _buildBlur.
      return Theme(
        data: Theme.of(context).copyWith(
          listTileTheme: const ListTileThemeData(
            contentPadding: kM3eSettingsListTileContentPadding,
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: sp.useGradientBackground
                  ? DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: cs.schemePageBackgroundGradient,
                      ),
                    )
                  : ColoredBox(color: cs.surface),
            ),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Theme(
                    data: Theme.of(context).copyWith(
                      scrollbarTheme: const ScrollbarThemeData(
                        thumbColor: WidgetStatePropertyAll(Colors.transparent),
                        trackColor: WidgetStatePropertyAll(Colors.transparent),
                        trackBorderColor: WidgetStatePropertyAll(
                          Colors.transparent,
                        ),
                        minThumbLength: 0,
                      ),
                    ),
                    child: Scaffold(
                      // Keep IME animation from relaying out the entire settings
                      // master pane and re-rasterizing its blurred app bar every
                      // frame. The keyboard overlays the scroll view instead.
                      resizeToAvoidBottomInset: false,
                      backgroundColor: sp.useGradientBackground
                          ? Colors.transparent
                          : cs.surface,
                      body: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (sp.useGradientBackground)
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: cs.schemePageBackgroundGradient,
                                ),
                              ),
                            ),
                          ScrollConfiguration(
                            behavior: const _NoScrollbarBehavior(),
                            child: CustomScrollView(
                              key: const PageStorageKey<String>(
                                'settings-master-scroll',
                              ),
                              slivers: [
                                CustomAppBar(
                                  title: tr('settings'),
                                  matchGradientBackground:
                                      sp.useGradientBackground,
                                  progressiveBlurOverlayColor: isLargeScreen
                                      ? cs.surface.withValues(alpha: 0.72)
                                      : null,
                                ),
                                SliverPadding(
                                  padding: const EdgeInsets.all(16),
                                  sliver: SliverList(
                                    delegate: SliverChildBuilderDelegate(
                                      (context, index) => buildCategoryTile(
                                        categoriesList[index],
                                      ),
                                      childCount: categoriesList.length,
                                    ),
                                  ),
                                ),
                                SliverToBoxAdapter(
                                  child: SizedBox(
                                    height:
                                        MediaQuery.paddingOf(context).bottom +
                                        24.0,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: cs.outlineVariant.withAlpha(50),
                ),
                Expanded(
                  flex: 4,
                  child: Scaffold(
                    // The detail pane contains text fields but does not need its
                    // full widget tree resized on every keyboard animation frame.
                    resizeToAvoidBottomInset: false,
                    backgroundColor: sp.useGradientBackground
                        ? Colors.transparent
                        : cs.surface,
                    body: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (sp.useGradientBackground)
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: cs.schemePageBackgroundGradient,
                              ),
                            ),
                          ),
                        CustomScrollView(
                          key: ValueKey(
                            'settings-detail-${selectedCategoryObj.key}',
                          ),
                          slivers: [
                            // No top app bar in the detail pane: it carried no
                            // title, so it only added a blank frosted strip. The
                            // status-bar inset is preserved with SliverSafeArea so
                            // the content doesn't slide under the system bar.
                            SliverSafeArea(
                              top: true,
                              bottom: false,
                              sliver: SliverPadding(
                                padding: const EdgeInsets.all(16),
                                sliver: SliverToBoxAdapter(
                                  child: selectedCategoryObj.widget,
                                ),
                              ),
                            ),
                            SliverToBoxAdapter(
                              child: SizedBox(
                                height:
                                    MediaQuery.paddingOf(context).bottom +
                                    (!isLargeScreen ? 88.0 : 24.0),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Theme(
      data: Theme.of(context).copyWith(
        listTileTheme: const ListTileThemeData(
          contentPadding: kM3eSettingsListTileContentPadding,
        ),
      ),
      child: Scaffold(
        // Settings is an eager, card-heavy scroll surface. Resizing it for every
        // intermediate IME inset repeatedly lays out all sections and repaints
        // the progressive-blur app bar, which makes keyboard entry visibly
        // advance in stages. Let the keyboard overlay the scroll view instead.
        resizeToAvoidBottomInset: false,
        backgroundColor: cs.surface,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (sp.useGradientBackground)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: cs.schemePageBackgroundGradient,
                  ),
                ),
              ),
            CustomScrollView(
              scrollCacheExtent: const ScrollCacheExtent.pixels(1600),
              key: const PageStorageKey<String>('settings-tab-scroll'),
              slivers: <Widget>[
                CustomAppBar(
                  title: tr('settings'),
                  matchGradientBackground: sp.useGradientBackground,
                  actions: [
                    ValueListenableBuilder<Map<String, bool>>(
                      valueListenable: _expandedSettingsSections,
                      builder: (context, expandedState, _) {
                        final bool allSettingsSectionsExpanded =
                            visibleSettingsSectionKeys.every(
                              (key) => _sectionExpanded(expandedState, key),
                            );
                        return IconButton(
                          tooltip: allSettingsSectionsExpanded
                              ? tr('collapseAll')
                              : tr('expandAll'),
                          icon: Icon(
                            allSettingsSectionsExpanded
                                ? Icons.unfold_less_rounded
                                : Icons.unfold_more_rounded,
                          ),
                          onPressed: () {
                            setAllSettingsSectionsExpanded(
                              !allSettingsSectionsExpanded,
                            );
                          },
                        );
                      },
                    ),
                  ],
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: sp.prefs == null
                        ? const SizedBox()
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // ── Updates ───────────────────────────────────
                              sectionHeader(
                                tr('updates'),
                                Icons.update_rounded,
                                'updates',
                              ),
                              collapsibleCard(
                                'updates',
                                _UpdatesSection(
                                  cs: cs,
                                  androidInfo: _androidInfo,
                                ),
                              ),
                              // ── Update health ─────────────────────────────
                              sectionHeader(
                                tr('updateHealth'),
                                Icons.monitor_heart_rounded,
                                'updateHealth',
                              ),
                              collapsibleCard(
                                'updateHealth',
                                _UpdateHealthSection(cs: cs),
                              ),
                              // ── Integrations ─────────────────────────────
                              sectionHeader(
                                tr('integrations'),
                                Icons.extension_rounded,
                                'integrations',
                              ),
                              collapsibleCard(
                                'integrations',
                                _IntegrationsSection(key: _integrationsKey),
                              ),
                              // ── Warnings ─────────────────────────────────
                              sectionHeader(
                                tr('warnings'),
                                Icons.warning_rounded,
                                'warnings',
                              ),
                              collapsibleCard(
                                'warnings',
                                const _WarningsSection(),
                              ),
                              // ── Source-specific ───────────────────────────
                              if (sourceProvider.sourceTemplates.any(
                                (s) =>
                                    s.sourceConfigSettingFormItems.isNotEmpty,
                              )) ...[
                                sectionHeader(
                                  tr('sourceSpecific'),
                                  Icons.dns_rounded,
                                  'sourceSpecific',
                                ),
                                collapsibleCard(
                                  'sourceSpecific',
                                  _SourceSpecificSection(
                                    key: _sourceSpecificKey,
                                  ),
                                ),
                              ],
                              // ── Themes ───────────────────────────────────
                              sectionHeader(
                                tr('settingsThemesSection'),
                                Icons.palette_rounded,
                                'themes',
                              ),
                              collapsibleCard(
                                'themes',
                                _ThemesSettingsSection(
                                  androidInfoFuture: _androidInfo,
                                ),
                              ),
                              // ── Appearance ────────────────────────────────
                              sectionHeader(
                                tr('appearance'),
                                Icons.tune_rounded,
                                'appearance',
                              ),
                              collapsibleCard(
                                'appearance',
                                const _AppearanceSection(),
                              ),
                              // ── Interaction ──────────────────────────────
                              sectionHeader(
                                tr('interaction'),
                                Icons.touch_app_rounded,
                                'interaction',
                              ),
                              collapsibleCard(
                                'interaction',
                                const _InteractionSection(),
                              ),
                              // ── Categories ───────────────────────────────
                              sectionHeader(
                                tr('categories'),
                                Icons.label_rounded,
                                'categories',
                              ),
                              collapsibleCard(
                                'categories',
                                const _CategoriesSection(),
                              ),
                              aboutSectionHeader(),
                              settingsCard([
                                AboutSectionContent(colorScheme: cs),
                              ]),
                            ],
                          ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height:
                        MediaQuery.paddingOf(context).bottom +
                        (!isLargeScreen ? 88.0 : 24.0),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NoScrollbarBehavior extends MaterialScrollBehavior {
  const _NoScrollbarBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

class _SettingsSectionShadowClipper extends CustomClipper<Rect> {
  const _SettingsSectionShadowClipper({required this.expanded});

  final bool expanded;

  static const double shadowPaintAllowance = 32;

  @override
  Rect getClip(Size size) {
    return Rect.fromLTRB(
      -shadowPaintAllowance,
      -shadowPaintAllowance,
      size.width + shadowPaintAllowance,
      size.height + (expanded ? shadowPaintAllowance : 0),
    );
  }

  @override
  bool shouldReclip(_SettingsSectionShadowClipper oldClipper) {
    return oldClipper.expanded != expanded;
  }
}

// ── Section widgets ─────────────────────────────────────────────────────

/// Updates section with its own narrow provider subscription.
/// Only rebuilds when update-related settings change.
class _UpdatesSection extends StatelessWidget {
  const _UpdatesSection({required this.cs, required this.androidInfo});

  final ColorScheme cs;
  final Future<AndroidDeviceInfo> androidInfo;

  static int _updateSettingsHash(SettingsProvider sp) => Object.hash(
    sp.updateInterval,
    sp.useFGService,
    sp.enableBackgroundUpdates,
    sp.bgGuardOnWiFi,
    sp.bgGuardWhileCharging,
    sp.checkOnStart,
    sp.checkUpdateOnDetailPage,
    sp.onlyCheckInstalledOrTrackOnlyApps,
    sp.removeOnExternalUninstall,
    sp.parallelDownloads,
    sp.showReinstall,
    sp.includePrereleasesByDefault,
    sp.treatNewAssetSameVersionAsUpdate,
    sp.allowAddingAppsWithoutCheck,
    sp.skipBulkUpdateConfirmation,
    // The background rows below depend on the installer.
    sp.installerMode,
  );

  @override
  Widget build(BuildContext context) {
    // Narrow watch — only rebuild when update-related settings change.
    context.select<SettingsProvider, int>(_updateSettingsHash);
    final SettingsProvider sp = context.read<SettingsProvider>();

    // Grouped under upstream's labels (Background checks / Update checks /
    // Filtering & versions / Installation, v1.7.4 sync D26). Each group is its
    // own card: the M3E card has no label row.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _settingsGroupLabel(context, tr('backgroundChecks'), first: true),
        // Deliberately NOT inside the settings card: a manual trigger for the
        // background update worker's check (all eligible apps, then notify),
        // as opposed to pull-to-refresh's foreground check of only the
        // currently visible list. A manual run only checks: it never installs
        // (upstream 1b0b45e9, UPD-8).
        const _RunBgUpdateCheckNowButton(),
        FutureBuilder<AndroidDeviceInfo>(
          future: androidInfo,
          builder: (context, snapshot) {
            return M3eExpressiveSettingsCard(
              colorScheme: cs,
              items: _backgroundCheckRows(context, sp, snapshot),
            );
          },
        ),
        _settingsGroupLabel(context, tr('updateChecks')),
        M3eExpressiveSettingsCard(colorScheme: cs, items: _updateCheckRows(sp)),
        _settingsGroupLabel(context, tr('filteringAndVersions')),
        M3eExpressiveSettingsCard(
          colorScheme: cs,
          items: _filteringRows(sp, cs),
        ),
        _settingsGroupLabel(context, tr('installation')),
        M3eExpressiveSettingsCard(
          colorScheme: cs,
          items: <Widget>[
            AppSwitchListTile(
              key: const ValueKey<String>('parallel_downloads'),
              title: Text(tr('parallelDownloads')),
              value: sp.parallelDownloads,
              onChanged: (bool value) => sp.parallelDownloads = value,
            ),
            // Mirrors "Allow adding unchecked apps": the explanation lives in the ? icon on
            // the right instead of a subtitle row.
            ListTile(
              key: const ValueKey<String>('show_reinstall'),
              title: Text(tr('showReinstall')),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  HelpHintIcon(
                    message: tr('showReinstallDescription'),
                    padding: EdgeInsets.zero,
                  ),
                  AppSwitch(
                    semanticLabel: tr('showReinstall'),
                    value: sp.showReinstall,
                    onChanged: (bool value) => sp.showReinstall = value,
                  ),
                ],
              ),
              onTap: () => sp.showReinstall = !sp.showReinstall,
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _backgroundCheckRows(
    BuildContext context,
    SettingsProvider sp,
    AsyncSnapshot<AndroidDeviceInfo> snapshot,
  ) {
    final List<Widget> rows = <Widget>[const _UpdateIntervalSlider()];
    // Root installs silently on any Android version, like Shizuku and Dhizuku.
    final bool showBgControls =
        (sp.updateInterval > 0) &&
        (((snapshot.data?.version.sdkInt ?? 0) >= 30) ||
            sp.useShizuku ||
            sp.useDhizuku ||
            sp.installerMode == InstallerMode.root.name);
    if (showBgControls) {
      rows
        ..add(
          ListTile(
            key: const ValueKey<String>('foreground_service_update_checking'),
            title: Text(tr('foregroundServiceForUpdateChecking')),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                HelpHintIcon(
                  message: tr('foregroundServiceReliabilityNote'),
                  padding: EdgeInsets.zero,
                ),
                AppSwitch(
                  semanticLabel: tr('foregroundServiceForUpdateChecking'),
                  value: sp.useFGService,
                  onChanged: (bool value) => sp.useFGService = value,
                ),
              ],
            ),
            onTap: () => sp.useFGService = !sp.useFGService,
          ),
        )
        ..add(
          ListTile(
            key: const ValueKey<String>('background_update_installation'),
            title: Text(tr('enableBackgroundUpdates')),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                HelpHintIcon(
                  message:
                      '${tr('backgroundUpdateReqsExplanation')}\n\n${tr('backgroundUpdateLimitsExplanation')}',
                  padding: EdgeInsets.zero,
                ),
                AppSwitch(
                  semanticLabel: tr('enableBackgroundUpdates'),
                  value: sp.enableBackgroundUpdates,
                  onChanged: (bool value) => sp.enableBackgroundUpdates = value,
                ),
              ],
            ),
            onTap: () =>
                sp.enableBackgroundUpdates = !sp.enableBackgroundUpdates,
          ),
        );
    }
    // The Wi-Fi and charging guards can hold back every background check,
    // not just installs, so they show whenever checks run (upstream #3070).
    // Tri-state since the v1.7.4 sync (upstream #3370, D5); the old switch ON
    // is "Nothing" (see [BgGuardMode]).
    if (sp.updateInterval > 0) {
      rows
        ..add(
          _bgGuardRow(
            context,
            rowKey: 'background_guard_on_wifi',
            label: tr('whenNotOnWiFi'),
            value: sp.bgGuardOnWiFi,
            onChanged: (BgGuardMode mode) => sp.bgGuardOnWiFi = mode,
          ),
        )
        ..add(
          _bgGuardRow(
            context,
            rowKey: 'background_guard_while_charging',
            label: tr('whenNotCharging'),
            value: sp.bgGuardWhileCharging,
            onChanged: (BgGuardMode mode) => sp.bgGuardWhileCharging = mode,
          ),
        );
    }
    return rows;
  }

  List<Widget> _updateCheckRows(SettingsProvider sp) {
    return <Widget>[
      AppSwitchListTile(
        key: const ValueKey<String>('check_updates_on_start'),
        title: Text(tr('checkOnStart')),
        value: sp.checkOnStart,
        onChanged: (bool value) => sp.checkOnStart = value,
      ),
      AppSwitchListTile(
        key: const ValueKey<String>('check_update_on_detail_page'),
        title: Text(tr('checkUpdateOnDetailPage')),
        value: sp.checkUpdateOnDetailPage,
        onChanged: (bool value) => sp.checkUpdateOnDetailPage = value,
      ),
      // Opt-in "Add anyway" when the check during add fails (upstream #3345).
      ListTile(
        key: const ValueKey<String>('allow_adding_apps_without_check'),
        title: Text(tr('allowAddingAppsWithoutCheck')),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            HelpHintIcon(
              message: tr('allowAddingAppsWithoutCheckHelp'),
              padding: EdgeInsets.zero,
            ),
            AppSwitch(
              semanticLabel: tr('allowAddingAppsWithoutCheck'),
              value: sp.allowAddingAppsWithoutCheck,
              onChanged: (bool value) => sp.allowAddingAppsWithoutCheck = value,
            ),
          ],
        ),
        onTap: () =>
            sp.allowAddingAppsWithoutCheck = !sp.allowAddingAppsWithoutCheck,
      ),
      AppSwitchListTile(
        key: const ValueKey<String>('only_check_installed_or_track_only_apps'),
        title: Text(tr('onlyCheckInstalledOrTrackOnlyApps')),
        value: sp.onlyCheckInstalledOrTrackOnlyApps,
        onChanged: (bool value) => sp.onlyCheckInstalledOrTrackOnlyApps = value,
      ),
    ];
  }

  List<Widget> _filteringRows(SettingsProvider sp, ColorScheme cs) {
    return <Widget>[
      const _GlobalApkFilterField(),
      const _GlobalVersionRegExFields(),
      AppSwitchListTile(
        key: const ValueKey<String>('remove_on_external_uninstall'),
        title: Text(tr('removeOnExternalUninstall')),
        value: sp.removeOnExternalUninstall,
        onChanged: (bool value) => sp.removeOnExternalUninstall = value,
      ),
      AppSwitchListTile(
        key: const ValueKey<String>('include_prereleases_by_default'),
        title: Text(tr('includePrereleasesByDefault')),
        value: sp.includePrereleasesByDefault,
        onChanged: (bool value) => sp.includePrereleasesByDefault = value,
      ),
      AppSwitchListTile(
        key: const ValueKey<String>('treat_new_asset_same_version_as_update'),
        title: Text(tr('treatNewAssetSameVersionAsUpdate')),
        value: sp.treatNewAssetSameVersionAsUpdate,
        onChanged: (bool value) => sp.treatNewAssetSameVersionAsUpdate = value,
      ),
      AppSwitchListTile(
        key: const ValueKey<String>('skip_bulk_update_confirmation'),
        title: Text(tr('skipBulkUpdateConfirmation')),
        value: sp.skipBulkUpdateConfirmation,
        onChanged: (bool value) => sp.skipBulkUpdateConfirmation = value,
      ),
      _MinimumUpdateAgeSlider(cs: cs),
    ];
  }

  /// A group label inside the Updates section (above a card).
  Widget _settingsGroupLabel(
    BuildContext context,
    String label, {
    bool first = false,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset,
        first ? 4 : 20,
        kM3eSettingsCardHorizontalInset,
        8,
      ),
      child: appPageCardSectionHeaderLabel(context, label),
    );
  }

  Widget _bgGuardRow(
    BuildContext context, {
    required String rowKey,
    required String label,
    required BgGuardMode value,
    required ValueChanged<BgGuardMode> onChanged,
  }) {
    String modeLabel(BgGuardMode mode) => switch (mode) {
      BgGuardMode.nothing => tr('bgGuardNothing'),
      BgGuardMode.checksOnly => tr('bgGuardChecksOnly'),
      BgGuardMode.checksAndUpdates => tr('bgGuardChecksAndUpdates'),
    };
    return Padding(
      key: ValueKey<String>(rowKey),
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset,
        12,
        kM3eSettingsCardHorizontalInset,
        12,
      ),
      child: appDropdownField<BgGuardMode>(
        // Keyed by value so an import that changes the mode re-seeds it.
        key: ValueKey<String>('${rowKey}_${value.name}'),
        context: context,
        value: value,
        labelText: label,
        menuWidth: appDropdownMenuWidth(
          context,
          BgGuardMode.values.map(modeLabel),
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        items: <DropdownMenuItem<BgGuardMode>>[
          for (final BgGuardMode mode in BgGuardMode.values)
            DropdownMenuItem<BgGuardMode>(
              value: mode,
              child: Text(modeLabel(mode)),
            ),
        ],
        onChanged: (BgGuardMode? mode) {
          if (mode != null) onChanged(mode);
        },
      ),
    );
  }
}

/// Manual trigger for the background update check, shown as the first item in
/// the Updates section (intentionally outside the settings card). Unlike
/// pull-to-refresh — a foreground check of the currently visible list — this
/// runs the actual background worker: check → download → install (when
/// enabled) → notifications, across all eligible apps ([forceAll]).
class _RunBgUpdateCheckNowButton extends StatefulWidget {
  const _RunBgUpdateCheckNowButton();

  @override
  State<_RunBgUpdateCheckNowButton> createState() =>
      _RunBgUpdateCheckNowButtonState();
}

class _RunBgUpdateCheckNowButtonState
    extends State<_RunBgUpdateCheckNowButton> {
  bool _isRunning = false;

  Future<void> _trigger() async {
    if (_isRunning) return;
    setState(() => _isRunning = true);
    // Read the provider before the async gap so we don't touch context after.
    final LogsProvider logs = context.read<LogsProvider>();
    await logs.add(
      'Manual background update check triggered from settings',
      level: LogLevel.info,
    );
    try {
      final String taskId = 'manual_${DateTime.now().millisecondsSinceEpoch}';
      await bgUpdateCheck(taskId, null, forceAll: true);
      await logs.add(
        'Manual background update check completed',
        level: LogLevel.info,
      );
    } catch (e) {
      unawaited(
        logs.add(
          'Manual background update check failed: $e',
          level: LogLevel.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _isRunning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      // No horizontal inset: match the full width of the settings-card rows
      // below (they stretch edge-to-edge in the same Column). Only a small
      // bottom gap separates this action from the toggle group.
      padding: const EdgeInsets.only(bottom: 8),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.tonal(
          onPressed: _isRunning ? null : _trigger,
          // Match the row titles below (ListTile default = bodyLarge, ~16sp),
          // which are larger than the button's default labelLarge (~14sp).
          // Only textStyle is overridden; pill shape and tonal colors still
          // come from the theme's filledButtonTheme.
          style: FilledButton.styleFrom(
            textStyle: Theme.of(context).textTheme.bodyLarge,
          ),
          child: _isRunning
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: LegacyMaterialBridge(
                    child: ExpressiveLoadingIndicator(),
                  ),
                )
              : Text(tr('runBgCheckNow')),
        ),
      ),
    );
  }
}

/// Update-interval slider — a StatefulWidget so drag updates use local state.
/// The SettingsProvider is only written to when the user lifts their finger
/// (onChangeEnd), avoiding a notifyListeners → full-page rebuild on every
/// slider tick during drag.
class _UpdateIntervalSlider extends StatefulWidget {
  const _UpdateIntervalSlider();

  @override
  State<_UpdateIntervalSlider> createState() => _UpdateIntervalSliderState();
}

class _UpdateIntervalSliderState extends State<_UpdateIntervalSlider> {
  double? _dragValue;
  late final FocusNode _sliderFocusNode;

  @override
  void initState() {
    super.initState();
    _sliderFocusNode = FocusNode(canRequestFocus: false, skipTraversal: true);
  }

  @override
  void dispose() {
    _sliderFocusNode.dispose();
    super.dispose();
  }

  static const List<int> _stops = SettingsProvider.updateIntervalStops;

  /// Position 0 is never; the stop at index n sits at n + 1.
  int _intervalForVal(double val) {
    final int index = val.round().clamp(0, _stops.length);
    if (index == 0) {
      return 0;
    }
    return _stops[index - 1];
  }

  /// [SettingsProvider.updateInterval] is always a stop or 0, so this is exact.
  double _valForInterval(int minutes) =>
      minutes == 0 ? 0 : (_stops.indexOf(minutes) + 1).toDouble();

  String _labelForVal(double val) {
    final int minutes = _intervalForVal(val);
    if (minutes == 0) {
      return tr('neverManualOnly');
    }
    if (minutes < 60) {
      return plural('minute', minutes);
    } else if (minutes < 24 * 60) {
      return plural('hour', minutes ~/ 60);
    } else {
      return plural('day', minutes ~/ (24 * 60));
    }
  }

  @override
  Widget build(BuildContext context) {
    final double sliderVal =
        _dragValue ??
        _valForInterval(
          context.select<SettingsProvider, int>((s) => s.updateInterval),
        );
    final String label = _labelForVal(sliderVal);
    final isTV = context.read<SettingsProvider>().isTV;
    // No leading icon. As in [_IntOptionSlider], the outer inset is 8 less
    // than the card's and the title row adds those 8 back, so the title lines
    // up with the card's other rows and with the slider track.
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset - 8,
        8,
        kM3eSettingsCardHorizontalInset - 8,
        8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: DefaultTextStyle.merge(
                    style: m3eSliderTitleStyle(context),
                    child: Row(
                      children: [
                        Expanded(child: Text(tr('bgUpdateCheckInterval'))),
                        Text(label),
                      ],
                    ),
                  ),
                ),
                TVSliderWrapper(
                  value: sliderVal,
                  min: 0,
                  max: _stops.length.toDouble(),
                  divisions: _stops.length,
                  onChanged: (double value) {
                    setState(() => _dragValue = value);
                  },
                  onChangeEnd: (double value) {
                    context.read<SettingsProvider>().updateInterval =
                        _intervalForVal(value);
                    setState(() => _dragValue = null);
                  },
                  child: SliderTheme(
                    data: m3eSliderTheme(context),
                    child: Slider(
                      focusNode: isTV ? _sliderFocusNode : null,
                      value: sliderVal.clamp(0, _stops.length.toDouble()),
                      max: _stops.length.toDouble(),
                      divisions: _stops.length,
                      label: label,
                      onChanged: (double value) {
                        setState(() => _dragValue = value);
                      },
                      onChangeEnd: (double value) {
                        context.read<SettingsProvider>().updateInterval =
                            _intervalForVal(value);
                        setState(() => _dragValue = null);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Global minimum update age (upstream #3004): a release is offered once it's
/// this many days old; an app can set its own. Like [_UpdateIntervalSlider],
/// a drag stays local and the setting is written when the finger lifts.
class _MinimumUpdateAgeSlider extends StatefulWidget {
  const _MinimumUpdateAgeSlider({required this.cs});

  final ColorScheme cs;

  @override
  State<_MinimumUpdateAgeSlider> createState() =>
      _MinimumUpdateAgeSliderState();
}

class _MinimumUpdateAgeSliderState extends State<_MinimumUpdateAgeSlider> {
  double? _dragValue;
  late final FocusNode _sliderFocusNode;

  @override
  void initState() {
    super.initState();
    _sliderFocusNode = FocusNode(canRequestFocus: false, skipTraversal: true);
  }

  @override
  void dispose() {
    _sliderFocusNode.dispose();
    super.dispose();
  }

  static const List<int> _options = minimumUpdateAgeOptions;

  int _daysForVal(double val) =>
      _options[val.round().clamp(0, _options.length - 1)];

  /// The stored value is always an option ([snapMinimumUpdateAgeDays]).
  double _valForDays(int days) => _options.indexOf(days).toDouble();

  String _labelForVal(double val) {
    final int days = _daysForVal(val);
    return days == 0 ? tr('none') : plural('day', days);
  }

  @override
  Widget build(BuildContext context) {
    final double sliderVal =
        _dragValue ??
        _valForDays(
          context.select<SettingsProvider, int>((s) => s.minimumUpdateAgeDays),
        );
    final String label = _labelForVal(sliderVal);
    final bool isTV = context.read<SettingsProvider>().isTV;
    final double max = (_options.length - 1).toDouble();
    void save(double value) {
      context.read<SettingsProvider>().minimumUpdateAgeDays = _daysForVal(
        value,
      );
      setState(() => _dragValue = null);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset,
        8,
        kM3eSettingsCardHorizontalInset,
        8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.hourglass_bottom_rounded,
            color: widget.cs.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: DefaultTextStyle.merge(
                    style: m3eSliderTitleStyle(context),
                    child: Row(
                      children: [
                        Expanded(child: Text(tr('minimumUpdateAgeDays'))),
                        Text(label),
                      ],
                    ),
                  ),
                ),
                TVSliderWrapper(
                  value: sliderVal,
                  min: 0,
                  max: max,
                  divisions: _options.length - 1,
                  onChanged: (double value) {
                    setState(() => _dragValue = value);
                  },
                  onChangeEnd: save,
                  child: SliderTheme(
                    data: m3eSliderTheme(context),
                    child: Slider(
                      focusNode: isTV ? _sliderFocusNode : null,
                      value: sliderVal.clamp(0, max),
                      max: max,
                      divisions: _options.length - 1,
                      label: label,
                      onChanged: (double value) {
                        setState(() => _dragValue = value);
                      },
                      onChangeEnd: save,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Global APK filter (upstream #2979), used by apps without an APK filter of
/// their own. Saved as typed while it's a valid regex or empty.
class _GlobalApkFilterField extends StatefulWidget {
  const _GlobalApkFilterField();

  @override
  State<_GlobalApkFilterField> createState() => _GlobalApkFilterFieldState();
}

class _GlobalApkFilterFieldState extends State<_GlobalApkFilterField> {
  late final TextEditingController _controller;
  String? _stored;
  String? _error;

  @override
  void initState() {
    super.initState();
    _stored = context.read<SettingsProvider>().globalApkFilterRegEx;
    _controller = TextEditingController(text: _stored ?? '');
  }

  // An import can rewrite the pref while this stays mounted; see
  // [_SourceSpecificSectionState.didChangeDependencies].
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final String? stored = context
        .read<SettingsProvider>()
        .globalApkFilterRegEx;
    if (stored != _stored) {
      _stored = stored;
      if (_controller.text.trim() != (stored ?? '')) {
        _controller.text = stored ?? '';
        _error = null;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    final String trimmed = value.trim();
    final String? error = trimmed.isEmpty ? null : regExValidator(trimmed);
    setState(() => _error = error);
    if (error != null) return;
    final SettingsProvider sp = context.read<SettingsProvider>();
    sp.globalApkFilterRegEx = trimmed;
    _stored = sp.globalApkFilterRegEx;
  }

  @override
  Widget build(BuildContext context) {
    // Registers the dependency [didChangeDependencies] syncs from.
    context.select<SettingsProvider, String?>((s) => s.globalApkFilterRegEx);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset,
        12,
        kM3eSettingsCardHorizontalInset,
        12,
      ),
      child: TextField(
        controller: _controller,
        decoration: appPageOutlinedInputDecoration(
          context,
          labelText: tr('globalApkFilterRegEx'),
          isDense: true,
        ).copyWith(errorText: _error),
        onChanged: _onChanged,
      ),
    );
  }
}

/// Global version-trimming regex and its match group (upstream #3368), used
/// by apps without a version regex of their own. Like [_GlobalApkFilterField],
/// the regex is saved as typed while it's valid or empty.
class _GlobalVersionRegExFields extends StatefulWidget {
  const _GlobalVersionRegExFields();

  @override
  State<_GlobalVersionRegExFields> createState() =>
      _GlobalVersionRegExFieldsState();
}

class _GlobalVersionRegExFieldsState extends State<_GlobalVersionRegExFields> {
  late final TextEditingController _regExController;
  late final TextEditingController _matchGroupController;
  String? _storedRegEx;
  String? _storedMatchGroup;
  String? _regExError;

  @override
  void initState() {
    super.initState();
    final SettingsProvider sp = context.read<SettingsProvider>();
    _storedRegEx = sp.globalVersionExtractionRegEx;
    _storedMatchGroup = sp.globalMatchGroupToUse;
    _regExController = TextEditingController(text: _storedRegEx ?? '');
    _matchGroupController = TextEditingController(
      text: _storedMatchGroup ?? '',
    );
  }

  // An import can rewrite the prefs while this stays mounted, as for
  // [_GlobalApkFilterFieldState.didChangeDependencies].
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final SettingsProvider sp = context.read<SettingsProvider>();
    final String? regEx = sp.globalVersionExtractionRegEx;
    if (regEx != _storedRegEx) {
      _storedRegEx = regEx;
      if (_regExController.text.trim() != (regEx ?? '')) {
        _regExController.text = regEx ?? '';
        _regExError = null;
      }
    }
    final String? matchGroup = sp.globalMatchGroupToUse;
    if (matchGroup != _storedMatchGroup) {
      _storedMatchGroup = matchGroup;
      if (_matchGroupController.text.trim() != (matchGroup ?? '')) {
        _matchGroupController.text = matchGroup ?? '';
      }
    }
  }

  @override
  void dispose() {
    _regExController.dispose();
    _matchGroupController.dispose();
    super.dispose();
  }

  void _onRegExChanged(String value) {
    final String trimmed = value.trim();
    final String? error = trimmed.isEmpty ? null : regExValidator(trimmed);
    setState(() => _regExError = error);
    if (error != null) return;
    final SettingsProvider sp = context.read<SettingsProvider>();
    sp.globalVersionExtractionRegEx = trimmed;
    _storedRegEx = sp.globalVersionExtractionRegEx;
  }

  void _onMatchGroupChanged(String value) {
    final SettingsProvider sp = context.read<SettingsProvider>();
    sp.globalMatchGroupToUse = value;
    _storedMatchGroup = sp.globalMatchGroupToUse;
  }

  @override
  Widget build(BuildContext context) {
    // Registers the dependency [didChangeDependencies] syncs from.
    context.select<SettingsProvider, int>(
      (s) =>
          Object.hash(s.globalVersionExtractionRegEx, s.globalMatchGroupToUse),
    );
    final String regExLabel = tr('globalVersionExtractionRegEx');
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset,
        12,
        kM3eSettingsCardHorizontalInset,
        12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _regExController,
            decoration:
                appPageOutlinedInputDecoration(
                  context,
                  labelText: regExLabel,
                  isDense: true,
                ).copyWith(
                  errorText: _regExError,
                  // Warns that pseudo-version apps change version once.
                  suffixIcon: HelpHintIcon(
                    message: tr('globalVersionExtractionRegExHelp'),
                    padding: const EdgeInsets.only(right: 8),
                  ),
                ),
            onChanged: _onRegExChanged,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _matchGroupController,
            decoration: appPageOutlinedInputDecoration(
              context,
              labelText: tr('matchGroupToUseForX', args: [regExLabel]),
              isDense: true,
            ).copyWith(hintText: '\$0'),
            onChanged: _onMatchGroupChanged,
          ),
        ],
      ),
    );
  }
}

/// The Update health section (upstream #1753, v1.7.4 sync D8): its own
/// section, as upstream has it. The global thresholds (each app can override
/// them on its options page; 0, "Disabled", turns a heuristic off), the list
/// marker toggle, and last a row opening the list of flagged apps.
class _UpdateHealthSection extends StatelessWidget {
  const _UpdateHealthSection({required this.cs});

  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    // The sliders select their own values.
    final bool archivedEnabled = context.select<SettingsProvider, bool>(
      (s) => s.updateHealthArchivedEnabled,
    );
    final bool showIndicator = context.select<SettingsProvider, bool>(
      (s) => s.showUpdateHealthIndicator,
    );
    // The count below re-runs only when AppsProvider notifies; a threshold or
    // switch change notifies SettingsProvider, so depend on those too (as the
    // apps list does).
    context.select<SettingsProvider, int>(updateHealthSettingsToken);
    final SettingsProvider sp = context.read<SettingsProvider>();
    // Rebuilds when an app's state or a threshold changes.
    final int flaggedCount = context.select<AppsProvider, int>(
      (AppsProvider ap) => ap.apps.values
          .where(
            (a) =>
                !isUpdateHealthIgnored(a.app) &&
                hasUpdateHealthIssues(a.app, sp),
          )
          .length,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        M3eExpressiveSettingsCard(
          colorScheme: cs,
          items: [
            _IntOptionSlider(
              key: const ValueKey<String>('update_health_stale_release'),
              title: tr('updateHealthStaleReleaseCheck'),
              options: updateHealthDayOptions,
              read: (SettingsProvider s) => s.updateHealthStaleReleaseDays,
              write: (SettingsProvider s, int days) =>
                  s.updateHealthStaleReleaseDays = days,
              labelFor: updateHealthDaysLabel,
            ),
            _IntOptionSlider(
              key: const ValueKey<String>('update_health_stale_version'),
              title: tr('updateHealthStaleVersionCheck'),
              options: updateHealthDayOptions,
              read: (SettingsProvider s) => s.updateHealthStaleVersionDays,
              write: (SettingsProvider s, int days) =>
                  s.updateHealthStaleVersionDays = days,
              labelFor: updateHealthDaysLabel,
            ),
            _IntOptionSlider(
              key: const ValueKey<String>('update_health_failed_checks'),
              title: tr('updateHealthFailedChecksCheck'),
              options: updateHealthFailedChecksOptions,
              read: (SettingsProvider s) => s.updateHealthFailedChecksCount,
              write: (SettingsProvider s, int count) =>
                  s.updateHealthFailedChecksCount = count,
              labelFor: updateHealthFailedChecksLabel,
            ),
            _IntOptionSlider(
              key: const ValueKey<String>('update_health_filtered_releases'),
              title: tr('updateHealthFilteredReleasesCheck'),
              options: updateHealthFilteredReleasesOptions,
              read: (SettingsProvider s) => s.updateHealthFilteredReleasesCount,
              write: (SettingsProvider s, int count) =>
                  s.updateHealthFilteredReleasesCount = count,
              labelFor: updateHealthFilteredReleasesLabel,
            ),
            AppSwitchListTile(
              key: const ValueKey<String>('update_health_archived'),
              title: Text(tr('updateHealthArchivedCheck')),
              value: archivedEnabled,
              onChanged: (bool value) => sp.updateHealthArchivedEnabled = value,
            ),
            AppSwitchListTile(
              key: const ValueKey<String>('show_update_health_indicator'),
              title: Text(tr('showUpdateHealthIndicator')),
              value: showIndicator,
              onChanged: (bool value) => sp.showUpdateHealthIndicator = value,
            ),
            ListTile(
              key: const ValueKey<String>('update_health_detected_issues'),
              title: Text(tr('updateHealthDetectedIssues')),
              subtitle: flaggedCount > 0
                  ? Text(plural('apps', flaggedCount))
                  : null,
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.push(
                context,
                slideUpPageRoute((_) => const UpdateHealthPage()),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// A settings slider over a fixed list of int [options], shaped like
/// [_MinimumUpdateAgeSlider]: a drag stays local and [write] runs when the
/// finger lifts. [read] must return one of [options] (the getters snap).
class _IntOptionSlider extends StatefulWidget {
  const _IntOptionSlider({
    super.key,
    required this.title,
    required this.options,
    required this.read,
    required this.write,
    required this.labelFor,
  });

  final String title;
  final List<int> options;
  final int Function(SettingsProvider settings) read;
  final void Function(SettingsProvider settings, int value) write;
  final String Function(int value) labelFor;

  @override
  State<_IntOptionSlider> createState() => _IntOptionSliderState();
}

class _IntOptionSliderState extends State<_IntOptionSlider> {
  double? _dragValue;
  late final FocusNode _sliderFocusNode;

  @override
  void initState() {
    super.initState();
    _sliderFocusNode = FocusNode(canRequestFocus: false, skipTraversal: true);
  }

  @override
  void dispose() {
    _sliderFocusNode.dispose();
    super.dispose();
  }

  int _valueForVal(double val) =>
      widget.options[val.round().clamp(0, widget.options.length - 1)];

  double _valForValue(int value) {
    final int index = widget.options.indexOf(value);
    return (index < 0 ? 0 : index).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final double sliderVal =
        _dragValue ??
        _valForValue(context.select<SettingsProvider, int>(widget.read));
    final String label = widget.labelFor(_valueForVal(sliderVal));
    final bool isTV = context.read<SettingsProvider>().isTV;
    final double max = (widget.options.length - 1).toDouble();
    void save(double value) {
      widget.write(context.read<SettingsProvider>(), _valueForVal(value));
      setState(() => _dragValue = null);
    }

    // No leading icon (the section title has one). The outer inset is 8 less
    // than the card's, and the title row adds those 8 back, so the title
    // lines up with the card's other rows and with the slider track.
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset - 8,
        8,
        kM3eSettingsCardHorizontalInset - 8,
        8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: DefaultTextStyle.merge(
                    style: m3eSliderTitleStyle(context),
                    child: Row(
                      children: [
                        Expanded(child: Text(widget.title)),
                        const SizedBox(width: 8),
                        Text(label),
                      ],
                    ),
                  ),
                ),
                TVSliderWrapper(
                  value: sliderVal,
                  min: 0,
                  max: max,
                  divisions: widget.options.length - 1,
                  onChanged: (double value) {
                    setState(() => _dragValue = value);
                  },
                  onChangeEnd: save,
                  child: SliderTheme(
                    data: m3eSliderTheme(context),
                    child: Slider(
                      focusNode: isTV ? _sliderFocusNode : null,
                      value: sliderVal.clamp(0, max),
                      max: max,
                      divisions: widget.options.length - 1,
                      label: label,
                      onChanged: (double value) {
                        setState(() => _dragValue = value);
                      },
                      onChangeEnd: save,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Source-specific settings section — reads/writes generic source config.
class _SourceSpecificSection extends StatefulWidget {
  const _SourceSpecificSection({super.key});

  @override
  State<_SourceSpecificSection> createState() => _SourceSpecificSectionState();
}

class _SourceSpecificSectionState extends State<_SourceSpecificSection> {
  late final TextEditingController _githubPatController;
  late final TextEditingController _hubProxyController;
  late final TextEditingController _gitlabPatController;
  late final TextEditingController _codebergTokenController;
  late final TextEditingController _giteeTokenController;
  // Stored pref values as of the last sync, so [didChangeDependencies] can tell
  // an external write (a backup import rewrites these keys with no user
  // involvement) apart from the user's own unsaved typing.
  String _storedGithubPat = '';
  String _storedHubProxy = '';
  String _storedGitlabPat = '';
  String _storedCodebergToken = '';
  String _storedGiteeToken = '';
  bool _githubChecking = false;
  bool _gitlabChecking = false;
  bool _codebergChecking = false;
  bool _giteeChecking = false;

  bool get isGithubDirty {
    final String currentText = _githubPatController.text.trim();
    final SettingsProvider sp = context.read<SettingsProvider>();
    final String savedText = sp.getSettingString(GitHub.githubCredsKey) ?? '';
    return currentText != savedText;
  }

  bool get isGitlabDirty {
    final String currentText = _gitlabPatController.text.trim();
    final SettingsProvider sp = context.read<SettingsProvider>();
    final String savedText = sp.getSettingString('gitlab-creds') ?? '';
    return currentText != savedText;
  }

  bool get isGiteeDirty {
    final String currentText = _giteeTokenController.text.trim();
    final SettingsProvider sp = context.read<SettingsProvider>();
    final String savedText = sp.getSettingString(Gitee.tokenKey) ?? '';
    return currentText != savedText;
  }

  bool get isCodebergDirty {
    final String currentText = _codebergTokenController.text.trim();
    final SettingsProvider sp = context.read<SettingsProvider>();
    final String savedText = sp.getSettingString(Codeberg.tokenKey) ?? '';
    return currentText != savedText;
  }

  void discardChanges() {
    final SettingsProvider sp = context.read<SettingsProvider>();
    _storedGithubPat = sp.getSettingString(GitHub.githubCredsKey) ?? '';
    _storedGitlabPat = sp.getSettingString('gitlab-creds') ?? '';
    _storedCodebergToken = sp.getSettingString(Codeberg.tokenKey) ?? '';
    _storedGiteeToken = sp.getSettingString(Gitee.tokenKey) ?? '';
    _githubPatController.text = _storedGithubPat;
    _gitlabPatController.text = _storedGitlabPat;
    _codebergTokenController.text = _storedCodebergToken;
    _giteeTokenController.text = _storedGiteeToken;
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    final SettingsProvider sp = context.read<SettingsProvider>();
    _storedGithubPat = sp.getSettingString(GitHub.githubCredsKey) ?? '';
    _storedHubProxy = sp.getSettingString(GitHub.githubReqPrefixKey) ?? '';
    _storedGitlabPat = sp.getSettingString('gitlab-creds') ?? '';
    _storedCodebergToken = sp.getSettingString(Codeberg.tokenKey) ?? '';
    _storedGiteeToken = sp.getSettingString(Gitee.tokenKey) ?? '';
    _githubPatController = TextEditingController(text: _storedGithubPat);
    _hubProxyController = TextEditingController(text: _storedHubProxy);
    _gitlabPatController = TextEditingController(text: _storedGitlabPat);
    _codebergTokenController = TextEditingController(
      text: _storedCodebergToken,
    );
    _giteeTokenController = TextEditingController(text: _storedGiteeToken);
  }

  // Home keeps every tab mounted, so this section - and the controllers seeded
  // once in initState - survives an import run on the Import/Export tab.
  // Nothing else re-reads the prefs, so the fields kept showing the pre-import
  // text and the dirty getters above read that stale text as unsaved user
  // input, raising the discard-changes dialog over an edit nobody made.
  //
  // Both guards matter: the stored-value comparison limits re-seeding to
  // external writes so genuine unsaved typing isn't wiped by an unrelated
  // settings notification, and the text comparison skips a write the field
  // already reflects (the hub proxy saves on every keystroke, and assigning
  // `text` would drop the cursor to the end mid-edit).
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final SettingsProvider sp = context.read<SettingsProvider>();
    final String storedGithubPat =
        sp.getSettingString(GitHub.githubCredsKey) ?? '';
    if (storedGithubPat != _storedGithubPat) {
      _storedGithubPat = storedGithubPat;
      if (_githubPatController.text != storedGithubPat) {
        _githubPatController.text = storedGithubPat;
      }
    }
    final String storedHubProxy =
        sp.getSettingString(GitHub.githubReqPrefixKey) ?? '';
    if (storedHubProxy != _storedHubProxy) {
      _storedHubProxy = storedHubProxy;
      if (_hubProxyController.text != storedHubProxy) {
        _hubProxyController.text = storedHubProxy;
      }
    }
    final String storedGitlabPat = sp.getSettingString('gitlab-creds') ?? '';
    if (storedGitlabPat != _storedGitlabPat) {
      _storedGitlabPat = storedGitlabPat;
      if (_gitlabPatController.text != storedGitlabPat) {
        _gitlabPatController.text = storedGitlabPat;
      }
    }
    final String storedCodebergToken =
        sp.getSettingString(Codeberg.tokenKey) ?? '';
    if (storedCodebergToken != _storedCodebergToken) {
      _storedCodebergToken = storedCodebergToken;
      if (_codebergTokenController.text != storedCodebergToken) {
        _codebergTokenController.text = storedCodebergToken;
      }
    }
    final String storedGiteeToken = sp.getSettingString(Gitee.tokenKey) ?? '';
    if (storedGiteeToken != _storedGiteeToken) {
      _storedGiteeToken = storedGiteeToken;
      if (_giteeTokenController.text != storedGiteeToken) {
        _giteeTokenController.text = storedGiteeToken;
      }
    }
  }

  @override
  void dispose() {
    _githubPatController.dispose();
    _hubProxyController.dispose();
    _gitlabPatController.dispose();
    _codebergTokenController.dispose();
    _giteeTokenController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SettingsProvider sp = context.watch<SettingsProvider>();
    final ColorScheme cs = Theme.of(context).colorScheme;

    return M3eExpressiveSettingsCard(
      colorScheme: cs,
      items: [
        // Opt-in pinning for GitHub, Codeberg, GitLab and RuStore requests
        // (upstream #3065, requested in #2916).
        ListTile(
          title: Text(tr('enableCertificatePinning')),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              HelpHintIcon(
                message: tr('enableCertificatePinningHelp'),
                size: 20,
                padding: EdgeInsets.zero,
              ),
              AppSwitch(
                semanticLabel: tr('enableCertificatePinning'),
                value: sp.enableCertificatePinning,
                onChanged: (bool value) => sp.enableCertificatePinning = value,
              ),
            ],
          ),
          onTap: () =>
              sp.enableCertificatePinning = !sp.enableCertificatePinning,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            12,
            kM3eSettingsCardTrailingInset,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    tr('personalAccessTokenPAT'),
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  HelpHintIcon(
                    message: tr('patExplanationTooltip'),
                    size: 18,
                    padding: const EdgeInsets.only(left: 8),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _githubPatController,
                      obscureText: true,
                      decoration:
                          appPageOutlinedInputDecoration(
                            context,
                            labelText: tr('githubPATLabel'),
                            isDense: true,
                          ).copyWith(
                            suffixIcon: IconButton(
                              icon: const Icon(Icons.open_in_new_rounded),
                              onPressed: () => _openExternalUrl(
                                'https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens',
                              ),
                              tooltip: tr('about'),
                            ),
                          ),
                      onChanged: (val) {
                        setState(() {});
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Builder(
                    builder: (context) {
                      final String enteredText = _githubPatController.text
                          .trim();
                      final String savedText =
                          sp.getSettingString(GitHub.githubCredsKey) ?? '';
                      final bool isDirty = enteredText != savedText;
                      final bool isValidated = GitHub.hasValidatedPAT(
                        enteredText,
                        sp,
                      );
                      final bool buttonIsEnabled =
                          isDirty || (enteredText.isNotEmpty && !isValidated);

                      return SizedBox(
                        width: 48,
                        height: 56,
                        child: Center(
                          child: _githubChecking
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: ExpressiveLoadingIndicator(
                                    color: cs.primary,
                                    constraints: const BoxConstraints.tightFor(
                                      width: 20,
                                      height: 20,
                                    ),
                                  ),
                                )
                              // Show the validated shield only when the PAT is
                              // BOTH validated AND actually saved (!isDirty).
                              // Keying the shield on the stored fingerprint
                              // alone hid the save button when a matching
                              // fingerprint existed without saved creds (e.g.
                              // validated via the add-app form), stranding the
                              // field dirty with no way to persist it.
                              : (GitHub.hasValidatedPAT(enteredText, sp) &&
                                        !isDirty
                                    ? Tooltip(
                                        message: tr('githubPATValidated'),
                                        child: Icon(
                                          Icons.verified_user,
                                          color: cs.primary,
                                        ),
                                      )
                                    : IconButton.filledTonal(
                                        icon: const Icon(Icons.save_rounded),
                                        onPressed: buttonIsEnabled
                                            ? () async {
                                                FocusManager
                                                    .instance
                                                    .primaryFocus
                                                    ?.unfocus();
                                                if (enteredText.isEmpty) {
                                                  sp.setSettingString(
                                                    GitHub.githubCredsKey,
                                                    '',
                                                  );
                                                  GitHub.clearPATValidation(sp);
                                                  ScaffoldMessenger.of(context)
                                                      .showSnackBar(
                                                        buildAppSnackBar(
                                                          context,
                                                          tr('dismiss'),
                                                        ),
                                                      );
                                                  setState(() {});
                                                  return;
                                                }
                                                setState(() {
                                                  _githubChecking = true;
                                                });
                                                final String? error =
                                                    await GitHub.validatePAT(
                                                      enteredText,
                                                    );
                                                if (!context.mounted) return;
                                                setState(() {
                                                  _githubChecking = false;
                                                });
                                                if (error == null) {
                                                  sp.setSettingString(
                                                    GitHub.githubCredsKey,
                                                    enteredText,
                                                  );
                                                  GitHub.storePATValidation(
                                                    enteredText,
                                                    sp,
                                                  );
                                                  ScaffoldMessenger.of(
                                                    context,
                                                  ).showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      tr('githubPATValidated'),
                                                      type: ToastType.success,
                                                    ),
                                                  );
                                                } else {
                                                  ScaffoldMessenger.of(context)
                                                      .showSnackBar(
                                                        buildAppSnackBar(
                                                          context,
                                                          error,
                                                          type: ToastType.error,
                                                        ),
                                                      );
                                                }
                                              }
                                            : null,
                                      )),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            12,
            kM3eSettingsCardHorizontalInset,
            12,
          ),
          child: TextField(
            controller: _hubProxyController,
            decoration:
                appPageOutlinedInputDecoration(
                  context,
                  labelText: tr('GHReqPrefix'),
                  hintText: 'gh-proxy.org',
                  isDense: true,
                ).copyWith(
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.open_in_new_rounded),
                    onPressed: () => _openExternalUrl(
                      'https://github.com/sky22333/hubproxy',
                    ),
                    tooltip: tr('about'),
                  ),
                ),
            onChanged: (val) {
              sp.setSettingString(GitHub.githubReqPrefixKey, val.trim());
            },
          ),
        ),
        AppSwitchListTile(
          title: Text(tr('GHReqPrefixUseToken')),
          value: sp.getSettingBool(GitHub.githubReqPrefixUseTokenKey) ?? false,
          onChanged: (val) {
            sp.setSettingBool(GitHub.githubReqPrefixUseTokenKey, val);
          },
        ),
        AppSwitchListTile(
          title: Text(tr('repoRenamedCheck')),
          value: sp.getSettingBool('checkRepoRename') ?? false,
          onChanged: (val) {
            sp.setSettingBool('checkRepoRename', val);
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            12,
            kM3eSettingsCardTrailingInset,
            12,
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _gitlabPatController,
                  obscureText: true,
                  decoration:
                      appPageOutlinedInputDecoration(
                        context,
                        labelText: tr('gitlabPATLabel'),
                        isDense: true,
                      ).copyWith(
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.open_in_new_rounded),
                          onPressed: () => _openExternalUrl(
                            'https://docs.gitlab.com/ee/user/profile/personal_access_tokens.html#create-a-personal-access-token',
                          ),
                          tooltip: tr('about'),
                        ),
                      ),
                  onChanged: (val) {
                    setState(() {});
                  },
                ),
              ),
              const SizedBox(width: 8),
              Builder(
                builder: (context) {
                  final String enteredText = _gitlabPatController.text.trim();
                  final String savedText =
                      sp.getSettingString('gitlab-creds') ?? '';
                  final bool isDirty = enteredText != savedText;
                  final bool isValidated = GitLab.hasValidatedPAT(
                    enteredText,
                    sp,
                  );
                  final bool buttonIsEnabled =
                      isDirty || (enteredText.isNotEmpty && !isValidated);

                  return SizedBox(
                    width: 48,
                    height: 56,
                    child: Center(
                      child: _gitlabChecking
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: ExpressiveLoadingIndicator(
                                color: cs.primary,
                                constraints: const BoxConstraints.tightFor(
                                  width: 20,
                                  height: 20,
                                ),
                              ),
                            )
                          // Shield only when validated AND saved (see the GitHub
                          // field above for why fingerprint-alone is wrong).
                          : (GitLab.hasValidatedPAT(enteredText, sp) && !isDirty
                                ? Tooltip(
                                    message: tr('gitlabPATValidated'),
                                    child: Icon(
                                      Icons.verified_user,
                                      color: cs.primary,
                                    ),
                                  )
                                : IconButton.filledTonal(
                                    icon: const Icon(Icons.save_rounded),
                                    onPressed: buttonIsEnabled
                                        ? () async {
                                            FocusManager.instance.primaryFocus
                                                ?.unfocus();
                                            if (enteredText.isEmpty) {
                                              sp.setSettingString(
                                                'gitlab-creds',
                                                '',
                                              );
                                              GitLab.clearPATValidation(sp);
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      tr('dismiss'),
                                                    ),
                                                  );
                                              setState(() {});
                                              return;
                                            }
                                            setState(() {
                                              _gitlabChecking = true;
                                            });
                                            final String? error =
                                                await GitLab.validatePAT(
                                                  enteredText,
                                                );
                                            if (!context.mounted) return;
                                            setState(() {
                                              _gitlabChecking = false;
                                            });
                                            if (error == null) {
                                              sp.setSettingString(
                                                'gitlab-creds',
                                                enteredText,
                                              );
                                              GitLab.storePATValidation(
                                                enteredText,
                                                sp,
                                              );
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      tr('gitlabPATValidated'),
                                                      type: ToastType.success,
                                                    ),
                                                  );
                                            } else {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      error,
                                                      type: ToastType.error,
                                                    ),
                                                  );
                                            }
                                          }
                                        : null,
                                  )),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        // codeberg.org only: a Forgejo instance's token is set per app, so
        // this one never goes to another host (D15). Saved and validated like
        // the GitLab PAT above.
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            12,
            kM3eSettingsCardTrailingInset,
            12,
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codebergTokenController,
                  obscureText: true,
                  decoration:
                      appPageOutlinedInputDecoration(
                        context,
                        labelText: tr('codebergTokenLabel'),
                        isDense: true,
                      ).copyWith(
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.open_in_new_rounded),
                          onPressed: () =>
                              _openExternalUrl(Codeberg.tokenHelpUrl),
                          tooltip: tr('about'),
                        ),
                      ),
                  onChanged: (val) {
                    setState(() {});
                  },
                ),
              ),
              const SizedBox(width: 8),
              Builder(
                builder: (context) {
                  final String enteredText = _codebergTokenController.text
                      .trim();
                  final String savedText =
                      sp.getSettingString(Codeberg.tokenKey) ?? '';
                  final bool isDirty = enteredText != savedText;
                  final bool isValidated = Codeberg.hasValidatedToken(
                    enteredText,
                    sp,
                  );
                  final bool buttonIsEnabled =
                      isDirty || (enteredText.isNotEmpty && !isValidated);

                  return SizedBox(
                    width: 48,
                    height: 56,
                    child: Center(
                      child: _codebergChecking
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: ExpressiveLoadingIndicator(
                                color: cs.primary,
                                constraints: const BoxConstraints.tightFor(
                                  width: 20,
                                  height: 20,
                                ),
                              ),
                            )
                          // Shield only when validated AND saved (see the GitHub
                          // field above for why fingerprint-alone is wrong).
                          : (isValidated && !isDirty
                                ? Tooltip(
                                    message: tr('codebergTokenValidated'),
                                    child: Icon(
                                      Icons.verified_user,
                                      color: cs.primary,
                                    ),
                                  )
                                : IconButton.filledTonal(
                                    icon: const Icon(Icons.save_rounded),
                                    onPressed: buttonIsEnabled
                                        ? () async {
                                            FocusManager.instance.primaryFocus
                                                ?.unfocus();
                                            if (enteredText.isEmpty) {
                                              _storedCodebergToken = '';
                                              sp.setSettingString(
                                                Codeberg.tokenKey,
                                                '',
                                              );
                                              Codeberg.clearTokenValidation(sp);
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      tr('dismiss'),
                                                    ),
                                                  );
                                              setState(() {});
                                              return;
                                            }
                                            setState(() {
                                              _codebergChecking = true;
                                            });
                                            final String? error =
                                                await Codeberg.validateToken(
                                                  enteredText,
                                                );
                                            if (!context.mounted) return;
                                            setState(() {
                                              _codebergChecking = false;
                                            });
                                            if (error == null) {
                                              _storedCodebergToken =
                                                  enteredText;
                                              sp.setSettingString(
                                                Codeberg.tokenKey,
                                                enteredText,
                                              );
                                              Codeberg.storeTokenValidation(
                                                enteredText,
                                                sp,
                                              );
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                buildAppSnackBar(
                                                  context,
                                                  tr('codebergTokenValidated'),
                                                  type: ToastType.success,
                                                ),
                                              );
                                            } else {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      error,
                                                      type: ToastType.error,
                                                    ),
                                                  );
                                            }
                                          }
                                        : null,
                                  )),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        // Gitee: this token only ever goes to gitee.com, and saving it validates
        // it first (see Gitee.validateToken), so a wrong token never lands in
        // prefs. Same shape as the rows above.
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            12,
            kM3eSettingsCardTrailingInset,
            12,
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _giteeTokenController,
                  obscureText: true,
                  decoration:
                      appPageOutlinedInputDecoration(
                        context,
                        labelText: tr('giteeTokenLabel'),
                        isDense: true,
                      ).copyWith(
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.open_in_new_rounded),
                          onPressed: () => _openExternalUrl(Gitee.tokenHelpUrl),
                          tooltip: tr('about'),
                        ),
                      ),
                  onChanged: (val) {
                    setState(() {});
                  },
                ),
              ),
              const SizedBox(width: 8),
              Builder(
                builder: (context) {
                  final String enteredText = _giteeTokenController.text.trim();
                  final String savedText =
                      sp.getSettingString(Gitee.tokenKey) ?? '';
                  final bool isDirty = enteredText != savedText;
                  final bool isValidated = Gitee.hasValidatedToken(
                    enteredText,
                    sp,
                  );
                  final bool buttonIsEnabled =
                      isDirty || (enteredText.isNotEmpty && !isValidated);

                  return SizedBox(
                    width: 48,
                    height: 56,
                    child: Center(
                      child: _giteeChecking
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: ExpressiveLoadingIndicator(
                                color: cs.primary,
                                constraints: const BoxConstraints.tightFor(
                                  width: 20,
                                  height: 20,
                                ),
                              ),
                            )
                          // Shield only when validated AND saved, like the rows
                          // above: a fingerprint alone can belong to old text.
                          : (isValidated && !isDirty
                                ? Tooltip(
                                    message: tr('giteeTokenValidated'),
                                    child: Icon(
                                      Icons.verified_user,
                                      color: cs.primary,
                                    ),
                                  )
                                : IconButton.filledTonal(
                                    icon: const Icon(Icons.save_rounded),
                                    onPressed: buttonIsEnabled
                                        ? () async {
                                            FocusManager.instance.primaryFocus
                                                ?.unfocus();
                                            if (enteredText.isEmpty) {
                                              _storedGiteeToken = '';
                                              sp.setSettingString(
                                                Gitee.tokenKey,
                                                '',
                                              );
                                              Gitee.clearTokenValidation(sp);
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      tr('dismiss'),
                                                    ),
                                                  );
                                              setState(() {});
                                              return;
                                            }
                                            setState(() {
                                              _giteeChecking = true;
                                            });
                                            final String? error =
                                                await Gitee.validateToken(
                                                  enteredText,
                                                );
                                            if (!context.mounted) return;
                                            setState(() {
                                              _giteeChecking = false;
                                            });
                                            if (error == null) {
                                              _storedGiteeToken = enteredText;
                                              sp.setSettingString(
                                                Gitee.tokenKey,
                                                enteredText,
                                              );
                                              Gitee.storeTokenValidation(
                                                enteredText,
                                                sp,
                                              );
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      tr('giteeTokenValidated'),
                                                      type: ToastType.success,
                                                    ),
                                                  );
                                            } else {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      error,
                                                      type: ToastType.error,
                                                    ),
                                                  );
                                            }
                                          }
                                        : null,
                                  )),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Themes section — delegates to external themes settings widget,
/// using the existing optimized context.select pattern.
class _ThemesSettingsSection extends StatelessWidget {
  const _ThemesSettingsSection({required this.androidInfoFuture});

  final Future<AndroidDeviceInfo> androidInfoFuture;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return M3eExpressiveSettingsCard(
      colorScheme: cs,
      items: buildThemesSettingsCardItems(context, androidInfoFuture),
    );
  }
}

/// Appearance section — locale, UI scale slider, card-corner slider, toggles.
class _AppearanceSection extends StatelessWidget {
  const _AppearanceSection();

  static int _appearanceSettingsHash(SettingsProvider sp) => Object.hash(
    sp.forcedLocale?.toLanguageTag(),
    sp.appUiScale,
    sp.cardCornerScale,
    sp.showAppWebpage,
    sp.updateButtonsAtTopOfAppPage,
    sp.highlightTouchTargets,
    sp.alwaysUsePhoneLayout,
    sp.customFontPath,
  );

  @override
  Widget build(BuildContext context) {
    context.select<SettingsProvider, int>(_appearanceSettingsHash);
    final SettingsProvider sp = context.read<SettingsProvider>();
    final ColorScheme cs = Theme.of(context).colorScheme;

    return M3eExpressiveSettingsCard(
      colorScheme: cs,
      items: [
        if (AppLanguage.usesSystemSetting)
          const _SystemLanguageTile()
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(
              kM3eSettingsCardHorizontalInset,
              12,
              kM3eSettingsCardHorizontalInset,
              4,
            ),
            child: _LocaleMenu(sp: sp),
          ),
        _CustomFontTile(sp: sp),
        const _UiScaleSlider(),
        const _CardCornerScaleSlider(),
        AppSwitchListTile(
          title: Text(tr('updateButtonsAtTopOfAppPage')),
          value: sp.updateButtonsAtTopOfAppPage,
          onChanged: (value) => sp.updateButtonsAtTopOfAppPage = value,
        ),
        AppSwitchListTile(
          title: Text(tr('alwaysUsePhoneLayout')),
          value: sp.alwaysUsePhoneLayout,
          onChanged: (value) => sp.alwaysUsePhoneLayout = value,
        ),
        AppSwitchListTile(
          title: Text(tr('showWebInAppView')),
          value: sp.showAppWebpage,
          onChanged: (value) => sp.showAppWebpage = value,
        ),
        AppSwitchListTile(
          title: Text(tr('highlightTouchTargets')),
          value: sp.highlightTouchTargets,
          onChanged: (value) => sp.highlightTouchTargets = value,
        ),
      ],
    );
  }
}

class _CustomFontTile extends StatelessWidget {
  const _CustomFontTile({required this.sp});

  final SettingsProvider sp;

  String? _readFontName(Uint8List bytes) {
    try {
      final ByteData data = ByteData.view(bytes.buffer);
      if (data.lengthInBytes < 12) return null;

      final int numTables = data.getUint16(4, Endian.big);
      if (data.lengthInBytes < 12 + (numTables * 16)) return null;

      int? nameTableOffset;
      for (int i = 0; i < numTables; i++) {
        final int recordOffset = 12 + (i * 16);
        final int tag1 = data.getUint8(recordOffset);
        final int tag2 = data.getUint8(recordOffset + 1);
        final int tag3 = data.getUint8(recordOffset + 2);
        final int tag4 = data.getUint8(recordOffset + 3);
        if (tag1 == 110 && tag2 == 97 && tag3 == 109 && tag4 == 101) {
          // "name"
          nameTableOffset = data.getUint32(recordOffset + 8, Endian.big);
          break;
        }
      }

      if (nameTableOffset == null || nameTableOffset >= data.lengthInBytes) {
        return null;
      }

      final int count = data.getUint16(nameTableOffset + 2, Endian.big);
      final int stringOffset = data.getUint16(nameTableOffset + 4, Endian.big);

      final int stringStorageStart = nameTableOffset + stringOffset;
      if (stringStorageStart >= data.lengthInBytes) return null;

      String? fontFamilyName;
      String? fullFontName;

      for (int i = 0; i < count; i++) {
        final int recordPos = nameTableOffset + 6 + (i * 12);
        if (recordPos + 12 > data.lengthInBytes) break;

        final int platformID = data.getUint16(recordPos, Endian.big);
        final int nameID = data.getUint16(recordPos + 6, Endian.big);
        final int length = data.getUint16(recordPos + 8, Endian.big);
        final int offset = data.getUint16(recordPos + 10, Endian.big);

        if (nameID == 4 || nameID == 1) {
          final int start = stringStorageStart + offset;
          if (start + length > data.lengthInBytes) continue;

          final Uint8List nameBytes = bytes.sublist(start, start + length);
          String nameStr = '';

          if (platformID == 3 || platformID == 0) {
            final buffer = StringBuffer();
            for (int j = 0; j < nameBytes.length; j += 2) {
              if (j + 1 < nameBytes.length) {
                final int charCode = (nameBytes[j] << 8) | nameBytes[j + 1];
                if (charCode != 0) {
                  buffer.writeCharCode(charCode);
                }
              }
            }
            nameStr = buffer.toString().trim();
          } else {
            nameStr = utf8.decode(nameBytes, allowMalformed: true).trim();
          }

          if (nameStr.isNotEmpty) {
            if (nameID == 4) {
              fullFontName = nameStr;
            } else {
              fontFamilyName = nameStr;
            }
          }
        }
      }

      return fullFontName ?? fontFamilyName;
    } catch (_) {}
    return null;
  }

  Future<void> _pickFont(BuildContext context) async {
    try {
      final bool? proceed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          return AlertDialog(
            title: Text(tr('settingsCustomFontChoose')),
            contentPadding: appDialogContentPadding,
            content: Text(tr('settingsCustomFontChooseExplanation')),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(tr('cancel')),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(tr('pick')),
              ),
            ],
          );
        },
      );
      if (proceed != true) return;

      // Any file: fonts have no MIME type every phone agrees on. What isn't a
      // TTF or OTF font is turned down below.
      final PickedDocument? picked = await pickFile();
      if (picked == null) return;
      final Uint8List bytes = picked.bytes;
      final String? pickedName = picked.name;
      final String? nameExt = pickedName != null && pickedName.contains('.')
          ? pickedName.split('.').last.toLowerCase()
          : null;
      if (nameExt != null && nameExt != 'ttf' && nameExt != 'otf') {
        throw FormatException('Not a TTF or OTF font: $pickedName');
      }
      // With no name to go by, an OpenType font with CFF outlines starts with
      // `OTTO`; the others are TrueType.
      final String ext =
          nameExt ??
          (bytes.length >= 4 && ascii.decode(bytes.sublist(0, 4)) == 'OTTO'
              ? 'otf'
              : 'ttf');

      final Directory appDocDir = await getApplicationDocumentsDirectory();
      final Directory fontsDir = Directory('${appDocDir.path}/fonts');
      await fontsDir.create(recursive: true);
      final String targetPath = '${fontsDir.path}/custom_font.$ext';

      // Read font name from metadata
      final String? parsedName = _readFontName(bytes);
      final String displayName = parsedName ?? pickedName ?? 'custom_font.$ext';

      // Verify the font by temporarily loading it
      final FontLoader fontLoader = FontLoader('TempCustomFontTest');
      fontLoader.addFont(Future.value(bytes.buffer.asByteData()));
      await fontLoader.load();

      // Write font to destination
      final File targetFile = File(targetPath);
      await targetFile.writeAsBytes(bytes);

      sp.customFontName = displayName;
      sp.customFontPath = targetPath;

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            context,
            tr('settingsCustomFontSuccess'),
            type: ToastType.success,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            context,
            tr('settingsCustomFontErrorInvalid'),
            type: ToastType.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? currentPath = sp.customFontPath;
    final String subtitleText = currentPath != null
        ? (sp.customFontName ?? currentPath.split(Platform.pathSeparator).last)
        : tr('settingsCustomFontDefault');

    return ListTile(
      title: Text(tr('settingsCustomFontTitle')),
      subtitle: Text(subtitleText),
      leading: const Icon(Icons.font_download_outlined),
      trailing: currentPath != null
          ? IconButton.filledTonal(
              icon: const Icon(Icons.close_rounded),
              onPressed: () {
                sp.customFontName = null;
                sp.customFontPath = null;
                ScaffoldMessenger.of(context).showSnackBar(
                  buildAppSnackBar(
                    context,
                    tr('settingsCustomFontResetSuccess'),
                    type: ToastType.success,
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
            )
          : null,
      onTap: () => _pickFont(context),
    );
  }
}

class _LocaleMenu extends StatelessWidget {
  const _LocaleMenu({required this.sp});

  final SettingsProvider sp;

  @override
  Widget build(BuildContext context) {
    return appDropdownField<String>(
      key: ValueKey(sp.forcedLocale?.toLanguageTag() ?? '_system'),
      context: context,
      value: sp.forcedLocale?.toLanguageTag() ?? '_system',
      labelText: tr('language'),
      menuWidth: appDropdownMenuWidth(
        context,
        [
          tr('followSystem'),
          ...supportedLocales.map(
            (MapEntry<Locale, String> localeEntry) => localeEntry.value,
          ),
        ],
        style: Theme.of(context).textTheme.bodyLarge,
        horizontalPadding: 96,
        minWidth: 150,
      ),
      items: [
        DropdownMenuItem<String>(
          value: '_system',
          child: Text(tr('followSystem')),
        ),
        ...supportedLocales.map(
          (MapEntry<Locale, String> localeEntry) => DropdownMenuItem<String>(
            value: localeEntry.key.toLanguageTag(),
            child: Text(localeEntry.value),
          ),
        ),
      ],
      onChanged: (String? value) {
        final Locale? selectedLocale = value == null || value == '_system'
            ? null
            : supportedLocales
                  .firstWhere(
                    (MapEntry<Locale, String> localeEntry) =>
                        localeEntry.key.toLanguageTag() == value,
                  )
                  .key;
        sp.forcedLocale = selectedLocale;
        if (selectedLocale != null) {
          unawaited(context.setLocale(selectedLocale));
        } else {
          unawaited(sp.resetLocaleSafe(context));
        }
      },
    );
  }
}

/// Where Android's per-app language screen replaces the in-app list
/// ([AppLanguage]): the language ObtainX shows, opening that screen.
class _SystemLanguageTile extends StatelessWidget {
  const _SystemLanguageTile();

  @override
  Widget build(BuildContext context) {
    final Locale shown = context.locale;
    final String name =
        supportedLocales
            .where((MapEntry<Locale, String> e) => e.key == shown)
            .firstOrNull
            ?.value ??
        shown.toLanguageTag();
    return ListTile(
      leading: const Icon(Icons.language_rounded),
      title: Text(tr('language')),
      subtitle: Text(name),
      trailing: const Icon(Icons.open_in_new_rounded),
      onTap: () => unawaited(AppLanguage.openSystemSettings()),
    );
  }
}

class _UiScaleSlider extends StatefulWidget {
  const _UiScaleSlider();

  @override
  State<_UiScaleSlider> createState() => _UiScaleSliderState();
}

class _UiScaleSliderState extends State<_UiScaleSlider> {
  double? _dragValue;
  late final FocusNode _sliderFocusNode;

  @override
  void initState() {
    super.initState();
    _sliderFocusNode = FocusNode(canRequestFocus: false, skipTraversal: true);
  }

  @override
  void dispose() {
    _sliderFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final double value =
        _dragValue ??
        context.select<SettingsProvider, double>((s) => s.appUiScale);
    final isTV = context.read<SettingsProvider>().isTV;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset,
        8,
        kM3eSettingsCardHorizontalInset,
        8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.format_size_rounded, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: DefaultTextStyle.merge(
                    style: m3eSliderTitleStyle(context),
                    child: Row(
                      children: [
                        Expanded(child: Text(tr('uiScale'))),
                        Text('${(value * 100).round()}%'),
                      ],
                    ),
                  ),
                ),
                TVSliderWrapper(
                  value: value,
                  min: SettingsProvider.appUiScaleMin,
                  max: SettingsProvider.appUiScaleMax,
                  divisions:
                      ((SettingsProvider.appUiScaleMax -
                                  SettingsProvider.appUiScaleMin) /
                              0.05)
                          .round(),
                  onChanged: (double v) {
                    setState(() => _dragValue = v);
                  },
                  onChangeEnd: (double v) {
                    context.read<SettingsProvider>().appUiScale = v;
                    setState(() => _dragValue = null);
                  },
                  child: SliderTheme(
                    data: m3eSliderTheme(context),
                    child: Slider(
                      focusNode: isTV ? _sliderFocusNode : null,
                      min: SettingsProvider.appUiScaleMin,
                      max: SettingsProvider.appUiScaleMax,
                      divisions:
                          ((SettingsProvider.appUiScaleMax -
                                      SettingsProvider.appUiScaleMin) /
                                  0.05)
                              .round(),
                      label: '${(value * 100).round()}%',
                      value: value.clamp(
                        SettingsProvider.appUiScaleMin,
                        SettingsProvider.appUiScaleMax,
                      ),
                      onChanged: (double v) {
                        setState(() => _dragValue = v);
                      },
                      onChangeEnd: (double v) {
                        context.read<SettingsProvider>().appUiScale = v;
                        setState(() => _dragValue = null);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CardCornerScaleSlider extends StatefulWidget {
  const _CardCornerScaleSlider();

  @override
  State<_CardCornerScaleSlider> createState() => _CardCornerScaleSliderState();
}

class _CardCornerScaleSliderState extends State<_CardCornerScaleSlider> {
  double? _dragValue;
  late final FocusNode _sliderFocusNode;

  @override
  void initState() {
    super.initState();
    _sliderFocusNode = FocusNode(canRequestFocus: false, skipTraversal: true);
  }

  @override
  void dispose() {
    _sliderFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final double value =
        _dragValue ??
        context.select<SettingsProvider, double>((s) => s.cardCornerScale);
    final isTV = context.read<SettingsProvider>().isTV;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kM3eSettingsCardHorizontalInset,
        8,
        kM3eSettingsCardHorizontalInset,
        8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.rounded_corner_rounded, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: DefaultTextStyle.merge(
                    style: m3eSliderTitleStyle(context),
                    child: Row(
                      children: [
                        Expanded(child: Text(tr('cardCorners'))),
                        Text('${(value * 100).round()}%'),
                      ],
                    ),
                  ),
                ),
                TVSliderWrapper(
                  value: value,
                  min: SettingsProvider.cardCornerScaleMin,
                  max: SettingsProvider.cardCornerScaleMax,
                  divisions:
                      ((SettingsProvider.cardCornerScaleMax -
                                  SettingsProvider.cardCornerScaleMin) /
                              0.10)
                          .round(),
                  onChanged: (double v) {
                    setState(() => _dragValue = v);
                  },
                  onChangeEnd: (double v) {
                    context.read<SettingsProvider>().cardCornerScale = v;
                    setState(() => _dragValue = null);
                  },
                  child: SliderTheme(
                    data: m3eSliderTheme(context),
                    child: Slider(
                      focusNode: isTV ? _sliderFocusNode : null,
                      min: SettingsProvider.cardCornerScaleMin,
                      max: SettingsProvider.cardCornerScaleMax,
                      divisions:
                          ((SettingsProvider.cardCornerScaleMax -
                                      SettingsProvider.cardCornerScaleMin) /
                                  0.10)
                              .round(),
                      label: '${(value * 100).round()}%',
                      value: value.clamp(
                        SettingsProvider.cardCornerScaleMin,
                        SettingsProvider.cardCornerScaleMax,
                      ),
                      onChanged: (double v) {
                        setState(() => _dragValue = v);
                      },
                      onChangeEnd: (double v) {
                        context.read<SettingsProvider>().cardCornerScale = v;
                        setState(() => _dragValue = null);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Gestures section — swipe action dropdowns.
/// Warnings section — visibility of operation warnings/prompts. All toggles are
/// positive ("Show …", ON = visible). Track-only/APK-origin/battery wrap inverted
/// hideX prefs; downgrade uses showAppDowngradeError directly.
class _WarningsSection extends StatelessWidget {
  const _WarningsSection();

  static int _warningsSettingsHash(SettingsProvider sp) => Object.hash(
    sp.hideBatteryOptimizationWarning,
    sp.hideTrackOnlyWarning,
    sp.hideAPKOriginWarning,
    sp.verifySigningCertHashes,
    sp.showAppDowngradeError,
  );

  @override
  Widget build(BuildContext context) {
    context.select<SettingsProvider, int>(_warningsSettingsHash);
    final SettingsProvider sp = context.read<SettingsProvider>();
    final ColorScheme cs = Theme.of(context).colorScheme;
    return M3eExpressiveSettingsCard(
      colorScheme: cs,
      items: [
        AppSwitchListTile(
          title: Text(tr('showBatteryOptimizationPrompt')),
          // Bound to the existing hideBatteryOptimizationWarning (inverted) so the
          // launch dialog's "don't show again" and this toggle stay in sync.
          value: !sp.hideBatteryOptimizationWarning,
          onChanged: (value) => sp.hideBatteryOptimizationWarning = !value,
        ),
        AppSwitchListTile(
          title: Text(tr('showTrackOnlyWarnings')),
          value: !sp.hideTrackOnlyWarning,
          onChanged: (value) => sp.hideTrackOnlyWarning = !value,
        ),
        AppSwitchListTile(
          title: Text(tr('showAPKOriginWarnings')),
          value: !sp.hideAPKOriginWarning,
          onChanged: (value) => sp.hideAPKOriginWarning = !value,
        ),
        // Upstream #2922. A warning, so it lives here, not in Integrations
        // (no third-party tool involved). An app's own expected hashes block
        // regardless of this toggle.
        ListTile(
          title: Text(tr('verifySigningCertHashes')),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              HelpHintIcon(
                message: tr('verifySigningCertHashesHelp'),
                size: 20,
                padding: EdgeInsets.zero,
              ),
              AppSwitch(
                semanticLabel: tr('verifySigningCertHashes'),
                value: sp.verifySigningCertHashes,
                onChanged: (bool value) => sp.verifySigningCertHashes = value,
              ),
            ],
          ),
          onTap: () => sp.verifySigningCertHashes = !sp.verifySigningCertHashes,
        ),
        AppSwitchListTile(
          title: Text(tr('showAppDowngradeError')),
          value: sp.showAppDowngradeError,
          onChanged: (value) => sp.showAppDowngradeError = value,
        ),
      ],
    );
  }
}

class _InteractionSection extends StatelessWidget {
  const _InteractionSection();

  static int _interactionSettingsHash(SettingsProvider sp) => Object.hash(
    sp.rightSwipeAction,
    sp.leftSwipeAction,
    sp.tactileFeedbackEnabled,
  );

  @override
  Widget build(BuildContext context) {
    context.select<SettingsProvider, int>(_interactionSettingsHash);
    final SettingsProvider sp = context.read<SettingsProvider>();
    final ColorScheme cs = Theme.of(context).colorScheme;

    final List<SwipeAction> actions = swipeActionsSortedByLocalizedLabel();
    final double swipeMenuWidth = appDropdownMenuWidth(
      context,
      actions.map((SwipeAction action) => tr('swipeAction_${action.name}')),
      style: Theme.of(context).textTheme.bodyLarge,
      horizontalPadding: 120,
      minWidth: 180,
      maxWidthInset: 80,
    );

    List<DropdownMenuItem<SwipeAction>> actionItems() {
      return actions.map((SwipeAction action) {
        return DropdownMenuItem<SwipeAction>(
          value: action,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_swipeActionIcon(action), size: 18, color: cs.primary),
              const SizedBox(width: 12),
              Text(tr('swipeAction_${action.name}')),
            ],
          ),
        );
      }).toList();
    }

    return M3eExpressiveSettingsCard(
      colorScheme: cs,
      items: [
        AppSwitchListTile(
          title: Text(tr('tactileFeedbackEnabled')),
          value: sp.tactileFeedbackEnabled,
          onChanged: (value) => sp.tactileFeedbackEnabled = value,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            12,
            kM3eSettingsCardHorizontalInset,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              appDropdownField<SwipeAction>(
                key: ValueKey('rightSwipeAction_${sp.rightSwipeAction}'),
                context: context,
                value: sp.rightSwipeAction,
                labelText: tr('rightSwipeAction'),
                menuWidth: swipeMenuWidth,
                items: actionItems(),
                onChanged: (SwipeAction? value) {
                  if (value != null) sp.rightSwipeAction = value;
                },
              ),
              const SizedBox(height: 16),
              appDropdownField<SwipeAction>(
                key: ValueKey('leftSwipeAction_${sp.leftSwipeAction}'),
                context: context,
                value: sp.leftSwipeAction,
                labelText: tr('leftSwipeAction'),
                menuWidth: swipeMenuWidth,
                items: actionItems(),
                onChanged: (SwipeAction? value) {
                  if (value != null) sp.leftSwipeAction = value;
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _IntegrationsSection extends StatefulWidget {
  const _IntegrationsSection({super.key});

  @override
  State<_IntegrationsSection> createState() => _IntegrationsSectionState();
}

class _IntegrationsSectionState extends State<_IntegrationsSection>
    with WidgetsBindingObserver {
  bool _appManagerInstalled = false;
  bool _downgradeModuleInstalled = false;
  bool _loading = true;
  late final TextEditingController _virusTotalApiKeyController;
  // Stored pref value as of the last sync - see [didChangeDependencies].
  String _storedVirusTotalApiKey = '';
  bool _virusTotalChecking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkInstalledApps();
    _storedVirusTotalApiKey =
        context.read<SettingsProvider>().getSettingString(
          virusTotalApiKeyKey,
        ) ??
        '';
    _virusTotalApiKeyController = TextEditingController(
      text: _storedVirusTotalApiKey,
    );
  }

  // Re-seed the field when the stored key is rewritten from outside this page
  // (a backup import), which the controller alone would never notice. See the
  // matching override in _SourceSpecificSectionState for why each guard is
  // needed; the API key and its fingerprint are part of
  // [_integrationsSettingsHash] so an import actually reaches this callback.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final String storedVirusTotalApiKey =
        context.read<SettingsProvider>().getSettingString(
          virusTotalApiKeyKey,
        ) ??
        '';
    if (storedVirusTotalApiKey != _storedVirusTotalApiKey) {
      _storedVirusTotalApiKey = storedVirusTotalApiKey;
      if (_virusTotalApiKeyController.text != storedVirusTotalApiKey) {
        _virusTotalApiKeyController.text = storedVirusTotalApiKey;
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _virusTotalApiKeyController.dispose();
    super.dispose();
  }

  bool get isVirusTotalApiKeyDirty {
    final String currentText = _virusTotalApiKeyController.text.trim();
    final SettingsProvider sp = context.read<SettingsProvider>();
    final String savedText = sp.getSettingString(virusTotalApiKeyKey) ?? '';
    return currentText != savedText;
  }

  void discardChanges() {
    final SettingsProvider sp = context.read<SettingsProvider>();
    _storedVirusTotalApiKey = sp.getSettingString(virusTotalApiKeyKey) ?? '';
    _virusTotalApiKeyController.text = _storedVirusTotalApiKey;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkInstalledApps();
    }
  }

  Future<void> _checkInstalledApps() async {
    final (appManagerInfo, downgradeModuleInstalled) = await (
      getInstalledInfo('io.github.muntashirakon.AppManager'),
      isDowngradeModuleInstalled(),
    ).wait;
    if (mounted) {
      setState(() {
        _appManagerInstalled = appManagerInfo != null;
        _downgradeModuleInstalled = downgradeModuleInstalled;
        _loading = false;
      });
    }
  }

  static int _integrationsSettingsHash(SettingsProvider sp) => Object.hash(
    sp.openAppInfoInAppManager,
    sp.beforeNewInstallsShareToAppVerifier,
    sp.enableVirusTotalScanning,
    sp.enableDowngradeModules,
    sp.installerMode,
    sp.shizukuPretendToBeGooglePlay,
    // The API key drives the field text and, with its validation fingerprint,
    // the validated-shield state. An import can change either without the user
    // touching this page, and without these two the section would never be
    // notified of that - see [didChangeDependencies].
    sp.getSettingString(virusTotalApiKeyKey),
    sp.getSettingString(virusTotalValidatedApiKeyFingerprintKey),
  );

  @override
  Widget build(BuildContext context) {
    context.select<SettingsProvider, int>(_integrationsSettingsHash);
    final SettingsProvider sp = context.read<SettingsProvider>();
    final ColorScheme cs = Theme.of(context).colorScheme;

    return M3eExpressiveSettingsCard(
      colorScheme: cs,
      items: [
        ExplainedWhenOff(
          reason: !_loading && !_appManagerInstalled
              ? tr('appManagerNotInstalledSnackbar')
              : null,
          child: ListTile(
            title: Text(
              tr('openAppInfoInAppManager'),
              style: TextStyle(
                color: _loading
                    ? cs.onSurface.withValues(alpha: 0.38)
                    : _appManagerInstalled
                    ? null
                    : cs.onSurface.withValues(alpha: 0.38),
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: tr('about'),
                  onPressed: () {
                    _openExternalUrl(tr('aboutAppManagerUrl'));
                  },
                  style: IconButton.styleFrom(
                    foregroundColor: cs.onSurfaceVariant,
                    iconSize: 20,
                    padding: const EdgeInsets.all(4),
                    minimumSize: const Size(32, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.open_in_new_rounded),
                ),
                AppSwitch(
                  semanticLabel: tr('openAppInfoInAppManager'),
                  value:
                      !_loading &&
                      _appManagerInstalled &&
                      sp.openAppInfoInAppManager,
                  onChanged: !_loading && _appManagerInstalled
                      ? (bool value) => sp.openAppInfoInAppManager = value
                      : null,
                ),
              ],
            ),
          ),
        ),
        ListTile(
          title: Text(
            tr('beforeNewInstallsShareToAppVerifier'),
            style: TextStyle(
              color: _loading ? cs.onSurface.withValues(alpha: 0.38) : null,
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              HelpHintIcon(
                message: tr('shareToAppVerifierTooltip'),
                size: 20,
                padding: EdgeInsets.zero,
              ),
              AppSwitch(
                semanticLabel: tr('beforeNewInstallsShareToAppVerifier'),
                value: !_loading && sp.beforeNewInstallsShareToAppVerifier,
                onChanged: !_loading
                    ? (bool value) =>
                          sp.beforeNewInstallsShareToAppVerifier = value
                    : null,
              ),
            ],
          ),
        ),
        ExplainedWhenOff(
          reason: !_loading && !_downgradeModuleInstalled
              ? tr('downgradeModuleNotInstalledSnackbar')
              : null,
          child: ListTile(
            title: Text(
              tr('enableDowngradeModules'),
              style: TextStyle(
                color: _loading
                    ? cs.onSurface.withValues(alpha: 0.38)
                    : _downgradeModuleInstalled
                    ? null
                    : cs.onSurface.withValues(alpha: 0.38),
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                HelpHintIcon(
                  message: tr('downgradeModulesTooltip'),
                  size: 20,
                  padding: EdgeInsets.zero,
                ),
                AppSwitch(
                  semanticLabel: tr('enableDowngradeModules'),
                  value:
                      !_loading &&
                      _downgradeModuleInstalled &&
                      sp.enableDowngradeModules,
                  onChanged: !_loading && _downgradeModuleInstalled
                      ? (bool value) => sp.enableDowngradeModules = value
                      : null,
                ),
              ],
            ),
          ),
        ),
        Builder(
          builder: (context) {
            final String savedApiKey =
                sp.getSettingString(virusTotalApiKeyKey) ?? '';
            final bool hasValidatedKey =
                savedApiKey.isNotEmpty && hasValidatedApiKey(savedApiKey, sp);
            return ExplainedWhenOff(
              reason: hasValidatedKey
                  ? null
                  : tr('virusTotalNotValidatedSnackbar'),
              child: ListTile(
                title: Text(
                  tr('enableVirusTotalScanning'),
                  style: TextStyle(
                    color: hasValidatedKey
                        ? null
                        : cs.onSurface.withValues(alpha: 0.38),
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    HelpHintIcon(
                      message: tr('virusTotalScanningTooltip'),
                      size: 20,
                      padding: EdgeInsets.zero,
                    ),
                    AppSwitch(
                      semanticLabel: tr('enableVirusTotalScanning'),
                      value: hasValidatedKey && sp.enableVirusTotalScanning,
                      onChanged: hasValidatedKey
                          ? (bool value) => sp.enableVirusTotalScanning = value
                          : null,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            8,
            kM3eSettingsCardTrailingInset,
            12,
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _virusTotalApiKeyController,
                  obscureText: true,
                  decoration:
                      appPageOutlinedInputDecoration(
                        context,
                        labelText: tr('virusTotalApiKeyLabel'),
                        isDense: true,
                      ).copyWith(
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.open_in_new_rounded),
                          onPressed: () => _openExternalUrl(
                            'https://www.virustotal.com/gui/my-apikey',
                          ),
                          tooltip: tr('about'),
                        ),
                      ),
                  onChanged: (val) {
                    setState(() {});
                  },
                ),
              ),
              const SizedBox(width: 8),
              Builder(
                builder: (context) {
                  final String enteredText = _virusTotalApiKeyController.text
                      .trim();
                  final String savedText =
                      sp.getSettingString(virusTotalApiKeyKey) ?? '';
                  final bool isDirty = enteredText != savedText;
                  final bool isValidated = hasValidatedApiKey(enteredText, sp);
                  final bool buttonIsEnabled =
                      isDirty || (enteredText.isNotEmpty && !isValidated);
                  return SizedBox(
                    width: 48,
                    height: 56,
                    child: Center(
                      child: _virusTotalChecking
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: ExpressiveLoadingIndicator(
                                color: cs.primary,
                                constraints: const BoxConstraints.tightFor(
                                  width: 20,
                                  height: 20,
                                ),
                              ),
                            )
                          // Shield only when validated AND saved (see GitHub PAT).
                          : (isValidated && !isDirty
                                ? Tooltip(
                                    message: tr('virusTotalKeyValidated'),
                                    child: Icon(
                                      Icons.verified_user,
                                      color: cs.primary,
                                    ),
                                  )
                                : IconButton.filledTonal(
                                    icon: const Icon(Icons.save_rounded),
                                    onPressed: buttonIsEnabled
                                        ? () async {
                                            FocusManager.instance.primaryFocus
                                                ?.unfocus();
                                            if (enteredText.isEmpty) {
                                              sp.setSettingString(
                                                virusTotalApiKeyKey,
                                                '',
                                              );
                                              clearApiKeyValidation(sp);
                                              sp.enableVirusTotalScanning =
                                                  false;
                                              setState(() {});
                                              return;
                                            }
                                            setState(() {
                                              _virusTotalChecking = true;
                                            });
                                            final String? error =
                                                await VirusTotalScanner()
                                                    .validateApiKey(
                                                      enteredText,
                                                    );
                                            if (!context.mounted) return;
                                            setState(() {
                                              _virusTotalChecking = false;
                                            });
                                            if (error == null) {
                                              sp.setSettingString(
                                                virusTotalApiKeyKey,
                                                enteredText,
                                              );
                                              storeApiKeyValidation(
                                                enteredText,
                                                sp,
                                              );
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                buildAppSnackBar(
                                                  context,
                                                  tr('virusTotalKeyValidated'),
                                                  type: ToastType.success,
                                                ),
                                              );
                                              setState(() {});
                                            } else {
                                              clearApiKeyValidation(sp);
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    buildAppSnackBar(
                                                      context,
                                                      error,
                                                      type: ToastType.error,
                                                    ),
                                                  );
                                            }
                                          }
                                        : null,
                                  )),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kM3eSettingsCardHorizontalInset,
            12,
            kM3eSettingsCardHorizontalInset,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              appDropdownField<String>(
                key: ValueKey('installerMode_${sp.installerMode}'),
                context: context,
                value: sp.installerMode,
                labelText: tr('installerMode'),
                updateInternalValueOnChange: false,
                items: [
                  DropdownMenuItem<String>(
                    value: 'system',
                    child: Text(tr('installerModeStock')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'shizuku',
                    child: Text(tr('installerModeShizuku')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'dhizuku',
                    child: Text(tr('installerModeDhizuku')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'external',
                    child: Text(tr('installerModeThirdParty')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'root',
                    child: Text(tr('installMethodRoot')),
                  ),
                ],
                onChanged: (String? mode) async {
                  if (mode == null) return;
                  if (mode == 'shizuku' || mode == 'dhizuku') {
                    final String binderNotFoundKey = mode == 'dhizuku'
                        ? 'dhizukuBinderNotFound'
                        : 'shizukuBinderNotFound';
                    final shizuku.InstallerMode pluginMode = mode == 'dhizuku'
                        ? shizuku.InstallerMode.dhizuku
                        : shizuku.InstallerMode.shizuku;
                    String? resCode;
                    try {
                      resCode = await checkShizukuPluginPermission(pluginMode);
                    } on Exception {
                      if (!context.mounted) return;
                      showError(ObtainiumError(tr(binderNotFoundKey)));
                      return;
                    }
                    if (!context.mounted) return;
                    if (isShizukuPluginPermissionGranted(pluginMode, resCode)) {
                      sp.installerMode = mode;
                    } else {
                      switch (resCode) {
                        case 'services_not_found':
                          showError(ObtainiumError(tr(binderNotFoundKey)));
                        case 'old_shizuku':
                          showError(ObtainiumError(tr('shizukuOld')));
                        case 'old_android_with_adb':
                          showError(
                            ObtainiumError(tr('shizukuOldAndroidWithADB')),
                          );
                        default:
                          showError(ObtainiumError(tr('cancelled')));
                      }
                    }
                  } else if (mode == 'root') {
                    // Switches only once su grants it; a denial keeps the
                    // current installer (upstream #3277 fell back to stock).
                    final bool granted = await RootInstaller(sp)
                        .checkPermission();
                    if (!context.mounted) return;
                    if (granted) {
                      sp.installerMode = mode;
                    } else {
                      showError(ObtainiumError(tr('rootNotGranted')));
                    }
                  } else {
                    sp.installerMode = mode;
                  }
                },
              ),
              if (sp.installerMode == 'shizuku' || sp.installerMode == 'root')
                AppSwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('shizukuPretendToBeGooglePlay')),
                  value: sp.shizukuPretendToBeGooglePlay,
                  onChanged: (bool value) =>
                      sp.shizukuPretendToBeGooglePlay = value,
                ),
              if (sp.installerMode == 'external')
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: _ExternalInstallerTile(),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Categories section — delegates to CategoryEditorSelector.
class _CategoriesSection extends StatelessWidget {
  const _CategoriesSection();

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return M3eExpressiveSettingsCard(
      colorScheme: cs,
      items: const [
        Padding(
          padding: EdgeInsets.all(16),
          child: CategoryEditorSelector(
            showLabelWhenNotEmpty: false,
            showSelectedCheckmark: true,
            showChangeIntentIcons: false,
          ),
        ),
      ],
    );
  }
}

const int aboutHeadlineMaxLines = 2;

/// Largest font size, at or below [style]'s own, that renders [text] in full
/// within [maxWidth] and [aboutHeadlineMaxLines].
///
/// Version names carry a build suffix ("ObtainX v2.20.0-Preview-277"), which at
/// this headline's display size ellipsizes on narrow screens and at large system
/// font scales - hiding the very part that identifies the build. Shrinking to
/// fit keeps the whole version readable.
double aboutHeadlineFontSize({
  required BuildContext context,
  required String text,
  required TextStyle style,
  required double maxWidth,
}) {
  final double baseFontSize = style.fontSize ?? 36;
  if (!maxWidth.isFinite || maxWidth <= 0) return baseFontSize;
  const double minimumFontSize = 20;
  final TextScaler textScaler = MediaQuery.textScalerOf(context);
  final TextDirection textDirection = Directionality.of(context);
  for (
    double fontSize = baseFontSize;
    fontSize > minimumFontSize;
    fontSize -= 1
  ) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(fontSize: fontSize),
      ),
      maxLines: aboutHeadlineMaxLines,
      textAlign: TextAlign.center,
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout(maxWidth: maxWidth);
    // A word too long to wrap (a build suffix) overflows its line without ever
    // exceeding the line count, so width has to be checked as well.
    final bool aLineOverflows = painter.computeLineMetrics().any(
      (line) => line.width > maxWidth + 0.5,
    );
    if (!painter.didExceedMaxLines && !aLineOverflows) return fontSize;
  }
  return minimumFontSize;
}

class AboutSectionContent extends StatelessWidget {
  const AboutSectionContent({super.key, required this.colorScheme});

  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final SettingsProvider sp = context.read<SettingsProvider>();
    final TextTheme textTheme = Theme.of(context).textTheme;
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool isLargeScreen =
        screenWidth >= kLargeScreenWidthBreakpoint && !sp.alwaysUsePhoneLayout;

    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              FutureBuilder<PackageInfo?>(
                future: getInstalledInfo(
                  obtainiumId,
                  printErr: false,
                  includeOwnDebugBuild: true,
                ),
                builder: (context, snapshot) {
                  final String versionName =
                      snapshot.data?.versionName ?? tr('unknown');
                  final String headline = tr(
                    'aboutAppVersion',
                    args: [versionName],
                  );
                  final TextStyle headlineStyle =
                      (textTheme.displaySmall ?? const TextStyle(fontSize: 36))
                          .copyWith(
                            fontWeight: FontWeight.w700,
                            color: colorScheme.onSurface,
                          );
                  return LayoutBuilder(
                    builder: (context, constraints) => InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onLongPress: () {
                        hapticSelection();
                        unawaited(copyToClipboard(context, headline));
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Text(
                          headline,
                          textAlign: TextAlign.center,
                          maxLines: aboutHeadlineMaxLines,
                          overflow: TextOverflow.ellipsis,
                          style: headlineStyle.copyWith(
                            fontSize: aboutHeadlineFontSize(
                              context: context,
                              text: headline,
                              style: headlineStyle,
                              maxWidth: (constraints.maxWidth - 16).clamp(
                                0.0,
                                double.infinity,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 6),
              Text(
                tr('aboutTagline'),
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _AboutImageTile(
                    assetPath: 'assets/graphics/icon_small.png',
                    borderRadius: 24,
                    semanticLabel: tr('about'),
                    fit: BoxFit.contain,
                    backgroundColor: colorScheme.surfaceContainerHighest,
                  ),
                  const SizedBox(width: 14),
                  _AboutImageTile(
                    assetPath: 'assets/graphics/me_600.webp',
                    borderRadius: 18,
                    semanticLabel: tr('aboutAuthorProfile'),
                    onTap: () => _openExternalUrl(_aboutAuthorUrl),
                    onLongPress: () => _copyAboutUrl(_aboutAuthorUrl),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                tr('aboutByline'),
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 18),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () => _openExternalUrl(sp.sourceUrl),
                    onLongPress: () => _copyAboutUrl(sp.sourceUrl),
                    icon: _GitHubMarkIcon(color: colorScheme.onPrimary),
                    label: Text(tr('aboutStarOnGithub')),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonalIcon(
                        style: _aboutSecondaryButtonStyle(colorScheme),
                        onPressed: () => _openExternalUrl(_aboutWikiUrl),
                        onLongPress: () => _copyAboutUrl(_aboutWikiUrl),
                        icon: const Icon(Icons.open_in_new_rounded),
                        label: Text(tr('aboutOpenWiki')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        style: _aboutSecondaryButtonStyle(colorScheme),
                        onPressed: () =>
                            _shareAboutUrl(_aboutObtainXWebsiteUrl, 'ObtainX'),
                        onLongPress: () =>
                            _copyAboutUrl(_aboutObtainXWebsiteUrl),
                        icon: const Icon(Icons.share_rounded),
                        label: Text(tr('share')),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        tr('aboutOtherApps'),
                        style: textTheme.labelLarge?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _AboutAppPromo(
                      colorScheme: colorScheme,
                      assetPath: 'assets/graphics/logo_remember.png',
                      accentColor: const Color(0xFF74B84A),
                      name: tr('aboutRememberName'),
                      tagline: tr('aboutRememberTagline'),
                      url: _aboutRememberUrl,
                      appId: tr('aboutRememberPackageId'),
                    ),
                    const SizedBox(height: 10),
                    _AboutAppPromo(
                      colorScheme: colorScheme,
                      assetPath: 'assets/graphics/logo_filepipe.png',
                      accentColor: const Color(0xFF5967D8),
                      name: tr('aboutFilePipeName'),
                      tagline: tr('aboutFilePipeTagline'),
                      url: _aboutFilePipeUrl,
                      appId: tr('aboutFilePipePackageId'),
                    ),
                    const SizedBox(height: 8),
                    _AboutLegalLinks(colorScheme: colorScheme),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (isLargeScreen)
          Positioned(
            top: 8,
            right: 8,
            child: IconButton(
              onPressed: () => _openLogsSheet(context),
              icon: Icon(Icons.bug_report_outlined, color: colorScheme.primary),
              tooltip: tr('appLogs'),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 40, height: 40),
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
      ],
    );
  }
}

ButtonStyle _aboutSecondaryButtonStyle(ColorScheme colorScheme) {
  return FilledButton.styleFrom(
    backgroundColor: Color.alphaBlend(
      colorScheme.primary.withValues(alpha: 0.16),
      colorScheme.surfaceContainerHighest,
    ),
    foregroundColor: colorScheme.primary,
    side: BorderSide(color: colorScheme.primary.withValues(alpha: 0.36)),
  );
}

class _GitHubMarkIcon extends StatelessWidget {
  const _GitHubMarkIcon({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size.square(20),
      painter: _GitHubMarkPainter(color),
    );
  }
}

class _GitHubMarkPainter extends CustomPainter {
  const _GitHubMarkPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final Path path = Path()
      ..moveTo(12, 2)
      ..arcToPoint(
        const Offset(2, 12),
        radius: const Radius.circular(10),
        clockwise: false,
      )
      ..relativeCubicTo(0, 4.42, 2.87, 8.17, 6.84, 9.5)
      ..relativeCubicTo(0.5, 0.08, 0.66, -0.23, 0.66, -0.5)
      ..relativeLineTo(0, -1.69)
      ..relativeCubicTo(-2.77, 0.6, -3.36, -1.34, -3.36, -1.34)
      ..relativeCubicTo(-0.46, -1.16, -1.11, -1.47, -1.11, -1.47)
      ..relativeCubicTo(-0.91, -0.62, 0.07, -0.6, 0.07, -0.6)
      ..relativeCubicTo(1, 0.07, 1.53, 1.03, 1.53, 1.03)
      ..relativeCubicTo(0.89, 1.52, 2.34, 1.08, 2.91, 0.83)
      ..relativeCubicTo(0.09, -0.65, 0.35, -1.09, 0.63, -1.34)
      ..relativeCubicTo(-2.22, -0.25, -4.55, -1.11, -4.55, -4.94)
      ..relativeCubicTo(0, -1.09, 0.39, -1.98, 1.03, -2.68)
      ..relativeCubicTo(-0.1, -0.25, -0.45, -1.27, 0.1, -2.65)
      ..relativeCubicTo(0, 0, 0.84, -0.27, 2.75, 1.02)
      ..relativeCubicTo(0.8, -0.22, 1.65, -0.33, 2.5, -0.33)
      ..relativeCubicTo(0.85, 0, 1.7, 0.11, 2.5, 0.33)
      ..relativeCubicTo(1.91, -1.29, 2.75, -1.02, 2.75, -1.02)
      ..relativeCubicTo(0.55, 1.38, 0.2, 2.4, 0.1, 2.65)
      ..relativeCubicTo(0.64, 0.7, 1.03, 1.59, 1.03, 2.68)
      ..relativeCubicTo(0, 3.85, -2.34, 4.68, -4.57, 4.93)
      ..relativeCubicTo(0.36, 0.31, 0.68, 0.92, 0.68, 1.85)
      ..relativeLineTo(0, 2.74)
      ..relativeCubicTo(0, 0.27, 0.16, 0.59, 0.67, 0.5)
      ..cubicTo(19.14, 20.17, 22, 16.42, 22, 12)
      ..arcToPoint(
        const Offset(12, 2),
        radius: const Radius.circular(10),
        clockwise: false,
      )
      ..close();
    canvas.drawPath(path, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _GitHubMarkPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

class _AboutImageTile extends StatelessWidget {
  const _AboutImageTile({
    required this.assetPath,
    required this.borderRadius,
    required this.semanticLabel,
    this.backgroundColor,
    this.fit = BoxFit.cover,
    this.onTap,
    this.onLongPress,
  });

  final String assetPath;
  final double borderRadius;
  final String semanticLabel;
  final Color? backgroundColor;
  final BoxFit fit;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: backgroundColor ?? Colors.transparent,
      borderRadius: BorderRadius.circular(borderRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Ink.image(
          image: AssetImage(assetPath),
          width: 84,
          height: 84,
          fit: fit,
          child: Semantics(
            label: semanticLabel,
            image: true,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

class _AboutAppPromo extends StatelessWidget {
  const _AboutAppPromo({
    required this.colorScheme,
    required this.assetPath,
    required this.accentColor,
    required this.name,
    required this.tagline,
    required this.url,
    this.appId,
  });

  final ColorScheme colorScheme;
  final String assetPath;
  final Color accentColor;
  final String name;
  final String tagline;
  final String url;
  final String? appId;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Color containerColor = Color.alphaBlend(
      accentColor.withValues(alpha: 0.24),
      colorScheme.surfaceContainerHighest,
    );
    final RoundedRectangleBorder shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: accentColor.withValues(alpha: 0.34)),
    );
    return Material(
      color: containerColor,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () =>
            appId != null ? _openPromoApp(appId!, url) : _openExternalUrl(url),
        onLongPress: () => _copyAboutUrl(url),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.asset(
                  assetPath,
                  width: 40,
                  height: 40,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      tagline,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: accentColor.withValues(alpha: 0.86),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AboutLegalLinks extends StatelessWidget {
  const _AboutLegalLinks({required this.colorScheme});

  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.center,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _AboutTextLink(
              label: tr('aboutWebsite'),
              url: _aboutObtainXWebsiteUrl,
              colorScheme: colorScheme,
            ),
            _AboutLinkSeparator(colorScheme: colorScheme),
            _AboutTextLink(
              label: tr('aboutPrivacyPolicy'),
              url: _aboutObtainXPrivacyUrl,
              colorScheme: colorScheme,
            ),
            _AboutLinkSeparator(colorScheme: colorScheme),
            _AboutTextLink(
              label: tr('aboutTerms'),
              url: _aboutObtainXTermsUrl,
              colorScheme: colorScheme,
            ),
          ],
        ),
      ),
    );
  }
}

class _AboutTextLink extends StatelessWidget {
  const _AboutTextLink({
    required this.label,
    required this.url,
    required this.colorScheme,
  });

  final String label;
  final String url;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: () => _openExternalUrl(url),
      onLongPress: () => _copyAboutUrl(url),
      style: TextButton.styleFrom(
        foregroundColor: colorScheme.primary,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(label, maxLines: 1),
    );
  }
}

class _AboutLinkSeparator extends StatelessWidget {
  const _AboutLinkSeparator({required this.colorScheme});

  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Text('•', style: TextStyle(color: colorScheme.onSurfaceVariant));
  }
}

/// Opens [url] in another app. A failure (a bad link, nothing to open it)
/// shows an error instead of vanishing (upstream 553f49b6).
Future<void> _openExternalUrl(String url) async {
  try {
    await launchUrlString(url, mode: LaunchMode.externalApplication);
  } catch (e) {
    showError(e);
  }
}

Future<void> _openPromoApp(String appId, String webUrl) async {
  if (AppDistribution.fdroid) {
    try {
      final String deepLink = 'fdroid.app:$appId';
      final bool launched = await launchUrlString(
        deepLink,
        mode: LaunchMode.externalNonBrowserApplication,
      );
      if (!launched) {
        await _openExternalUrl(webUrl);
      }
    } catch (_) {
      await _openExternalUrl(webUrl);
    }
  } else {
    await _openExternalUrl(webUrl);
  }
}

Future<void> _copyAboutUrl(String url) async {
  await Clipboard.setData(ClipboardData(text: url));
  showMessage(tr('aboutLinkCopied'));
}

Future<void> _shareAboutUrl(String url, String subject) async {
  await SharePlus.instance.share(
    ShareParams(
      text: tr('aboutShareText', args: [url]),
      subject: subject,
    ),
  );
}

void _openLogsSheet(BuildContext context) {
  unawaited(
    showAppModalSheet<void>(
      context: context,
      builder: (BuildContext _) {
        return const LogsSheet(initialDays: 7);
      },
    ),
  );
}

class LogsSheet extends StatefulWidget {
  final int initialDays;
  final PerformanceRecorder? performanceRecorder;
  const LogsSheet({
    super.key,
    required this.initialDays,
    this.performanceRecorder,
  });

  @override
  State<LogsSheet> createState() => _LogsSheetState();
}

class _LogsSheetState extends State<LogsSheet> {
  String? logString;
  bool isLoading = true;
  late int selectedDays;
  List<int> days = [7, 5, 4, 3, 2, 1];
  final ScrollController logScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    selectedDays = widget.initialDays;
    fetchLogs(selectedDays);
  }

  @override
  void dispose() {
    logScrollController.dispose();
    super.dispose();
  }

  void fetchLogs(int daysLimit) {
    setState(() {
      isLoading = true;
    });
    context
        .read<LogsProvider>()
        .get(
          after: DateTime.now().subtract(Duration(days: daysLimit)),
          limit: 500,
          orderBy: 'timestamp DESC',
        )
        .then((logsList) {
          if (!mounted) return;
          setState(() {
            final chronologicalLogs = logsList.reversed.toList();
            final String joinedLogs = chronologicalLogs
                .map((logEntry) => logEntry.toString())
                .join('\n\n');
            logString = joinedLogs.isNotEmpty ? joinedLogs : tr('noLogs');
            isLoading = false;
          });
        })
        .catchError((error) {
          if (!mounted) return;
          setState(() {
            logString = tr('noLogs');
            isLoading = false;
          });
        });
  }

  @override
  Widget build(BuildContext context) {
    final logsProvider = context.read<LogsProvider>();
    final performanceRecorder =
        widget.performanceRecorder ?? PerformanceRecorder.instance;

    Future<String> getDiagnosticsText(String logsToShare) async {
      // Captured before the first async gap so context isn't used across an await.
      final SettingsProvider settingsProvider = context
          .read<SettingsProvider>();
      final AppsProvider appsProvider = context.read<AppsProvider>();
      final DiagnosticDisplayInfo display = DiagnosticDisplayInfo.fromContext(
        context,
      );
      final String appLocale = context.locale.toLanguageTag();
      final String deviceLocale = context.deviceLocale.toLanguageTag();
      final String performanceReport = await performanceRecorder
          .reportForExport(logsToShare);
      return buildObtainxDiagnosticLog(
        settings: settingsProvider,
        trackedAppCount: appsProvider.apps.length,
        display: display,
        appLocale: appLocale,
        deviceLocale: deviceLocale,
        performanceReport: performanceReport,
      );
    }

    // Copies the logs with their diagnostics header: the TV action (TV has no
    // share sheet), and the fallback when sharing fails (upstream 696551ed).
    Future<void> copyLogs() async {
      final String logs = logString ?? '';
      final String diagnostics = await getDiagnosticsText(logs);
      if (!context.mounted) return;
      await copyToClipboard(context, '$diagnostics$logs');
    }

    final bool isTV = context.read<SettingsProvider>().isTV;

    return AppSheetScaffold(
      expand: true,
      header: Row(
        children: [
          Expanded(
            child: Text(
              tr('appLogs'),
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          HelpHintIcon(
            message: tr('performanceRecordingHelp'),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      // Title, controls and log text share one scroll view: a landscape sheet
      // is short enough that a pinned header would leave the log itself about
      // three lines tall.
      bodyScrollController: logScrollController,
      bodyChildren: [
        Builder(
          builder: (BuildContext controlContext) {
            final SettingsProvider settings = controlContext
                .read<SettingsProvider>();
            final AppsProvider apps = controlContext.read<AppsProvider>();
            final view = View.of(controlContext);
            return PerformanceRecordingControl(
              recorder: performanceRecorder,
              readEnvironment: () => PerformanceEnvironment(
                refreshRate: view.display.refreshRate,
                blur: settings.progressiveBlurEnabled,
                reducedEffects: settings.reduceVisualEffects,
                gradients: settings.useGradientBackground,
                appCount: apps.apps.length,
              ),
              onStarted: () => Navigator.of(controlContext).pop(),
            );
          },
        ),
        const SizedBox(height: 16),
        appDropdownField<int>(
          key: ValueKey<int>(selectedDays),
          context: context,
          value: selectedDays,
          enabled: !isLoading,
          menuWidth: appDropdownMenuWidth(
            context,
            days.map((int dayValue) => plural('day', dayValue)),
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          items: days
              .map(
                (int dayValue) => DropdownMenuItem<int>(
                  value: dayValue,
                  child: Text(plural('day', dayValue)),
                ),
              )
              .toList(),
          onChanged: (int? selectedValue) {
            if (selectedValue != null) {
              selectedDays = selectedValue;
              fetchLogs(selectedValue);
            }
          },
        ),
        const SizedBox(height: 16),
        if (isLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: LegacyMaterialBridge(child: ExpressiveLoadingIndicator()),
            ),
          )
        else
          SelectableText(logString ?? ''),
      ],
      footer: OverflowBar(
        alignment: MainAxisAlignment.end,
        spacing: 8,
        overflowSpacing: 4,
        children: [
          TextButton(
            onPressed: () async {
              final bool confirmed =
                  (await showDialog<Map<String, dynamic>?>(
                    context: context,
                    builder: (BuildContext modalContext) {
                      return GeneratedFormModal(
                        title: tr('clearLogs'),
                        items: const [],
                        initValid: true,
                        message: tr('clearLogsWarning'),
                        primaryActionColour: Theme.of(modalContext)
                            .colorScheme
                            .error,
                      );
                    },
                  )) !=
                  null;
              if (confirmed) {
                await performanceRecorder.discard();
                unawaited(logsProvider.clear());
                if (!context.mounted) return;
                Navigator.of(context).pop();
                showMessage(tr('logsCleared'));
              }
            },
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(tr('remove')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('close')),
          ),
          if (isTV)
            TextButton(onPressed: copyLogs, child: Text(tr('copyToClipboard')))
          else ...[
            TextButton(
              onPressed: () async {
                final String logs = logString ?? '';
                const int maxLogChars = 100000;
                final String safeLogs = logs.length > maxLogChars
                    ? '[... Truncated ${logs.length - maxLogChars} characters. Use "Share as file" for full logs ...]\n\n${logs.substring(logs.length - maxLogChars)}'
                    : logs;
                final String diagnostics = await getDiagnosticsText(safeLogs);
                try {
                  await SharePlus.instance.share(
                    ShareParams(
                      text: '$diagnostics$safeLogs',
                      subject: tr('appLogs'),
                    ),
                  );
                } catch (e) {
                  unawaited(
                    logsProvider.add(
                      'Failed to share logs: $e',
                      level: LogLevel.error,
                    ),
                  );
                  await copyLogs();
                }
              },
              child: Text(tr('share')),
            ),
            TextButton(
              onPressed: () async {
                final String logs = logString ?? '';
                final String diagnostics = await getDiagnosticsText(logs);
                final String timestampForFilename = DateTime.now()
                    .toIso8601String()
                    .replaceAll(':', '-');
                final String logFileName =
                    'obtainx-logs-$timestampForFilename.txt';
                final XFile logFile = XFile.fromData(
                  Uint8List.fromList(utf8.encode('$diagnostics$logs')),
                  mimeType: 'text/plain',
                  name: logFileName,
                );
                try {
                  await SharePlus.instance.share(
                    ShareParams(
                      files: [logFile],
                      fileNameOverrides: [logFileName],
                      subject: tr('appLogs'),
                    ),
                  );
                } catch (e) {
                  unawaited(
                    logsProvider.add(
                      'Failed to share logs: $e',
                      level: LogLevel.error,
                    ),
                  );
                  await copyLogs();
                }
              },
              child: Text(tr('shareAsFile')),
            ),
          ],
        ],
      ),
    );
  }
}

/// Canonical JSON for [GeneratedForm] key (prefs key order can vary).
String _stableCategoriesMapJson(Map<String, int> categories) {
  final List<MapEntry<String, int>> sorted =
      List<MapEntry<String, int>>.from(categories.entries)..sort(
        (MapEntry<String, int> left, MapEntry<String, int> right) =>
            left.key.compareTo(right.key),
      );
  return jsonEncode(Map<String, int>.fromEntries(sorted));
}

Map<String, MapEntry<int, bool>> _mergeCategoryEditorMaps(
  Map<String, int> fromPrefs,
  Map<String, MapEntry<int, bool>> previousSelections,
  Set<String> preselected,
) {
  final Map<String, MapEntry<int, bool>> merged =
      <String, MapEntry<int, bool>>{};
  for (final MapEntry<String, int> entry in fromPrefs.entries) {
    merged[entry.key] = MapEntry(
      entry.value,
      previousSelections[entry.key]?.value ?? preselected.contains(entry.key),
    );
  }
  for (final MapEntry<String, MapEntry<int, bool>> entry
      in previousSelections.entries) {
    if (!merged.containsKey(entry.key)) {
      merged[entry.key] = entry.value;
    }
  }
  final List<MapEntry<String, MapEntry<int, bool>>> sortedEntries =
      merged.entries.toList()..sort((a, b) {
        final int cmp = a.key.toLowerCase().compareTo(b.key.toLowerCase());
        if (cmp != 0) return cmp;
        return a.key.compareTo(b.key);
      });
  return Map<String, MapEntry<int, bool>>.fromEntries(sortedEntries);
}

class CategoryEditorSelector extends StatefulWidget {
  final void Function(List<String> categories)? onSelected;
  final bool singleSelect;
  final Set<String> preselected;
  final WrapAlignment alignment;
  final bool showLabelWhenNotEmpty;
  final bool showSelectedCheckmark;
  final bool showChangeIntentIcons;

  /// When false, only chips are shown (toggle selection). Add / edit / remove
  /// controls for the global category list are hidden.
  final bool allowCategoryManagement;
  const CategoryEditorSelector({
    super.key,
    this.onSelected,
    this.singleSelect = false,
    this.preselected = const {},
    this.alignment = WrapAlignment.start,
    this.showLabelWhenNotEmpty = true,
    this.showSelectedCheckmark = false,
    this.showChangeIntentIcons = true,
    this.allowCategoryManagement = true,
  });

  @override
  State<CategoryEditorSelector> createState() => _CategoryEditorSelectorState();
}

class _CategoryEditorSelectorState extends State<CategoryEditorSelector> {
  Map<String, MapEntry<int, bool>> storedValues = {};

  @override
  Widget build(BuildContext context) {
    // Select only categories so this widget doesn't rebuild on unrelated
    // settings changes (every SettingsProvider setter calls notifyListeners).
    final Map<String, int> fromPrefs = context
        .select<SettingsProvider, Map<String, int>>((s) => s.categories);
    final appsProvider = context
        .read<AppsProvider>(); // not watch: saveApps would rebuild form
    final Map<String, MapEntry<int, bool>> merged = _mergeCategoryEditorMaps(
      fromPrefs,
      storedValues,
      widget.preselected,
    );
    // The labels below go through context.tr rather than the top-level tr()
    // because that is what subscribes this element to Localizations. The
    // top-level tr() reads a global singleton, so it leaves nothing to mark
    // dirty when the language changes, and nothing else here rebuilds on a
    // locale switch: the category map is unchanged, so the select() above does
    // not fire, and every ancestor between this widget and the settings page is
    // a const instance that the framework reuses without rebuilding. Together
    // that froze these labels at whichever language the app launched in.
    return GeneratedForm(
      key: ValueKey<String>(
        'categories_${_stableCategoriesMapJson(fromPrefs)}',
      ),
      items: [
        [
          GeneratedFormTagInput(
            'categories',
            label: context.tr('categories'),
            emptyMessage: context.tr('noCategories'),
            value: merged,
            alignment: widget.alignment,
            deleteConfirmationMessage: MapEntry(
              context.tr('deleteCategoriesQuestion'),
              context.tr('categoryDeleteWarning'),
            ),
            singleSelect: widget.singleSelect,
            showLabelWhenNotEmpty: widget.showLabelWhenNotEmpty,
            allowTagManagement: widget.allowCategoryManagement,
            showSelectedCheckmark: widget.showSelectedCheckmark,
            showChangeIntentIcons: widget.showChangeIntentIcons,
          ),
        ],
      ],
      onValueChanges: ((values, valid, isBuilding) {
        if (!isBuilding) {
          final Map<String, MapEntry<int, bool>> catMap =
              values['categories'] as Map<String, MapEntry<int, bool>>;
          storedValues = cloneCategoryTagInputValueMap(catMap);
          final Map<String, int> colorsByName = catMap.map(
            (key, value) => MapEntry(key, value.key),
          );
          final List<String> selected = catMap.keys
              .where((k) => catMap[k]!.value)
              .toList();
          widget.onSelected?.call(selected);
          context.read<SettingsProvider>().setCategories(
            colorsByName,
            appsProvider: appsProvider,
          );
        }
      }),
    );
  }
}

class _ExternalInstallerTile extends StatefulWidget {
  const _ExternalInstallerTile();

  @override
  State<_ExternalInstallerTile> createState() => _ExternalInstallerTileState();
}

class _ExternalInstallerTileState extends State<_ExternalInstallerTile> {
  Future<List<InstallerTarget>>? _targetsFuture;

  @override
  void initState() {
    super.initState();
    _targetsFuture = ExternalInstallerBridge.instance.listTargets();
  }

  InstallerTarget? _current(
    List<InstallerTarget> targets,
    SettingsProvider settingsProvider,
  ) {
    final String? package = settingsProvider.externalInstallerPackage;
    final String? activity = settingsProvider.externalInstallerComponent;
    if (package == null || activity == null) return null;
    for (final InstallerTarget target in targets) {
      if (target.package == package && target.activity == activity) {
        return target;
      }
    }
    return null;
  }

  Widget _targetIcon(InstallerTarget? target, {double size = 40}) {
    final Uint8List? icon = target?.icon;
    if (icon == null || icon.isEmpty) {
      return Icon(Icons.extension_outlined, size: size);
    }
    final int cacheSize = (size * MediaQuery.devicePixelRatioOf(context))
        .round();
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.memory(
        icon,
        width: size,
        height: size,
        fit: BoxFit.contain,
        cacheWidth: cacheSize,
        cacheHeight: cacheSize,
        errorBuilder: (_, _, _) => Icon(Icons.extension_outlined, size: size),
      ),
    );
  }

  Future<void> _choose(
    List<InstallerTarget> targets,
    SettingsProvider settingsProvider,
  ) async {
    if (targets.isEmpty) return;
    final Map<String, List<InstallerTarget>> grouped = {};
    for (final InstallerTarget target in targets) {
      grouped.putIfAbsent(target.package, () => []).add(target);
    }
    for (final MapEntry<String, List<InstallerTarget>> entry
        in grouped.entries) {
      final Set<String> seenActivities = {};
      entry.value.removeWhere(
        (InstallerTarget target) => !seenActivities.add(target.activity),
      );
      entry.value.sort((InstallerTarget first, InstallerTarget second) {
        final String firstLabel =
            (first.activityLabel ?? first.activity.split('.').last)
                .toLowerCase();
        final String secondLabel =
            (second.activityLabel ?? second.activity.split('.').last)
                .toLowerCase();
        final bool firstIsInstaller = firstLabel.contains('install');
        final bool secondIsInstaller = secondLabel.contains('install');
        if (firstIsInstaller != secondIsInstaller) {
          return firstIsInstaller ? -1 : 1;
        }
        final int labelComparison = firstLabel.compareTo(secondLabel);
        if (labelComparison != 0) return labelComparison;
        return first.activity.toLowerCase().compareTo(
          second.activity.toLowerCase(),
        );
      });
    }
    grouped.removeWhere((_, List<InstallerTarget> targets) => targets.isEmpty);
    final List<MapEntry<String, List<InstallerTarget>>> entries = grouped
        .entries
        .toList();
    int expandedIndex = -1;
    final InstallerTarget? picked = await showAppModalSheet<InstallerTarget>(
      context: context,
      builder: (BuildContext sheetContext) => StatefulBuilder(
        builder: (BuildContext builderContext, StateSetter setSheetState) =>
            AppSheetContent(
              children: [
                Text(
                  tr('chooseExternalInstaller'),
                  style: Theme.of(builderContext).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                M3eExpressiveSettingsCard(
                  items: [
                    for (int index = 0; index < entries.length; index++)
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ListTile(
                            onTap: () {
                              final entry = entries[index];
                              if (entry.value.length == 1) {
                                Navigator.of(sheetContext)
                                    .pop(entry.value.first);
                              } else {
                                setSheetState(() {
                                  expandedIndex = expandedIndex == index
                                      ? -1
                                      : index;
                                });
                              }
                            },
                            leading: _targetIcon(
                              entries[index].value.first,
                              size: 36,
                            ),
                            title: Text(
                              entries[index].value.first.label,
                              style: Theme.of(builderContext)
                                  .textTheme
                                  .titleSmall,
                            ),
                            subtitle: Text(
                              entries[index].key,
                              style: Theme.of(builderContext)
                                  .textTheme
                                  .bodySmall,
                            ),
                            trailing: entries[index].value.length > 1
                                ? AnimatedRotation(
                                    turns: expandedIndex == index ? 0.5 : 0,
                                    duration: ExpressiveMotion.short,
                                    curve: ExpressiveMotion.emphasized,
                                    child: const Icon(Icons.expand_more),
                                  )
                                : null,
                          ),
                          AnimatedSize(
                            duration: ExpressiveMotion.medium,
                            curve: ExpressiveMotion.emphasized,
                            child: expandedIndex == index
                                ? Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: entries[index].value
                                        .map(
                                          (InstallerTarget target) =>
                                              _activityChoiceRow(
                                                context: builderContext,
                                                target: target,
                                                siblings: entries[index].value,
                                                onTap: () =>
                                                    Navigator.of(sheetContext)
                                                        .pop(target),
                                              ),
                                        )
                                        .toList(),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                  ],
                ),
              ],
            ),
      ),
    );
    if (picked == null) return;
    settingsProvider.externalInstallerPackage = picked.package;
    settingsProvider.externalInstallerComponent = picked.activity;
    if (mounted) setState(() {});
  }

  String _shortActivityName(
    InstallerTarget target,
    List<InstallerTarget> siblings,
  ) {
    final String shortName = target.activity.split('.').last;
    final bool hasDuplicate = siblings.any(
      (InstallerTarget sibling) =>
          sibling != target && sibling.activity.split('.').last == shortName,
    );
    return hasDuplicate ? target.activity : shortName;
  }

  String _activityDisplayLabel(
    InstallerTarget target,
    List<InstallerTarget> siblings,
  ) {
    return target.activityLabel ?? _shortActivityName(target, siblings);
  }

  String? _activityDisambiguator(
    InstallerTarget target,
    List<InstallerTarget> siblings,
  ) {
    final String? activityLabel = target.activityLabel;
    if (activityLabel == null) return null;
    final String normalizedLabel = activityLabel.toLowerCase();
    final int matchingLabelCount = siblings
        .where(
          (InstallerTarget sibling) =>
              sibling.activityLabel?.toLowerCase() == normalizedLabel,
        )
        .length;
    return matchingLabelCount > 1 ? _shortActivityName(target, siblings) : null;
  }

  Widget _activityChoiceRow({
    required BuildContext context,
    required InstallerTarget target,
    required List<InstallerTarget> siblings,
    required VoidCallback onTap,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String? disambiguator = _activityDisambiguator(target, siblings);
    final double cornerRadius = SettingsProvider.cardCornerRadiusForScale(
      14,
      context.read<SettingsProvider>().cardCornerScale,
    );
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(52, 3, 12, 3),
      child: Material(
        color: colorScheme.surfaceContainerHighest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cornerRadius),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          onTap: onTap,
          contentPadding: const EdgeInsetsDirectional.fromSTEB(14, 2, 8, 2),
          minTileHeight: 48,
          title: Text(
            _activityDisplayLabel(target, siblings),
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          subtitle: disambiguator == null
              ? null
              : Text(
                  disambiguator,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
          trailing: const Icon(Icons.chevron_right_rounded, size: 20),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final SettingsProvider settingsProvider = context.watch<SettingsProvider>();
    return FutureBuilder<List<InstallerTarget>>(
      future: _targetsFuture,
      builder:
          (
            BuildContext context,
            AsyncSnapshot<List<InstallerTarget>> snapshot,
          ) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const ListTile(
                contentPadding: EdgeInsets.symmetric(horizontal: 8),
                leading: SizedBox.square(
                  dimension: 24,
                  child: LegacyMaterialBridge(
                    child: ExpressiveLoadingIndicator(),
                  ),
                ),
              );
            }
            final List<InstallerTarget> targets =
                snapshot.data ?? const <InstallerTarget>[];
            final InstallerTarget? current = _current(
              targets,
              settingsProvider,
            );
            final List<InstallerTarget> currentPackageTargets = targets
                .where(
                  (InstallerTarget target) =>
                      target.package == current?.package,
                )
                .toList();
            final int intentCount = currentPackageTargets
                .map((InstallerTarget target) => target.activity)
                .toSet()
                .length;
            final String subtitle = current != null
                ? intentCount > 1
                      ? '${current.label} · '
                            '${_activityDisplayLabel(current, currentPackageTargets)}'
                      : current.label
                : settingsProvider.externalInstallerPackage ??
                      tr('externalInstallerUnset');
            return ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              leading: _targetIcon(current),
              title: Text(tr('chooseExternalInstaller')),
              subtitle: Text(subtitle),
              trailing: const Icon(Icons.expand_more_rounded),
              onTap: () => _choose(targets, settingsProvider),
            );
          },
    );
  }
}
