import 'dart:async';
import 'dart:typed_data';

import 'package:easy_localization/easy_localization.dart' show tr;
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/app_details_container.dart';
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/empty_state_illustration.dart';
import 'package:obtainium/components/history_calendar.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show AppAlertDialog, showAppDialog;
import 'package:obtainium/components/ui_widgets.dart' show AppIcon, AppPageFab;
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/date_time_format.dart';
import 'package:obtainium/layout_breakpoints.dart';
import 'package:obtainium/pages/app.dart';
import 'package:obtainium/pages/apps.dart' show showHistoricalChangeLogDialog;
import 'package:obtainium/pages/page_route_slide_up.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:obtainium/theme/m3e_expressive_list.dart';
import 'package:provider/provider.dart';

/// Groups [entries] (assumed newest-first) by local calendar day.
List<({DateTime day, List<UpdateHistoryEntry> entries})>
groupUpdateHistoryByDate(List<UpdateHistoryEntry> entries) {
  final List<({DateTime day, List<UpdateHistoryEntry> entries})> groups = [];
  DateTime? currentDay;
  List<UpdateHistoryEntry>? currentList;
  for (final UpdateHistoryEntry entry in entries) {
    final DateTime local = entry.installedAt.toLocal();
    final DateTime day = DateTime(local.year, local.month, local.day);
    if (currentDay == null || day != currentDay) {
      currentDay = day;
      currentList = <UpdateHistoryEntry>[entry];
      groups.add((day: day, entries: currentList));
    } else {
      currentList!.add(entry);
    }
  }
  return groups;
}

/// Formats a calendar-day section header ("Today", "Yesterday", or a
/// descriptive month/day date such as "December 23" / "December 23, 2025").
String formatUpdateHistoryDayHeader(
  DateTime day, {
  DateTime? now,
  Locale? locale,
}) {
  final DateTime localNow = (now ?? DateTime.now()).toLocal();
  final DateTime today = DateTime(localNow.year, localNow.month, localNow.day);
  final DateTime yesterday = DateTime(today.year, today.month, today.day - 1);
  if (day == today) return tr('updateHistoryToday');
  if (day == yesterday) return tr('updateHistoryYesterday');
  String? localeName;
  if (locale != null) {
    try {
      final String languageTag = locale.toLanguageTag();
      if (DateFormat.localeExists(languageTag)) {
        localeName = languageTag;
      } else if (DateFormat.localeExists(locale.languageCode)) {
        localeName = locale.languageCode;
      }
    } catch (_) {
      // intl date symbols may not be initialized in standalone tests; fall back
      // to DateFormat's built-in default locale.
    }
  }
  return day.year == localNow.year
      ? DateFormat.MMMMd(localeName).format(day)
      : DateFormat.yMMMMd(localeName).format(day);
}

class UpdateHistoryPage extends StatefulWidget {
  const UpdateHistoryPage({
    super.key,
    this.filterListingKey,
    this.filterPackageId,
    this.filterAppName,
    this.appPageTheme,
  });

  final String? filterListingKey;
  final String? filterPackageId;
  final String? filterAppName;
  final ThemeData? appPageTheme;

  @override
  State<UpdateHistoryPage> createState() => _UpdateHistoryPageState();
}

typedef _DayGroup = ({DateTime day, List<UpdateHistoryEntry> entries});

