import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:material_ui/material_ui.dart';
import 'appearance.dart';

import 'orbit_web_stub.dart' if (dart.library.js_interop) 'orbit_web.dart';

Path _heart(double w, double h) => Path()
  ..moveTo(0, -h * .31)
  ..cubicTo(-w * .26, -h * .76, -w * .72, -h * .31, -w * .36, h * .16)
  ..cubicTo(-w * .24, h * .32, -w * .09, h * .42, 0, h * .5)
  ..cubicTo(w * .09, h * .42, w * .24, h * .32, w * .36, h * .16)
  ..cubicTo(w * .72, -h * .31, w * .26, -h * .76, 0, -h * .31)
  ..close();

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
  Widget build(BuildContext context) => appearance.simple
      ? const SizedBox.shrink()
      : IgnorePointer(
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
    if (size.isEmpty) return;
    final t = progress?.value ?? 1;
    final w = math.min(size.width * .94, size.height * 1.72);
    final h = math.min(size.height * .91, w * .92);
    canvas.translate(size.width * (background ? 0.71 : .5), size.height * .5);
    canvas.scale(.78 + .22 * t);
    final heart = _heart(w, h);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: background ? 0.09 : .26),
          color.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromCenter(center: Offset.zero, width: w, height: h));
    canvas.drawPath(heart, paint);
    paint
      ..shader = null
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    for (var i = 0; i < 3; i++) {
      paint.color = color.withValues(
        alpha: (background ? 0.12 : .72) / (i + 1),
      );
      canvas.drawPath(heart, paint);
      canvas.scale(.92);
    }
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
                  colors.primary.withValues(alpha: appearance.simple ? 0 : .13),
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
    duration: const Duration(milliseconds: 940),
  );
  late final Animation<double> _arrival = _controller.drive(
    CurveTween(curve: const Interval(.12, .93, curve: Curves.easeInOutSine)),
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
      // Start after layout so a slow initial paint cannot consume the entrance.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || MediaQuery.disableAnimationsOf(context)) return;
        _controller.addListener(_burstWhenReady);
        _controller.forward();
      });
    }
  }

  void _burstWhenReady() {
    if (_controller.value < .53) return;
    _controller.removeListener(_burstWhenReady);
    if (_controller.value > .82 || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (!mounted || MediaQuery.disableAnimationsOf(context)) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final origin = box.localToGlobal(Offset.zero);
    _stopWebOrbit = playWebOrbit(
      origin.dx,
      origin.dy,
      box.size.width,
      box.size.height,
      Theme.of(context).colorScheme.primary.toARGB32(),
    );
  }

  @override
  void dispose() {
    _stopWebOrbit?.call();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glow = Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: 184,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ScaleTransition(
            scale: Tween(begin: .78, end: 1.0).animate(_arrival),
            child: OrbitArt(color: glow),
          ),
          AnimatedBuilder(
            animation: _arrival,
            builder: (context, _) {
              final offset = (1 - _arrival.value) * 34;
              return Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Transform.translate(
                    offset: Offset(-offset, 0),
                    child: Transform.rotate(
                      angle: -.11 * _arrival.value,
                      child: RepaintBoundary(child: widget.left),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Transform.translate(
                    offset: Offset(offset, 0),
                    child: Transform.rotate(
                      angle: .11 * _arrival.value,
                      child: RepaintBoundary(child: widget.right),
                    ),
                  ),
                ],
              );
            },
          ),
          Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.onPrimary,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(color: glow.withValues(alpha: .55), blurRadius: 23),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(9),
                child: Icon(Icons.favorite_rounded, color: glow, size: 23),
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
    if (size.isEmpty) return;
    final unit = math.min(size.shortestSide, 520.0);
    if (_unit != unit) {
      _unit = unit;
      _path = _heart(unit, unit * .87);
      final metric = _path.computeMetrics().first;
      _samples = List.generate(
        160,
        (i) => metric.getTangentForOffset(metric.length * i / 160)!.position,
      );
    }
    final ink = Paint();
    canvas.translate(size.width / 2, size.height * .48);
    for (var i = 0; i < 3; i++) {
      ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15
        ..color = color.withValues(alpha: .24 - i * .055);
      canvas.drawPath(_path, ink);
      final direction = i == 1 ? -2 : 1;
      ink.style = PaintingStyle.fill;
      for (var j = 0; j < 10; j++) {
        final t =
            (phase.value * direction + i * .32 - direction.sign * j * .008) % 1;
        final index = t * _samples.length;
        final base = index.floor();
        final point = Offset.lerp(
          _samples[base],
          _samples[(base + 1) % _samples.length],
          index - base,
        )!;
        if (j == 0) {
          ink.color = color.withValues(alpha: .12);
          canvas.drawCircle(point, 8, ink);
        }
        ink.color = color.withValues(alpha: .72 - j * .075);
        canvas.drawCircle(point, j == 0 ? 2.8 : 1.6 - j * .12, ink);
      }
      canvas.scale(.88);
    }
  }

  double _unit = 0;
  late Path _path;
  late List<Offset> _samples;

  @override
  bool shouldRepaint(_ChatSkyPainter old) =>
      old.phase != phase || old.color != color;
}
