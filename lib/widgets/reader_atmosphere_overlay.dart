import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

enum ReaderAtmosphere { off, rain, snow, dust, petals }

/// Screen-space weather layer for the reader. Particles sit above the page and
/// never touch page pixels, so the layer works identically for online pages,
/// downloaded CBZ chapters, colour filters and the experimental parallax mode.
class ReaderAtmosphereOverlay extends StatefulWidget {
  const ReaderAtmosphereOverlay({
    super.key,
    required this.atmosphere,
    this.intensity = 0.6,
    this.active = true,
  });

  final ReaderAtmosphere atmosphere;
  final double intensity;
  final bool active;

  @override
  State<ReaderAtmosphereOverlay> createState() => _ReaderAtmosphereOverlayState();
}

class _ReaderAtmosphereOverlayState extends State<ReaderAtmosphereOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _time = ValueNotifier<double>(0);
  double _timeOffset = 0;
  List<_AtmosphereParticle> _particles = const [];

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _rebuildParticles();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ReaderAtmosphereOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.atmosphere != widget.atmosphere) {
      _rebuildParticles();
    }
    if (oldWidget.active != widget.active) {
      _syncTicker();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    _time.value = _timeOffset + elapsed.inMicroseconds / 1000000.0;
  }

  void _syncTicker() {
    final shouldRun = widget.active &&
        widget.atmosphere != ReaderAtmosphere.off &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused;
    if (shouldRun) {
      if (!_ticker.isActive) {
        _timeOffset = _time.value;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  void _rebuildParticles() {
    final count = switch (widget.atmosphere) {
      ReaderAtmosphere.off => 0,
      ReaderAtmosphere.rain => 72,
      ReaderAtmosphere.snow => 54,
      ReaderAtmosphere.dust => 46,
      ReaderAtmosphere.petals => 30,
    };
    if (count == 0) {
      _particles = const [];
      return;
    }
    final random = math.Random(1000 + widget.atmosphere.index * 37);
    _particles = List<_AtmosphereParticle>.generate(count, (_) {
      return switch (widget.atmosphere) {
        ReaderAtmosphere.rain => _AtmosphereParticle(
            x: random.nextDouble(),
            y: random.nextDouble(),
            size: 0.7 + random.nextDouble() * 0.9,
            speed: 1.05 + random.nextDouble() * 0.75,
            drift: -(0.06 + random.nextDouble() * 0.07),
            sway: 0.0,
            phase: random.nextDouble() * math.pi * 2,
            wobble: 0.0,
            spin: 0.0,
          ),
        ReaderAtmosphere.snow => _AtmosphereParticle(
            x: random.nextDouble(),
            y: random.nextDouble(),
            size: 1.2 + random.nextDouble() * 2.4,
            speed: 0.035 + random.nextDouble() * 0.075,
            drift: (random.nextDouble() - 0.5) * 0.03,
            sway: 0.015 + random.nextDouble() * 0.035,
            phase: random.nextDouble() * math.pi * 2,
            wobble: 0.6 + random.nextDouble() * 1.0,
            spin: 0.0,
          ),
        ReaderAtmosphere.dust => _AtmosphereParticle(
            x: random.nextDouble(),
            y: random.nextDouble(),
            size: 0.8 + random.nextDouble() * 2.0,
            speed: -0.012 - random.nextDouble() * 0.025,
            drift: (random.nextDouble() - 0.3) * 0.018,
            sway: 0.01 + random.nextDouble() * 0.02,
            phase: random.nextDouble() * math.pi * 2,
            wobble: 0.3 + random.nextDouble() * 0.6,
            spin: 0.0,
          ),
        ReaderAtmosphere.petals => _AtmosphereParticle(
            x: random.nextDouble(),
            y: random.nextDouble(),
            size: 3.0 + random.nextDouble() * 4.0,
            speed: 0.045 + random.nextDouble() * 0.07,
            drift: 0.025 + random.nextDouble() * 0.06,
            sway: 0.02 + random.nextDouble() * 0.035,
            phase: random.nextDouble() * math.pi * 2,
            wobble: 0.8 + random.nextDouble() * 0.9,
            spin: 0.6 + random.nextDouble() * 1.3,
          ),
        ReaderAtmosphere.off => _AtmosphereParticle(
            x: 0,
            y: 0,
            size: 0,
            speed: 0,
            drift: 0,
            sway: 0,
            phase: 0,
            wobble: 0,
            spin: 0,
          ),
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active || widget.atmosphere == ReaderAtmosphere.off) {
      return const SizedBox.shrink();
    }
    return RepaintBoundary(
      child: CustomPaint(
        key: ValueKey('atmosphere-paint-${widget.atmosphere.name}'),
        painter: _AtmospherePainter(
          atmosphere: widget.atmosphere,
          intensity: widget.intensity.clamp(0.15, 1.0),
          particles: _particles,
          time: _time,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _AtmosphereParticle {
  const _AtmosphereParticle({
    required this.x,
    required this.y,
    required this.size,
    required this.speed,
    required this.drift,
    required this.sway,
    required this.phase,
    required this.wobble,
    required this.spin,
  });

  final double x;
  final double y;
  final double size;
  final double speed;
  final double drift;
  final double sway;
  final double phase;
  final double wobble;
  final double spin;
}

class _AtmospherePainter extends CustomPainter {
  _AtmospherePainter({
    required this.atmosphere,
    required this.intensity,
    required this.particles,
    required this.time,
  }) : super(repaint: time);

  final ReaderAtmosphere atmosphere;
  final double intensity;
  final List<_AtmosphereParticle> particles;
  final ValueListenable<double> time;

  static double _wrap(double value) => value - value.floorToDouble();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || particles.isEmpty) return;
    final seconds = time.value;
    final visible = (particles.length * (0.35 + 0.65 * intensity)).ceil();
    final count = visible.clamp(1, particles.length);
    final opacity = (0.35 + 0.65 * intensity).clamp(0.0, 1.0);

    if (atmosphere == ReaderAtmosphere.dust) {
      final rect = Offset.zero & size;
      final beam = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: const [
            Color(0x10FFF2CC),
            Color(0x05FFF2CC),
            Color(0x00FFF2CC),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(rect);
      canvas.drawRect(rect, beam);
    }

    for (var i = 0; i < count; i++) {
      final p = particles[i];
      final scale = size.height;
      final progressY = _wrap(p.y + p.speed * seconds);
      final sway = p.sway == 0
          ? 0.0
          : math.sin(seconds * p.wobble * math.pi * 2 + p.phase) * p.sway;
      final progressX = _wrap(p.x + p.drift * seconds + sway);
      final x = progressX * size.width;
      final margin = p.size * (atmosphere == ReaderAtmosphere.rain ? 24 : 4);
      final y = progressY * (scale + margin * 2) - margin;

      switch (atmosphere) {
        case ReaderAtmosphere.rain:
          final length = 14 + p.size * 18;
          final paint = Paint()
            ..color = Color.fromRGBO(207, 232, 255, 0.10 + 0.22 * opacity * p.size.clamp(0.7, 1.4))
            ..strokeWidth = p.size
            ..strokeCap = StrokeCap.round;
          final dx = length * (p.drift / p.speed);
          canvas.drawLine(Offset(x, y), Offset(x + dx, y + length), paint);
        case ReaderAtmosphere.snow:
          final radius = p.size;
          final halo = Paint()
            ..color = Colors.white.withValues(alpha: 0.08 * opacity);
          final core = Paint()
            ..color = Colors.white.withValues(alpha: (0.35 + 0.45 * opacity) * 0.85);
          canvas.drawCircle(Offset(x, y), radius * 2.1, halo);
          canvas.drawCircle(Offset(x, y), radius, core);
        case ReaderAtmosphere.dust:
          final radius = p.size;
          final glow = Paint()
            ..color = const Color(0xFFFFE7B0).withValues(
              alpha: (0.05 + 0.15 * opacity) * (0.55 + 0.45 * p.size / 2.8),
            )
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 1.7);
          canvas.drawCircle(Offset(x, y), radius, glow);
          canvas.drawCircle(
            Offset(x, y),
            radius * 0.45,
            Paint()..color = const Color(0xFFFFF3D6).withValues(alpha: 0.12 * opacity),
          );
        case ReaderAtmosphere.petals:
          final angle = p.phase + seconds * p.spin;
          final tilt = 0.45 + 0.35 * math.sin(angle * 0.8);
          final color = Color.lerp(
            const Color(0xFFFFC4DC),
            const Color(0xFFFFE8F2),
            (p.phase / (math.pi * 2)).clamp(0.0, 1.0),
          )!.withValues(alpha: 0.32 + 0.38 * opacity);
          canvas.save();
          canvas.translate(x, y);
          canvas.rotate(angle);
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset.zero,
              width: p.size * 2.0,
              height: p.size * tilt,
            ),
            Paint()..color = color,
          );
          canvas.restore();
        case ReaderAtmosphere.off:
          break;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _AtmospherePainter oldDelegate) {
    return oldDelegate.atmosphere != atmosphere ||
        oldDelegate.intensity != intensity ||
        oldDelegate.particles != particles;
  }
}
