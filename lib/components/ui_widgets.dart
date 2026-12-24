import 'dart:async';
import 'dart:ui' as ui show TextDirection;

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_typeahead/flutter_typeahead.dart'
    show SuggestionsController;
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/generated_form_renderer.dart'
    show TvTextFieldFocus;
import 'package:obtainium/components/tv_slider_wrapper.dart';
import 'package:obtainium/providers/settings_provider.dart';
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
    final FloatingActionButtonThemeData fabTheme = FloatingActionButtonTheme.of(
      context,
    );
    final ShapeBorder? shape = fabTheme.shape;
    final Widget fab = FloatingActionButton(
      heroTag: heroTag,
      tooltip: tooltip,
      backgroundColor: shape is RoundedSuperellipseBorder
          ? Colors.transparent
          : backgroundColor,
      foregroundColor: foregroundColor,
      elevation: elevation,
      onPressed: onPressed,
      child: shape is RoundedSuperellipseBorder
          ? Ink(
              decoration: ShapeDecoration(
                color:
                    backgroundColor ??
                    fabTheme.backgroundColor ??
                    (theme.useMaterial3
                        ? theme.colorScheme.primaryContainer
                        : theme.colorScheme.secondary),
                shape: _SmoothFabFill(borderRadius: shape.borderRadius),
              ),
              child: Center(child: child),
            )
          : child,
    );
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
  });

  final String? reason;
  final Widget child;
  final bool scaffoldHasBottomBar;

  @override
  Widget build(BuildContext context) {
    final String? why = reason;
    if (why == null) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            context,
            why,
            type: ToastType.warning,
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
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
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

/// Whether this is a TV, for the TV focus helpers below. A subtree without a
/// [SettingsProvider] (a widget test, say) counts as not a TV.
bool _isTV(BuildContext context, {required bool listen}) {
  try {
    return listen
        ? context.select<SettingsProvider, bool>((p) => p.isTV)
        : context.read<SettingsProvider>().isTV;
  } on ProviderNotFoundException {
    return false;
  }
}

/// Closes the keyboard by taking focus off the text field that has it.
///
/// Focus on anything else is left alone: a remote or keyboard has just used
/// that control, and without focus its next key press starts from nowhere.
void unfocusTextInput() {
  _focusedTextInput()?.unfocus();
}

/// The focused node when it belongs to a text field, else null.
FocusNode? _focusedTextInput() {
  final FocusNode? focused = FocusManager.instance.primaryFocus;
  return focused != null && _isTextInput(focused) ? focused : null;
}

/// Whether [field] shows a list of suggestions, which the arrows go through.
bool hasOpenSuggestions(FocusNode field) {
  final BuildContext? context = field.context;
  if (context == null || !context.mounted) return false;
  final SuggestionsController<String>? controller =
      SuggestionsController.maybeOf<String>(context);
  return controller != null &&
      controller.isOpen &&
      (controller.suggestions?.isNotEmpty ?? false);
}

bool _isTextInput(FocusNode node) {
  final BuildContext? context = node.context;
  if (context == null || !context.mounted) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Draws a high-contrast ring around [child] while focus is anywhere inside
/// it, on TV only (v1.7.4 sync D23, ported from upstream).
///
/// Material's focus overlay is built for a mouse or keyboard and is barely
/// visible from a sofa; on a TV the focus position is the only cursor. Does
/// nothing on other devices.
class TvFocusRing extends StatefulWidget {
  const TvFocusRing({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.width = 3,
    this.color,
  });

  final Widget child;
  final BorderRadiusGeometry borderRadius;
  final double width;
  final Color? color;

  @override
  State<TvFocusRing> createState() => _TvFocusRingState();
}

class _TvFocusRingState extends State<TvFocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    if (!_isTV(context, listen: true)) return widget.child;
    final Color color = widget.color ?? Theme.of(context).colorScheme.primary;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: (bool focused) {
        if (focused != _focused) setState(() => _focused = focused);
      },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: _focused
              ? Border.all(color: color, width: widget.width)
              : null,
          borderRadius: widget.borderRadius,
        ),
        child: widget.child,
      ),
    );
  }
}

