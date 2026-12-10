import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'orbit_web_stub.dart' if (dart.library.js_interop) 'orbit_web.dart';

/// Decorative geometry used across the app. It has no hit targets or semantics.
class OrbitArt extends StatelessWidget {
  const OrbitArt({
    super.key,
    required this.color,
    this.progress,
    this.background = false,
  });

  final Color color;
  final Animation<double>? progress;
  final bool background;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        painter: _OrbitPainter(color, progress, background),
        size: Size.infinite,
      ),
    ),
  );
}

class _OrbitPainter extends CustomPainter {
  _OrbitPainter(this.color, this.progress, this.background)
    : super(repaint: progress);

  final Color color;
  final Animation<double>? progress;
  final bool background;

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress?.value ?? 1;
    final center = background
        ? Offset(size.width * .74, size.height * .43)
        : size.center(Offset.zero);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(center.dx, center.dy);
    final radius = size.width * (background ? .54 : .45);
    final verticalRadius = size.shortestSide * (background ? .24 : .22);
    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: background ? .13 : .21),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: radius));
    canvas.drawCircle(Offset.zero, radius, glow);

    const angles = [-.52, .31, -.91];
    for (var i = 0; i < angles.length; i++) {
      final ellipse = Rect.fromCenter(
        center: Offset.zero,
        width: radius * 2 * (.82 + .18 * t),
        height: verticalRadius * (2 - i * .15),
      );
      canvas.save();
      canvas.rotate(angles[i] + (1 - t) * .28);
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = color.withValues(
          alpha: (background ? .18 : .46) * (.55 + .45 * t),
        );
      canvas.drawOval(ellipse, stroke);
      final angle = i * 2.4 + t * 1.65;
      final point = Offset(
        ellipse.width / 2 * math.cos(angle),
        ellipse.height / 2 * math.sin(angle),
      );
      canvas.drawCircle(
        point,
        i == 0 ? 3 : 1.8,
        Paint()..color = color.withValues(alpha: background ? .7 : .95),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitPainter old) =>
      old.color != color ||
      old.progress != progress ||
      old.background != background;
}

class OrbitBackdrop extends StatelessWidget {
  const OrbitBackdrop({
    super.key,
    required this.child,
    this.showOrbits = false,
  });

  final Widget child;
  final bool showOrbits;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(.78, -.95),
              radius: 1.12,
              colors: [
                Color.alphaBlend(
                  colors.primary.withValues(alpha: .13),
                  theme.scaffoldBackgroundColor,
                ),
                theme.scaffoldBackgroundColor,
              ],
            ),
          ),
        ),
        if (showOrbits)
          Positioned(
            top: 0,
            right: 0,
            width: MediaQuery.sizeOf(context).width.clamp(320, 900).toDouble(),
            height: 480,
            child: OrbitArt(color: colors.primary, background: true),
          ),
        child,
      ],
    );
  }
}

class MatchOrbit extends StatefulWidget {
  const MatchOrbit({super.key, required this.left, required this.right});

  final Widget left;
  final Widget right;

  @override
  State<MatchOrbit> createState() => _MatchOrbitState();
}

class _MatchOrbitState extends State<MatchOrbit>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 760),
  );
  late final Animation<double> _arrival = _controller.drive(
    CurveTween(curve: Curves.easeOutCubic),
  );
  void Function()? _stopWebOrbit;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
      _stopWebOrbit?.call();
      _started = true;
    } else if (!_started) {
      _started = true;
      _controller.forward();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || MediaQuery.disableAnimationsOf(context)) return;
        final box = context.findRenderObject();
        if (box is! RenderBox || !box.hasSize) return;
        final origin = box.localToGlobal(Offset.zero);
        _stopWebOrbit = playWebOrbit(
          origin.dx,
          origin.dy,
          box.size.width,
          box.size.height,
        );
      });
    }
  }

  @override
  void dispose() {
    _stopWebOrbit?.call();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const glow = Color(0xffdfbcff);
    return SizedBox(
      height: 184,
      child: Stack(
        fit: StackFit.expand,
        children: [
          OrbitArt(color: glow, progress: _arrival),
          AnimatedBuilder(
            animation: _arrival,
            builder: (context, _) {
              final offset = (1 - _arrival.value) * 55;
              return Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Transform.translate(
                    offset: Offset(-offset, 0),
                    child: Transform.rotate(
                      angle: -.11 * _arrival.value,
                      child: widget.left,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Transform.translate(
                    offset: Offset(offset, 0),
                    child: Transform.rotate(
                      angle: .11 * _arrival.value,
                      child: widget.right,
                    ),
                  ),
                ],
              );
            },
          ),
          const Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color(0xff452864),
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(color: Color(0x99cc8aff), blurRadius: 23),
                ],
              ),
              child: Padding(
                padding: EdgeInsets.all(9),
                child: Icon(Icons.auto_awesome_rounded, color: glow, size: 23),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
