import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/liquid_glass_surface.dart';
import 'package:obtainium/providers/settings_provider.dart'
    show hapticSelection;
import 'package:obtainium/theme.dart';

/// Descriptor for a single tab inside [LiquidGlassNavPill].
class LiquidGlassNavItem {
  const LiquidGlassNavItem({
    required this.label,
    required this.icon,
    this.badgeCount = 0,
  });

  final String label;
  final IconData icon;
  final int badgeCount;
}

/// Liquid Glass floating navigation pill mirroring FilePipe & Remember's
/// `LiquidGlassNavPill`:
///
/// - Tap any tab to glide smoothly with M3 Expressive emphasized motion.
/// - Drag horizontally across the pill to scrub continuously across tabs with
///   haptic feedback on tab boundaries.
/// - While pressed, dragged, or sliding, the active pill scales up (`1.08x`)
///   and activates a live refractive glass lens; at rest it paints a lightweight
///   frosted gradient pill with a top-lit specular rim.
class LiquidGlassNavPill extends StatefulWidget {
  const LiquidGlassNavPill({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onItemSelected,
    this.axis = Axis.horizontal,
  });

  final List<LiquidGlassNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onItemSelected;
  final Axis axis;

  @override
  State<LiquidGlassNavPill> createState() => _LiquidGlassNavPillState();
}