/// On TV, gives each newly opened dialog, bottom sheet or popup a focused
/// control when it opens without one (v1.7.4 sync D23).
///
/// Unfocused, the remote's first SELECT does nothing. The first control in
/// reading order gets focus; dialogs list their actions safe option first
/// (Cancel before the confirming button), so a confirmation opens on Cancel.
/// A dialog that autofocuses something itself is left alone.
class TvPopupFocusObserver extends NavigatorObserver {
  TvPopupFocusObserver(this.isTV);

  final bool Function() isTV;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PopupRoute || !isTV()) return;
    // After the first frame builds the route, and one microtask later: the
    // focus manager applies a pending autofocus in a microtask queued during
    // that frame, which then runs first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduleMicrotask(() {
        // The route's own focus scope, found through its content (the scope
        // node itself isn't public). Something focused in it already (an
        // autofocus) wins.
        final BuildContext? content = route.subtreeContext;
        if (!route.isActive || content == null) return;
        final FocusScopeNode scope = FocusScope.of(content);
        if (scope.focusedChild != null) return;
        final FocusTraversalPolicy policy =
            FocusTraversalGroup.maybeOf(content) ??
            ReadingOrderTraversalPolicy();
        policy.findFirstFocus(scope, ignoreCurrentFocus: true)?.requestFocus();
      });
    });
  }
}

/// On TV, focuses the first control below the app bar once [child] is shown,
/// unless something there already has focus (v1.7.4 sync D23, ported from
/// upstream).
///
/// Without it a new page or sheet opens unfocused, so the first SELECT does
/// nothing until a direction key is pressed. Arrow-up still reaches the app
/// bar.
class TvInitialFocus extends StatefulWidget {
  const TvInitialFocus({super.key, required this.child});

  final Widget child;

  @override
  State<TvInitialFocus> createState() => _TvInitialFocusState();
}

class _TvInitialFocusState extends State<TvInitialFocus> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isTV(context, listen: false)) return;
      final FocusScopeNode scope = FocusScope.of(context);
      if (scope.hasFocus) return;
      final FocusTraversalPolicy? policy = FocusTraversalGroup.maybeOf(context);
      if (policy == null) return;
      FocusNode? first = policy.findFirstFocus(scope, ignoreCurrentFocus: true);
      // Skip leading app-bar buttons (Back, say) so the first content
      // control gets the ring.
      for (int i = 0; i < 4 && first != null; i++) {
        final BuildContext? nodeContext = first.context;
        final bool inAppBar =
            nodeContext?.findAncestorWidgetOfExactType<CustomAppBar>() !=
                null ||
            nodeContext?.findAncestorWidgetOfExactType<SliverAppBar>() !=
                null ||
            nodeContext?.findAncestorWidgetOfExactType<AppBar>() != null;
        if (!inAppBar) break;
        if (!first.nextFocus()) return;
        first = FocusManager.instance.primaryFocus;
      }
      first?.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// On TV, makes [child] usable with a remote: draws a ring around whichever
/// control has focus, above everything else, gives focus back when it is lost,
/// takes Right to the page's floating button and keeps text fields from
/// trapping the remote.
///
/// Many controls here set their own colours, which hides Material's focus
/// overlay, so the ring is drawn once for the whole app instead of per
/// control. Controls that already show focus themselves ([TvFocusRing],
/// [TvTextFieldFocus], [TVSliderWrapper]) are left alone.
class TvFocusHighlight extends StatefulWidget {
  const TvFocusHighlight({super.key, required this.child});

  final Widget child;

  @override
  State<TvFocusHighlight> createState() => _TvFocusHighlightState();
}

class _TvFocusHighlightState extends State<TvFocusHighlight> {
  final ValueNotifier<Rect?> _focusRect = ValueNotifier<Rect?>(null);
  bool _tracking = false;
  FocusNode? _lastFocused;
  Timer? _refocusTimer;

  /// Whether a control has had focus yet. Until then the app is starting, and
  /// its list focuses its first row once loaded.
  bool _hadFocus = false;
  bool _lastKeyWasArrow = false;

