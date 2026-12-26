import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show FlutterView, ImageFilter;

import 'package:easy_localization/easy_localization.dart' show tr;
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/app_bottom_sheet.dart';
import 'package:obtainium/components/app_details_container.dart';
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/empty_state_illustration.dart';
import 'package:obtainium/components/history_calendar.dart';
import 'package:obtainium/components/history_dissolve.dart';
import 'package:obtainium/components/ui_widgets.dart'
    show ActionListTile, AppIcon, AppPageFab;
import 'package:obtainium/custom_errors.dart';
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
import 'package:obtainium/widgets/app_toast.dart' show buildAppSnackBar;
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

/// Formats a calendar-day section header ("Today", "Yesterday", or full date).
String formatUpdateHistoryDayHeader(DateTime day, {DateTime? now}) {
  final DateTime localNow = (now ?? DateTime.now()).toLocal();
  final DateTime today = DateTime(localNow.year, localNow.month, localNow.day);
  final DateTime yesterday = DateTime(today.year, today.month, today.day - 1);
  if (day == today) return tr('updateHistoryToday');
  if (day == yesterday) return tr('updateHistoryYesterday');
  return HistoryDateFormatter.format(day).replaceAll('/', '-');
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

enum _HistoryView { list, calendar }

class _UpdateHistoryPageState extends State<UpdateHistoryPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final AnimationController _dissolve;
  bool _clearing = false;
  bool _showParticles = false;
  final ScrollController _scroll = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  bool _searchExpanded = false;
  bool _keyboardVisibleDuringSearch = false;
  bool _dismissedKeyboardByTapOutside = false;
  String _searchQuery = '';
  UpdateHistoryTrigger? _triggerFilter;
  UpdateHistoryEventType? _eventTypeFilter;
  String? _activeListingKeyFilter;
  String? _activePackageIdFilter;
  String? _activeAppNameFilter;

  _HistoryView _view = _HistoryView.list;
  DateTimeRange? _range;
  final _calendarKey = GlobalKey<HistoryCalendarState>();
  bool _calendarExpanded = false;
  bool _hasDraft = false;
  int _loadedGeneration = -1;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _notice;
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
    _dissolve = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    WidgetsBinding.instance.addObserver(this);
    _searchFocusNode.addListener(_onSearchFocusChanged);
    _activeListingKeyFilter = widget.filterListingKey;
    _activePackageIdFilter = widget.filterPackageId;
    _activeAppNameFilter = widget.filterAppName;
  }

  void _onSearchFocusChanged() {
    if (_searchFocusNode.hasFocus) {
      _dismissedKeyboardByTapOutside = false;
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || !_searchExpanded) return;
    final FlutterView? view =
        WidgetsBinding.instance.platformDispatcher.implicitView;
    final double bottomInset = view?.viewInsets.bottom ?? 0;
    if (bottomInset > 0) {
      _keyboardVisibleDuringSearch = true;
    } else if (_keyboardVisibleDuringSearch) {
      _keyboardVisibleDuringSearch = false;
      // When the keyboard is dismissed via system back (not by tapping outside
      // to browse results), close the search bar in the same single swipe.
      if (!_dismissedKeyboardByTapOutside || _searchQuery.trim().isEmpty) {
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
    _dissolve.dispose();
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
          _hasDraft = false;
        }
        _clearing = false;
        _showParticles = false;
        _lastSeenRevision = revision;
      }
    });
    if (afterClear && revision != provider.revision) {
      unawaited(_loadEntries());
    }
  }

  Future<void> _confirmAndClearHistory(
    BuildContext page,
    List<_DayGroup> groups,
  ) async {
    if (_clearing || _loadedGeneration != _loadGeneration || groups.isEmpty) {
      return;
    }
    final calendar = _view == _HistoryView.calendar;
    final range = _range;
    final ids = <int>{};
    String? selection;
    if (calendar) {
      if (_hasDraft || range == null) return;
      // Snapshot the filtered rows before opening the confirmation dialog.
      for (final group in groups) {
        if (!historyDayInRange(group.day, range)) return;
        for (final entry in group.entries) {
          final id = entry.id;
          if (id == null) return;
          ids.add(id);
        }
      }
      if (ids.isEmpty) return;
      final start = HistoryDateFormatter.format(range.start);
      selection = range.start == range.end
          ? start
          : '$start – ${HistoryDateFormatter.format(range.end)}';
    }
    final locale = MaterialLocalizations.of(page);
    final filteredToApp = _hasAppFilter;
    final provider = context.read<UpdateHistoryProvider>();
    final reduce =
        context.read<SettingsProvider>().reduceVisualEffects ||
        MediaQuery.disableAnimationsOf(page);
    final navigator = Navigator.of(page, rootNavigator: true);
    final scheme = Theme.of(page).colorScheme;
    FocusScope.of(page).unfocus();
    final route = DialogRoute<bool>(
      context: page,
      themes: InheritedTheme.capture(from: page, to: navigator.context),
      barrierColor: scheme.scrim.withValues(alpha: reduce ? 0.52 : 0.42),
      useSafeArea: false,
      builder: (BuildContext dialogContext) {
        final dialog = SafeArea(
          child: AlertDialog(
            title: Text(tr('clearUpdateHistory')),
            contentPadding: appDialogContentPadding,
            scrollable: true,
            content: selection != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        selection,
                        textDirection: TextDirection.ltr,
                        style: Theme.of(dialogContext).textTheme.titleMedium
                            ?.copyWith(color: scheme.primary),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        tr(
                          'historySelectionCount',
                          args: [locale.formatDecimal(ids.length)],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(tr('historyDeleteWarning')),
                    ],
                  )
                : Text(
                    filteredToApp
                        ? tr(
                            'clearUpdateHistoryForAppConfirm',
                            args: [
                              _activeAppNameFilter ??
                                  _activePackageIdFilter ??
                                  '',
                            ],
                          )
                        : tr('clearUpdateHistoryConfirm'),
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(tr('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                ),
                child: Text(tr('delete')),
              ),
            ],
          ),
        );
        if (reduce) return dialog;
        return BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
          child: dialog,
        );
      },
    );
    if (await navigator.push(route) != true || !mounted) return;

    // Keep the same rows and scroll offset until the single exit completes.
    setState(() => _clearing = true);
    ++_loadGeneration;
    await route.completed;
    if (!mounted) return;
    if (calendar) {
      await _calendarKey.currentState?.collapse();
      if (!mounted) return;
    }
    final deleted = calendar
        ? await provider.deleteEntries(ids)
        : await provider.clear(
            listingKey: _activeListingKeyFilter,
            packageId: _activePackageIdFilter,
          );
    if (!mounted) return;
    if (deleted > 0 && !reduce) {
      setState(() => _showParticles = true);
      try {
        await _dissolve.forward(from: 0).orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (!mounted) return;
    await _loadEntries(afterClear: true, resetDates: deleted > 0);
    // List feedback follows the FAB. Calendar feedback and the empty
    // state share a frame so compact screens never flash the prompt.
    if (!calendar) await WidgetsBinding.instance.endOfFrame;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (deleted > 0 && calendar) {
      if (!page.mounted) return;
      final bar = buildAppSnackBar(
        context,
        tr('historyDeletedCount', args: [locale.formatDecimal(deleted)]),
        theme: Theme.of(page),
        duration: const Duration(seconds: 3),
      );
      final notice = ScaffoldMessenger.of(context).showSnackBar(bar);
      setState(() => _notice = notice);
      await notice.closed;
      if (mounted && _notice == notice) setState(() => _notice = null);
    } else if (deleted > 0) {
      showMessage(tr('updateHistoryCleared'));
    } else if (_groups.isNotEmpty) {
      showMessage(tr('unexpectedError'), isError: true);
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
    _searchController.clear();
    _searchFocusNode.unfocus();
    setState(() {
      _searchQuery = '';
      _searchExpanded = false;
      _keyboardVisibleDuringSearch = false;
      _dismissedKeyboardByTapOutside = false;
    });
    unawaited(_loadEntries());
  }

  Future<void> _chooseView(BuildContext context) async {
    final view = await showAppModalSheet<_HistoryView>(
      context: context,
      builder: (sheet) {
        final theme = Theme.of(sheet);
        return AppSheetContent(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
              child: Text(
                tr('appsViewOptions'),
                style: theme.textTheme.titleLarge,
              ),
            ),
            M3eExpressiveSettingsCard(
              items: [
                for (final option in _HistoryView.values)
                  ActionListTile(
                    icon: option == _HistoryView.list
                        ? Icons.view_list_rounded
                        : Icons.calendar_month_rounded,
                    label: tr(
                      option == _HistoryView.list
                          ? 'historyListView'
                          : 'historyCalendarView',
                    ),
                    trailing: option == _view
                        ? Icon(
                            Icons.check_rounded,
                            color: theme.colorScheme.primary,
                          )
                        : null,
                    iconColor: option == _view
                        ? theme.colorScheme.primary
                        : null,
                    onTap: () => Navigator.pop(sheet, option),
                  ),
              ],
            ),
          ],
        );
      },
    );
    if (!mounted || view == null || view == _view) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _notice?.close();
    setState(() {
      _view = view;
      _calendarExpanded = false;
      if (_hasDraft) _range = null;
      _hasDraft = false;
    });
  }

  Widget _buildFilterRow(ColorScheme scheme) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 4),
      child: Row(
        children: [
          if (_hasAppFilter) ...[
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
            const SizedBox(width: 8),
          ],
          FilterChip(
            avatar: const Icon(Icons.touch_app_rounded, size: 16),
            showCheckmark: false,
            label: Text(tr('updateHistoryManual')),
            selected: _triggerFilter == UpdateHistoryTrigger.manual,
            onSelected: (_) => _toggleTrigger(UpdateHistoryTrigger.manual),
          ),
          const SizedBox(width: 8),
          FilterChip(
            avatar: const Icon(Icons.sync_rounded, size: 16),
            showCheckmark: false,
            label: Text(tr('updateHistoryAutomatic')),
            selected: _triggerFilter == UpdateHistoryTrigger.background,
            onSelected: (_) => _toggleTrigger(UpdateHistoryTrigger.background),
          ),
          const SizedBox(width: 8),
          FilterChip(
            avatar: const Icon(Icons.download_done_rounded, size: 16),
            showCheckmark: false,
            label: Text(tr('updateHistoryTypeInstall')),
            selected: _eventTypeFilter == UpdateHistoryEventType.install,
            onSelected: (_) => _toggleEventType(UpdateHistoryEventType.install),
          ),
          const SizedBox(width: 8),
          FilterChip(
            avatar: const Icon(Icons.system_update_alt_rounded, size: 16),
            showCheckmark: false,
            label: Text(tr('updateHistoryTypeUpdate')),
            selected: _eventTypeFilter == UpdateHistoryEventType.update,
            onSelected: (_) => _toggleEventType(UpdateHistoryEventType.update),
          ),
          const SizedBox(width: 8),
          FilterChip(
            avatar: const Icon(Icons.arrow_downward_rounded, size: 16),
            showCheckmark: false,
            label: Text(tr('updateHistoryTypeDowngrade')),
            selected: _eventTypeFilter == UpdateHistoryEventType.downgrade,
            onSelected: (_) =>
                _toggleEventType(UpdateHistoryEventType.downgrade),
          ),
          const SizedBox(width: 8),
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
    );
  }

  Widget _buildSectionTitle(String title, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(
        children: [
          Icon(Icons.calendar_today_rounded, color: scheme.primary, size: 15),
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

    final bool calendar = _view == _HistoryView.calendar;
    final awaitingDate = calendar && (_range == null || _hasDraft);
    final groups = !calendar
        ? _groups
        : awaitingDate
        ? const <_DayGroup>[]
        : _groups
              .where((group) => historyDayInRange(group.day, _range))
              .toList(growable: false);

    String emptyLabel() {
      if (calendar && !awaitingDate) {
        return _range!.start == _range!.end
            ? 'historyEmptyDay'
            : 'historyEmptyRange';
      }
      if (awaitingDate && _groups.isNotEmpty) return 'historyChooseDate';
      return _hasActiveFilters
          ? 'updateHistoryNoMatchingEntries'
          : 'updateHistoryEmpty';
    }

    final reduce =
        reduceVisualEffects || MediaQuery.disableAnimationsOf(context);
    Widget emptyState({double illustrationSize = 160}) => _HistoryEmptyState(
      illustrationSize: illustrationSize,
      title: tr(emptyLabel()),
      reduceMotion: reduce || calendar,
    );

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
                _dismissedKeyboardByTapOutside = true;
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
              formatUpdateHistoryDayHeader(group.day),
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
                    if (_showParticles)
                      FadeTransition(
                        opacity: ReverseAnimation(_dissolve),
                        child: heading,
                      )
                    else
                      heading,
                    M3eExpressiveSettingsCard.builder(
                      colorScheme: scheme,
                      itemCount: group.entries.length,
                      itemBuilder: (index, shape, color) {
                        final UpdateHistoryEntry entry = group.entries[index];
                        final row = _UpdateHistoryRow(
                          key: ValueKey<String>(
                            'history-${entry.id ?? entry.dedupeKey}',
                          ),
                          entry: entry,
                          shape: shape,
                          color: color,
                          canNavigateToApp: !_hasAppFilter,
                          reduceVisualEffects: reduceVisualEffects,
                        );
                        if (!_showParticles) return row;
                        return HistoryDissolve(
                          animation: _dissolve,
                          seed: entry.id ?? entry.dedupeKey.hashCode,
                          child: row,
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
                floatingActionButton:
                    groups.isNotEmpty &&
                        !_clearing &&
                        _loadedGeneration == _loadGeneration
                    ? AppPageFab(
                        heroTag: 'update_history_clear',
                        tooltip: tr(calendar ? 'delete' : 'clearUpdateHistory'),
                        onPressed: () =>
                            _confirmAndClearHistory(themedContext, groups),
                        child: const Icon(Icons.delete_sweep_outlined),
                      )
                    : null,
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
                      )
                    else if (groups.isEmpty && !calendar)
                      IgnorePointer(child: Center(child: emptyState())),
                    CustomScrollView(
                      controller: _scroll,
                      slivers: [
                        CustomAppBar(
                          title: tr('updateHistory'),
                          compact: true,
                          actions: [
                            IconButton(
                              tooltip: tr('appsViewOptions'),
                              icon: const Icon(Icons.more_vert_rounded),
                              onPressed: () => _chooseView(themedContext),
                            ),
                          ],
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
                                      _buildFilterRow(scheme),
                                      if (calendar && !_loading)
                                        M3eExpressiveSettingsCard(
                                          items: [
                                            // The card forwards each item's key to its Material.
                                            // Keep the calendar's state key inside that surface.
                                            KeyedSubtree(
                                              child: HistoryCalendar(
                                                key: _calendarKey,
                                                onDraftChanged: (draft) {
                                                  if (_hasDraft != draft) {
                                                    setState(
                                                      () => _hasDraft = draft,
                                                    );
                                                  }
                                                },
                                                onExpandedChanged: (expanded) {
                                                  if (expanded) {
                                                    _notice?.close();
                                                  }
                                                  setState(
                                                    () => _calendarExpanded =
                                                        expanded,
                                                  );
                                                },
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
                        if (!_loading && calendar && groups.isEmpty)
                          SliverSafeArea(
                            top: false,
                            sliver: SliverLayoutBuilder(
                              builder: (context, constraints) {
                                // Use the space below the calendar, independent
                                // of scroll offset, leaving room for the label.
                                final space =
                                    constraints.viewportMainAxisExtent -
                                    constraints.precedingScrollExtent -
                                    MediaQuery.paddingOf(context).bottom;
                                final size = (space - 112)
                                    .clamp(80.0, 160.0)
                                    .toDouble();
                                // On short screens wait for the message to
                                // leave instead of drawing a label beneath it.
                                final show =
                                    !(_calendarExpanded && awaitingDate) &&
                                    (_notice == null || space >= 540);
                                final content = show
                                    ? emptyState(illustrationSize: size)
                                    : const SizedBox.shrink();
                                return SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 16,
                                    ),
                                    child: Center(
                                      child: reduce
                                          ? content
                                          : AnimatedSwitcher(
                                              duration: const Duration(
                                                milliseconds: 300,
                                              ),
                                              reverseDuration: const Duration(
                                                milliseconds: 220,
                                              ),
                                              switchInCurve:
                                                  kM3eGroupTransitionCurve,
                                              switchOutCurve: Curves.easeInOut,
                                              child: content,
                                            ),
                                    ),
                                  ),
                                );
                              },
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

/// Share the same themed illustration and one-line label in both views.
class _HistoryEmptyState extends StatelessWidget {
  const _HistoryEmptyState({
    required this.title,
    required this.reduceMotion,
    required this.illustrationSize,
  });

  final double illustrationSize;

  final String title;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppUpdateHistoryEmptyIllustration(size: illustrationSize),
          SizedBox(height: illustrationSize * 0.15),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              title,
              maxLines: 1,
              softWrap: false,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
        ],
      ),
    );
    if (reduceMotion || MediaQuery.disableAnimationsOf(context)) return content;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 420),
      curve: kM3eGroupTransitionCurve,
      child: content,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.scale(scale: 0.85 + 0.15 * value, child: child),
      ),
    );
  }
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

  String _eventTypeLabel(UpdateHistoryEventType type) {
    return switch (type) {
      UpdateHistoryEventType.install => tr('updateHistoryTypeInstall'),
      UpdateHistoryEventType.update => tr('updateHistoryTypeUpdate'),
      UpdateHistoryEventType.downgrade => tr('updateHistoryTypeDowngrade'),
      UpdateHistoryEventType.trackOnly => tr('updateHistoryTypeTrackOnly'),
    };
  }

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