class _UpdateHistoryPageState extends State<UpdateHistoryPage>
    with WidgetsBindingObserver {
  bool _clearing = false;
  final ScrollController _scroll = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  bool _searchExpanded = false;
  bool _keyboardVisibleDuringSearch = false;
  String _searchQuery = '';
  UpdateHistoryTrigger? _triggerFilter;
  UpdateHistoryEventType? _eventTypeFilter;
  String? _activeListingKeyFilter;
  String? _activePackageIdFilter;
  String? _activeAppNameFilter;

  bool _dateFilterVisible = false;
  DateTimeRange? _range;
  final _calendarKey = GlobalKey<HistoryCalendarState>();
  int _loadedGeneration = -1;
  List<_DayGroup> _groups = const [];
  Map<DateTime, int> _counts = const {};
  bool _loading = true;
  int _lastSeenRevision = -1;
  int _loadGeneration = 0;

  bool get _hasAppFilter =>
      (_activeListingKeyFilter != null &&
          _activeListingKeyFilter!.isNotEmpty) ||
      (_activePackageIdFilter != null && _activePackageIdFilter!.isNotEmpty);

  bool get _hasActiveFilters =>
      _searchQuery.trim().isNotEmpty ||
      _triggerFilter != null ||
      _eventTypeFilter != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _searchFocusNode.addListener(_onSearchFocusChanged);
    _activeListingKeyFilter = widget.filterListingKey;
    _activePackageIdFilter = widget.filterPackageId;
    _activeAppNameFilter = widget.filterAppName;
  }

  void _onSearchFocusChanged() {
    if (_searchFocusNode.hasFocus) {
      if ((View.maybeOf(context)?.viewInsets.bottom ?? 0) > 0) {
        _keyboardVisibleDuringSearch = true;
      }
    } else if (_searchQuery.trim().isEmpty && _searchExpanded) {
      _clearSearch();
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || !_searchExpanded) return;
    final double bottomInset = View.maybeOf(context)?.viewInsets.bottom ?? 0;
    if (bottomInset > 0) {
      _keyboardVisibleDuringSearch = true;
    } else if (_keyboardVisibleDuringSearch) {
      _keyboardVisibleDuringSearch = false;
      // Drop focus when the soft keyboard closes so the field doesn't hold
      // stale focus, while keeping non-empty search results visible.
      if (_searchFocusNode.hasFocus) {
        _searchFocusNode.unfocus();
      }
      if (_searchExpanded && _searchQuery.trim().isEmpty) {
        _clearSearch();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final int revision = context.watch<UpdateHistoryProvider>().revision;
    if (!_clearing && revision != _lastSeenRevision) {
      _lastSeenRevision = revision;
      unawaited(_loadEntries());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchFocusNode.removeListener(_onSearchFocusChanged);
    _scroll.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _loadEntries({
    bool afterClear = false,
    bool resetDates = false,
  }) async {
    if (_clearing && !afterClear) return;
    final int generation = ++_loadGeneration;
    final UpdateHistoryProvider provider = context
        .read<UpdateHistoryProvider>();
    final revision = provider.revision;
    final List<UpdateHistoryEntry> rows = await provider.getEntries(
      query: _searchQuery,
      listingKey: _activeListingKeyFilter,
      packageId: _activePackageIdFilter,
      trigger: _triggerFilter,
      eventType: _eventTypeFilter,
    );
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _groups = groupUpdateHistoryByDate(rows);
      _counts = {for (final group in _groups) group.day: group.entries.length};
      _loading = false;
      _loadedGeneration = generation;
      if (afterClear) {
        if (resetDates) {
          _range = null;
        }
        _lastSeenRevision = revision;
      }
    });
  }

  Future<void> _confirmAndClearHistory(
    BuildContext page,
    List<_DayGroup> groups,
  ) async {
    if (_clearing || _loadedGeneration != _loadGeneration || groups.isEmpty) {
      return;
    }

    // Freeze both the rows and the wording before opening the dialog. A
    // refresh while it is open must never expand what the user confirmed.
    final ids = <int>{};
    for (final group in groups) {
      for (final entry in group.entries) {
        final id = entry.id;
        if (id == null) return;
        ids.add(id);
      }
    }
    if (ids.isEmpty) return;
    final range = _range;
    final query = _searchQuery.trim();
    final filters = [
      if (_triggerFilter != null)
        tr(
          _triggerFilter == UpdateHistoryTrigger.manual
              ? 'updateHistoryManual'
              : 'updateHistoryAutomatic',
        ),
      if (_eventTypeFilter case final type?) _eventTypeLabel(type),
    ];
    final scope = [
      if (_hasAppFilter)
        '${tr("app")} · ${_activeAppNameFilter ?? _activePackageIdFilter ?? _activeListingKeyFilter}',
      if (query.isNotEmpty) '${tr("search")} · “$query”',
      if (filters.isNotEmpty) '${tr("filter")} · ${filters.join(" · ")}',
    ];
    final scoped = range != null || scope.isNotEmpty;
    final locale = MaterialLocalizations.of(page);
    final provider = context.read<UpdateHistoryProvider>();
    final theme = Theme.of(page);
    FocusScope.of(page).unfocus();
    // showDialog inherits ObtainX's appDialogTheme and any per-app colors.
    final confirmed = await showAppDialog<bool>(
      context: page,
      builder: (dialogContext) => AppAlertDialog(
        title: Text(tr(scoped ? 'updateHistory' : 'clearUpdateHistory')),
        contentPadding: appDialogContentPadding,
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            if (range != null)
              Text(
                HistoryDateFormatter.summary(range),
                textDirection: TextDirection.ltr,
              ),
            for (final line in scope) Text(line),
            Text(
              tr(
                'historySelectionCount',
                args: [locale.formatDecimal(ids.length)],
              ),
            ),
            Text(
              tr(scoped ? 'historyDeleteWarning' : 'clearUpdateHistoryConfirm'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            child: Text(tr(scoped ? 'delete' : 'clear')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      setState(() => _clearing = true);
      if (_dateFilterVisible) _calendarKey.currentState?.collapse();
      if (!mounted) return;
      final deleted = await provider.deleteEntries(ids);
      if (!mounted) return;
      await _loadEntries(
        afterClear: true,
        resetDates: range != null && deleted > 0,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      // Zero rows can mean another operation already removed the snapshot.
      // This standalone page has no navigation pill. Scaffold already
      // clears the FAB or system inset, so use the shared compact gap.
      showMessage(
        scoped || deleted != ids.length
            ? tr('historyDeletedCount', args: [locale.formatDecimal(deleted)])
            : tr('updateHistoryCleared'),
        theme: theme,
        scaffoldHasBottomBar: true,
      );
    } catch (_) {
      if (mounted) {
        showMessage(
          tr('unexpectedError'),
          isError: true,
          theme: theme,
          scaffoldHasBottomBar: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _clearing = false);
        if (provider.revision != _lastSeenRevision) {
          _lastSeenRevision = provider.revision;
          unawaited(_loadEntries());
        }
      }
    }
  }

  void _toggleTrigger(UpdateHistoryTrigger trigger) {
    setState(() {
      _triggerFilter = _triggerFilter == trigger ? null : trigger;
    });
    unawaited(_loadEntries());
  }

  void _toggleEventType(UpdateHistoryEventType eventType) {
    setState(() {
      _eventTypeFilter = _eventTypeFilter == eventType ? null : eventType;
    });
    unawaited(_loadEntries());
  }

  void _clearSearch() {
    final bool hadQuery = _searchQuery.isNotEmpty;
    setState(() {
      _searchQuery = '';
      _searchExpanded = false;
      _keyboardVisibleDuringSearch = false;
    });
    _searchController.clear();
    _searchFocusNode.unfocus();
    if (hadQuery) {
      unawaited(_loadEntries());
    }
  }

  void _toggleDateFilter() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _dateFilterVisible = !_dateFilterVisible);
  }

  void _clearDateFilter() {
    setState(() => _range = null);
  }

  Widget _buildFilterRow(BuildContext context, ColorScheme scheme) {
    final bool hasDateRange = _range != null;
    final bool dateChipSelected = _dateFilterVisible || hasDateRange;
    final String dateChipLabel = hasDateRange
        ? HistoryDateFormatter.chipLabel(
            _range!,
            Localizations.localeOf(context),
          )
        : tr('updateHistoryDate');
    return ChipTheme(
      data: ChipTheme.of(context).copyWith(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 4),
        child: Row(
          spacing: 6,
          children: [
            if (_hasAppFilter)
              InputChip(
                avatar: Icon(
                  Icons.apps_rounded,
                  size: 16,
                  color: scheme.onSecondaryContainer,
                ),
                label: Text(
                  _activeAppNameFilter ?? _activePackageIdFilter ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                selected: true,
                showCheckmark: false,
                onDeleted: () {
                  setState(() {
                    _activeListingKeyFilter = null;
                    _activePackageIdFilter = null;
                    _activeAppNameFilter = null;
                  });
                  unawaited(_loadEntries());
                },
              ),
            FilterChip(
              avatar: const Icon(Icons.calendar_month_rounded, size: 16),
              showCheckmark: false,
              label: Text(dateChipLabel),
              selected: dateChipSelected,
              onSelected: (_) => _toggleDateFilter(),
              onDeleted: hasDateRange ? _clearDateFilter : null,
              deleteIcon: const Icon(Icons.close_rounded, size: 16),
              deleteButtonTooltipMessage: MaterialLocalizations.of(context)
                  .clearButtonTooltip,
            ),
            FilterChip(
              avatar: const Icon(Icons.touch_app_rounded, size: 16),
              showCheckmark: false,
              label: Text(tr('updateHistoryManual')),
              selected: _triggerFilter == UpdateHistoryTrigger.manual,
              onSelected: (_) => _toggleTrigger(UpdateHistoryTrigger.manual),
            ),
            FilterChip(
              avatar: const Icon(Icons.sync_rounded, size: 16),
              showCheckmark: false,
              label: Text(tr('updateHistoryAutomatic')),
              selected: _triggerFilter == UpdateHistoryTrigger.background,
              onSelected: (_) =>
                  _toggleTrigger(UpdateHistoryTrigger.background),
            ),
            FilterChip(
              avatar: const Icon(Icons.download_done_rounded, size: 16),
              showCheckmark: false,
              label: Text(tr('updateHistoryTypeInstall')),
              selected: _eventTypeFilter == UpdateHistoryEventType.install,
              onSelected: (_) =>
                  _toggleEventType(UpdateHistoryEventType.install),
            ),
            FilterChip(
              avatar: const Icon(Icons.system_update_alt_rounded, size: 16),
              showCheckmark: false,
              label: Text(tr('updateHistoryTypeUpdate')),
              selected: _eventTypeFilter == UpdateHistoryEventType.update,
              onSelected: (_) =>
                  _toggleEventType(UpdateHistoryEventType.update),
            ),
            FilterChip(
              avatar: const Icon(Icons.arrow_downward_rounded, size: 16),
              showCheckmark: false,
              label: Text(tr('updateHistoryTypeDowngrade')),
              selected: _eventTypeFilter == UpdateHistoryEventType.downgrade,
              onSelected: (_) =>
                  _toggleEventType(UpdateHistoryEventType.downgrade),
            ),
            FilterChip(
              avatar: const Icon(Icons.bookmark_added_outlined, size: 16),
              showCheckmark: false,
              label: Text(tr('updateHistoryTypeTrackOnly')),
              selected: _eventTypeFilter == UpdateHistoryEventType.trackOnly,
              onSelected: (_) =>
                  _toggleEventType(UpdateHistoryEventType.trackOnly),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(
        children: [
          Icon(Icons.today_rounded, color: scheme.primary, size: 15),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: scheme.primary,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    context.select<SettingsProvider, int>(
      (SettingsProvider s) => Object.hash(
        s.useGradientBackground,
        s.alwaysUsePhoneLayout,
        s.matchAppPageToIconColors,
        s.reduceVisualEffects,
      ),
    );
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();
    final bool reduceVisualEffects = settingsProvider.reduceVisualEffects;
    final ThemeData globalTheme = Theme.of(context);
    final ThemeData effectiveTheme =
        (_hasAppFilter &&
            settingsProvider.matchAppPageToIconColors &&
            widget.appPageTheme != null)
        ? widget.appPageTheme!
        : globalTheme;
    final bool isLargeScreen =
        MediaQuery.sizeOf(context).width >= kLargeScreenWidthBreakpoint &&
        !settingsProvider.alwaysUsePhoneLayout;

    watchDeviceDateOrder(context);
    final range = _range;
    final groups = range == null
        ? _groups
        : _groups
              .where((group) => historyDayInRange(group.day, range))
              .toList(growable: false);
    final filtered = _hasActiveFilters || range != null;
    final emptyLabel = _hasActiveFilters
        ? 'updateHistoryNoMatchingEntries'
        : range == null
        ? 'updateHistoryEmpty'
        : range.start == range.end
        ? 'historyEmptyDay'
        : 'historyEmptyRange';

    return AnimatedTheme(
      data: effectiveTheme,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeInOutCubicEmphasized,
      child: Builder(
        builder: (BuildContext themedContext) {
          final ColorScheme scheme = Theme.of(themedContext).colorScheme;
          final Widget searchWidget = SearchBar(
            controller: _searchController,
            focusNode: _searchFocusNode,
            hintText: tr('searchUpdateHistory'),
            textInputAction: TextInputAction.search,
            onTapOutside: (_) {
              if (_searchFocusNode.hasFocus) {
                _searchFocusNode.unfocus();
              }
            },
            onSubmitted: (_) {
              if (_searchFocusNode.hasFocus) {
                _searchFocusNode.unfocus();
              }
            },
            trailing: [
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: tr('clear'),
                onPressed: _clearSearch,
              ),
            ],
            onChanged: (String value) {
              setState(() => _searchQuery = value);
              unawaited(_loadEntries());
            },
          );
          Widget buildDay(BuildContext context, int dayIndex) {
            final group = groups[dayIndex];
            final heading = _buildSectionTitle(
              formatUpdateHistoryDayHeader(
                group.day,
                locale: Localizations.localeOf(themedContext),
              ),
              scheme,
            );
            return Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: isLargeScreen ? 840 : double.infinity,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    heading,
                    M3eExpressiveSettingsCard.builder(
                      colorScheme: scheme,
                      itemCount: group.entries.length,
                      itemBuilder: (index, shape, color) {
                        final UpdateHistoryEntry entry = group.entries[index];
                        return _UpdateHistoryRow(
                          key: ValueKey<String>(
                            'history-${entry.id ?? entry.dedupeKey}',
                          ),
                          entry: entry,
                          shape: shape,
                          color: color,
                          canNavigateToApp: !_hasAppFilter,
                          reduceVisualEffects: reduceVisualEffects,
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          }

          return PopScope(
            canPop: !_searchExpanded,
            onPopInvokedWithResult: (bool didPop, Object? result) {
              if (didPop) return;
              if (_searchExpanded) {
                _clearSearch();
              }
            },
            child: AbsorbPointer(
              absorbing: _clearing,
              child: Scaffold(
                resizeToAvoidBottomInset: false,
                backgroundColor: scheme.surface,
                // Keep the existing button in place during the transaction.
                // AbsorbPointer already blocks repeat taps. A zero-size slot
                // releases its space immediately when the last row is gone.
                floatingActionButton:
                    groups.isNotEmpty &&
                        (_clearing || _loadedGeneration == _loadGeneration)
                    ? AppPageFab(
                        heroTag: 'update_history_clear',
                        tooltip: tr(
                          filtered || _hasAppFilter
                              ? 'delete'
                              : 'clearUpdateHistory',
                        ),
                        onPressed: () =>
                            _confirmAndClearHistory(themedContext, groups),
                        child: const Icon(Icons.delete_sweep_outlined),
                      )
                    : const SizedBox.shrink(),
                floatingActionButtonLocation:
                    FloatingActionButtonLocation.endFloat,
                floatingActionButtonAnimator:
                    FloatingActionButtonAnimator.noAnimation,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (settingsProvider.useGradientBackground)
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: scheme.schemePageBackgroundGradient,
                          ),
                        ),
                      ),
                    if (_loading)
                      const IgnorePointer(
                        child: Center(child: ExpressiveLoadingIndicator()),
                      ),
                    CustomScrollView(
                      controller: _scroll,
                      slivers: [
                        CustomAppBar(
                          title: tr('updateHistory'),
                          compact: true,
                          searchWidget: searchWidget,
                          searchExpanded: _searchExpanded,
                          onSearchOpened: _searchFocusNode.requestFocus,
                          searchButton: IconButton(
                            icon: const Icon(Icons.search),
                            tooltip: tr('search'),
                            onPressed: () {
                              setState(() => _searchExpanded = true);
                            },
                          ),
                          matchGradientBackground:
                              settingsProvider.useGradientBackground,
                          leading: IconButton(
                            icon: const Icon(Icons.arrow_back),
                            tooltip: MaterialLocalizations.of(themedContext)
                                .backButtonTooltip,
                            onPressed: () {
                              if (_searchExpanded) {
                                _clearSearch();
                              } else {
                                Navigator.of(themedContext).maybePop();
                              }
                            },
                          ),
                        ),
                        SliverSafeArea(
                          top: false,
                          bottom: false,
                          sliver: SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            sliver: SliverToBoxAdapter(
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: isLargeScreen
                                        ? 840
                                        : double.infinity,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _buildFilterRow(themedContext, scheme),
                                      if (_dateFilterVisible && !_loading)
                                        M3eExpressiveSettingsCard(
                                          items: [
                                            // The card forwards each item's key to its Material.
                                            // Keep the calendar's state key inside that surface.
                                            KeyedSubtree(
                                              child: HistoryCalendar(
                                                key: _calendarKey,
                                                counts: _counts,
                                                range: _range,
                                                reduceMotion:
                                                    reduceVisualEffects,
                                                onChanged: (range) => setState(
                                                  () => _range = range,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (!_loading && groups.isEmpty)
                          SliverSafeArea(
                            top: false,
                            sliver: SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: AppEmptyState(
                                    illustration:
                                        const AppUpdateHistoryEmptyIllustration(),
                                    title: tr(emptyLabel),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (!_loading && groups.isNotEmpty)
                          SliverSafeArea(
                            top: false,
                            sliver: SliverPadding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                              sliver: SliverList.builder(
                                itemCount: groups.length,
                                itemBuilder: buildDay,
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
        },
      ),
    );
  }
}

String _eventTypeLabel(UpdateHistoryEventType type) {
  return switch (type) {
    UpdateHistoryEventType.install => tr('updateHistoryTypeInstall'),
    UpdateHistoryEventType.update => tr('updateHistoryTypeUpdate'),
    UpdateHistoryEventType.downgrade => tr('updateHistoryTypeDowngrade'),
    UpdateHistoryEventType.trackOnly => tr('updateHistoryTypeTrackOnly'),
  };
}

class _UpdateHistoryRow extends StatelessWidget {
  const _UpdateHistoryRow({
    super.key,
    required this.entry,
    required this.shape,
    required this.color,
    required this.canNavigateToApp,
    required this.reduceVisualEffects,
  });

  final UpdateHistoryEntry entry;
  final RoundedRectangleBorder shape;
  final Color color;
  final bool canNavigateToApp;
  final bool reduceVisualEffects;

  (Color bg, Color fg) _eventTypeColors(
    UpdateHistoryEventType type,
    ColorScheme scheme,
  ) {
    return switch (type) {
      UpdateHistoryEventType.install => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      UpdateHistoryEventType.update => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      UpdateHistoryEventType.downgrade => (
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      UpdateHistoryEventType.trackOnly => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
    };
  }

  Widget _badge(
    String text, {
    required Color background,
    required Color foreground,
    IconData? icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: foreground),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openEntryChangeLog(
    BuildContext context,
    AppInMemory? liveListing,
    String displayName,
    String? liveFallbackChangeLog,
  ) async {
    String? storedChangeLog;
    final int? entryId = entry.id;
    if (entry.hasChangeLog && entryId != null) {
      final UpdateHistoryProvider historyProvider = context
          .read<UpdateHistoryProvider>();
      storedChangeLog = await historyProvider.getChangeLog(entryId);
    }
    storedChangeLog ??= liveFallbackChangeLog;
    if (!context.mounted || storedChangeLog == null) return;
    showHistoricalChangeLogDialog(
      context,
      liveApp: liveListing?.app,
      packageId: entry.packageId,
      appName: displayName,
      version: entry.newVersion,
      storedChangeLog: storedChangeLog,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final AppsProvider appsProvider = context.read<AppsProvider>();
    final AppInMemory? liveListing =
        appsProvider.apps[entry.listingKey] ??
        appsProvider.apps.listingsForPackage(entry.packageId).firstOrNull;
    final String displayName = liveListing?.name ?? entry.appName;
    final DateTime localTime = entry.installedAt.toLocal();
    final String formattedTime = MaterialLocalizations.of(context)
        .formatTimeOfDay(
          TimeOfDay.fromDateTime(localTime),
          alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
        );
    final String versionSummary =
        entry.previousVersion != null && entry.previousVersion!.isNotEmpty
        ? '${entry.previousVersion} → ${entry.newVersion}'
        : entry.newVersion;
    final (Color eventBg, Color eventFg) = _eventTypeColors(
      entry.eventType,
      scheme,
    );
    final bool isBackground = entry.trigger == UpdateHistoryTrigger.background;
    final String triggerLabel = isBackground
        ? tr('updateHistoryAutomatic')
        : tr('updateHistoryManual');
    // For rows recorded before per-entry changelogs existed (or restored from
    // backup), fall back to the live listing's current changelog when its
    // version still matches this history entry.
    final String? liveFallbackChangeLog =
        !entry.hasChangeLog &&
            liveListing != null &&
            liveListing.app.latestVersion == entry.newVersion &&
            (liveListing.app.changeLog?.trim().isNotEmpty ?? false)
        ? liveListing.app.changeLog
        : null;
    final bool canOpenChangeLog =
        (entry.hasChangeLog && entry.id != null) ||
        liveFallbackChangeLog != null;

    final Widget content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          _UpdateHistoryAppIcon(
            listingKey: liveListing?.listingKey ?? entry.listingKey,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formattedTime,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Expanded(
                      child: canOpenChangeLog
                          ? Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Tooltip(
                                message: tr('changes'),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () => unawaited(
                                    _openEntryChangeLog(
                                      context,
                                      liveListing,
                                      displayName,
                                      liveFallbackChangeLog,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 1,
                                    ),
                                    child: Text(
                                      versionSummary,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: scheme.primary,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            )
                          : Text(
                              versionSummary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 12.5,
                              ),
                            ),
                    ),
                    const SizedBox(width: 8),
                    _badge(
                      _eventTypeLabel(entry.eventType),
                      background: eventBg,
                      foreground: eventFg,
                    ),
                    const SizedBox(width: 4),
                    Tooltip(
                      message: triggerLabel,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          isBackground
                              ? Icons.sync_rounded
                              : Icons.touch_app_rounded,
                          size: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final VoidCallback? onTap;
    if (canNavigateToApp && liveListing != null) {
      Widget buildAppPage(BuildContext _) {
        return AppPage(appId: liveListing.listingKey);
      }

      if (!reduceVisualEffects) {
        return AppDetailsContainer(
          closedShape: shape,
          closedColor: color,
          closedBuilder: (_, openContainer) =>
              InkWell(onTap: openContainer, child: content),
          openBuilder: buildAppPage,
        );
      }

      onTap = () => unawaited(
        Navigator.of(context)
            .push(heroFriendlyAppPageRoute<void>(buildAppPage)),
      );
    } else {
      onTap = null;
    }

    return Material(
      color: color,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      // A TV remote scrolls by moving focus, so rows without a tap take it too.
      child: Focus(
        canRequestFocus: onTap == null && context.read<SettingsProvider>().isTV,
        child: InkWell(onTap: onTap, child: content),
      ),
    );
  }
}

class _UpdateHistoryAppIcon extends StatefulWidget {
  const _UpdateHistoryAppIcon({required this.listingKey});

  final String listingKey;

  @override
  State<_UpdateHistoryAppIcon> createState() => _UpdateHistoryAppIconState();
}

class _UpdateHistoryAppIconState extends State<_UpdateHistoryAppIcon> {
  bool _requestedIcon = false;

  @override
  Widget build(BuildContext context) {
    final (Uint8List? icon, bool known) = context
        .select<AppsProvider, (Uint8List?, bool)>((AppsProvider p) {
          final AppInMemory? listing = p.apps[widget.listingKey];
          return (listing?.icon, listing != null);
        });
    if (icon == null && known && !_requestedIcon) {
      _requestedIcon = true;
      final AppsProvider appsProvider = context.read<AppsProvider>();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(appsProvider.updateAppIcon(widget.listingKey));
      });
    }
    return AppIcon(bytes: icon, size: 36, radius: 9);
  }
}
