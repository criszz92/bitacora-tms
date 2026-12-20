import '../../../trips/domain/models/trip_model.dart';

/// Estados válidos de cada entrada en `viajes.historialLiquidaciones[]` (Fase 1C).
class EstadoHistorialLiquidacion {
  static const String activa = 'ACTIVA';
  static const String reversadaNc = 'REVERSADA_NC';
}

/// Excepción lanzada cuando se intenta asociar una liquidación/DTE activa a un viaje
/// que ya posee una entrada `ACTIVA` vigente (bloqueo de doble facturación).
class DobleFacturacionException implements Exception {
  final String tripId;
  final String liquidacionActivaId;
  final String folioDteActivo;

  const DobleFacturacionException({
    required this.tripId,
    required this.liquidacionActivaId,
    required this.folioDteActivo,
  });

  @override
  String toString() =>
      'El viaje $tripId ya tiene una liquidación ACTIVA ($liquidacionActivaId / DTE #$folioDteActivo). '
      'Debe reversarla mediante Nota de Crédito antes de re-liquidar.';
}

/// Entrada individual auditable de trazabilidad `Viaje ↔ Liquidación ↔ DTE`.
class EntradaHistorialLiquidacion {
  final String liquidacionId;
  final String folioDte;
  final String estado; // ACTIVA | REVERSADA_NC
  final DateTime fecha;
  final String? motivo;

  const EntradaHistorialLiquidacion({
    required this.liquidacionId,
    required this.folioDte,
    required this.estado,
    required this.fecha,
    this.motivo,
  });

  bool get esActiva => estado == EstadoHistorialLiquidacion.activa;
  bool get esReversada => estado == EstadoHistorialLiquidacion.reversadaNc;

  Map<String, dynamic> toMap() {
    return {
      'liquidacionId': liquidacionId.trim(),
      'folioDte': folioDte.trim(),
      'estado': estado.trim(),
      'fecha': fecha.toIso8601String(),
      if (motivo != null && motivo!.trim().isNotEmpty) 'motivo': motivo!.trim(),
    };
  }

  factory EntradaHistorialLiquidacion.fromMap(Map<String, dynamic> map) {
    final rawFecha = map['fecha'];
    DateTime parsedFecha = DateTime.now();
    if (rawFecha is DateTime) {
      parsedFecha = rawFecha;
    } else if (rawFecha is String && rawFecha.trim().isNotEmpty) {
      parsedFecha = DateTime.tryParse(rawFecha.trim()) ?? DateTime.now();
    }
    final rawMotivo = map['motivo']?.toString().trim();
    return EntradaHistorialLiquidacion(
      liquidacionId: (map['liquidacionId'] ?? '').toString().trim(),
      folioDte: (map['folioDte'] ?? '').toString().trim(),
      estado: (map['estado'] ?? EstadoHistorialLiquidacion.activa).toString().trim(),
      fecha: parsedFecha,
      motivo: (rawMotivo == null || rawMotivo.isEmpty) ? null : rawMotivo,
    );
  }
}

/// Resumen de viajes reversados por NC que aún quedan pendientes de refacturación.
class ResumenSaldoPorRefacturar {
  final int cantidadViajesPorRefacturar;
  final double montoNetoPorRefacturar;
  final List<TripModel> viajesPorRefacturar;

  const ResumenSaldoPorRefacturar({
    required this.cantidadViajesPorRefacturar,
    required this.montoNetoPorRefacturar,
    required this.viajesPorRefacturar,
  });
}

/// Motor puro de Re-liquidación de Viajes (`Viaje ↔ Liquidación ↔ DTE`, Fase 1C).
class ReliquidacionViajesService {
  /// Lee el historial tipado del viaje con retrocompatibilidad para viajes antiguos
  /// que solo tenían `liquidacionId` sin `historialLiquidaciones[]`.
  static List<EntradaHistorialLiquidacion> leerHistorial(TripModel trip) {
    final raw = trip.historialLiquidaciones;
    if (raw != null && raw.isNotEmpty) {
      return raw.map(EntradaHistorialLiquidacion.fromMap).toList();
    }
    if (trip.liquidacionId != null &&
        trip.liquidacionId!.trim().isNotEmpty &&
        trip.isBloqueadoPorLiquidacion) {
      return [
        EntradaHistorialLiquidacion(
          liquidacionId: trip.liquidacionId!.trim(),
          folioDte: '',
          estado: EstadoHistorialLiquidacion.activa,
          fecha: trip.endDate ?? trip.startDate,
        ),
      ];
    }
    return const [];
  }

