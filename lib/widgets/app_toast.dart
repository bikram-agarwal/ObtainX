import 'package:material_ui/material_ui.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:obtainium/components/liquid_glass_surface.dart';

enum ToastType { info, success, warning, error }

class _ToastVisuals {
  const _ToastVisuals({
    required this.iconColor,
    required this.iconBackgroundColor,
    required this.defaultIcon,
  });

  final Color iconColor;
  final Color iconBackgroundColor;
  final IconData defaultIcon;
}

_ToastVisuals _resolveToastVisuals(ColorScheme colorScheme, ToastType type) {
  switch (type) {
    case ToastType.success:
      return _ToastVisuals(
        iconColor: colorScheme.onSecondaryContainer,
        iconBackgroundColor: colorScheme.secondaryContainer,
        defaultIcon: Icons.check_circle_rounded,
      );
    case ToastType.warning:
      return _ToastVisuals(
        iconColor: colorScheme.onTertiaryContainer,
        iconBackgroundColor: colorScheme.tertiaryContainer,
        defaultIcon: Icons.warning_amber_rounded,
      );
    case ToastType.error:
      return _ToastVisuals(
        iconColor: colorScheme.onErrorContainer,
        iconBackgroundColor: colorScheme.errorContainer,
        defaultIcon: Icons.error_outline_rounded,
      );
    case ToastType.info:
      return _ToastVisuals(
        iconColor: colorScheme.onPrimaryContainer,
        iconBackgroundColor: colorScheme.primaryContainer,
        defaultIcon: Icons.info_outline_rounded,
      );
  }
}

/// Floating insets for a SnackBar hosted by a Scaffold that has its own bottom
/// bar. The global theme reserves 66dp at the bottom to clear the floating
/// navigation pill, but Flutter already lifts a floating SnackBar above a
/// Scaffold's `bottomNavigationBar`, so that clearance stacks on top of the bar
/// and leaves the SnackBar hovering in mid-air. 8dp keeps the usual visual gap.
const EdgeInsets _snackBarInsetsAboveBottomBar = EdgeInsets.fromLTRB(
  15,
  5,
  15,
  8,
);

