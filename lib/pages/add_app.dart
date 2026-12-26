import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/layout_breakpoints.dart';
import 'package:obtainium/components/app_page_section_surface.dart';
import 'package:obtainium/components/app_page_section_title.dart';
import 'package:obtainium/components/bulk_add_widget.dart';
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/generated_form_renderer.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show AppAlertDialog, LiquidGlassFab, showAppDialog, watchLiquidGlassEnabled;
import 'package:obtainium/components/rippling_wavy_progress/linear.dart';
import 'package:obtainium/components/tv_focus.dart' show TvTextFieldFocus;
import 'package:obtainium/components/ui_widgets.dart'
    show showConfirmDialog, unfocusTextInput;
import 'package:obtainium/components/version_regex_assist_dialog.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/main.dart';
import 'package:obtainium/pages/app.dart';
import 'package:obtainium/pages/bulk_add_apps.dart';
import 'package:obtainium/pages/home.dart';
import 'package:obtainium/pages/import_export.dart';
import 'package:obtainium/pages/import_from_url_list.dart';
import 'package:obtainium/pages/import_github_stars.dart';
import 'package:obtainium/pages/page_route_slide_up.dart';
import 'package:obtainium/pages/settings.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/virustotal_provider.dart';
import 'package:obtainium/store_source_icons.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/theme/app_form_field_styles.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:obtainium/theme/m3e_expressive_list.dart';
import 'package:obtainium/utils/format_utils.dart';
import 'package:obtainium/utils/update_health.dart' show updateHealthSectionKey;
import 'package:obtainium/widgets/help_hint_icon.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher_string.dart';

const double _appVaultFabBottomGap = 8.0;
const double _fabHorizontalMargin = 16.0;
const double _fabMinimumSafeBottomPadding = 16.0;

/// Height of the extended save FAB. It floats over the scroll view instead of
/// taking layout space, so the scrolled content has to reserve this itself or
/// the last card ends up underneath it.
const double _bottomActionFabHeight = 56.0;

/// Corner radius of the search and result-filter fields' pills, which their
/// TV focus ring follows too.
const double _searchFieldRadius = 30;
InlineSpan _tooltipMessageWithBoldMarkdown(String message) {
  final List<String> messageParts = message.split('**');
  return TextSpan(
    children: [
      for (int partIndex = 0; partIndex < messageParts.length; partIndex++)
        TextSpan(
          text: messageParts[partIndex],
          style: partIndex.isOdd
              ? const TextStyle(fontWeight: FontWeight.bold)
              : null,
        ),
    ],
  );
}

/// Autocomplete entries for the repo-URL field of a source's search prompt.
///
/// Only sources with no [AppSource.hosts] prompt (F-Droid third-party repos),
/// and what they want is the repo itself. Tracked apps are stripped back to
/// origin + path, so the several apps added from one repo collapse to the one
/// URL worth suggesting instead of repeating it per `?appid=`.
List<String> searchPromptAutoCompleteOptions({
  required Iterable<String> trackedAppUrls,
}) {
  final List<String> options = [];
  for (final String trackedAppUrl in trackedAppUrls) {
    final Uri? trackedUri = Uri.tryParse(trackedAppUrl);
    if (trackedUri == null ||
        trackedUri.host.isEmpty ||
        (trackedUri.scheme != 'https' && trackedUri.scheme != 'http')) {
      continue;
    }
    final String option = '${trackedUri.origin}${trackedUri.path}';
    if (!options.contains(option)) {
      options.add(option);
    }
  }
  return options;
}

enum _AddMode { launcher, byUrl, search }

/// One way to search a store: its search profile (D20, upstream 310cca1e).
/// [source] is a template; searches run on fresh instances.
class _SearchProfileOption {
  const _SearchProfileOption(
    this.source,
    this.profile, {
    required this.storeHasProfiles,
  });

  final AppSource source;
  final SourceSearchProfile profile;

  /// Whether the store has several profiles, so its results say which one
  /// found them.
  final bool storeHasProfiles;
}

/// A search result's key (D20): `profileId|url`, so one URL that two profiles
/// found stays two results, each adding with its own profile's settings.
String _searchResultKey(String profileId, String url) => '$profileId|$url';

String _searchResultProfileId(String key) => key.substring(0, key.indexOf('|'));

String _searchResultUrl(String key) => key.substring(key.indexOf('|') + 1);

/// A single entry displayed in the inline source search results list.
class SearchResultDisplayEntry {
  const SearchResultDisplayEntry({
    required this.sourceIdentifier,
    required this.subtitleLines,
    this.starCount,
  });

  final String sourceIdentifier;
  final List<String> subtitleLines;
  final int? starCount;
}

/// Filters search results by [filterQuery] and optionally sorts by star count
/// descending, placing unstarred entries after starred ones while preserving
/// relative order for ties and non-forge sources.
List<MapEntry<String, SearchResultDisplayEntry>> filterAndSortSearchResults(
  Map<String, SearchResultDisplayEntry> results, {
  required String filterQuery,
  required bool sortByStars,
}) {
  final String normalizedFilter = filterQuery.trim().toLowerCase();
  final List<MapEntry<String, SearchResultDisplayEntry>> filteredEntries =
      results.entries.where((MapEntry<String, SearchResultDisplayEntry> entry) {
        if (normalizedFilter.isEmpty) return true;
        final String resultUrl = _searchResultUrl(entry.key).toLowerCase();
        final String subtitleText = entry.value.subtitleLines
            .join(' ')
            .toLowerCase();
        return resultUrl.contains(normalizedFilter) ||
            subtitleText.contains(normalizedFilter);
      }).toList();

  if (!sortByStars) {
    return filteredEntries;
  }

  final List<({int index, MapEntry<String, SearchResultDisplayEntry> entry})>
  indexedEntries = [
    for (int index = 0; index < filteredEntries.length; index++)
      (index: index, entry: filteredEntries[index]),
  ];

  indexedEntries.sort((leftItem, rightItem) {
    final int? leftStars = leftItem.entry.value.starCount;
    final int? rightStars = rightItem.entry.value.starCount;
    if (leftStars != null && rightStars != null) {
      final int starComparison = rightStars.compareTo(leftStars);
      if (starComparison != 0) return starComparison;
      return leftItem.index.compareTo(rightItem.index);
    }
    if (leftStars != null) return -1;
    if (rightStars != null) return 1;
    return leftItem.index.compareTo(rightItem.index);
  });

  return [for (final indexedItem in indexedEntries) indexedItem.entry];
}

enum _AddAppLauncherDestination {
  addByUrl,
  searchSources,
  batchSearch,
  bulkSearch,
  importUrlList,
  githubStars,
}

class _PackageIdDetectionResult {
  final bool isTrackOnly;
  final Object? downloadedArtifact;
  final int? preferredApkIndex;
  final Object? error;

  const _PackageIdDetectionResult.trackOnly()
    : isTrackOnly = true,
      downloadedArtifact = null,
      preferredApkIndex = null,
      error = null;

  const _PackageIdDetectionResult.downloaded(
    this.downloadedArtifact, {
    this.preferredApkIndex,
  }) : isTrackOnly = false,
       error = null;

  const _PackageIdDetectionResult.error(this.error)
    : isTrackOnly = false,
      downloadedArtifact = null,
      preferredApkIndex = null;
}

class AddAppPage extends StatefulWidget {
  const AddAppPage({super.key, this.homeFabChromeTick, this.onStateChanged})
    : _initialMode = _AddMode.launcher,
      _initialUrl = null,
      _searchAddsMultipleApps = false,
      _onBatchSearchSaved = null,
      _onEmbeddedAddCompleted = null,
      _embeddedDetail = false;

  const AddAppPage._flow({
    super.key,
    required _AddMode initialMode,
    this._initialUrl,
    bool searchAddsMultipleApps = false,
    Future<void> Function()? onBatchSearchSaved,
    VoidCallback? onEmbeddedAddCompleted,
    bool embeddedDetail = false,
    this.homeFabChromeTick,
    this.onStateChanged,
  }) : assert(initialMode == _AddMode.byUrl || initialMode == _AddMode.search),
       assert(!searchAddsMultipleApps || initialMode == _AddMode.search),
       assert(onBatchSearchSaved == null || searchAddsMultipleApps),
       assert(onEmbeddedAddCompleted == null || embeddedDetail),
       _initialMode = initialMode,
       _searchAddsMultipleApps = searchAddsMultipleApps,
       _onBatchSearchSaved = onBatchSearchSaved,
       _onEmbeddedAddCompleted = onEmbeddedAddCompleted,
       _embeddedDetail = embeddedDetail;

  final _AddMode _initialMode;
  final String? _initialUrl;
  final bool _searchAddsMultipleApps;
  final Future<void> Function()? _onBatchSearchSaved;
  final VoidCallback? _onEmbeddedAddCompleted;
  final bool _embeddedDetail;
  final ValueNotifier<int>? homeFabChromeTick;
  final VoidCallback? onStateChanged;

  @override
  State<AddAppPage> createState() => AddAppPageState();
}

class AddAppPageState extends State<AddAppPage> {
  // ─── Mode ──────────────────────────────────────────────────────────────
  late _AddMode _mode;

  bool get isSubFlowActive => _mode != _AddMode.launcher;