  /// Where focus last was, and on which page, to go back near it.
  FocusNode? _lastControl;
  Rect? _lastRect;
  FocusScopeNode? _lastScope;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_track);
    FocusManager.instance.addEarlyKeyEventHandler(_onKeyEvent);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_track);
    FocusManager.instance.removeEarlyKeyEventHandler(_onKeyEvent);
    _refocusTimer?.cancel();
    _focusRect.dispose();
    super.dispose();
  }

  static final Map<LogicalKeyboardKey, TraversalDirection> _arrows = {
    LogicalKeyboardKey.arrowUp: TraversalDirection.up,
    LogicalKeyboardKey.arrowDown: TraversalDirection.down,
    LogicalKeyboardKey.arrowLeft: TraversalDirection.left,
    LogicalKeyboardKey.arrowRight: TraversalDirection.right,
  };

  /// An open on-screen keyboard takes the remote's keys itself. One that
  /// reaches a text field means the keyboard is closed: the arrows then leave
  /// the field, which would keep them for its cursor, and SELECT brings the
  /// keyboard back.
  KeyEventResult _onKeyEvent(KeyEvent event) {
    if (event is KeyUpEvent || !_isTV(context, listen: false)) {
      return KeyEventResult.ignored;
    }
    final TraversalDirection? direction = _arrows[event.logicalKey];
    _lastKeyWasArrow = direction != null;
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    if (direction != null &&
        focused is FocusScopeNode &&
        _waitsForLastControl(focused)) {
      // From the disabled control, not from the edge of the page.
      _nearestControl(focused, direction)?.requestFocus();
      return KeyEventResult.handled;
    }
    final FocusNode? field = _focusedTextInput();
    if (field == null || hasOpenSuggestions(field)) {
      return KeyEventResult.ignored;
    }
    if (direction != null) {
      // From the frame around the field if it has one, or the arrow would only
      // get as far as that.
      final FocusNode start = field.ancestors
          .takeWhile((FocusNode node) => node is! FocusScopeNode)
          .firstWhere(
            (FocusNode node) => node.canRequestFocus && !node.skipTraversal,
            orElse: () => field,
          );
      if (start != field) start.requestFocus();
      start.focusInDirection(direction);
    } else if (event.logicalKey == LogicalKeyboardKey.select) {
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Measures after every frame while something has focus, so the ring follows
  /// scrolling and layout changes. A post-frame callback doesn't ask for a
  /// frame, so an idle screen costs nothing.
  void _track() {
    if (_tracking) return;
    _tracking = true;
    WidgetsBinding.instance.addPostFrameCallback(_measure);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _measure(Duration _) {
    _tracking = false;
    if (!mounted) return;
    FocusNode? focused = FocusManager.instance.primaryFocus;
    if (_movedOffDisabledControl(focused)) {
      focused!.unfocus();
      focused = focused.nearestScope;
    }
    if (focused != _lastFocused) {
      _lastFocused = focused;
      _scrollIntoView(focused);
      // Moving through a text field doesn't open the keyboard; SELECT does.
      if (_lastKeyWasArrow &&
          _focusedTextInput() != null &&
          _isTV(context, listen: false)) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      }
      _refocusTimer?.cancel();
      _refocusTimer = null;
    }
    final bool onControl = focused != null && focused is! FocusScopeNode;
    if (onControl) {
      _hadFocus = true;
      _lastControl = focused;
      _lastRect = _screenRectOf(focused) ?? _lastRect;
      _lastScope = focused.nearestScope;
    }
    final bool waits = !onControl && _waitsForLastControl(focused);
    // Set once per frame: every change repaints, and so asks for a frame.
    _focusRect.value = _rectFor(waits ? _lastControl : focused);
    if (waits) {
      if (_lastControl!.canRequestFocus) _lastControl!.requestFocus();
    } else if (_hadFocus &&
        (!onControl || _isCovered(focused)) &&
        _isTV(context, listen: false)) {
      // Not at once: a page or dialog that opens may be about to focus a
      // control of its own.
      _refocusTimer ??= Timer(const Duration(milliseconds: 300), _refocus);
    }
    if (focused != null && _isTV(context, listen: false)) {
      _tracking = true;
      WidgetsBinding.instance.addPostFrameCallback(_measure);
    }
  }

  /// The whole text field around [inputContext], not just its line of text.
  RenderObject? _fieldRenderObject(BuildContext inputContext) {
    RenderObject? field;
    inputContext.visitAncestorElements((Element element) {
      if (element.widget is! TextField) return true;
      field = element.renderObject;
      return false;
    });
    return field ?? inputContext.findRenderObject();
  }

  /// Whether [node] is a text field with the keyboard open, whose cursor shows
  /// where focus is.
  bool _isEditing(FocusNode node) =>
      _isTextInput(node) && View.of(context).viewInsets.bottom > 0;

  /// Whether [node] is on a page with another one over it. Focus goes back
  /// there when a control goes away just as the new page opens (Save, once the
  /// app is added). A route's scope skips traversal while it is covered.
  bool _isCovered(FocusNode node) => node.nearestScope?.skipTraversal ?? false;

  /// Whether the control that had focus is still there, only disabled: Update
  /// while it runs, say. The ring stays on it, since moving on by itself would
  /// put the next SELECT on whatever is beside it (Skip this version).
  bool _waitsForLastControl(FocusNode? focused) {
    final FocusNode? control = _lastControl;
    return control?.context?.mounted == true &&
        control!.nearestScope == focused &&
        !_isTextInput(control) &&
        // Not one on a tab or button that was hidden instead.
        control.ancestors.every(
          (FocusNode node) => node.descendantsAreFocusable,
        ) &&
        _isTV(context, listen: false);
  }

  /// Whether focus just went from a control that was disabled back to one used
  /// earlier on the same page, which is what Flutter does then.
  bool _movedOffDisabledControl(FocusNode? focused) {
    final FocusNode? control = _lastControl;
    return focused != null &&
        focused is! FocusScopeNode &&
        focused != control &&
        control != null &&
        control == _lastFocused &&
        !control.canRequestFocus &&
        _waitsForLastControl(focused.nearestScope);
  }

  /// Focuses a control when none has focus: the first one on a page that opened
  /// without any, or the nearest to one that went away.
  void _refocus() {
    _refocusTimer = null;
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    if (!mounted || focused == null) return;
    if (_isCovered(focused)) {
      final FocusScopeNode covered = focused.nearestScope!;
      covered.enclosingScope?.descendants
          .whereType<FocusScopeNode>()
          .where(
            (FocusScopeNode scope) =>
                scope.enclosingScope == covered.enclosingScope &&
                scope.canRequestFocus &&
                !scope.skipTraversal,
          )
          .lastOrNull
          ?.requestFocus();
      return;
    }
    if (focused is! FocusScopeNode) return;
    _nearestControl(focused)?.requestFocus();
  }

  /// The control on [scope] nearest to where focus last was. With a
  /// [direction], only those that way count, on screen or not.
  FocusNode? _nearestControl(
    FocusScopeNode scope, [
    TraversalDirection? direction,
  ]) {
    final RenderObject? self = context.findRenderObject();
    if (self is! RenderBox || !self.hasSize) return null;
    final Rect screen = Offset.zero & self.size;
    final Rect last = scope == _lastScope && _lastRect != null
        ? _lastRect!
        : Rect.zero;
    FocusNode? nearest;
    double nearestDistance = double.infinity;
    for (final FocusNode node in scope.traversalDescendants) {
      final Rect? rect = _screenRectOf(node);
      if (rect == null) continue;
      final bool eligible = switch (direction) {
        // A text field would open the keyboard unasked.
        null => !_isTextInput(node) && screen.contains(rect.center),
        TraversalDirection.up => rect.center.dy < last.top,
        TraversalDirection.down => rect.center.dy > last.bottom,
        TraversalDirection.left => rect.center.dx < last.left,
        TraversalDirection.right => rect.center.dx > last.right,
      };
      if (!eligible) continue;
      final double distance = (rect.center - last.center).distanceSquared;
      if (distance < nearestDistance) {
        nearest = node;
        nearestDistance = distance;
      }
    }
    return nearest;
  }

  /// Right, with nothing else on the row, goes to the page's floating button
  /// (Save, say). It floats over the content's right edge, so the arrows would
  /// only find it past the end of the content.
  KeyEventResult _onUnhandledKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight ||
        !_isTV(context, listen: false)) {
      return KeyEventResult.ignored;
    }
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    if (focused == null || focused is FocusScopeNode || _isTextInput(focused)) {
      return KeyEventResult.ignored;
    }
    final Rect from = focused.rect;
    FocusNode? action;
    for (final FocusNode node
        in focused.nearestScope?.traversalDescendants ?? const <FocusNode>[]) {
      final Rect rect = node.rect;
      if (node.context?.findAncestorWidgetOfExactType<FloatingActionButton>() !=
          null) {
        // The lowest one: the main action goes under the smaller ones.
        if (action == null || rect.bottom > action.rect.bottom) action = node;
      } else if (rect.center.dx > from.right &&
          rect.top < from.bottom &&
          rect.bottom > from.top) {
        // Something else is on this row.
        action = null;
        break;
      }
    }
    if (action == null || action == focused) return KeyEventResult.ignored;
    action.requestFocus();
    return KeyEventResult.handled;
  }

  /// Flutter scrolls to a control the arrows move to, but not to the first one
  /// focused after focus was lost (its page changed, say), which can be
  /// scrolled out of view.
  void _scrollIntoView(FocusNode? node) {
    final BuildContext? nodeContext = node?.context;
    final RenderObject? self = context.findRenderObject();
    if (nodeContext == null || self is! RenderBox || !self.hasSize) return;
    final Rect? rect = _screenRectOf(node);
    if (rect == null) return;
    final Rect screen = Offset.zero & self.size;
    if (rect.top >= screen.top && rect.bottom <= screen.bottom) return;
    unawaited(
      Scrollable.ensureVisible(
        nodeContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
      ),
    );
  }

  Rect? _rectFor(FocusNode? node) {
    final BuildContext? nodeContext = node?.context;
    if (nodeContext == null || !nodeContext.mounted) return null;
    if (_isEditing(node!) ||
        nodeContext.findAncestorWidgetOfExactType<TvFocusRing>() != null ||
        nodeContext.findAncestorWidgetOfExactType<TvTextFieldFocus>() != null ||
        nodeContext.findAncestorWidgetOfExactType<TVSliderWrapper>() != null) {
      return null;
    }
    final Rect? rect = _screenRectOf(node);
    final RenderObject? self = context.findRenderObject();
    if (rect == null || self is! RenderBox) return null;
    return rect.overlaps(Offset.zero & self.size) ? rect : null;
  }

  /// Where [node]'s control is on screen, or null when no control has focus
  /// (a focused scope) or this isn't a TV.
  Rect? _screenRectOf(FocusNode? node) {
    final BuildContext? nodeContext = node?.context;
    if (nodeContext == null ||
        node is FocusScopeNode ||
        !nodeContext.mounted ||
        !_isTV(context, listen: false)) {
      return null;
    }
    final RenderObject? target = _isTextInput(node!)
        ? _fieldRenderObject(nodeContext)
        : nodeContext.findRenderObject();
    final RenderObject? self = context.findRenderObject();
    if (target is! RenderBox ||
        self is! RenderBox ||
        !target.attached ||
        !target.hasSize ||
        !self.hasSize) {
      return null;
    }
    return MatrixUtils.transformRect(
      target.getTransformTo(self),
      Offset.zero & target.size,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isTV(context, listen: true)) return widget.child;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return CustomPaint(
      foregroundPainter: _TvFocusHighlightPainter(
        rect: _focusRect,
        color: scheme.primary,
        outlineColor: scheme.surface,
      ),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onKeyEvent: _onUnhandledKey,
        child: widget.child,
      ),
    );
  }
}

class _TvFocusHighlightPainter extends CustomPainter {
  _TvFocusHighlightPainter({
    required this.rect,
    required this.color,
    required this.outlineColor,
  }) : super(repaint: rect);

  final ValueNotifier<Rect?> rect;
  final Color color;
  final Color outlineColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect? focused = rect.value;
    if (focused == null) return;
    // Kept on screen, so a control flush with an edge shows its whole ring.
    final Rect ring = focused
        .inflate(3)
        .intersect((Offset.zero & size).deflate(2));
    if (ring.isEmpty) return;
    final RRect shape = RRect.fromRectAndRadius(
      ring,
      Radius.circular(ring.shortestSide / 2 < 24 ? ring.shortestSide / 2 : 24),
    );
    final Paint paint = Paint()..style = PaintingStyle.stroke;
    // The darker outline keeps the ring visible on a control of its colour.
    canvas.drawRRect(
      shape,
      paint
        ..color = outlineColor
        ..strokeWidth = 6,
    );
    canvas.drawRRect(
      shape,
      paint
        ..color = color
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_TvFocusHighlightPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.outlineColor != outlineColor ||
      oldDelegate.rect != rect;
}
