import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_typeahead/flutter_typeahead.dart'
    show SuggestionsController;
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/tv_slider_wrapper.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:provider/provider.dart';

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

/// The focused node when it belongs to a text field, else null.
FocusNode? focusedTextInput() {
  final FocusNode? focused = FocusManager.instance.primaryFocus;
  return focused != null && _isTextInput(focused) ? focused : null;
}

/// Whether [field] shows a list of suggestions, which the arrows go through.
///
/// With [highlighted], only once they have reached one.
bool _hasOpenSuggestions(FocusNode field, {bool highlighted = false}) {
  final BuildContext? context = field.context;
  if (context == null || !context.mounted) return false;
  final SuggestionsController<String>? controller =
      SuggestionsController.maybeOf<String>(context);
  return controller != null &&
      controller.isOpen &&
      (controller.suggestions?.isNotEmpty ?? false) &&
      (!highlighted || controller.highlighted != null);
}

/// Whether [field]'s cursor has text to go through in [direction].
bool _cursorCanMove(FocusNode field, TraversalDirection direction) {
  final EditableTextState? input = field.context
      ?.findAncestorStateOfType<EditableTextState>();
  if (input == null || input.widget.readOnly) return false;
  final TextEditingValue value = input.textEditingValue;
  final TextSelection cursor = value.selection;
  if (!cursor.isValid || value.text.isEmpty) return false;
  if (!cursor.isCollapsed) return true;
  // Flutter goes forward with the right arrow in right-to-left text too.
  return direction == TraversalDirection.right
      ? cursor.extentOffset < value.text.length
      : cursor.extentOffset > 0;
}

