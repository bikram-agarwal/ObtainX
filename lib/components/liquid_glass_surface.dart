import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/theme.dart';
import 'package:provider/provider.dart';

/// Subscribes to [SettingsProvider.liquidGlassEnabled], safely returning
/// `false` when no [SettingsProvider] is mounted (e.g., isolated widget tests).
bool watchLiquidGlassEnabled(BuildContext context) {
  try {
    return context.select<SettingsProvider, bool>(
      (SettingsProvider settings) => settings.liquidGlassEnabled,
    );
  } on ProviderNotFoundException {
    return false;
  }
}

/// Reads [SettingsProvider.liquidGlassEnabled] without subscribing, safely
/// returning `false` when no [SettingsProvider] is mounted.
bool readLiquidGlassEnabled(BuildContext context) {
  try {
    return context.read<SettingsProvider>().liquidGlassEnabled;
  } on ProviderNotFoundException {
    return false;
  }
}

/// Clear, lightly-tinted Liquid Glass fill for floating nav pills so shapes,
/// text, and dividers behind the pill remain recognizable through the glass
/// (matching Remember/FilePipe's `blurRadius = 6.dp` look).
Color liquidGlassNavPillTint(ColorScheme scheme, {Color? baseColor}) {
  final bool isDark = scheme.brightness == Brightness.dark;
  final Color base = baseColor ?? scheme.surfaceContainerHigh;
  return base.withValues(alpha: isDark ? 0.16 : 0.26);
}

/// Frosted Liquid Glass tint for floating menus, bars, and toasts.
/// Slightly denser than the nav pill so foreground menu text stays effortlessly
/// readable over busy cards while underlying colors and shapes glow through.
Color defaultLiquidGlassTint(ColorScheme scheme, {Color? baseColor}) {
  final bool isDark = scheme.brightness == Brightness.dark;
  final Color base = baseColor ?? scheme.surfaceContainerHigh;
  return base.withValues(alpha: isDark ? 0.34 : 0.46);
}

/// Denser frosted Liquid Glass tint for full-width sheets and dialogs holding
/// forms, pickers, and body text.
Color liquidGlassSheetTint(ColorScheme scheme, {Color? baseColor}) {
  final bool isDark = scheme.brightness == Brightness.dark;
  final Color base = baseColor ?? scheme.surfaceContainerLow;
  return base.withValues(alpha: isDark ? 0.56 : 0.66);
}

/// Translucent glass tint for floating action buttons so their accent color
/// stays legible while letting icons and colors behind the FAB shine through.
Color liquidGlassFabTint(ColorScheme scheme, {required Color baseColor}) {
  final bool isDark = scheme.brightness == Brightness.dark;
  return baseColor.withValues(alpha: isDark ? 0.36 : 0.46);
}

/// Translucent container fill used for surfaces where a BackdropFilter cannot
/// be wrapped directly (e.g. theme-level Tooltip defaults).
Color liquidGlassFallbackColor(ColorScheme scheme, {Color? baseColor}) {
  final bool isDark = scheme.brightness == Brightness.dark;
  final Color base = baseColor ?? scheme.surfaceContainerHigh;
  return base.withValues(alpha: isDark ? 0.86 : 0.90);
}

/// Uniform top-lit vertical specular rim gradient matching FilePipe/Remember's
/// `liquidGlassRimBorder` (`Brush.verticalGradient`). Keeps the highlight even
/// across the full top edge without creating asymmetric corner hotspots on wide
/// sheets or dialogs.
LinearGradient liquidGlassRimGradient(ColorScheme scheme) {
  final bool isDark = scheme.brightness == Brightness.dark;
  final Color topHighlight = isDark
      ? Colors.white.withValues(alpha: 0.36)
      : Colors.white.withValues(alpha: 0.80);
  final Color bottomEdge = isDark
      ? Colors.white.withValues(alpha: 0.08)
      : scheme.outlineVariant.withValues(alpha: 0.34);
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[topHighlight, bottomEdge],
  );
}

