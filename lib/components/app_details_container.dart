import 'package:animations/animations.dart';
import 'package:material_ui/material_ui.dart';

/// The stock Material container transform used by app cards and their details.
class AppDetailsContainer extends StatelessWidget {
  const AppDetailsContainer({
    super.key,
    required this.closedShape,
    this.closedColor = Colors.transparent,
    required this.closedBuilder,
    required this.openBuilder,
  });

  final ShapeBorder closedShape;
  final Color closedColor;
  final CloseContainerBuilder closedBuilder;
  final WidgetBuilder openBuilder;

  @override
  Widget build(BuildContext context) {
    final surfaceColor = Theme.of(context).colorScheme.surface;
    // OpenContainer calls openBuilder on every animation tick. Keep the child
    // widget stable so those ticks only transform the existing details page.
    // Builder still gives the page the route's context, and inherited settings
    // and provider changes can rebuild it normally.
    final openContent = Builder(builder: openBuilder);
    return OpenContainer<void>(
      closedColor: closedColor,
      openColor: surfaceColor,
      // animations 3 uses material_ui's separate Theme, which otherwise falls
      // back to a light canvas even when this app's Flutter Theme is dark.
      middleColor: surfaceColor,
      closedElevation: 0,
      openElevation: 0,
      // Keep the card visible until details cover it, including on return.
      transitionType: ContainerTransitionType.fade,
      transitionDuration: const Duration(milliseconds: 320),
      closedShape: closedShape,
      tappable: false,
      openBuilder: (context, closeContainer) => openContent,
      closedBuilder: closedBuilder,
    );
  }
}
