import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/liquid_glass_surface.dart';
import 'package:obtainium/providers/settings_provider.dart'
    show hapticSelection;
import 'package:obtainium/theme.dart';
import 'package:obtainium/theme/app_form_field_styles.dart';

double appDropdownMenuWidth(
  BuildContext context,
  Iterable<String> labels, {
  TextStyle? style,
  double horizontalPadding = 96,
  double minWidth = 120,
  double maxWidthInset = 48,
}) {
  final TextStyle? effectiveStyle =
      style ?? Theme.of(context).textTheme.bodyLarge;
  double maxTextWidth = 0;
  for (final String label in labels) {
    final textPainter = TextPainter(
      text: TextSpan(text: label, style: effectiveStyle),
      textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    if (textPainter.width > maxTextWidth) {
      maxTextWidth = textPainter.width;
    }
  }
  final double availableWidth = math.max(
    0.0,
    MediaQuery.sizeOf(context).width - maxWidthInset,
  );
  final double effectiveMinWidth = math.min(minWidth, availableWidth);
  return (maxTextWidth + horizontalPadding).clamp(
    effectiveMinWidth,
    availableWidth,
  );
}

Widget appDropdownField<T>({
  Key? key,
  required BuildContext context,
  required T? value,
  required List<DropdownMenuItem<T>> items,
  required void Function(T? value) onChanged,
  String? labelText,
  bool enabled = true,
  double borderRadius = 12,
  double? menuWidth,
  bool isDense = true,
  bool updateInternalValueOnChange = true,
  InputDecoration? decoration,
}) {
  final ThemeData theme = Theme.of(context);
  final ColorScheme scheme = theme.colorScheme;
  // Read without subscribing: callers frequently pass an outer page context
  // when building inside a modal bottom sheet callback (not in build()).
  final bool liquidGlass = readLiquidGlassEnabled(context);
  final TextStyle? dropdownTextStyle = theme.textTheme.bodyLarge?.copyWith(
    color: scheme.onSurface,
  );
  final InputDecoration fieldDecoration =
      decoration ??
      appPageDropdownInputDecoration(
        context,
        labelText: labelText,
        borderRadius: borderRadius,
      );

  return FormField<T>(
    key: key,
    initialValue: value,
    builder: (FormFieldState<T> fieldState) {
      if (liquidGlass) {
        return _LiquidGlassDropdownTrigger<T>(
          fieldState: fieldState,
          items: items,
          onChanged: onChanged,
          enabled: enabled,
          borderRadius: borderRadius,
          menuWidth: menuWidth,
          isDense: isDense,
          updateInternalValueOnChange: updateInternalValueOnChange,
          fieldDecoration: fieldDecoration,
          dropdownTextStyle: dropdownTextStyle,
        );
      }

      return ButtonTheme(
        alignedDropdown: true,
        child: InputDecorator(
          decoration: fieldDecoration.copyWith(errorText: fieldState.errorText),
          isEmpty: fieldState.value == null,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: fieldState.value,
              isExpanded: true,
              isDense: isDense,
              // Allow wrapped multi-line labels (narrow screens / large text
              // scales) to grow beyond kMinInteractiveDimension without clipping.
              itemHeight: null,
              menuWidth: menuWidth,
              dropdownColor: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(borderRadius),
              style: dropdownTextStyle,
              iconEnabledColor: scheme.onSurfaceVariant,
              iconDisabledColor: scheme.onSurface.withValues(alpha: 0.38),
              items: items,
              onChanged: enabled
                  ? (T? newValue) {
                      if (updateInternalValueOnChange) {
                        fieldState.didChange(newValue);
                      }
                      onChanged(newValue);
                    }
                  : null,
            ),
          ),
        ),
      );
    },
  );
}

class _LiquidGlassDropdownTrigger<T> extends StatelessWidget {
  const _LiquidGlassDropdownTrigger({
    required this.fieldState,
    required this.items,
    required this.onChanged,
    required this.enabled,
    required this.borderRadius,
    required this.menuWidth,
    required this.isDense,
    required this.updateInternalValueOnChange,
    required this.fieldDecoration,
    required this.dropdownTextStyle,
  });

  final FormFieldState<T> fieldState;
  final List<DropdownMenuItem<T>> items;
  final void Function(T? value) onChanged;
  final bool enabled;
  final double borderRadius;
  final double? menuWidth;
  final bool isDense;
  final bool updateInternalValueOnChange;
  final InputDecoration fieldDecoration;
  final TextStyle? dropdownTextStyle;

