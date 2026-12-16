import 'package:flutter/material.dart';

const Color _kSchematicChassis = Color(0xFF1C1917);
const Color _kSchematicLine = Color(0xFF94A3B8);
const Color _kSchematicDrive = Color(0xFFD97706);

/// Esquema vectorial de ejes para Tractocamión / Motorizado.
/// Distingue rueda simple (1 bloque) vs rodado doble (2 bloques juntos)
/// y resalta en ámbar (#D97706) los ejes con tracción.
class TractorAxleSchematic extends StatelessWidget {
  final String? traccion;
  final String? rodadoEjeApoyo;
  final bool compact;

  const TractorAxleSchematic({
    super.key,
    required this.traccion,
    this.rodadoEjeApoyo,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final width = compact ? 54.0 : 148.0;
    final height = compact ? 24.0 : 54.0;
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _TractorAxlePainter(
          traccion: (traccion ?? '4x2').trim().toLowerCase(),
          isSimpleSupport: (rodadoEjeApoyo ?? '').toLowerCase().contains('simple'),
          compact: compact,
        ),
      ),
    );
  }
}

class _AxleDef {
  final double xFraction; // 0.0 (izq/frente) a 1.0 (der/trasero)
  final bool isDual;
  final bool isDrive;

  const _AxleDef(this.xFraction, {required this.isDual, required this.isDrive});
}

class _TractorAxlePainter extends CustomPainter {
  final String traccion;
  final bool isSimpleSupport;
  final bool compact;

  const _TractorAxlePainter({
    required this.traccion,
    required this.isSimpleSupport,
    required this.compact,
  });

  List<_AxleDef> _resolveAxles() {
    switch (traccion) {
      case '6x4':
        return const [
          _AxleDef(0.18, isDual: false, isDrive: false),
          _AxleDef(0.68, isDual: true, isDrive: true),
          _AxleDef(0.84, isDual: true, isDrive: true),
        ];
      case '6x2':
        return [
          const _AxleDef(0.18, isDual: false, isDrive: false),
          const _AxleDef(0.68, isDual: true, isDrive: true),
          _AxleDef(0.84, isDual: !isSimpleSupport, isDrive: false),
        ];
      case '8x4':
        return const [
          _AxleDef(0.14, isDual: false, isDrive: false),
          _AxleDef(0.30, isDual: false, isDrive: false),
          _AxleDef(0.70, isDual: true, isDrive: true),
          _AxleDef(0.86, isDual: true, isDrive: true),
        ];
      case '4x2':
      default:
        return const [
          _AxleDef(0.20, isDual: false, isDrive: false),
          _AxleDef(0.78, isDual: true, isDrive: true),
        ];
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final axles = _resolveAxles();
    final chassisPaint = Paint()
      ..color = _kSchematicChassis
      ..style = PaintingStyle.fill;
    final linePaint = Paint()
      ..color = _kSchematicLine
      ..strokeWidth = compact ? 1.2 : 1.6
      ..style = PaintingStyle.stroke;

    // Silueta simplificada de cabina + chasis en la franja superior
    final cabTop = size.height * 0.08;
    final cabBottom = size.height * 0.42;
    final cabRight = size.width * 0.36;
    final cabPath = Path()
      ..moveTo(size.width * 0.06, cabBottom)
      ..lineTo(size.width * 0.06, cabTop + (compact ? 2 : 5))
      ..lineTo(size.width * 0.14, cabTop)
      ..lineTo(cabRight, cabTop)
      ..lineTo(cabRight, cabBottom)
      ..close();
    canvas.drawPath(cabPath, chassisPaint);
    canvas.drawPath(cabPath, linePaint);

    // Larguero del chasis
    final railY = size.height * 0.42;
    canvas.drawLine(
      Offset(size.width * 0.06, railY),
      Offset(size.width * 0.94, railY),
      Paint()
        ..color = _kSchematicLine
        ..strokeWidth = compact ? 1.8 : 2.5
        ..strokeCap = StrokeCap.round,
    );

    // Vista superior simplificada de ejes y ruedas en la franja inferior
    final axleTop = size.height * 0.56;
    final axleBottom = size.height * 0.92;
    final wheelW = compact ? 3.2 : 6.0;
    final wheelH = compact ? 3.2 : 5.4;
    final dualGap = compact ? 1.2 : 2.2;

    for (final a in axles) {
      final cx = size.width * a.xFraction;
      final wheelColor = a.isDrive ? _kSchematicDrive : _kSchematicLine;
      final wheelPaint = Paint()
        ..color = wheelColor
        ..style = PaintingStyle.fill;
      final axleLinePaint = Paint()
        ..color = wheelColor
        ..strokeWidth = compact ? 1.2 : 1.8;

      // Eje vertical (vista superior)
      canvas.drawLine(Offset(cx, axleTop + wheelH * 0.5), Offset(cx, axleBottom - wheelH * 0.5), axleLinePaint);

      // Ruedas superior e inferior (1 bloque simple o 2 bloques dobles juntos)
      for (final isTopSide in [true, false]) {
        if (a.isDual) {
          final y1 = isTopSide ? axleTop : axleBottom - wheelH * 2 - dualGap;
          final y2 = y1 + wheelH + dualGap;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: Offset(cx, y1 + wheelH * 0.5), width: wheelW, height: wheelH),
              const Radius.circular(1.2),
            ),
            wheelPaint,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: Offset(cx, y2 + wheelH * 0.5), width: wheelW, height: wheelH),
              const Radius.circular(1.2),
            ),
            wheelPaint,
          );
        } else {
          final y = isTopSide ? axleTop + (compact ? 0.8 : 1.5) : axleBottom - wheelH - (compact ? 0.8 : 1.5);
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: Offset(cx, y + wheelH * 0.5), width: wheelW, height: wheelH),
              const Radius.circular(1.2),
            ),
            wheelPaint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TractorAxlePainter oldDelegate) =>
      oldDelegate.traccion != traccion ||
      oldDelegate.isSimpleSupport != isSimpleSupport ||
      oldDelegate.compact != compact;
}