/// Renders an artifact-free frosted Liquid Glass surface behind [child].
///
/// Uses Impeller's native [BackdropFilter] with [ui.ImageFilter.blur] so the
/// glass always samples the exact pixels directly behind it with zero
/// coordinate drift or texture corruption on fractional-DPR Android devices,
/// layered with balanced curved-glass lighting:
///
/// - Smooth frosted backdrop blur + translucent theme tint
/// - Subtle top-lit dome gradient
/// - Outer floating shadow + crisp contour + even top-to-bottom specular rim
class LiquidGlassSurface extends StatelessWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(AppRadii.large)),
    this.shape,
    this.tintColor,
    this.blurRadius = 12.0,
    this.blurBackdrop = true,
    this.rimWidth = 1.0,
    this.showShadow = true,
    this.enabled = true,
  });

  final Widget child;
  final BorderRadius borderRadius;

  /// Optional custom [ShapeBorder] (e.g., [StadiumBorder] or
  /// [RoundedSuperellipseBorder]). Defaults to a [RoundedSuperellipseBorder]
  /// with [borderRadius] to match ObtainX's M3 Expressive geometry.
  final ShapeBorder? shape;
  final Color? tintColor;
  final double blurRadius;

  /// Keeps the glass finish while bypassing the backdrop filter when disabled.
  final bool blurBackdrop;
  final double rimWidth;
  final bool showShadow;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isDark = scheme.brightness == Brightness.dark;
    final ShapeBorder resolvedShape =
        shape ?? RoundedSuperellipseBorder(borderRadius: borderRadius);
    final Color resolvedTint = tintColor ?? defaultLiquidGlassTint(scheme);
    final double sigma = blurRadius.clamp(0.5, 40.0);
    final TextDirection? textDirection = Directionality.maybeOf(context);

    // Whisper-subtle vertical dome gradient simulating light across curved
    // glass without washing out the clarity of content behind the surface.
    final LinearGradient glassBodyGradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: const <double>[0.0, 0.28, 0.82, 1.0],
      colors: <Color>[
        Color.alphaBlend(
          Colors.white.withValues(alpha: isDark ? 0.06 : 0.20),
          resolvedTint,
        ),
        resolvedTint,
        Color.alphaBlend(
          Colors.black.withValues(alpha: isDark ? 0.04 : 0.01),
          resolvedTint,
        ),
        Color.alphaBlend(
          Colors.white.withValues(alpha: isDark ? 0.04 : 0.10),
          resolvedTint,
        ),
      ],
    );

    final Widget glassBody = RepaintBoundary(
      child: CustomPaint(
        foregroundPainter: _LiquidGlassRimPainter(
          shape: resolvedShape,
          rimGradient: liquidGlassRimGradient(scheme),
          contourColor: Colors.black.withValues(alpha: isDark ? 0.36 : 0.14),
          rimWidth: rimWidth,
          textDirection: textDirection,
        ),
        child: ClipPath(
          clipper: ShapeBorderClipper(
            shape: resolvedShape,
            textDirection: textDirection,
          ),
          clipBehavior: Clip.antiAlias,
          child: BackdropFilter(
            enabled: blurBackdrop,
            filter: ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.clamp,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(gradient: glassBodyGradient),
              child: child,
            ),
          ),
        ),
      ),
    );

    if (!showShadow) return glassBody;

    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: resolvedShape,
        shadows: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.34 : 0.14),
            blurRadius: 16,
            spreadRadius: -2,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: glassBody,
    );
  }
}

class _LiquidGlassRimPainter extends CustomPainter {
  const _LiquidGlassRimPainter({
    required this.shape,
    required this.rimGradient,
    required this.contourColor,
    required this.rimWidth,
    required this.textDirection,
  });

  final ShapeBorder shape;
  final LinearGradient rimGradient;
  final Color contourColor;
  final double rimWidth;
  final TextDirection? textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || rimWidth <= 0) return;
    final Rect bounds = Offset.zero & size;
    final double inset = rimWidth * 0.5;
    final Rect strokeRect = bounds.deflate(inset);
    if (strokeRect.isEmpty) return;

    final Path outerPath = shape.getOuterPath(
      strokeRect,
      textDirection: textDirection,
    );

    // Crisp outer dark contour for separation against bright/matching backgrounds.
    final Paint contourPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = rimWidth
      ..color = contourColor;
    canvas.drawPath(outerPath, contourPaint);

    // Smooth top-lit specular rim matching FilePipe/Remember's vertical border.
    final Paint rimPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = rimWidth
      ..shader = rimGradient.createShader(bounds);
    canvas.drawPath(outerPath, rimPaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimPainter oldDelegate) {
    return oldDelegate.shape != shape ||
        oldDelegate.rimGradient != rimGradient ||
        oldDelegate.contourColor != contourColor ||
        oldDelegate.rimWidth != rimWidth ||
        oldDelegate.textDirection != textDirection;
  }
}

