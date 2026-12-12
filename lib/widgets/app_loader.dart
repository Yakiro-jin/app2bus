import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Indicador de carga animado de la app: un anillo con gradiente que gira y el
/// icono del bus latiendo en el centro.
///
/// Si [showWakeupHints] está activo, el mensaje cambia con el tiempo para
/// explicar que el backend de Render puede tardar en despertar:
///   - 0-6 s:  "Conectando con el servidor"
///   - 7-17 s: "Despertando el servidor"
///   - 18 s+:  "El servidor está iniciando, un momento más"
class AppLoader extends StatefulWidget {
  const AppLoader({
    super.key,
    this.size = 104,
    this.message,
    this.subMessage,
    this.showWakeupHints = false,
  });

  /// Diámetro del anillo animado.
  final double size;

  /// Mensaje fijo. Si es null se usa el mensaje por defecto o las pistas.
  final String? message;

  /// Línea secundaria en gris, debajo del mensaje.
  final String? subMessage;

  /// Activa los mensajes progresivos de "despertando el servidor".
  final bool showWakeupHints;

  @override
  State<AppLoader> createState() => _AppLoaderState();
}

class _AppLoaderState extends State<AppLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  final Stopwatch _elapsed = Stopwatch();
  Timer? _hintTimer;
  int _hintStage = 0;

  static const List<String> _wakeupHints = [
    'Conectando con el servidor',
    'Despertando el servidor',
    'El servidor está iniciando, un momento más',
  ];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
    _elapsed.start();

    if (widget.showWakeupHints) {
      _hintTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        final seconds = _elapsed.elapsed.inSeconds;
        final stage = seconds >= 18
            ? 2
            : seconds >= 7
            ? 1
            : 0;
        if (stage != _hintStage && mounted) {
          setState(() => _hintStage = stage);
        }
      });
    }
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message =
        widget.message ??
        (widget.showWakeupHints ? _wakeupHints[_hintStage] : 'Cargando');

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = _controller.value;
              return CustomPaint(
                painter: _OrbitRingPainter(angle: t * 2 * math.pi),
                child: Center(
                  child: Transform.scale(
                    // Pulso suave, dos veces por vuelta del anillo.
                    scale: 1 + 0.055 * math.sin(t * 2 * math.pi * 2),
                    child: Container(
                      width: widget.size * 0.62,
                      height: widget.size * 0.62,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF3B82F6), Color(0xFF06B6D4)],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF3B82F6).withAlpha(70),
                            blurRadius: 22,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: Icon(
                        Icons.directions_bus_rounded,
                        color: Colors.white,
                        size: widget.size * 0.3,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 18),
        AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            // Puntos suspensivos animados, sincronizados con el anillo.
            final dots = '.' * ((_controller.value * 8).floor() % 4);
            return Text(
              '$message$dots',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
              ),
            );
          },
        ),
        if (widget.subMessage != null) ...[
          const SizedBox(height: 6),
          Text(
            widget.subMessage!,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withAlpha(140),
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ],
    );
  }
}

/// Capa modal que cubre la pantalla con el [AppLoader] mientras `visible` sea
/// true. Bloquea la interacción para evitar dobles envíos.
class LoadingOverlay extends StatelessWidget {
  const LoadingOverlay({
    super.key,
    required this.visible,
    required this.child,
    this.message,
    this.subMessage,
    this.showWakeupHints = false,
  });

  final bool visible;
  final Widget child;
  final String? message;
  final String? subMessage;
  final bool showWakeupHints;

  @override
  Widget build(BuildContext context) {
    if (!visible) return child;

    return Stack(
      children: [
        child,
        Positioned.fill(
          child: Container(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                radius: 1.1,
                colors: [Color(0xFF1E293B), Color(0xFF0F172A)],
              ),
            ),
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(32),
                  child: AppLoader(
                    message: message,
                    subMessage: subMessage,
                    showWakeupHints: showWakeupHints,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Pinta la pista tenue y el arco con gradiente que gira alrededor del icono.
class _OrbitRingPainter extends CustomPainter {
  const _OrbitRingPainter({required this.angle});

  final double angle;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 6;
    final rect = Rect.fromCircle(center: center, radius: radius);

    // Pista completa, apenas visible.
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.white.withAlpha(18),
    );

    // Arco giratorio con gradiente azul -> cyan.
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        colors: const [
          Color(0x003B82F6),
          Color(0xFF3B82F6),
          Color(0xFF06B6D4),
          Color(0x003B82F6),
        ],
        stops: const [0.0, 0.35, 0.75, 1.0],
        transform: GradientRotation(angle),
      ).createShader(rect);

    canvas.drawArc(rect, angle, math.pi * 1.35, false, arcPaint);
  }

  @override
  bool shouldRepaint(_OrbitRingPainter oldDelegate) =>
      oldDelegate.angle != angle;
}