/// Builds a [SnackBar] sharing [showAppToast]'s per-[ToastType] icon/color
/// scheme, so screen-tied feedback (which must stay a SnackBar for actions,
/// queueing, and accessibility) looks consistent with the toast pipe used by
/// background/installer flows.
///
/// Set [scaffoldHasBottomBar] when the Scaffold showing this SnackBar supplies
/// its own `bottomNavigationBar` rather than sitting under the app-wide
/// navigation pill.
SnackBar buildAppSnackBar(
  BuildContext context,
  String message, {
  ToastType type = ToastType.info,
  IconData? icon,
  Duration duration = const Duration(seconds: 4),
  String? actionLabel,
  VoidCallback? onAction,
  bool? persist,
  bool scaffoldHasBottomBar = false,
  ThemeData? theme,
}) {
  final ColorScheme colorScheme = (theme ?? Theme.of(context)).colorScheme;
  final _ToastVisuals visuals = _resolveToastVisuals(colorScheme, type);
  final bool liquidGlass = readLiquidGlassEnabled(context);
  final Color backgroundColor = Color.lerp(
    colorScheme.surfaceContainerHighest,
    colorScheme.inverseSurface,
    0.18,
  )!;

  final Widget messageRow = Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      DecoratedBox(
        decoration: ShapeDecoration(
          color: visuals.iconBackgroundColor,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(
            icon ?? visuals.defaultIcon,
            color: visuals.iconColor,
            size: 18,
          ),
        ),
      ),
      const SizedBox(width: 10),
      Flexible(
        child: Text(message, style: TextStyle(color: colorScheme.onSurface)),
      ),
    ],
  );

  if (liquidGlass) {
    return SnackBar(
      duration: duration,
      persist: persist,
      backgroundColor: Colors.transparent,
      elevation: 0,
      padding: EdgeInsets.zero,
      margin: scaffoldHasBottomBar ? _snackBarInsetsAboveBottomBar : null,
      content: LiquidGlassSurface(
        borderRadius: BorderRadius.circular(16),
        tintColor: defaultLiquidGlassTint(
          colorScheme,
          baseColor: backgroundColor,
        ),
        blurRadius: 6.0,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Expanded(child: messageRow),
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () {
                    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
                    onAction();
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: colorScheme.primary,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(actionLabel),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  return SnackBar(
    duration: duration,
    persist: persist,
    backgroundColor: backgroundColor,
    margin: scaffoldHasBottomBar ? _snackBarInsetsAboveBottomBar : null,
    action: actionLabel == null || onAction == null
        ? null
        : SnackBarAction(
            label: actionLabel,
            textColor: colorScheme.primary,
            onPressed: onAction,
          ),
    content: messageRow,
  );
}

class _PendingAppToast {
  const _PendingAppToast({
    required this.message,
    required this.icon,
    required this.type,
    required this.duration,
    required this.theme,
  });

  final String message;
  final IconData? icon;
  final ToastType type;
  final Duration duration;
  final ThemeData? theme;
}

final List<_PendingAppToast> _pendingAppToasts = <_PendingAppToast>[];
BuildContext? _appToastContext;
bool _pendingToastFlushScheduled = false;

class AppToastHost extends StatefulWidget {
  const AppToastHost({super.key, required this.child});

  final Widget child;

  @override
  State<AppToastHost> createState() => _AppToastHostState();
}

class _AppToastHostState extends State<AppToastHost> {
  @override
  Widget build(BuildContext context) {
    _appToastContext = context;
    if (_pendingAppToasts.isNotEmpty && !_pendingToastFlushScheduled) {
      _pendingToastFlushScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        _pendingToastFlushScheduled = false;
        if (!mounted || _pendingAppToasts.isEmpty) {
          return;
        }
        final List<_PendingAppToast> pendingToasts =
            List<_PendingAppToast>.from(_pendingAppToasts);
        _pendingAppToasts.clear();
        for (final _PendingAppToast pendingToast in pendingToasts) {
          showAppToast(
            pendingToast.message,
            context: context,
            icon: pendingToast.icon,
            type: pendingToast.type,
            duration: pendingToast.duration,
            theme: pendingToast.theme,
          );
        }
      });
    }
    return widget.child;
  }

  @override
  void dispose() {
    if (identical(_appToastContext, context)) {
      _appToastContext = null;
    }
    super.dispose();
  }
}

void showAppToast(
  String message, {
  BuildContext? context,
  IconData? icon,
  ToastType type = ToastType.info,
  Duration duration = const Duration(seconds: 3),
  ThemeData? theme,
}) {
  final BuildContext? overlayContext = _appToastContext?.mounted == true
      ? _appToastContext
      : context?.mounted == true
      ? context
      : null;
  final BuildContext? themeContext = context?.mounted == true
      ? context
      : overlayContext;

  if (overlayContext != null && themeContext != null) {
    final fToast = FToast();
    fToast.init(overlayContext);

    final ThemeData effectiveTheme = theme ?? Theme.of(themeContext);
    final ColorScheme colorScheme = effectiveTheme.colorScheme;
    final bool liquidGlass = readLiquidGlassEnabled(themeContext);

    final Color backgroundColor = Color.lerp(
      colorScheme.surfaceContainerHighest,
      colorScheme.inverseSurface,
      0.18,
    )!;
    final Color foregroundColor = colorScheme.onSurface;
    final _ToastVisuals visuals = _resolveToastVisuals(colorScheme, type);
    final IconData effectiveIcon = icon ?? visuals.defaultIcon;

    final Widget toastBody = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: ShapeDecoration(
            color: visuals.iconBackgroundColor,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(effectiveIcon, color: visuals.iconColor, size: 18),
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            message,
            style: effectiveTheme.textTheme.labelLarge?.copyWith(
              color: foregroundColor,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );

    final Widget toastCard = liquidGlass
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            child: LiquidGlassSurface(
              borderRadius: BorderRadius.circular(28),
              tintColor: defaultLiquidGlassTint(
                colorScheme,
                baseColor: backgroundColor,
              ),
              blurRadius: 6.0,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 11,
                ),
                child: toastBody,
              ),
            ),
          )
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            decoration: ShapeDecoration(
              color: backgroundColor,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(28),
                side: BorderSide(color: colorScheme.outlineVariant),
              ),
              shadows: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: toastBody,
          );

    final Widget toastWidget = Material(
      color: Colors.transparent,
      child: GestureDetector(
        onTap: () {
          try {
            fToast.removeCustomToast();
          } catch (_) {}
        },
        child: toastCard,
      ),
    );

    fToast.showToast(
      child: toastWidget,
      toastDuration: duration,
      gravity: ToastGravity.BOTTOM,
      isDismissible: true,
    );
  } else {
    _pendingAppToasts.add(
      _PendingAppToast(
        message: message,
        icon: icon,
        type: type,
        duration: duration,
        theme: theme,
      ),
    );
  }
}
