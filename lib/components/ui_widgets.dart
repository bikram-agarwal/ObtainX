import 'dart:async';
import 'dart:ui' as ui show TextDirection;

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show
        AppAlertDialog,
        LiquidGlassSurface,
        liquidGlassFabTint,
        showAppDialog,
        watchLiquidGlassEnabled;
import 'package:obtainium/theme.dart';
import 'package:flutter/services.dart';
import 'package:obtainium/components/tv_focus.dart' show focusedTextInput;
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/widgets/app_fix_target.dart';
import 'package:obtainium/widgets/app_toast.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher_string.dart';

Future<void> copyToClipboard(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(buildAppSnackBar(context, tr('copiedToClipboard')));
  }
}

/// Shared primary page FAB used by standalone pages (e.g. Additional Options,
/// Update History), using the app's FAB shape and elevation with consistent
/// bottom safe-area clearance when
/// [includeBottomClearance] is true.
class AppPageFab extends StatelessWidget {
  const AppPageFab({
    super.key,
    required this.heroTag,
    required this.child,
    this.tooltip,
    this.onPressed,
    this.backgroundColor,
    this.foregroundColor,
    this.elevation,
    this.includeBottomClearance = true,
  });

  final Object heroTag;
  final Widget child;
  final String? tooltip;
  final VoidCallback? onPressed;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double? elevation;
  final bool includeBottomClearance;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool liquidGlass = watchLiquidGlassEnabled(context);
    final FloatingActionButtonThemeData fabTheme = FloatingActionButtonTheme.of(
      context,
    );
    final ShapeBorder? shape = fabTheme.shape;
    final Color resolvedColor =
        backgroundColor ??
        fabTheme.backgroundColor ??
        (theme.useMaterial3
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.secondary);
    final Widget rawFab = FloatingActionButton(
      heroTag: heroTag,
      tooltip: tooltip,
      backgroundColor: liquidGlass || shape is RoundedSuperellipseBorder
          ? Colors.transparent
          : backgroundColor,
      foregroundColor: foregroundColor,
      elevation: liquidGlass ? 0 : elevation,
      focusElevation: liquidGlass ? 0 : null,
      hoverElevation: liquidGlass ? 0 : null,
      highlightElevation: liquidGlass ? 0 : null,
      onPressed: onPressed,
      child: liquidGlass
          ? child
          : (shape is RoundedSuperellipseBorder
                ? Ink(
                    decoration: ShapeDecoration(
                      color: resolvedColor,
                      shape: _SmoothFabFill(borderRadius: shape.borderRadius),
                    ),
                    child: Center(child: child),
                  )
                : child),
    );
    final Widget fab = liquidGlass
        ? LiquidGlassSurface(
            shape: shape,
            borderRadius: BorderRadius.circular(AppRadii.fab),
            tintColor: liquidGlassFabTint(
              theme.colorScheme,
              baseColor: resolvedColor,
            ),
            blurRadius: 3.0,
            rimWidth: 1.0,
            child: rawFab,
          )
        : rawFab;
    if (!includeBottomClearance) return fab;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).padding.bottom + 16,
      ),
      child: fab,
    );
  }
}

class _SmoothFabFill extends RoundedSuperellipseBorder {
  const _SmoothFabFill({required super.borderRadius});

  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    ui.TextDirection? textDirection,
  }) {
    // Blend the fill's edge on Impeller. Ink paints the ripple and icon above it.
    super.paintInterior(
      canvas,
      rect,
      Paint()
        ..color = paint.color
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.35),
      textDirection: textDirection,
    );
  }
}

/// [child], a button or switch that's off, still answering a tap with a
/// warning that says why ([reason]), as Settings' switches do. With a null
/// [reason] it's on, and taps go to [child] alone.
///
/// Works because a control that's off claims no taps, so this one gets them.
///
/// Set [scaffoldHasBottomBar] on a page whose Scaffold has its own bottom bar,
/// as for [buildAppSnackBar]; without it the warning floats far above that bar.
class ExplainedWhenOff extends StatelessWidget {
  const ExplainedWhenOff({
    super.key,
    required this.reason,
    required this.child,
    this.scaffoldHasBottomBar = false,
    this.fixTarget,
  });

  final String? reason;
  final Widget child;
  final bool scaffoldHasBottomBar;
  final AppFixTarget? fixTarget;

  @override
  Widget build(BuildContext context) {
    final String? why = reason;
    if (why == null) return child;
    final AppFixTarget? target = fixTarget;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            context,
            why,
            type: ToastType.warning,
            duration: target != null
                ? const Duration(seconds: 7)
                : const Duration(seconds: 4),
            persist: target != null ? false : null,
            actionLabel: target?.actionLabel,
            onAction: target == null ? null : () => triggerAppFixTarget(target),
            scaffoldHasBottomBar: scaffoldHasBottomBar,
          ),
        ),
      child: child,
    );
  }
}

/// A Material switch that supplies the platform tap feedback omitted by
/// Flutter's stock [Switch]. On Android this respects the system's touch-sound
/// setting and plays the same click as buttons and tappable list rows.
///
/// Pass [semanticLabel] when the switch sits next to its label instead of
/// inside a [SwitchListTile] (which merges its title in): TalkBack otherwise
/// announces a bare "switch" with no name (upstream #3398).
class AppSwitch extends StatelessWidget {
  const AppSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ValueChanged<bool>? handler = onChanged == null
        ? null
        : (bool newValue) {
            unawaited(Feedback.forTap(context));
            onChanged!(newValue);
          };
    final Widget control = Switch(value: value, onChanged: handler);
    final String? label = semanticLabel;
    if (label == null) return control;
    // One labelled node; its tap action goes through [handler], so a
    // TalkBack double-tap gets the same feedback as a finger tap.
    return Semantics(
      container: true,
      label: label,
      toggled: value,
      enabled: handler != null,
      excludeSemantics: true,
      onTap: handler == null ? null : () => handler(!value),
      child: control,
    );
  }
}