  /// Devuelve la entrada `ACTIVA` vigente del viaje, o `null` si está libre para facturar/re-liquidar.
  static EntradaHistorialLiquidacion? obtenerEntradaActiva(TripModel trip) {
    final historial = leerHistorial(trip);
    for (final e in historial.reversed) {
      if (e.esActiva) return e;
    }
    return null;
  }

  static bool tieneLiquidacionActiva(TripModel trip) =>
      obtenerEntradaActiva(trip) != null;

  /// Asocia una nueva liquidación/DTE como `ACTIVA`.
  /// Bloquea cualquier doble facturación lanzando [DobleFacturacionException] si ya existe una entrada `ACTIVA`.
  static TripModel asociarLiquidacionActiva({
    required TripModel trip,
    required String liquidacionId,
    required String folioDte,
    DateTime? fecha,
    String? motivo,
    String nuevoEstadoViaje = 'Facturada',
  }) {
    final liq = liquidacionId.trim();
    final folio = folioDte.trim();
    if (liq.isEmpty) {
      throw ArgumentError('liquidacionId es obligatorio para asociar liquidación.');
    }

    final activa = obtenerEntradaActiva(trip);
    if (activa != null) {
      throw DobleFacturacionException(
        tripId: trip.id,
        liquidacionActivaId: activa.liquidacionId,
        folioDteActivo: activa.folioDte,
      );
    }

    final historial = List<EntradaHistorialLiquidacion>.from(leerHistorial(trip));
    historial.add(
      EntradaHistorialLiquidacion(
        liquidacionId: liq,
        folioDte: folio,
        estado: EstadoHistorialLiquidacion.activa,
        fecha: fecha ?? DateTime.now(),
        motivo: motivo,
      ),
    );

    return trip.copyWith(
      liquidacionId: liq,
      status: nuevoEstadoViaje,
      historialLiquidaciones: historial.map((e) => e.toMap()).toList(),
    );
  }

  /// Marca la entrada `ACTIVA` vigente como `REVERSADA_NC` sin borrar el historial,
  /// liberando el viaje a estado `Finalizado` para su posterior re-liquidación.
  static TripModel reversarPorNotaCredito({
    required TripModel trip,
    required String folioNc,
    String? motivo,
    DateTime? fecha,
  }) {
    final nc = folioNc.trim();
    if (nc.isEmpty) {
      throw ArgumentError('folioNc es obligatorio para reversar una liquidación.');
    }

    final historial = List<EntradaHistorialLiquidacion>.from(leerHistorial(trip));
    final activeIdx = historial.lastIndexWhere((e) => e.esActiva);
    if (activeIdx == -1) {
      throw StateError(
        'El viaje ${trip.id} no posee una liquidación ACTIVA vigente para reversar.',
      );
    }

    final vigente = historial[activeIdx];
    final motivoFinal = (motivo != null && motivo.trim().isNotEmpty)
        ? 'Reversada por NC #$nc · ${motivo.trim()}'
        : 'Reversada por NC #$nc';

    historial[activeIdx] = EntradaHistorialLiquidacion(
      liquidacionId: vigente.liquidacionId,
      folioDte: vigente.folioDte,
      estado: EstadoHistorialLiquidacion.reversadaNc,
      fecha: fecha ?? DateTime.now(),
      motivo: motivoFinal,
    );

    return trip.copyWith(
      clearLiquidacionId: true,
      status: 'Finalizado',
      historialLiquidaciones: historial.map((e) => e.toMap()).toList(),
    );
  }

  /// Calcula el conteo y monto neto total de viajes reversados por NC que aún no han sido refacturados.
  static ResumenSaldoPorRefacturar calcularSaldoPorRefacturar(List<TripModel> viajes) {
    final pendientes = <TripModel>[];
    double montoNeto = 0.0;

    for (final trip in viajes) {
      final historial = leerHistorial(trip);
      if (historial.isEmpty) continue;
      final tieneReversa = historial.any((e) => e.esReversada);
      final tieneActiva = historial.any((e) => e.esActiva);
      if (tieneReversa && !tieneActiva) {
        pendientes.add(trip);
        montoNeto += trip.totalFacturableNeto;
      }
    }

    return ResumenSaldoPorRefacturar(
      cantidadViajesPorRefacturar: pendientes.length,
      montoNetoPorRefacturar: montoNeto,
      viajesPorRefacturar: pendientes,
    );
  }
}