/// Esquema vectorial MOP para Semirremolques / Ramplas.
/// Dibuja el chasis horizontal con perno rey a la izquierda y la disposición
/// exacta de ejes y separaciones hacia la derecha.
class TrailerAxleSchematic extends StatelessWidget {
  final String? mopCode;
  final bool compact;

  const TrailerAxleSchematic({
    super.key,
    required this.mopCode,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final width = compact ? 58.0 : 156.0;
    final height = compact ? 24.0 : 54.0;
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _TrailerAxlePainter(
          mopCode: (mopCode ?? '3RD').trim().toUpperCase(),
          compact: compact,
        ),
      ),
    );
  }
}

class _TrailerAxlePainter extends CustomPainter {
  final String mopCode;
  final bool compact;

  const _TrailerAxlePainter({required this.mopCode, required this.compact});

  List<_AxleDef> _resolveAxles() {
    final norm = mopCode.trim().toUpperCase().replaceAll(' ', '');
    switch (norm) {
      case 'RSRDRD':
      case 'RS+2RD':
      case 'RS_2RD':
        return const [
          _AxleDef(0.62, isDual: false, isDrive: false),
          _AxleDef(0.75, isDual: true, isDrive: true),
          _AxleDef(0.88, isDual: true, isDrive: true),
        ];
      case '2RS+RD':
      case '2RSRD':
      case '2RS_RD':
        return const [
          _AxleDef(0.62, isDual: false, isDrive: false),
          _AxleDef(0.75, isDual: false, isDrive: false),
          _AxleDef(0.88, isDual: true, isDrive: true),
        ];
      case '3RS':
        return const [
          _AxleDef(0.62, isDual: false, isDrive: false),
          _AxleDef(0.75, isDual: false, isDrive: false),
          _AxleDef(0.88, isDual: false, isDrive: false),
        ];
      case 'RD_2RD':
        return const [
          _AxleDef(0.42, isDual: true, isDrive: false),
          _AxleDef(0.74, isDual: true, isDrive: true),
          _AxleDef(0.88, isDual: true, isDrive: true),
        ];
      case '2RD':
        return const [
          _AxleDef(0.72, isDual: true, isDrive: true),
          _AxleDef(0.86, isDual: true, isDrive: true),
        ];
      case '2RS':
        return const [
          _AxleDef(0.72, isDual: false, isDrive: false),
          _AxleDef(0.86, isDual: false, isDrive: false),
        ];
      case 'RD_RD':
        return const [
          _AxleDef(0.50, isDual: true, isDrive: true),
          _AxleDef(0.86, isDual: true, isDrive: true),
        ];
      case 'RD':
        return const [
          _AxleDef(0.80, isDual: true, isDrive: true),
        ];
      case 'RS':
        return const [
          _AxleDef(0.80, isDual: false, isDrive: false),
        ];
      case '3RD':
      default:
        return const [
          _AxleDef(0.62, isDual: true, isDrive: true),
          _AxleDef(0.75, isDual: true, isDrive: true),
          _AxleDef(0.88, isDual: true, isDrive: true),
        ];
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final axles = _resolveAxles();

    // Plataforma / chasis del semirremolque
    final deckRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(size.width * 0.04, size.height * 0.14, size.width * 0.92, size.height * 0.22),
      const Radius.circular(2),
    );
    canvas.drawRRect(deckRect, Paint()..color = _kSchematicChassis);
    canvas.drawRRect(
      deckRect,
      Paint()
        ..color = _kSchematicLine
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 1.1 : 1.5,
    );

    // Perno rey a la izquierda
    final kingpinX = size.width * 0.12;
    canvas.drawLine(
      Offset(kingpinX, size.height * 0.36),
      Offset(kingpinX, size.height * 0.54),
      Paint()
        ..color = _kSchematicDrive
        ..strokeWidth = compact ? 1.8 : 2.6
        ..strokeCap = StrokeCap.round,
    );

    // Ejes y ruedas en vista superior simplificada
    final axleTop = size.height * 0.54;
    final axleBottom = size.height * 0.92;
    final wheelW = compact ? 3.2 : 6.0;
    final wheelH = compact ? 3.2 : 5.2;
    final dualGap = compact ? 1.2 : 2.0;

    for (final a in axles) {
      final cx = size.width * a.xFraction;
      final color = a.isDrive ? _kSchematicDrive : _kSchematicLine;
      final wheelPaint = Paint()..color = color;
      canvas.drawLine(
        Offset(cx, axleTop + wheelH * 0.5),
        Offset(cx, axleBottom - wheelH * 0.5),
        Paint()
          ..color = color
          ..strokeWidth = compact ? 1.2 : 1.7,
      );

      for (final isTopSide in [true, false]) {
        if (a.isDual) {
          final y1 = isTopSide ? axleTop : axleBottom - wheelH * 2 - dualGap;
          final y2 = y1 + wheelH + dualGap;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: Offset(cx, y1 + wheelH * 0.5), width: wheelW, height: wheelH),
              const Radius.circular(1.2),
            ),
            wheelPaint,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: Offset(cx, y2 + wheelH * 0.5), width: wheelW, height: wheelH),
              const Radius.circular(1.2),
            ),
            wheelPaint,
          );
        } else {
          final y = isTopSide ? axleTop + (compact ? 0.8 : 1.4) : axleBottom - wheelH - (compact ? 0.8 : 1.4);
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: Offset(cx, y + wheelH * 0.5), width: wheelW, height: wheelH),
              const Radius.circular(1.2),
            ),
            wheelPaint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TrailerAxlePainter oldDelegate) =>
      oldDelegate.mopCode != mopCode || oldDelegate.compact != compact;
}