  Future<void> _openGlassMenu(BuildContext triggerContext) async {
    if (!enabled || items.isEmpty) return;
    final RenderBox? renderBox =
        triggerContext.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return;

    final Offset globalOffset = renderBox.localToGlobal(Offset.zero);
    final Rect anchorRect = globalOffset & renderBox.size;
    // Capture the local page Theme (e.g. icon-matched AppPage /
    // AdditionalOptionsPage colors) so the Navigator popup route inherits it
    // instead of falling back to the global MaterialApp theme.
    final ThemeData inheritedTheme = Theme.of(triggerContext);

    final _DropdownSelectionResult<T>? selection =
        await Navigator.of(triggerContext).push<_DropdownSelectionResult<T>>(
          _LiquidGlassDropdownRoute<T>(
            anchorRect: anchorRect,
            items: items,
            selectedValue: fieldState.value,
            menuWidth: menuWidth ?? anchorRect.width,
            textStyle: dropdownTextStyle,
            theme: inheritedTheme,
            barrierLabel: MaterialLocalizations.of(triggerContext)
                .modalBarrierDismissLabel,
          ),
        );

    if (selection == null) return;
    selection.onTap?.call();
    if (updateInternalValueOnChange) {
      fieldState.didChange(selection.value);
    }
    onChanged(selection.value);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final DropdownMenuItem<T>? selectedItem = items
        .cast<DropdownMenuItem<T>?>()
        .firstWhere(
          (DropdownMenuItem<T>? item) => item?.value == fieldState.value,
          orElse: () => null,
        );

    final TextStyle effectiveStyle = (dropdownTextStyle ?? const TextStyle())
        .copyWith(
          color: enabled
              ? scheme.onSurface
              : scheme.onSurface.withValues(alpha: 0.38),
        );

    return Builder(
      builder: (BuildContext triggerContext) {
        return Semantics(
          button: true,
          enabled: enabled,
          child: InkWell(
            borderRadius: BorderRadius.circular(borderRadius),
            onTap: enabled
                ? () {
                    hapticSelection();
                    unawaited(_openGlassMenu(triggerContext));
                  }
                : null,
            child: InputDecorator(
              decoration: fieldDecoration.copyWith(
                errorText: fieldState.errorText,
              ),
              isEmpty: fieldState.value == null,
              child: SizedBox(
                height: isDense ? null : kMinInteractiveDimension,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: DefaultTextStyle(
                        style: effectiveStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        child: selectedItem?.child ?? const SizedBox.shrink(),
                      ),
                    ),
                    Icon(
                      Icons.arrow_drop_down,
                      color: enabled
                          ? scheme.onSurfaceVariant
                          : scheme.onSurface.withValues(alpha: 0.38),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DropdownSelectionResult<T> {
  const _DropdownSelectionResult({required this.value, this.onTap});

  final T? value;
  final VoidCallback? onTap;
}

/// Floating Liquid Glass dropdown popup matching Remember/FilePipe's
/// `DropdownMenuGroup` style: blurred translucent glass surface, directional
/// specular rim, and a frosted glass active-item highlight pill with checkmark.
class _LiquidGlassDropdownRoute<T>
    extends PopupRoute<_DropdownSelectionResult<T>> {
  _LiquidGlassDropdownRoute({
    required this.anchorRect,
    required this.items,
    required this.selectedValue,
    required this.menuWidth,
    required this.textStyle,
    required this.theme,
    required this.barrierLabel,
  });

  final Rect anchorRect;
  final List<DropdownMenuItem<T>> items;
  final T? selectedValue;
  final double menuWidth;
  final TextStyle? textStyle;
  final ThemeData theme;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => ExpressiveMotion.short;

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 150);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final MediaQueryData mediaQuery = MediaQuery.of(context);
    final EdgeInsets safePadding = mediaQuery.padding;
    final Size screenSize = mediaQuery.size;
    final bool isRtl = Directionality.of(context) == TextDirection.rtl;

    const double screenMargin = 12.0;
    final double maxMenuWidth = math.max(
      120.0,
      screenSize.width - safePadding.horizontal - screenMargin * 2,
    );
    final double resolvedWidth = math
        .max(menuWidth, anchorRect.width)
        .clamp(120.0, maxMenuWidth);

    final double minLeft = safePadding.left + screenMargin;
    final double maxLeft = math.max(
      minLeft,
      screenSize.width - safePadding.right - screenMargin - resolvedWidth,
    );
    final double preferredLeft = isRtl
        ? anchorRect.right - resolvedWidth
        : anchorRect.left;
    final double left = preferredLeft.clamp(minLeft, maxLeft);

    final double safeTop = safePadding.top + screenMargin;
    final double safeBottom =
        screenSize.height - safePadding.bottom - screenMargin;
    final double availableBelow = math.max(0.0, safeBottom - anchorRect.bottom);
    final double availableAbove = math.max(0.0, anchorRect.top - safeTop);

    // Estimate natural height (~48dp per item + 12dp vertical padding) to decide
    // whether to anchor below or above the trigger.
    final double estimatedHeight = items.length * 48.0 + 16.0;
    final bool openBelow =
        availableBelow >= math.min(estimatedHeight, 260.0) ||
        availableBelow >= availableAbove;
    final double maxMenuHeight = math.max(
      120.0,
      math.min(
        screenSize.height * 0.65,
        openBelow ? availableBelow - 4.0 : availableAbove - 4.0,
      ),
    );

    final double? top = openBelow ? anchorRect.bottom + 4.0 : null;
    final double? bottom = openBelow
        ? null
        : (screenSize.height - anchorRect.top + 4.0);

    final Alignment scaleOrigin = Alignment(
      isRtl ? 1.0 : -1.0,
      openBelow ? -1.0 : 1.0,
    );

    final CurvedAnimation curved = CurvedAnimation(
      parent: animation,
      curve: ExpressiveMotion.emphasized,
      reverseCurve: Curves.easeInCubic,
    );

    return Stack(
      children: <Widget>[
        Positioned(
          left: left,
          top: top,
          bottom: bottom,
          width: resolvedWidth,
          // Keep FadeTransition INSIDE LiquidGlassSurface (never wrapping
          // BackdropFilter): an outer OpacityLayer causes Impeller to skip the
          // backdrop blur until opacity reaches 1.0, creating a two-step snap.
          child: ScaleTransition(
            alignment: scaleOrigin,
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            child: Theme(
              data: theme,
              child: _LiquidGlassMenuCard<T>(
                items: items,
                selectedValue: selectedValue,
                maxHeight: maxMenuHeight,
                textStyle: textStyle,
                contentOpacity: curved,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LiquidGlassMenuCard<T> extends StatelessWidget {
  const _LiquidGlassMenuCard({
    required this.items,
    required this.selectedValue,
    required this.maxHeight,
    required this.textStyle,
    required this.contentOpacity,
  });

  final List<DropdownMenuItem<T>> items;
  final T? selectedValue;
  final double maxHeight;
  final TextStyle? textStyle;
  final Animation<double> contentOpacity;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isDark = scheme.brightness == Brightness.dark;
    final LinearGradient pillRim = liquidGlassRimGradient(scheme);

    final Color selectedFillTop = Color.alphaBlend(
      Colors.white.withValues(alpha: isDark ? 0.14 : 0.34),
      scheme.primaryContainer.withValues(alpha: isDark ? 0.44 : 0.60),
    );
    final Color selectedFillBottom = scheme.primaryContainer.withValues(
      alpha: isDark ? 0.28 : 0.44,
    );

    return Material(
      type: MaterialType.transparency,
      child: LiquidGlassSurface(
        borderRadius: BorderRadius.circular(20),
        tintColor: defaultLiquidGlassTint(
          scheme,
          baseColor: scheme.surfaceContainerHigh,
        ),
        // Balanced frost: softens text directly behind the menu into smooth
        // color washes like Remember's dropdown without looking opaque.
        blurRadius: 8.0,
        rimWidth: 1.0,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: FadeTransition(
            opacity: contentOpacity,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: items.map((DropdownMenuItem<T> item) {
                  final bool isSelected = item.value == selectedValue;
                  final bool itemEnabled = item.enabled;
                  final Color labelColor = !itemEnabled
                      ? scheme.onSurface.withValues(alpha: 0.38)
                      : isSelected
                      ? scheme.onSurface
                      : scheme.onSurface.withValues(
                          alpha: isDark ? 0.86 : 0.84,
                        );
                  final TextStyle itemTextStyle =
                      (textStyle ??
                              Theme.of(context).textTheme.bodyLarge ??
                              const TextStyle())
                          .copyWith(
                            color: labelColor,
                            fontWeight: isSelected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          );

                  Widget rowContent = Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    child: Row(
                      children: <Widget>[
                        SizedBox(
                          width: 24,
                          child: isSelected
                              ? Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                  color: scheme.primary,
                                )
                              : null,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: DefaultTextStyle(
                            style: itemTextStyle,
                            child: item.child,
                          ),
                        ),
                      ],
                    ),
                  );

                  if (isSelected) {
                    rowContent = CustomPaint(
                      foregroundPainter: _GlassMenuPillBorderPainter(
                        gradient: pillRim,
                        radius: 14,
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: <Color>[
                              selectedFillTop,
                              selectedFillBottom,
                            ],
                          ),
                        ),
                        child: rowContent,
                      ),
                    );
                  }

                  return Semantics(
                    selected: isSelected,
                    enabled: itemEnabled,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: itemEnabled
                          ? () {
                              hapticSelection();
                              Navigator.of(context).pop(
                                _DropdownSelectionResult<T>(
                                  value: item.value,
                                  onTap: item.onTap,
                                ),
                              );
                            }
                          : null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: rowContent,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassMenuPillBorderPainter extends CustomPainter {
  const _GlassMenuPillBorderPainter({
    required this.gradient,
    required this.radius,
  });

  final LinearGradient gradient;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect bounds = Offset.zero & size;
    final RRect pill = RRect.fromRectAndRadius(
      bounds.deflate(0.4),
      Radius.circular(radius),
    );
    final Paint paint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..shader = gradient.createShader(bounds);
    canvas.drawRRect(pill, paint);
  }

  @override
  bool shouldRepaint(covariant _GlassMenuPillBorderPainter oldDelegate) {
    return oldDelegate.gradient != gradient || oldDelegate.radius != radius;
  }
}
