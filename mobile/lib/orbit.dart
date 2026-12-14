import 'dart:math' as math;
import 'dart:ui' show PointMode;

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

/// A single canvas layer for the dial and its staggered pulse.
class SignalDial extends StatefulWidget {
  const SignalDial({super.key, required this.color, this.size = 176});

  final Color color;
  final double size;

  @override
  State<SignalDial> createState() => _SignalDialState();
}

class _SignalDialState extends State<SignalDial>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 860),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.value = 1;
    } else if (_pulse.isDismissed) {
      _pulse.forward();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _SignalPainter(widget.color, _pulse),
      ),
    ),
  );
}

class _SignalPainter extends CustomPainter {
  _SignalPainter(this.color, this.pulse) : super(repaint: pulse);

  final Color color;
  final Animation<double> pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide * .42;
    final ring = Rect.fromCircle(center: center, radius: radius);
    final progress = Curves.easeOutCubic.transform(pulse.value);
    final paint = Paint();

    paint.shader = RadialGradient(
      colors: [color.withValues(alpha: .23), color.withValues(alpha: 0)],
    ).createShader(ring.inflate(radius * .15));
    canvas.drawCircle(center, radius * 1.15, paint);
    paint.shader = null;

    // Draw the marks as two point batches, independent of Flutter layout.
    final idle = <Offset>[];
    final bright = <Offset>[];
    for (var row = -5; row <= 5; row++) {
      for (var column = -5; column <= 5; column++) {
        final distance = math.sqrt(row * row + column * column);
        if (distance > 5.3) continue;
        final point = center + Offset(column * radius / 7, row * radius / 7);
        final arm =
            row.abs() + column.abs() <= 4 &&
            (row.abs() <= 1 || column.abs() <= 1);
        final lit = distance / 6 <= progress && arm;
        (lit ? bright : idle).add(point);
      }
    }
    paint.strokeCap = StrokeCap.round;
    paint.strokeWidth = 2;
    paint.color = color.withValues(alpha: .26);
    canvas.drawPoints(PointMode.points, idle, paint);
    paint.strokeWidth = 3.2;
    paint.color = color.withValues(alpha: .9);
    canvas.drawPoints(PointMode.points, bright, paint);

    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color.withValues(alpha: .22);
    canvas.drawCircle(center, radius * .9, paint);
    canvas.drawCircle(center, radius * 1.10, paint);
    for (var index = 0; index < 36; index++) {
      final angle = index * math.pi / 18;
      final direction = Offset(math.cos(angle), math.sin(angle));
      final span = index % 3 == 0 ? .065 : .032;
      canvas.drawLine(
        center + direction * radius,
        center + direction * radius * (1 - span),
        paint,
      );
    }
    paint.strokeWidth = 2.4;
    for (var index = 0; index < 5; index++) {
      final start = -math.pi / 2 + index * math.pi * 2 / 5;
      paint.color = color.withValues(alpha: .46 + .12 * (index % 3));
      canvas.drawArc(
        ring,
        start,
        (math.pi * 2 / 5 - .13) * progress,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SignalPainter old) =>
      old.color != color || old.pulse != pulse;
}

/// Consecutive entrance beats share a short duration and honor reduced motion.
class EntranceBeat extends StatelessWidget {
  const EntranceBeat({super.key, required this.child, required this.index});

  final Widget child;
  final int index;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final start = index * .12;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 480),
      curve: Interval(start, start + .58, curve: Curves.easeOutCubic),
      child: child,
      builder: (context, progress, child) => Opacity(
        opacity: .36 + .64 * progress,
        child: Transform.translate(
          offset: Offset(0, 9 * (1 - progress)),
          child: child,
        ),
      ),
    );
  }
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

/// Separate paint layer so message layout and scrolling stay independent.
class ChatSky extends StatefulWidget {
  const ChatSky({super.key});

  @override
  State<ChatSky> createState() => _ChatSkyState();
}

class _ChatSkyState extends State<ChatSky> with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 36),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _phase.stop();
    } else if (!_phase.isAnimating) {
      _phase.repeat();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        painter: _ChatSkyPainter(_phase, Theme.of(context).colorScheme.primary),
        willChange: _phase.isAnimating,
      ),
    ),
  );
}

class _ChatSkyPainter extends CustomPainter {
  _ChatSkyPainter(this.phase, this.color) : super(repaint: phase);

  final Animation<double> phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final unit = math.min(size.shortestSide, 520.0);
    final ink = Paint();
    final turn = phase.value * 2 * math.pi;
    canvas.translate(size.width / 2, size.height * .48);
    for (var i = 0; i < 3; i++) {
      canvas.save();
      canvas.rotate(-1.14 + i * .72);
      final orbit = Rect.fromCenter(
        center: Offset.zero,
        width: unit * 1.32,
        height: unit * (.49 + .08 * i),
      );
      ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = .85
        ..color = color.withValues(alpha: .16);
      canvas.drawOval(orbit, ink);
      final direction = i == 1 ? -2 : 1;
      final angle = turn * direction + i * 2.2 + .75;
      ink.style = PaintingStyle.fill;
      for (var j = 0; j < 10; j++) {
        final a = angle - direction.sign * j * .055;
        final point = Offset(
          orbit.right * math.cos(a),
          orbit.bottom * math.sin(a),
        );
        if (j == 0) {
          ink.color = color.withValues(alpha: .12);
          canvas.drawCircle(point, 8, ink);
        }
        ink.color = color.withValues(alpha: .72 - j * .075);
        canvas.drawCircle(point, j == 0 ? 2.8 : 1.6 - j * .12, ink);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ChatSkyPainter old) =>
      old.phase != phase || old.color != color;
}
