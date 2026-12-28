import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/app_smooth_surface.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/theme/app_page_icon_colors.dart';
import 'package:provider/provider.dart';

/// Shared card surface for app details and editors.
class AppPageSectionSurface extends StatelessWidget {
  const AppPageSectionSurface({
    super.key,
    required this.child,
    this.backgroundColor,
    this.padding = EdgeInsets.zero,
    this.showStandardBorder = false,
    this.clipContent = false,
    this.glassReflection = false,
  });

  final Widget child;
  final Color? backgroundColor;
  final EdgeInsetsGeometry padding;
  final bool showStandardBorder;
  final bool clipContent;
  final bool glassReflection;

  @override
  Widget build(BuildContext context) {
    final (liquidGlass, reduceVisualEffects, _) = context
        .select<SettingsProvider, (bool, bool, double)>(
          (settings) => (
            settings.liquidGlassEnabled,
            settings.reduceVisualEffects,
            settings.cardCornerScale,
          ),
        );
    final BoxDecoration decoration = appPageSectionCardDecoration(context);
    final BorderRadius radius =
        decoration.borderRadius?.resolve(Directionality.of(context)) ??
        BorderRadius.zero;
    final BorderSide? standardBorder = showStandardBorder
        ? (decoration.border as Border?)?.top
        : null;
    final List<BoxShadow> shadows = decoration.boxShadow ?? const [];

    // Section cards share a scroll sliver. Retain their painting as they move.
    return RepaintBoundary(
      child: AppSmoothRoundedSurface(
        backgroundColor:
            backgroundColor ?? decoration.color ?? Colors.transparent,
        borderRadius: radius.topLeft.x,
        borderColor: standardBorder?.color,
        borderWidth: standardBorder?.width ?? 1,
        padding: showStandardBorder ? decoration.padding.add(padding) : padding,
        boxShadow: liquidGlass
            ? [
                for (final shadow in shadows)
                  shadow
                      .scale(0.75)
                      .copyWith(
                        color: shadow.color.withValues(
                          alpha: shadow.color.a * 0.55,
                        ),
                      ),
              ]
            : shadows,
        liquidGlass: liquidGlass,
        glassReflection: glassReflection,
        clipContent: clipContent && !reduceVisualEffects,
        child: child,
      ),
    );
  }
}
