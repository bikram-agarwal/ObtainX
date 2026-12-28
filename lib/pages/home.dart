import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:app_links/app_links.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:obtainium/components/liquid_glass_nav_pill.dart';
import 'package:obtainium/components/liquid_glass_surface.dart';
import 'package:obtainium/components/ui_widgets.dart' show unfocusTextInput;
import 'package:obtainium/layout_breakpoints.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/pages/add_app.dart';
import 'package:obtainium/pages/app.dart' show loadIconsAndScanStoresFor;
import 'package:obtainium/pages/apps.dart';
import 'package:obtainium/pages/import_export.dart';
import 'package:obtainium/pages/import_from_url_list.dart'
    show importUrlListEntries, urlImportEntriesFromLink;
import 'package:obtainium/pages/settings.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/services/shared_url_receiver.dart';
import 'package:obtainium/theme.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:obtainium/widgets/app_fix_target.dart';
import 'package:provider/provider.dart';

/// The link import that pasted [text] holds, as one `obtainium://` link, or
/// null when it holds anything else (a list of app URLs, say).
///
/// Takes `obtainium://app/` and `apps/` links, one or several, each on its own
/// line. "Share app configuration as HTML link" sends them that way, each
/// wrapped in a web page that redirects to it. Also takes the JSON a link
/// carries (one app, or a list of apps), or an export's JSON. From an export,
/// only its apps are read, each with its own settings; its ObtainX-wide
/// settings block is left out, as a link import never changes those. Several
/// links become one `apps/` link, so they open as one import.
Uri? linkImportIn(String text) {
  final String trimmed = text.trim();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    try {
      final Object? json = jsonDecode(trimmed);
      final Object? apps = json is Map && json['apps'] is List
          ? json['apps']
          : json;
      final String action = apps is List ? 'apps' : 'app';
      return Uri.parse(
        'obtainium://$action/${Uri.encodeComponent(jsonEncode(apps))}',
      );
    } catch (_) {
      return null;
    }
  }
  final List<String> pasted = trimmed
      .split(RegExp(r'\s+'))
      .where((String part) => part.isNotEmpty)
      .toList();
  final List<Uri> links = [];
  final List<Object?> apps = [];
  for (final String part in pasted) {
    final Uri? link = _importLinkIn(part);
    if (link == null) return null;
    final Object? payload = jsonDecode(linkJson(link));
    if (link.host == 'apps' && payload is List) {
      apps.addAll(payload);
    } else if (link.host == 'app' && payload is Map) {
      apps.add(payload);
    } else {
      return null;
    }
    links.add(link);
  }
  if (links.isEmpty) return null;
  if (links.length == 1) return links.single;
  return Uri.parse('obtainium://apps/${Uri.encodeComponent(jsonEncode(apps))}');
}

/// The JSON an `obtainium://app/` or `apps/` [link] carries: one app, or a
/// list of them — either in the `url` query parameter (Obtainium 1.6+) or in
/// the path.
String linkJson(Uri link) =>
    link.queryParameters['url'] ??
    (link.path.length > 1 ? Uri.decodeComponent(link.path.substring(1)) : '');

/// The apps an `obtainium://app/` or `apps/` [link] carries, laid out as a
/// backup's are, for `parseBackupContent`.
String linkPayload(Uri link) {
  final String data = linkJson(link);
  return link.host == 'app' ? '{ "apps": [$data] }' : '{ "apps": $data }';
}

/// The `obtainium://app/` or `apps/` link that [text] is, unwrapped from its
/// redirect page, or null when it isn't one or its JSON is incomplete.
Uri? _importLinkIn(String text) {
  const String redirectPrefix = 'https://apps.obtainium.imranr.dev/redirect?r=';
  final String link = text.startsWith(redirectPrefix)
      ? text.substring(redirectPrefix.length)
      : text;
  if (!link.startsWith('obtainium://')) return null;
  final Uri? uri = Uri.tryParse(link);
  if (uri == null || !const {'app', 'apps'}.contains(uri.host)) return null;
  try {
    jsonDecode(linkJson(uri));
  } catch (_) {
    return null;
  }
  return uri;
}

/// The listings an `obtainium://open` link (App Info's "App details") names.
///
/// [targetId] is a package ID, giving every listing of that package, one per
/// store it's tracked from, or a listing key, giving that one listing. A
/// package's first listing is keyed by its bare package ID, so the package
/// match is tried first. Empty when nothing matches.
List<AppInMemory> openLinkTargets(AppListings apps, String? targetId) {
  final String id = targetId?.trim() ?? '';
  if (id.isEmpty) return const [];
  final List<AppInMemory> packageListings = apps
      .listingsForPackage(id)
      .toList();
  if (packageListings.isNotEmpty) return packageListings;
  final AppInMemory? listing = apps.containsListingKey(id) ? apps[id] : null;
  return listing == null ? const [] : [listing];
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => HomePageState();
}

class NavigationPageItem {
  final String titleKey;
  final IconData icon;
  final Widget widget;

  NavigationPageItem(this.titleKey, this.icon, this.widget);

  String get title => tr(titleKey);
}

/// Keeps the system navigation-bar padding stable while Android animates the
/// keyboard. Flutter's normal [MediaQueryData.padding] shrinks as
/// [MediaQueryData.viewInsets] grows, even when every Scaffold opts out of IME
/// resizing. Pages that position bottom content from `padding.bottom` would
/// therefore still rebuild and relayout on every keyboard frame.
class _StableBottomPaddingMediaQuery extends StatelessWidget {
  const _StableBottomPaddingMediaQuery({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData mediaQuery = MediaQuery.of(context);
    return MediaQuery(
      data: mediaQuery.copyWith(
        padding: mediaQuery.padding.copyWith(
          bottom: mediaQuery.viewPadding.bottom,
        ),
      ),
      child: child,
    );
  }
}

class _DirectionalIndexedStack extends StatefulWidget {
  const _DirectionalIndexedStack({
    super.key,
    required this.index,
    required this.axis,
    required this.children,
  });