  void _notifyModeChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.homeFabChromeTick != null) {
        widget.homeFabChromeTick!.value = widget.homeFabChromeTick!.value + 1;
      }
      widget.onStateChanged?.call();
    });
  }

  // ─── URL mode state ────────────────────────────────────────────────────
  bool gettingAppInfo = false;
  String userInput = '';
  String? pickedSourceOverride;
  String? previousPickedSourceOverride;
  AppSource? pickedSource;
  Map<String, dynamic> additionalSettings = {};
  bool additionalSettingsValid = true;
  bool inferAppIdIfOptional = true;

  /// Values the options form built after the last source change starts with
  /// instead of its defaults: a kept On-demand choice, and a picked search
  /// profile's settings (see [changeUserInput]).
  Map<String, dynamic> _formCarriedSettings = {};

  /// Part of the options form's key, so picking a search result whose profile
  /// has settings of its own builds the form again, even for the same source.
  int _additionalOptsFormGeneration = 0;

  /// Whether the "App ID - Custom" box currently holds a value, debounced.
  ///
  /// Drives the disabled state of the inference switch: a custom id wins
  /// outright in [SourceProvider] (it returns before inference is even
  /// attempted), so leaving the switch live would suggest a choice the user does
  /// not have. Debounced rather than read straight from the form value so a
  /// half-typed id does not flip the switch's appearance on every keystroke.
  bool _customAppIdEntered = false;
  Timer? _customAppIdDebounce;
  static const Duration _customAppIdDebounceDelay = Duration(milliseconds: 400);
  List<String> pickedCategories = [];
  SourceProvider sourceProvider = SourceProvider();
  final GlobalKey _urlFieldKey = GlobalKey();
  late final TextEditingController _urlFieldController;
  late final FocusNode _urlFieldFocusNode;
  late final TextEditingController _notesController;
  late final FocusNode _notesFocusNode;
  _AddAppLauncherDestination _selectedLauncherDestination =
      _AddAppLauncherDestination.addByUrl;
  String? _launcherDetailUrl;
  final GlobalKey<AddAppPageState> _launcherUrlDetailKey = GlobalKey();
  final GlobalKey<AddAppPageState> _launcherSearchDetailKey = GlobalKey();
  final GlobalKey<AddAppPageState> _launcherBatchSearchDetailKey = GlobalKey();
  final GlobalKey<BulkAddWidgetState> _launcherBulkDetailKey = GlobalKey();

  bool get isBulkAdding =>
      (_launcherUrlDetailKey.currentState?.gettingAppInfo ?? false) ||
      (_launcherSearchDetailKey.currentState?.gettingAppInfo ?? false) ||
      (_launcherBatchSearchDetailKey.currentState?.gettingAppInfo ?? false) ||
      (_launcherBulkDetailKey.currentState?.isAdding ?? false);

  AddAppPageState? get _selectedLauncherFlowState =>
      switch (_selectedLauncherDestination) {
        _AddAppLauncherDestination.addByUrl =>
          _launcherUrlDetailKey.currentState,
        _AddAppLauncherDestination.searchSources =>
          _launcherSearchDetailKey.currentState,
        _AddAppLauncherDestination.batchSearch =>
          _launcherBatchSearchDetailKey.currentState,
        _ => null,
      };

  bool get hasInlineLauncherFlow =>
      widget._initialMode == _AddMode.launcher && _mode != _AddMode.launcher;

  void clearInputFocus() {
    unfocusTextInput();
  }

  bool get _hasUnsavedFlowInput {
    if (_mode == _AddMode.byUrl) {
      return userInput.trim().isNotEmpty;
    }
    return _mode == _AddMode.search && _searchResults.isNotEmpty;
  }

  Future<bool> confirmCancelBulkScanForNavigation() async {
    if (_mode == _AddMode.launcher) {
      final AddAppPageState? selectedFlowState = _selectedLauncherFlowState;
      if (selectedFlowState != null) {
        return selectedFlowState.confirmCancelBulkScanForNavigation();
      }
      if (_selectedLauncherDestination ==
          _AddAppLauncherDestination.bulkSearch) {
        final BulkAddWidgetState? bulkState =
            _launcherBulkDetailKey.currentState;
        if (bulkState != null) {
          return bulkState.confirmCancelScanForNavigation(context);
        }
      }
    }

    final bool isUrlDirty = _mode == _AddMode.byUrl && _hasUnsavedFlowInput;
    final bool isSearchDirty = _mode == _AddMode.search && _hasUnsavedFlowInput;

    if (isUrlDirty || isSearchDirty) {
      final String titleKey = isUrlDirty
          ? 'discardUnsavedChangesQuestion'
          : 'resetSearchQuestion';
      final String explanationKey = isUrlDirty
          ? 'discardUnsavedChangesUrlExplanation'
          : 'discardUnsavedChangesSearchExplanation';

      final bool? discard = await showAppDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          return AppAlertDialog(
            title: Text(tr(titleKey)),
            contentPadding: appDialogContentPadding,
            content: Text(tr(explanationKey)),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(tr('cancel')),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(dialogContext).colorScheme.error,
                ),
                child: Text(tr('continue')),
              ),
            ],
          );
        },
      );

      if (discard == true) {
        _resetAllInputStates();
        return true;
      }
      return false;
    }

    return true;
  }

  Future<void> _requestFlowPop() async {
    if (handleBack()) return;
    clearInputFocus();
    final bool hadUnsavedInput = _hasUnsavedFlowInput;
    final NavigatorState navigator = Navigator.of(context);
    if (!await confirmCancelBulkScanForNavigation()) return;
    if (!mounted || !navigator.mounted) return;
    if (widget._initialMode == _AddMode.launcher) {
      if (_mode != _AddMode.launcher) {
        _resetAllInputStates();
      }
      return;
    }
    if (hadUnsavedInput) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && navigator.mounted) navigator.pop();
      });
    } else {
      navigator.pop();
    }
  }

  /// Handles Search-result drill-in before the routed flow itself is closed.
  /// The launcher returns false so [HomePageState] can use normal tab back.
  bool handleBack() {
    if (_mode == _AddMode.launcher) {
      if (_selectedLauncherFlowState?.handleBack() ?? false) {
        return true;
      }
      if (_selectedLauncherDestination ==
              _AddAppLauncherDestination.bulkSearch &&
          (_launcherBulkDetailKey.currentState?.handleBack() ?? false)) {
        return true;
      }
    }
    if (_mode == _AddMode.byUrl && _byUrlOpenedFromSearchPick) {
      clearInputFocus();
      setState(() {
        _byUrlOpenedFromSearchPick = false;
        _mode = _AddMode.search;
      });
      // TV: back to the results, not left on Save, which is hidden now.
      if (context.read<SettingsProvider>().isTV) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _firstSearchResultFocusNode.requestFocus();
        });
      }
      _notifyModeChanged();
      return true;
    }
    return false;
  }

  // ─── Search mode state ─────────────────────────────────────────────────
  bool searching = false;
  String searchQuery = '';
  // Cache past inline-search results for the lifetime of this app process,
  // including when the Add page is disposed and reopened. It remains bounded
  // so it cannot grow indefinitely. The key includes the selected sources, and
  // searches that prompt for per-source options are never cached because their
  // results depend on that dialog input (see runInlineSearch).
  static final Map<String, Map<String, SearchResultDisplayEntry>> _searchCache =
      {};
  static const int _searchCacheMaxEntries = 50;

  @visibleForTesting
  static void clearSearchCacheForTesting() {
    _searchCache.clear();
  }

  // Search profile IDs the user has selected (null = not yet initialised). A
  // source with one profile has its name as the ID (D20).
  Set<String>? _searchSelectedStores;
  // Interleaved search results: key=[_searchResultKey], value=[SearchResultDisplayEntry]
  Map<String, SearchResultDisplayEntry> _searchResults = {};
  final Set<String> _searchSelectedResultUrls = {};
  bool _searchHasSearched = false;
  bool _searchSortByStars = false;
  String _searchResultFilter = '';
  bool _byUrlOpenedFromSearchPick = false;
  late final TextEditingController _searchSomeSourcesController;
  late final TextEditingController _searchResultFilterController;
  late final FocusNode _searchSomeSourcesFocusNode;
  final FocusNode _firstSearchResultFocusNode = FocusNode();
  final FocusNode _saveFabFocusNode = FocusNode();
  late final FocusNode _searchResultFilterFocusNode;
  final GlobalKey _searchResultFilterKey = GlobalKey();

  void linkFn(String input) {
    try {
      if (input.isEmpty) {
        throw UnsupportedURLError();
      }
      sourceProvider.getSource(input);
      bool modeChanged = false;
      if (_mode == _AddMode.launcher) {
        setState(() {
          _mode = _AddMode.byUrl;
        });
        modeChanged = true;
      }
      if (_mode != _AddMode.byUrl || _byUrlOpenedFromSearchPick) {
        setState(() {
          _mode = _AddMode.byUrl;
          _byUrlOpenedFromSearchPick = false;
        });
        modeChanged = true;
      }
      if (modeChanged) {
        _notifyModeChanged();
      }
      changeUserInput(input, true, false, updateUrlInput: true);
    } catch (e) {
      showError(e);
    }
  }

  @override
  void initState() {
    super.initState();
    _mode = widget._initialMode;
    _urlFieldController = TextEditingController();
    _urlFieldFocusNode = FocusNode();
    _notesController = TextEditingController();
    _notesFocusNode = FocusNode();
    _searchSomeSourcesController = TextEditingController();
    _searchResultFilterController = TextEditingController();
    _searchSomeSourcesFocusNode = FocusNode();
    _searchResultFilterFocusNode = FocusNode();
    if (widget._initialUrl != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) linkFn(widget._initialUrl!);
      });
    }
  }

  @override
  void dispose() {
    _customAppIdDebounce?.cancel();
    _urlFieldController.dispose();
    _urlFieldFocusNode.dispose();
    _notesController.dispose();
    _notesFocusNode.dispose();
    _searchSomeSourcesController.dispose();
    _searchResultFilterController.dispose();
    _searchSomeSourcesFocusNode.dispose();
    _firstSearchResultFocusNode.dispose();
    _saveFabFocusNode.dispose();
    _searchResultFilterFocusNode.dispose();
    super.dispose();
  }

  /// Flips [_customAppIdEntered] once the user has paused typing.
  ///
  /// Cancels a pending flip when the value returns to its current meaning, so
  /// typing and then clearing the box again settles without a visible bounce.
  void _scheduleCustomAppIdCheck(dynamic rawAppId) {
    final bool entered = rawAppId is String && rawAppId.trim().isNotEmpty;
    if (entered == _customAppIdEntered) {
      _customAppIdDebounce?.cancel();
      return;
    }
    _customAppIdDebounce?.cancel();
    _customAppIdDebounce = Timer(_customAppIdDebounceDelay, () {
      if (!mounted || entered == _customAppIdEntered) return;
      setState(() {
        _customAppIdEntered = entered;
      });
    });
  }

  /// Lazily initialise the store selection for the active search workflow.
  Set<String> _getSearchSelectedStores() {
    _searchSelectedStores ??= {};
    return _searchSelectedStores!;
  }

  /// The ways the stores can be searched, one chip each, in chip order: global
  /// stores first, then by store name, each store's profiles in its own order
  /// (D20: Galaxy Store has Global and China). Retired sources aren't offered
  /// (D19).
  List<_SearchProfileOption> _searchProfileOptions() {
    final List<AppSource> searchableSources =
        sourceProvider.sourceTemplates
            .where((AppSource source) => source.canSearch && !source.retired)
            .toList()
          ..sort((AppSource a, AppSource b) {
            if (a.regionalStore != b.regionalStore) {
              return a.regionalStore ? 1 : -1;
            }
            return a.name.compareTo(b.name);
          });
    return [
      for (final AppSource source in searchableSources)
        for (final SourceSearchProfile profile in source.searchProfiles)
          _SearchProfileOption(
            source,
            profile,
            storeHasProfiles: source.searchProfiles.length > 1,
          ),
    ];
  }

  /// Adds [urls] that a search profile with settings of its own found (D20,
  /// e.g. Galaxy Store China's device and CSC), as [AppsProvider.addAppsByURL]
  /// adds the others: that takes no settings, so each app is fetched with
  /// them here, then saved the same way. Errors are `[url or ID, message]`.
  Future<List<List<String>>> _addSearchResultsWithSettings(
    AppsProvider appsProvider,
    List<String> urls,
    AppSource source,
    Map<String, dynamic> settings,
    bool includePrereleases,
  ) async {
    final Set<String> trackedUrls = appsProvider.apps.values
        .map((AppInMemory listing) => listing.app.url)
        .toSet();
    final List<List<String>> errors = [];
    for (
      int start = 0;
      start < urls.length;
      start += kDefaultFetchConcurrency
    ) {
      final List<String> batch = urls.sublist(
        start,
        (start + kDefaultFetchConcurrency).clamp(0, urls.length),
      );
      final List<Object> results = await Future.wait(
        batch.map((String url) async {
          try {
            if (trackedUrls.contains(url)) {
              throw ObtainiumError(tr('appAlreadyAdded'));
            }
            return await sourceProvider.getAppByURLNaive(
              url,
              sourceOverride: source,
              includePrereleases: includePrereleases,
              settings: settings,
            );
          } catch (error) {
            return error;
          }
        }),
      );
      for (int index = 0; index < batch.length; index++) {
        final Object result = results[index];
        if (result is! App) {
          errors.add([batch[index], result.toString()]);
          continue;
        }
        final AppInMemory? existingListing = sameStoreListingIn(
          appsProvider.apps,
          result,
        );
        if (existingListing != null) {
          errors.add([
            result.id,
            '${tr('appAlreadyAdded')}: ${existingListing.name}',
          ]);
          continue;
        }
        await appsProvider.saveApps([
          appsProvider.withAllocatedListingId(result),
        ], onlyIfExists: false);
      }
    }
    return errors;
  }

  bool _isUrlInputValid(String value) {
    if (value.trim().isEmpty) {
      return false;
    }
    try {
      sourceProvider
          .getSource(value, overrideSource: pickedSourceOverride)
          .standardizeUrl(value);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// [appSettings]: a search profile's own app settings (D20, e.g. Galaxy
  /// Store China's device and CSC). Picking such a result always starts the
  /// options over from the source's defaults plus these, even when the source
  /// is the one already picked.
  void changeUserInput(
    String input,
    bool valid,
    bool isBuilding, {
    bool updateUrlInput = false,
    String? overrideSource,
    Map<String, dynamic>? appSettings,
  }) {
    userInput = input;
    if (!isBuilding) {
      setState(() {
        if (overrideSource != null) {
          pickedSourceOverride = overrideSource;
        }
        final bool overrideChanged =
            pickedSourceOverride != previousPickedSourceOverride;
        previousPickedSourceOverride = pickedSourceOverride;
        if (updateUrlInput) {
          final bool preserveUrlFocus = _urlFieldFocusNode.hasFocus;
          _urlFieldController.value = TextEditingValue(
            text: input,
            selection: TextSelection.collapsed(offset: input.length),
          );
          if (preserveUrlFocus) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              _urlFieldController.selection = TextSelection.collapsed(
                offset: _urlFieldController.text.length,
              );
              _urlFieldFocusNode.requestFocus();
            });
          }
        }
        final prevHost = pickedSource?.hosts.isNotEmpty == true
            ? pickedSource?.hosts[0]
            : null;
        final source = valid
            ? sourceProvider.getSource(
                userInput,
                overrideSource: pickedSourceOverride,
              )
            : null;
        if (pickedSource.runtimeType != source.runtimeType ||
            overrideChanged ||
            (prevHost != null && prevHost != source?.hosts[0]) ||
            (appSettings != null && source != null)) {
          pickedSource = source;
          pickedSource?.runOnAddAppInputChange(userInput);
          final dynamic preservedOnDemandOnly =
              additionalSettings['onDemandOnly'];
          additionalSettings = source != null
              ? getDefaultValuesFromFormItems(
                  source.combinedAppSpecificSettingFormItems,
                )
              : {};
          // Carried into the new form too (buildAdditionalSettingsItems):
          // the form reports its values when it's built (DET-14), and would
          // otherwise put the defaults back.
          _formCarriedSettings = {
            if (preservedOnDemandOnly == true) 'onDemandOnly': true,
            if (source != null) ...?appSettings,
          };
          additionalSettings.addAll(_formCarriedSettings);
          // Always a new form: the settings were just reset, and only a
          // rebuilt form shows them and reports what it shows (DET-14). Same
          // runtime type with a new override or host kept the old form, which
          // then showed values an untouched add didn't save (#3346).
          _additionalOptsFormGeneration++;
          additionalSettingsValid = source != null
              ? !sourceProvider.ifRequiredAppSpecificSettingsExist(source)
              : true;
          inferAppIdIfOptional = true;
        }
      });
    }
  }

  void _resetUrlModeInput() {
    userInput = '';
    pickedSourceOverride = null;
    previousPickedSourceOverride = null;
    pickedSource = null;
    additionalSettings = {};
    additionalSettingsValid = true;
    inferAppIdIfOptional = true;
    _formCarriedSettings = {};
    pickedCategories = [];
    _urlFieldController.clear();
    _notesController.clear();
  }

  void _resetAllInputStates() {
    final bool modeChanged = _mode != widget._initialMode;
    setState(() {
      _resetUrlModeInput();
      searching = false;
      searchQuery = '';
      _searchResults = {};
      _searchSelectedResultUrls.clear();
      _searchHasSearched = false;
      _searchSortByStars = false;
      _searchResultFilter = '';
      _byUrlOpenedFromSearchPick = false;
      _searchSomeSourcesController.clear();
      _searchResultFilterController.clear();
      _mode = widget._initialMode;
    });
    if (modeChanged) {
      _notifyModeChanged();
    }
  }

  void _scrollEmbeddedSearchResultsToFilter() {
    if (_searchResults.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // TV: on to the results, or focus stays on the search field while they
      // scroll into its place.
      if (context.read<SettingsProvider>().isTV) {
        _firstSearchResultFocusNode.requestFocus();
      }
      if (!widget._embeddedDetail) return;
      final BuildContext? filterContext = _searchResultFilterKey.currentContext;
      if (filterContext == null) return;
      Scrollable.ensureVisible(
        filterContext,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOutCubicEmphasized,
        alignment: 0,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      );
    });
  }

  void _showSupportedSourcesDialog(BuildContext context) {
    showAppDialog<void>(
      context: context,
      builder: (context) {
        return GeneratedFormModal(
          singleNullReturnButton: tr('ok'),
          title: tr('supportedSources'),
          items: const [],
          additionalWidgets: [
            ...sourceProvider.sourceTemplates
                // A retired source only keeps its apps loading (D19).
                .where((source) => source.name != 'RockMods' && !source.retired)
                .map(
                  (source) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: InkWell(
                      onTap: source.hosts.isNotEmpty
                          ? () {
                              launchUrlString(
                                'https://${source.hosts[0]}',
                                mode: LaunchMode.externalApplication,
                              );
                            }
                          : null,
                      child: Text(
                        '${source.name}${source.enforceTrackOnly ? ' ${tr('trackOnlyInBrackets')}' : ''}${source.canSearch ? ' ${tr('searchableInBrackets')}' : ''}',
                        style: TextStyle(
                          decoration: source.hosts.isNotEmpty
                              ? TextDecoration.underline
                              : TextDecoration.none,
                        ),
                      ),
                    ),
                  ),
                ),
            const SizedBox(height: 16),
            Text(
              '${tr('note')}:',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(tr('selfHostedNote', args: [tr('overrideSource')])),
          ],
        );
      },
    );
  }

  Widget _buildAppSourceUrlField({
    required BuildContext context,
    required bool submitDisabled,
    required VoidCallback onSubmit,
    bool matchLauncherButton = false,
    bool selected = false,
    ValueChanged<String>? onValidLauncherInput,
    VoidCallback? onTap,
  }) {
    final bool showSupportedSourcesButton = userInput.trim().isEmpty;
    final bool isTV = context.read<SettingsProvider>().isTV;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextStyle? launcherTextStyle = matchLauncherButton
        ? Theme.of(context).textTheme.labelLarge
              ?.copyWith(color: colorScheme.onSecondaryContainer)
        : null;
    final Widget supportedSourcesButton = TweenAnimationBuilder<double>(
      tween: Tween<double>(end: showSupportedSourcesButton ? 1 : 0),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOutCubicEmphasized,
      builder: (context, animationValue, child) {
        return ClipRect(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            widthFactor: animationValue,
            child: SizedBox(
              width: 56,
              height: 48,
              child: Opacity(
                opacity: animationValue,
                child: ExcludeFocus(
                  excluding: !showSupportedSourcesButton,
                  child: IgnorePointer(
                    ignoring: !showSupportedSourcesButton,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: IconButton(
        tooltip: tr('supportedSources'),
        padding: EdgeInsets.zero,
        icon: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: matchLauncherButton
                ? colorScheme.surfaceContainerHighest
                : Colors.transparent,
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.info_outline_rounded,
            size: 20,
            color: matchLauncherButton ? colorScheme.onSurfaceVariant : null,
          ),
        ),
        onPressed: () => _showSupportedSourcesDialog(context),
      ),
    );
    final InputDecoration decoration =
        appPageOutlinedInputDecoration(
          context,
          labelText: tr('appSourceURL'),
          borderRadius: SettingsProvider.collapsedHeaderHeight / 2,
        ).copyWith(
          fillColor: matchLauncherButton
              ? selected
                    ? colorScheme.secondaryContainer
                    : m3eCollapsedGroupHeaderFill(colorScheme)
              : null,
          labelStyle: launcherTextStyle,
          floatingLabelStyle: matchLauncherButton
              ? Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(color: colorScheme.onSecondaryContainer)
              : null,
          contentPadding: matchLauncherButton
              ? const EdgeInsetsDirectional.fromSTEB(50, 16, 14, 16)
              : null,
          prefixIconConstraints: matchLauncherButton
              ? const BoxConstraints.tightFor(width: 50, height: 48)
              : null,
          prefixIcon: matchLauncherButton
              ? Padding(
                  padding: const EdgeInsetsDirectional.only(start: 14, end: 6),
                  child: Center(
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: colorScheme.primary.withValues(alpha: 0.16),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.link_rounded,
                        color: colorScheme.onSecondaryContainer,
                        size: 17,
                      ),
                    ),
                  ),
                )
              : null,
          constraints: matchLauncherButton
              ? const BoxConstraints.tightFor(
                  height: SettingsProvider.collapsedHeaderHeight,
                )
              : null,
          suffixIconConstraints: const BoxConstraints(
            minWidth: 0,
            minHeight: 0,
          ),
          // TV: beside the field instead (below), where the remote can reach
          // it (D23).
          suffixIcon: isTV ? null : supportedSourcesButton,
        );

    final Widget textField = TextField(
      key: _urlFieldKey,
      controller: _urlFieldController,
      focusNode: _urlFieldFocusNode,
      style: launcherTextStyle,
      textAlignVertical: TextAlignVertical.center,
      onTap: onTap,
      onTapOutside: (_) {
        _urlFieldFocusNode.unfocus();
      },
      onChanged: (String text) {
        final bool valid = _isUrlInputValid(text);
        changeUserInput(text, valid, false);
        if (_mode == _AddMode.launcher && valid) {
          if (onValidLauncherInput != null) {
            onValidLauncherInput(text);
          } else {
            linkFn(text);
          }
        }
      },
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.go,
      onSubmitted: (_) {
        _urlFieldFocusNode.unfocus();
        if (!submitDisabled) {
          hapticSelection();
          onSubmit();
        }
      },
      decoration: decoration,
    );

    if (isTV) {
      // D23: the field doesn't trap the remote, and the supported-sources
      // button sits beside it (a suffix inside it would be unreachable).
      return SizedBox(
        height: SettingsProvider.collapsedHeaderHeight,
        child: Row(
          children: [
            Expanded(
              child: TvTextFieldFocus(
                textFocusNode: _urlFieldFocusNode,
                // The pill radius of the field's decoration above (U2).
                borderRadius: SettingsProvider.collapsedHeaderHeight / 2,
                child: textField,
              ),
            ),
            supportedSourcesButton,
          ],
        ),
      );
    }
    return SizedBox(
      height: SettingsProvider.collapsedHeaderHeight,
      child: textField,
    );
  }

  Widget _buildLauncher(BuildContext context) {
    context.select<SettingsProvider, int>(
      (SettingsProvider settings) => Object.hash(
        settings.useGradientBackground,
        settings.progressiveBlurEnabled,
      ),
    );
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final HomePageState? homeState = context
        .findAncestorStateOfType<HomePageState>();
    // Not conditional on progressiveBlurEnabled: that setting only decides
    // whether the navigation pill is drawn with a BackdropFilter, not where it
    // sits, and the system navigation bar is there either way. Gating on it left
    // the last row of content under both whenever the blur was off.
    final double bottomChromeClearance = MediaQuery.viewPaddingOf(context)
        .bottom;

    final bool useTwoPaneLayout =
        MediaQuery.sizeOf(context).width >= kLargeScreenWidthBreakpoint &&
        !settingsProvider.alwaysUsePhoneLayout;
    final double embeddedBottomActionPadding =
        (bottomChromeClearance > _fabMinimumSafeBottomPadding
            ? bottomChromeClearance
            : _fabMinimumSafeBottomPadding) +
        _appVaultFabBottomGap;

    Future<void> switchToAppsPage() async {
      if (homeState != null) {
        await homeState.switchToPage(0);
      }
    }

    void resetLauncherAfterSuccessfulAdd() {
      if (!mounted) return;
      clearInputFocus();
      setState(() {
        _selectedLauncherDestination = _AddAppLauncherDestination.addByUrl;
        _launcherDetailUrl = null;
        _resetUrlModeInput();
      });
    }

    Future<void> resetLauncherAndSwitchToAppsPage() async {
      resetLauncherAfterSuccessfulAdd();
      await switchToAppsPage();
    }

    void openPage(WidgetBuilder builder) {
      clearInputFocus();
      hapticSelection();
      unawaited(
        Navigator.of(context).push(MaterialPageRoute(builder: builder)),
      );
    }

    Future<void> selectLauncherDestination(
      _AddAppLauncherDestination destination,
    ) async {
      if (_selectedLauncherDestination == destination) return;
      if (!await confirmCancelBulkScanForNavigation()) return;
      if (!mounted) return;
      clearInputFocus();
      hapticSelection();
      setState(() {
        _selectedLauncherDestination = destination;
      });
    }

    Widget launcherButton({
      required IconData icon,
      required String label,
      required VoidCallback? onPressed,
      IconData trailingIcon = Icons.chevron_right_rounded,
      double trailingIconSize = 20,
      bool selected = false,
    }) {
      return SizedBox(
        height: SettingsProvider.collapsedHeaderHeight,
        child: FilledButton.tonal(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: selected
                ? colorScheme.secondaryContainer
                : m3eCollapsedGroupHeaderFill(colorScheme),
            foregroundColor: colorScheme.onSecondaryContainer,
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 12, 0),
            shape: const StadiumBorder(),
          ),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: colorScheme.primary.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  color: colorScheme.onSecondaryContainer,
                  size: 17,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(label)),
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  trailingIcon,
                  color: colorScheme.onSurfaceVariant,
                  size: trailingIconSize,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final List<Widget> actions = [
      if (useTwoPaneLayout)
        launcherButton(
          icon: Icons.link_rounded,
          label: tr('appSourceURL'),
          selected:
              _selectedLauncherDestination ==
              _AddAppLauncherDestination.addByUrl,
          onPressed: () => unawaited(
            selectLauncherDestination(_AddAppLauncherDestination.addByUrl),
          ),
        )
      else
        _buildAppSourceUrlField(
          context: context,
          submitDisabled: !_isUrlInputValid(userInput),
          onSubmit: () => linkFn(userInput),
          matchLauncherButton: true,
        ),
      // Stable mapping: multi-source search uses manage-search; the
      // single-source batch workflow uses the plain search glyph.
      launcherButton(
        icon: Icons.manage_search_rounded,
        label: tr('searchSourcesAddApp'),
        selected:
            useTwoPaneLayout &&
            _selectedLauncherDestination ==
                _AddAppLauncherDestination.searchSources,
        onPressed: () {
          if (useTwoPaneLayout) {
            unawaited(
              selectLauncherDestination(
                _AddAppLauncherDestination.searchSources,
              ),
            );
          } else {
            openPage(
              (_) => const AddAppPage._flow(initialMode: _AddMode.search),
            );
          }
        },
      ),
      launcherButton(
        icon: Icons.search_rounded,
        label: tr('searchSourceAddApps'),
        selected:
            useTwoPaneLayout &&
            _selectedLauncherDestination ==
                _AddAppLauncherDestination.batchSearch,
        onPressed: () {
          if (useTwoPaneLayout) {
            unawaited(
              selectLauncherDestination(_AddAppLauncherDestination.batchSearch),
            );
          } else {
            openPage(
              (_) => AddAppPage._flow(
                initialMode: _AddMode.search,
                searchAddsMultipleApps: true,
                onBatchSearchSaved: switchToAppsPage,
              ),
            );
          }
        },
      ),
      launcherButton(
        icon: Icons.phone_android_rounded,
        label: tr('bulkSearchDeviceApps'),
        selected:
            useTwoPaneLayout &&
            _selectedLauncherDestination ==
                _AddAppLauncherDestination.bulkSearch,
        onPressed: () {
          if (useTwoPaneLayout) {
            unawaited(
              selectLauncherDestination(_AddAppLauncherDestination.bulkSearch),
            );
          } else {
            openPage((_) => const BulkAddAppsPage());
          }
        },
      ),
      launcherButton(
        icon: Icons.playlist_add_rounded,
        label: tr('importFromURLList'),
        selected:
            useTwoPaneLayout &&
            _selectedLauncherDestination ==
                _AddAppLauncherDestination.importUrlList,
        onPressed: () {
          if (useTwoPaneLayout) {
            unawaited(
              selectLauncherDestination(
                _AddAppLauncherDestination.importUrlList,
              ),
            );
          } else {
            openPage((_) => const ImportFromUrlListPage());
          }
        },
      ),
      launcherButton(
        icon: Icons.star_rounded,
        label: tr('importGitHubStarredRepositories'),
        selected:
            useTwoPaneLayout &&
            _selectedLauncherDestination ==
                _AddAppLauncherDestination.githubStars,
        onPressed: () {
          if (useTwoPaneLayout) {
            unawaited(
              selectLauncherDestination(_AddAppLauncherDestination.githubStars),
            );
          } else {
            clearInputFocus();
            hapticSelection();
            unawaited(
              showImportGitHubStarsSheet(
                context,
                onImportCompleted: switchToAppsPage,
              ),
            );
          }
        },
      ),
      launcherButton(
        icon: Icons.apps_rounded,
        label: tr('crowdsourcedConfigsShort'),
        trailingIcon: Icons.open_in_new_rounded,
        trailingIconSize: 18,
        onPressed: () {
          clearInputFocus();
          hapticSelection();
          unawaited(
            launchUrlString(
              'https://apps.obtainium.imranr.dev/',
              mode: LaunchMode.externalApplication,
            ),
          );
        },
      ),
    ];

    Widget actionColumn(List<Widget> paneActions) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: SettingsProvider.collapsedHeaderGap,
        children: paneActions,
      );
    }

    if (useTwoPaneLayout) {
      final Widget selectedDetail = switch (_selectedLauncherDestination) {
        _AddAppLauncherDestination.addByUrl => AddAppPage._flow(
          key: _launcherUrlDetailKey,
          initialMode: _AddMode.byUrl,
          initialUrl: _launcherDetailUrl,
          onEmbeddedAddCompleted: resetLauncherAfterSuccessfulAdd,
          embeddedDetail: true,
          homeFabChromeTick: widget.homeFabChromeTick,
          onStateChanged: widget.onStateChanged,
        ),
        _AddAppLauncherDestination.searchSources => AddAppPage._flow(
          key: _launcherSearchDetailKey,
          initialMode: _AddMode.search,
          onEmbeddedAddCompleted: resetLauncherAfterSuccessfulAdd,
          embeddedDetail: true,
          homeFabChromeTick: widget.homeFabChromeTick,
          onStateChanged: widget.onStateChanged,
        ),
        _AddAppLauncherDestination.batchSearch => AddAppPage._flow(
          key: _launcherBatchSearchDetailKey,
          initialMode: _AddMode.search,
          searchAddsMultipleApps: true,
          onBatchSearchSaved: resetLauncherAndSwitchToAppsPage,
          embeddedDetail: true,
          homeFabChromeTick: widget.homeFabChromeTick,
          onStateChanged: widget.onStateChanged,
        ),
        _AddAppLauncherDestination.bulkSearch => BulkAddWidget(
          key: _launcherBulkDetailKey,
          standalone: false,
          isLargeScreen: true,
          bottomActionBottomPadding: embeddedBottomActionPadding,
          onComplete: () => unawaited(resetLauncherAndSwitchToAppsPage()),
        ),
        _AddAppLauncherDestination.importUrlList => ImportFromUrlListPage(
          embedded: true,
          onImportCompleted: resetLauncherAndSwitchToAppsPage,
        ),
        _AddAppLauncherDestination.githubStars => ImportGitHubStarsContent(
          embedded: true,
          onImportCompleted: resetLauncherAndSwitchToAppsPage,
        ),
      };
      return Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: colorScheme.surface,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: settingsProvider.useGradientBackground
                  ? DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: colorScheme.schemePageBackgroundGradient,
                      ),
                    )
                  : ColoredBox(color: colorScheme.surface),
            ),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Scaffold(
                    resizeToAvoidBottomInset: false,
                    backgroundColor: settingsProvider.useGradientBackground
                        ? Colors.transparent
                        : colorScheme.surface,
                    body: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (settingsProvider.useGradientBackground)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient:
                                  colorScheme.schemePageBackgroundGradient,
                            ),
                          ),
                        CustomScrollView(
                          key: const PageStorageKey<String>(
                            'add-app-launcher-master-scroll',
                          ),
                          slivers: [
                            CustomAppBar(
                              title: tr('addApp'),
                              matchGradientBackground:
                                  settingsProvider.useGradientBackground,
                              progressiveBlurOverlayColor: colorScheme.surface
                                  .withValues(alpha: 0.72),
                            ),
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                16,
                                8,
                                16,
                                112 + bottomChromeClearance,
                              ),
                              sliver: SliverToBoxAdapter(
                                child: actionColumn(actions),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: colorScheme.outlineVariant.withAlpha(50),
                ),
                Expanded(
                  flex: 4,
                  child: Scaffold(
                    resizeToAvoidBottomInset: false,
                    backgroundColor: settingsProvider.useGradientBackground
                        ? Colors.transparent
                        : colorScheme.surface,
                    body: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (settingsProvider.useGradientBackground)
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient:
                                    colorScheme.schemePageBackgroundGradient,
                              ),
                            ),
                          ),
                        KeyedSubtree(
                          key: ValueKey<_AddAppLauncherDestination>(
                            _selectedLauncherDestination,
                          ),
                          child: selectedDetail,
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

    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: colorScheme.surface,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (settingsProvider.useGradientBackground)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: colorScheme.schemePageBackgroundGradient,
              ),
            ),
          CustomScrollView(
            key: const PageStorageKey<String>('add-app-launcher-scroll'),
            slivers: [
              CustomAppBar(
                title: tr('addApp'),
                matchGradientBackground: settingsProvider.useGradientBackground,
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  112 + bottomChromeClearance,
                ),
                sliver: SliverToBoxAdapter(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: actionColumn(actions),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_mode == _AddMode.launcher) {
      return _buildLauncher(context);
    }
    final bool isInlineLauncherFlow = widget._initialMode == _AddMode.launcher;
    final AppsProvider appsProvider = context.read<AppsProvider>();
    // Narrow subscription to only the settings this page actually reads
    // in build. The previous broad watch rebuilt the (long, expensive)
    // add-app form on every settings notify, including ones unrelated to
    // this page (categories, sort, swipe actions, etc.).
    context.select<SettingsProvider, int>(
      (s) => Object.hash(
        s.hideTrackOnlyWarning,
        s.useGradientBackground,
        s.progressiveBlurEnabled,
        s.cardCornerScale,
        s.alwaysUsePhoneLayout,
        s.getSettingString(GitHub.githubCredsKey),
        s.getSettingString(GitHub.validatedPATFingerprintKey),
      ),
    );
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();
    final NotificationsProvider notificationsProvider = context
        .read<NotificationsProvider>();
    final bool useLargeScreenLayout =
        MediaQuery.sizeOf(context).width >= kLargeScreenWidthBreakpoint &&
        !settingsProvider.alwaysUsePhoneLayout;
    final HomePageState? homeState = context
        .findAncestorStateOfType<HomePageState>();

    final bool doingSomething = gettingAppInfo || searching;
    // The nested Scaffold inherits bottom padding from the home Scaffold when
    // the blurred bottom nav extends underneath it. Place this FAB from the
    // actual screen bottom chrome instead of letting the default endFloat
    // location stack its own 16 dp margin on top of that inherited padding.
    // viewPadding, not padding: padding collapses to zero as the keyboard's
    // viewInsets grow, which would drop the FAB onto the navigation bar mid
    // animation. See the note in _buildLauncher on why the blur setting has no
    // say in this.
    final double bottomChromeClearance = MediaQuery.viewPaddingOf(context)
        .bottom;
    final double appVaultFabBottomPadding =
        (bottomChromeClearance > _fabMinimumSafeBottomPadding
            ? bottomChromeClearance
            : _fabMinimumSafeBottomPadding) +
        _appVaultFabBottomGap;
    final bool urlHasInput =
        _mode == _AddMode.byUrl && userInput.trim().isNotEmpty;
    final bool batchSearchHasSelection =
        widget._searchAddsMultipleApps &&
        _mode == _AddMode.search &&
        _searchSelectedResultUrls.isNotEmpty;
    final bool showBottomActionFab = urlHasInput || batchSearchHasSelection;

    // ── Track-only / release-date confirmations (URL mode) ─────────────

    Future<bool> getTrackOnlyConfirmationIfNeeded(
      bool userPickedTrackOnly, {
      bool ignoreHideSetting = false,
    }) async {
      final useTrackOnly =
          userPickedTrackOnly || pickedSource!.enforceTrackOnly;
      if (useTrackOnly &&
          (!settingsProvider.hideTrackOnlyWarning || ignoreHideSetting)) {
        final NavigatorState? navigator = globalNavigatorKey.currentState;
        if (navigator == null || !navigator.mounted) return false;
        final values = await showAppDialog(
          context: navigator.context,
          builder: (BuildContext ctx) {
            return GeneratedFormModal(
              initValid: true,
              title: tr(
                'xIsTrackOnly',
                args: [
                  pickedSource!.enforceTrackOnly ? tr('source') : tr('app'),
                ],
              ),
              items: [
                [GeneratedFormSwitch('hide', label: tr('dontShowAgain'))],
              ],
              message:
                  '${pickedSource!.enforceTrackOnly ? tr('appsFromSourceAreTrackOnly') : tr('youPickedTrackOnly')}\n\n${tr('trackOnlyAppDescription')}',
            );
          },
        );
        if (values != null) {
          settingsProvider.hideTrackOnlyWarning = values['hide'] == true;
        }
        return useTrackOnly && values != null;
      } else {
        return true;
      }
    }

    Future<bool> getReleaseDateAsVersionConfirmationIfNeeded(
      bool userPickedTrackOnly,
    ) async {
      // No confirmation needed unless the version comes from the release date;
      // return true (proceed) without touching the navigator in the common case.
      if (getVersionStringSource(additionalSettings) !=
          versionStringSourceReleaseDate) {
        return true;
      }
      final NavigatorState? navigator = globalNavigatorKey.currentState;
      if (navigator == null || !navigator.mounted) return false;
      return await showAppDialog(
            context: navigator.context,
            builder: (BuildContext ctx) {
              return GeneratedFormModal(
                title: tr('releaseDateAsVersion'),
                items: const [],
                message: tr('releaseDateAsVersionExplanation'),
              );
            },
          ) !=
          null;
    }

    Future<_PackageIdDetectionResult?> showDownloadApkToIdentifyAppDialog(
      App app,
    ) async {
      final NavigatorState? navigator = globalNavigatorKey.currentState;
      if (navigator == null || !navigator.mounted) return null;
      return showAppDialog<_PackageIdDetectionResult>(
        context: navigator.context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) {
          return _DownloadApkToIdentifyAppDialog(
            app: app,
            appsProvider: appsProvider,
            notificationsProvider: notificationsProvider,
          );
        },
      );
    }

    // ── Add app (URL mode) ─────────────────────────────────────────────

    Future<void> addApp({bool resetUserInputAfter = false}) async {
      bool appWasAdded = false;
      clearInputFocus();
      setState(() {
        gettingAppInfo = true;
      });
      try {
        if (userInput.trim().toLowerCase().startsWith('http://')) {
          bool proceed = false;
          await showAppDialog(
            context: context,
            barrierDismissible: false,
            builder: (BuildContext dialogContext) {
              return AppAlertDialog(
                title: Text(tr('insecureConnection')),
                contentPadding: appDialogContentPadding,
                content: Text(tr('cleartextWarningExplanation')),
                actions: [
                  TextButton(
                    onPressed: () {
                      Navigator.of(dialogContext).pop();
                    },
                    child: Text(tr('cancel')),
                  ),
                  // Tonal (medium emphasis), not a full FilledButton: this
                  // proceeds over an insecure http:// connection, so it gets a
                  // clear hierarchy without strongly pushing the risky action.
                  FilledButton.tonal(
                    onPressed: () {
                      proceed = true;
                      Navigator.of(dialogContext).pop();
                    },
                    child: Text(tr('continue')),
                  ),
                ],
              );
            },
          );
          if (!proceed) {
            throw ObtainiumError(tr('cancelled'));
          }
        }
        final userPickedTrackOnly = additionalSettings['trackOnly'] == true;
        App? app;
        if ((await getTrackOnlyConfirmationIfNeeded(userPickedTrackOnly)) &&
            (await getReleaseDateAsVersionConfirmationIfNeeded(
              userPickedTrackOnly,
            ))) {
          if (pickedSource is GitHub) {
            if (!(pickedSource as GitHub).canVerifyAttestations(
              additionalSettings,
              settingsProvider,
            )) {
              additionalSettings[GitHub.buildVerificationModeKey] =
                  GitHub.buildVerificationOff;
            }
            additionalSettings[GitHub.enforceAttestationsKey] = false;
          }
          final trackOnly =
              pickedSource!.enforceTrackOnly || userPickedTrackOnly;
          bool addedWithoutCheck = false;
          try {
            app = await sourceProvider.getApp(
              pickedSource!,
              userInput.trim(),
              additionalSettings,
              trackOnlyOverride: trackOnly,
              sourceIsOverriden: pickedSourceOverride != null,
              inferAppIdIfOptional: inferAppIdIfOptional,
            );
          } catch (e) {
            // "Add anyway" (upstream #3345, D10), opt-in: only for a failure
            // nobody expected (no connection, a source bug). An answer from
            // the source, such as no matching release or a release too new
            // for the minimum age, is shown as it is.
            final bool unexpected =
                (e is! ObtainiumError || e.unexpected) &&
                e is! MinUpdateAgeError;
            if (!unexpected ||
                !settingsProvider.allowAddingAppsWithoutCheck ||
                !context.mounted) {
              rethrow;
            }
            final bool addAnyway = await showConfirmDialog(
              context,
              title: tr('addWithoutCheckQuestion'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('addWithoutCheckExplanation')),
                    const SizedBox(height: 8),
                    Text('$e'),
                  ],
                ),
              ),
              confirmText: tr('addAnyway'),
              cancelText: tr('cancel'),
            );
            if (!addAnyway || !context.mounted) {
              throw ObtainiumError(tr('cancelled'));
            }
            app = sourceProvider.buildPlaceholderApp(
              pickedSource!,
              userInput.trim(),
              additionalSettings,
              trackOnlyOverride: trackOnly,
              sourceIsOverriden: pickedSourceOverride != null,
            );
            addedWithoutCheck = true;
          }
          // Only download the APK here if you need to for the package ID. Not
          // for an app added without a check: it has no APK yet, and its first
          // install finds the package.
          if (!addedWithoutCheck &&
              isTempId(app) &&
              app.additionalSettings['trackOnly'] != true) {
            final detectionResult = await showDownloadApkToIdentifyAppDialog(
              app,
            );
            if (detectionResult == null) {
              throw ObtainiumError(tr('cancelled'));
            }
            if (detectionResult.isTrackOnly) {
              app.additionalSettings['trackOnly'] = true;
            } else if (detectionResult.error != null) {
              if (detectionResult.error is CancellationException) {
                throw ObtainiumError(tr('cancelled'));
              }
              throw detectionResult.error!;
            } else if (detectionResult.downloadedArtifact != null) {
              if (detectionResult.preferredApkIndex != null) {
                app = app.copyWith(
                  preferredApkIndex: detectionResult.preferredApkIndex!,
                );
              }
              final downloadedArtifact = detectionResult.downloadedArtifact!;
              DownloadedApk? downloadedFile;
              DownloadedDir? downloadedDir;
              if (downloadedArtifact is DownloadedApk) {
                downloadedFile = downloadedArtifact;
              } else {
                downloadedDir = downloadedArtifact as DownloadedDir;
              }
              app = app.copyWith(
                id: downloadedFile?.appId ?? downloadedDir!.appId,
              );
            }
          }
          final AppInMemory? sameStoreListing = sameStoreListingIn(
            appsProvider.apps,
            app,
          );
          if (sameStoreListing != null) {
            throw appAlreadyAddedError(sameStoreListing);
          }
          final String notesText = _notesController.text.trim();
          final Map<String, dynamic> finalAdditionalSettings =
              Map<String, dynamic>.from(app.additionalSettings);
          if (notesText.isEmpty) {
            finalAdditionalSettings.remove('about');
          } else {
            finalAdditionalSettings['about'] = notesText;
          }
          app = await appsProvider.addNewListing(
            app.copyWith(
              categories: pickedCategories,
              additionalSettings: finalAdditionalSettings,
            ),
          );
          appWasAdded = true;
        }
        if (app != null) {
          if (!mounted) return;
          if (useLargeScreenLayout && homeState != null && homeState.mounted) {
            final VoidCallback? onEmbeddedAddCompleted =
                widget._onEmbeddedAddCompleted;
            _resetUrlModeInput();
            onEmbeddedAddCompleted?.call();
            unawaited(homeState.switchToAppsTabAndOpenApp(app.listingKey));
          } else {
            final NavigatorState? navigator = globalNavigatorKey.currentState;
            if (navigator != null && navigator.mounted) {
              unawaited(
                navigator.push(
                  heroFriendlyAppPageRoute(
                    (_) => AppPage(appId: app!.listingKey),
                  ),
                ),
              );
            }
          }
        }
      } catch (e) {
        showError(e);
      } finally {
        if (mounted) {
          final bool returnedToLauncher =
              appWasAdded &&
              widget._initialMode == _AddMode.launcher &&
              _mode != _AddMode.launcher;
          setState(() {
            gettingAppInfo = false;
            if (appWasAdded || resetUserInputAfter) {
              _resetUrlModeInput();
            }
            if (returnedToLauncher) {
              _mode = _AddMode.launcher;
            }
          });
          if (returnedToLauncher) {
            _notifyModeChanged();
          }
        }
      }
    }

    bool urlAddDisabled() =>
        doingSomething ||
        pickedSource == null ||
        (pickedSource!.combinedAppSpecificSettingFormItems.isNotEmpty &&
            !additionalSettingsValid);

    VoidCallback? urlAddAction() {
      if (urlAddDisabled()) return null;
      return () {
        hapticSelection();
        addApp();
      };
    }

    List<List<GeneratedFormItem>> buildAdditionalSettingsItems() {
      final List<List<GeneratedFormItem>> combined =
          pickedSource!.combinedAppSpecificSettingFormItems;
      // Per-app source config (tokens, request prefix) belongs at the end of
      // the Advanced card. Rows after a section header join that header's
      // card, and the Update health card now comes last (D8), so they go in
      // before its header rather than at the very end.
      final int updateHealthCardStart = combined.indexWhere(
        (row) => row.any((item) => item.key == updateHealthSectionKey),
      );
      final int sourceConfigAt = updateHealthCardStart >= 0
          ? updateHealthCardStart
          : combined.length;
      final List<List<GeneratedFormItem>> items = cloneFormItems([
        ...combined.sublist(0, sourceConfigAt),
        ...(pickedSourceOverride != null || pickedSource is Forgejo
            ? pickedSource!.sourceConfigSettingFormItems.map((e) => [e])
            : []),
        ...combined.sublist(sourceConfigAt),
      ]);
      // Pre-check the per-app "Include prereleases" switch for newly-added apps
      // when the global default is on. Only affects defaults at add-time; saved
      // values for existing apps still take precedence in GeneratedForm.
      if (settingsProvider.includePrereleasesByDefault) {
        for (final GeneratedFormItem item in items.expand((row) => row)) {
          if (item is GeneratedFormSwitch && item.key == 'includePrereleases') {
            item.value = true;
          }
        }
      }
      // Shown, so the form's first report (below) keeps them; see
      // [_formCarriedSettings]. A dropdown keeps its default unless the value
      // is one of its options.
      for (final GeneratedFormItem item in items.expand((row) => row)) {
        if (item is GeneratedFormTextField &&
            item.invertToggleKey != null &&
            _formCarriedSettings.containsKey(item.invertToggleKey!)) {
          item.invertToggleValue = item.ensureInvertValue(
            _formCarriedSettings[item.invertToggleKey!],
          );
        }
        if (!_formCarriedSettings.containsKey(item.key)) continue;
        final dynamic carried = _formCarriedSettings[item.key];
        if (item is GeneratedFormDropdown &&
            item.opts?.any((option) => option.key == carried.toString()) !=
                true) {
          continue;
        }
        item.value = carried;
      }
      // Mirrors AdditionalOptionsPage: the per-app VirusTotal switch stays visible
      // but inert when scanning isn't usable (global toggle off or no validated
      // key). Not clamped - see the comment there for why the chosen value must
      // survive global scanning being toggled off and back on.
      if (!virusTotalScanningAvailable(settingsProvider)) {
        for (final GeneratedFormItem item in items.expand((row) => row)) {
          if (item is GeneratedFormSwitch &&
              item.key == enableVirusTotalScanKey) {
            item.disabled = true;
          }
        }
      }
      if (pickedSource is GitHub) {
        final bool canVerifyGitHubBuild = (pickedSource as GitHub)
            .canVerifyAttestations(additionalSettings, settingsProvider);
        for (final GeneratedFormItem item in items.expand((row) => row)) {
          if (item is GeneratedFormDropdown &&
              item.key == GitHub.buildVerificationModeKey) {
            if (!canVerifyGitHubBuild) {
              item.disabledOptKeys = [
                GitHub.buildVerificationAudit,
                GitHub.buildVerificationEnforce,
              ];
              item.value = GitHub.buildVerificationOff;
            }
            final String? legacyMode =
                additionalSettings[GitHub.buildVerificationModeKey]?.toString();
            if (legacyMode == null &&
                additionalSettings[GitHub.enforceAttestationsKey] == true &&
                canVerifyGitHubBuild) {
              item.value = GitHub.buildVerificationEnforce;
            }
          }
        }
      }
      // App-id controls belong to the picked source, so they render in the same
      // card as its other options rather than in stacked cards of their own.
      // They live here, in an Add-app-local builder, and NOT in
      // AppSource.combinedAppSpecificSettingFormItems: AdditionalOptionsPage
      // renders that same getter to edit an existing app, where inference can
      // never run (SourceProvider._resolveAppId returns the known id at once),
      // so they would show up there as dead controls.
      final bool showInferToggle =
          pickedSource!.appIdInferIsOptional && !pickedSource!.enforceTrackOnly;
      final bool showAppIdField =
          pickedSource!.appIdInferIsOptional || pickedSource!.enforceTrackOnly;
      final List<List<GeneratedFormItem>> appIdRows = [
        // Omitted for sources that are always track-only. Their apps either
        // skip the lookup, so the switch would sit there doing nothing, or
        // always do it (APKMirror reads its store page, where 'from source
        // code' is wrong). The manual field below overrides either.
        if (showInferToggle)
          [
            GeneratedFormSwitch(
              'inferAppIdIfOptional',
              label: tr('tryInferAppIdFromCode'),
              value: inferAppIdIfOptional,
              // A custom id short-circuits SourceProvider._resolveAppId before
              // inference runs, so the switch cannot affect the outcome while
              // the box below has a value. Say so instead of leaving a live
              // control that does nothing.
              disabled: _customAppIdEntered,
              labelTooltip: _customAppIdEntered
                  ? tr('inferAppIdOverriddenByCustom')
                  : null,
            ),
          ],
        if (showAppIdField)
          [
            GeneratedFormTextField(
              'appId',
              label: '${tr('appId')} - ${tr('custom')}',
              required: false,
              additionalValidators: [
                (value) {
                  if (value == null || value.isEmpty) {
                    return null;
                  }
                  final isValid = RegExp(
                    r'^([A-Za-z]{1}[A-Za-z\d_]*\.)+[A-Za-z][A-Za-z\d_]*$',
                  ).hasMatch(value);
                  if (!isValid) {
                    return tr('invalidInput');
                  }
                  return null;
                },
              ],
            ),
          ],
      ];
      // The source's own options arrive first and headerless, so they join this
      // section; the first generic header (TRACKING BEHAVIOR) opens the next
      // card. Only add the header when something actually follows it, otherwise
      // a source with neither app-id controls nor its own options would title an
      // empty card. (The pruning in combinedAppSpecificSettingFormItems runs
      // before this injection, so it cannot cover this case.)
      final bool leadsWithSourceOwnedRows =
          items.isNotEmpty &&
          !(items.first.length == 1 &&
              items.first.first is GeneratedFormSectionHeader);
      if (appIdRows.isNotEmpty || leadsWithSourceOwnedRows) {
        items.insertAll(0, [
          [
            GeneratedFormSectionHeader(
              '__formSectionSource',
              label: tr(
                'additionalOptsFor',
                args: [pickedSource?.name ?? tr('source')],
              ),
            ),
          ],
          ...appIdRows,
        ]);
      }
      return attachRegexAssistToItems(
        items,
        rawLatestVersionFromSource: null,
        rawApkNamesFromSource: null,
        rawReleaseTitlesFromSource: null,
      );
    }

    Future<void> addSelectedSearchResults() async {
      final List<String> selectedKeys = _searchResults.keys
          .where(_searchSelectedResultUrls.contains)
          .toList();
      if (selectedKeys.isEmpty) return;
      final List<String> selectedUrls = selectedKeys
          .map(_searchResultUrl)
          .toList();
      // One chip at a time here, so one profile found them all.
      final String profileId = _searchResultProfileId(selectedKeys.first);
      final Map<String, dynamic> profileSettings =
          _searchProfileOptions()
              .where(
                (_SearchProfileOption option) => option.profile.id == profileId,
              )
              .firstOrNull
              ?.profile
              .appSettings ??
          const {};

      bool saveCompleted = false;
      final bool embeddedDetail = widget._embeddedDetail;
      final Future<void> Function()? onBatchSearchSaved =
          widget._onBatchSearchSaved;
      final NavigatorState navigator = Navigator.of(context);
      final ModalRoute<dynamic>? hostRoute = ModalRoute.of(context);
      setState(() {
        gettingAppInfo = true;
      });
      try {
        final String? sourceIdentifier =
            _searchResults[selectedKeys.first]?.sourceIdentifier;
        final AppSource? sourceOverride = sourceIdentifier == null
            ? null
            : sourceProvider.getSource(
                selectedUrls.first,
                overrideSource: sourceIdentifier,
              );
        final List<List<String>> errors =
            profileSettings.isEmpty || sourceOverride == null
            ? await appsProvider.addAppsByURL(
                selectedUrls,
                sourceOverride: sourceOverride,
              )
            : await _addSearchResultsWithSettings(
                appsProvider,
                selectedUrls,
                sourceOverride,
                profileSettings,
                settingsProvider.includePrereleasesByDefault,
              );
        if (!context.mounted) return;
        saveCompleted = true;
        setState(() {
          _searchSelectedResultUrls.clear();
        });
        if (errors.isEmpty) {
          showMessage(
            tr(
              'importedX',
              args: [plural('apps', selectedUrls.length).toLowerCase()],
            ),
          );
        } else {
          // Show the error dialog if a navigator is available, but don't abort
          // the function if it isn't — the save already completed, so the
          // post-save cleanup (pop + onBatchSearchSaved) must still run.
          final NavigatorState? navigator = globalNavigatorKey.currentState;
          if (navigator != null && navigator.mounted) {
            await showAppDialog<void>(
              context: navigator.context,
              builder: (BuildContext dialogContext) {
                return ImportErrorDialog(
                  urlsLength: selectedUrls.length,
                  errors: errors,
                );
              },
            );
          }
        }
      } catch (error) {
        showError(error);
      } finally {
        if (mounted) {
          setState(() {
            gettingAppInfo = false;
          });
        }
      }
      if (saveCompleted) {
        if (!embeddedDetail &&
            navigator.mounted &&
            hostRoute?.isCurrent == true) {
          navigator.pop();
        }
        if (onBatchSearchSaved != null) {
          await onBatchSearchSaved();
        }
      }
    }

    VoidCallback? batchSearchAddAction() {
      if (doingSomething || _searchSelectedResultUrls.isEmpty) return null;
      return () {
        hapticSelection();
        unawaited(addSelectedSearchResults());
      };
    }

    Widget buildBottomActionFab() {
      final bool addsSearchResults =
          widget._searchAddsMultipleApps && _mode == _AddMode.search;
      final VoidCallback? onPressed = addsSearchResults
          ? batchSearchAddAction()
          : urlAddAction();
      final bool isDisabled = onPressed == null && !gettingAppInfo;
      final ThemeData fabTheme = Theme.of(context);
      final ColorScheme fabScheme = fabTheme.colorScheme;
      final Color disabledSaveFabColor =
          Color.lerp(
            fabScheme.surfaceContainerHighest,
            fabScheme.onSurface,
            fabTheme.brightness == Brightness.dark ? 0.18 : 0.08,
          ) ??
          fabScheme.surfaceContainerHighest;
      return LiquidGlassFab(
        tintBaseColor: isDisabled ? disabledSaveFabColor : null,
        showShadow: !isDisabled,
        builder: (BuildContext context, bool liquidGlass) =>
            FloatingActionButton.extended(
              key: ValueKey<String>(
                addsSearchResults
                    ? 'add-search-results-save-fab'
                    : 'add-app-save-fab',
              ),
              heroTag: 'add-app-save-fab',
              focusNode: _saveFabFocusNode,
              onPressed: onPressed,
              backgroundColor: liquidGlass
                  ? Colors.transparent
                  : (isDisabled ? disabledSaveFabColor : null),
              foregroundColor: isDisabled
                  ? fabScheme.onSurface.withValues(alpha: 0.48)
                  : null,
              elevation: liquidGlass || isDisabled ? 0 : null,
              highlightElevation: liquidGlass || isDisabled ? 0 : null,
              hoverElevation: liquidGlass || isDisabled ? 0 : null,
              focusElevation: liquidGlass || isDisabled ? 0 : null,
              icon: gettingAppInfo
                  ? ExpressiveLoadingIndicator(
                      color: fabScheme.onPrimaryContainer,
                      constraints: const BoxConstraints.tightFor(
                        width: 24,
                        height: 24,
                      ),
                    )
                  : const Icon(Icons.save_rounded),
              label: Text(tr('save')),
            ),
      );
    }

    // ── URL mode widgets ───────────────────────────────────────────────

    // Bottom-right submit FAB for URL and batch-search flows.
    Widget buildBottomActionFabOverlay() {
      return Align(
        alignment: AlignmentDirectional.bottomEnd,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _fabHorizontalMargin,
            0,
            _fabHorizontalMargin,
            appVaultFabBottomPadding,
          ),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: showBottomActionFab ? 1 : 0),
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeInOutCubicEmphasized,
            builder: (context, animationValue, child) {
              return IgnorePointer(
                ignoring: !showBottomActionFab,
                child: ExcludeFocus(
                  excluding: !showBottomActionFab,
                  child: Opacity(opacity: animationValue, child: child),
                ),
              );
            },
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                return FadeTransition(opacity: animation, child: child);
              },
              child: buildBottomActionFab(),
            ),
          ),
        ),
      );
    }

    Widget getHTMLSourceOverrideDropdown() => Column(
      children: [
        Row(
          children: [
            Expanded(
              child: GeneratedForm(
                outlinedInputFields: true,
                items: [
                  [
                    GeneratedFormDropdown(
                      'overrideSource',
                      value: pickedSourceOverride ?? '',
                      [
                        MapEntry('', tr('none')),
                        ...sourceProvider.sourceTemplates
                            .where(
                              (s) =>
                                  // Not a retired source (D19), unless it's
                                  // the one the URL already picked.
                                  (s.allowOverride && !s.retired) ||
                                  (pickedSource != null &&
                                      pickedSource.runtimeType ==
                                          s.runtimeType),
                            )
                            .map(
                              (s) => MapEntry(s.runtimeType.toString(), s.name),
                            ),
                      ],
                      label: tr('overrideSource'),
                    ),
                  ],
                ],
                onValueChanges: (values, valid, isBuilding) {
                  void fn() {
                    pickedSourceOverride =
                        (values['overrideSource'] == null ||
                            values['overrideSource'] == '')
                        ? null
                        : values['overrideSource'];
                  }

                  if (!isBuilding) {
                    setState(() {
                      fn();
                    });
                  } else {
                    fn();
                  }
                  changeUserInput(userInput, valid, isBuilding);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
      ],
    );

    Widget getAdditionalOptsCol() {
      final Widget notesField = TextField(
        controller: _notesController,
        focusNode: _notesFocusNode,
        scrollPadding: const EdgeInsets.only(bottom: 160),
        decoration: appPageOutlinedInputDecoration(
          context,
          labelText: null,
          hintText: tr('notes'),
          isDense: true,
        ),
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        minLines: 3,
        maxLines: 8,
        textCapitalization: TextCapitalization.sentences,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GeneratedForm(
            key: Key(
              '${pickedSource.runtimeType.toString()}-${pickedSource?.hostChanged.toString()}-${pickedSource?.hostIdenticalDespiteAnyChange.toString()}-$_additionalOptsFormGeneration',
            ),
            outlinedInputFields: true,
            prominentSectionHeaders: true,
            wrapFormSectionsInCards: true,
            useGlassSectionCards: true,
            items: buildAdditionalSettingsItems(),
            onValueChanges: (values, valid, isBuilding) {
              // 'inferAppIdIfOptional' is an add-time-only choice passed
              // straight to SourceProvider.getApp, not a per-app setting —
              // take it out before the rest becomes additionalSettings so it
              // is never written to the app's stored JSON. A copy: the form
              // hands over its own map.
              final Map<String, dynamic> settings = Map<String, dynamic>.from(
                values,
              );
              final bool hasInferChoice = settings.containsKey(
                'inferAppIdIfOptional',
              );
              final dynamic inferChoice = settings.remove(
                'inferAppIdIfOptional',
              );
              if (isBuilding) {
                // The form's values as first shown, kept without a rebuild:
                // what it shows on its own (the global "include pre-releases"
                // default, say) is what an untouched add saves (upstream
                // #3377/#3346, 3291e9b4).
                additionalSettings = settings;
                additionalSettingsValid = valid;
                return;
              }
              setState(() {
                if (hasInferChoice) {
                  inferAppIdIfOptional = inferChoice == true;
                }
                _scheduleCustomAppIdCheck(settings['appId']);
                additionalSettings = settings;
                additionalSettingsValid = valid;
              });
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: AppPageSectionSurface(
              showStandardBorder: true,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 6),
                    child: appPageCardSectionHeaderLabel(
                      context,
                      tr('categories'),
                    ),
                  ),
                  CategoryEditorSelector(
                    alignment: WrapAlignment.start,
                    showLabelWhenNotEmpty: false,
                    onSelected: (categories) {
                      pickedCategories = categories;
                    },
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: AppPageSectionSurface(
              showStandardBorder: true,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 10),
                    child: appPageCardSectionHeaderLabel(context, tr('notes')),
                  ),
                  if (settingsProvider.isTV)
                    TvTextFieldFocus(
                      textFocusNode: _notesFocusNode,
                      borderRadius: 12,
                      child: notesField,
                    )
                  else
                    notesField,
                ],
              ),
            ),
          ),
        ],
      );
    }

    // ── Search mode widgets ────────────────────────────────────────────

    final Set<String> searchSelectedStores = _getSearchSelectedStores();
    final List<_SearchProfileOption> searchProfileOptions =
        _searchProfileOptions();
    final Map<String, _SearchProfileOption> searchProfileOptionsById = {
      for (final _SearchProfileOption option in searchProfileOptions)
        option.profile.id: option,
    };

    // ── Inline search runner ───────────────────────────────────────────

    Future<void> runInlineSearch({required AppsProvider appsProvider}) async {
      _searchSomeSourcesFocusNode.unfocus();
      unfocusTextInput();
      _searchResultFilterController.clear();

      final List<_SearchProfileOption> selectedOptions = searchProfileOptions
          .where(
            (_SearchProfileOption option) =>
                searchSelectedStores.contains(option.profile.id),
          )
          .toList();
      // Results from sources that prompt for per-search options depend on that
      // dialog input, so such searches must not be served from / written to the
      // cache (doing so would skip the prompt and reuse stale option values).
      final bool cacheable = !selectedOptions.any(
        (_SearchProfileOption option) =>
            option.source.includeAdditionalOptsInMainSearch,
      );
      // Key on the query *and* the selected sources, so changing the source
      // selection doesn't return the previous selection's results.
      final String cacheKey =
          '${searchQuery.trim().toLowerCase()} '
          '${(searchSelectedStores.toList()..sort()).join(',')}';

      if (cacheable && _searchCache.containsKey(cacheKey)) {
        setState(() {
          _searchResults = Map.of(_searchCache[cacheKey]!);
          _searchSelectedResultUrls.clear();
          _searchHasSearched = true;
          _byUrlOpenedFromSearchPick = false;
          _searchResultFilter = '';
          searching = false;
        });
        _scrollEmbeddedSearchResultsToFilter();
        return;
      }

      setState(() {
        searching = true;
        _byUrlOpenedFromSearchPick = false;
        _searchHasSearched = false;
        _searchResults = {};
        _searchSelectedResultUrls.clear();
        _searchResultFilter = '';
      });

      try {
        if (selectedOptions.isEmpty) {
          throw ObtainiumError(tr('noResults'));
        }
        // Fresh instances to search with, one per store: a store's profiles
        // share it.
        final Set<String> selectedSourceIds = {
          for (final _SearchProfileOption option in selectedOptions)
            option.source.sourceIdentifier,
        };
        final Map<String, AppSource> searchSources = {
          for (final AppSource source in sourceProvider.sources)
            if (selectedSourceIds.contains(source.sourceIdentifier))
              source.sourceIdentifier: source,
        };

        // A store that can't answer (credentials needed, the store down, a
        // changed page) must not lose the other stores' results, so its error
        // is kept and reported once they are shown.
        final Map<String, Object> failures = {};
        final List<
          MapEntry<_SearchProfileOption, Map<String, SearchResultDetails>>?
        >
        searchResultsByProfile = (await Future.wait(
          selectedOptions.map((_SearchProfileOption option) async {
            final AppSource sourceInstance =
                searchSources[option.source.sourceIdentifier]!;
            try {
              Map<String, dynamic>? querySettings = {};
              if (sourceInstance.includeAdditionalOptsInMainSearch) {
                querySettings = await showAppDialog<Map<String, dynamic>?>(
                  context: context,
                  builder: (BuildContext dialogContext) {
                    return GeneratedFormModal(
                      title: tr('searchX', args: [sourceInstance.name]),
                      items: [
                        ...sourceInstance.searchQuerySettingFormItems.map(
                          (GeneratedFormItem formItem) => [formItem],
                        ),
                        [
                          GeneratedFormTextField(
                            'url',
                            label: plural('url', 1).substring(2),
                            autoCompleteOptions:
                                searchPromptAutoCompleteOptions(
                                  trackedAppUrls: appsProvider.apps.values
                                      .where(
                                        (AppInMemory trackedApp) =>
                                            sourceProvider
                                                .getSource(
                                                  trackedApp.app.url,
                                                  overrideSource: trackedApp
                                                      .app
                                                      .overrideSource,
                                                )
                                                .runtimeType ==
                                            sourceInstance.runtimeType,
                                      )
                                      .map(
                                        (AppInMemory trackedApp) =>
                                            trackedApp.app.url,
                                      ),
                                ),
                            value: '',
                            required: true,
                          ),
                        ],
                      ],
                    );
                  },
                );
                if (querySettings == null) {
                  return null;
                }
              }
              return MapEntry(
                option,
                await sourceInstance.searchWithDetails(
                  searchQuery,
                  querySettings: {
                    ...option.profile.querySettings,
                    ...querySettings,
                  },
                ),
              );
            } catch (err) {
              // A dialog, as before: it says how to add the credentials.
              if (err is CredsNeededError) err.unexpected = true;
              failures[option.profile.name] = err;
              return null;
            }
          }),
        )).where((entry) => entry != null).toList();

        // Interleave results from multiple sources
        final Map<String, SearchResultDisplayEntry> interleavedResults = {};
        int sourceIndex = 0;
        bool allExhausted = false;
        while (!allExhausted) {
          allExhausted = true;
          for (final profileResult in searchResultsByProfile) {
            final _SearchProfileOption option = profileResult!.key;
            if (profileResult.value.length > sourceIndex) {
              allExhausted = false;
              final MapEntry<String, SearchResultDetails> singleResult =
                  profileResult.value.entries.elementAt(sourceIndex);
              interleavedResults[_searchResultKey(
                option.profile.id,
                singleResult.key,
              )] = SearchResultDisplayEntry(
                sourceIdentifier: option.source.sourceIdentifier,
                subtitleLines: singleResult.value.subtitleLines,
                starCount: singleResult.value.starCount,
              );
            }
          }
          sourceIndex++;
        }

        if (!context.mounted) return;
        setState(() {
          _searchResults = interleavedResults;
          // Not "no results" when no store could answer: the error says why.
          _searchHasSearched =
              searchResultsByProfile.isNotEmpty || failures.isEmpty;
          // Not cached when a store failed, so searching again asks it again.
          if (cacheable && failures.isEmpty) {
            // Evict the oldest entry once the cache is full (insertion order).
            if (_searchCache.length >= _searchCacheMaxEntries &&
                !_searchCache.containsKey(cacheKey)) {
              _searchCache.remove(_searchCache.keys.first);
            }
            _searchCache[cacheKey] = interleavedResults;
          }
        });
        _scrollEmbeddedSearchResultsToFilter();
        if (failures.isNotEmpty) {
          showError(
            selectedOptions.length == 1
                ? failures.values.single
                : ObtainiumError(
                    failures.entries
                        .map((failure) => '${failure.key}: ${failure.value}')
                        .join('\n'),
                    // A dialog when any of them would be one on its own.
                    unexpected: failures.values.any(
                      (Object error) =>
                          error is! ObtainiumError || error.unexpected,
                    ),
                  ),
          );
        }
      } catch (e) {
        showError(e);
      } finally {
        if (mounted) {
          setState(() {
            searching = false;
          });
        }
      }
    }

    // ── Search mode widgets ────────────────────────────────────────────

    Widget getSearchBarRow() {
      final ColorScheme colorScheme = Theme.of(context).colorScheme;
      final bool hasValidStoreSelection = widget._searchAddsMultipleApps
          ? searchSelectedStores.length == 1
          : searchSelectedStores.isNotEmpty;
      final bool searchDisabled =
          doingSomething ||
          searchQuery.trim().isEmpty ||
          !hasValidStoreSelection;
      final Widget trailingSearch = searching
          ? SizedBox(
              width: 48,
              height: 48,
              child: Center(
                child: ExpressiveLoadingIndicator(
                  color: colorScheme.primary,
                  constraints: const BoxConstraints.tightFor(
                    width: 22,
                    height: 22,
                  ),
                ),
              ),
            )
          : Material(
              color: searchDisabled
                  ? colorScheme.primary.withValues(alpha: 0.38)
                  : colorScheme.primary,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: searchDisabled
                    ? null
                    : () {
                        _searchSomeSourcesFocusNode.unfocus();
                        unfocusTextInput();
                        hapticSelection();
                        runInlineSearch(appsProvider: appsProvider);
                      },
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Icon(
                    Icons.search,
                    color: colorScheme.onPrimary,
                    size: 22,
                  ),
                ),
              ),
            );
      final bool isTV = context.read<SettingsProvider>().isTV;
      final Widget searchHelp = HelpHintIcon(
        richMessage: _tooltipMessageWithBoldMarkdown(
          tr(
            widget._searchAddsMultipleApps
                ? 'searchSourceAddAppsTooltip'
                : 'searchSourcesAddAppTooltip',
          ),
        ),
        icon: Icons.info_outline_rounded,
        padding: EdgeInsets.zero,
        showDuration: const Duration(seconds: 10),
      );
      final Widget searchField = TextField(
        focusNode: _searchSomeSourcesFocusNode,
        controller: _searchSomeSourcesController,
        onChanged: (String text) {
          setState(() {
            searchQuery = text.trim();
          });
        },
        textInputAction: TextInputAction.search,
        onSubmitted: (_) {
          if (!searchDisabled) {
            _searchSomeSourcesFocusNode.unfocus();
            hapticSelection();
            runInlineSearch(appsProvider: appsProvider);
          }
        },
        decoration: appPageOutlinedInputDecoration(
          context,
          labelText: null,
          hintText: tr('search'),
          isDense: true,
          borderRadius: _searchFieldRadius,
        ).copyWith(suffixIcon: isTV ? null : searchHelp),
      );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            // TV (D23): the field doesn't trap the remote, and its help
            // button sits beside it, where the remote can reach it.
            child: isTV
                ? TvTextFieldFocus(
                    textFocusNode: _searchSomeSourcesFocusNode,
                    borderRadius: _searchFieldRadius,
                    child: searchField,
                  )
                : searchField,
          ),
          if (isTV) searchHelp,
          const SizedBox(width: 10),
          trailingSearch,
        ],
      );
    }

    Widget getSearchStoreChips() {
      if (searchProfileOptions.isEmpty) return const SizedBox.shrink();

      return Wrap(
        spacing: 8,
        runSpacing: 4,
        children: searchProfileOptions.map((_SearchProfileOption option) {
          final AppSource source = option.source;
          final String profileId = option.profile.id;
          final selected = searchSelectedStores.contains(profileId);
          final Widget? avatar = source.hosts.isNotEmpty
              ? StoreSourceChipAvatar(host: source.hosts.first, size: 16)
              : null;
          final Widget label = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(option.profile.name),
              if (selected) ...[
                const SizedBox(width: 4),
                const Icon(Icons.check_rounded, size: 14),
              ],
            ],
          );
          void updateSelection(bool value) {
            setState(() {
              if (widget._searchAddsMultipleApps) {
                searchSelectedStores.clear();
                if (value) {
                  searchSelectedStores.add(profileId);
                }
                _searchResults = {};
                _searchSelectedResultUrls.clear();
                _searchHasSearched = false;
                _searchResultFilter = '';
                _searchResultFilterController.clear();
              } else {
                if (value) {
                  searchSelectedStores.add(profileId);
                } else {
                  searchSelectedStores.remove(profileId);
                }
              }
            });
          }

          if (widget._searchAddsMultipleApps) {
            return ChoiceChip(
              avatar: avatar,
              showCheckmark: false,
              label: label,
              selected: selected,
              onSelected: updateSelection,
            );
          }
          return FilterChip(
            avatar: avatar,
            showCheckmark: false,
            label: label,
            selected: selected,
            onSelected: updateSelection,
          );
        }).toList(),
      );
    }

    Widget getSearchResultsList() {
      if (!_searchHasSearched && _searchResults.isEmpty) {
        return const SizedBox.shrink();
      }
      if (_searchResults.isEmpty) {
        return Padding(
          padding: const EdgeInsets.only(top: 24),
          child: Center(child: Text(tr('noResults'))),
        );
      }
      final bool hasStarredResults = _searchResults.values.any(
        (SearchResultDisplayEntry item) => item.starCount != null,
      );
      final List<MapEntry<String, SearchResultDisplayEntry>> entries =
          filterAndSortSearchResults(
            _searchResults,
            filterQuery: _searchResultFilter,
            sortByStars: hasStarredResults && _searchSortByStars,
          );
      final ColorScheme searchResultColorScheme = Theme.of(context).colorScheme;
      final bool liquidGlass = watchLiquidGlassEnabled(context);

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(
              top: hasStarredResults ? 10 : 16,
              bottom: hasStarredResults ? 4 : 8,
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  tr('addAppSearchResultsTitle'),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: searchResultColorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (hasStarredResults)
                  FilterChip(
                    avatar: Icon(
                      Icons.star_rounded,
                      size: 16,
                      color: _searchSortByStars
                          ? searchResultColorScheme.onSecondaryContainer
                          : searchResultColorScheme.onSurfaceVariant,
                    ),
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            tr('sortByMostStars'),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_searchSortByStars) ...[
                          const SizedBox(width: 4),
                          const Icon(Icons.check_rounded, size: 14),
                        ],
                      ],
                    ),
                    selected: _searchSortByStars,
                    onSelected: (bool selected) {
                      setState(() {
                        _searchSortByStars = selected;
                      });
                    },
                  ),
              ],
            ),
          ),
          // TV (D23): the field doesn't trap the remote above the results.
          TvTextFieldFocus(
            textFocusNode: _searchResultFilterFocusNode,
            borderRadius: _searchFieldRadius,
            child: TextField(
              key: _searchResultFilterKey,
              focusNode: _searchResultFilterFocusNode,
              controller: _searchResultFilterController,
              onChanged: (value) => setState(() => _searchResultFilter = value),
              decoration:
                  appPageOutlinedInputDecoration(
                    context,
                    labelText: null,
                    hintText: tr('filter'),
                    isDense: true,
                    borderRadius: _searchFieldRadius,
                  ).copyWith(
                    prefixIcon: const Icon(Icons.filter_list_rounded, size: 20),
                    suffixIcon: _searchResultFilter.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              _searchResultFilterController.clear();
                              setState(() => _searchResultFilter = '');
                            },
                          )
                        : null,
                  ),
            ),
          ),
          if (entries.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 24),
              child: Center(child: Text(tr('noResults'))),
            ),
          const SizedBox(height: 8),
          ...entries.map((entry) {
            final String resultKey = entry.key;
            final String displayTitle = _searchResultUrl(resultKey);
            final SearchResultDisplayEntry resultItem = entry.value;
            final String sourceName = resultItem.sourceIdentifier;
            final List<String> subtitleLines = resultItem.subtitleLines;
            final int? starCount = resultItem.starCount;
            final _SearchProfileOption? profileOption =
                searchProfileOptionsById[_searchResultProfileId(resultKey)];
            // Which of the store's profiles found it, beside its address.
            final String displayAddress =
                profileOption != null && profileOption.storeHasProfiles
                ? '${profileOption.profile.name} · $displayTitle'
                : displayTitle;
            final bool selected = _searchSelectedResultUrls.contains(resultKey);

            // TV: a row is one focus stop, and SELECT picks the app. The
            // arrow or checkbox drawn over the row can't be reached.
            final bool isTV = settingsProvider.isTV;

            void updateResultSelection(bool value) {
              setState(() {
                if (value) {
                  _searchSelectedResultUrls.add(resultKey);
                } else {
                  _searchSelectedResultUrls.remove(resultKey);
                }
              });
            }

            void proceedWithSelection() {
              clearInputFocus();
              final Map<String, dynamic>? profileSettings =
                  profileOption?.profile.appSettings;
              changeUserInput(
                displayTitle,
                true,
                false,
                updateUrlInput: true,
                overrideSource: sourceName,
                appSettings: profileSettings == null || profileSettings.isEmpty
                    ? null
                    : profileSettings,
              );
              setState(() {
                _byUrlOpenedFromSearchPick = true;
                _mode = _AddMode.byUrl;
              });
              // TV: the picked row is gone; go on with Save, the next step.
              if (isTV) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _saveFabFocusNode.requestFocus();
                });
              }
            }

            void openExternalUrl() {
              if (displayTitle.isNotEmpty) {
                unawaited(
                  launchUrlString(
                    displayTitle,
                    mode: LaunchMode.externalApplication,
                  ),
                );
              }
            }

            final Widget resultContent = Stack(
              children: [
                ListTile(
                  selected: widget._searchAddsMultipleApps && selected,
                  leading: SizedBox(
                    width: 32,
                    child: starCount != null
                        ? Semantics(
                            label: plural(
                              'starCountSemanticLabel',
                              starCount,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _searchSourceIcon(sourceName),
                                const SizedBox(height: 2),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: ExcludeSemantics(
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.star_rounded,
                                          size: 11,
                                          color: searchResultColorScheme
                                              .onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 1),
                                        Text(
                                          formatCompactStarCount(starCount),
                                          maxLines: 1,
                                          softWrap: false,
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall
                                              ?.copyWith(
                                                fontSize: 10,
                                                height: 1.1,
                                                color: searchResultColorScheme
                                                    .onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : Center(child: _searchSourceIcon(sourceName)),
                  ),
                  title: subtitleLines.isNotEmpty
                      ? Text(
                          subtitleLines.join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        )
                      : Text(
                          displayAddress,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                  subtitle: subtitleLines.isNotEmpty
                      ? Text(
                          displayAddress,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        )
                      : null,
                  trailing: widget._searchAddsMultipleApps
                      ? const SizedBox.square(dimension: 28)
                      : const SizedBox.square(dimension: 16),
                  focusNode: entry.key == entries.first.key
                      ? _firstSearchResultFocusNode
                      : null,
                  onTap: !isTV
                      ? openExternalUrl
                      : widget._searchAddsMultipleApps
                      ? () => updateResultSelection(!selected)
                      : proceedWithSelection,
                ),
                Positioned(
                  top: 0,
                  right: 0,
                  bottom: 0,
                  width: widget._searchAddsMultipleApps ? 60 : 48,
                  child: ExcludeFocus(
                    excluding: isTV,
                    child: Material(
                      color: liquidGlass
                          ? Colors.transparent
                          : Color.alphaBlend(
                              searchResultColorScheme.primary.withValues(
                                alpha: 0.05,
                              ),
                              searchResultColorScheme.surfaceContainerLow,
                            ),
                      child: InkWell(
                        onTap: widget._searchAddsMultipleApps
                            ? () {
                                updateResultSelection(!selected);
                              }
                            : proceedWithSelection,
                        child: Center(
                          child: widget._searchAddsMultipleApps
                              ? SizedBox.square(
                                  dimension: 28,
                                  child: Checkbox(
                                    value: selected,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    visualDensity: const VisualDensity(
                                      horizontal: -4,
                                      vertical: -4,
                                    ),
                                    onChanged: (value) {
                                      updateResultSelection(value ?? false);
                                    },
                                  ),
                                )
                              : Icon(
                                  Icons.arrow_forward_ios_rounded,
                                  size: 16,
                                  color: searchResultColorScheme
                                      .onSurfaceVariant,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
            const EdgeInsets resultSpacing = EdgeInsets.only(bottom: 6);
            if (liquidGlass) {
              return Padding(
                padding: resultSpacing,
                child: AppPageSectionSurface(
                  backgroundColor: searchResultColorScheme.surfaceContainer,
                  clipContent: true,
                  glassReflection: true,
                  child: resultContent,
                ),
              );
            }
            return Card(
              margin: resultSpacing,
              clipBehavior: Clip.antiAlias,
              child: resultContent,
            );
          }),
        ],
      );
    }

    // ── Layout ─────────────────────────────────────────────────────────

    final ColorScheme addScheme = Theme.of(context).colorScheme;

    BoxDecoration buildAddAppGradientDecoration() {
      return BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, 0.38, 0.72, 1],
          colors: [
            addScheme.schemePageGradientTopColor,
            addScheme.schemePageGradientMidColor,
            addScheme.surface,
            addScheme.surface,
          ],
        ),
      );
    }

    Widget buildGradientBackground() {
      return Positioned.fill(
        child: DecoratedBox(decoration: buildAddAppGradientDecoration()),
      );
    }

    final Widget flowScrollView = CustomScrollView(
      scrollCacheExtent: const ScrollCacheExtent.pixels(1600),
      key: PageStorageKey<String>(
        'add-app-flow-${widget._initialMode.name}-'
        '${widget._searchAddsMultipleApps}-scroll',
      ),
      slivers: <Widget>[
        if (!widget._embeddedDetail)
          CustomAppBar(
            title: isInlineLauncherFlow
                ? tr('addApp')
                : _mode == _AddMode.byUrl
                ? tr('addAppUrl')
                : tr(
                    widget._searchAddsMultipleApps
                        ? 'searchSourceAddApps'
                        : 'searchSourcesAddApp',
                  ),
            searchWidget: isInlineLauncherFlow ? null : const SizedBox.shrink(),
            leading: IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () {
                unawaited(_requestFlowPop());
              },
            ),
            matchGradientBackground: settingsProvider.useGradientBackground,
          ),
        SliverSafeArea(
          top: widget._embeddedDetail,
          bottom: false,
          sliver: SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isInlineLauncherFlow ? 16 : 12,
                8,
                isInlineLauncherFlow ? 16 : 12,
                16,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isInlineLauncherFlow ? 720 : 840,
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    layoutBuilder: (currentChild, previousChildren) {
                      return Stack(
                        alignment: Alignment.topCenter,
                        children: <Widget>[...previousChildren, ?currentChild],
                      );
                    },
                    child: KeyedSubtree(
                      key: ValueKey(_mode),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_mode == _AddMode.byUrl) ...[
                            const SizedBox(height: 8),
                            _buildAppSourceUrlField(
                              context: context,
                              submitDisabled: urlAddDisabled(),
                              matchLauncherButton: isInlineLauncherFlow,
                              onSubmit: () {
                                unawaited(addApp());
                              },
                            ),
                            const SizedBox(height: 16),
                            if (pickedSource != null)
                              getHTMLSourceOverrideDropdown(),
                            if (pickedSource != null)
                              FutureBuilder(
                                builder: (ctx, val) {
                                  return val.data != null &&
                                          val.data!.isNotEmpty
                                      ? Text(
                                          val.data!,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                        )
                                      : const SizedBox();
                                },
                                future: pickedSource?.getSourceNote(),
                              ),
                            if (pickedSource != null) getAdditionalOptsCol(),
                          ],
                          if (_mode == _AddMode.search) ...[
                            const SizedBox(height: 8),
                            getSearchBarRow(),
                            const SizedBox(height: 12),
                            Text(
                              widget._searchAddsMultipleApps
                                  ? tr(
                                      'selectX',
                                      args: [tr('source').toLowerCase()],
                                    )
                                  : tr('storesToSearch'),
                              style: Theme.of(context).textTheme.labelMedium
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                            const SizedBox(height: 6),
                            getSearchStoreChips(),
                            getSearchResultsList(),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        // Reserved unconditionally, and sized for the save FAB as well as
        // the navigation bar: the FAB is an overlay in the Stack below, so
        // nothing else keeps the last card out from under it. Reserved
        // even in the modes that show no FAB, so switching modes or
        // starting to type doesn't shift the content that is already on
        // screen.
        SliverToBoxAdapter(
          child: SizedBox(
            height: appVaultFabBottomPadding + _bottomActionFabHeight,
          ),
        ),
      ],
    );

    final Widget flowScaffold = Scaffold(
      // Don't let the keyboard resize the body (see the apps-list Scaffold): the
      // per-frame resize repaint forces the app bar's progressive-blur
      // BackdropFilter to re-rasterize every frame and stutters the keyboard
      // slide. Fields still get out from under the keyboard — the scroll view
      // alone takes the inset, in the Builder below.
      resizeToAvoidBottomInset: false,
      backgroundColor:
          widget._embeddedDetail && settingsProvider.useGradientBackground
          ? Colors.transparent
          : addScheme.surface,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (settingsProvider.useGradientBackground) buildGradientBackground(),
          // The Scaffold deliberately doesn't resize for the keyboard (see
          // above), but the *scroll viewport* has to, otherwise a field tapped
          // further down the form never scrolls into view: EditableText asks its
          // enclosing viewport to reveal the caret, and a viewport that still
          // extends behind the keyboard reports the field as already visible, so
          // nothing moves. Padding only the scroll view keeps the app bar's
          // blurred rect and the FAB overlay out of the per-frame layout, which
          // is what the Scaffold-level opt-out was protecting.
          //
          // Scoped to a Builder so the MediaQuery.viewInsets dependency lands
          // here rather than on this page's own build, which would rebuild the
          // whole (long, expensive) add-app form on every keyboard animation
          // frame. flowScrollView is the same widget instance each time, so only
          // the viewport relayouts.
          Builder(
            builder: (BuildContext context) => Padding(
              // TV: the form also ends above the Save button. Scrolling to a
              // focused control stops at the edge, which would be under it.
              padding: EdgeInsets.only(
                bottom:
                    MediaQuery.viewInsetsOf(context).bottom +
                    (settingsProvider.isTV && showBottomActionFab
                        ? appVaultFabBottomPadding + _bottomActionFabHeight
                        : 0),
              ),
              child: flowScrollView,
            ),
          ),
          buildBottomActionFabOverlay(),
        ],
      ),
    );

    if (widget._embeddedDetail) {
      return flowScaffold;
    }

    return PopScope(
      canPop:
          widget._initialMode != _AddMode.launcher &&
          !_byUrlOpenedFromSearchPick &&
          !_hasUnsavedFlowInput,
      onPopInvokedWithResult: (bool didPop, dynamic result) {
        if (!didPop) unawaited(_requestFlowPop());
      },
      child: flowScaffold,
    );
  }

  /// Small icon to indicate which source a search result came from.
  Widget _searchSourceIcon(String sourceName) {
    final String? assetPath = storeSourceAssetPathForClassName(sourceName);
    if (assetPath == null) return const Icon(Icons.store_rounded, size: 20);
    return StoreSourceIconImage(assetPath: assetPath, size: 20);
  }
}

class _DownloadApkToIdentifyAppDialog extends StatefulWidget {
  final App app;
  final AppsProvider appsProvider;
  final NotificationsProvider notificationsProvider;

  const _DownloadApkToIdentifyAppDialog({
    required this.app,
    required this.appsProvider,
    required this.notificationsProvider,
  });

  @override
  State<_DownloadApkToIdentifyAppDialog> createState() =>
      _DownloadApkToIdentifyAppDialogState();
}

class _DownloadApkToIdentifyAppDialogState
    extends State<_DownloadApkToIdentifyAppDialog> {
  bool _isDownloading = false;
  bool _isCancelling = false;
  double? _downloadProgress;
  int? _downloadReceivedBytes;
  int? _downloadTotalBytes;
  late App _currentApp;

  @override
  void initState() {
    super.initState();
    _currentApp = widget.app;
  }

  Future<void> _startDownload() async {
    if (_isDownloading) return;
    // Flip this synchronously before the first await below, so a second tap
    // on "Download" while `confirmAppFileUrl` is still pending (e.g. a single
    // APK URL, which shows no intermediate picker) is rejected by the guard
    // above instead of racing a second concurrent downloadApp() call.
    setState(() {
      _isDownloading = true;
    });
    try {
      final apkUrl = await widget.appsProvider.confirmAppFileUrl(
        _currentApp,
        false,
        allowUserInteraction: true,
      );
      if (apkUrl == null) {
        if (mounted) {
          setState(() {
            _isDownloading = false;
            _isCancelling = false;
          });
        }
        return;
      }
      if (!mounted) return;
      final selectedApkIndex = _currentApp.apkUrls
          .map((e) => e.value)
          .toList()
          .indexOf(apkUrl.value);
      if (selectedApkIndex >= 0) {
        _currentApp = _currentApp.copyWith(preferredApkIndex: selectedApkIndex);
      }

      final downloadedArtifact = await widget.appsProvider.downloadApp(
        _currentApp,
        allowUserInteraction: true,
        notificationsProvider: widget.notificationsProvider,
        onProgress: (progress, received, total) {
          if (mounted) {
            setState(() {
              _downloadProgress = progress;
              _downloadReceivedBytes = received;
              _downloadTotalBytes = total;
            });
          }
        },
      );
      if (mounted) {
        Navigator.of(context).pop(
          _PackageIdDetectionResult.downloaded(
            downloadedArtifact,
            preferredApkIndex: _currentApp.preferredApkIndex,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context).pop(_PackageIdDetectionResult.error(e));
      }
    }
  }

  void _cancel() {
    if (_isDownloading) {
      setState(() {
        _isCancelling = true;
      });
      widget.appsProvider.cancelDownload(_currentApp.id);
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final String? downloadSizeText = formatDownloadSize(
      _downloadReceivedBytes,
      _downloadTotalBytes,
    );

    return PopScope(
      canPop: !_isDownloading,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _isDownloading) {
          _cancel();
        }
      },
      child: AppAlertDialog(
        title: Text(tr('downloadAPKToIdentifyAppQuestion')),
        contentPadding: appDialogContentPadding,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr('downloadAPKToIdentifyAppExplanation')),
            if (_isDownloading) ...[
              const SizedBox(height: 16),
              LinearRipplingWavyProgressIndicator(
                value: _downloadProgress != null
                    ? (_downloadProgress! / 100).clamp(0.0, 1.0)
                    : null,
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _downloadProgress != null
                        ? '${_downloadProgress!.toInt()}%'
                        : tr('pleaseWait'),
                    style: theme.textTheme.bodySmall,
                  ),
                  if (downloadSizeText != null)
                    Text(downloadSizeText, style: theme.textTheme.bodySmall),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _isCancelling ? null : _cancel,
            child: Text(tr('cancel')),
          ),
          if (!_isDownloading) ...[
            TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .pop(const _PackageIdDetectionResult.trackOnly()),
              child: Text(tr('trackOnly')),
            ),
            FilledButton(
              onPressed: _startDownload,
              child: Text(tr('downloadX', args: [tr('app')])),
            ),
          ],
        ],
      ),
    );
  }
}