class _LiquidGlassNavPillState extends State<LiquidGlassNavPill>
    with TickerProviderStateMixin {
  static const double _barHeight = 62.0;
  static const double _trackPadding = 5.0;
  static const double _slotWidth = 72.0;
  static const double _thumbHeight = _barHeight - _trackPadding * 2;
  static const double _railWidth = 68.0;
  static const double _railTrackPadding = 4.0;
  static const double _railThumbWidth = _railWidth - _railTrackPadding * 2;
  static const double _railThumbHeight = 62.0;
  static const double _railMinThumbHeight = 48.0;
  static const double _railMaxSlotGap = 14.0;
  static const double _overscrollFraction = 0.12;

  late final AnimationController _slideController;
  late final AnimationController _thumbScaleController;
  late double _indicatorFraction;
  double _slideStartFraction = 0.0;
  double _slideEndFraction = 0.0;

  bool _isPressed = false;
  bool _isDragging = false;
  int _lastTickedTabIndex = 0;

  @override
  void initState() {
    super.initState();
    _indicatorFraction = _clampedSelectedIndex.toDouble();
    _lastTickedTabIndex = _clampedSelectedIndex;

    _slideController = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    )..addListener(_onSlideTick);

    _thumbScaleController = AnimationController(
      duration: ExpressiveMotion.short,
      vsync: this,
    );
  }

  int get _clampedSelectedIndex {
    if (widget.items.isEmpty) return 0;
    return widget.selectedIndex.clamp(0, widget.items.length - 1);
  }

  @override
  void didUpdateWidget(covariant LiquidGlassNavPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isDragging && oldWidget.selectedIndex != widget.selectedIndex) {
      _animateIndicatorTo(_clampedSelectedIndex.toDouble());
    }
  }

  void _onSlideTick() {
    final double curvedT = ExpressiveMotion.emphasized.transform(
      _slideController.value,
    );
    setState(() {
      _indicatorFraction =
          _slideStartFraction +
          (_slideEndFraction - _slideStartFraction) * curvedT;
    });
  }

  void _animateIndicatorTo(double target) {
    _slideStartFraction = _indicatorFraction;
    _slideEndFraction = target;
    if ((_slideEndFraction - _slideStartFraction).abs() < 0.001) {
      _slideController.stop();
      setState(() {
        _indicatorFraction = target;
      });
      return;
    }
    _slideController.forward(from: 0.0);
  }

  void _updateThumbInflation() {
    if (_isPressed || _isDragging) {
      _thumbScaleController.forward();
    } else {
      _thumbScaleController.reverse();
    }
  }

  double _positionToFraction(
    double localExtent,
    double trackExtent,
    double thumbMainExtent,
    double slotStride,
    bool reverse,
  ) {
    final double directional = reverse
        ? trackExtent - localExtent
        : localExtent;
    return (directional - thumbMainExtent * 0.5) / slotStride;
  }

  int _positionToTabIndex(
    double localExtent,
    double trackExtent,
    double thumbMainExtent,
    double slotStride,
    bool reverse,
  ) {
    final int tabCount = widget.items.length;
    return _positionToFraction(
      localExtent,
      trackExtent,
      thumbMainExtent,
      slotStride,
      reverse,
    ).round().clamp(0, tabCount - 1);
  }

  void _handleDragStart(
    DragStartDetails details,
    double trackExtent,
    double thumbMainExtent,
    double slotStride,
    bool reverse,
  ) {
    _slideController.stop();
    setState(() {
      _isPressed = true;
      _isDragging = true;
      _lastTickedTabIndex = _clampedSelectedIndex;
    });
    _updateThumbInflation();
    final double pos = widget.axis == Axis.vertical
        ? details.localPosition.dy
        : details.localPosition.dx;
    _scrubTo(pos, trackExtent, thumbMainExtent, slotStride, reverse);
  }

  void _handleDragUpdate(
    DragUpdateDetails details,
    double trackExtent,
    double thumbMainExtent,
    double slotStride,
    bool reverse,
  ) {
    final double pos = widget.axis == Axis.vertical
        ? details.localPosition.dy
        : details.localPosition.dx;
    _scrubTo(pos, trackExtent, thumbMainExtent, slotStride, reverse);
  }

  void _scrubTo(
    double localExtent,
    double trackExtent,
    double thumbMainExtent,
    double slotStride,
    bool reverse,
  ) {
    final int tabCount = widget.items.length;
    final double maxIndex = (tabCount - 1).toDouble();
    final double rawFraction = _positionToFraction(
      localExtent,
      trackExtent,
      thumbMainExtent,
      slotStride,
      reverse,
    );
    final double clampedFraction = rawFraction.clamp(
      -_overscrollFraction,
      maxIndex + _overscrollFraction,
    );
    final int hoveredTabIndex = rawFraction.round().clamp(0, tabCount - 1);
    if (hoveredTabIndex != _lastTickedTabIndex) {
      _lastTickedTabIndex = hoveredTabIndex;
      hapticSelection();
    }
    setState(() {
      _indicatorFraction = clampedFraction;
    });
  }

  void _handleDragEnd() {
    final int tabCount = widget.items.length;
    final int targetIndex = _indicatorFraction.round().clamp(0, tabCount - 1);
    setState(() {
      _isPressed = false;
      _isDragging = false;
    });
    _updateThumbInflation();
    _animateIndicatorTo(targetIndex.toDouble());
    if (targetIndex != _clampedSelectedIndex) {
      widget.onItemSelected(targetIndex);
    }
  }

  void _handleTapDown(TapDownDetails details) {
    setState(() {
      _isPressed = true;
    });
    _updateThumbInflation();
  }

  void _handleTapUp(
    TapUpDetails details,
    double trackExtent,
    double thumbMainExtent,
    double slotStride,
    bool reverse,
  ) {
    final double pos = widget.axis == Axis.vertical
        ? details.localPosition.dy
        : details.localPosition.dx;
    final int targetIndex = _positionToTabIndex(
      pos,
      trackExtent,
      thumbMainExtent,
      slotStride,
      reverse,
    );
    setState(() {
      _isPressed = false;
    });
    _updateThumbInflation();
    hapticSelection();
    _animateIndicatorTo(targetIndex.toDouble());
    if (targetIndex != _clampedSelectedIndex) {
      widget.onItemSelected(targetIndex);
    }
  }

  void _handleTapCancel() {
    if (!_isDragging && _isPressed) {
      setState(() {
        _isPressed = false;
      });
      _updateThumbInflation();
    }
  }

  @override
  void dispose() {
    _slideController.removeListener(_onSlideTick);
    _slideController.dispose();
    _thumbScaleController.dispose();
    super.dispose();
  }

  Widget _buildPill(
    BuildContext context, {
    required bool isVertical,
    required double thumbMainExtent,
    required double slotGap,
  }) {
    final int tabCount = widget.items.length;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isDark = scheme.brightness == Brightness.dark;
    final bool reverse =
        !isVertical && Directionality.of(context) == TextDirection.rtl;

    final double maxIndex = (tabCount - 1).toDouble();
    final double trackPadding = isVertical ? _railTrackPadding : _trackPadding;
    final double slotStride = thumbMainExtent + slotGap;
    final double trackMainExtent =
        thumbMainExtent * tabCount + slotGap * (tabCount - 1);
    final double trackWidth = isVertical ? _railThumbWidth : trackMainExtent;
    final double trackHeight = isVertical ? trackMainExtent : _thumbHeight;
    final double thumbWidth = isVertical ? _railThumbWidth : thumbMainExtent;
    final double thumbHeight = isVertical ? thumbMainExtent : _thumbHeight;
    final double visualFraction = reverse
        ? maxIndex - _indicatorFraction
        : _indicatorFraction;
    final double indicatorOffsetMain = visualFraction * slotStride;
    final int highlightedIndex = _indicatorFraction.round().clamp(
      0,
      tabCount - 1,
    );

    final bool isSliding =
        (_indicatorFraction - _clampedSelectedIndex).abs() > 0.02;
    final bool isGlassLensActive = _isDragging || _isPressed || isSliding;

    final Color activeTintBase = scheme.primaryContainer;
    final LinearGradient thumbFillGradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[
        Color.alphaBlend(
          Colors.white.withValues(
            alpha: isGlassLensActive
                ? (isDark ? 0.22 : 0.42)
                : (isDark ? 0.12 : 0.24),
          ),
          activeTintBase.withValues(
            alpha: isGlassLensActive
                ? (isDark ? 0.32 : 0.44)
                : (isDark ? 0.44 : 0.58),
          ),
        ),
        activeTintBase.withValues(
          alpha: isGlassLensActive
              ? (isDark ? 0.18 : 0.30)
              : (isDark ? 0.28 : 0.42),
        ),
      ],
    );
    final LinearGradient rimGradient = liquidGlassRimGradient(scheme);
    final List<Widget> tabCells = <Widget>[];
    for (int index = 0; index < tabCount; index++) {
      final LiquidGlassNavItem item = widget.items[index];
      final bool isHighlighted = highlightedIndex == index;
      final Color contentColor = isHighlighted
          ? scheme.onPrimaryContainer
          : scheme.onSurface.withValues(alpha: isDark ? 0.80 : 0.74);
      final Widget iconWidget = item.badgeCount > 0
          ? Badge(
              label: Text(item.badgeCount.toString()),
              child: Icon(item.icon, size: 21, color: contentColor),
            )
          : Icon(item.icon, size: 21, color: contentColor);
      final Widget cell = Semantics(
        button: true,
        selected: _clampedSelectedIndex == index,
        label: item.label,
        onTap: () => widget.onItemSelected(index),
        child: SizedBox(
          width: thumbWidth,
          height: thumbHeight,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              iconWidget,
              const SizedBox(height: 2),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: isVertical ? 2 : 4),
                child: Text(
                  item.label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontWeight: isHighlighted
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: contentColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      tabCells.add(isVertical ? cell : Expanded(child: cell));
      if (isVertical && slotGap > 0 && index < tabCount - 1) {
        tabCells.add(SizedBox(height: slotGap));
      }
    }

    return LiquidGlassSurface(
      shape: const StadiumBorder(),
      borderRadius: BorderRadius.circular(
        (isVertical ? _railWidth : _barHeight) * 0.5,
      ),
      tintColor: liquidGlassNavPillTint(scheme),
      // Low sigma (~3.0) matches Remember/FilePipe's 6dp blur radius so cards,
      // pills, and text behind the bar remain clearly recognizable through the glass.
      blurRadius: 3.0,
      rimWidth: 1.0,
      child: SizedBox(
        width: isVertical ? _railWidth : null,
        height: isVertical ? null : _barHeight,
        child: Padding(
          padding: EdgeInsets.all(trackPadding),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: _handleTapDown,
            onTapUp: (TapUpDetails details) => _handleTapUp(
              details,
              trackMainExtent,
              thumbMainExtent,
              slotStride,
              reverse,
            ),
            onTapCancel: _handleTapCancel,
            onHorizontalDragStart: isVertical
                ? null
                : (DragStartDetails details) => _handleDragStart(
                    details,
                    trackMainExtent,
                    thumbMainExtent,
                    slotStride,
                    reverse,
                  ),
            onHorizontalDragUpdate: isVertical
                ? null
                : (DragUpdateDetails details) => _handleDragUpdate(
                    details,
                    trackMainExtent,
                    thumbMainExtent,
                    slotStride,
                    reverse,
                  ),
            onHorizontalDragEnd: isVertical ? null : (_) => _handleDragEnd(),
            onHorizontalDragCancel: isVertical ? null : _handleDragEnd,
            onVerticalDragStart: isVertical
                ? (DragStartDetails details) => _handleDragStart(
                    details,
                    trackMainExtent,
                    thumbMainExtent,
                    slotStride,
                    reverse,
                  )
                : null,
            onVerticalDragUpdate: isVertical
                ? (DragUpdateDetails details) => _handleDragUpdate(
                    details,
                    trackMainExtent,
                    thumbMainExtent,
                    slotStride,
                    reverse,
                  )
                : null,
            onVerticalDragEnd: isVertical ? (_) => _handleDragEnd() : null,
            onVerticalDragCancel: isVertical ? _handleDragEnd : null,
            child: SizedBox(
              width: trackWidth,
              height: trackHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  // Sliding active highlight pill; inflates into a live
                  // refractive glass lens while pressed, dragged, or sliding.
                  Positioned(
                    left: isVertical ? 0 : indicatorOffsetMain,
                    top: isVertical ? indicatorOffsetMain : 0,
                    width: thumbWidth,
                    height: thumbHeight,
                    child: AnimatedBuilder(
                      animation: _thumbScaleController,
                      builder: (BuildContext context, Widget? child) {
                        final double scale =
                            1.0 +
                            0.08 *
                                ExpressiveMotion.emphasized.transform(
                                  _thumbScaleController.value,
                                );
                        return Transform.scale(scale: scale, child: child);
                      },
                      child: CustomPaint(
                        foregroundPainter: _PillRimBorderPainter(
                          gradient: rimGradient,
                          strokeWidth: isGlassLensActive ? 1.5 : 1.0,
                        ),
                        child: AnimatedContainer(
                          duration: ExpressiveMotion.short,
                          decoration: ShapeDecoration(
                            shape: const StadiumBorder(),
                            gradient: thumbFillGradient,
                            shadows: isGlassLensActive
                                ? <BoxShadow>[
                                    BoxShadow(
                                      color: Colors.white.withValues(
                                        alpha: isDark ? 0.16 : 0.36,
                                      ),
                                      blurRadius: 8,
                                      spreadRadius: -1,
                                    ),
                                  ]
                                : const <BoxShadow>[],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (isVertical)
                    Column(mainAxisSize: MainAxisSize.min, children: tabCells)
                  else
                    Row(children: tabCells),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int tabCount = widget.items.length;
    if (tabCount == 0) return const SizedBox.shrink();

    if (widget.axis != Axis.vertical) {
      return _buildPill(
        context,
        isVertical: false,
        thumbMainExtent: _slotWidth,
        slotGap: 0.0,
      );
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        double thumbHeight = _railThumbHeight;
        double slotGap = tabCount > 1 ? _railMaxSlotGap : 0.0;
        if (constraints.maxHeight.isFinite) {
          final double availableTrack =
              (constraints.maxHeight - _railTrackPadding * 2).clamp(
                0.0,
                double.infinity,
              );
          if (tabCount > 1) {
            final double maxFittingGap =
                (availableTrack - tabCount * _railThumbHeight) / (tabCount - 1);
            if (maxFittingGap >= 0.0) {
              slotGap = maxFittingGap.clamp(0.0, _railMaxSlotGap);
            } else {
              slotGap = 0.0;
              thumbHeight = (availableTrack / tabCount).clamp(
                _railMinThumbHeight,
                _railThumbHeight,
              );
            }
          } else if (availableTrack < _railThumbHeight) {
            thumbHeight = availableTrack.clamp(
              _railMinThumbHeight,
              _railThumbHeight,
            );
          }
        }
        return _buildPill(
          context,
          isVertical: true,
          thumbMainExtent: thumbHeight,
          slotGap: slotGap,
        );
      },
    );
  }
}

class _PillRimBorderPainter extends CustomPainter {
  const _PillRimBorderPainter({required this.gradient, this.strokeWidth = 1.0});

  final LinearGradient gradient;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect bounds = Offset.zero & size;
    final RRect pill = RRect.fromRectAndRadius(
      bounds.deflate(strokeWidth * 0.5),
      Radius.circular(size.shortestSide * 0.5),
    );
    final Paint paint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = gradient.createShader(bounds);
    canvas.drawRRect(pill, paint);
  }

  @override
  bool shouldRepaint(covariant _PillRimBorderPainter oldDelegate) {
    return oldDelegate.gradient != gradient ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