  final int index;
  final Axis axis;
  final List<Widget> children;

  @override
  State<_DirectionalIndexedStack> createState() =>
      _DirectionalIndexedStackState();
}

class _DirectionalIndexedStackState extends State<_DirectionalIndexedStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _animation;
  int _currentIndex = 0;
  int? _previousIndex;
  int _direction = 1;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.index;
    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      value: 1.0,
      vsync: this,
    );
    _animation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOutCubicEmphasized,
    );
    _controller.addStatusListener((status) {
      if (status != AnimationStatus.completed || !mounted) return;
      setState(() {
        _previousIndex = null;
      });
    });
  }

  @override
  void didUpdateWidget(covariant _DirectionalIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == _currentIndex) {
      if (_previousIndex != null) {
        _controller.stop();
        _controller.value = 1.0;
        setState(() {
          _previousIndex = null;
        });
      }
      return;
    }
    _direction = widget.index > _currentIndex ? 1 : -1;
    _previousIndex = _currentIndex;
    _currentIndex = widget.index;
    _controller.forward(from: 0);
  }

  /// Ends a slide that never finished (e.g. interrupted by a shell rebuild).
  void completeTransitionIfStuck() {
    if (_previousIndex == null) return;
    _controller.stop();
    _controller.value = 1.0;
    if (!mounted) return;
    setState(() {
      _previousIndex = null;
    });
  }

  bool _pageIgnoresPointer(int index) {
    if (_previousIndex == null) {
      return index != _currentIndex;
    }
    if (index != _currentIndex && index != _previousIndex) {
      return true;
    }
    final double progress = _animation.value;
    if (index == _previousIndex) {
      return progress >= 0.5;
    }
    if (index == _currentIndex) {
      return progress < 0.5;
    }
    return true;
  }

  @override
  void dispose() {
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  Offset _offsetFor(int index, double progress) {
    if (index == _currentIndex) {
      final double incomingOffset = _direction * (1.0 - progress);
      return widget.axis == Axis.horizontal
          ? Offset(incomingOffset, 0)
          : Offset(0, incomingOffset);
    }
    if (index == _previousIndex) {
      final double outgoingOffset = -_direction * progress;
      return widget.axis == Axis.horizontal
          ? Offset(outgoingOffset, 0)
          : Offset(0, outgoingOffset);
    }
    return Offset.zero;
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedBuilder(
        animation: _animation,
        builder: (context, _) {
          return Stack(
            fit: StackFit.expand,
            children: [
              for (int index = 0; index < widget.children.length; index++)
                Positioned.fill(
                  child: Offstage(
                    offstage: index != _currentIndex && index != _previousIndex,
                    child: TickerMode(
                      enabled:
                          index == _currentIndex || index == _previousIndex,
                      // Offstage pages stay mounted, and their controls would
                      // still take a remote's or keyboard's focus: OK then
                      // opened something on a page that isn't shown.
                      child: ExcludeFocus(
                        excluding: index != _currentIndex,
                        child: IgnorePointer(
                          ignoring: _pageIgnoresPointer(index),
                          child: FractionalTranslation(
                            translation: _offsetFor(index, _animation.value),
                            child: widget.children[index],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class HomePageState extends State<HomePage> {
  List<int> selectedIndexHistory = [];
  int pageSwitchRequestId = 0;
  int prevAppCount = -1;
  bool prevIsLoading = true;
  late AppLinks _appLinks;
  StreamSubscription<Uri>? _linkSubscription;
  static const MethodChannel _shortcutsChannel = MethodChannel(
    'dev.imranr.obtainium/shortcuts',
  );
  Locale? _lastShortcutLocale;
  final SharedUrlReceiver _sharedUrlReceiver = SharedUrlReceiver();

  /// True when a link or share started ObtainX from cold. Back on its Add app
  /// page then closes ObtainX, returning to the app the link came from, and
  /// adding the app stays on that page instead of switching to Apps.
  ///
  /// A link or share that reaches ObtainX while it is running leaves this
  /// false. LinkRelayActivity delivers those to the main window (#354), and
  /// Back there must keep leading to the Apps tab.
  bool isLinkActivity = false;

  /// Bumps when [AppsPageState] FAB chrome (badge, mass obtain, selection)
  /// changes so the bottom nav FAB row can rebuild without [setState] on
  /// [HomePageState] (avoids relayout during pointer routing / tooltips).
  final ValueNotifier<int> appsTabFabChromeTick = ValueNotifier<int>(0);
  int? _lastHomeAppsFabProviderSyncKey;
  bool _homeFabNullStateRetryScheduled = false;

  final GlobalKey<_DirectionalIndexedStackState> _pageStackKey =
      GlobalKey<_DirectionalIndexedStackState>();

  void _onAppsPageFabStateChanged() {
    if (!mounted) return;
    final int activeIndex = selectedIndexHistory.isEmpty
        ? 0
        : selectedIndexHistory.last;
    if (activeIndex != 0) return;
    setState(() {});
  }

  late final List<NavigationPageItem> pages = [
    NavigationPageItem(
      'appsString',
      Icons.apps,
      AppsPage(
        key: GlobalKey<AppsPageState>(),
        homeFabChromeTick: appsTabFabChromeTick,
        onStateChanged: _onAppsPageFabStateChanged,
      ),
    ),
    NavigationPageItem(
      'addApp',
      Icons.add,
      AddAppPage(
        key: GlobalKey<AddAppPageState>(),
        homeFabChromeTick: appsTabFabChromeTick,
        onStateChanged: _onAppsPageFabStateChanged,
      ),
    ),
    NavigationPageItem(
      'importExport',
      Icons.backup_outlined,
      ImportExportPage(key: GlobalKey<ImportExportPageState>()),
    ),
    NavigationPageItem(
      'settings',
      Icons.settings,
      SettingsPage(key: GlobalKey<SettingsPageState>()),
    ),
  ];

  @override
  void initState() {
    super.initState();
    initDeepLinks();
    // Tapping a single-app update notification opens that listing (upstream
    // #3190). One that launched the app is handed over once this registers.
    NotificationsProvider.onOpenAppRequested = _openAppFromNotification;
    appFixTargetNavigator = openFixTarget;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Locale locale = context.locale;
    if (_lastShortcutLocale != locale) {
      _lastShortcutLocale = locale;
      unawaited(_syncLauncherShortcuts());
    }
  }

  Future<void> _syncLauncherShortcuts() async {
    try {
      await _shortcutsChannel.invokeMethod<void>(
        'setLauncherShortcuts',
        <String, dynamic>{
          'shortcuts': <Map<String, String>>[
            <String, String>{
              'id': 'check_updates',
              'shortLabel': tr('shortcutCheckUpdatesShort'),
              'longLabel': tr('shortcutCheckUpdatesLong'),
              'uri': 'obtainium://shortcut/check_updates',
            },
            <String, String>{
              'id': 'add_app',
              'shortLabel': tr('addApp'),
              'longLabel': tr('shortcutAddAppLong'),
              'uri': 'obtainium://shortcut/add_app',
            },
            <String, String>{
              'id': 'updates_available',
              'shortLabel': tr('updates'),
              'longLabel': tr('shortcutUpdatesLong'),
              'uri': 'obtainium://shortcut/updates',
            },
          ],
        },
      );
    } on PlatformException {
      // Ignore on unsupported platforms.
    } on MissingPluginException {
      // Ignore in widget tests / non-Android hosts.
    }
  }

  Future<void> _openAppFromNotification(String listingKey) async {
    final AppsProvider appsProvider = context.read<AppsProvider>();
    await appsProvider.waitForInitialLoad();
    if (!mounted || appsProvider.apps[listingKey] == null) return;
    await switchToAppsTabAndOpenApp(listingKey);
  }

  /// Waits for [key.currentState] to become non-null by checking once per
  /// frame instead of busy-looping with microsecond delays.
  Future<T> _waitForState<T extends State>(GlobalKey<T> key) {
    if (key.currentState != null) return Future.value(key.currentState!);
    final completer = Completer<T>();
    void check(Duration _) {
      if (key.currentState != null) {
        completer.complete(key.currentState!);
      } else {
        WidgetsBinding.instance.addPostFrameCallback(check);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback(check);
    return completer.future;
  }

  Future<void> switchToAppsTabAndOpenApp(String appId) async {
    await switchToPage(0);
    final state = await _waitForState(
      pages[0].widget.key as GlobalKey<AppsPageState>,
    );
    state.openAppById(appId);
  }

  /// Navigates from anywhere in the app to the exact page/section where
  /// [target] can be resolved, then scrolls it into view and briefly highlights
  /// it.
  Future<void> openFixTarget(AppFixTarget target) async {
    if (!mounted) return;
    final NavigatorState rootNavigator = Navigator.of(context);
    if (rootNavigator.canPop()) {
      rootNavigator.popUntil((Route<dynamic> route) => route.isFirst);
    }

    final int targetTabIndex = switch (target) {
      AppFixTarget.backupExportFolder || AppFixTarget.backupApkSaveFolder => 2,
      AppFixTarget.settingsInstallerFix ||
      AppFixTarget.settingsInstallerSetup ||
      AppFixTarget.settingsAccessTokens => 3,
    };

    await switchToPage(targetTabIndex);
    if (!mounted) return;
    final int activeIndex = selectedIndexHistory.isEmpty
        ? 0
        : selectedIndexHistory.last;
    if (activeIndex != targetTabIndex) return;

    if (targetTabIndex == 2) {
      final ImportExportPageState backupState = await _waitForState(
        pages[2].widget.key as GlobalKey<ImportExportPageState>,
      );
      if (!mounted) return;
      await backupState.focusFixTarget(target);
    } else if (targetTabIndex == 3) {
      final SettingsPageState settingsState = await _waitForState(
        pages[3].widget.key as GlobalKey<SettingsPageState>,
      );
      if (!mounted) return;
      await settingsState.focusFixTarget(target);
    }
  }

  Future<void> initDeepLinks() async {
    _appLinks = AppLinks();
    final AppsProvider appsProvider = context.read<AppsProvider>();
    final NotificationsProvider notificationsProvider = context
        .read<NotificationsProvider>();
    final NavigatorState navigator = Navigator.of(context);

    Future<void> goToAddApp(String data) async {
      unawaited(switchToPage(1));
      final state = await _waitForState(
        pages[1].widget.key as GlobalKey<AddAppPageState>,
      );
      state.linkFn(data);
    }

    // A package tracked from several stores: the Apps list, showing only its
    // listings, so the user picks the store.
    Future<void> goToPackageListings(String packageId) async {
      unawaited(switchToPage(0));
      final state = await _waitForState(
        pages[0].widget.key as GlobalKey<AppsPageState>,
      );
      state.showPackageListings(packageId);
    }

    Future<void> goToExistingApp(String appId) async {
      // Go to Apps page
      unawaited(switchToPage(0));
      final state = await _waitForState(
        pages[0].widget.key as GlobalKey<AppsPageState>,
      );
      // Navigate to the app
      state.openAppById(appId);
    }

    Future<void> handleAddUrl(String data) async {
      // A link can arrive on a cold start, before the library has loaded.
      await appsProvider.waitForInitialLoad();

      // See if we already have this app
      final String standardizedUrl = SourceProvider()
          .getSource(data)
          .standardizeUrl(data);

      final AppInMemory? existingApp = appsProvider.apps.values
          .where((AppInMemory a) => a.app.url == standardizedUrl)
          .firstOrNull;

      if (existingApp != null) {
        // The listing key, not the package ID, which picks the wrong listing
        // when the package is tracked from more than one store.
        await goToExistingApp(existingApp.listingKey);
      } else {
        await goToAddApp(data);
      }
    }

    Future<void> handleSharedText(
      String sharedText, {
      bool startedApp = false,
    }) async {
      if (startedApp) isLinkActivity = true;
      final String? sharedUrl = SharedUrlReceiver.extractFirstUrl(sharedText);
      if (sharedUrl == null) {
        showError(UnsupportedURLError());
        return;
      }
      try {
        await handleAddUrl(sharedUrl);
      } catch (e) {
        showError(e);
      }
    }

    Future<void> interpretLink(Uri uri) async {
      final action = uri.host;
      final data =
          uri.queryParameters['url'] ??
          (uri.path.length > 1
              ? Uri.decodeComponent(uri.path.substring(1))
              : '');
      try {
        if (action == 'add') {
          await handleAddUrl(data);
        } else if (action == 'app' || action == 'apps') {
          // Added as Import from URL list adds whatever is typed into it
          // (importUrlListEntries): each app fetched while the sheet is open,
          // and saved as Add app saves. A link can't slip anything else in,
          // such as a "settings" block: only the apps it describes are read.
          await appsProvider.waitForInitialLoad();
          final List<UrlImportEntry> entries = urlImportEntriesFromLink(
            uri,
            appsProvider,
          );
          if (entries.isEmpty) {
            // The link carried no apps at all.
            showMessage(
              tr('importedX', args: [plural('apps', 0).toLowerCase()]),
            );
            return;
          }
          // A link for one app that is already tracked opens it instead. A
          // link for several shows the sheet even when all are tracked:
          // opening one of them would read as the rest having vanished.
          if (entries.length == 1) {
            final UrlImportPlan plan = planUrlImport(
              appsProvider.apps,
              entries,
              SourceProvider(),
            );
            if (plan.alreadyTracked.isNotEmpty) {
              showMessage(tr('appAlreadyAdded'));
              await goToExistingApp(plan.alreadyTracked.single.listingKey);
              return;
            }
          }
          if (!navigator.mounted) return;
          final List<App>? added = await importUrlListEntries(
            navigator.context,
            entries,
            rawJson: readableLinkPayload(linkJson(uri)),
          );
          if (added == null || added.isEmpty) return;
          // A single app's page loads its icon and scans the stores when it
          // opens. A batch has that done here.
          if (added.length == 1) {
            await goToExistingApp(added.single.listingKey);
          } else {
            unawaited(
              loadIconsAndScanStoresFor(
                appsProvider,
                added.map((App app) => app.listingKey).toList(),
              ),
            );
          }
        } else if (action == 'open') {
          await appsProvider.waitForInitialLoad();
          final String? queryId = uri.queryParameters['id']?.trim();
          final String? targetId = queryId != null && queryId.isNotEmpty
              ? queryId
              : (data.trim().isNotEmpty ? data.trim() : null);
          final List<AppInMemory> targets = openLinkTargets(
            appsProvider.apps,
            targetId,
          );
          if (targets.isEmpty) {
            throw ObtainiumError(tr('appNotFound'));
          }
          if (targets.length == 1) {
            await goToExistingApp(targets.single.listingKey);
          } else {
            await goToPackageListings(targets.first.app.id);
          }
        } else {
          throw ObtainiumError(tr('unknown'));
        }
      } catch (e) {
        showError(e);
      }
    }

    // obtainium://refresh[?id=…] (upstream #3050) checks every app, or every
    // listing whose package ID or listing key is the id. It can't change
    // anything else.
    Future<void> refreshFromLink(Uri uri) async {
      try {
        await appsProvider.waitForInitialLoad();
        final String? targetId = uri.queryParameters['id']?.trim();
        if (targetId == null || targetId.isEmpty) {
          await appsProvider.checkUpdatesInForeground(forceAll: true);
        } else {
          final List<String> listingKeys = appsProvider.apps.values
              .where(
                (AppInMemory listing) =>
                    listing.listingKey == targetId ||
                    listing.app.id == targetId,
              )
              .map((AppInMemory listing) => listing.listingKey)
              .toList();
          if (listingKeys.isEmpty) {
            throw ObtainiumError(tr('appNotFound'));
          }
          await appsProvider.checkUpdatesInForeground(specificIds: listingKeys);
        }
        // As after a pull-to-refresh: a successful check clears the update
        // notifications nothing pending needs any more (upstream #3415).
        unawaited(
          appsProvider.clearStaleUpdateNotifications(notificationsProvider),
        );
      } catch (e) {
        showError(e is CheckUpdatesException ? e.errors : e);
      }
    }

    Future<void> handleShortcut(Uri uri) async {
      switch (uri.path) {
        case '/check_updates':
          await switchToPage(0);
          await appsProvider.waitForInitialLoad();
          final state = await _waitForState(
            pages[0].widget.key as GlobalKey<AppsPageState>,
          );
          state.triggerUpdateCheck();
          break;
        case '/add_app':
          await switchToPage(1);
          break;
        case '/updates':
          await switchToPage(0);
          final state = await _waitForState(
            pages[0].widget.key as GlobalKey<AppsPageState>,
          );
          state.showUpdatesOnly();
          break;
      }
    }

    // Another app or a browser opened the link, so back returns there. A link
    // pasted into Import from URL list never comes here: that page adds it as
    // it adds a URL. A refresh link only starts a check and leaves the user
    // where they are, so it doesn't make this a link activity.
    Future<void> interpretIncomingLink(Uri uri, {bool startedApp = false}) {
      if (uri.host == 'shortcut') {
        unawaited(handleShortcut(uri));
        return Future<void>.value();
      }
      if (uri.host == 'refresh') {
        // Not awaited: a check can take minutes, and the link and share
        // listeners below must not wait for it (links arriving unheard are
        // dropped). refreshFromLink shows its own errors.
        unawaited(refreshFromLink(uri));
        return Future<void>.value();
      }
      if (startedApp) isLinkActivity = true;
      // interpretLink reads an add link's URL before its own try, as upstream
      // does, and escapes that aren't UTF-8 throw there. Uncaught, that would
      // stop a cold start here, before the listeners below are set up.
      return interpretLink(uri).catchError((Object e) => showError(e));
    }

    // Check initial link if app was in cold state (terminated)
    final appLink = await _appLinks.getInitialLink();
    var initLinked = false;
    if (appLink != null) {
      await interpretIncomingLink(appLink, startedApp: true);
      initLinked = true;
    }
    if (!mounted) return;
    _sharedUrlReceiver.listen(handleSharedText);
    final String? initialSharedText = await _sharedUrlReceiver
        .getInitialSharedText();
    if (initialSharedText != null) {
      await handleSharedText(initialSharedText, startedApp: true);
    }
    // Handle link when app is in warm state (front or background)
    if (!mounted) return;
    _linkSubscription = _appLinks.uriLinkStream.listen((uri) async {
      if (!initLinked) {
        await interpretIncomingLink(uri);
      } else {
        initLinked = false;
      }
    });
  }

  Widget _floatingHomeNavigationBar({
    required List<NavigationPageItem> pages,
    required int selectedIndex,
    required int updateCount,
    required bool blurBottomNav,
    required bool liquidGlassEnabled,
    required ColorScheme scheme,
    required BuildContext context,
  }) {
    context.select<AppsProvider, int>(
      (AppsProvider provider) => Object.hash(
        provider.loadingApps,
        provider.appsListRevision,
        provider.apps.length,
        provider.pendingUpdateCount,
        provider.areDownloadsRunning(),
      ),
    );
    return ValueListenableBuilder<int>(
      valueListenable: appsTabFabChromeTick,
      builder: (BuildContext context, int _, Widget? child) {
        return _floatingHomeNavigationBarContent(
          pages: pages,
          selectedIndex: selectedIndex,
          updateCount: updateCount,
          blurBottomNav: blurBottomNav,
          liquidGlassEnabled: liquidGlassEnabled,
          scheme: scheme,
          context: context,
        );
      },
    );
  }

  Widget _floatingHomeNavigationBarContent({
    required List<NavigationPageItem> pages,
    required int selectedIndex,
    required int updateCount,
    required bool blurBottomNav,
    required bool liquidGlassEnabled,
    required ColorScheme scheme,
    required BuildContext context,
  }) {
    final bool keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (keyboardOpen) {
      // Remove the blurred navigation surface immediately. Animating its
      // BackdropFilter while Android animates the IME makes every keyboard
      // frame compete with a second full-width compositing animation, which
      // produces the staged keyboard motion on every page containing a field.
      return const SizedBox.shrink();
    }
    final double bottomInset = MediaQuery.paddingOf(context).bottom;

    bool isAddAppSubFlowActive = false;
    if (selectedIndex == 1) {
      final key = pages[1].widget.key;
      if (key is GlobalKey<AddAppPageState>) {
        if (key.currentState != null) {
          isAddAppSubFlowActive = key.currentState!.isSubFlowActive;
        }
      }
    }

    // Check AppsPageState for side FABs when on the Apps tab (selectedIndex == 0)
    Widget? leadingFab;
    Widget? trailingFab;

    if (selectedIndex == 0) {
      final key = pages[0].widget.key;
      if (key is GlobalKey<AppsPageState>) {
        if (key.currentState != null) {
          final state = key.currentState!;

          // 1. Left side FAB: Update-all FAB (when operations available) with bottom-left badge
          if (state.hasMassObtainOperations) {
            final Widget rawFabButton = FloatingActionButton.small(
              heroTag: 'home_update_all_fab',
              backgroundColor: liquidGlassEnabled
                  ? Colors.transparent
                  : scheme.primaryContainer,
              foregroundColor: scheme.onPrimaryContainer,
              elevation: liquidGlassEnabled ? 0 : null,
              focusElevation: liquidGlassEnabled ? 0 : null,
              hoverElevation: liquidGlassEnabled ? 0 : null,
              highlightElevation: liquidGlassEnabled ? 0 : null,
              onPressed: () {
                hapticSelection();
                state.runMassObtain();
              },
              tooltip: null,
              child: Icon(
                Icons.file_download_outlined,
                size: 20,
                semanticLabel: tr('installUpdateApps'),
              ),
            );
            final Widget fabButton = liquidGlassEnabled
                ? LiquidGlassSurface(
                    shape: FloatingActionButtonTheme.of(context).shape,
                    borderRadius: BorderRadius.circular(AppRadii.fab),
                    tintColor: liquidGlassFabTint(
                      scheme,
                      baseColor: scheme.primaryContainer,
                    ),
                    blurRadius: 3.0,
                    rimWidth: 1.0,
                    child: rawFabButton,
                  )
                : rawFabButton;

            leadingFab = Stack(
              clipBehavior: Clip.none,
              children: [
                fabButton,
                if (state.pageUpdateCount > 0)
                  Positioned(
                    left: -4,
                    bottom: -4,
                    child: Badge(
                      label: Text(state.pageUpdateCount.toString()),
                      backgroundColor: scheme.error,
                      textColor: scheme.onError,
                    ),
                  ),
              ],
            );
          }

          // 2. Right side FAB: View Options FAB or Selection Actions FAB
          if (state.isSelectionActive) {
            final Widget rawActionsFab = FloatingActionButton.small(
              heroTag: 'home_actions_fab',
              backgroundColor: liquidGlassEnabled
                  ? Colors.transparent
                  : scheme.primary,
              foregroundColor: scheme.onPrimary,
              elevation: liquidGlassEnabled ? 0 : null,
              focusElevation: liquidGlassEnabled ? 0 : null,
              hoverElevation: liquidGlassEnabled ? 0 : null,
              highlightElevation: liquidGlassEnabled ? 0 : null,
              onPressed: () {
                hapticSelection();
                state.openSelectionActionsSheet();
              },
              tooltip: null,
              child: Icon(
                Icons.checklist,
                size: 20,
                semanticLabel: plural('action', 2),
              ),
            );
            trailingFab = liquidGlassEnabled
                ? LiquidGlassSurface(
                    shape: FloatingActionButtonTheme.of(context).shape,
                    borderRadius: BorderRadius.circular(AppRadii.fab),
                    tintColor: liquidGlassFabTint(
                      scheme,
                      baseColor: scheme.primary,
                    ),
                    blurRadius: 3.0,
                    rimWidth: 1.0,
                    child: rawActionsFab,
                  )
                : rawActionsFab;
          } else {
            final Widget rawOptionsFab = FloatingActionButton.small(
              heroTag: 'home_view_options_fab',
              backgroundColor: liquidGlassEnabled
                  ? Colors.transparent
                  : scheme.surfaceContainerHighest,
              foregroundColor: scheme.onSurfaceVariant,
              elevation: liquidGlassEnabled ? 0 : null,
              focusElevation: liquidGlassEnabled ? 0 : null,
              hoverElevation: liquidGlassEnabled ? 0 : null,
              highlightElevation: liquidGlassEnabled ? 0 : null,
              onPressed: () {
                hapticSelection();
                state.openViewOptionsSheet();
              },
              tooltip: null,
              child: Icon(
                Icons.tune,
                size: 20,
                semanticLabel: tr('appsViewOptions'),
              ),
            );
            trailingFab = liquidGlassEnabled
                ? LiquidGlassSurface(
                    shape: FloatingActionButtonTheme.of(context).shape,
                    borderRadius: BorderRadius.circular(AppRadii.fab),
                    tintColor: liquidGlassFabTint(
                      scheme,
                      baseColor: scheme.surfaceContainerHighest,
                    ),
                    blurRadius: 3.0,
                    rimWidth: 1.0,
                    child: rawOptionsFab,
                  )
                : rawOptionsFab;
          }
        } else if (!_homeFabNullStateRetryScheduled) {
          _homeFabNullStateRetryScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _homeFabNullStateRetryScheduled = false;
            if (mounted) {
              appsTabFabChromeTick.value = appsTabFabChromeTick.value + 1;
            }
          });
        }
      }
    }

    final Widget pillRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(pages.length, (int index) {
        final bool isSelected = selectedIndex == index;
        final page = pages[index];

        final Widget iconWidget = Icon(
          page.icon,
          size: 21,
          color: isSelected
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
        );

        return InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: () async {
            hapticSelection();
            unawaited(switchToPage(index));
          },
          child: AnimatedContainer(
            // M3 expressive (emphasized) motion, matched to the page transition
            // above so the selection indicator settles in sync with the page.
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOutCubicEmphasized,
            margin: const EdgeInsets.symmetric(horizontal: 2.0),
            padding: EdgeInsets.symmetric(
              horizontal: isSelected ? 15.0 : 11.0,
              vertical: 10.0,
            ),
            decoration: BoxDecoration(
              color: isSelected ? scheme.primaryContainer : Colors.transparent,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                iconWidget,
                ClipRect(
                  child: AnimatedSize(
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeInOutCubicEmphasized,
                    child: isSelected
                        ? Padding(
                            padding: const EdgeInsets.only(left: 7.0),
                            child: Text(
                              page.title,
                              maxLines: 1,
                              overflow: TextOverflow.clip,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    );

    final Widget pillContent = Padding(
      padding: const EdgeInsets.all(5.0),
      child: pillRow,
    );

    final Widget pillShape = liquidGlassEnabled
        ? LiquidGlassNavPill(
            items: List<LiquidGlassNavItem>.generate(
              pages.length,
              (int index) => LiquidGlassNavItem(
                label: pages[index].title,
                icon: pages[index].icon,
              ),
            ),
            selectedIndex: selectedIndex,
            onItemSelected: (int index) {
              unawaited(switchToPage(index));
            },
          )
        : Material(
            elevation: 6,
            shadowColor: Colors.black.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(30),
            color: Colors.transparent,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(30),
              child: BackdropFilter(
                enabled: blurBottomNav,
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: blurBottomNav ? 0.55 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(30),
                  ),
                  child: pillContent,
                ),
              ),
            ),
          );

    final Widget compositeRow = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        SizedBox(
          width: 48,
          child: leadingFab != null
              ? Align(alignment: Alignment.centerRight, child: leadingFab)
              : const SizedBox.shrink(),
        ),
        const SizedBox(width: 8),
        pillShape,
        const SizedBox(width: 8),
        SizedBox(
          width: 48,
          child: trailingFab != null
              ? Align(alignment: Alignment.centerLeft, child: trailingFab)
              : const SizedBox.shrink(),
        ),
      ],
    );

    return AnimatedSlide(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOutCubicEmphasized,
      offset: isAddAppSubFlowActive ? const Offset(0, 1.5) : Offset.zero,
      child: Padding(
        padding: EdgeInsets.only(
          left: 12.0,
          right: 12.0,
          bottom: 10.0 + bottomInset,
        ),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: FittedBox(fit: BoxFit.scaleDown, child: compositeRow),
        ),
      ),
    );
  }

  Future<void> switchToPage(int index) async {
    final int activeIndex = selectedIndexHistory.isEmpty
        ? 0
        : selectedIndexHistory.last;
    if (activeIndex == index) {
      _pageStackKey.currentState?.completeTransitionIfStuck();
      return;
    }

    if (!await _confirmActivePageCanNavigateAway(activeIndex)) {
      return;
    }
    if (!mounted) {
      return;
    }
    unfocusTextInput();

    pageSwitchRequestId += 1;
    final int currentRequestId = pageSwitchRequestId;

    if (index == 0) {
      if (!mounted || currentRequestId != pageSwitchRequestId) {
        return;
      }
      setState(() {
        selectedIndexHistory.clear();
      });
    } else if (selectedIndexHistory.isEmpty ||
        (selectedIndexHistory.isNotEmpty &&
            selectedIndexHistory.last != index)) {
      if (!mounted || currentRequestId != pageSwitchRequestId) {
        return;
      }
      setState(() {
        final int existingIndex = selectedIndexHistory.indexOf(index);
        if (existingIndex >= 0) {
          selectedIndexHistory.removeAt(existingIndex);
        }
        selectedIndexHistory.add(index);
      });
    }
  }

  Future<bool> _confirmActivePageCanNavigateAway(int activeIndex) async {
    final currentKey = pages[activeIndex].widget.key;
    if (currentKey is GlobalKey<AddAppPageState>) {
      return currentKey.currentState?.confirmCancelBulkScanForNavigation() ??
          true;
    }
    if (currentKey is GlobalKey<SettingsPageState>) {
      return currentKey.currentState?.confirmDiscardUnsavedChanges() ?? true;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // Only the app-count, loading flag, and update count are needed here;
    // using select() avoids rebuilding the home scaffold on every
    // download-progress notification.
    final (int appsCount, bool isLoading, int updateCount) = context
        .select<AppsProvider, (int, bool, int)>(
          (p) => (p.apps.length, p.loadingApps, p.pendingUpdateCount),
        );
    // Only shell layout settings are watched here; page switching is handled
    // locally by the mounted tab stack.
    context.select<SettingsProvider, int>(
      (s) => Object.hash(
        s.progressiveBlurEnabled,
        s.liquidGlassEnabled,
        s.alwaysUsePhoneLayout,
      ),
    );
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();

    final AddAppPageState? addPageState =
        (pages[1].widget.key as GlobalKey<AddAppPageState>).currentState;
    if (!prevIsLoading &&
        prevAppCount >= 0 &&
        appsCount > prevAppCount &&
        selectedIndexHistory.isNotEmpty &&
        selectedIndexHistory.last == 1 &&
        !isLinkActivity &&
        !(addPageState?.isBulkAdding ?? false)) {
      switchToPage(0);
    }
    prevAppCount = appsCount;
    prevIsLoading = isLoading;

    final int homeAppsFabProviderSyncKey = Object.hash(
      appsCount,
      isLoading,
      updateCount,
    );
    if (_lastHomeAppsFabProviderSyncKey != null &&
        homeAppsFabProviderSyncKey != _lastHomeAppsFabProviderSyncKey) {
      appsTabFabChromeTick.value = appsTabFabChromeTick.value + 1;
    }
    _lastHomeAppsFabProviderSyncKey = homeAppsFabProviderSyncKey;

    return PopScope(
      canPop:
          isLinkActivity &&
          selectedIndexHistory.length == 1 &&
          selectedIndexHistory.last == 1,
      onPopInvokedWithResult: (bool didPop, dynamic result) async {
        if (didPop) return;
        final int activeIndex = selectedIndexHistory.isEmpty
            ? 0
            : selectedIndexHistory.last;
        final currentKey = pages[activeIndex].widget.key;
        if (currentKey is GlobalKey<AddAppPageState>) {
          final AddAppPageState? addAppPageState = currentKey.currentState;
          if (addAppPageState != null) {
            // The nested Add App PopScope owns back navigation while its
            // launcher is showing an inline flow. Handling the same event here
            // would open a second discard dialog and then switch tabs.
            if (addAppPageState.hasInlineLauncherFlow) return;
            if (!await addAppPageState.confirmCancelBulkScanForNavigation()) {
              return;
            }
            if (!mounted || !addAppPageState.mounted) {
              return;
            }
            if (addAppPageState.handleBack()) return;
          }
        }
        if (currentKey is GlobalKey<SettingsPageState>) {
          final SettingsPageState? settingsPageState = currentKey.currentState;
          if (settingsPageState != null) {
            if (!await settingsPageState.confirmDiscardUnsavedChanges()) {
              return;
            }
          }
        }
        if (currentKey is GlobalKey<AppsPageState>) {
          if (currentKey.currentState?.handleBack() == true) return;
        }
        if (selectedIndexHistory.isNotEmpty) {
          // Back leaves the tabs, it does not retrace them. Tabs are siblings,
          // so visiting Add app → Backup → Settings should not cost three
          // presses to get out - the Apps tab is the one place back leads to.
          setState(() {
            selectedIndexHistory.clear();
          });
          return;
        }
        final AppsPageState? appsPageState =
            (pages[0].widget.key as GlobalKey<AppsPageState>).currentState;
        if (appsPageState == null || !appsPageState.handleBack()) {
          // Root route: Navigator.pop would remove [HomePage] and leave an empty
          // [MaterialApp] (black screen). Minimize/finish the activity instead.
          unawaited(SystemNavigator.pop());
        }
      },
      child: Builder(
        builder: (BuildContext context) {
          final ColorScheme scheme = Theme.of(context).colorScheme;
          final bool blurBottomNav = settingsProvider.progressiveBlurEnabled;
          final bool liquidGlassEnabled = settingsProvider.liquidGlassEnabled;
          final double screenWidth = MediaQuery.sizeOf(context).width;
          final Orientation orientation = MediaQuery.orientationOf(context);
          final Axis pageTransitionAxis = orientation == Orientation.landscape
              ? Axis.vertical
              : Axis.horizontal;
          final bool isLargeScreen =
              screenWidth >= kLargeScreenWidthBreakpoint &&
              !settingsProvider.alwaysUsePhoneLayout;

          // Shared icon builder (adds the update-count badge to the first tab),
          // and build only the destination list the current layout actually
          // uses instead of both every frame.
          Widget navIcon(MapEntry<int, NavigationPageItem> entry) =>
              entry.key == 0 && updateCount > 0
              ? Badge(
                  label: Text(updateCount.toString()),
                  child: Icon(entry.value.icon),
                )
              : Icon(entry.value.icon);

          // NavigationRailDestination.selectedIcon defaults to [icon] when
          // omitted, so the previous explicit duplicate isn't needed.
          final List<NavigationRailDestination> homeNavRailDestinations =
              isLargeScreen
              ? pages
                    .asMap()
                    .entries
                    .map(
                      (entry) => NavigationRailDestination(
                        icon: navIcon(entry),
                        label: Text(entry.value.title),
                      ),
                    )
                    .toList()
              : const <NavigationRailDestination>[];

          final int homeNavSelectedIndex = selectedIndexHistory.isEmpty
              ? 0
              : selectedIndexHistory.last;

          return Scaffold(
            // Don't resize the shell for the keyboard. A resize relays-out and
            // repaints every mounted tab on each IME animation frame. The
            // floating blurred navigation surface is removed immediately while
            // the keyboard is open, and the keyboard overlays page content.
            // Note this also stops the shell consuming the bottom inset, so it
            // reaches the nested Apps/Add-App Scaffolds — they are deliberately
            // resizeToAvoidBottomInset:false too, because extendBody draws their
            // bodies behind this blurred nav bar and a per-frame body relayout
            // would re-raster the blur and bring the stutter back. Trade-off:
            // the keyboard overlays bottom content rather than pushing it up
            // (the search/URL fields are top-anchored, so they stay visible).
            resizeToAvoidBottomInset: false,
            backgroundColor: scheme.surface,
            extendBody: !isLargeScreen,
            body: isLargeScreen
                ? Builder(
                    builder: (BuildContext context) {
                      final bool useLiquidGlassRail =
                          liquidGlassEnabled && !settingsProvider.isTV;
                      final Widget rail = useLiquidGlassRail
                          ? SafeArea(
                              right: false,
                              child: Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  start: 6.0,
                                  end: 6.0,
                                  top: 8.0,
                                  bottom: 8.0,
                                ),
                                child: Center(
                                  child: LiquidGlassNavPill(
                                    axis: Axis.vertical,
                                    items: pages
                                        .asMap()
                                        .entries
                                        .map(
                                          (
                                            MapEntry<int, NavigationPageItem>
                                            entry,
                                          ) => LiquidGlassNavItem(
                                            label: entry.value.title,
                                            icon: entry.value.icon,
                                            badgeCount: entry.key == 0
                                                ? updateCount
                                                : 0,
                                          ),
                                        )
                                        .toList(growable: false),
                                    selectedIndex: homeNavSelectedIndex,
                                    onItemSelected: (int index) {
                                      unawaited(switchToPage(index));
                                    },
                                  ),
                                ),
                              ),
                            )
                          : MediaQuery(
                              data: MediaQuery.of(context).copyWith(
                                padding: MediaQuery.of(context).padding
                                    .copyWith(
                                      left:
                                          MediaQuery.of(context).padding.left >
                                              0
                                          ? 24.0
                                          : 0.0,
                                      right:
                                          MediaQuery.of(context).padding.right >
                                              0
                                          ? 24.0
                                          : 0.0,
                                    ),
                              ),
                              child: NavigationRail(
                                selectedIndex: homeNavSelectedIndex,
                                onDestinationSelected: (int index) async {
                                  hapticSelection();
                                  unawaited(switchToPage(index));
                                },
                                labelType: NavigationRailLabelType.all,
                                destinations: homeNavRailDestinations,
                                backgroundColor: scheme.surface,
                              ),
                            );
                      final Widget shellRow = Row(
                        children: [
                          rail,
                          if (!useLiquidGlassRail)
                            VerticalDivider(
                              width: 1,
                              thickness: 1,
                              color: scheme.outlineVariant.withAlpha(50),
                            ),
                          Expanded(
                            child: MediaQuery.removePadding(
                              context: context,
                              removeLeft: true,
                              removeRight: true,
                              child: _StableBottomPaddingMediaQuery(
                                child: _DirectionalIndexedStack(
                                  key: _pageStackKey,
                                  index: homeNavSelectedIndex,
                                  axis: pageTransitionAxis,
                                  children: pages.map((p) => p.widget).toList(),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                      if (!useLiquidGlassRail) return shellRow;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned.fill(
                            child: settingsProvider.useGradientBackground
                                ? DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient:
                                          scheme.schemePageBackgroundGradient,
                                    ),
                                  )
                                : ColoredBox(color: scheme.surface),
                          ),
                          shellRow,
                        ],
                      );
                    },
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      // Keep all four pages mounted while sliding only the
                      // active page pair during tab changes.
                      _StableBottomPaddingMediaQuery(
                        child: _DirectionalIndexedStack(
                          key: _pageStackKey,
                          index: homeNavSelectedIndex,
                          axis: pageTransitionAxis,
                          children: pages.map((p) => p.widget).toList(),
                        ),
                      ),
                      _floatingHomeNavigationBar(
                        pages: pages,
                        selectedIndex: homeNavSelectedIndex,
                        updateCount: updateCount,
                        blurBottomNav: blurBottomNav,
                        liquidGlassEnabled: liquidGlassEnabled,
                        scheme: scheme,
                        context: context,
                      ),
                    ],
                  ),
            bottomNavigationBar: null,
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    if (NotificationsProvider.onOpenAppRequested == _openAppFromNotification) {
      NotificationsProvider.onOpenAppRequested = null;
    }
    if (appFixTargetNavigator == openFixTarget) {
      appFixTargetNavigator = null;
    }
    appsTabFabChromeTick.dispose();
    _linkSubscription?.cancel();
    _sharedUrlReceiver.dispose();
    super.dispose();
  }
}
