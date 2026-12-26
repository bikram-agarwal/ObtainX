import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// A single page clock drives every visible card. Paint only, without changing
/// the row's geometry, building individual particle widgets or copying pixels.
class HistoryDissolve extends StatelessWidget {
  const HistoryDissolve({
    super.key,
    required this.animation,
    required this.seed,
    required this.child,
  });

  final Animation<double> animation;
  final int seed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final field = _Field(seed, Directionality.of(context) == TextDirection.rtl);
    return RepaintBoundary(
      child: CustomPaint(
        foregroundPainter: _Fragments(animation, field, scheme),
        child: ClipPath(
          clipBehavior: Clip.hardEdge,
          clipper: _Erosion(animation, field),
          child: child,
        ),
      ),
    );
  }
}

class _Field {
  const _Field(this.seed, this.rtl);
  final int seed;
  final bool rtl;
  static const cell = 8.0;

  // Stable noise keeps each fragment attached to the same patch of the card.
  double noise(int x, int y) {
    final n = (x * 374761393 + y * 668265263 + seed * 1274126177) & 0x7fffffff;
    return (((n ^ (n >> 13)) * 1274126177) & 0xffff) / 65536;
  }

  double release(int x, int y, int columns) {
    final across = (x + 0.5) / columns;
    return 0.08 * (seed % 7) / 6 +
        0.36 * (rtl ? across : 1 - across) +
        0.22 * noise(x, y);
  }
}

class _Erosion extends CustomClipper<Path> {
  _Erosion(this.clock, this.field) : super(reclip: clock);

  final Animation<double> clock;
  final _Field field;

  @override
  Path getClip(Size size) {
    const cell = _Field.cell;
    final columns = (size.width / cell).ceil();
    final path = Path();
    for (var y = 0; y * cell < size.height; y++) {
      // Combine adjacent intact cells into a single strip.
      var start = 0;
      for (var x = 0; x <= columns; x++) {
        if (x < columns && clock.value < field.release(x, y, columns)) {
          continue;
        }
        if (start < x) {
          path.addRect(
            Rect.fromLTWH(start * cell, y * cell, (x - start) * cell, cell),
          );
        }
        start = x + 1;
      }
    }
    return path;
  }

  @override
  bool shouldReclip(_Erosion oldClipper) =>
      oldClipper.clock != clock || oldClipper.field != field;
}

class _Fragments extends CustomPainter {
  _Fragments(this.clock, this.field, this.scheme) : super(repaint: clock);

  final Animation<double> clock;
  final _Field field;
  final ColorScheme scheme;

  @override
  void paint(Canvas canvas, Size size) {
    const cell = _Field.cell;
    final columns = (size.width / cell).ceil();
    final paint = Paint();
    final direction = field.rtl ? -1 : 1;
    for (var y = 0; y * cell < size.height; y++) {
      for (var x = y % 2; x < columns; x += 2) {
        final age = (clock.value - field.release(x, y, columns)) / 0.34;
        if (age <= 0 || age >= 1) continue;
        final scatter = field.noise(x + 47, y);
        final weight = field.noise(x, y + 29);
        final drift = Curves.easeOut.transform(age);
        final center = Offset(
          (x + 0.5) * cell + direction * drift * (10 + 38 * scatter),
          (y + 0.5) * cell - drift * (6 + weight * 36) + 10 * age * age,
        );
        final color = scatter > 0.7 ? scheme.primary : scheme.onSurfaceVariant;
        paint.color = color.withValues(alpha: 0.68 * (1 - age));
        canvas.drawCircle(
          center,
          (1.1 + 1.8 * weight) * math.sqrt(1 - age),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Fragments oldDelegate) =>
      oldDelegate.clock != clock ||
      oldDelegate.field != field ||
      oldDelegate.scheme != scheme;
}
