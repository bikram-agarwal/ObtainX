import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class AppSmoothRoundedSurface extends StatelessWidget {
  const AppSmoothRoundedSurface({
    super.key,
    required this.child,
    required this.backgroundColor,
    this.borderColor,
    this.borderWidth = 1,
    this.borderRadius = 8,
    this.padding = EdgeInsets.zero,
    this.boxShadow = const [],
    this.clipContent = false,
    this.liquidGlass = false,
    this.glassReflection = false,
    this.onTap,
    this.tooltip,
  });

  final Widget child;
  final Color backgroundColor;
  final Color? borderColor;
  final double borderWidth;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final List<BoxShadow> boxShadow;

  /// Clip children to the rounded shape. Only needed when a child paints to the
  /// edge (e.g. a full-bleed header stripe) and would otherwise poke past the
  /// corners. Left off by default: the painted fill below already defines a
  /// smooth corner, and a saveLayer per surface is wasteful for the common case
  /// (chips, plain cards) — which is also where clipping hurt, see [build].
  final bool clipContent;

  /// Paints an opaque tinted gradient with a subtle outline.
  final bool liquidGlass;

  /// Lights one corner of the glass fill and outline.
  final bool glassReflection;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(borderRadius);
    final ColorScheme? glassScheme = liquidGlass
        ? Theme.of(context).colorScheme
        : null;
    final Color fillColor = glassScheme == null
        ? backgroundColor
        : Color.lerp(
            glassScheme.surface,
            backgroundColor,
            backgroundColor.a * 0.90,
          )!.withValues(alpha: 1.0);
    final bool isDark = glassScheme?.brightness == Brightness.dark;
    const Alignment reflectionCenter = Alignment(-0.92, -1.26);
    final Gradient? fillGradient;
    if (glassScheme == null) {
      fillGradient = null;
    } else if (glassReflection) {
      fillGradient = RadialGradient(
        center: reflectionCenter,
        radius: 1.65,
        stops: const [0, 0.55, 1],
        colors: [
          Color.lerp(fillColor, Colors.white, isDark ? 0.22 : 0.62)!,
          Color.lerp(fillColor, Colors.white, isDark ? 0.06 : 0.18)!,
          fillColor,
        ],
      );
    } else {
      fillGradient = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color.lerp(
            fillColor,
            glassScheme.primary,
            isDark ? 0.14 : 0.08,
          )!.withValues(alpha: 1.0),
          fillColor,
        ],
      );
    }
    final Color? outlineColor = glassScheme == null
        ? borderColor
        : glassScheme.outlineVariant.withValues(alpha: 0.60);
    final Gradient? outlineGradient = glassScheme != null && glassReflection
        ? RadialGradient(
            center: reflectionCenter,
            radius: 1.20,
            colors: [
              Colors.white.withValues(alpha: isDark ? 0.50 : 0.87),
              outlineColor!,
            ],
          )
        : null;
    Widget interactive = Material(
      type: MaterialType.transparency,
      child: InkWell(
        customBorder: RoundedRectangleBorder(borderRadius: radius),
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
    if (clipContent) {
      // Deliberately antiAliasWithSaveLayer, NOT Clip.antiAlias: the latter
      // clips with MSAA coverage that visibly stair-steps on curved corners at
      // low DPR under Impeller (the jagged-corner bug). saveLayer compositing
      // keeps the clipped corner analytically anti-aliased.
      interactive = ClipRRect(
        borderRadius: radius,
        clipBehavior: Clip.antiAliasWithSaveLayer,
        child: interactive,
      );
    }
    // Fill + border are PAINTED with analytic anti-aliasing so the visible
    // corner is smooth. (Producing the corner via a plain ClipRRect instead —
    // as an earlier revision did — is exactly what made corners look jagged.)
    // The fill is painted BEHIND the child and the border ON TOP of it
    // (foregroundPainter), so a full-bleed child such as a header stripe does
    // not paint over the border — the border still frames the whole surface.
    Widget current = CustomPaint(
      painter: _SmoothRoundedFillPainter(
        backgroundColor: fillColor,
        borderRadius: borderRadius,
        fillGradient: fillGradient,
      ),
      foregroundPainter:
          outlineColor != null &&
              outlineColor != Colors.transparent &&
              borderWidth > 0
          ? _SmoothRoundedBorderPainter(
              borderColor: outlineColor,
              borderWidth: borderWidth,
              borderRadius: borderRadius,
              borderGradient: outlineGradient,
            )
          : null,
      child: interactive,
    );
    if (boxShadow.isNotEmpty) {
      current = DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: boxShadow),
        child: current,
      );
    }
    if (tooltip != null && tooltip!.isNotEmpty) {
      current = Tooltip(message: tooltip!, child: current);
    }
    return current;
  }
}

class _SmoothRoundedFillPainter extends CustomPainter {
  const _SmoothRoundedFillPainter({
    required this.backgroundColor,
    required this.borderRadius,
    required this.fillGradient,
  });

  final Color backgroundColor;
  final double borderRadius;
  final Gradient? fillGradient;

  @override
  void paint(Canvas canvas, Size size) {
    final double effectiveRadius = math.min(
      borderRadius,
      size.shortestSide / 2,
    );
    final RRect background = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(effectiveRadius),
    );
    final Paint fillPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.fill
      ..color = backgroundColor;
    if (fillGradient != null) {
      fillPaint.shader = fillGradient!.createShader(background.outerRect);
    }
    canvas.drawRRect(background, fillPaint);
  }

  @override
  bool shouldRepaint(covariant _SmoothRoundedFillPainter oldDelegate) {
    return oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.fillGradient != fillGradient;
  }
}

class _SmoothRoundedBorderPainter extends CustomPainter {
  const _SmoothRoundedBorderPainter({
    required this.borderColor,
    required this.borderWidth,
    required this.borderRadius,
    required this.borderGradient,
  });

  final Color borderColor;
  final double borderWidth;
  final double borderRadius;
  final Gradient? borderGradient;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide <= borderWidth) return;
    final double effectiveRadius = math.min(
      borderRadius,
      size.shortestSide / 2,
    );
    final double inset = borderWidth / 2;
    final RRect border = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        inset,
        inset,
        size.width - borderWidth,
        size.height - borderWidth,
      ),
      Radius.circular(math.max(0, effectiveRadius - inset)),
    );
    final Paint borderPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = borderWidth
      ..color = borderGradient == null ? borderColor : Colors.white;
    if (borderGradient != null) {
      borderPaint.shader = borderGradient!.createShader(border.outerRect);
    }
    canvas.drawRRect(border, borderPaint);
  }

  @override
  bool shouldRepaint(covariant _SmoothRoundedBorderPainter oldDelegate) {
    return oldDelegate.borderColor != borderColor ||
        oldDelegate.borderWidth != borderWidth ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.borderGradient != borderGradient;
  }
}