/// A [SwitchListTile] with exactly one platform click whether the user taps
/// the row or the switch itself. The stock tile only supplies feedback for its
/// row gesture because [Switch] does not call [Feedback.forTap].
class AppSwitchListTile extends StatelessWidget {
  const AppSwitchListTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.contentPadding,
    this.visualDensity,
  });

  final Widget title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final EdgeInsetsGeometry? contentPadding;
  final VisualDensity? visualDensity;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      title: title,
      value: value,
      onChanged: onChanged == null
          ? null
          : (bool newValue) {
              unawaited(Feedback.forTap(context));
              onChanged!(newValue);
            },
      contentPadding: contentPadding,
      visualDensity: visualDensity,
      // The wrapper callback supplies feedback for both activation paths.
      // Leaving ListTile feedback enabled would double-play on row taps.
      enableFeedback: false,
    );
  }
}

Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  Widget? content,
  String? confirmText,
  String? cancelText,
  bool autofocusConfirm = false,
}) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (ctx) => AppAlertDialog(
      title: Text(title),
      content: content,
      actions: [
        TextButton(
          // On TV, focus the safe option unless the caller asked for the
          // confirm button: an unfocused dialog would let remote input fall
          // through to the page behind it.
          autofocus: !autofocusConfirm && context.read<SettingsProvider>().isTV,
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(cancelText ?? tr('no')),
        ),
        FilledButton(
          autofocus: autofocusConfirm,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmText ?? tr('yes')),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

// showMessage / showError intentionally live ONLY in custom_errors.dart (the
// themed versions, with a SnackBar duration and a dialog Theme wrapper).
// Callers that need them should import custom_errors.dart directly; a local
// copy here previously shadowed those and silently dropped dialog theming.

class AppIcon extends StatelessWidget {
  final Uint8List? bytes;
  final double size;
  final double radius;

  final double glyphSize;

  final bool dimmed;

  const AppIcon({
    super.key,
    required this.bytes,
    required this.size,
    this.radius = 12,
    this.glyphSize = 24,
    this.dimmed = false,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final cacheDim = (size * devicePixelRatio).round();
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: bytes != null
            ? Image.memory(
                bytes!,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                excludeFromSemantics: true,
                cacheWidth: cacheDim,
                cacheHeight: cacheDim,
                opacity: dimmed ? const AlwaysStoppedAnimation(0.6) : null,
              )
            : ColoredBox(
                color: colorScheme.surfaceContainerHighest,
                child: Center(
                  child: Image(
                    image: const AssetImage('assets/graphics/icon_small.png'),
                    color: Theme.of(context).brightness == Brightness.dark
                        ? Colors.white.withValues(alpha: 0.5)
                        : Colors.white.withValues(alpha: 0.4),
                    colorBlendMode: BlendMode.modulate,
                    gaplessPlayback: true,
                    excludeFromSemantics: true,
                    width: glyphSize,
                    height: glyphSize,
                  ),
                ),
              ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String? message;

  const EmptyState({super.key, required this.icon, this.message});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Icon(
                icon,
                size: 56,
                color: colorScheme.onSurfaceVariant,
                // The message is rendered below (announced once by the Text).
                semanticLabel: message,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 16),
              Text(
                message!,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(color: colorScheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Compact "X" button used to cancel an in-progress download.
class DownloadCancelButton extends StatelessWidget {
  final VoidCallback onPressed;

  const DownloadCancelButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.close),
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      tooltip: tr('cancel'),
      onPressed: () {
        context.read<SettingsProvider>().lightImpact();
        onPressed();
      },
    );
  }
}

class LinkText extends StatelessWidget {
  final String text;
  final String url;
  final TextStyle? style;

  const LinkText({
    super.key,
    required this.text,
    required this.url,
    this.style,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      link: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () => unawaited(
          launchUrlString(url, mode: LaunchMode.externalApplication),
        ),
        child: Text(
          text,
          style: (style ?? const TextStyle()).copyWith(
            decoration: TextDecoration.underline,
          ),
        ),
      ),
    );
  }
}

class ActionListTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool autoPop;
  final BorderRadius? borderRadius;
  final Color? iconColor;
  final Color? textColor;

  const ActionListTile({
    super.key,
    required this.icon,
    required this.label,
    this.trailing,
    this.onTap,
    this.autoPop = false,
    this.borderRadius,
    this.iconColor,
    this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, color: iconColor),
      title: Text(
        label,
        style: textColor != null ? TextStyle(color: textColor) : null,
      ),
      trailing: trailing,
      enabled: onTap != null,
      shape: borderRadius != null
          ? RoundedRectangleBorder(borderRadius: borderRadius!)
          : null,
      onTap: onTap == null
          ? null
          : () {
              if (autoPop) Navigator.of(context).pop();
              onTap?.call();
            },
    );
  }
}

/// Closes the keyboard by taking focus off the text field that has it.
///
/// Focus on anything else is left alone: a remote or keyboard has just used
/// that control, and without focus its next key press starts from nowhere.
void unfocusTextInput() {
  focusedTextInput()?.unfocus();
}