bool _isEnter(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;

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

/// TV: keeps a text field out of the remote's way until SELECT activates it.
///
/// A focused text field takes the arrow keys for its caret, so a remote that
/// lands in one can't leave it. This puts a focusable frame around the field
/// instead; SELECT (or Enter) hands focus to the field, and when the field
/// loses focus (Done, BACK) the frame takes it back. Everything inside the
/// field, suffix buttons included, stays out of D-pad traversal until then,
/// so a button the remote must reach belongs beside the field.
///
/// The frame's ring follows the field's corners ([borderRadius], the radius
/// the field's own decoration uses) and is painted over the field: ObtainX's
/// fields are filled, so a ring behind one would be hidden by its fill except
/// at the corners (v1.7.5 sync U2, upstream #3491).
class TvTextFieldFocus extends StatefulWidget {
  final Widget child;
  final FocusNode textFocusNode;
  final double borderRadius;

  const TvTextFieldFocus({
    super.key,
    required this.child,
    required this.textFocusNode,
    this.borderRadius = 4,
  });

  @override
  State<TvTextFieldFocus> createState() => _TvTextFieldFocusState();
}

class _TvTextFieldFocusState extends State<TvTextFieldFocus>
    with WidgetsBindingObserver {
  final FocusNode _outerFocus = FocusNode();
  bool _activated = false;
  bool _enterPressed = false;
  bool _keyboardShown = false;

  @override
  void initState() {
    super.initState();
    widget.textFocusNode.addListener(_onTextFocusChange);
    WidgetsBinding.instance.addObserver(this);
  }

  /// Back closes the on-screen keyboard but leaves the cursor in the field,
  /// which then keeps every arrow key. Leave the field with the keyboard.
  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final bool shown = View.of(context).viewInsets.bottom > 0;
    if (_keyboardShown &&
        !shown &&
        _activated &&
        !_hasOpenSuggestions(widget.textFocusNode)) {
      widget.textFocusNode.unfocus();
    }
    _keyboardShown = shown;
  }

  @override
  void didUpdateWidget(covariant TvTextFieldFocus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.textFocusNode != oldWidget.textFocusNode) {
      oldWidget.textFocusNode.removeListener(_onTextFocusChange);
      widget.textFocusNode.addListener(_onTextFocusChange);
    }
  }

  void _activate() {
    setState(() => _activated = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.textFocusNode.requestFocus();
    });
  }

  void _onTextFocusChange() {
    if (!widget.textFocusNode.hasFocus && _activated) {
      setState(() => _activated = false);
      // Unless focus already went on to another control.
      if (FocusManager.instance.primaryFocus is FocusScopeNode) {
        _outerFocus.requestFocus();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.textFocusNode.removeListener(_onTextFocusChange);
    _outerFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Off TV the field is tapped and typed into directly; the frame would
    // only get in the way (and keep the field from taking focus).
    if (!_isTV(context, listen: true)) return widget.child;
    return Focus(
      focusNode: _outerFocus,
      onFocusChange: (bool focused) {
        if (!focused) _enterPressed = false;
      },
      onKeyEvent: (node, event) {
        // Keys typed in the field come up through here too.
        if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.select) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          _activate();
          return KeyEventResult.handled;
        }
        // Enter waits for its release: the on-screen keyboard, open by then,
        // would take that as its own Enter, and submit the field.
        if (_isEnter(event.logicalKey)) {
          if (event is KeyDownEvent) {
            _enterPressed = true;
          } else if (event is KeyUpEvent && _enterPressed) {
            _enterPressed = false;
            _activate();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: ListenableBuilder(
        listenable: _outerFocus,
        builder: (context, child) => Container(
          foregroundDecoration: _outerFocus.hasFocus && !_activated
              ? BoxDecoration(
                  border: Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(widget.borderRadius),
                )
              : null,
          child: ExcludeFocus(excluding: !_activated, child: widget.child),
        ),
      ),
    );
  }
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

  bool _lastKeyWasArrow = false;

  /// Whether the focused text field is being typed in with a physical keyboard,
  /// which then keeps Enter.
  bool _typing = false;

  /// Whether releasing Enter opens the on-screen keyboard.
  bool _enterOpens = false;

  /// Where focus last was, and on which page, to go back near it. Null while
  /// the app starts: its list focuses its first row once loaded.
  FocusNode? _lastControl;
  Rect? _lastRect;
  FocusScopeNode? _lastScope;

  /// What [_lastControl] is, looked up once when it gets focus rather than on
  /// every frame.
  bool _lastIsTextInput = false;
  bool _lastDrawsOwnRing = false;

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
  /// the field, left and right once the cursor is at that end of the text, and
  /// SELECT or Enter brings the keyboard back.
  KeyEventResult _onKeyEvent(KeyEvent event) {
    if (!_isTV(context, listen: false)) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      if (!_isEnter(event.logicalKey) || !_enterOpens) {
        return KeyEventResult.ignored;
      }
      _enterOpens = false;
      if (focusedTextInput() != null) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.show');
      }
      return KeyEventResult.handled;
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
    final FocusNode? field = focusedTextInput();
    if (field == null ||
        // Down goes into the suggestions; from there every key is theirs.
        _hasOpenSuggestions(
          field,
          highlighted: direction != TraversalDirection.down,
        )) {
      return KeyEventResult.ignored;
    }
    if (_typesText(event)) _typing = true;
    if ((direction == TraversalDirection.left ||
            direction == TraversalDirection.right) &&
        _cursorCanMove(field, direction!)) {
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
    } else if (_isEnter(event.logicalKey) &&
        !_typing &&
        !_keyboardShown) {
      // What some remotes send for OK. The keyboard opens once it is released:
      // an open one would take the release as its own Enter, and submit.
      _enterOpens = true;
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Whether [event] types a character. The remote's arrows and OK don't, and
  /// the on-screen keyboard sends no key events for its text.
  static bool _typesText(KeyEvent event) {
    final int? code = event.character?.runes.firstOrNull;
    return code != null && code >= 0x20 && code != 0x7f;
  }

  /// Measures after every frame while something has focus, so the ring follows
  /// scrolling and layout changes. A post-frame callback doesn't ask for a
  /// frame, so an idle screen costs nothing.
  void _track() {
    if (_tracking || !_isTV(context, listen: false)) return;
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
      _typing = false;
      _scrollIntoView(focused);
      // Moving through a text field doesn't open the keyboard; SELECT does.
      if (_lastKeyWasArrow &&
          focusedTextInput() != null) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      }
      // A field that Enter opened (a search, a dialog's first field): its
      // keyboard waits for the release too.
      if (focusedTextInput() != null &&
          HardwareKeyboard.instance.logicalKeysPressed.any(_isEnter)) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
        _enterOpens = true;
      }
      _refocusTimer?.cancel();
      _refocusTimer = null;
    }
    final bool onControl = focused != null && focused is! FocusScopeNode;
    if (onControl) {
      if (focused != _lastControl) {
        _lastControl = focused;
        _lastIsTextInput = _isTextInput(focused);
        _lastDrawsOwnRing = _drawsOwnRing(focused);
      }
      _lastScope = focused.nearestScope;
    }
    final bool waits =
        !onControl &&
        focused != null &&
        !_isCovered(focused) &&
        _waitsForLastControl(focused);
    final Rect? rect = onControl || waits
        ? _screenRectOf(_lastControl, isTextInput: _lastIsTextInput)
        : null;
    if (rect != null) _lastRect = rect;
    // Set once per frame: every change repaints, and so asks for a frame.
    _focusRect.value = _showsRing(rect) ? rect : null;
    if (waits) {
      if (_lastControl!.canRequestFocus) _lastControl!.requestFocus();
    } else if (_lastControl != null &&
        (!onControl || _isCovered(focused))) {
      // Not at once: a page or dialog that opens may be about to focus a
      // control of its own.
      _refocusTimer ??= Timer(const Duration(milliseconds: 300), _refocus);
    }
    if (focused != null) {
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

  /// Whether the on-screen keyboard is open. One that floats over the app
  /// doesn't show here.
  bool get _keyboardShown => View.of(context).viewInsets.bottom > 0;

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
        !_lastIsTextInput &&
        // Not one on a tab or button that was hidden instead.
        control.ancestors.every(
          (FocusNode node) => node.descendantsAreFocusable,
        );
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

  /// Focuses a control when none has focus, or the one that has it is on a
  /// covered page: the first one on a page that opened without any, or the
  /// nearest to one that went away.
  void _refocus() {
    _refocusTimer = null;
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    if (!mounted || focused == null) return;
    if (_isCovered(focused)) {
      final FocusScopeNode covered = focused.nearestScope!;
      final FocusScopeNode? front = covered.enclosingScope?.descendants
          .whereType<FocusScopeNode>()
          .where(
            (FocusScopeNode scope) =>
                scope.enclosingScope == covered.enclosingScope &&
                scope.canRequestFocus &&
                !scope.skipTraversal,
          )
          .lastOrNull;
      // A page that has had focus goes back to where it was by itself.
      final FocusNode? control = front == null || front.focusedChild != null
          ? front
          : _nearestControl(front) ?? front;
      control?.requestFocus();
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
        : Directionality.of(context) == TextDirection.rtl
        ? screen.topRight & Size.zero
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

  /// Right (left in right-to-left languages), with nothing else on the row,
  /// goes to the page's floating button on that side (Save, say). It floats over
  /// the end of the content, so the arrows would only find it past that.
  KeyEventResult _onUnhandledKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || !_isTV(context, listen: false)) {
      return KeyEventResult.ignored;
    }
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    final BuildContext? focusedContext = focused?.context;
    if (focused == null ||
        focusedContext == null ||
        focused is FocusScopeNode ||
        _isTextInput(focused)) {
      return KeyEventResult.ignored;
    }
    final bool rtl = Directionality.of(focusedContext) == TextDirection.rtl;
    if (event.logicalKey !=
        (rtl ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight)) {
      return KeyEventResult.ignored;
    }
    final Rect from = focused.rect;
    FocusNode? action;
    for (final FocusNode node
        in focused.nearestScope?.traversalDescendants ?? const <FocusNode>[]) {
      final Rect rect = node.rect;
      if (node.context?.findAncestorWidgetOfExactType<FloatingActionButton>() !=
          null) {
        // The lowest one: the main action goes under the smaller ones. One at
        // the other side (Update all) isn't where the arrow points.
        if (_isOnPageOf(node, focusedContext) &&
            (rtl
                ? rect.center.dx < from.center.dx
                : rect.center.dx > from.center.dx) &&
            (action == null || rect.bottom > action.rect.bottom)) {
          action = node;
        }
      } else if ((rtl
              ? rect.center.dx < from.left
              : rect.center.dx > from.right) &&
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

  /// Whether [button]'s [Scaffold] also holds [context]. The navigation rail is
  /// outside it, and from there the arrow has to enter the page first.
  static bool _isOnPageOf(FocusNode button, BuildContext context) {
    final ScaffoldState? page = button.context
        ?.findAncestorStateOfType<ScaffoldState>();
    bool found = false;
    context.visitAncestorElements((Element element) {
      found = element is StatefulElement && element.state == page;
      return !found;
    });
    return found;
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

  static bool _drawsOwnRing(FocusNode node) {
    final BuildContext? context = node.context;
    return context != null &&
        (context.findAncestorWidgetOfExactType<TvFocusRing>() != null ||
            context.findAncestorWidgetOfExactType<TvTextFieldFocus>() != null ||
            context.findAncestorWidgetOfExactType<TVSliderWrapper>() != null);
  }

  /// Whether [_lastControl], at [rect], needs the ring: not when it draws its
  /// own, nor in a text field being typed in, where the cursor shows.
  bool _showsRing(Rect? rect) {
    final RenderObject? self = context.findRenderObject();
    return rect != null &&
        !_lastDrawsOwnRing &&
        !(_lastIsTextInput && _keyboardShown) &&
        self is RenderBox &&
        rect.overlaps(Offset.zero & self.size);
  }

  /// Where [node]'s control is on screen, or null when no control has focus
  /// (a focused scope) or this isn't a TV. [isTextInput] saves looking it up.
  Rect? _screenRectOf(FocusNode? node, {bool? isTextInput}) {
    final BuildContext? nodeContext = node?.context;
    if (nodeContext == null ||
        node is FocusScopeNode ||
        !nodeContext.mounted ||
        !_isTV(context, listen: false)) {
      return null;
    }
    final RenderObject? target = isTextInput ?? _isTextInput(node!)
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
