import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/liquid_glass_surface.dart';
import 'package:obtainium/providers/settings_provider.dart' show hapticSelection;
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
  });

  final List<LiquidGlassNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onItemSelected;

  @override
  State<LiquidGlassNavPill> createState() => _LiquidGlassNavPillState();
}

class _LiquidGlassNavPillState extends State<LiquidGlassNavPill>
    with TickerProviderStateMixin {
  static const double _barHeight = 62.0;
  static const double _trackPadding = 5.0;
  static const double _slotWidth = 72.0;
  static const double _thumbHeight = _barHeight - _trackPadding * 2;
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

  double _positionToFraction(double localX, double trackWidth, bool isRtl) {
    final int tabCount = widget.items.length;
    final double slotWidth = trackWidth / tabCount;
    final double directionalX = isRtl ? trackWidth - localX : localX;
    return (directionalX - slotWidth * 0.5) / slotWidth;
  }

  int _positionToTabIndex(double localX, double trackWidth, bool isRtl) {
    final int tabCount = widget.items.length;
    final double slotWidth = trackWidth / tabCount;
    final double directionalX = isRtl ? trackWidth - localX : localX;
    return (directionalX / slotWidth).floor().clamp(0, tabCount - 1);
  }

  void _handleDragStart(
    DragStartDetails details,
    double trackWidth,
    bool isRtl,
  ) {
    _slideController.stop();
    setState(() {
      _isPressed = true;
      _isDragging = true;
      _lastTickedTabIndex = _clampedSelectedIndex;
    });
    _updateThumbInflation();
    _scrubTo(details.localPosition.dx, trackWidth, isRtl);
  }

  void _handleDragUpdate(
    DragUpdateDetails details,
    double trackWidth,
    bool isRtl,
  ) {
    _scrubTo(details.localPosition.dx, trackWidth, isRtl);
  }

  void _scrubTo(double localX, double trackWidth, bool isRtl) {
    final int tabCount = widget.items.length;
    final double maxIndex = (tabCount - 1).toDouble();
    final double rawFraction = _positionToFraction(localX, trackWidth, isRtl);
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

  void _handleTapUp(TapUpDetails details, double trackWidth, bool isRtl) {
    final int targetIndex = _positionToTabIndex(
      details.localPosition.dx,
      trackWidth,
      isRtl,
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

  @override
  Widget build(BuildContext context) {
    final int tabCount = widget.items.length;
    if (tabCount == 0) return const SizedBox.shrink();

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isDark = scheme.brightness == Brightness.dark;
    final bool isRtl = Directionality.of(context) == TextDirection.rtl;

    final double maxIndex = (tabCount - 1).toDouble();
    final double trackWidth = _slotWidth * tabCount;
    final double visualFraction = isRtl
        ? maxIndex - _indicatorFraction
        : _indicatorFraction;
    final double indicatorOffsetX = visualFraction * _slotWidth;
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

    return LiquidGlassSurface(
      shape: const StadiumBorder(),
      borderRadius: BorderRadius.circular(_barHeight * 0.5),
      tintColor: liquidGlassNavPillTint(scheme),
      // Low sigma (~3.0) matches Remember/FilePipe's 6dp blur radius so cards,
      // pills, and text behind the bar remain clearly recognizable through the glass.
      blurRadius: 3.0,
      rimWidth: 1.0,
      child: SizedBox(
        height: _barHeight,
        child: Padding(
          padding: const EdgeInsets.all(_trackPadding),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: _handleTapDown,
            onTapUp: (TapUpDetails details) =>
                _handleTapUp(details, trackWidth, isRtl),
            onTapCancel: _handleTapCancel,
            onHorizontalDragStart: (DragStartDetails details) =>
                _handleDragStart(details, trackWidth, isRtl),
            onHorizontalDragUpdate: (DragUpdateDetails details) =>
                _handleDragUpdate(details, trackWidth, isRtl),
            onHorizontalDragEnd: (_) => _handleDragEnd(),
            onHorizontalDragCancel: _handleDragEnd,
            child: SizedBox(
              width: trackWidth,
              height: _thumbHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  // Sliding active highlight pill; inflates into a live
                  // refractive glass lens while pressed, dragged, or sliding.
                  Positioned(
                    left: indicatorOffsetX,
                    top: 0,
                    width: _slotWidth,
                    height: _thumbHeight,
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
                  Row(
                    children: List<Widget>.generate(tabCount, (int index) {
                      final LiquidGlassNavItem item = widget.items[index];
                      final bool isHighlighted = highlightedIndex == index;
                      final Color contentColor = isHighlighted
                          ? scheme.onPrimaryContainer
                          : scheme.onSurface.withValues(
                              alpha: isDark ? 0.80 : 0.74,
                            );
                      final Widget iconWidget = item.badgeCount > 0
                          ? Badge(
                              label: Text(item.badgeCount.toString()),
                              child: Icon(
                                item.icon,
                                size: 21,
                                color: contentColor,
                              ),
                            )
                          : Icon(item.icon, size: 21, color: contentColor);
                      return Expanded(
                        child: Semantics(
                          button: true,
                          selected: _clampedSelectedIndex == index,
                          label: item.label,
                          onTap: () => widget.onItemSelected(index),
                          child: SizedBox(
                            height: _thumbHeight,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: <Widget>[
                                iconWidget,
                                const SizedBox(height: 2),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  child: Text(
                                    item.label,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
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
                        ),
                      );
                    }),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PillRimBorderPainter extends CustomPainter {
  const _PillRimBorderPainter({
    required this.gradient,
    this.strokeWidth = 1.0,
  });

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