/// Wraps any [FloatingActionButton] (standard, small, or extended) in a
/// [LiquidGlassSurface] when Liquid Glass is active, keeping the button
/// transparent with zero drop elevation so the live frosted glass surface draws
/// behind the icon/label. When Liquid Glass is off, renders [builder] unchanged.
class LiquidGlassFab extends StatelessWidget {
  const LiquidGlassFab({
    super.key,
    required this.builder,
    this.tintBaseColor,
    this.shape,
    this.borderRadius = const BorderRadius.all(Radius.circular(AppRadii.fab)),
    this.blurRadius = 3.0,
    this.showShadow = true,
  });

  /// Builds the inner [FloatingActionButton]. When [liquidGlass] is `true`, the
  /// builder should pass `backgroundColor: Colors.transparent` and
  /// `elevation: 0` (plus hover/focus/highlight elevation `0`) so the FAB does
  /// not paint an opaque fill over the glass layer.
  final Widget Function(BuildContext context, bool liquidGlass) builder;

  /// Base color for the frosted glass tint (defaults to `primaryContainer`).
  final Color? tintBaseColor;

  /// Optional override shape; defaults to [FloatingActionButtonThemeData.shape]
  /// so the glass silhouette matches the FAB's tap ripple identically (a circle
  /// on 40dp small FABs and a 20dp superellipse on regular/extended FABs).
  final ShapeBorder? shape;
  final BorderRadius borderRadius;
  final double blurRadius;
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    final bool liquidGlass = watchLiquidGlassEnabled(context);
    final Widget fab = builder(context, liquidGlass);
    if (!liquidGlass) return fab;

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final FloatingActionButtonThemeData fabTheme = FloatingActionButtonTheme.of(
      context,
    );
    final Color resolvedBase =
        tintBaseColor ?? fabTheme.backgroundColor ?? scheme.primaryContainer;

    return LiquidGlassSurface(
      shape: shape ?? fabTheme.shape,
      borderRadius: borderRadius,
      tintColor: liquidGlassFabTint(scheme, baseColor: resolvedBase),
      blurRadius: blurRadius,
      rimWidth: 1.0,
      showShadow: showShadow,
      child: fab,
    );
  }
}

class _LiquidGlassDialogRouteScope extends InheritedWidget {
  const _LiquidGlassDialogRouteScope({
    required this.animation,
    required super.child,
  });

  final Animation<double> animation;

  static Animation<double>? maybeAnimationOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_LiquidGlassDialogRouteScope>()
        ?.animation;
  }

  @override
  bool updateShouldNotify(covariant _LiquidGlassDialogRouteScope oldWidget) {
    return oldWidget.animation != animation;
  }
}