/// Mini vista lateral de chasis mostrando bloques proporcionales de contenedores activos.
class ContainerLoadSchematic extends StatelessWidget {
  final List<String> configurations;

  const ContainerLoadSchematic({
    super.key,
    required this.configurations,
  });

  @override
  Widget build(BuildContext context) {
    if (configurations.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: configurations.map((cfg) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: _kSchematicChassis.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _kSchematicLine.withValues(alpha: 0.45)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 68,
                height: 24,
                child: CustomPaint(painter: _ContainerBlockPainter(cfg)),
              ),
              const SizedBox(height: 3),
              Text(
                cfg,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: _kSchematicDrive,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }
}

class _ContainerBlockPainter extends CustomPainter {
  final String config;

  const _ContainerBlockPainter(this.config);

  @override
  void paint(Canvas canvas, Size size) {
    final norm = config.toUpperCase();
    final deckY = size.height * 0.78;

    // Chasis inferior
    canvas.drawLine(
      Offset(2, deckY),
      Offset(size.width - 2, deckY),
      Paint()
        ..color = _kSchematicLine
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );

    // Rueditas simples de referencia a la derecha
    for (final rx in [size.width * 0.72, size.width * 0.82, size.width * 0.90]) {
      canvas.drawCircle(Offset(rx, deckY + 3.5), 2.2, Paint()..color = _kSchematicLine);
    }

    final boxPaint = Paint()..color = _kSchematicDrive.withValues(alpha: 0.25);
    final boxBorder = Paint()
      ..color = _kSchematicDrive
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;

    final isHC = norm.contains('HC');
    final boxH = isHC ? size.height * 0.62 : size.height * 0.50;
    final boxTop = deckY - boxH - 1.5;

    if (norm.contains('2×20') || norm.contains('2X20')) {
      final w = (size.width - 10) / 2;
      for (final left in [4.0, 6.0 + w]) {
        final r = RRect.fromRectAndRadius(Rect.fromLTWH(left, boxTop, w, boxH), const Radius.circular(2));
        canvas.drawRRect(r, boxPaint);
        canvas.drawRRect(r, boxBorder);
      }
    } else if (norm.contains('1×20') || norm.contains('1X20')) {
      final w = (size.width - 10) * 0.52;
      final left = (size.width - w) / 2;
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(left, boxTop, w, boxH), const Radius.circular(2));
      canvas.drawRRect(r, boxPaint);
      canvas.drawRRect(r, boxBorder);
    } else if (norm.contains('45')) {
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(1.5, boxTop, size.width - 3, boxH), const Radius.circular(2));
      canvas.drawRRect(r, boxPaint);
      canvas.drawRRect(r, boxBorder);
    } else {
      // 1×40' o 1×40' HC
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(4, boxTop, size.width - 8, boxH), const Radius.circular(2));
      canvas.drawRRect(r, boxPaint);
      canvas.drawRRect(r, boxBorder);
    }
  }

  @override
  bool shouldRepaint(covariant _ContainerBlockPainter oldDelegate) => oldDelegate.config != config;
}

