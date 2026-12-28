import 'dart:math' as math;
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:easy_localization/easy_localization.dart' show tr;
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/theme.dart';
import 'package:provider/provider.dart';

/// Shared two-pane split container for large-screen layouts (Apps, Add App,
/// Settings) with a Material 3 Expressive drag handle to resize the left and
/// right panes.
///
/// The ratio is shared across all tabs and persisted in [SettingsProvider] on
/// drag completion and double-tap reset. Dragging is automatically disabled on
/// Android TV, across physical foldable hinges, and when the available width
/// leaves no meaningful room beyond [minMasterWidth] + [minDetailWidth].
class ResizableTwoPane extends StatefulWidget {
  const ResizableTwoPane({
    super.key,
    required this.master,
    required this.detail,
    this.minMasterWidth = 260.0,
    this.minDetailWidth = 280.0,
    this.dividerThickness = 1.0,
    this.dividerColor,
  });

  final Widget master;
  final Widget detail;
  final double minMasterWidth;
  final double minDetailWidth;
  final double dividerThickness;
  final Color? dividerColor;

  @override
  State<ResizableTwoPane> createState() => _ResizableTwoPaneState();
}

class _ResizableTwoPaneState extends State<ResizableTwoPane>
    with SingleTickerProviderStateMixin {
  static const double _minDragRoomDp = 16.0;
  static const double _handleHitWidth = 48.0;
  static const double _handleHitHeight = 72.0;
  static const double _keyboardStepRatio = 0.05;

  late final AnimationController _resetController;
  Animation<double>? _resetAnimation;
  double? _dragRatio;
  bool _dragging = false;
  bool _pressed = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _resetController = AnimationController(
      vsync: this,
      duration: ExpressiveMotion.medium,
    )..addListener(_onResetTick);
  }

  @override
  void dispose() {
    _resetController
      ..removeListener(_onResetTick)
      ..dispose();
    super.dispose();
  }

  void _onResetTick() {
    final Animation<double>? animation = _resetAnimation;
    if (animation == null) return;
    setState(() {
      _dragRatio = animation.value;
    });
  }

  SettingsProvider? _readSettingsOrNull(BuildContext context) {
    try {
      return context.read<SettingsProvider>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  ({double ratio, bool isTV, bool reduceVisualEffects}) _watchSettings(
    BuildContext context,
  ) {
    try {
      return context.select<
        SettingsProvider,
        ({double ratio, bool isTV, bool reduceVisualEffects})
      >(
        (SettingsProvider settings) => (
          ratio: settings.twoPaneSplitRatio,
          isTV: settings.isTV,
          reduceVisualEffects: settings.reduceVisualEffects,
        ),
      );
    } on ProviderNotFoundException {
      return (
        ratio: SettingsProvider.twoPaneSplitRatioDefault,
        isTV: false,
        reduceVisualEffects: false,
      );
    }
  }

  bool _hasVerticalFoldHinge(BuildContext context) {
    final List<DisplayFeature> features = MediaQuery.displayFeaturesOf(context);
    for (final DisplayFeature feature in features) {
      final bool isSeparating =
          feature.type == DisplayFeatureType.hinge ||
          (feature.type == DisplayFeatureType.fold &&
              feature.state == DisplayFeatureState.postureHalfOpened);
      if (isSeparating && feature.bounds.height > feature.bounds.width) {
        return true;
      }
    }
    return false;
  }

  void _commitRatio(double ratio) {
    final SettingsProvider? settings = _readSettingsOrNull(context);
    if (settings != null) {
      settings.twoPaneSplitRatio = ratio;
    }
  }

  void _animateResetToDefault({
    required double currentRatio,
    required double effectiveMin,
    required double effectiveMax,
    required bool reduceMotion,
  }) {
    final double target = SettingsProvider.twoPaneSplitRatioDefault.clamp(
      effectiveMin,
      effectiveMax,
    );
    hapticSelection();
    _resetController.stop();
    if (reduceMotion || (currentRatio - target).abs() < 0.001) {
      setState(() {
        _dragRatio = null;
        _resetAnimation = null;
      });
      _commitRatio(SettingsProvider.twoPaneSplitRatioDefault);
      return;
    }

    _resetAnimation = Tween<double>(begin: currentRatio, end: target).animate(
      CurvedAnimation(
        parent: _resetController,
        curve: ExpressiveMotion.emphasized,
      ),
    );
    _dragRatio = currentRatio;
    _resetController.forward(from: 0).whenCompleteOrCancel(() {
      if (!mounted) return;
      _commitRatio(SettingsProvider.twoPaneSplitRatioDefault);
      setState(() {
        _dragRatio = null;
        _resetAnimation = null;
      });
    });
  }

  void _stepRatio({
    required double currentRatio,
    required double delta,
    required double effectiveMin,
    required double effectiveMax,
  }) {
    final double next = (currentRatio + delta).clamp(
      effectiveMin,
      effectiveMax,
    );
    if ((next - currentRatio).abs() < 0.0005) return;
    hapticSelection();
    _commitRatio(next);
  }

  @override
  Widget build(BuildContext context) {
    final ({double ratio, bool isTV, bool reduceVisualEffects}) settings =
        _watchSettings(context);
    final bool reduceMotion =
        settings.reduceVisualEffects || MediaQuery.disableAnimationsOf(context);
    final bool hasHinge = _hasVerticalFoldHinge(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color resolvedDividerColor =
        widget.dividerColor ?? scheme.outlineVariant.withAlpha(50);
    final bool isRtl = Directionality.of(context) == TextDirection.rtl;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double totalWidth = constraints.maxWidth;
        final double totalHeight = constraints.maxHeight;
        final double usableWidth = math.max(
          0.0,
          totalWidth - widget.dividerThickness,
        );

        final double minRatioByWidth = usableWidth > 0
            ? widget.minMasterWidth / usableWidth
            : 0.0;
        final double maxRatioByWidth = usableWidth > 0
            ? 1.0 - (widget.minDetailWidth / usableWidth)
            : 1.0;
        final double effectiveMin = math.max(
          SettingsProvider.twoPaneSplitRatioMin,
          minRatioByWidth,
        );
        final double effectiveMax = math.min(
          SettingsProvider.twoPaneSplitRatioMax,
          maxRatioByWidth,
        );
        final bool hasDragRoom =
            usableWidth > 0 &&
            effectiveMax > effectiveMin &&
            (effectiveMax - effectiveMin) * usableWidth >= _minDragRoomDp;
        final bool allowDrag = !settings.isTV && !hasHinge && hasDragRoom;

        final double rawRatio = _dragRatio ?? settings.ratio;
        final double clampedRatio = hasDragRoom
            ? rawRatio.clamp(effectiveMin, effectiveMax)
            : SettingsProvider.twoPaneSplitRatioDefault;
        final double masterWidth = usableWidth * clampedRatio;

        final Widget splitRow = Row(
          children: [
            SizedBox(width: masterWidth, child: widget.master),
            VerticalDivider(
              width: widget.dividerThickness,
              thickness: widget.dividerThickness,
              color: resolvedDividerColor,
            ),
            Expanded(child: widget.detail),
          ],
        );

        if (!allowDrag) {
          return splitRow;
        }

        final double seamStart = masterWidth + widget.dividerThickness / 2;
        final double handleStart = (seamStart - _handleHitWidth / 2).clamp(
          0.0,
          math.max(0.0, totalWidth - _handleHitWidth),
        );
        final double handleTop = math.max(
          0.0,
          (totalHeight - _handleHitHeight) / 2,
        );
        final bool active = _dragging || _pressed;

        final double increasedRatio = (clampedRatio + _keyboardStepRatio).clamp(
          effectiveMin,
          effectiveMax,
        );
        final double decreasedRatio = (clampedRatio - _keyboardStepRatio).clamp(
          effectiveMin,
          effectiveMax,
        );

        return Stack(
          fit: StackFit.expand,
          children: [
            splitRow,
            PositionedDirectional(
              start: handleStart,
              top: handleTop,
              width: _handleHitWidth,
              height: _handleHitHeight,
              child: Semantics(
                slider: true,
                label: tr('resizePanesHandle'),
                hint: tr('resizePanesDoubleTapHint'),
                value: '${(clampedRatio * 100).round()}%',
                increasedValue: '${(increasedRatio * 100).round()}%',
                decreasedValue: '${(decreasedRatio * 100).round()}%',
                onIncrease: () => _stepRatio(
                  currentRatio: clampedRatio,
                  delta: _keyboardStepRatio,
                  effectiveMin: effectiveMin,
                  effectiveMax: effectiveMax,
                ),
                onDecrease: () => _stepRatio(
                  currentRatio: clampedRatio,
                  delta: -_keyboardStepRatio,
                  effectiveMin: effectiveMin,
                  effectiveMax: effectiveMax,
                ),
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeLeftRight,
                  onEnter: (_) => setState(() => _hovered = true),
                  onExit: (_) => setState(() => _hovered = false),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (_) => setState(() => _pressed = true),
                    onTapUp: (_) => setState(() => _pressed = false),
                    onTapCancel: () => setState(() => _pressed = false),
                    onDoubleTap: () {
                      setState(() => _pressed = false);
                      _animateResetToDefault(
                        currentRatio: clampedRatio,
                        effectiveMin: effectiveMin,
                        effectiveMax: effectiveMax,
                        reduceMotion: reduceMotion,
                      );
                    },
                    onHorizontalDragStart: (_) {
                      _resetController.stop();
                      hapticSelection();
                      setState(() {
                        _dragging = true;
                        _pressed = false;
                        _resetAnimation = null;
                        _dragRatio = clampedRatio;
                      });
                    },
                    onHorizontalDragUpdate: (DragUpdateDetails details) {
                      if (usableWidth <= 0) return;
                      final double signedDelta = isRtl
                          ? -details.delta.dx
                          : details.delta.dx;
                      final double current = _dragRatio ?? clampedRatio;
                      final double next = (current + signedDelta / usableWidth)
                          .clamp(effectiveMin, effectiveMax);
                      if ((next - current).abs() > 0.0001) {
                        setState(() => _dragRatio = next);
                      }
                    },
                    onHorizontalDragEnd: (_) {
                      final double? committed = _dragRatio;
                      setState(() {
                        _dragging = false;
                        _pressed = false;
                        _dragRatio = null;
                      });
                      if (committed != null) {
                        _commitRatio(committed);
                      }
                    },
                    onHorizontalDragCancel: () {
                      final double? committed = _dragRatio;
                      setState(() {
                        _dragging = false;
                        _pressed = false;
                        _dragRatio = null;
                      });
                      if (committed != null) {
                        _commitRatio(committed);
                      }
                    },
                    child: Center(
                      child: AnimatedContainer(
                        duration: reduceMotion
                            ? Duration.zero
                            : ExpressiveMotion.short,
                        curve: ExpressiveMotion.emphasized,
                        width: active ? 12.0 : (_hovered ? 6.0 : 4.0),
                        height: active ? 52.0 : 48.0,
                        decoration: BoxDecoration(
                          color: active
                              ? scheme.primary
                              : scheme.primary.withValues(
                                  alpha: _hovered ? 0.55 : 0.28,
                                ),
                          borderRadius: BorderRadius.circular(
                            active ? 12.0 : 4.0,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