/// Drop-in replacement for [showDialog] that, when Liquid Glass is active,
/// smoothly animates a full-screen background blur + dim overlay alongside the
/// dialog in a single stage — avoiding Flutter's default [showDialog]
/// [FadeTransition] (`OpacityLayer`), which suppresses [BackdropFilter] until
/// opacity reaches 1.0 and causes a noticeable two-step blur snap.
///
/// When Liquid Glass is disabled, delegates directly to [showDialog].
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  TraversalEdgeBehavior? traversalEdgeBehavior,
}) {
  if (!readLiquidGlassEnabled(context)) {
    return showDialog<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
      barrierColor: barrierColor,
      barrierLabel: barrierLabel,
      useSafeArea: useSafeArea,
      useRootNavigator: useRootNavigator,
      routeSettings: routeSettings,
      anchorPoint: anchorPoint,
      traversalEdgeBehavior: traversalEdgeBehavior,
    );
  }

  final CapturedThemes themes = InheritedTheme.capture(
    from: context,
    to: Navigator.of(context, rootNavigator: useRootNavigator).context,
  );
  final bool isDark = Theme.of(context).brightness == Brightness.dark;
  final String resolvedBarrierLabel =
      barrierLabel ?? MaterialLocalizations.of(context).modalBarrierDismissLabel;

  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: resolvedBarrierLabel,
    // Keep the route barrier transparent and drive both dim and blur together
    // inside transitionBuilder so the backdrop animates in one smooth stage.
    barrierColor: Colors.transparent,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint,
    transitionDuration: ExpressiveMotion.short,
    pageBuilder:
        (
          BuildContext buildContext,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
        ) {
          final Widget dialog = _LiquidGlassDialogRouteScope(
            animation: animation,
            child: Builder(builder: builder),
          );
          final Widget themed = themes.wrap(dialog);
          return useSafeArea ? SafeArea(child: themed) : themed;
        },
    transitionBuilder:
        (
          BuildContext buildContext,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
          Widget child,
        ) {
          final CurvedAnimation curved = CurvedAnimation(
            parent: animation,
            curve: ExpressiveMotion.emphasized,
            reverseCurve: Curves.easeInCubic,
          );
          final double progress = curved.value;
          final double sigma = (8.0 * progress).clamp(0.0, 8.0);
          final Color dimColor = (barrierColor ?? Colors.black).withValues(
            alpha: (isDark ? 0.56 : 0.44) * progress,
          );
          // Never wrap `child` (containing LiquidGlassSurface's BackdropFilter)
          // in an outer FadeTransition: scale the dialog directly while
          // AppAlertDialog fades only its inner content.
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Positioned.fill(
                child: IgnorePointer(
                  child: sigma > 0.1
                      ? BackdropFilter(
                          filter: ui.ImageFilter.blur(
                            sigmaX: sigma,
                            sigmaY: sigma,
                            tileMode: TileMode.clamp,
                          ),
                          child: ColoredBox(color: dimColor),
                        )
                      : ColoredBox(color: dimColor),
                ),
              ),
              ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
                child: child,
              ),
            ],
          );
        },
  );
}

/// Shared [AlertDialog] wrapper that renders a live Liquid Glass dialog surface
/// when [SettingsProvider.liquidGlassEnabled] is `true`, and delegates directly
/// to a standard Material 3 Expressive [AlertDialog] when disabled.
class AppAlertDialog extends StatelessWidget {
  const AppAlertDialog({
    super.key,
    this.icon,
    this.iconPadding,
    this.title,
    this.titlePadding,
    this.content,
    this.contentPadding,
    this.actions,
    this.actionsPadding,
    this.actionsAlignment,
    this.actionsOverflowButtonSpacing,
    this.buttonPadding,
    this.backgroundColor,
    this.shape,
    this.scrollable = false,
    this.insetPadding,
    this.semanticLabel,
  });

  final Widget? icon;
  final EdgeInsetsGeometry? iconPadding;
  final Widget? title;
  final EdgeInsetsGeometry? titlePadding;
  final Widget? content;
  final EdgeInsetsGeometry? contentPadding;
  final List<Widget>? actions;
  final EdgeInsetsGeometry? actionsPadding;
  final MainAxisAlignment? actionsAlignment;
  final double? actionsOverflowButtonSpacing;
  final EdgeInsetsGeometry? buttonPadding;
  final Color? backgroundColor;
  final ShapeBorder? shape;
  final bool scrollable;
  final EdgeInsets? insetPadding;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final bool liquidGlass = watchLiquidGlassEnabled(context);
    if (!liquidGlass) {
      return AlertDialog(
        icon: icon,
        iconPadding: iconPadding,
        title: title,
        titlePadding: titlePadding,
        content: content,
        contentPadding: contentPadding,
        actions: actions,
        actionsPadding: actionsPadding,
        actionsAlignment: actionsAlignment,
        actionsOverflowButtonSpacing: actionsOverflowButtonSpacing,
        buttonPadding: buttonPadding,
        backgroundColor: backgroundColor,
        shape: shape,
        scrollable: scrollable,
        insetPadding: insetPadding,
        semanticLabel: semanticLabel,
      );
    }

    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final DialogThemeData dialogTheme = DialogTheme.of(context);
    final TextDirection? textDirection = Directionality.maybeOf(context);
    final String label =
        semanticLabel ?? MaterialLocalizations.of(context).alertDialogLabel;

    final Widget? iconWidget = icon == null
        ? null
        : Padding(
            padding:
                iconPadding ??
                EdgeInsets.only(
                  left: 24,
                  top: 24,
                  right: 24,
                  bottom: title != null
                      ? 16
                      : (content != null ? 0 : 24),
                ),
            child: IconTheme(
              data: IconThemeData(
                color: dialogTheme.iconColor ?? scheme.secondary,
              ),
              child: icon!,
            ),
          );

    final Widget? titleWidget = title == null
        ? null
        : Padding(
            padding:
                titlePadding ??
                EdgeInsets.only(
                  left: 24,
                  top: icon == null ? 24 : 0,
                  right: 24,
                  bottom: content == null ? 20 : 0,
                ),
            child: DefaultTextStyle(
              style:
                  dialogTheme.titleTextStyle ??
                  theme.textTheme.headlineSmall!.copyWith(
                    color: scheme.onSurface,
                  ),
              textAlign: icon == null ? TextAlign.start : TextAlign.center,
              child: Semantics(container: true, child: title),
            ),
          );

    final Widget? contentWidget = content == null
        ? null
        : Padding(
            padding:
                contentPadding ??
                const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: DefaultTextStyle(
              style:
                  dialogTheme.contentTextStyle ??
                  theme.textTheme.bodyMedium!.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
              child: Semantics(
                container: true,
                explicitChildNodes: true,
                child: content,
              ),
            ),
          );

    final double actionSpacing =
        (buttonPadding?.resolve(textDirection).horizontal ?? 16) / 2;
    final Widget? actionsWidget = actions == null
        ? null
        : Padding(
            padding:
                actionsPadding ??
                dialogTheme.actionsPadding ??
                const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: OverflowBar(
              alignment: actionsAlignment ?? MainAxisAlignment.end,
              spacing: actionSpacing,
              overflowAlignment: OverflowBarAlignment.end,
              overflowDirection: VerticalDirection.down,
              overflowSpacing: actionsOverflowButtonSpacing ?? 0,
              children: actions!,
            ),
          );

    final List<Widget> columnChildren = scrollable
        ? <Widget>[
            if (iconWidget != null ||
                titleWidget != null ||
                contentWidget != null)
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      ?iconWidget,
                      ?titleWidget,
                      ?contentWidget,
                    ],
                  ),
                ),
              ),
            ?actionsWidget,
          ]
        : <Widget>[
            ?iconWidget,
            ?titleWidget,
            if (contentWidget != null) Flexible(child: contentWidget),
            ?actionsWidget,
          ];

    final ShapeBorder? resolvedShape = shape ?? dialogTheme.shape;
    const BorderRadius dialogRadius = BorderRadius.all(
      Radius.circular(AppRadii.xlarge),
    );
    final bool isDark = scheme.brightness == Brightness.dark;
    final Animation<double>? routeAnimation =
        _LiquidGlassDialogRouteScope.maybeAnimationOf(context);

    Widget innerContent = Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: label,
      child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: columnChildren,
        ),
      ),
    );
    if (routeAnimation != null) {
      innerContent = FadeTransition(
        opacity: CurvedAnimation(
          parent: routeAnimation,
          curve: ExpressiveMotion.emphasized,
          reverseCurve: Curves.easeInCubic,
        ),
        child: innerContent,
      );
    }

    final Widget dialogWidget = Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      insetPadding:
          insetPadding ??
          const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      clipBehavior: Clip.none,
      child: LiquidGlassSurface(
        shape: resolvedShape,
        borderRadius: dialogRadius,
        tintColor: liquidGlassSheetTint(scheme, baseColor: backgroundColor),
        blurRadius: 6.0,
        rimWidth: 1.0,
        child: innerContent,
      ),
    );

    // When opened via showAppDialog, the route transitionBuilder already owns
    // the smoothly animated full-screen blur + dim backdrop. Only add a fallback
    // sibling backdrop when called directly through stock showDialog.
    if (routeAnimation != null) {
      return dialogWidget;
    }

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(
                  sigmaX: 8.0,
                  sigmaY: 8.0,
                  tileMode: TileMode.clamp,
                ),
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.10),
                ),
              ),
            ),
          ),
        ),
        dialogWidget,
      ],
    );
  }
}
